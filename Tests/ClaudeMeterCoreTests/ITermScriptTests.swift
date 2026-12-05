@testable import ClaudeMeterCore
import Foundation
import Testing

struct ITermScriptTests {
    /// Scripting System Events needs a second Automation consent; declining it made
    /// every resume fail. iTerm2's running state is checked in Swift instead.
    @Test func scriptsNeverTalkToSystemEvents() throws {
        let resume = try #require(ITermScript.resume(tty: "/dev/ttys003", text: "continue"))
        #expect(!resume.contains("System Events"))
        #expect(!ITermScript.authorize.contains("System Events"))
    }

    /// A hung iTerm2 must not block the main thread for AppleScript's ~2-minute default.
    @Test func resumeIsBoundedByATimeout() throws {
        let resume = try #require(ITermScript.resume(tty: "/dev/ttys003", text: "continue"))
        #expect(resume.contains("with timeout of \(ITermScript.timeoutSeconds) seconds"))
        #expect(resume.contains("end timeout"))
        #expect(ITermScript.timeoutSeconds == 5)
    }

    @Test func resumeTargetsTheTTYAndWritesTheText() throws {
        let resume = try #require(ITermScript.resume(tty: "/dev/ttys003", text: "continue"))
        #expect(resume.contains(#"if (tty of s) is "/dev/ttys003" then"#))
        #expect(resume.contains(#"tell s to write text "continue""#))
    }

    @Test func textIsEscapedAndControlCharactersStripped() throws {
        let resume = try #require(ITermScript.resume(tty: "/dev/ttys003", text: "a\"b\\c\nd"))
        #expect(resume.contains(#"write text "a\"b\\c d""#))
    }

    @Test func rejectsAnythingButATTYDevicePath() {
        #expect(ITermScript.resume(tty: "", text: "continue") == nil)
        #expect(ITermScript.resume(tty: "/dev/null", text: "continue") == nil)
        #expect(ITermScript.resume(tty: "/dev/ttys003\" then", text: "continue") == nil)
        #expect(ITermScript.resume(tty: "/dev/tty s1", text: "continue") == nil)
    }

    @Test func recognisesAnAppleEventTimeout() {
        #expect(ITermScript.isTimeout(errorNumber: -1712))
        #expect(!ITermScript.isTimeout(errorNumber: -1743))
        #expect(!ITermScript.isTimeout(errorNumber: nil))
    }
}
