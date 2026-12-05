import Foundation

/// The dropdown's API-spend figures, computed once per reading and UTC month instead of
/// on every one-second re-render: month to date, last month, and the top models.
public struct ApiSpendSummary: Equatable, Sendable {
    public let monthToDateUSD: Decimal?
    public let previousMonthUSD: Decimal?
    /// The most expensive models this month, at most `topModelCount`.
    public let topModels: [ModelSpend]
    /// What the figures were computed from, so a cached summary knows when it is outdated.
    private let fetchedAt: Date
    private let month: DateComponents

    public init(snapshot: ApiSpendSnapshot, now: Date, topModelCount: Int = 3) {
        monthToDateUSD = snapshot.monthToDateUSD(now: now)
        previousMonthUSD = snapshot.previousMonthUSD(now: now)
        topModels = Array(snapshot.byModel(now: now).prefix(topModelCount))
        fetchedAt = snapshot.fetchedAt
        month = Self.utcMonth(of: now)
    }

    /// Still right for `snapshot` at `now`: the same reading, in the same UTC month.
    public func isCurrent(for snapshot: ApiSpendSnapshot, now: Date) -> Bool {
        snapshot.fetchedAt == fetchedAt && Self.utcMonth(of: now) == month
    }

    private static func utcMonth(of date: Date) -> DateComponents {
        CostWindow.utcCalendar.dateComponents([.year, .month], from: date)
    }
}
