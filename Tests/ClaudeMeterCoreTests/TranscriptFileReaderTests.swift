@testable import ClaudeMeterCore
import Foundation
import Testing

/// The incremental reader streams bounded blocks; whatever the block size, it must
/// deliver exactly the complete lines and stop before a partial trailing one.
struct TranscriptFileReaderTests {
    private func file(_ content: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-\(UUID().uuidString).jsonl")
        try Data(content.utf8).write(to: url)
        return url
    }

    private func read(_ url: URL, from offset: Int64 = 0, blockSize: Int) -> ReadChunk? {
        var lines: [String] = []
        let end = TranscriptFileReader.forEachLine(of: url, fromByteOffset: offset, blockSize: blockSize) {
            lines.append(String(decoding: $0, as: UTF8.self))
        }
        return end.map { ReadChunk(lines: lines, endOffset: $0) }
    }

    @Test func everyBlockSizeYieldsTheSameLinesAndOffset() throws {
        let content = "alpha\r\nbe\n\ngamma-is-longer-than-a-block\nd\npartial"
        let url = try file(content)
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = ReadChunk(lines: ["alpha", "be", "gamma-is-longer-than-a-block", "d"],
                                 endOffset: Int64(content.utf8.count - "partial".utf8.count))
        for blockSize in [1, 2, 3, 5, 7, 16, 1 << 20] {
            #expect(read(url, blockSize: blockSize) == expected, "block size \(blockSize)")
        }
    }

    @Test func resumesFromAnOffsetAndReportsNothingNewAtTheEnd() throws {
        let url = try file("aa\nbb\ncc\n")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(read(url, from: 3, blockSize: 2) == ReadChunk(lines: ["bb", "cc"], endOffset: 9))
        #expect(read(url, from: 9, blockSize: 2) == ReadChunk(lines: [], endOffset: 9))
    }

    @Test func aFileWithNoNewlineConsumesNothing() throws {
        let url = try file("{\"partial\":")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(read(url, blockSize: 4) == ReadChunk(lines: [], endOffset: 0))
    }

    @Test func offsetPastEndOrMissingFileFails() throws {
        let url = try file("aa\n")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(read(url, from: 100, blockSize: 4) == nil)
        #expect(read(url, from: -1, blockSize: 4) == nil)
        #expect(read(url.appendingPathExtension("gone"), blockSize: 4) == nil)
    }
}

/// `TranscriptTail` reads only the end of a transcript for the cutoff gate.
struct TranscriptTailTests {
    @Test func returnsTheLastLinesDroppingACutFirstLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString).jsonl")
        try Data("first-line\nsecond\nthird\n\nfourth\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TranscriptTail.lines(of: url) == ["first-line", "second", "third", "fourth"])
        #expect(TranscriptTail.lines(of: url, maxLines: 2) == ["third", "fourth"])
        // A 16-byte window starts mid-"second": that cut line is dropped.
        #expect(TranscriptTail.lines(of: url, readBytes: 16) == ["third", "fourth"])
    }

    @Test func unreadableFileHasNoTail() {
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).jsonl")
        #expect(TranscriptTail.lines(of: missing).isEmpty)
    }
}
