@testable import ClaudeMeterCore
import Foundation
import Testing

struct TranscriptParserTests {
    private let parser = TranscriptParser()

    // JSONL fixture on one line, as in a real transcript.
    // swiftlint:disable line_length
    private let assistantLine = #"""
    {"type":"assistant","timestamp":"2026-06-28T17:49:06.352Z","cwd":"/Users/x/code","message":{"id":"msg_01ABC","model":"claude-opus-4-8","usage":{"input_tokens":28046,"cache_creation_input_tokens":19109,"cache_read_input_tokens":15840,"output_tokens":414}}}
    """#
    // swiftlint:enable line_length

    @Test func parsesAssistantUsage() throws {
        let r = try #require(parser.record(fromLine: Data(assistantLine.utf8)))
        #expect(r.model == "claude-opus-4-8")
        #expect(r.cwd == "/Users/x/code")
        #expect(r.tokens == TokenBreakdown(input: 28046, output: 414, cacheCreation: 19109, cacheRead: 15840))
        #expect(r.timestamp == ISODate.parse("2026-06-28T17:49:06.352Z"))
        #expect(r.messageID == "msg_01ABC")
    }

    @Test func missingMessageIDIsNil() throws {
        let line = #"{"type":"assistant","message":{"usage":{"output_tokens":5}}}"#
        let r = try #require(parser.record(fromLine: Data(line.utf8)))
        #expect(r.messageID == nil)
    }

    @Test func ignoresNonAssistantLines() {
        #expect(parser.record(fromLine: Data(#"{"type":"user","message":{"content":"hi"}}"#.utf8)) == nil)
        #expect(parser.record(fromLine: Data(#"{"type":"mode","mode":"normal"}"#.utf8)) == nil)
    }

    @Test func ignoresBlankAndGarbageLines() {
        #expect(parser.record(fromLine: Data("".utf8)) == nil)
        #expect(parser.record(fromLine: Data("   ".utf8)) == nil)
        #expect(parser.record(fromLine: Data("not json at all".utf8)) == nil)
        #expect(parser.record(fromLine: Data("{ broken json".utf8)) == nil)
    }

    @Test func assistantWithoutUsageIsNil() {
        #expect(parser.record(fromLine: Data(#"{"type":"assistant","message":{"model":"m"}}"#.utf8)) == nil)
    }

    @Test func missingTokenFieldsDefaultToZero() throws {
        let line = #"{"type":"assistant","message":{"usage":{"output_tokens":5}}}"#
        let r = try #require(parser.record(fromLine: Data(line.utf8)))
        #expect(r.tokens == TokenBreakdown(input: 0, output: 5, cacheCreation: 0, cacheRead: 0))
    }

    // `<synthetic>` entries are error placeholders (e.g. the usage-limit cutoff),
    // not real API usage: never a record, never "malformed" — they'd otherwise
    // pollute the models list, lastActivity, and the malformed-line telemetry.
    @Test func syntheticEntriesAreSkippedNotMalformed() {
        // JSONL fixture on one line, as in a real transcript.
        // swiftlint:disable line_length
        let noUsage = #"{"type":"assistant","isApiErrorMessage":true,"message":{"model":"<synthetic>","content":[{"type":"text","text":"You've hit your limit"}]}}"#
        let zeroUsage = #"{"type":"assistant","message":{"id":"msg_s","model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"#
        // swiftlint:enable line_length
        #expect(parser.record(fromLine: Data(noUsage.utf8)) == nil)
        #expect(parser.record(fromLine: Data(zeroUsage.utf8)) == nil)
        let parsed = parser.parse([noUsage, zeroUsage])
        #expect(parsed.records.isEmpty)
        #expect(parsed.malformedLineCount == 0)
    }

    @Test func parseCollectsRecordsAndCountsMalformed() {
        let lines = [
            assistantLine,
            "", // blank: ignored, not malformed
            #"{"type":"user"}"#, // non-assistant: ignored, not malformed
            #"{"type":"assistant","message":{"model":"m"}}"#, // assistant w/o usage: malformed
            assistantLine,
        ]
        let parsed = parser.parse(lines)
        #expect(parsed.records.count == 2)
        #expect(parsed.malformedLineCount == 1)
    }
}
