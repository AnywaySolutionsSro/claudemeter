import Foundation

/// What the dropdown's insight lines and sparkline need from a usage history: the
/// burn rate, the pace against the user's usual, the current window's trend and the
/// session windows maxed this week. Computed once when the history changes (both
/// tools publish one), never per view body — the dropdown re-renders every second.
public struct UsageInsights: Equatable, Sendable {
    public let burn: BurnEstimate?
    /// Current burn relative to the typical one (2.1 == 2.1× as fast), when known.
    public let paceRatio: Double?
    /// The current window's readings, oldest first, for the sparkline.
    public let trend: [Double]
    /// Session windows that reached `UsageStats.maxedWindows`' threshold in the last week.
    public let maxedThisWeek: Int

    public static let empty = UsageInsights(burn: nil, paceRatio: nil, trend: [], maxedThisWeek: 0)

    public init(burn: BurnEstimate?, paceRatio: Double?, trend: [Double], maxedThisWeek: Int) {
        self.burn = burn
        self.paceRatio = paceRatio
        self.trend = trend
        self.maxedThisWeek = maxedThisWeek
    }

    static let week: TimeInterval = 7 * 24 * 3600

    /// Everything the insight lines show, from `history` (oldest first) at `now`.
    public static func compute(history: [UsageSample], now: Date) -> UsageInsights {
        let burn = BurnRate.estimate(samples: history, now: now)
        return UsageInsights(
            burn: burn,
            paceRatio: paceRatio(history: history, burn: burn),
            trend: UsageStats.currentWindowTrend(samples: history),
            maxedThisWeek: UsageStats.maxedWindows(samples: history, since: now.addingTimeInterval(-week)),
        )
    }

    /// History shorter than this is no "usual pace" to compare against: a first
    /// half-hour's median rate reads as a meaningless "0.0× your usual pace".
    public static let paceBaselineSpan: TimeInterval = 24 * 3600

    /// Current burn relative to the typical one, or `nil` while there is no baseline:
    /// under `paceBaselineSpan` of history, or no typical rate to divide by.
    public static func paceRatio(history: [UsageSample], burn: BurnEstimate?) -> Double? {
        guard hasPaceBaseline(history) else { return nil }
        return UsageStats.paceRatio(
            current: burn?.percentPerHour ?? 0,
            typical: UsageStats.typicalPercentPerHour(samples: history),
        )
    }

    /// Whether `history` spans at least `paceBaselineSpan`.
    public static func hasPaceBaseline(_ history: [UsageSample]) -> Bool {
        let times = history.map(\.timestamp)
        guard let first = times.min(), let last = times.max() else { return false }
        return last.timeIntervalSince(first) >= paceBaselineSpan
    }
}
