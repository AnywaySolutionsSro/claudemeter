import Foundation

/// Reads JSONL transcript files: whole, from a byte offset (incremental scans),
/// or just the first line. Shared by the Claude and Codex transcript sources.
enum TranscriptFileReader {
    /// Block size for incremental reads: big enough that syscalls don't matter,
    /// small enough that a multi-hundred-MB transcript is never held whole.
    static let defaultBlockSize = 4 << 20

    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")

    /// Raw lines of a transcript; `[]` on any read failure.
    static func lines(of url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return splitLines(data)
    }

    /// Feeds every complete, non-empty line at/after `offset` to `body` as a byte
    /// slice (no `\n`, no trailing `\r`), reading `blockSize` bytes at a time. A
    /// partial trailing line (a write in flight) is left unconsumed until a later
    /// append completes it. Returns the resume offset — the first byte after the
    /// last consumed newline — or `nil` on a read failure or when `offset` is past
    /// the end of the file (truncation: the caller restarts from 0).
    static func forEachLine(of url: URL, fromByteOffset offset: Int64,
                            blockSize: Int = defaultBlockSize, _ body: (Data) -> Void) -> Int64? {
        guard offset >= 0, blockSize > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), offset <= size else { return nil }
        guard offset < size else { return offset }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil else { return nil }

        var consumed = offset
        var pending = Data()
        while true {
            // Per block, so a big file's autoreleased buffers don't pile up.
            let read = autoreleasepool { Result { try handle.read(upToCount: blockSize) } }
            guard case let .success(block) = read else { return nil }
            guard let block, !block.isEmpty else { break }
            pending.append(block)
            guard let lastNewline = pending.lastIndex(of: newline) else { continue }
            let complete = pending[pending.startIndex ... lastNewline]
            emitLines(complete, to: body)
            consumed += Int64(complete.count)
            pending = Data(pending[(lastNewline + 1)...])
        }
        return consumed
    }

    /// Every non-empty line of `bytes` (which ends with a newline or is one whole
    /// line), as slices sharing `bytes`' storage.
    private static func emitLines(_ bytes: Data, to body: (Data) -> Void) {
        let origin = bytes.startIndex
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var start = 0
            while start < raw.count {
                let end = memchr(base + start, Int32(newline), raw.count - start)
                    .map { base.distance(to: UnsafeRawPointer($0)) } ?? raw.count
                var line = bytes[(origin + start) ..< (origin + end)]
                if line.last == carriageReturn { line = line.dropLast() }
                if !line.isEmpty { body(line) }
                start = end + 1
            }
        }
    }

    /// The first line of a file, read in blocks so a multi-MB transcript is not
    /// loaded whole. `nil` when unreadable or when no newline appears within
    /// `maxBytes` (a first line that long is not one we want to parse anyway).
    static func firstLine(of url: URL, maxBytes: Int = 1 << 20) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var buffer = Data()
        while buffer.count < maxBytes {
            guard let block = try? handle.read(upToCount: 64 * 1024), !block.isEmpty else { break }
            buffer.append(block)
            if let newline = buffer.firstIndex(of: newline) {
                return splitLines(Data(buffer[buffer.startIndex ..< newline])).first ?? ""
            }
        }
        guard !buffer.isEmpty, buffer.count < maxBytes else { return nil }
        return splitLines(buffer).first
    }

    /// Split JSONL bytes on `\n` (tolerating `\r\n`), decoding each line as UTF-8.
    /// Byte splitting avoids the CharacterSet scan and the 2-3x transient String
    /// peak of `components(separatedBy: .newlines)` on multi-MB transcripts.
    static func splitLines(_ data: Data) -> [String] {
        var lines = data.split(separator: newline, omittingEmptySubsequences: false)
            .map { slice -> String in
                var slice = slice
                if slice.last == carriageReturn { slice = slice.dropLast() }
                // Lossy on purpose: a transcript line with a bad byte still parses.
                return String(decoding: slice, as: UTF8.self)
            }
        // Drop a single trailing empty line (the common case of a file ending
        // in a newline), but keep genuinely empty intermediate lines.
        if lines.last?.isEmpty == true {
            lines.removeLast()
        }
        return lines
    }
}
