@testable import ClaudeMeterCore
import Foundation
import Testing

/// A parent session merged with all its subagents in one pass must equal the old
/// pairwise merge exactly — dedup by the largest reading per `message.id` across
/// every transcript included — and the scanner must only re-merge a session when
/// one of its files changed.
struct SessionMergeTests {
    private let now = Date(timeIntervalSince1970: 10_000)

    private func rec(_ ts: TimeInterval, output: Int, id: String?, model: String? = "m",
                     cwd: String? = "/p", cacheRead: Int = 0) -> AssistantUsageRecord {
        AssistantUsageRecord(timestamp: Date(timeIntervalSince1970: ts), model: model, cwd: cwd,
                             tokens: TokenBreakdown(input: 10, output: output, cacheCreation: 5, cacheRead: cacheRead),
                             messageID: id)
    }

    private func accumulator(_ records: [AssistantUsageRecord]) -> SessionAccumulator {
        records.reduce(into: SessionAccumulator()) { $0.fold($1) }
    }

    private var parts: (parent: SessionAccumulator, subagents: [SessionAccumulator]) {
        let parent = accumulator([
            rec(9_000, output: 1, id: "shared", model: nil, cwd: nil),
            rec(9_100, output: 40, id: "p-only"),
            rec(9_150, output: 7, id: nil),
        ])
        let sub1 = accumulator([
            rec(9_200, output: 273, id: "shared", model: "haiku", cwd: "/p/.claude/worktrees/x", cacheRead: 9),
            rec(9_300, output: 3, id: "s1-only", model: "haiku"),
        ])
        let sub2 = accumulator([
            rec(9_400, output: 100, id: "shared", model: "sonnet", cacheRead: 50),
            rec(9_500, output: 2, id: "s1-only", model: "sonnet"),
        ])
        let sub3 = SessionAccumulator()
        return (parent, [sub1, sub2, sub3])
    }

    @Test func onePassMergeEqualsThePairwiseMerge() {
        let (parent, subagents) = parts
        // What the scanner did before: fold the subagents together, then the parent.
        let pairwise = parent.merged(with: subagents.dropFirst().reduce(subagents[0]) { $0.merged(with: $1) })
        #expect(parent.merged(with: subagents) == pairwise)
    }

    @Test func onePassMergeKeepsTheLargestReadingPerID() throws {
        let (parent, subagents) = parts
        let usage = try #require(parent.merged(with: subagents)
            .usage(id: "s", projectPath: "", origin: .cli, title: nil, now: now))
        // shared: field-wise max (output 273, cacheRead 50); s1-only: 3; p-only 40; no-id 7.
        #expect(usage.tokens.output == 273 + 3 + 40 + 7)
        #expect(usage.tokens.cacheRead == 50)
        #expect(usage.messageCount == 4)
        // The parent's own model and cwd win over the subagents' newer ones.
        #expect(usage.lastModel == "m")
        #expect(usage.projectPath == "/p")
    }

    @Test func mergingNothingIsIdentity() {
        let (parent, _) = parts
        #expect(parent.merged(with: []) == parent)
    }
}

/// Scanner-level: a warm scan with nothing changed re-merges nothing, and a changed
/// subagent re-merges only its own session, with totals identical to a cold scan.
struct SessionScannerMergeCacheTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct NoProcesses: ProcessProbing {
        func liveClaudeProcesses() -> [LiveProcess] { [] }
    }

    private struct NoDesktop: DesktopAppDetecting {
        func isClaudeDesktopRunning() -> Bool { false }
    }

    private final class Disco: TranscriptDiscovering, @unchecked Sendable {
        var refs: [TranscriptRef] = []
        var linesByID: [String: [String]] = [:]
        func discover() -> [TranscriptRef] { refs }
        func readLines(of ref: TranscriptRef, fromByteOffset offset: Int64, _ body: (Data) -> Void) -> Int64? {
            let all = linesByID[ref.id] ?? []
            guard offset <= Int64(all.count) else { return nil }
            all.dropFirst(Int(offset)).forEach { body(Data($0.utf8)) }
            return Int64(all.count)
        }
    }

    private func line(id: String, output: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-06-28T17:00:00Z","cwd":"/p","message":{"id":"\#(id)","model":"m","usage":{"output_tokens":\#(output)}}}"#
    }

    private func ref(_ id: String, parent: String? = nil, modified: TimeInterval = 1) -> TranscriptRef {
        TranscriptRef(id: id, url: URL(fileURLWithPath: "/tmp/\(id).jsonl"), origin: .cli, title: nil,
                      modifiedAt: Date(timeIntervalSince1970: modified), parentID: parent)
    }

    private func scanner(_ disco: Disco) -> SessionScanner {
        SessionScanner(discoverer: disco, processProbe: NoProcesses(), desktopDetector: NoDesktop(),
                       canonicalize: { $0 })
    }

    @Test func warmScanReMergesOnlyChangedSessions() async {
        let disco = Disco()
        disco.refs = [ref("a"), ref("a-sub", parent: "a"), ref("b"), ref("b-sub", parent: "b")]
        disco.linesByID = [
            "a": [line(id: "m1", output: 1)], "a-sub": [line(id: "m1", output: 50)],
            "b": [line(id: "m2", output: 5)], "b-sub": [line(id: "m3", output: 6)],
        ]
        let warm = scanner(disco)
        let first = await warm.scan(now: now)
        #expect(await warm.lastScanMergeCount == 2)

        let unchanged = await warm.scan(now: now)
        #expect(await warm.lastScanMergeCount == 0)
        #expect(unchanged.sessions == first.sessions)

        // One subagent grows: only its session is re-merged.
        disco.linesByID["a-sub"]?.append(line(id: "m4", output: 9))
        disco.refs[1] = ref("a-sub", parent: "a", modified: 2)
        let changed = await warm.scan(now: now)
        #expect(await warm.lastScanMergeCount == 1)

        // Identical to what a cold scanner computes from scratch.
        let cold = await scanner(disco).scan(now: now)
        #expect(changed.sessions == cold.sessions)
        #expect(changed.sessions.first { $0.id == "a" }?.tokens.output == 50 + 9)
    }

    @Test func aNewSubagentFileInvalidatesTheMerge() async {
        let disco = Disco()
        disco.refs = [ref("a")]
        disco.linesByID = ["a": [line(id: "m1", output: 1)], "a-sub": [line(id: "m2", output: 4)]]
        let warm = scanner(disco)
        _ = await warm.scan(now: now)
        disco.refs.append(ref("a-sub", parent: "a"))
        let result = await warm.scan(now: now)
        #expect(await warm.lastScanMergeCount == 1)
        #expect(result.sessions.first?.tokens.output == 5)
        #expect(result.transcriptURLs == ["a": URL(fileURLWithPath: "/tmp/a.jsonl")])
    }
}
