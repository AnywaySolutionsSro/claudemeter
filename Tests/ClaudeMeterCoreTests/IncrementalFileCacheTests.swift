@testable import ClaudeMeterCore
import Foundation
import Testing

/// The shared per-file fold cache: resume, restart, keep — and a replaced file
/// (new identity) restarts from 0 even when it is as large or larger.
struct IncrementalFileCacheTests {
    /// Line indices stand in for byte offsets; the state is the folded lines.
    private final class Store: @unchecked Sendable {
        var lines: [String] = []
        var fails = false
        private(set) var reads: [Int64] = []

        func read(_: TranscriptRef, _ offset: Int64, _ body: (Data) -> Void) -> Int64? {
            reads.append(offset)
            guard !fails, offset <= Int64(lines.count) else { return nil }
            lines.dropFirst(Int(offset)).forEach { body(Data($0.utf8)) }
            return Int64(lines.count)
        }
    }

    private func ref(modified: TimeInterval, fileID: UInt64?) -> TranscriptRef {
        TranscriptRef(id: "s", url: URL(fileURLWithPath: "/tmp/s.jsonl"), origin: .cli, title: nil,
                      modifiedAt: Date(timeIntervalSince1970: modified), fileID: fileID)
    }

    private func update(_ cache: inout IncrementalFileCache<[String]>, _ store: Store,
                        _ ref: TranscriptRef) -> IncrementalFileCache<[String]>.Entry? {
        cache.update(refs: [ref], read: store.read, fresh: { [] },
                     fold: { $0.append(String(decoding: $1, as: UTF8.self)) }).first?.entry
    }

    @Test func aReplacedFileRestartsFromZeroEvenWhenLarger() {
        var cache = IncrementalFileCache<[String]>()
        let store = Store()
        store.lines = ["a1", "a2"]
        _ = update(&cache, store, ref(modified: 1, fileID: 10))
        // Replaced by a different, longer file: resuming at offset 2 would fold
        // "b3" onto ["a1", "a2"].
        store.lines = ["b1", "b2", "b3"]
        let entry = update(&cache, store, ref(modified: 2, fileID: 11))
        #expect(entry?.state == ["b1", "b2", "b3"])
        #expect(store.reads == [0, 0])
    }

    @Test func theSameFileResumesFromItsOffset() {
        var cache = IncrementalFileCache<[String]>()
        let store = Store()
        store.lines = ["a1"]
        _ = update(&cache, store, ref(modified: 1, fileID: 10))
        store.lines = ["a1", "a2"]
        let entry = update(&cache, store, ref(modified: 2, fileID: 10))
        #expect(entry?.state == ["a1", "a2"])
        #expect(store.reads == [0, 1])
    }

    @Test func aNewIdentityWithTheSameMtimeIsStillReRead() {
        var cache = IncrementalFileCache<[String]>()
        let store = Store()
        store.lines = ["a1"]
        _ = update(&cache, store, ref(modified: 1, fileID: 10))
        store.lines = ["b1"]
        #expect(update(&cache, store, ref(modified: 1, fileID: 11))?.state == ["b1"])
    }

    @Test func versionsChangeOnlyWhenTheEntryIsRefreshed() throws {
        var cache = IncrementalFileCache<[String]>()
        let store = Store()
        store.lines = ["a1"]
        let first = try #require(update(&cache, store, ref(modified: 1, fileID: nil)))
        let unchanged = try #require(update(&cache, store, ref(modified: 1, fileID: nil)))
        #expect(unchanged.version == first.version)
        store.lines = ["a1", "a2"]
        let changed = try #require(update(&cache, store, ref(modified: 2, fileID: nil)))
        #expect(changed.version != first.version)
    }

    @Test func anUnreadableReplacementKeepsTheCachedEntry() {
        var cache = IncrementalFileCache<[String]>()
        let store = Store()
        store.lines = ["a1"]
        _ = update(&cache, store, ref(modified: 1, fileID: 10))
        store.fails = true
        #expect(update(&cache, store, ref(modified: 2, fileID: 11))?.state == ["a1"])
        // Never read before and unreadable now: no entry, one attempt only.
        var fresh = IncrementalFileCache<[String]>()
        let before = store.reads.count
        #expect(update(&fresh, store, ref(modified: 1, fileID: 10)) == nil)
        #expect(store.reads.count == before + 1)
    }

    @Test func vanishedFilesAreForgotten() {
        var cache = IncrementalFileCache<[String]>()
        let store = Store()
        store.lines = ["a1"]
        _ = update(&cache, store, ref(modified: 1, fileID: 10))
        #expect(cache.entry(forPath: "/tmp/s.jsonl") != nil)
        _ = cache.update(refs: [], read: store.read, fresh: { [] }, fold: { _, _ in })
        #expect(cache.entry(forPath: "/tmp/s.jsonl") == nil)
    }
}
