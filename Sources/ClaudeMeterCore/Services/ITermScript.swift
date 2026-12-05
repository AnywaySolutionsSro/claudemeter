import Foundation

/// The AppleScript sources auto-resume sends to iTerm2, built and validated here so
/// they can be tested without driving a terminal.
///
/// Neither script scripts **System Events**: that needs its own Automation consent,
/// and a declined one made every resume fail. Whether iTerm2 is running is checked
/// in Swift (`NSRunningApplication`, by `bundleID`) before a script is sent.
public enum ITermScript {
    public static let bundleID = "com.googlecode.iterm2"
    /// Bound on the iTerm2 Apple Events: the script runs on the main thread, and
    /// AppleScript's default wait is about two minutes.
    public static let timeoutSeconds = 5
    /// `errAETimeout`: the Apple Event got no reply within `timeoutSeconds`.
    static let timeoutErrorNumber = -1712

    /// Writes `text` into the iTerm2 session whose `tty` is `tty` and returns `"OK"`,
    /// or `"NOT_FOUND"` when no session has it. `nil` for anything that is not a plain
    /// `/dev/tty…` path, since the tty is interpolated into the script.
    public static func resume(tty: String, text: String) -> String? {
        guard isValidTTY(tty) else { return nil }
        return """
        set foundSession to false
        with timeout of \(timeoutSeconds) seconds
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if (tty of s) is "\(tty)" then
                                tell s to write text "\(escaped(text))"
                                set foundSession to true
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
        end timeout
        if foundSession then
            return "OK"
        else
            return "NOT_FOUND"
        end if
        """
    }

    /// A harmless `get version`, sent only to surface the "ClaudeMeter wants to
    /// control iTerm2" consent prompt. No timeout: the prompt waits on the user.
    public static let authorize = """
    tell application "iTerm2"
        get version
    end tell
    return "OK"
    """

    /// Whether an AppleScript error number is an Apple Event timeout (retryable).
    public static func isTimeout(errorNumber: Int?) -> Bool {
        errorNumber == timeoutErrorNumber
    }

    /// `/dev/tty…` made of letters, digits and `/` only.
    public static func isValidTTY(_ tty: String) -> Bool {
        tty.hasPrefix("/dev/tty")
            && tty.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "/" }
    }

    /// Control characters (newlines included) become spaces — a newline would break the
    /// literal, and `write text` supplies the Enter itself — then `\` and `"` are escaped.
    static func escaped(_ text: String) -> String {
        text.components(separatedBy: .controlCharacters).joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
