@testable import ClaudeMeterCore
import XCTest

final class FormattingTests: XCTestCase {
    func testPercentRounds() {
        XCTAssertEqual(Formatting.percent(0), "0%")
        XCTAssertEqual(Formatting.percent(37.4), "37%")
        XCTAssertEqual(Formatting.percent(37.6), "38%")
        XCTAssertEqual(Formatting.percent(100), "100%")
    }

    func testShortModelTrimsTheClaudePrefixOnly() {
        XCTAssertEqual(Formatting.shortModel("claude-opus-4-8"), "opus-4-8")
        XCTAssertEqual(Formatting.shortModel("gpt-5.1-codex"), "gpt-5.1-codex")
        XCTAssertEqual(Formatting.shortModel("my-claude-model"), "my-claude-model")
        XCTAssertEqual(Formatting.shortModel("claude-"), "")
    }

    func testCountdownFormats() {
        XCTAssertEqual(Formatting.countdown(0), "now")
        XCTAssertEqual(Formatting.countdown(-5), "now")
        XCTAssertEqual(Formatting.countdown(8), "8s")
        XCTAssertEqual(Formatting.countdown(47 * 60), "47m")
        XCTAssertEqual(Formatting.countdown(8000), "2h13m")
        XCTAssertEqual(Formatting.countdown(2 * 3600), "2h0m")
        XCTAssertEqual(Formatting.countdown(23 * 3600 + 59 * 60), "23h59m")
        XCTAssertEqual(Formatting.countdown(24 * 3600), "1d0h")
        XCTAssertEqual(Formatting.countdown(6 * 86400 + 21 * 3600 + 30 * 60), "6d21h")
    }

    func testBucketRemainingAndReset() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let bucket = UsageBucket(
            utilization: 63,
            resetsAt: now.addingTimeInterval(8000),
        )
        XCTAssertEqual(bucket.percentRemaining, 37)
        XCTAssertEqual(bucket.timeUntilReset(now: now), 8000)
        XCTAssertEqual(try Formatting.countdown(XCTUnwrap(bucket.timeUntilReset(now: now))), "2h13m")
    }

    func testUtilizationClamped() {
        XCTAssertEqual(UsageBucket(utilization: 140, resetsAt: nil).utilization, 100)
        XCTAssertEqual(UsageBucket(utilization: -5, resetsAt: nil).percentRemaining, 100)
    }

    func testTokenCount() {
        XCTAssertEqual(Formatting.tokenCount(999), "999")
        XCTAssertEqual(Formatting.tokenCount(1_500), "1.5K")
        XCTAssertEqual(Formatting.tokenCount(28_046), "28K")
        XCTAssertEqual(Formatting.tokenCount(1_250_000), "1.2M") // %.1f rounds half-to-even
        XCTAssertEqual(Formatting.tokenCount(1_300_000), "1.3M")
    }
}

extension FormattingTests {
    func testUSDRoundsHalfUpToMatchTheInvoice() throws {
        // NumberFormatter defaults to half-even, which would give $0.02 / $0.12.
        XCTAssertEqual(try Formatting.usd(XCTUnwrap(Decimal(string: "0.025"))), "$0.03")
        XCTAssertEqual(try Formatting.usd(XCTUnwrap(Decimal(string: "0.125"))), "$0.13")
    }

    func testUSDNeverShowsRealSpendAsZero() throws {
        // Sub-cent days are normal — the API reports cents to 4 decimal places.
        XCTAssertEqual(try Formatting.usd(XCTUnwrap(Decimal(string: "0.004"))), "<$0.01")
        XCTAssertEqual(try Formatting.usd(XCTUnwrap(Decimal(string: "-0.001"))), "-<$0.01")
        XCTAssertEqual(Formatting.usd(0), "$0.00")
    }

    func testUSDDistinguishesAbsentDataFromZero() {
        XCTAssertEqual(Formatting.usd(nil), "—")
        XCTAssertEqual(Formatting.usd(Decimal(0)), "$0.00")
    }

    func testPerHourRate() {
        XCTAssertEqual(Formatting.perHour(0.42), "0.4%/hr")
        XCTAssertEqual(Formatting.perHour(7.26), "7.3%/hr")
        XCTAssertEqual(Formatting.perHour(23.4), "23%/hr")
    }
}
