@testable import ClaudeMeterCore
import Foundation
import Testing

/// End to end on a real filesystem: a transcript replaced by another file (new
/// inode) that is as large or larger must be re-read from byte 0, not resumed at
/// the old offset — which a past-EOF check alone can't detect.
struct ScannerFileReplaceTests {
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct NoProcesses: ProcessProbing {
        func liveClaudeProcesses() -> [LiveProcess] { [] }
    }

    private struct NoDesktop: DesktopAppDetecting {
        func isClaudeDesktopRunning() -> Bool { false }
    }

    private func line(id: String, output: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-06-28T17:00:00Z","cwd":"/p","message":{"id":"\#(id)","model":"m","usage":{"output_tokens":\#(output)}}}"#
            + "\n"
    }

    @Test func aReplacedLargerTranscriptIsReReadFromTheStart() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("replace-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("cli/proj/s1.jsonl")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(line(id: "a", output: 100).utf8).write(to: file)

        let source = TranscriptSource(cliRoot: root.appendingPathComponent("cli"),
                                      desktopRoot: root.appendingPathComponent("none"))
        #expect(source.discover().first?.fileID != nil)
        let scanner = SessionScanner(discoverer: source, processProbe: NoProcesses(), desktopDetector: NoDesktop(),
                                     canonicalize: { $0 })
        let first = await scanner.scan(now: now)
        #expect(first.sessions.first?.tokens.output == 100)
        #expect(first.transcriptURLs["s1"]?.lastPathComponent == "s1.jsonl")

        // Atomic replace (write + rename = new inode) with a longer file.
        let replacement = line(id: "b", output: 7) + line(id: "c", output: 8) + line(id: "d", output: 9)
        try Data(replacement.utf8).write(to: file, options: .atomic)
        let second = await scanner.scan(now: now)
        #expect(second.sessions.first?.tokens.output == 7 + 8 + 9)
        #expect(second.sessions.first?.messageCount == 3)
    }
}
