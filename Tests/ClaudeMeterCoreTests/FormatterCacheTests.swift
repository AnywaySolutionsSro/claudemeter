@testable import ClaudeMeterCore
import Foundation
import Synchronization
import Testing

struct FormatterCacheTests {
    /// Counts how many formatters the cache had to build.
    private final class Builds: Sendable {
        let count = Mutex(0)
        func bump() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    private func cache(_ builds: Builds, limit: Int = 8) -> FormatterCache<String, DateFormatter> {
        FormatterCache(limit: limit) { pattern in
            builds.bump()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = pattern
            return formatter
        }
    }

    private let date = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC

    @Test func buildsOncePerKeyAndReusesIt() {
        let builds = Builds()
        let formatters = cache(builds)
        let first = formatters.format("HH:mm") { $0.string(from: date) }
        let second = formatters.format("HH:mm") { $0.string(from: date) }
        #expect(first == "08:00")
        #expect(second == "08:00")
        #expect(builds.value == 1)
    }

    @Test func eachKeyGetsItsOwnFormatter() {
        let builds = Builds()
        let formatters = cache(builds)
        #expect(formatters.format("HH:mm") { $0.string(from: date) } == "08:00")
        #expect(formatters.format("d MMM") { $0.string(from: date) } == "15 Jan")
        #expect(formatters.format("HH:mm") { $0.string(from: date) } == "08:00")
        #expect(builds.value == 2)
    }

    @Test func staysBoundedByItsLimit() {
        let builds = Builds()
        let formatters = cache(builds, limit: 2)
        for pattern in ["H", "HH", "HH:mm", "H"] {
            _ = formatters.format(pattern) { $0.string(from: date) }
        }
        // The third key overflowed the limit and emptied the cache, so "H" is rebuilt.
        #expect(builds.value == 4)
    }

    @Test func isSafeToUseFromManyTasks() async {
        let builds = Builds()
        let formatters = cache(builds)
        let results = await withTaskGroup(of: String.self) { group in
            for index in 0 ..< 200 {
                let pattern = index.isMultiple(of: 2) ? "HH:mm" : "d MMM"
                group.addTask { formatters.format(pattern) { $0.string(from: date) } }
            }
            return await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(results == ["08:00", "15 Jan"])
        #expect(builds.value == 2)
    }

    /// Reused formatters are keyed by time zone, so interleaving zones never leaks one
    /// zone's clock into another's.
    @Test func formattingKeepsTimeZonesApart() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let posix = Locale(identifier: "en_US_POSIX")
        let clock = { (zone: TimeZone) in
            Formatting.clockTime(date, style: .twentyFour, timeZone: zone, locale: posix)
        }
        #expect(clock(utc) == "08:00")
        #expect(clock(tokyo) == "17:00")
        #expect(clock(utc) == "08:00")
    }

    /// One currency formatter per code and exponent: a cached USD one must not render EUR.
    @Test func currenciesDoNotShareAFormatter() throws {
        #expect(try Formatting.usd(#require(Decimal(string: "0.025"))) == "$0.03")
        #expect(Formatting.money(Money(amountMinor: 7509, currency: "EUR", exponent: 2)) == "€75.09")
        #expect(Formatting.money(Money(amountMinor: 7509, currency: "JPY", exponent: 0)) == "¥7,509")
        #expect(try Formatting.usd(#require(Decimal(string: "1234.5"))) == "$1,234.50")
    }
}
