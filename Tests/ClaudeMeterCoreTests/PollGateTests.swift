@testable import ClaudeMeterCore
import Foundation
import Testing

/// The throttle / backoff / in-flight / generation rules every polling store shares.
struct PollGateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func later(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    @Test func aFreshGateAllowsAFetch() {
        #expect(PollGate(minInterval: 30).allows(now: now))
    }

    @Test func attemptsAreThrottledUnlessForced() {
        var gate = PollGate(minInterval: 30)
        let ticket = gate.begin(now: now)
        _ = gate.end(ticket)
        #expect(!gate.allows(now: later(29)))
        #expect(gate.allows(now: later(29), force: true))
        #expect(gate.allows(now: later(30)))
    }

    @Test func oneFetchAtATimeEvenWhenForced() {
        var gate = PollGate(minInterval: 30)
        let ticket = gate.begin(now: now)
        #expect(gate.isLoading)
        #expect(!gate.allows(now: later(60), force: true))
        let applies = gate.end(ticket)
        #expect(applies)
        #expect(!gate.isLoading)
    }

    @Test func aBackoffBlocksEvenAForcedFetchUntilItEnds() {
        var gate = PollGate(minInterval: 30)
        gate.backOff(retryAfter: 120, now: now)
        #expect(!gate.allows(now: later(119), force: true))
        #expect(gate.allows(now: later(120), force: true))
        gate.backOff(retryAfter: 120, now: now)
        gate.succeeded()
        #expect(gate.allows(now: later(1), force: true))
    }

    @Test func retryAfterIsClampedAndAMissingOneUsesTheFallback() {
        var gate = PollGate(minInterval: 30)
        gate.backOff(retryAfter: .infinity, now: now)
        #expect(gate.backoffUntil == later(RetryAfter.defaultDelay))
        gate.backOff(retryAfter: 1e9, now: now)
        #expect(gate.backoffUntil == later(RetryAfter.maximumDelay))
        gate.backOff(retryAfter: 0.01, now: now)
        #expect(gate.backoffUntil == later(RetryAfter.minimumDelay))
        gate.backOff(retryAfter: nil, fallback: 120, now: now)
        #expect(gate.backoffUntil == later(120))
        gate.backOff(retryAfter: nil, now: now)
        #expect(gate.backoffUntil == later(RetryAfter.defaultDelay))
    }

    @Test func anUnusableRetryAfterUsesTheStoresOwnFallback() {
        // A header that parses but can't be used (inf, NaN, ≤ 0) is the same as none:
        // the store's no-header delay applies, not the generic 60 s.
        var gate = PollGate(minInterval: 30)
        for unusable in [TimeInterval.infinity, -.infinity, .nan, 0, -5] {
            gate.backOff(retryAfter: unusable, fallback: 120, now: now)
            #expect(gate.backoffUntil == later(120))
        }
        gate.backOff(retryAfter: 30, fallback: 120, now: now)
        #expect(gate.backoffUntil == later(30))
    }

    @Test func aFixedBackoffIsUsedAsGiven() {
        var gate = PollGate(minInterval: 30)
        gate.backOff(for: 600, now: now)
        #expect(gate.backoffUntil == later(600))
    }

    @Test func aResetOrphansTheFetchInFlight() {
        // Signed out mid-fetch: the old result must not land, and the next sign-in's
        // fetch must not wait for the orphan or be throttled by it.
        var gate = PollGate(minInterval: 30)
        let orphan = gate.begin(now: now)
        gate.backOff(retryAfter: 600, now: now)
        gate.reset()
        #expect(!gate.isCurrent(orphan))
        #expect(gate.allows(now: later(1)))

        let fresh = gate.begin(now: later(1))
        let orphanApplies = gate.end(orphan)
        #expect(!orphanApplies)
        #expect(gate.isLoading) // the orphan didn't end the new fetch
        let freshApplies = gate.end(fresh)
        #expect(freshApplies)
        #expect(!gate.isLoading)
    }
}
