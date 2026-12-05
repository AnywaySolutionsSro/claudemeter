@testable import ClaudeMeterCore
import Foundation
import Testing

struct ApiSpendSummaryTests {
    private func utc(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
        var components = DateComponents(year: 2026, month: month, day: day, hour: hour)
        components.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: components)!
    }

    private func day(_ month: Int, _ day: Int, _ amount: Decimal, model: String = "claude-opus") -> CostDay {
        CostDay(start: utc(month, day), amountUSD: amount, byModel: [ModelSpend(model: model, amountUSD: amount)])
    }

    private var snapshot: ApiSpendSnapshot {
        ApiSpendSnapshot(days: [
            day(7, 30, 4), day(8, 1, 2), day(8, 2, 3, model: "claude-haiku"),
            day(8, 3, 1, model: "a"), day(8, 4, 1, model: "b"),
        ], fetchedAt: utc(8, 5))
    }

    @Test func carriesTheSnapshotsFiguresForThatMonth() {
        let now = utc(8, 5, hour: 9)
        let summary = ApiSpendSummary(snapshot: snapshot, now: now)
        #expect(summary.monthToDateUSD == snapshot.monthToDateUSD(now: now))
        #expect(summary.previousMonthUSD == snapshot.previousMonthUSD(now: now))
        #expect(summary.monthToDateUSD == 7)
        #expect(summary.previousMonthUSD == 4)
        #expect(summary.topModels == Array(snapshot.byModel(now: now).prefix(3)))
        #expect(summary.topModels.map(\.model) == ["claude-haiku", "claude-opus", "a"])
    }

    @Test func staysCurrentForTheSameReadingWithinTheMonth() {
        let summary = ApiSpendSummary(snapshot: snapshot, now: utc(8, 5, hour: 9))
        #expect(summary.isCurrent(for: snapshot, now: utc(8, 5, hour: 9)))
        #expect(summary.isCurrent(for: snapshot, now: utc(8, 31, hour: 23)))
    }

    @Test func goesStaleWhenTheMonthTurnsOrANewReadingArrives() {
        let summary = ApiSpendSummary(snapshot: snapshot, now: utc(8, 5))
        #expect(!summary.isCurrent(for: snapshot, now: utc(9, 1)))
        let newer = ApiSpendSnapshot(days: snapshot.days, fetchedAt: utc(8, 5, hour: 1))
        #expect(!summary.isCurrent(for: newer, now: utc(8, 5, hour: 2)))
    }
}
