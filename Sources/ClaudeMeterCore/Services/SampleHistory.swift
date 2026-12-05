import Foundation

/// The recording rule both tools' histories share (`history.json`, `codex-history.json`):
/// a changed figure is always recorded, an unchanged one at most every
/// `unchangedSpacing`, and only the newest `maxSamples` are kept.
public enum SampleHistory {
    /// Retention of either history file.
    public static let maxSamples = 4000
    /// An unchanged figure is recorded at most this often: recording every poll filled
    /// Claude's history with identical points (2,022 of 2,284 consecutive pairs).
    public static let unchangedSpacing: TimeInterval = 5 * 60

    /// `history` plus `sample`, unless it is not newer than the last sample or repeats
    /// it too soon (`isRepeat`); trimmed to `maxSamples`. `history` is oldest first.
    public static func recording(_ sample: UsageSample, to history: [UsageSample]) -> [UsageSample] {
        if let last = history.last, sample.timestamp <= last.timestamp || isRepeat(sample, of: last) {
            return history
        }
        return appending([sample], to: history)
    }

    /// `existing` plus `new`, keeping only the newest `cap` samples.
    public static func appending(_ new: [UsageSample], to existing: [UsageSample],
                                 cap: Int = maxSamples) -> [UsageSample] {
        guard !new.isEmpty else { return existing }
        return Array((existing + new).suffix(cap))
    }

    /// The same figures as the last sample, too soon after it to be worth a point.
    static func isRepeat(_ sample: UsageSample, of last: UsageSample?) -> Bool {
        guard let last else { return false }
        return sample.timestamp.timeIntervalSince(last.timestamp) < unchangedSpacing
            && sample.tracksSession == last.tracksSession
            && sample.sessionUtilization == last.sessionUtilization
            && sample.weeklyUtilization == last.weeklyUtilization
    }
}
