import AVFoundation
import CoreAudio
import Foundation
import MiniCPMDuplexCore
import OSLog

@MainActor
protocol AudioCaptureBackend: AnyObject {
    func startRouteObserving(_ onChange: @escaping @MainActor (AudioOutputDeviceSnapshot) -> Void) -> OSStatus
    func stopRouteObserving()
    func currentDefaultOutput() -> AudioOutputDeviceSnapshot
    func microphoneAuthorizationStatus() -> AVAuthorizationStatus
    func requestMicrophoneAccess(_ handler: @escaping @Sendable (Bool) -> Void)
    func startGraph(muted: Bool, recordsMicrophone: Bool, recordsPlayback: Bool) throws -> any AudioCaptureGraphHandle
}

@MainActor
private final class LiveAudioCaptureBackend: AudioCaptureBackend {
    private var routeObserver: CoreAudioRouteObserver?

    func startRouteObserving(_ onChange: @escaping @MainActor (AudioOutputDeviceSnapshot) -> Void) -> OSStatus {
        if routeObserver == nil {
            routeObserver = CoreAudioRouteObserver(onChange: onChange)
        }
        return routeObserver?.startObserving() ?? OSStatus(kAudioHardwareUnspecifiedError)
    }

    func stopRouteObserving() {
        routeObserver?.stop()
    }

    func currentDefaultOutput() -> AudioOutputDeviceSnapshot {
        CoreAudioRouteInspector.currentDefaultOutput()
    }

    func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    func requestMicrophoneAccess(_ handler: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: handler)
    }

    func startGraph(muted: Bool, recordsMicrophone: Bool, recordsPlayback: Bool) throws -> any AudioCaptureGraphHandle {
        try AudioEngineGraph.start(muted: muted, recordsMicrophone: recordsMicrophone, recordsPlayback: recordsPlayback)
    }

    isolated deinit { stopRouteObserving() }
}

/// Owns the capture graph, hardware route policy boundary (L3), external audio contention monitor,
/// in-RAM ambient rolling catch-up buffer, and ordinary-session per-track recording (I5/I9).
@MainActor
public final class MacAudioHost: MediaHost {
    public private(set) var captureTruth = HardwareCaptureTruth()
    public private(set) var currentOutputRoute: AudioOutputRoute
    public private(set) var captureMode: AudioCaptureMode = .focusedCall
    public private(set) var isYieldedForContention = false
    public var trackRetentionPolicy: AudioTrackRetentionPolicy
    public var ambientCatchUpEnabled = true
    public var autoYieldAmbientOnContention = true

    /// Lock-safe, strictly RAM-only circular PCM16LE catch-up buffer (15 / 30 / 60s, default 30s).
    public let ambientBuffer: AmbientAudioRingBuffer
    /// Latest external audio contention state from the CoreAudio contention monitor.
    public var currentContentionState: AudioContentionState { contentionMonitor.state }
    /// Policy governing which external processes count as call/meeting/mic contention.
    public var contentionPolicy: AudioContentionPolicy {
        get { contentionMonitor.policy }
        set { contentionMonitor.policy = newValue }
    }

    public var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    public var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    public var onAudioContentionChanged: (@MainActor (AudioContentionState) -> Void)?
    public var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?
    public var onCapturedAudioUnit: (@MainActor (Data) -> Void)?
    public var onPlayedFramesAdvanced: (@MainActor (UInt64, UInt64, UInt64) -> Void)?
    public var onDeskPresenceObservation: (@MainActor (DeskPresenceObservation) -> Void)?

    private let recorder: DualTrackRecorder
    private let backend: any AudioCaptureBackend
    private let contentionMonitor: AudioContentionMonitor
    private let cameraSensor: MacCameraPresenceSensor
    private var graph: (any AudioCaptureGraphHandle)?
    private var meter: Task<Void, Never>?
    private var captureGeneration: UInt64 = 0
    private var isMicMuted = false
    private var isTemporary = true
    private var activeRetentionPolicy: AudioTrackRetentionPolicy
    private var conversationID: UUID?
    private var sessionID: UUID?
    private var micAuthorized = false
    private var lastKnownRoute: AudioOutputRoute
    private var lastUserLevel = 0.0
    private static let logger = Logger(subsystem: "com.openbmb.minicpm", category: "MacAudioHost")

    private var shouldRecordToDisk: Bool {
        !isTemporary && captureMode.allowsDiskRecording && activeRetentionPolicy.isAnyEnabled
    }

    private var shouldWriteUserTrackToDisk: Bool {
        shouldRecordToDisk && activeRetentionPolicy.userMic
    }

    private var shouldWriteModelTrackToDisk: Bool {
        shouldRecordToDisk && activeRetentionPolicy.modelVoice
    }

    private var shouldWriteSystemTrackToDisk: Bool {
        shouldRecordToDisk && activeRetentionPolicy.systemAudio
    }

    public convenience init(
        recordingsDirectory: URL,
        conversationsDirectory: URL? = nil,
        ambientBufferDuration: AmbientBufferDuration = .defaultDuration,
        trackRetentionPolicy: AudioTrackRetentionPolicy = .all
    ) {
        self.init(
            recordingsDirectory: recordingsDirectory,
            conversationsDirectory: conversationsDirectory,
            ambientBufferDuration: ambientBufferDuration,
            trackRetentionPolicy: trackRetentionPolicy,
            backend: LiveAudioCaptureBackend(),
            contentionProvider: nil,
            contentionPolicy: .default
        )
    }

    init(
        recordingsDirectory: URL,
        conversationsDirectory: URL? = nil,
        ambientBufferDuration: AmbientBufferDuration = .defaultDuration,
        trackRetentionPolicy: AudioTrackRetentionPolicy = .all,
        backend: any AudioCaptureBackend,
        contentionProvider: (any AudioContentionSnapshotProviding)? = nil,
        contentionPolicy: AudioContentionPolicy = .default,
        cameraSensor: MacCameraPresenceSensor? = nil
    ) {
        self.backend = backend
        self.recorder = DualTrackRecorder(baseDirectory: recordingsDirectory, conversationsDirectory: conversationsDirectory)
        self.trackRetentionPolicy = trackRetentionPolicy
        self.activeRetentionPolicy = trackRetentionPolicy
        self.ambientBuffer = AmbientAudioRingBuffer(duration: ambientBufferDuration)
        self.contentionMonitor = AudioContentionMonitor(provider: contentionProvider, policy: contentionPolicy)
        self.cameraSensor = cameraSensor ?? MacCameraPresenceSensor()

        let route = backend.currentDefaultOutput().route
        self.currentOutputRoute = route
        self.lastKnownRoute = route

        _ = backend.startRouteObserving { [weak self] snapshot in
            self?.applyRoute(snapshot.route)
        }
        self.contentionMonitor.onStateChanged = { [weak self] state in
            self?.handleContentionStateChanged(state)
        }
        _ = self.contentionMonitor.startObserving()

        self.cameraSensor.onCaptureStateChanged = { [weak self] _ in
            self?.updateCaptureTruth()
        }
        self.cameraSensor.onObservation = { [weak self] observation in
            self?.onDeskPresenceObservation?(observation)
        }
    }

    private func refreshRoute() { applyRoute(backend.currentDefaultOutput().route) }

    private func applyRoute(_ next: AudioOutputRoute) {
        guard next != currentOutputRoute else { return }
        // HAL can briefly report no device while switching: do not lose a prior private route.
        let transition = AudioRouteTransition.classify(from: lastKnownRoute, to: next)
        currentOutputRoute = next
        if next != .unknown { lastKnownRoute = next }
        if case .privateToPublic = transition { flushPlaybackImmediately() }
        onRouteTransition?(transition)
    }

    private func handleContentionStateChanged(_ state: AudioContentionState) {
        if state.isContended, autoYieldAmbientOnContention, captureMode == .ambientRAMOnly, graph?.isRunning == true {
            yieldAmbientForContention()
        }
        onAudioContentionChanged?(state)
    }

    public func startAudioCapture(isTemporary: Bool) throws {
        try startAudioCapture(isTemporary: isTemporary, conversationID: nil, sessionID: nil, mode: .focusedCall, retentionPolicy: nil)
    }

    public func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws {
        try startAudioCapture(isTemporary: isTemporary, conversationID: conversationID, sessionID: sessionID, mode: .focusedCall, retentionPolicy: nil)
    }

    /// Starts hardware capture in either `.focusedCall` (per-track disk recording for ordinary calls,
    /// physically bypassed for temporary chats I5) or `.ambientRAMOnly` (RAM-only streaming with zero disk writes).
    public func startAudioCapture(
        isTemporary: Bool,
        conversationID: UUID? = nil,
        sessionID: UUID? = nil,
        mode: AudioCaptureMode,
        retentionPolicy: AudioTrackRetentionPolicy? = nil
    ) throws {
        let effectiveRetention = retentionPolicy ?? trackRetentionPolicy
        if graph?.isRunning == true,
           !isYieldedForContention,
           self.isTemporary == isTemporary,
           self.conversationID == conversationID,
           self.sessionID == sessionID,
           self.captureMode == mode,
           self.activeRetentionPolicy == effectiveRetention {
            return
        }

        stopAudioCapture()
        self.isTemporary = isTemporary
        self.conversationID = conversationID
        self.sessionID = sessionID
        self.captureMode = mode
        self.activeRetentionPolicy = effectiveRetention
        self.isYieldedForContention = false

        let contentionStatus = contentionMonitor.startObserving()
        if contentionStatus != noErr {
            Self.logger.warning("CoreAudio contention monitor unavailable (OSStatus \(contentionStatus, privacy: .public))")
        }

        if mode == .ambientRAMOnly, autoYieldAmbientOnContention, contentionMonitor.refresh().isContended {
            ambientBuffer.clear()
            isYieldedForContention = true
            updateCaptureTruth()
            return
        }

        try startCaptureGraph(openRecorder: true)
    }

    /// Starts continuous ambient listening in RAM-only mode (zero disk writes) with optional catch-up window update.
    public func startAmbientListening(isTemporary: Bool = false, bufferDuration: AmbientBufferDuration? = nil) throws {
        if let bufferDuration {
            ambientBuffer.setDuration(bufferDuration)
        }
        try startAudioCapture(
            isTemporary: isTemporary,
            conversationID: nil,
            sessionID: nil,
            mode: .ambientRAMOnly,
            retentionPolicy: .disabled
        )
    }

    public func pauseAudioCapture() {
        captureGeneration &+= 1
        meter?.cancel()
        meter = nil
        micAuthorized = false
        if let graph {
            graph.stop()
            flushPlaybackImmediately()
            let recorded = graph.drainMicrophone(includeRecordingTail: true).recording
            if shouldWriteUserTrackToDisk {
                for chunk in recorded { recorder.appendUserPCM16k(chunk) }
            }
            self.graph = nil
        }
        ambientBuffer.clear()
        recorder.pause()
        updateCaptureTruth()
    }

    public func resumeAudioCapture() throws {
        if graph?.isRunning == true { return }
        if captureMode == .ambientRAMOnly, autoYieldAmbientOnContention, contentionMonitor.refresh().isContended {
            ambientBuffer.clear()
            isYieldedForContention = true
            updateCaptureTruth()
            return
        }
        isYieldedForContention = false
        if shouldRecordToDisk && !recorder.hasActiveSession {
            try startCaptureGraph(openRecorder: true)
        } else {
            try startCaptureGraph(openRecorder: false)
            if shouldRecordToDisk {
                recorder.resume()
            }
        }
    }

    /// Explicitly attempts to resume capture after an automatic contention yield (respecting L2 confirmation).
    /// Returns `false` if external audio contention is still active.
    @discardableResult
    public func resumeAfterContention() throws -> Bool {
        guard !contentionMonitor.refresh().isContended else {
            isYieldedForContention = true
            updateCaptureTruth()
            return false
        }
        isYieldedForContention = false
        try resumeAudioCapture()
        return graph?.isRunning == true
    }

    public func stopAudioCapture() {
        captureGeneration &+= 1
        meter?.cancel()
        meter = nil
        micAuthorized = false
        if let graph {
            graph.stop()
            flushPlaybackImmediately()
            let recorded = graph.drainMicrophone(includeRecordingTail: true).recording
            if shouldWriteUserTrackToDisk {
                for chunk in recorded { recorder.appendUserPCM16k(chunk) }
            }
            self.graph = nil
        }
        ambientBuffer.clear()
        isYieldedForContention = false
        recorder.pause()
        updateCaptureTruth()
    }

    /// Immediately zeroes the in-RAM ambient catch-up buffer and enforces capture pause/stop
    /// at security or privacy boundaries (lock, stop, temp-exit, audio contention).
    public func handleSecurityBoundaryEvent(_ reason: AmbientBufferClearReason) {
        ambientBuffer.clear()
        switch reason {
        case .screenLocked, .appLocked, .sessionPaused:
            cameraSensor.stop()
            pauseAudioCapture()
        case .sessionStopped:
            cameraSensor.stop()
            stopAudioCapture()
        case .temporarySessionEntered, .temporarySessionExited:
            if isTemporary || reason == .temporarySessionExited {
                stopAudioCapture()
            }
        case .audioContention:
            cameraSensor.stop()
            yieldAmbientForContention()
        case .manual:
            break
        }
    }

    /// Extracts recent ambient PCM16LE audio purely in RAM without creating or writing any disk files.
    public func extractAmbientCatchUpPCM16k(
        lastSeconds: Double? = nil,
        clearAfterExtract: Bool = false
    ) -> AmbientAudioSnapshot {
        ambientBuffer.extractSnapshot(lastSeconds: lastSeconds, clearAfterExtract: clearAfterExtract)
    }

    /// Immediately zeroes and empties the in-RAM ambient rolling catch-up buffer.
    public func clearAmbientBuffer() {
        ambientBuffer.clear()
    }

    /// Forwards co-listened system audio PCM16k to the active focused-call recorder when `systemAudio`
    /// retention is enabled. Physically ignored for temporary chats (I5), ambient RAM-only mode, and disabled tracks.
    public func appendSystemAudioPCM16k(_ data: Data) {
        guard shouldWriteSystemTrackToDisk else { return }
        recorder.appendSystemPCM16k(data)
    }

    private func yieldAmbientForContention() {
        captureGeneration &+= 1
        meter?.cancel()
        meter = nil
        micAuthorized = false
        if let graph {
            graph.stop()
            flushPlaybackImmediately()
            self.graph = nil
        }
        ambientBuffer.clear()
        isYieldedForContention = true
        updateCaptureTruth()
    }

    private func startCaptureGraph(openRecorder: Bool) throws {
        let generation = captureGeneration
        let status = backend.startRouteObserving { [weak self] snapshot in
            self?.applyRoute(snapshot.route)
        }
        guard status == 0 else {
            Self.logger.error("CoreAudio route observer failed with OSStatus \(status, privacy: .public)")
            throw CaptureError.routeObserver
        }
        refreshRoute()
        // A private-to-public refresh can synchronously stop capture through the Core callback.
        guard captureGeneration == generation else { throw CaptureError.routeInterruptedCapture }
        let permission = backend.microphoneAuthorizationStatus()
        guard permission != .denied, permission != .restricted else { throw CaptureError.microphonePermission }
        if permission == .notDetermined {
            backend.requestMicrophoneAccess { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.updateCaptureTruth()
                    } else {
                        self.stopAudioCapture()
                    }
                }
            }
        }
        micAuthorized = permission == .authorized
        let graph = try backend.startGraph(
            muted: isMicMuted,
            recordsMicrophone: shouldWriteUserTrackToDisk,
            recordsPlayback: shouldWriteModelTrackToDisk
        )
        if openRecorder {
            do {
                try recorder.begin(
                    isTemporary: isTemporary,
                    conversationID: conversationID,
                    sessionID: sessionID,
                    captureMode: captureMode,
                    retention: activeRetentionPolicy
                )
            } catch {
                graph.stop()
                throw error
            }
        }
        self.graph = graph
        meter = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(83)) } catch { return }
                self?.publishAudio()
            }
        }
        updateCaptureTruth()
    }

    public func setMicMuted(_ muted: Bool) {
        isMicMuted = muted
        graph?.setMuted(muted)
        updateCaptureTruth()
    }

    public func enqueueModelPlayback(_ pcm24k: Data, unitSeq: UInt64, epoch: UInt64) {
        graph?.enqueuePlayback(pcm24k, unitSeq: unitSeq, epoch: epoch)
    }

    public func flushPlaybackImmediately() {
        guard let graph else { return }
        let final = graph.flushPlayback()
        let output = graph.drainPlayback()
        publishPlayback(output.advances, recording: output.recording)
        if output.advances.isEmpty, let final {
            onPlayedFramesAdvanced?(final.unitSeq, final.epoch, final.playedFrames)
        }
        let you = captureTruth.micCapturing && graph.isRunning ? lastUserLevel : 0
        onWaveSample?(WaveLevelSample(you: you, model: 0))
    }

    public func finalizeRecording() -> DualTrackRecordingRef? {
        guard shouldRecordToDisk else { return nil }
        stopAudioCapture()
        return recorder.finalize()
    }

    public func startCameraPresenceSensing(deviceUniqueID: String? = nil) throws {
        try cameraSensor.start(deviceUniqueID: deviceUniqueID)
        updateCaptureTruth()
    }

    public func stopCameraPresenceSensing() {
        cameraSensor.stop()
        updateCaptureTruth()
    }

    public func reclaimRecording(_ ref: DualTrackRecordingRef) { recorder.reclaim(ref) }

    /// Synchronously drains one meter cycle from the active capture graph (used by unit tests).
    func pumpAudioForTesting() {
        publishAudio()
    }

    private func updateCaptureTruth() {
        if !micAuthorized, graph?.isRunning == true {
            let status = backend.microphoneAuthorizationStatus()
            if status == .denied || status == .restricted {
                stopAudioCapture()
                return
            }
            micAuthorized = status == .authorized
        }
        let micCapturing = graph?.isRunning == true && !isMicMuted && !isYieldedForContention && micAuthorized
        let cameraSending = cameraSensor.isCapturing
        guard captureTruth.micCapturing != micCapturing || captureTruth.cameraSending != cameraSending else { return }
        captureTruth.micCapturing = micCapturing
        captureTruth.cameraSending = cameraSending
        if !micCapturing { lastUserLevel = 0 }
        onCaptureTruthChanged?(captureTruth)
    }

    private func publishAudio() {
        guard let graph else { return }
        guard graph.isRunning else { stopAudioCapture(); return }
        updateCaptureTruth()
        let input = graph.drainMicrophone(includeRecordingTail: false)
        let output = graph.drainPlayback()
        if shouldWriteUserTrackToDisk {
            for chunk in input.recording { recorder.appendUserPCM16k(chunk) }
        }
        publishPlayback(output.advances, recording: output.recording)
        for unit in input.live where self.graph === graph && captureTruth.micCapturing {
            if captureMode == .ambientRAMOnly && ambientCatchUpEnabled {
                ambientBuffer.appendPCM16LE(unit)
            }
            onCapturedAudioUnit?(unit)
        }
        lastUserLevel = captureTruth.micCapturing ? input.rms : 0
        onWaveSample?(WaveLevelSample(you: lastUserLevel, model: output.rms, overlap: lastUserLevel > 0.02 && output.rms > 0.02))
    }

    private func publishPlayback(_ advances: [PlaybackRingBuffer.Advance], recording: Data?) {
        if shouldWriteModelTrackToDisk, let recording, !recording.isEmpty {
            recorder.appendModelPCM24k(recording)
        }
        for (seq, epoch, frames) in advances { onPlayedFramesAdvanced?(seq, epoch, frames) }
    }

    isolated deinit {
        meter?.cancel()
        graph?.stop()
        cameraSensor.stop()
        backend.stopRouteObserving()
        contentionMonitor.stopObserving()
        ambientBuffer.clear()
    }

    private enum CaptureError: LocalizedError {
        case routeObserver, routeInterruptedCapture, microphonePermission

        var errorDescription: String? {
            switch self {
            case .routeObserver: MediaL10n.string("无法监听音频输出设备切换，请重新启动应用。")
            case .routeInterruptedCapture: MediaL10n.string("音频输出已切换到扬声器，麦克风保持暂停。")
            case .microphonePermission: MediaL10n.string("无法访问麦克风，请在「系统设置 → 隐私与安全性 → 麦克风」中授权。")
            }
        }
    }
}
