import ClaudeMeterCore
import Foundation
import OSLog

/// Polls live Codex limits from ChatGPT while signed in (every ~60 s, never more than
/// once per 30 s, backing off on 429 per `Retry-After`). Publishes the latest good
/// reading; a failed or unreadable fetch keeps it and only sets `statusNote` — never a
/// zero. `SessionMonitor` merges it with the transcript reading (`CodexLimitSource.pick`).
@MainActor
final class CodexLiveLimits: ObservableObject {
    @Published private(set) var reading: CodexLimitReading?
    @Published private(set) var statusNote: String?

    /// A new reading arrived (to rescan at once instead of waiting for the next tick).
    var onReading: (() -> Void)?

    let pollInterval: TimeInterval
    let minFetchInterval: TimeInterval

    private let client: ChatGPTUsageClient
    private var timer: Timer?
    /// Throttle, backoff, in-flight and sign-out generation (`PollGate`).
    private var gate: PollGate
    /// After the usage endpoint refuses a freshly refreshed token. The login is kept:
    /// only a dead refresh grant signs out (`ChatGPTAccountStore`).
    private static let refusedBackoff: TimeInterval = 10 * 60

    init(client: ChatGPTUsageClient, pollInterval: TimeInterval = 60, minFetchInterval: TimeInterval = 30) {
        self.client = client
        self.pollInterval = pollInterval
        self.minFetchInterval = minFetchInterval
        gate = PollGate(minInterval: minFetchInterval)
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        timer.tolerance = pollInterval / 10
        self.timer = timer
        Task { await refresh() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Signed out: forget the reading so only transcripts feed Codex again. A fetch
    /// still in flight is orphaned (`PollGate.reset`), so it can't bring it back.
    func clear() {
        stop()
        gate.reset()
        reading = nil
        statusNote = nil
    }

    func refresh() async {
        let now = Date()
        guard gate.allows(now: now) else { return }
        let ticket = gate.begin(now: now)
        let result: Result<CodexLimitReading, Error>
        do {
            result = try await .success(client.fetch(now: now))
        } catch {
            result = .failure(error)
        }
        guard gate.end(ticket) else { return }
        switch result {
        case let .success(fresh):
            reading = fresh
            statusNote = nil
            gate.succeeded()
            onReading?()
        case let .failure(error):
            handle(error)
        }
    }

    private func handle(_ error: Error) {
        switch error {
        case let ChatGPTError.rateLimited(retryAfter):
            gate.backOff(retryAfter: retryAfter, now: Date())
            note(ChatGPTError.rateLimited(retryAfter: retryAfter))
        case ChatGPTError.superseded:
            // A newer grant took over mid-refresh; the next poll uses it. Not an error.
            break
        case ChatGPTError.notSignedIn, ChatGPTError.sessionExpired:
            // Signed out (the store already dropped a dead grant and told the auth model).
            clear()
        case ChatGPTError.tokenRefused:
            ChatGPTAccountStore.log.notice("chatgpt: usage endpoint refused token — backing off 10 min")
            gate.backOff(for: Self.refusedBackoff, now: Date())
            statusNote = ChatGPTError.tokenRefused.errorDescription
        default:
            note(error)
        }
    }

    private func note(_ error: Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        ChatGPTAccountStore.log.notice("chatgpt: usage fetch failed: \(message, privacy: .public)")
        statusNote = message
    }
}
