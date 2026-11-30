import Foundation
import CoreMedia

/// Deep module tracking continuous recording timestamps across Pause / Resume cycles
/// so exported video and GIF timelines have no frozen gaps.
public struct RecordingTimeline: Sendable {
    public private(set) var isPaused: Bool = false
    private var startPTS: CMTime?
    private var pauseBeganPTS: CMTime?
    private var totalPausedDuration: CMTime = .zero
    private var lastAdjustedPTS: CMTime = .zero

    public init() {}

    public mutating func reset() {
        isPaused = false
        startPTS = nil
        pauseBeganPTS = nil
        totalPausedDuration = .zero
        lastAdjustedPTS = .zero
    }

    /// Marks the timeline as paused. The exact pause boundary is anchored to the next incoming frame PTS
    /// (or the last seen adjusted PTS if resumed before another frame arrives).
    public mutating func pause() {
        guard !isPaused else { return }
        isPaused = true
        pauseBeganPTS = nil
    }

    public mutating func resume() {
        guard isPaused else { return }
        isPaused = false
    }

    /// Processes an incoming raw sample buffer PTS and returns the contiguous adjusted PTS to write,
    /// or `nil` if the frame should be dropped because recording is currently paused.
    public mutating func processFramePTS(_ rawPTS: CMTime) -> CMTime? {
        guard rawPTS.isValid && !rawPTS.isIndefinite else { return nil }

        if isPaused {
            if pauseBeganPTS == nil {
                pauseBeganPTS = rawPTS
            }
            return nil
        }

        if let pauseStart = pauseBeganPTS {
            let delta = CMTimeSubtract(rawPTS, pauseStart)
            if delta.isValid && CMTimeCompare(delta, .zero) > 0 {
                totalPausedDuration = CMTimeAdd(totalPausedDuration, delta)
            }
            pauseBeganPTS = nil
        }

        if startPTS == nil {
            startPTS = rawPTS
        }

        let base = startPTS ?? rawPTS
        let elapsed = CMTimeSubtract(rawPTS, base)
        let adjusted = CMTimeSubtract(elapsed, totalPausedDuration)

        if CMTimeCompare(adjusted, .zero) < 0 {
            return nil
        }

        // Ensure strictly non-decreasing timestamps for AVAssetWriter.
        if CMTimeCompare(adjusted, lastAdjustedPTS) < 0 {
            return nil
        }

        lastAdjustedPTS = adjusted
        return adjusted
    }

    public var recordedDurationSeconds: TimeInterval {
        let secs = CMTimeGetSeconds(lastAdjustedPTS)
        return secs.isFinite && secs > 0 ? secs : 0
    }

    /// Formats a duration in seconds as `MM:SS` or `MM:SS.d`.
    public static func formatDuration(_ seconds: TimeInterval, includeTenths: Bool = false) -> String {
        let clamped = max(0, seconds)
        let totalSeconds = Int(clamped)
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        if includeTenths {
            let tenths = Int((clamped - floor(clamped)) * 10)
            return String(format: "%02d:%02d.%d", minutes, secs, tenths)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

public struct TrimRange: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval, totalDuration: TimeInterval, minLength: TimeInterval = 0.2) {
        let safeTotal = max(minLength, totalDuration)
        let clampedStart = min(max(0, start), max(0, safeTotal - minLength))
        let clampedEnd = min(max(clampedStart + minLength, end), safeTotal)
        self.start = clampedStart
        self.end = clampedEnd
    }

    public var duration: TimeInterval {
        max(0, end - start)
    }

    public func isFullRange(totalDuration: TimeInterval, tolerance: TimeInterval = 0.05) -> Bool {
        start <= tolerance && abs(end - totalDuration) <= tolerance
    }
}
