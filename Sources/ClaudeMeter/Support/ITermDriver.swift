import AppKit
import ClaudeMeterCore
import Foundation
import os

/// Drives iTerm2 via AppleScript: locate the session whose `tty` matches the
/// target and `write text` the continue string into exactly that session. Never
/// activates iTerm2 or steals focus. Throws if iTerm2 isn't running or no
/// session has the tty (the coordinator turns that into a skip + notification).
///
/// The scripts (`ITermScript`) only ever address iTerm2 — never System Events, which
/// would need a second Automation consent — and whether iTerm2 is running is asked
/// of `NSRunningApplication`, so the script can't launch it either.
struct ITermDriver: TerminalResumeDriver {
    private let log = Logger(subsystem: "com.jakubzak.claudemeter", category: "iterm")

    func resume(_ target: ResumeTarget) throws {
        guard !target.tty.isEmpty else { throw ResumeError.missingTTY }
        // Defense in depth: the planner validates this too, but the driver is the
        // trust boundary before AppleScript interpolation — `ITermScript` re-asserts it.
        guard let source = ITermScript.resume(tty: target.tty, text: target.continueText) else {
            throw ResumeError.invalidTTY(target.tty)
        }
        guard Self.isRunning else { throw ResumeError.terminalNotRunning }
        switch try run(source).stringValue {
        case "OK": return
        default: throw ResumeError.sessionNotFound
        }
    }

    /// Outcome of a one-time Automation (TCC) authorization attempt.
    enum AuthorizationResult: Equatable {
        case granted
        case denied(String)
        case notRunning
    }

    /// Sends a harmless Apple Event to iTerm2 (`get version`) purely to surface the
    /// macOS "ClaudeMeter wants to control iTerm2" prompt on demand. macOS will not
    /// list ClaudeMeter under System Settings → Automation until it has attempted an
    /// Apple Event at least once, so this is the only way to pre-authorize control
    /// before a real quota reset. No text is typed and no focus is stolen.
    func authorize() -> AuthorizationResult {
        guard Self.isRunning else { return .notRunning }
        do {
            _ = try run(ITermScript.authorize)
        } catch let ResumeError.scriptFailed(message) {
            return .denied(message)
        } catch {
            return .denied(String(describing: error))
        }
        log.log("iTerm2 control authorized")
        return .granted
    }

    private static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ITermScript.bundleID).isEmpty
    }

    /// Runs `source`, mapping an AppleScript error to `ResumeError` — a timeout
    /// (`-1712`) to `.timedOut`, which the coordinator's retry window re-attempts.
    private func run(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else {
            throw ResumeError.scriptFailed("could not compile AppleScript")
        }
        var errorInfo: NSDictionary?
        let output = script.executeAndReturnError(&errorInfo)
        guard let errorInfo else { return output }
        let message = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "\(errorInfo)"
        let number = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue
        log.error("iTerm AppleScript error \(number ?? 0, format: .decimal): \(message, privacy: .public)")
        if ITermScript.isTimeout(errorNumber: number) { throw ResumeError.timedOut }
        throw ResumeError.scriptFailed(message)
    }
}
