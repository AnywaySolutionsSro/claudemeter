import Foundation

/// A reference to a single Claude Code transcript file on disk.
///
/// The `id` is the session identifier, which equals the transcript filename
/// stem (the filename with the `.jsonl` extension removed).
public struct TranscriptRef: Sendable, Equatable, Identifiable {
    /// Session id = transcript filename stem (no `.jsonl`).
    public let id: String
    /// On-disk location of the transcript.
    public let url: URL
    /// Where the transcript came from (CLI vs. desktop app).
    public let origin: SessionOrigin
    /// Optional human-readable title (not derived here; always `nil` for now).
    public let title: String?
    /// File content modification date.
    public let modifiedAt: Date
    /// For a subagent transcript (`…/<sessionId>/subagents/agent-*.jsonl`), the
    /// parent session id its usage belongs to; `nil` for top-level transcripts.
    public let parentID: String?
    /// The file's identity (inode). A transcript replaced by another file — even
    /// one as large or larger, which a past-EOF check can't see — has a new one,
    /// so the scanner restarts it from byte 0 instead of resuming mid-content.
    /// `nil` when unknown (both sides `nil` compare equal).
    public let fileID: UInt64?

    public init(id: String, url: URL, origin: SessionOrigin, title: String?, modifiedAt: Date,
                parentID: String? = nil, fileID: UInt64? = nil) {
        self.id = id
        self.url = url
        self.origin = origin
        self.title = title
        self.modifiedAt = modifiedAt
        self.parentID = parentID
        self.fileID = fileID
    }

    /// Resource keys discovery prefetches so `modifiedAt` and `fileID` cost no extra stat.
    static let resourceKeys: [URLResourceKey] = [.contentModificationDateKey, .fileIdentifierKey]

    /// `(modifiedAt, fileID)` of `url`; the epoch and `nil` when unreadable.
    static func stamp(of url: URL) -> (modifiedAt: Date, fileID: UInt64?) {
        let values = try? url.resourceValues(forKeys: Set(resourceKeys))
        return (values?.contentModificationDate ?? Date(timeIntervalSince1970: 0), values?.fileIdentifier)
    }
}

/// Discovers transcript files and reads their lines.
public protocol TranscriptDiscovering: Sendable {
    /// All discovered transcripts: CLI refs first, then desktop refs.
    func discover() -> [TranscriptRef]
    /// Feeds each complete line at/after `fromByteOffset` to `body` as bytes (a
    /// partial trailing line is left unconsumed) and returns the resume offset.
    /// `nil` on read failure or when the offset is past the end of the file
    /// (truncation — the caller restarts from 0).
    func readLines(of ref: TranscriptRef, fromByteOffset: Int64, _ body: (Data) -> Void) -> Int64?
}

/// Filesystem discovery of Claude Code transcript files from two scan roots:
///
/// - **CLI** (`~/.claude/projects`): each immediate subdirectory is a project,
///   and `*.jsonl` files directly inside it are transcripts.
/// - **Desktop** (`~/Library/Application Support/Claude/local-agent-mode-sessions`):
///   transcripts are nested under a `…/.claude/projects/…` path.
///
/// In both cases, transcripts under a `<sessionId>/subagents/` directory (at any
/// depth) are included with that session as their `parentID`, so their usage folds
/// into the parent session; a missing root simply contributes nothing (never crashes).
///
/// `@unchecked Sendable`: `FileManager` is not `Sendable`, but it is only used for
/// read-only enumeration and no shared state is mutated.
public struct TranscriptSource: TranscriptDiscovering, @unchecked Sendable {
    private let cliRoot: URL
    private let desktopRoot: URL
    private let fileManager: FileManager

    public init(cliRoot: URL = TranscriptSource.defaultCLIRoot,
                desktopRoot: URL = TranscriptSource.defaultDesktopRoot,
                fileManager: FileManager = .default) {
        self.cliRoot = cliRoot
        self.desktopRoot = desktopRoot
        self.fileManager = fileManager
    }

    /// `~/.claude/projects`.
    public static var defaultCLIRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
    }

    /// `~/Library/Application Support/Claude/local-agent-mode-sessions`.
    public static var defaultDesktopRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("local-agent-mode-sessions", isDirectory: true)
    }

    public func discover() -> [TranscriptRef] {
        discoverCLI() + discoverDesktop()
    }

    public func readLines(of ref: TranscriptRef, fromByteOffset offset: Int64, _ body: (Data) -> Void) -> Int64? {
        TranscriptFileReader.forEachLine(of: ref.url, fromByteOffset: offset, body)
    }

    // MARK: - CLI

    /// For each immediate subdirectory of `cliRoot`, collect `*.jsonl` files
    /// directly inside it, plus subagent transcripts anywhere under
    /// `<sessionDir>/subagents/` (attributed to that session).
    private func discoverCLI() -> [TranscriptRef] {
        guard let projectDirs = try? fileManager.contentsOfDirectory(
            at: cliRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles],
        ) else {
            return []
        }

        return projectDirs.flatMap { projectDir -> [TranscriptRef] in
            guard isDirectory(projectDir), let entries = try? fileManager.contentsOfDirectory(
                at: projectDir,
                includingPropertiesForKeys: TranscriptRef.resourceKeys + [.isDirectoryKey],
                options: [.skipsHiddenFiles],
            ) else {
                return []
            }
            var refs: [TranscriptRef] = []
            for url in entries {
                if isTranscriptFile(url) {
                    refs.append(makeRef(url: url, origin: .cli))
                } else if isDirectory(url) {
                    refs.append(contentsOf: subagentRefs(inSessionDir: url, origin: .cli))
                }
            }
            return refs
        }
    }

    /// Every `.jsonl` under `<sessionDir>/subagents/`, attributed to the session
    /// dir's name. Walked recursively: Workflow-tool agents live one level deeper
    /// (`subagents/workflows/wf_*/agent-*.jsonl`) and were once missed entirely.
    private func subagentRefs(inSessionDir sessionDir: URL, origin: SessionOrigin) -> [TranscriptRef] {
        let subagentsDir = sessionDir.appendingPathComponent("subagents", isDirectory: true)
        guard isDirectory(subagentsDir),
              let enumerator = fileManager.enumerator(
                  at: subagentsDir,
                  includingPropertiesForKeys: TranscriptRef.resourceKeys + [.isRegularFileKey],
                  options: [.skipsHiddenFiles],
              )
        else {
            return []
        }
        var refs: [TranscriptRef] = []
        for case let url as URL in enumerator where isTranscriptFile(url) {
            refs.append(makeRef(url: url, origin: origin, parentID: sessionDir.lastPathComponent))
        }
        return refs
    }

    // MARK: - Desktop

    /// Recursively walk `desktopRoot` for `*.jsonl` files whose full path
    /// contains `/.claude/projects/`; one under `<sessionId>/subagents/` is
    /// attributed to that session.
    private func discoverDesktop() -> [TranscriptRef] {
        // Do NOT skip hidden files here: the transcripts live under a `.claude`
        // directory, which is hidden, so skipping hidden entries would prevent
        // the enumerator from ever descending into it.
        guard let enumerator = fileManager.enumerator(
            at: desktopRoot,
            includingPropertiesForKeys: TranscriptRef.resourceKeys + [.isRegularFileKey],
        ) else {
            return []
        }

        var refs: [TranscriptRef] = []
        for case let url as URL in enumerator {
            guard isTranscriptFile(url), url.path.contains("/.claude/projects/") else { continue }
            refs.append(makeRef(url: url, origin: .desktop, parentID: subagentParentID(of: url)))
        }
        return refs
    }

    /// For `…/<sessionId>/subagents/agent-x.jsonl`, the `<sessionId>` component;
    /// nil when the path has no `subagents` component.
    private func subagentParentID(of url: URL) -> String? {
        let components = url.pathComponents
        guard let index = components.lastIndex(of: "subagents"), index > 0 else { return nil }
        return components[index - 1]
    }

    // MARK: - Helpers

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func isTranscriptFile(_ url: URL) -> Bool {
        url.pathExtension == "jsonl"
    }

    private func makeRef(url: URL, origin: SessionOrigin, parentID: String? = nil) -> TranscriptRef {
        let id = url.deletingPathExtension().lastPathComponent
        let stamp = TranscriptRef.stamp(of: url)
        return TranscriptRef(id: id, url: url, origin: origin, title: nil, modifiedAt: stamp.modifiedAt,
                             parentID: parentID, fileID: stamp.fileID)
    }
}
