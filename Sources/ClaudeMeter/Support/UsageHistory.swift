import ClaudeMeterCore
import Foundation
import os

/// Persists a rolling window of Claude `UsageSample`s to `history.json`, powering
/// burn-rate, sparklines, averages, and weekly stats across launches.
enum UsageHistory {
    private static let file = SampleHistoryFile(name: "history.json")

    static func load() -> [UsageSample] { file.load() }

    /// Append a sample, trim to the cap, persist, and return the new history.
    static func append(_ sample: UsageSample, to existing: [UsageSample]) -> [UsageSample] {
        let all = CodexHistory.appending([sample], to: existing)
        HistoryWriter.save(all, to: file)
        return all
    }

    /// Drop all samples (sign-out): burn rate and pace must not carry over between accounts.
    static func clear() { file.remove() }
}

/// Codex's own history, in `codex-history.json` beside Claude's. Never mixed with
/// `history.json`: both tools have a "Weekly" window, and a Claude sign-out must not
/// erase Codex's pace (Codex has no sign-in of its own).
enum CodexUsageHistory {
    private static let file = SampleHistoryFile(name: "codex-history.json")

    static func load() -> [UsageSample] { file.load() }

    /// Append the samples `CodexHistory` chose, persisting only when there are any.
    static func append(_ samples: [UsageSample], to existing: [UsageSample]) -> [UsageSample] {
        guard !samples.isEmpty else { return existing }
        let all = CodexHistory.appending(samples, to: existing)
        HistoryWriter.save(all, to: file)
        return all
    }

    /// Persist `samples` as the whole history (a backfill) and return them.
    static func replace(with samples: [UsageSample]) -> [UsageSample] {
        HistoryWriter.save(samples, to: file)
        return samples
    }
}

/// Saves a history file and logs a failed write (the in-memory history stays good,
/// and the next successful write catches the file up).
private enum HistoryWriter {
    private static let log = Logger(subsystem: "com.jakubzak.claudemeter", category: "history")

    static func save(_ samples: [UsageSample], to file: SampleHistoryFile) {
        do {
            try file.save(samples)
        } catch {
            log.error("\(file.name, privacy: .public): write failed — \(String(describing: error), privacy: .public)")
        }
    }
}
