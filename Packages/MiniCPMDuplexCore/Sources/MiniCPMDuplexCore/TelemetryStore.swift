import Foundation
import Observation

@MainActor
@Observable
public final class TelemetryStore {
    public internal(set) var latestMetrics: LiveUnitMetrics?
    public internal(set) var latestKv: LiveKvTelemetry?
    public internal(set) var lastSummary: LiveSessionSummary?
    public internal(set) var latestTurnMetrics: TurnMetrics?
    public internal(set) var lastTelemetrySource: TelemetrySource?
    public internal(set) var footprint = RuntimeFootprint()
    public internal(set) var telemetryHistory: [TelemetryPoint] = []
    public internal(set) var benchmarks: [String: ModelBenchmarkRecord] = [:]
    public internal(set) var waveSamples: [WaveLevelSample] = []

    @ObservationIgnored var currentMetricsUnit: UInt64?
    @ObservationIgnored var telemetryStart = Date.now
    @ObservationIgnored var livePeakMemoryBytes: UInt64?
    @ObservationIgnored var liveLastRTF: Double?

    public init() {
        self.footprint.appBytes = ProcessFootprintSampler.currentProcessBytes()
    }

    public func refreshAppFootprint() {
        let next = RuntimeFootprint(
            appBytes: ProcessFootprintSampler.currentProcessBytes(),
            helperBytes: footprint.helperBytes
        )
        if footprint != next { footprint = next }
    }

    public func updateFootprint(_ helperBytes: UInt64?, isLiveNonEnded: Bool) {
        let next = RuntimeFootprint(appBytes: ProcessFootprintSampler.currentProcessBytes(), helperBytes: helperBytes)
        if footprint != next { footprint = next }
        if isLiveNonEnded, let helperBytes {
            livePeakMemoryBytes = max(livePeakMemoryBytes ?? helperBytes, helperBytes)
        }
    }

    public func recordTelemetry(
        rtf: Double? = nil,
        tokensPerSec: Double? = nil,
        msUnitWall: Double? = nil,
        memoryBytes: UInt64?,
        pressure: PressureLevel
    ) {
        let now = Date.now
        telemetryHistory.append(
            TelemetryPoint(
                timestamp: now,
                elapsedSeconds: max(0, Int(now.timeIntervalSince(telemetryStart))),
                rtf: rtf,
                tokensPerSec: tokensPerSec,
                msUnitWall: msUnitWall,
                memoryBytes: memoryBytes,
                pressure: pressure
            )
        )
        if telemetryHistory.count > 120 {
            telemetryHistory.removeFirst(telemetryHistory.count - 120)
        }
    }

    public func acceptMetricsUnit(_ seq: UInt64?) -> Bool {
        guard let seq else { return true }
        if let currentMetricsUnit, seq < currentMetricsUnit { return false }
        currentMetricsUnit = seq
        return true
    }

    public func appendWaveSample(_ sample: WaveLevelSample) {
        waveSamples.append(sample)
        if waveSamples.count > 160 {
            waveSamples.removeFirst(waveSamples.count - 160)
        }
    }

    public func resetForNewLiveSession() {
        latestMetrics = nil
        latestKv = nil
        lastSummary = nil
        livePeakMemoryBytes = nil
        liveLastRTF = nil
        currentMetricsUnit = nil
    }

    public func clearForNonLiveSwitch() {
        latestKv = nil
        latestMetrics = nil
        lastSummary = nil
    }

    public func recordLiveClosed(summary: LiveSessionSummary?, selectedModel: ModelProfile, helperBytes: UInt64?) {
        lastSummary = summary
        updateFootprint(helperBytes, isLiveNonEnded: false)
        if let summary {
            let previous = benchmarks[selectedModel.id]
            benchmarks[selectedModel.id] = ModelBenchmarkRecord(
                modelID: selectedModel.id,
                modelName: selectedModel.displayName,
                family: selectedModel.family,
                ttftMs: previous?.ttftMs,
                tokensPerSec: previous?.tokensPerSec,
                firstAudioMs: summary.firstAudioMs,
                rtf: liveLastRTF,
                peakMemoryBytes: livePeakMemoryBytes
            )
        }
    }

    public func recordTurnCompletion(metrics: TurnMetrics, selectedModel: ModelProfile, helperBytes: UInt64?, pressure: PressureLevel) {
        latestTurnMetrics = metrics
        lastTelemetrySource = .turn
        updateFootprint(helperBytes, isLiveNonEnded: false)
        recordTelemetry(tokensPerSec: metrics.tokensPerSec, memoryBytes: helperBytes, pressure: pressure)
        let previous = benchmarks[selectedModel.id]
        benchmarks[selectedModel.id] = ModelBenchmarkRecord(
            modelID: selectedModel.id,
            modelName: selectedModel.displayName,
            family: selectedModel.family,
            ttftMs: metrics.ttftMs,
            tokensPerSec: metrics.tokensPerSec,
            firstAudioMs: previous?.firstAudioMs,
            rtf: previous?.rtf,
            peakMemoryBytes: metrics.peakMemoryBytes
        )
    }

    public func seedSimulationHistory(points: [TelemetryPoint], records: [ModelBenchmarkRecord]) {
        guard telemetryHistory.isEmpty, benchmarks.isEmpty else { return }
        telemetryHistory = Array(points.suffix(120))
        if let first = telemetryHistory.first {
            telemetryStart = first.timestamp.addingTimeInterval(-Double(first.elapsedSeconds))
        }
        benchmarks = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
    }
}
