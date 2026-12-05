@testable import ClaudeMeterCore
import Foundation
import Testing

/// The parser reads line bytes straight from the file buffer and skips lines that
/// can't hold `assistant` without a JSON parse. Neither may ever drop a record the
/// old `String` path would have kept.
struct TranscriptParserBytesTests {
    private let parser = TranscriptParser()
    /// A JSON `\uXXXX` escape, built at run time so no tool along the way decodes it.
    private func escaped(_ hex: String) -> String {
        String(UnicodeScalar(92)) + "u" + hex
    }

    private let usage = #""message":{"model":"m","usage":{"output_tokens":5}}"#

    @Test func anEscapedTypeStillParses() throws {
        // `\u0061ssis\u0074ant` decodes to "assistant" without the bytes ever appearing.
        let line = #"{"type":""# + escaped("0061") + "ssis" + escaped("0074") + #"ant","# + usage + "}"
        let record = try #require(parser.record(fromLine: Data(line.utf8)))
        #expect(record.tokens.output == 5)
    }

    @Test func aLineWithAnInvalidUTF8ByteStillParses() throws {
        var bytes = Array(#"{"type":"assistant","cwd":"/p"#.utf8)
        bytes.append(0xFF) // not UTF-8: the old lossy path replaced it with U+FFFD
        bytes += Array(#"","#.utf8) + Array(usage.utf8) + Array("}".utf8)
        let record = try #require(parser.record(fromLine: Data(bytes)))
        #expect(record.cwd == "/p\u{FFFD}")
    }

    @Test func surroundingUnicodeWhitespaceIsTrimmedLikeBefore() {
        let line = "\u{2028}{\"type\":\"assistant\",\(usage)}\u{00A0}"
        #expect(parser.record(fromLine: Data(line.utf8)) != nil)
    }

    @Test func aSliceOfABiggerBufferParses() throws {
        let buffer = Data("junk\n{\"type\":\"assistant\",\(usage)}\nmore".utf8)
        let start = try #require(buffer.firstIndex(of: UInt8(ascii: "\n"))) + 1
        let end = try #require(buffer.lastIndex(of: UInt8(ascii: "\n")))
        #expect(parser.record(fromLine: buffer[start ..< end])?.tokens.output == 5)
    }

    @Test func probeOnlyRejectsLinesThatCannotHoldTheWord() {
        let probe = JSONLine.Probe("assistant")
        #expect(JSONLine.mayContain(Data(#"{"type":"assistant"}"#.utf8), probe))
        #expect(JSONLine.mayContain(Data(("{\"type\":\"" + escaped("0061") + "\"}").utf8), probe))
        #expect(JSONLine.mayContain(Data(("{\"t\":\"" + escaped("0074") + "\"}").utf8), probe))
        #expect(!JSONLine.mayContain(Data(#"{"type":"user","x":"\u001b[0m"}"#.utf8), probe))
        #expect(!JSONLine.mayContain(Data(#"{"type":"user"}"#.utf8), probe))
    }

    @Test func emptyNeedleAlwaysMatches() {
        #expect(JSONLine.contains(Data("abc".utf8), []))
        #expect(!JSONLine.contains(Data(), Array("a".utf8)))
    }
}
