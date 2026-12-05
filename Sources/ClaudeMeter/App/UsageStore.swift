import ClaudeMeterCore
import Foundation
import SwiftUI

/// Events worth reacting to (notifications, Shortcut hooks), emitted on each refresh.
enum UsageEvent {
    case crossedThreshold(Double, window: LimitWindow, etaToReset: TimeInterval?)
    case reset(LimitWindow)
    case extraUsage(ExtraUsageAlert, ExtraUsage)
}

/// Observable view-model that polls the usage API and publishes the latest snapshot plus
/// derived state (history, burn rate, pace). Throttle (≤ 1 call / 30 s), `Retry-After`
/// backoff and the sign-out generation are `PollGate`'s; the last good body is cached on
/// disk (`ResponseCache`) so a launch or a 429 still shows a reading.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusNote: String?
    @Published private(set) var lastUpdated: Date?
    /// Throttle, backoff, in-flight and sign-out generation (`PollGate`).
    @Published private(set) var gate: PollGate
    var isLoading: Bool { gate.isLoading }

    @Published private(set) var history: [UsageSample] = []
    @Published private(set) var burnEstimate: BurnEstimate?
    @Published private(set) var paceRatio: Double?

    /// Fired once per refresh with every threshold crossing and reset detected in it, so
    /// the app can notify / run Shortcuts — and collapse several crossings into one.
    var onEvents: (([UsageEvent]) -> Void)?

    /// Fired when the OAuth session is irrecoverably dead (refresh token rejected, or the API
    /// keeps 401-ing a fresh token). The app flips to the signed-out UI instead of silently
    /// showing the stale cached reading forever.
    var onAuthExpired: (() -> Void)?

    let refreshInterval: TimeInterval
    let minFetchInterval: TimeInterval

    private let client: UsageClient
    private let decoder = UsageResponseDecoder()
    private var timer: Timer?
    /// Events only fire once we've seen a live reading this session, so the (possibly stale)
    /// on-disk cache never triggers spurious notifications on launch.
    private var hasLiveBaseline = false
    /// Consecutive auth-fatal refresh outcomes. A lone 401/403 on the undocumented endpoints
    /// can be a transient server flake, so the session is only declared dead — signing the
    /// user out and dropping their tokens — after two independent refresh cycles agree.
    private var consecutiveAuthFailures = 0
    /// Extra-usage alert state. Deliberately in memory only: the first reading of every
    /// run re-seeds it from the live figure (see `ExtraUsageAlerts.advance`), which is
    /// both simpler and more correct than persisting a set that a month boundary can
    /// silently invalidate. Only ever fed live readings, so the launch-time on-disk
    /// cache can never seed it.
    private var extraUsageState = ExtraUsageAlerts.State()

    init(client: UsageClient, refreshInterval: TimeInterval = 300, minFetchInterval: TimeInterval = 30) {
        self.client = client
        self.refreshInterval = refreshInterval
        self.minFetchInterval = minFetchInterval
        gate = PollGate(minInterval: minFetchInterval)
        loadCachedSnapshot()
        history = UsageHistory.load()
        recompute(now: Date())
    }

    func start() {
        guard timer == nil else { return }
        Task { await refresh(force: true) }
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Sign-out: forget everything, on disk too, so neither this run nor the next
    /// launch shows the previous account's reading or pace. A fetch still in flight is
    /// orphaned (`PollGate.reset`): its result never lands, nor reaches the cache.
    func clear() {
        stop()
        gate.reset()
        snapshot = nil
        lastUpdated = nil
        errorMessage = nil
        statusNote = nil
        burnEstimate = nil
        paceRatio = nil
        history = []
        hasLiveBaseline = false
        consecutiveAuthFailures = 0
        extraUsageState = ExtraUsageAlerts.State()
        ResponseCache.remove()
        UsageHistory.clear()
    }

    /// The reading auto-resume may compare against to detect a refill: a live one,
    /// or a cached one young enough to be trusted as a baseline (an update relaunch,
    /// a quick restart). A days-old cache would make the first
    /// live fetch look like a refill and burn the refill cooldown for nothing.
    var snapshotForRefillDetection: UsageSnapshot? {
        guard let snapshot else { return nil }
        if hasLiveBaseline { return snapshot }
        return Date().timeIntervalSince(snapshot.fetchedAt) < Self.cachedBaselineMaxAge ? snapshot : nil
    }

    private static let cachedBaselineMaxAge: TimeInterval = 5 * 60 * 60

    func refresh(force: Bool = false) async {
        let now = Date()
        guard gate.allows(now: now, force: force) else { return }
        let ticket = gate.begin(now: now)
        let result: Result<UsageClient.Reading, Error>
        do {
            result = try await .success(client.fetch())
        } catch {
            result = .failure(error)
        }
        // Signed out while the request was in flight: drop it, cache included.
        guard gate.end(ticket) else { return }
        switch result {
        case let .success(reading): apply(reading, now: now)
        case let .failure(error): handle(error)
        }
    }

    private func apply(_ reading: UsageClient.Reading, now: Date) {
        let fresh = reading.snapshot
        ResponseCache.write(reading.body)
        let previous = snapshot
        snapshot = fresh
        lastUpdated = Date()
        errorMessage = nil
        statusNote = nil
        gate.succeeded()
        consecutiveAuthFailures = 0

        if let sample = fresh.sample(at: now) {
            history = UsageHistory.record(sample, to: history)
        }
        recompute(now: now)
        detectExtraUsage(current: fresh)
        if hasLiveBaseline {
            detectEvents(previous: previous, current: fresh, now: now)
        }
        hasLiveBaseline = true
    }

    private func handle(_ error: Error) {
        switch error {
        case let UsageError.rateLimited(retryAfter):
            gate.backOff(retryAfter: retryAfter, fallback: Self.rateLimitFallback, now: Date())
            present(UsageError.rateLimited(retryAfter: retryAfter).errorDescription ?? "Rate limited.")
        case UsageError.sessionExpired, AuthError.notAuthenticated:
            consecutiveAuthFailures += 1
            if consecutiveAuthFailures >= 2 {
                // Confirmed dead. Drop the stale reading here too (not only via the app's
                // signed-out wiring) so no path can keep rendering it.
                snapshot = nil
                lastUpdated = nil
                errorMessage = UsageError.sessionExpired.errorDescription
                statusNote = nil
                onAuthExpired?()
            } else {
                present(UsageError.sessionExpired.errorDescription ?? "Session expired.")
            }
        default:
            present((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Backoff after a 429 that came without a `Retry-After`.
    private static let rateLimitFallback: TimeInterval = 120

    private func recompute(now: Date) {
        burnEstimate = BurnRate.estimate(samples: history, now: now)
        paceRatio = UsageInsights.paceRatio(history: history, burn: burnEstimate)
    }

    /// Emit threshold/reset events — only once a real prior reading exists (so a cold launch
    /// at already-high usage doesn't fire spurious nudges).
    private func detectEvents(previous: UsageSnapshot?, current: UsageSnapshot, now: Date) {
        let events: [UsageEvent] = LimitEvents.detect(previous: previous, current: current, now: now).map { event in
            switch event {
            case let .reset(window): .reset(window)
            case let .crossed(threshold, window, eta): .crossedThreshold(threshold, window: window, etaToReset: eta)
            }
        }
        if !events.isEmpty { onEvents?(events) }
    }

    /// Extra-usage threshold alerts.
    ///
    /// The state carries its own baseline — the last reading that parsed — rather than
    /// taking one from the previous snapshot. Two things fall out of that: the
    /// (possibly days-old) on-disk cache can never act as a baseline, since only live
    /// readings are ever folded in; and a poll whose `spend` block failed to parse is a
    /// gap rather than a fresh start, so it cannot silently swallow the next real
    /// crossing.
    private func detectExtraUsage(current: UsageSnapshot) {
        let outcome = ExtraUsageAlerts.advance(extraUsageState, with: current.extraUsage)
        extraUsageState = outcome.state
        guard let usage = current.extraUsage, !outcome.fire.isEmpty else { return }
        onEvents?(outcome.fire.map { .extraUsage($0, usage) })
    }

    private func present(_ message: String) {
        if snapshot == nil {
            errorMessage = message
            statusNote = nil
        } else {
            statusNote = message
            errorMessage = nil
        }
    }

    private func loadCachedSnapshot() {
        guard let data = ResponseCache.read() else { return }
        let date = ResponseCache.modificationDate() ?? Date()
        if let cached = try? decoder.decode(data, fetchedAt: date) {
            snapshot = cached
            lastUpdated = date
        }
    }
}
