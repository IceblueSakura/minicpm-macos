import Foundation
import MiniCPMDuplexCore
import Observation

@MainActor
@Observable
final class SimulatedReplayController {
    private(set) var progress: RecordingPlaybackProgress?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var anchor: ContinuousClock.Instant?
    @ObservationIgnored private var baseElapsed: Double = 0

    func toggle(_ ref: DualTrackRecordingRef) {
        let current = progress?.recordingID == ref.id ? progress : nil
        let shouldPlay = current?.isPlaying != true
        let position = if let current, current.elapsedSeconds < current.durationSeconds || !shouldPlay { measuredElapsed }
                       else { 0.0 }
        seek(to: position, for: ref, startPlaying: shouldPlay)
    }

    func seek(to seconds: Double, for ref: DualTrackRecordingRef, startPlaying: Bool? = nil) {
        let shouldPlay = startPlaying ?? (progress?.isPlaying == true)
        let duration = Double(max(0, ref.durationSeconds))
        let target = min(duration, max(0, seconds.isNaN ? 0 : seconds))
        timerTask?.cancel()
        timerTask = nil
        baseElapsed = target
        let playing = shouldPlay && target < duration
        anchor = playing ? .now : nil
        progress = .init(recordingID: ref.id, isPlaying: playing, elapsedSeconds: target, durationSeconds: duration)
        if playing { runTimer() }
    }

    func stop() {
        timerTask?.cancel()
        timerTask = nil
        anchor = nil
        progress = nil
    }

    private var measuredElapsed: Double {
        guard let anchor else { return progress?.elapsedSeconds ?? 0 }
        let delta = anchor.duration(to: .now).components
        return baseElapsed + Double(delta.seconds) + Double(delta.attoseconds) / 1e18
    }

    private func runTimer() {
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, let current = progress, current.isPlaying else { return }
                let elapsed = min(current.durationSeconds, measuredElapsed)
                let playing = elapsed < current.durationSeconds
                progress = .init(recordingID: current.recordingID, isPlaying: playing, elapsedSeconds: elapsed,
                                 durationSeconds: current.durationSeconds)
                if !playing {
                    anchor = nil
                    timerTask = nil
                    return
                }
            }
        }
    }
}
