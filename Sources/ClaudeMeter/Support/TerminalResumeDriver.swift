import ClaudeMeterCore
import Foundation

enum ResumeError: Error, Equatable {
    case missingTTY
    case invalidTTY(String)
    case terminalNotRunning
    case sessionNotFound
    case scriptFailed(String)
    /// iTerm2 did not answer within `ITermScript.timeoutSeconds`; the retry window
    /// re-attempts it like any other failed resume.
    case timedOut
}

/// Types the continue text into a session's live terminal tab. Mockable.
protocol TerminalResumeDriver {
    /// Types `text` (default "continue"; the terminal supplies the Enter) into the tab
    /// on `target.tty`.
    func resume(_ target: ResumeTarget, text: String) throws
}
