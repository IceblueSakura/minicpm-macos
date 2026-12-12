import Darwin
import Foundation
import os
import OSLog

/// Supervises the standalone resident `sidelamp-turnbased-helper` subprocess over JSON-lines stdio.
/// Wire JSON encoding/decoding stays strictly inside `App/MiniCPM/Adapter/`.
@MainActor
public final class TurnBasedHelperHost {
    public struct ChatHistoryEntry: Sendable, Equatable {
        public let role: String
        public let content: String

        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public struct LoadModelRequest: Sendable, Equatable {
        public let modelPath: URL
        public let mmprojPath: URL?
        public let nCtx: Int
        public let nGpuLayers: Int
        public let enableLES: Bool
        public let fNocache: String
        public let thinkingKeep: Bool
        public let moeSlotBank: Int?
        public let decodeWindow: Int?
        public let requestID: String?

        public init(
            modelPath: URL,
            mmprojPath: URL? = nil,
            nCtx: Int = 8192,
            nGpuLayers: Int = -1,
            enableLES: Bool = true,
            fNocache: String = "auto",
            thinkingKeep: Bool = true,
            moeSlotBank: Int? = nil,
            decodeWindow: Int? = nil,
            requestID: String? = nil
        ) {
            self.modelPath = modelPath
            self.mmprojPath = mmprojPath
            self.nCtx = nCtx
            self.nGpuLayers = nGpuLayers
            self.enableLES = enableLES
            self.fNocache = fNocache
            self.thinkingKeep = thinkingKeep
            self.moeSlotBank = moeSlotBank
            self.decodeWindow = decodeWindow
            self.requestID = requestID
        }
    }

    public struct GenerateTurnRequest: Sendable, Equatable {
        public let requestID: String
        public let prompt: String
        public let systemPrompt: String?
        public let history: [ChatHistoryEntry]
        public let imagePaths: [String]
        public let imagesBase64: [String]
        public let maxSliceNums: Int?
        public let deepThinking: Bool?
        public let maxTokens: Int
        public let temperature: Double?
        public let recordOCRConfidence: Bool
        public let ocrConfidenceThreshold: Double?

        public init(
            requestID: String,
            prompt: String,
            systemPrompt: String? = nil,
            history: [ChatHistoryEntry] = [],
            imagePaths: [String] = [],
            imagesBase64: [String] = [],
            maxSliceNums: Int? = nil,
            deepThinking: Bool? = nil,
            maxTokens: Int = 2048,
            temperature: Double? = nil,
            recordOCRConfidence: Bool = false,
            ocrConfidenceThreshold: Double? = nil
        ) {
            self.requestID = requestID
            self.prompt = prompt
            self.systemPrompt = systemPrompt
            self.history = history
            self.imagePaths = imagePaths
            self.imagesBase64 = imagesBase64
            self.maxSliceNums = maxSliceNums
            self.deepThinking = deepThinking
            self.maxTokens = maxTokens
            self.temperature = temperature
            self.recordOCRConfidence = recordOCRConfidence
            self.ocrConfidenceThreshold = ocrConfidenceThreshold
        }
    }

    public struct MoEGeometry: Sendable, Equatable {
        public let nLayer: Int
        public let nExpert: Int
        public let nExpertUsed: Int
        public let bytesPerSlot: UInt64
    }

    public struct OCRNumericSpan: Sendable, Equatable {
        public let text: String
        public let utf8Start: Int
        public let utf8End: Int
        public let minProb: Double
        public let lowConfidence: Bool
    }

    public struct ModelLoadedPayload: Sendable, Equatable {
        public let requestID: String?
        public let modelPath: String
        public let nCtx: Int?
        public let hasMMProj: Bool
        public let lesActive: Bool
        public let moeSlotBank: Int?
        public let thinkingKeep: Bool?
        public let supportsThinking: Bool?
        public let loadMs: Double?
        public let footprintBytes: UInt64?
        public let moeGeometry: MoEGeometry?
    }

    public struct TurnCompletionPayload: Sendable, Equatable {
        public let requestID: String
        public let cancelled: Bool
        public let outputTokens: Int?
        public let prefillMs: Double?
        public let visionEncodeMs: Double?
        public let decodeMs: Double?
        public let ttftMs: Double?
        public let tokensPerSec: Double?
        public let peakFootprintBytes: UInt64?
        public let footprintBeforeParkBytes: UInt64?
        public let footprintAfterParkBytes: UInt64?
        public let footprintBytes: UInt64?
        public let parkedExpertMemory: Bool
        public let ocrNumericSpans: [OCRNumericSpan]
    }

    public struct StatusPayload: Sendable, Equatable {
        public let requestID: String?
        public let state: String
        public let modelLoaded: Bool
        public let modelPath: String?
        public let hasMMProj: Bool
        public let lesActive: Bool
        public let moeSlotBank: Int?
        public let nCtx: Int?
        public let activeRequestID: String?
        public let footprintBytes: UInt64?
        public let moeGeometry: MoEGeometry?
    }

    public enum Event: Sendable, Equatable {
        case hello(pid: Int32?, gpuOffload: Bool?, footprintBytes: UInt64?, startup: Bool)
        case loading(stage: String, progress: Double?, requestID: String?)
        case modelLoaded(ModelLoadedPayload)
        case modelUnloaded(requestID: String?, footprintBytes: UInt64?)
        case turnDelta(requestID: String, delta: String, isThinking: Bool)
        case turnCompleted(TurnCompletionPayload)
        case cancelAcked(requestID: String?, footprintBytes: UInt64?)
        case status(StatusPayload)
        case rejected(op: String, requestID: String?, reason: String, footprintBytes: UInt64?)
        case bye(requestID: String?, footprintBytes: UInt64?)
        case reaped(status: Int32, clean: Bool, reason: String?)
        case unresponsive(reason: String)
    }

    public enum Failure: LocalizedError {
        case busy
        case notRunning
        case invalidState
        case invalidPayload
        case backpressure
        case pipeError(Int32)

        public var errorDescription: String? {
            switch self {
            case .busy: AppLS("单工专才模型服务已在运行中。")
            case .notRunning: AppLS("单工专才模型服务尚未启动。")
            case .invalidState: AppLS("当前状态无法执行该模型服务操作。")
            case .invalidPayload: AppLS("模型服务命令内容无效。")
            case .backpressure: AppLS("模型服务命令发送过快，请稍后重试。")
            case .pipeError(let code): AppLS("模型服务通信管道错误（\(code)）。")
            }
        }
    }

    private final class RetainedFileHandle: @unchecked Sendable {
        let handle: FileHandle
        init(_ handle: FileHandle) { self.handle = handle }
    }

    private final class Child {
        let id = UUID()
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let writer = DispatchQueue(label: "sidelamp.turnbased-helper.stdin")
        let timeout: Double
        var writes = 0
        var eof = false
        var bye = false
        var forcedReason: String?
        var exitStatus: Int32?
        var watchdogTask: Task<Void, Never>?
        var watchdogDeadline: ContinuousClock.Instant?
        var watchdogReason: String?
        var readerTask: Task<Void, Never>?

        init(timeout: Double) {
            self.timeout = timeout
        }
    }

    private let log = Logger(subsystem: "MiniCPM", category: "TurnBasedHelperHost")
    private let receive: @MainActor (Event) -> Void
    private let pidLock = OSAllocatedUnfairLock<Int32?>(initialState: nil)
    private var child: Child?

    public var processID: Int32? { child?.process.processIdentifier }
    public var isRunning: Bool { child != nil && child?.exitStatus == nil && child?.forcedReason == nil }

    public init(receive: @escaping @MainActor (Event) -> Void) {
        self.receive = receive
    }

    deinit {
        if let pid = pidLock.withLock({ $0 }) {
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    public static func defaultExecutableURL() -> URL? {
        if let envPath = ProcessInfo.processInfo.environment["SIDELAMP_TURNBASED_HELPER_PATH"], !envPath.isEmpty {
            let envURL = URL(fileURLWithPath: envPath)
            if FileManager.default.isExecutableFile(atPath: envURL.path) {
                return envURL
            }
        }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sidelamp-turnbased-helper")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        return nil
    }

    public func launch(
        executable: URL,
        operationTimeout: Double = 90,
        environmentOverrides: [String: String] = [:]
    ) throws {
        guard child == nil else { throw Failure.busy }
        guard operationTimeout.isFinite, operationTimeout > 0, operationTimeout <= 3600 else {
            throw Failure.invalidState
        }

        let c = Child(timeout: operationTimeout)
        let id = c.id
        let writeFD = c.input.fileHandleForWriting.fileDescriptor
        guard fcntl(writeFD, F_SETNOSIGPIPE, 1) == 0 else {
            throw Failure.pipeError(errno)
        }

        var env = ProcessInfo.processInfo.environment
        if env["LLAMA_MOE_F_NOCACHE"] == nil {
            env["LLAMA_MOE_F_NOCACHE"] = "auto"
        }
        for (key, value) in environmentOverrides {
            env[key] = value
        }

        c.process.executableURL = executable
        c.process.arguments = []
        c.process.environment = env
        c.process.standardInput = c.input
        c.process.standardOutput = c.output
        c.process.standardError = FileHandle.nullDevice
        c.process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor in
                self?.handleProcessExited(id: id, status: status)
            }
        }

        try c.process.run()
        child = c
        let pid = c.process.processIdentifier
        pidLock.withLock { $0 = pid }
        armWatchdog(c, reason: "startup_timeout")

        let retainedRead = RetainedFileHandle(c.output.fileHandleForReading)
        let readFD = retainedRead.handle.fileDescriptor
        c.readerTask = Task.detached { [weak self] in
            defer { _ = retainedRead }
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while !Task.isCancelled {
                let n = Darwin.read(readFD, &chunk, chunk.count)
                if n > 0 {
                    buffer.append(contentsOf: chunk[0..<n])
                    let lines = Self.drainLines(from: &buffer)
                    for line in lines {
                        await self?.handleOutputLine(id: id, lineData: line)
                    }
                } else if n == 0 {
                    if !buffer.isEmpty {
                        let trailing = buffer
                        buffer.removeAll(keepingCapacity: false)
                        await self?.handleOutputLine(id: id, lineData: trailing)
                    }
                    await self?.handleOutputEOF(id: id)
                    return
                } else if errno == EINTR {
                    continue
                } else {
                    await self?.handleOutputEOF(id: id)
                    return
                }
            }
        }
    }

    public func sendHello(requestID: String? = nil) throws {
        var payload: [String: Any] = ["op": "hello"]
        if let requestID { payload["request_id"] = requestID }
        try sendJSON(payload, watchdogReason: "hello_timeout")
    }

    public func loadModel(_ request: LoadModelRequest) throws {
        guard request.modelPath.isFileURL else { throw Failure.invalidPayload }
        var payload: [String: Any] = [
            "op": "load_model",
            "model_path": request.modelPath.path,
            "n_ctx": request.nCtx,
            "n_gpu_layers": request.nGpuLayers,
            "enable_les": request.enableLES,
            "f_nocache": request.fNocache,
            "thinking_keep": request.thinkingKeep,
        ]
        if let mmproj = request.mmprojPath {
            guard mmproj.isFileURL else { throw Failure.invalidPayload }
            payload["mmproj_path"] = mmproj.path
        }
        if let bank = request.moeSlotBank { payload["moe_slot_bank"] = bank }
        if let win = request.decodeWindow { payload["decode_window"] = win }
        if let rid = request.requestID { payload["request_id"] = rid }
        try sendJSON(payload, watchdogReason: "load_model_timeout", timeoutOverride: max(child?.timeout ?? 90, 180))
    }

    public func generateTurn(_ request: GenerateTurnRequest) throws {
        var payload: [String: Any] = [
            "op": "generate_turn",
            "request_id": request.requestID,
            "prompt": request.prompt,
            "max_tokens": request.maxTokens,
            "record_ocr_confidence": request.recordOCRConfidence,
        ]
        if let system = request.systemPrompt, !system.isEmpty {
            payload["system_prompt"] = system
        }
        if !request.history.isEmpty {
            payload["history"] = request.history.map { ["role": $0.role, "content": $0.content] }
        }
        if !request.imagePaths.isEmpty {
            payload["image_paths"] = request.imagePaths
        }
        if !request.imagesBase64.isEmpty {
            payload["images_base64"] = request.imagesBase64
        }
        if let maxSlices = request.maxSliceNums {
            payload["max_slice_nums"] = maxSlices
        }
        if let deepThinking = request.deepThinking {
            payload["deep_thinking"] = deepThinking
        }
        if let temperature = request.temperature {
            payload["temperature"] = temperature
        }
        if let threshold = request.ocrConfidenceThreshold {
            payload["ocr_confidence_threshold"] = threshold
        }
        try sendJSON(payload, watchdogReason: "generate_turn_timeout")
    }

    public func cancelTurn(requestID: String? = nil) throws {
        var payload: [String: Any] = ["op": "cancel_turn"]
        if let requestID { payload["request_id"] = requestID }
        try sendJSON(payload, watchdogReason: "cancel_turn_timeout", timeoutOverride: 15)
    }

    public func unloadModel(requestID: String? = nil) throws {
        var payload: [String: Any] = ["op": "unload_model"]
        if let requestID { payload["request_id"] = requestID }
        try sendJSON(payload, watchdogReason: "unload_model_timeout", timeoutOverride: 30)
    }

    public func getStatus(requestID: String? = nil) throws {
        var payload: [String: Any] = ["op": "get_status"]
        if let requestID { payload["request_id"] = requestID }
        try sendJSON(payload, watchdogReason: nil)
    }

    public func shutdown(requestID: String? = nil) throws {
        var payload: [String: Any] = ["op": "shutdown"]
        if let requestID { payload["request_id"] = requestID }
        try sendJSON(payload, watchdogReason: "shutdown_timeout", timeoutOverride: 15)
    }

    public func terminate() {
        guard let c = child else { return }
        forceKill(c, reason: "terminated")
    }

    // MARK: - Internal Transport & Supervision

    private func writableChild() throws -> Child {
        guard let c = child else { throw Failure.notRunning }
        guard c.forcedReason == nil, c.exitStatus == nil, !c.eof else { throw Failure.invalidState }
        guard c.writes < 16 else { throw Failure.backpressure }
        return c
    }

    private func sendJSON(
        _ object: [String: Any],
        watchdogReason: String?,
        timeoutOverride: Double? = nil
    ) throws {
        let c = try writableChild()
        var body = object
        body["v"] = 1
        var payload = try JSONSerialization.data(withJSONObject: body)
        payload.append(0x0A) // '\n'

        let retainedWrite = RetainedFileHandle(c.input.fileHandleForWriting)
        let fd = retainedWrite.handle.fileDescriptor
        let id = c.id
        let bytes = payload
        c.writes += 1
        c.writer.async { [weak self] in
            defer { _ = retainedWrite }
            let ok = bytes.withUnsafeBytes { buffer -> Bool in
                guard let base = buffer.baseAddress else { return true }
                var offset = 0
                while offset < buffer.count {
                    let n = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    offset += n
                }
                return true
            }
            Task { @MainActor in
                guard let self, let active = self.child, active.id == id else { return }
                active.writes = max(0, active.writes - 1)
                if !ok {
                    self.forceKill(active, reason: "command_pipe_failure")
                }
            }
        }

        if let watchdogReason {
            armWatchdog(c, reason: watchdogReason, seconds: timeoutOverride)
        }
    }

    private nonisolated static func drainLines(from buffer: inout Data) -> [Data] {
        var lines: [Data] = []
        let newline: UInt8 = 0x0A
        var start = buffer.startIndex
        while let idx = buffer[start...].firstIndex(of: newline) {
            var lineEnd = idx
            if lineEnd > start && buffer[buffer.index(before: lineEnd)] == 0x0D {
                lineEnd = buffer.index(before: lineEnd)
            }
            if lineEnd > start {
                lines.append(Data(buffer[start..<lineEnd]))
            }
            start = buffer.index(after: idx)
        }
        if start > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<start)
        }
        return lines
    }

    private func handleOutputLine(id: UUID, lineData: Data) {
        guard let c = child, c.id == id else { return }
        guard let event = Self.decodeEvent(from: lineData) else {
            log.error("TurnBasedHelper emitted malformed JSON line")
            forceKill(c, reason: "invalid_protocol_json")
            return
        }

        switch event {
        case .hello, .modelLoaded, .modelUnloaded, .turnCompleted, .rejected:
            cancelWatchdog(c)
        case .loading, .turnDelta, .cancelAcked:
            // Keep extending watchdog while helper makes live forward progress.
            if let reason = c.watchdogReason {
                armWatchdog(c, reason: reason)
            }
        case .bye:
            c.bye = true
            armWatchdog(c, reason: "reap_timeout", seconds: 10)
        case .status, .reaped, .unresponsive:
            break
        }

        receive(event)
    }

    private func handleOutputEOF(id: UUID) {
        guard let c = child, c.id == id else { return }
        c.eof = true
        settleIfReady(c)
    }

    private func handleProcessExited(id: UUID, status: Int32) {
        guard let c = child, c.id == id else { return }
        c.exitStatus = status
        pidLock.withLock { $0 = nil }
        if !c.eof {
            armWatchdog(c, reason: "pipe_timeout", seconds: 2)
        }
        settleIfReady(c)
    }

    private func settleIfReady(_ c: Child) {
        guard c.eof, let status = c.exitStatus else { return }
        cancelWatchdog(c)
        c.readerTask?.cancel()
        c.readerTask = nil
        let retainedWrite = RetainedFileHandle(c.input.fileHandleForWriting)
        c.writer.async {
            try? retainedWrite.handle.close()
        }
        try? c.output.fileHandleForReading.close()
        child = nil
        pidLock.withLock { $0 = nil }

        let clean = c.forcedReason == nil && c.bye && status == 0
        let reason = c.forcedReason ?? (clean ? nil : "helper_exited_\(status)")
        receive(.reaped(status: status, clean: clean, reason: reason))
    }

    private func armWatchdog(_ c: Child, reason: String, seconds: Double? = nil) {
        let duration = seconds ?? c.timeout
        let deadline = ContinuousClock.now + .nanoseconds(Int64(duration * 1_000_000_000))
        c.watchdogTask?.cancel()
        c.watchdogDeadline = deadline
        c.watchdogReason = reason
        c.watchdogTask = Task { [weak self, weak c] in
            do {
                try await Task.sleep(until: deadline, tolerance: .milliseconds(25), clock: .continuous)
            } catch {
                return
            }
            guard let self, let c, self.child === c, let activeReason = c.watchdogReason else { return }
            c.watchdogDeadline = nil
            c.watchdogReason = nil
            if activeReason == "reap_timeout" {
                self.receive(.unresponsive(reason: c.forcedReason ?? activeReason))
            } else if activeReason == "pipe_timeout", c.exitStatus != nil {
                c.eof = true
                self.settleIfReady(c)
            } else {
                self.forceKill(c, reason: activeReason)
            }
        }
    }

    private func cancelWatchdog(_ c: Child) {
        c.watchdogDeadline = nil
        c.watchdogReason = nil
        c.watchdogTask?.cancel()
        c.watchdogTask = nil
    }

    private func forceKill(_ c: Child, reason: String) {
        guard c.forcedReason == nil, c.exitStatus == nil else { return }
        c.forcedReason = reason
        if c.process.isRunning {
            _ = Darwin.kill(c.process.processIdentifier, SIGKILL)
        }
        armWatchdog(c, reason: "reap_timeout", seconds: 5)
    }

    // MARK: - Wire Decoding (strictly inside App/MiniCPM/Adapter/)

    private static func uint64Value(_ dict: [String: Any], key: String) -> UInt64? {
        if let n = dict[key] as? NSNumber {
            let v = n.int64Value
            return v >= 0 ? UInt64(v) : nil
        }
        return nil
    }

    private static func intValue(_ dict: [String: Any], key: String) -> Int? {
        (dict[key] as? NSNumber)?.intValue
    }

    private static func doubleValue(_ dict: [String: Any], key: String) -> Double? {
        guard let n = dict[key] as? NSNumber else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func boolValue(_ dict: [String: Any], key: String) -> Bool? {
        dict[key] as? Bool
    }

    private static func parseGeometry(_ raw: Any?) -> MoEGeometry? {
        guard let dict = raw as? [String: Any],
              let nLayer = intValue(dict, key: "n_layer"),
              let nExpert = intValue(dict, key: "n_expert"),
              let nUsed = intValue(dict, key: "n_expert_used"),
              let bytes = uint64Value(dict, key: "bytes_per_slot") else { return nil }
        return MoEGeometry(nLayer: nLayer, nExpert: nExpert, nExpertUsed: nUsed, bytesPerSlot: bytes)
    }

    private static func decodeEvent(from data: Data) -> Event? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["event"] as? String else { return nil }
        let footprint = uint64Value(json, key: "footprint_bytes")
        let requestID = json["request_id"] as? String

        switch name {
        case "hello":
            let pid = intValue(json, key: "pid").map(Int32.init(truncatingIfNeeded:))
            return .hello(
                pid: pid,
                gpuOffload: boolValue(json, key: "gpu_offload"),
                footprintBytes: footprint,
                startup: boolValue(json, key: "startup") ?? false
            )

        case "loading":
            let stage = (json["stage"] as? String) ?? "loading"
            return .loading(stage: stage, progress: doubleValue(json, key: "progress"), requestID: requestID)

        case "model_loaded":
            guard let modelPath = json["model_path"] as? String else { return nil }
            return .modelLoaded(ModelLoadedPayload(
                requestID: requestID,
                modelPath: modelPath,
                nCtx: intValue(json, key: "n_ctx"),
                hasMMProj: boolValue(json, key: "has_mmproj") ?? false,
                lesActive: boolValue(json, key: "les_active") ?? false,
                moeSlotBank: intValue(json, key: "moe_slot_bank"),
                thinkingKeep: boolValue(json, key: "thinking_keep"),
                supportsThinking: boolValue(json, key: "supports_thinking"),
                loadMs: doubleValue(json, key: "load_ms"),
                footprintBytes: footprint,
                moeGeometry: parseGeometry(json["moe_geometry"])
            ))

        case "model_unloaded":
            return .modelUnloaded(requestID: requestID, footprintBytes: footprint)

        case "turn_delta":
            guard let reqID = requestID, let delta = json["delta"] as? String else { return nil }
            return .turnDelta(requestID: reqID, delta: delta, isThinking: boolValue(json, key: "is_thinking") ?? false)

        case "turn_completed":
            guard let reqID = requestID else { return nil }
            var spans: [OCRNumericSpan] = []
            if let rawSpans = json["ocr_numeric_spans"] as? [[String: Any]] {
                for item in rawSpans {
                    if let text = item["text"] as? String,
                       let start = intValue(item, key: "utf8_start"),
                       let end = intValue(item, key: "utf8_end"),
                       let minProb = doubleValue(item, key: "min_prob") {
                        spans.append(OCRNumericSpan(
                            text: text,
                            utf8Start: start,
                            utf8End: end,
                            minProb: minProb,
                            lowConfidence: boolValue(item, key: "low_confidence") ?? false
                        ))
                    }
                }
            }
            return .turnCompleted(TurnCompletionPayload(
                requestID: reqID,
                cancelled: boolValue(json, key: "cancelled") ?? false,
                outputTokens: intValue(json, key: "output_tokens"),
                prefillMs: doubleValue(json, key: "prefill_ms"),
                visionEncodeMs: doubleValue(json, key: "vision_encode_ms"),
                decodeMs: doubleValue(json, key: "decode_ms"),
                ttftMs: doubleValue(json, key: "ttft_ms"),
                tokensPerSec: doubleValue(json, key: "tokens_per_sec"),
                peakFootprintBytes: uint64Value(json, key: "peak_footprint_bytes"),
                footprintBeforeParkBytes: uint64Value(json, key: "footprint_before_park_bytes"),
                footprintAfterParkBytes: uint64Value(json, key: "footprint_after_park_bytes"),
                footprintBytes: footprint,
                parkedExpertMemory: boolValue(json, key: "parked_expert_memory") ?? false,
                ocrNumericSpans: spans
            ))

        case "cancel_acked":
            return .cancelAcked(requestID: requestID, footprintBytes: footprint)

        case "status":
            let state = (json["state"] as? String) ?? "unknown"
            return .status(StatusPayload(
                requestID: requestID,
                state: state,
                modelLoaded: boolValue(json, key: "model_loaded") ?? false,
                modelPath: json["model_path"] as? String,
                hasMMProj: boolValue(json, key: "has_mmproj") ?? false,
                lesActive: boolValue(json, key: "les_active") ?? false,
                moeSlotBank: intValue(json, key: "moe_slot_bank"),
                nCtx: intValue(json, key: "n_ctx"),
                activeRequestID: json["active_request_id"] as? String,
                footprintBytes: footprint,
                moeGeometry: parseGeometry(json["moe_geometry"])
            ))

        case "rejected":
            let op = (json["op"] as? String) ?? "unknown"
            let reason = (json["reason"] as? String) ?? "command_rejected"
            return .rejected(op: op, requestID: requestID, reason: reason, footprintBytes: footprint)

        case "bye":
            return .bye(requestID: requestID, footprintBytes: footprint)

        default:
            return nil
        }
    }
}
