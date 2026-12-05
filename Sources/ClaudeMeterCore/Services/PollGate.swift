import Foundation

/// The bookkeeping every polling store shares (`UsageStore`, `ApiSpendStore`,
/// `CodexLiveLimits`): a minimum gap between attempts, a backoff after a refusal, one
/// fetch at a time, and a generation that a sign-out bumps so a fetch still in flight
/// can't land its result afterwards.
///
/// A store calls `allows` → `begin` → fetch → `end(ticket)`, and applies the result only
/// when `end` returns true.
public struct PollGate: Equatable, Sendable {
    /// Identifies one fetch, and the generation it started in.
    public struct Ticket: Equatable, Sendable {
        let generation: Int
    }

    public let minInterval: TimeInterval
    /// The last *attempt*, not the last success — a failing fetch must still throttle.
    public private(set) var lastAttempt: Date?
    public private(set) var backoffUntil: Date?
    public private(set) var isLoading = false
    private var generation = 0

    public init(minInterval: TimeInterval) {
        self.minInterval = minInterval
    }

    /// May a fetch start now? `force` skips only the throttle — never a backoff the
    /// server asked for, nor a fetch already in flight.
    public func allows(now: Date, force: Bool = false) -> Bool {
        if let backoffUntil, now < backoffUntil { return false }
        if !force, let lastAttempt, now.timeIntervalSince(lastAttempt) < minInterval { return false }
        return !isLoading
    }

    public mutating func begin(now: Date) -> Ticket {
        isLoading = true
        lastAttempt = now
        return Ticket(generation: generation)
    }

    /// The fetch behind `ticket` finished. True when its result may be applied; false
    /// when a `reset` came in between — then the gate is left to the newer fetch.
    public mutating func end(_ ticket: Ticket) -> Bool {
        guard isCurrent(ticket) else { return false }
        isLoading = false
        return true
    }

    public func isCurrent(_ ticket: Ticket) -> Bool {
        ticket.generation == generation
    }

    public mutating func succeeded() {
        backoffUntil = nil
    }

    /// Back off per a server's `Retry-After`, clamped to 1 s…1 h (`RetryAfter.clamped`:
    /// an absurd value never parks polling for days); the store's own `fallback` when
    /// the server sent none — or one that can't be used (non-finite, ≤ 0), which is the
    /// same as none.
    public mutating func backOff(
        retryAfter: TimeInterval?, fallback: TimeInterval = RetryAfter.defaultDelay, now: Date,
    ) {
        let usable = retryAfter.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let delay = usable.map { RetryAfter.clamped($0) } ?? fallback
        backoffUntil = now.addingTimeInterval(delay)
    }

    /// Back off for a delay of our own choosing.
    public mutating func backOff(for delay: TimeInterval, now: Date) {
        backoffUntil = now.addingTimeInterval(delay)
    }

    /// Sign-out / credential removed: forget throttle and backoff, and orphan whatever
    /// is in flight (its `end` returns false).
    public mutating func reset() {
        generation += 1
        lastAttempt = nil
        backoffUntil = nil
        isLoading = false
    }
}
