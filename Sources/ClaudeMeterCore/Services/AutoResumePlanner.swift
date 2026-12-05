import Foundation

/// A time-bounded window during which armed sessions are (re)attempted after a
/// detected quota refill. The window is what makes a one-shot refill robust: a
/// refill is detected on a single scan, but the gates (live process, eligible
/// transcript tail) may not all be satisfied at that exact instant. The window
/// lets each later scan retry any armed session that hasn't fired yet, until it
/// fires or the window closes. Pure value type so it threads through `plan(...)`.
public struct ResumeWindow: Equatable, Sendable {
    /// When the window stops retrying.
    public var deadline: Date
    /// Sessions already scheduled this window (never retried, to avoid double `continue`).
    public var fired: Set<String>
    /// Sessions released for a retry whose last attempt may still have landed (iTerm2
    /// timed out — it may have typed `continue` and answered late): not attempted
    /// again before the date, so the transcript has time to show the `continue`,
    /// which makes the session ineligible instead of typed into twice.
    public var heldUntil: [String: Date]

    /// Two scans (~10 s apart): at least one scan skips the session.
    public static let unconfirmedHoldSeconds: TimeInterval = 20

    public init(deadline: Date, fired: Set<String> = [], heldUntil: [String: Date] = [:]) {
        self.deadline = deadline
        self.fired = fired
        self.heldUntil = heldUntil
    }

    /// An attempt failed: let a later scan try `sessionID` again — right away, or with
    /// `notBefore` only from then (an attempt that may have landed anyway).
    public mutating func retry(_ sessionID: String, notBefore: Date? = nil) {
        fired.remove(sessionID)
        heldUntil[sessionID] = notBefore
    }
}

/// Why an armed session was not nudged this cycle. Surfaced for diagnostics so a
/// silent miss can be traced (the old coordinator swallowed the eligibility skip).
public enum ResumeSkipReason: Equatable, Sendable {
    case notRunning
    case noUniqueProcess
    case noControllingTTY
    case unexpectedTTY(String)
    case notDrivable(String)
    case notEligible(String)
    /// The last attempt timed out and may have landed; waiting for the transcript.
    case unconfirmedAttempt

    public var detail: String {
        switch self {
        case .unconfirmedAttempt: "last attempt timed out — waiting for its transcript before retrying"
        case .notRunning: "session no longer running"
        case .noUniqueProcess: "no unique live terminal for cwd"
        case .noControllingTTY: "no controlling tty"
        case let .unexpectedTTY(t): "unexpected tty \(t)"
        case let .notDrivable(kind): "\(kind) not drivable"
        case let .notEligible(state): "not eligible (\(state))"
        }
    }
}

public struct ResumeSkip: Equatable, Sendable {
    public let sessionID: String
    public let projectName: String
    public let reason: ResumeSkipReason

    public init(sessionID: String, projectName: String, reason: ResumeSkipReason) {
        self.sessionID = sessionID
        self.projectName = projectName
        self.reason = reason
    }
}

/// The result of one planning cycle.
public struct ResumePlan: Equatable, Sendable {
    /// Updated window state (`nil` means no active window).
    public let window: ResumeWindow?
    /// A refill was newly detected this cycle (for logging / a one-time notification).
    public let refillDetected: Bool
    /// Armed sessions that passed every gate this cycle, to nudge now, in order; the
    /// caller applies the stagger.
    public let targets: [ResumeTarget]
    /// Armed sessions skipped this cycle, with reasons (diagnostic).
    public let skipped: [ResumeSkip]
    /// True on the cycle where the window expired with armed sessions still unfired.
    public let windowExpired: Bool
}

/// Whether armed sessions may be nudged at all right now.
public enum ResumeGate: Equatable, Sendable {
    /// An account-wide window is exhausted: `continue` would only hit it again.
    case blocked(LimitWindow)
    /// Work can proceed; these windows refilled since the previous reading.
    case clear(refilled: [LimitWindow])
}

/// Pure decision core of the auto-resume feature. No AppKit, no Keychain, no
/// libproc: the PID→path / PID→parent lookups and transcript tail are injected,
/// exactly like `TerminalDetector`, so the whole policy is unit-testable.
public enum AutoResumePlanner {
    /// Compares each window with itself, so any limit's reset can open the resume
    /// window: on a weekly-only account the weekly reset is the only signal there is,
    /// and on other plans a session sitting low at a weekly cutoff barely drops. The
    /// caller always advances its baseline to `current`; a blocked refill is simply
    /// discarded, and the reset of whichever window was blocking is the one that counts.
    public static func gate(previous: [LimitWindow], current: UsageSnapshot) -> ResumeGate {
        if let blocking = current.blockingWindow { return .blocked(blocking) }
        return .clear(refilled: UsageStats.refilledWindows(previous: previous, current: current.limitWindows))
    }

    // Every input is an injected dependency so the policy stays a pure function;
    // bundling them into a struct would only move the same eleven names around.
    // swiftlint:disable:next function_parameter_count
    public static func plan(
        now: Date,
        refillObserved: Bool,
        window: ResumeWindow?,
        windowSeconds: Double,
        lastRefillAt: Date? = nil,
        refillCooldownSeconds: Double = 3600,
        armedIDs: Set<String>,
        sessions: [SessionUsage],
        processes: [LiveProcess],
        transcriptTail: (String) -> [String],
        executablePath: (Int32) -> String?,
        parentPID: (Int32) -> Int32,
        classify: ([String]) -> SessionEligibility = { CutoffDetector().classify(tailLines: $0, isRunning: false) },
    ) -> ResumePlan {
        var refilled = refillObserved
        // A real refill cannot recur within the cooldown; a second "drop" that soon is
        // a stale-vs-fresh usage reading flapping (e.g. a cached snapshot served during
        // rate-limit backoff) and must not reopen the window.
        if refilled, let last = lastRefillAt, now < last.addingTimeInterval(refillCooldownSeconds) {
            refilled = false
        }

        // A fresh refill opens (or restarts) the retry window.
        var window = window
        if refilled {
            window = ResumeWindow(deadline: now.addingTimeInterval(windowSeconds), fired: [])
        }

        // No active window -> nothing to do this cycle.
        guard var active = window else {
            return ResumePlan(window: nil, refillDetected: refilled,
                              targets: [], skipped: [], windowExpired: false)
        }

        // Window elapsed -> close it, reporting whether any armed session never fired.
        if now > active.deadline {
            let unfired = armedIDs.subtracting(active.fired)
            return ResumePlan(window: nil, refillDetected: refilled,
                              targets: [], skipped: [], windowExpired: !unfired.isEmpty)
        }

        var targets: [ResumeTarget] = []
        var skipped: [ResumeSkip] = []

        for session in sessions where armedIDs.contains(session.id) {
            if active.fired.contains(session.id) { continue }

            func skip(_ reason: ResumeSkipReason) {
                skipped.append(ResumeSkip(sessionID: session.id, projectName: session.projectName, reason: reason))
            }

            if let until = active.heldUntil[session.id] {
                guard now >= until else { skip(.unconfirmedAttempt); continue }
                active.heldUntil[session.id] = nil
            }

            // A dead session's cwd may now host a DIFFERENT live session; the
            // unique-process match below would happily target that one.
            guard session.running == .running else { skip(.notRunning); continue }
            // Unique process by cwd (ambiguous => skip, never the wrong tab), its tty, a
            // drivable terminal.
            let resolution = resolve(session: session, processes: processes,
                                     executablePath: executablePath, parentPID: parentPID)
            guard case let .target(target) = resolution else {
                if case let .skip(reason) = resolution { skip(reason) }
                continue
            }

            // The live process means "alive"; isRunning=false because the tail, not
            // token activity, tells us whether a turn is in flight.
            let eligibility = classify(transcriptTail(session.id))
            guard eligibility.shouldFire else {
                skip(.notEligible(String(describing: eligibility))); continue
            }

            active.fired.insert(session.id)
            targets.append(target)
        }

        return ResumePlan(window: active, refillDetected: refilled,
                          targets: targets, skipped: skipped, windowExpired: false)
    }
}
