import Foundation

/// Per-file incremental fold state, shared by the Claude and Codex scanners: each
/// transcript keeps its folded `State` plus the byte offset it was folded up to,
/// so a scan reads only what was appended since.
///
/// - An unchanged file (same mtime, same identity) is not even opened.
/// - A changed file resumes from its offset; a failed resume (offset past EOF:
///   truncated) restarts from byte 0 with a fresh state.
/// - A file whose identity changed (replaced, e.g. by an atomic rewrite) restarts
///   from byte 0 even when it is as large or larger — resuming would fold the new
///   file's middle onto the old file's state.
/// - A file that can't be read this scan keeps its cached entry, so the session
///   stays visible and the next scan retries.
/// - Each file is refreshed inside its own autorelease pool: a cold scan of a
///   multi-GB corpus otherwise held every file's Foundation temporaries until the
///   scan ended (measured 10.7 GB peak RSS vs ~1.9 GB with the pool).
struct IncrementalFileCache<State: Sendable>: Sendable {
    struct Entry: Sendable {
        let modifiedAt: Date
        let fileID: UInt64?
        /// Resume point: first byte after the last consumed newline.
        let byteOffset: Int64
        let state: State
        /// Unique per folded content: a new number whenever the entry is refreshed,
        /// so values derived from several entries can be cached against them.
        let version: Int
    }

    /// Feeds each complete line at/after the offset to the body; returns the resume
    /// offset, or `nil` when unreadable or the offset is past EOF.
    typealias Reader = (TranscriptRef, Int64, (Data) -> Void) -> Int64?

    /// Keyed by file path (session ids could collide across scan roots).
    private var entries: [String: Entry] = [:]
    private var lastVersion = 0

    func entry(forPath path: String) -> Entry? {
        entries[path]
    }

    /// Bring every ref's entry up to date and forget files no longer discovered.
    /// Returns the refs that have an entry, in `refs` order.
    mutating func update(
        refs: [TranscriptRef],
        read: Reader,
        fresh: () -> State,
        fold: @escaping (inout State, Data) -> Void,
    ) -> [(ref: TranscriptRef, entry: Entry)] {
        var next: [String: Entry] = [:]
        var result: [(ref: TranscriptRef, entry: Entry)] = []
        for ref in refs {
            let key = ref.url.path
            let cached = entries[key]
            let entry: Entry?
            if let cached, cached.modifiedAt == ref.modifiedAt, cached.fileID == ref.fileID {
                entry = cached // unchanged file: not even opened
            } else {
                let refreshed = autoreleasepool { Self.refreshed(
                    ref,
                    cached: cached,
                    read: read,
                    fresh: fresh,
                    fold: fold,
                ) }
                entry = refreshed.map { folded in
                    lastVersion += 1
                    return Entry(modifiedAt: ref.modifiedAt, fileID: ref.fileID, byteOffset: folded.offset,
                                 state: folded.state, version: lastVersion)
                } ?? cached
            }
            guard let entry else { continue }
            next[key] = entry
            result.append((ref, entry))
        }
        entries = next
        return result
    }

    /// The file's new `(offset, state)`, or `nil` when it can't be read this scan.
    private static func refreshed(
        _ ref: TranscriptRef, cached: Entry?, read: Reader, fresh: () -> State,
        fold: @escaping (inout State, Data) -> Void,
    ) -> (offset: Int64, state: State)? {
        // Only the same file can be resumed; a replaced one starts over.
        let resumable = cached.flatMap { $0.fileID == ref.fileID ? $0 : nil }
        if let resumable {
            if let folded = folded(ref, from: resumable.byteOffset, onto: resumable.state, read: read, fold: fold) {
                return folded
            }
            // Already read from 0 and failed: unreadable, not truncated.
            if resumable.byteOffset == 0 { return nil }
        }
        return folded(ref, from: 0, onto: fresh(), read: read, fold: fold)
    }

    private static func folded(
        _ ref: TranscriptRef, from offset: Int64, onto initial: State, read: Reader,
        fold: @escaping (inout State, Data) -> Void,
    ) -> (offset: Int64, state: State)? {
        var state = initial
        guard let end = read(ref, offset, { fold(&state, $0) }) else { return nil }
        return (end, state)
    }
}
