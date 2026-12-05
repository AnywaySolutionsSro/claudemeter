@testable import ClaudeMeterCore
import Foundation
import Testing

struct SampleHistoryFileTests {
    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SampleHistoryFileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let sample = UsageSample(timestamp: Date(timeIntervalSince1970: 1_800_000_000),
                                     sessionUtilization: 12, sessionResetsAt: nil, weeklyUtilization: 30)

    @Test func missingFileIsAnEmptyHistory() throws {
        let file = try SampleHistoryFile(name: "codex-history.json", directory: tempDirectory())
        #expect(file.load().isEmpty)
    }

    @Test func corruptFileIsAnEmptyHistory() throws {
        let directory = try tempDirectory()
        try Data("{not json".utf8).write(to: directory.appendingPathComponent("codex-history.json"))
        #expect(SampleHistoryFile(name: "codex-history.json", directory: directory).load().isEmpty)
    }

    @Test func savedSamplesRoundTripAndRemoveClears() throws {
        let directory = try tempDirectory().appendingPathComponent("nested", isDirectory: true)
        let file = SampleHistoryFile(name: "codex-history.json", directory: directory)
        try file.save([sample])
        #expect(file.load() == [sample])
        file.remove()
        #expect(file.load().isEmpty)
    }

    /// A failed write is reported, never swallowed, so the app can log it.
    @Test func failedSaveThrows() throws {
        let blocker = try tempDirectory().appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: blocker)
        let file = SampleHistoryFile(name: "history.json", directory: blocker)
        #expect(throws: (any Error).self) { try file.save([sample]) }
    }

    /// A save that cannot complete leaves the previous history readable: the write is
    /// atomic, and a truncated file would decode as an empty history.
    @Test func failedSaveKeepsThePreviousHistory() throws {
        let directory = try tempDirectory()
        let file = SampleHistoryFile(name: "history.json", directory: directory)
        try file.save([sample])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        #expect(throws: (any Error).self) { try file.save([sample, sample]) }
        #expect(file.load() == [sample])
    }
}
