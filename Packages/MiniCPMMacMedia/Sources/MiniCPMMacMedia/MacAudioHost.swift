import AVFoundation
import Foundation
import MiniCPMDuplexCore
import OSLog

/// Owns the capture graph, hardware route policy boundary, and ordinary-session recording.
@MainActor
public final class MacAudioHost: MediaHost {
    public private(set) var captureTruth = HardwareCaptureTruth()
    public private(set) var currentOutputRoute: AudioOutputRoute
    public var onCaptureTruthChanged: (@MainActor (HardwareCaptureTruth) -> Void)?
    public var onRouteTransition: (@MainActor (AudioRouteTransition) -> Void)?
    public var onWaveSample: (@MainActor (WaveLevelSample) -> Void)?
    public var onCapturedAudioUnit: (@MainActor (Data) -> Void)?
    public var onPlayedFramesAdvanced: (@MainActor (UInt64, UInt64, UInt64) -> Void)?

    private let recorder: DualTrackRecorder
    private var graph: AudioEngineGraph?
    private var meter: Task<Void, Never>?
    private var captureGeneration: UInt64 = 0
    private var isMicMuted = false
    private var isTemporary = true
    private var conversationID: UUID?
    private var sessionID: UUID?
    private var micAuthorized = false
    private var lastKnownRoute: AudioOutputRoute
    private static let logger = Logger(subsystem: "com.openbmb.minicpm", category: "MacAudioHost")
    private lazy var routeObserver = CoreAudioRouteObserver { [weak self] snapshot in
        self?.applyRoute(snapshot.route)
    }

    public init(recordingsDirectory: URL, conversationsDirectory: URL? = nil) {
        recorder = DualTrackRecorder(baseDirectory: recordingsDirectory, conversationsDirectory: conversationsDirectory)
        let route = CoreAudioRouteInspector.currentDefaultOutput().route
        currentOutputRoute = route
        lastKnownRoute = route
        routeObserver.startObserving()
    }

    private func refreshRoute() { applyRoute(CoreAudioRouteInspector.currentDefaultOutput().route) }

    private func applyRoute(_ next: AudioOutputRoute) {
        guard next != currentOutputRoute else { return }
        // HAL can briefly report no device while switching: do not lose a prior private route.
        let transition = AudioRouteTransition.classify(from: lastKnownRoute, to: next)
        currentOutputRoute = next
        if next != .unknown { lastKnownRoute = next }
        if case .privateToPublic = transition { flushPlaybackImmediately() }
        onRouteTransition?(transition)
    }

    public func startAudioCapture(isTemporary: Bool) throws {
        try startAudioCapture(isTemporary: isTemporary, conversationID: nil, sessionID: nil)
    }

    public func startAudioCapture(isTemporary: Bool, conversationID: UUID?, sessionID: UUID?) throws {
        if graph?.isRunning == true, self.isTemporary == isTemporary,
           self.conversationID == conversationID, self.sessionID == sessionID { return }
        stopAudioCapture()
        self.isTemporary = isTemporary
        self.conversationID = conversationID
        self.sessionID = sessionID
        try startCaptureGraph(openRecorder: true)
    }

    public func pauseAudioCapture() {
        captureGeneration &+= 1
        meter?.cancel()
        meter = nil
        micAuthorized = false
        if let graph {
            graph.stop()
            flushPlaybackImmediately()
            let recorded = graph.microphone.drain(includeRecordingTail: true).recording
            if !isTemporary { for chunk in recorded { recorder.appendUserPCM16k(chunk) } }
            self.graph = nil
        }
        recorder.pause()
        updateCaptureTruth()
    }

    public func resumeAudioCapture() throws {
        if graph?.isRunning == true { return }
        if !isTemporary && !recorder.hasActiveSession {
            try startCaptureGraph(openRecorder: true)
        } else {
            try startCaptureGraph(openRecorder: false)
            recorder.resume()
        }
    }

    public func stopAudioCapture() {
        captureGeneration &+= 1
        meter?.cancel()
        meter = nil
        micAuthorized = false
        if let graph {
            graph.stop()
            flushPlaybackImmediately()
            let recorded = graph.microphone.drain(includeRecordingTail: true).recording
            if !isTemporary { for chunk in recorded { recorder.appendUserPCM16k(chunk) } }
            self.graph = nil
        }
        recorder.pause()
        updateCaptureTruth()
    }

    private func startCaptureGraph(openRecorder: Bool) throws {
        let generation = captureGeneration
        let status = routeObserver.startObserving()
        guard status == 0 else {
            Self.logger.error("CoreAudio route observer failed with OSStatus \(status, privacy: .public)")
            throw CaptureError.routeObserver
        }
        refreshRoute()
        // A private-to-public refresh can synchronously stop capture through the Core callback.
        guard captureGeneration == generation else { throw CaptureError.routeInterruptedCapture }
        let permission = AVCaptureDevice.authorizationStatus(for: .audio)
        guard permission != .denied, permission != .restricted else { throw CaptureError.microphonePermission }
        if permission == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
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
        let graph = try AudioEngineGraph.start(muted: isMicMuted, records: !isTemporary)
        if openRecorder, !isTemporary {
            do {
                try recorder.begin(isTemporary: false, conversationID: conversationID, sessionID: sessionID)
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
        graph?.playback.enqueue(pcm24k, unitSeq: unitSeq, epoch: epoch)
    }

    public func flushPlaybackImmediately() {
        guard let playback = graph?.playback else { return }
        let final = playback.flush()
        let output = playback.drain()
        publishPlayback(output.advances, recording: output.recording)
        if output.advances.isEmpty, let final {
            onPlayedFramesAdvanced?(final.unitSeq, final.epoch, final.playedFrames)
        }
        let you = captureTruth.micCapturing && graph?.isRunning == true ? lastUserLevel : 0
        onWaveSample?(WaveLevelSample(you: you, model: 0))
    }

    public func finalizeRecording() -> DualTrackRecordingRef? {
        guard !isTemporary else { return nil }
        stopAudioCapture()
        return recorder.finalize()
    }

    public func reclaimRecording(_ ref: DualTrackRecordingRef) { recorder.reclaim(ref) }

    private var lastUserLevel = 0.0

    private func updateCaptureTruth() {
        if !micAuthorized, graph?.isRunning == true {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .denied || status == .restricted {
                stopAudioCapture()
                return
            }
            micAuthorized = status == .authorized
        }
        let micCapturing = graph?.isRunning == true && !isMicMuted && micAuthorized
        guard captureTruth.micCapturing != micCapturing else { return }
        captureTruth.micCapturing = micCapturing
        if !micCapturing { lastUserLevel = 0 }
        onCaptureTruthChanged?(captureTruth)
    }

    private func publishAudio() {
        guard let graph else { return }
        guard graph.isRunning else { stopAudioCapture(); return }
        updateCaptureTruth()
        let input = graph.microphone.drain()
        let output = graph.playback.drain()
        if !isTemporary { for chunk in input.recording { recorder.appendUserPCM16k(chunk) } }
        publishPlayback(output.advances, recording: output.recording)
        for unit in input.live where self.graph === graph && captureTruth.micCapturing { onCapturedAudioUnit?(unit) }
        lastUserLevel = captureTruth.micCapturing ? input.rms : 0
        onWaveSample?(WaveLevelSample(you: lastUserLevel, model: output.rms, overlap: lastUserLevel > 0.02 && output.rms > 0.02))
    }

    private func publishPlayback(_ advances: [PlaybackRingBuffer.Advance], recording: Data?) {
        if !isTemporary, let recording, !recording.isEmpty { recorder.appendModelPCM24k(recording) }
        for (seq, epoch, frames) in advances { onPlayedFramesAdvanced?(seq, epoch, frames) }
    }

    isolated deinit {
        meter?.cancel()
        graph?.stop()
        routeObserver.stop()
    }

    private enum CaptureError: LocalizedError {
        case routeObserver, routeInterruptedCapture, microphonePermission

        var errorDescription: String? {
            switch self {
            case .routeObserver: "无法监听音频输出设备切换，请重新启动应用。"
            case .routeInterruptedCapture: "音频输出已切换到扬声器，麦克风保持暂停。"
            case .microphonePermission: "无法访问麦克风，请在「系统设置 → 隐私与安全性 → 麦克风」中授权。"
            }
        }
    }
}
