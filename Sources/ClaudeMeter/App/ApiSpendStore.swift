import ClaudeMeterCore
import Combine
import Foundation
import OSLog
import WidgetKit

/// Publishes organization API spend to the dropdown and delivers it to the widget.
///
/// Mirrors `UsageStore`, but polls far less often: the Cost API is daily-granularity and
/// trails real usage by ~5 minutes, so anything faster is wasted traffic.
@MainActor
final class ApiSpendStore: ObservableObject {
    private static let log = Logger(subsystem: "com.jakubzak.claudemeter", category: "apispend")

    /// Minimum gap between fetches triggered by opening the dropdown.
    private static let throttle: TimeInterval = 5 * 60
    /// Background refresh cadence.
    private static let tick: TimeInterval = 15 * 60

    @Published private(set) var snapshot: ApiSpendSnapshot?
    /// A hard error with no data behind it.
    @Published private(set) var errorMessage: String?
    /// A note explaining why the figures below it are stale — the data is still shown.
    @Published private(set) var statusNote: String?
    /// When the displayed figures were actually fetched. Never leave this implicit: a
    /// cached snapshot rendered without it reads as current.
    @Published private(set) var lastUpdated: Date?
    /// Throttle, backoff, in-flight and key-removal generation (`PollGate`). Throttles
    /// on the last *attempt*, so a failing fetch can't re-run on every dropdown open.
    @Published private(set) var gate = PollGate(minInterval: ApiSpendStore.throttle)
    var isLoading: Bool { gate.isLoading }
    /// Cached like `AuthModel.state`: the dropdown asks this once a second, and hitting the
    /// Keychain that often is what made macOS prompt repeatedly.
    @Published private(set) var hasKey: Bool

    private let client: CostClient
    private let keys: AdminKeyStore
    /// The dropdown's figures for the current reading and month; not `@Published` — it is
    /// derived on demand and must not trigger a re-render of its own.
    private var cachedSummary: ApiSpendSummary?
    private var timer: Timer?
    /// The time-format setting, stamped into the widget's copy of the data.
    var clockStyleProvider: (() -> ClockStyle)?

    init(client: CostClient = CostClient(), keys: AdminKeyStore = AdminKeyStore()) {
        self.client = client
        self.keys = keys
        hasKey = keys.hasKey
        snapshot = Self.readCache()
        lastUpdated = snapshot?.fetchedAt
    }

    /// Month to date, last month and top models for `snapshot`, recomputed only when the
    /// reading or the UTC month changes — the dropdown asks once a second.
    func summary(now: Date) -> ApiSpendSummary? {
        guard let snapshot else { return nil }
        if let cachedSummary, cachedSummary.isCurrent(for: snapshot, now: now) { return cachedSummary }
        let summary = ApiSpendSummary(snapshot: snapshot, now: now)
        cachedSummary = summary
        return summary
    }

    /// Re-read after Settings saves or clears the key.
    func refreshKeyState() {
        let present = keys.hasKey
        if hasKey != present { hasKey = present }
    }

    deinit { timer?.invalidate() }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh(force: true) }
        }
        Task { await refresh(force: true) }
    }

    func refresh(force: Bool = false) async {
        guard hasKey else {
            // Full reset: clearing memory alone would leave the disk cache and the widget
            // file showing figures for a key that is no longer there.
            if snapshot != nil || errorMessage != nil { reset() }
            return
        }

        let now = Date()
        guard gate.allows(now: now, force: force) else { return }
        let ticket = gate.begin(now: now)
        let result: Result<ApiSpendSnapshot, Error>
        do {
            result = try await .success(client.fetchMonthToDate(now: Date()))
        } catch {
            result = .failure(error)
        }
        // The key was removed while the request was in flight: its figures must not
        // come back into memory, the cache or the widget.
        guard gate.end(ticket) else { return }
        switch result {
        case let .success(fresh):
            snapshot = fresh
            lastUpdated = fresh.fetchedAt
            errorMessage = nil
            statusNote = nil
            gate.succeeded()
            Self.writeCache(fresh)
            deliverToWidget(fresh)
        case let .failure(CostError.rateLimited(retryAfter)):
            gate.backOff(retryAfter: retryAfter, fallback: Self.rateLimitFallback, now: Date())
            present(CostError.rateLimited(retryAfter: retryAfter))
        case let .failure(error):
            present(error)
        }
    }

    /// Backoff after a 429 that came without a `Retry-After`.
    private static let rateLimitFallback: TimeInterval = 120

    /// Distinguishes "no data at all" from "stale data shown below", the way `UsageStore`
    /// does. A failed refresh must never silently overwrite a good reading.
    private func present(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if snapshot == nil {
            errorMessage = message
            statusNote = nil
        } else {
            statusNote = message
            errorMessage = nil
        }
        Self.log.notice("api spend refresh failed: \(Self.label(for: error), privacy: .public)")
    }

    /// A closed vocabulary — never interpolate a foreign error into a persisted log line,
    /// where a URL or header could ride along in its `userInfo`.
    private static func label(for error: Error) -> String {
        switch error as? CostError {
        case .keyUnreadable: "keyUnreadable"
        case .invalidAdminKey: "invalidAdminKey"
        case .notAnOrganization: "notAnOrganization"
        case .rateLimited: "rateLimited"
        case let .http(code): "http(\(code))"
        case .network: "network"
        case .unreadableReport: "unreadableReport"
        case nil: "other"
        }
    }

    /// Forget everything when the key is removed, so no stale figures linger.
    func reset() {
        hasKey = false
        gate.reset()
        snapshot = nil
        errorMessage = nil
        statusNote = nil
        lastUpdated = nil
        try? FileManager.default.removeItem(at: Self.cacheURL)
        try? FileManager.default.removeItem(at: Self.widgetInboxURL())
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Widget delivery

    /// A sandboxed widget cannot read the non-sandboxed app's App Group container, so the
    /// snapshot is written into the widget's **own** container — the same trick
    /// `SessionMonitor` uses. Kept as a separate file from `snapshot.json` because the two
    /// producers run on different cadences and would otherwise race.
    nonisolated static func widgetInboxURL() -> URL {
        // Reuse SessionMonitor's constant: the appex's bundle ID is
        // `…claudemeter.ClaudeMeterWidget`, and hardcoding a guess here wrote the snapshot
        // into a directory the app happily created and the widget never reads.
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Containers/\(SessionMonitor.widgetBundleID)/Data/Documents",
                isDirectory: true,
            )
            .appendingPathComponent("api-spend.json")
    }

    /// Rewrite the widget's copy of the current reading, e.g. after the time format changed.
    func redeliverToWidget() {
        if let snapshot { deliverToWidget(snapshot) }
    }

    private func deliverToWidget(_ snapshot: ApiSpendSnapshot) {
        let url = Self.widgetInboxURL()
        let stamped = snapshot.withClockStyle(clockStyleProvider?())
        guard let data = try? JSONEncoder().encode(stamped) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        )
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            // Silent failure here is how the wrong-container bug hid for a whole release.
            Self.log.notice("widget delivery failed: \(url.path, privacy: .public)")
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Disk cache

    private static var cacheURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeMeter", isDirectory: true)
            .appendingPathComponent("last-api-spend.json")
    }

    private static func readCache() -> ApiSpendSnapshot? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSONDecoder().decode(ApiSpendSnapshot.self, from: data)
    }

    private static func writeCache(_ snapshot: ApiSpendSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true,
        )
        try? data.write(to: cacheURL, options: .atomic)
    }
}
