import Foundation

/// The last lines of a transcript, for the auto-resume cutoff gate. Reads only the
/// file's tail: it runs every scan while a resume window is open, and transcripts
/// reach hundreds of MB. The file comes from the scan (`ScanResult.transcriptURLs`),
/// so nothing searches the disk for it.
public enum TranscriptTail {
    public static let defaultReadBytes = 256 * 1024

    /// Last `maxLines` non-empty lines of `url`; `[]` when unreadable.
    public static func lines(of url: URL, maxLines: Int = 40, readBytes: Int = defaultReadBytes) -> [String] {
        guard let tail = tailBytes(of: url, count: readBytes) else { return [] }
        let content = String(decoding: tail.data, as: UTF8.self)
        var lines = content.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        // The first line of a mid-file read is almost certainly cut in half.
        if tail.truncated, lines.count > 1 { lines.removeFirst() }
        return Array(lines.suffix(maxLines))
    }

    /// The last `count` bytes; `truncated` when the file was longer than that (so the
    /// first line of `data` may start mid-line).
    private static func tailBytes(of url: URL, count: Int) -> (data: Data, truncated: Bool)? {
        guard count > 0, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let truncated = end > UInt64(count)
        let start = truncated ? end - UInt64(count) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        return (data, truncated)
    }
}
