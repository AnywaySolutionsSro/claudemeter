import Foundation

/// The product of one scan: every session (sorted by total tokens, descending),
/// the live processes found by the probe, which sessions may be armed (running +
/// unique process + drivable terminal), each running session's terminal and each
/// session's transcript — all computed off the main actor so the app layer never
/// probes the pid table, walks parent chains or searches the disk again.
public struct ScanResult: Sendable, Equatable {
    public let sessions: [SessionUsage]
    public let processes: [LiveProcess]
    public let armableSessionIDs: [String]
    /// Owning terminal per running session with a unique live process.
    public let terminalKinds: [String: TerminalKind]
    /// Session id → its own (parent) transcript, for reading its tail.
    public let transcriptURLs: [String: URL]

    public init(sessions: [SessionUsage], processes: [LiveProcess] = [], armableSessionIDs: [String] = [],
                terminalKinds: [String: TerminalKind] = [:], transcriptURLs: [String: URL] = [:]) {
        self.sessions = sessions
        self.processes = processes
        self.armableSessionIDs = armableSessionIDs
        self.terminalKinds = terminalKinds
        self.transcriptURLs = transcriptURLs
    }
}

/// Orchestrates a full sessions scan: discover transcripts, fold each file's
/// newly appended lines into its cached accumulator (files whose modification
/// date is unchanged aren't even opened), resolve which are live, and rank them.
///
/// An `actor` because it owns the mutable per-file cache; all dependencies are
/// injected so it is fully testable with fakes.
public actor SessionScanner {
    /// A session's parent + subagent accumulators merged, valid while the
    /// versions of the entries it was merged from are unchanged.
    private struct MergedEntry {
        let versions: [Int]
        let accumulator: SessionAccumulator
    }

    private let discoverer: TranscriptDiscovering
    private let processProbe: ProcessProbing
    private let desktopDetector: DesktopAppDetecting
    private let parser: TranscriptParser
    private let resolver: RunningResolver
    private let burnWindow: TimeInterval
    private let canonicalize: @Sendable (String) -> String
    private let executablePathForPID: @Sendable (Int32) -> String?
    private let parentPIDForPID: @Sendable (Int32) -> Int32
    private let terminalDetector = TerminalDetector()
    private var files = IncrementalFileCache<SessionAccumulator>()
    /// Keyed by the parent transcript's path.
    private var mergedByParent: [String: MergedEntry] = [:]
    /// Diagnostic only: how many merges the last scan had to compute (cache misses).
    /// Nothing in the app reads it; it is the one observable proof that a warm scan
    /// does no merge work (`SessionMergeTests`), which the results alone can't show —
    /// a cache hit and a re-merge produce identical sessions. Costs one `Int`.
    private(set) var lastScanMergeCount = 0

    public init(
        discoverer: TranscriptDiscovering,
        processProbe: ProcessProbing,
        desktopDetector: DesktopAppDetecting,
        parser: TranscriptParser = TranscriptParser(),
        resolver: RunningResolver = RunningResolver(),
        burnWindow: TimeInterval = 300,
        canonicalize: @escaping @Sendable (String) -> String = SessionScanner.realPath,
        executablePathForPID: @escaping @Sendable (Int32) -> String? = { LibprocProcessProbe.executablePathForPID($0) },
        parentPIDForPID: @escaping @Sendable (Int32) -> Int32 = { LibprocProcessProbe.parentPIDForPID($0) },
    ) {
        self.discoverer = discoverer
        self.processProbe = processProbe
        self.desktopDetector = desktopDetector
        self.parser = parser
        self.resolver = resolver
        self.burnWindow = burnWindow
        self.canonicalize = canonicalize
        self.executablePathForPID = executablePathForPID
        self.parentPIDForPID = parentPIDForPID
    }

    /// Kernel-truth canonicalization (matches libproc's resolved cwds, including
    /// the `/tmp` -> `/private/tmp` prefix that Foundation's symlink resolution
    /// deliberately strips). Unresolvable paths (deleted dirs) pass through.
    public static let realPath: @Sendable (String) -> String = { path in
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath(path, &buffer) != nil else { return path }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    public func scan(now: Date) -> ScanResult {
        let refs = discoverer.discover()
        let (discoverer, burnWindow, parser) = (discoverer, burnWindow, parser)
        let folded = files.update(
            refs: refs,
            read: { discoverer.readLines(of: $0, fromByteOffset: $1, $2) },
            fresh: { SessionAccumulator(burnWindow: burnWindow) },
            fold: { accumulator, line in
                if let record = parser.record(fromLine: line) { accumulator.fold(record) }
            },
        )
        let usages = sessionUsages(folded: folded, now: now)

        let processes = processProbe.liveClaudeProcesses()
        let resolved = resolver.resolve(
            sessions: usages, tool: .claude,
            liveCwdCounts: LibprocProcessProbe.tally(processes: processes),
            desktopAppRunning: desktopDetector.isClaudeDesktopRunning(),
            activityAt: Self.activityAt(refs), now: now,
        )
        let kinds = SessionTerminals.kinds(sessions: resolved, processes: processes, detect: detectTerminal)
        let parentURLs = folded.filter { $0.ref.parentID == nil }.map { ($0.ref.id, $0.ref.url) }
        return ScanResult(
            sessions: resolved.sorted { $0.totalTokens > $1.totalTokens },
            processes: processes,
            armableSessionIDs: SessionTerminals.armableIDs(sessions: resolved, kinds: kinds),
            terminalKinds: kinds,
            transcriptURLs: Dictionary(parentURLs, uniquingKeysWith: { first, _ in first }),
        )
    }

    private func detectTerminal(_ pid: Int32) -> TerminalKind {
        terminalDetector.detect(startPID: pid, executablePathForPID: executablePathForPID,
                                parentPIDForPID: parentPIDForPID)
    }

    /// Session activity signal for liveness = the transcript file's mtime (moves on
    /// user messages too, unlike the last assistant record), taking the newest of
    /// the parent file and its subagent files.
    private static func activityAt(_ refs: [TranscriptRef]) -> [String: Date] {
        var activityAt: [String: Date] = [:]
        for ref in refs {
            let sessionID = ref.parentID ?? ref.id
            activityAt[sessionID] = max(activityAt[sessionID] ?? .distantPast, ref.modifiedAt)
        }
        return activityAt
    }

    /// Usage is re-snapshot each scan so the burn rate decays with `now` even for
    /// files that haven't changed. Subagent usage folds into its parent session
    /// (the parent transcript's cwd wins for process matching); the merge is cached
    /// per parent and recomputed only when one of its files changed. projectPath ""
    /// => derive the real cwd from the records, then canonicalize it to kernel
    /// truth so it matches the probe's cwds.
    private func sessionUsages(
        folded: [(ref: TranscriptRef, entry: IncrementalFileCache<SessionAccumulator>.Entry)],
        now: Date,
    ) -> [SessionUsage] {
        var subagentsByParent: [String: [IncrementalFileCache<SessionAccumulator>.Entry]] = [:]
        for (ref, entry) in folded {
            if let parentID = ref.parentID { subagentsByParent[parentID, default: []].append(entry) }
        }
        var nextMerged: [String: MergedEntry] = [:]
        var merges = 0
        var usages: [SessionUsage] = []
        for (ref, entry) in folded where ref.parentID == nil {
            let subagents = subagentsByParent[ref.id] ?? []
            let versions = [entry.version] + subagents.map(\.version)
            let merged: SessionAccumulator
            if let cached = mergedByParent[ref.url.path], cached.versions == versions {
                merged = cached.accumulator
            } else {
                merged = entry.state.merged(with: subagents.map(\.state))
                merges += subagents.isEmpty ? 0 : 1
            }
            nextMerged[ref.url.path] = MergedEntry(versions: versions, accumulator: merged)
            if let usage = merged.usage(id: ref.id, projectPath: "", origin: ref.origin, title: ref.title, now: now) {
                usages.append(usage.withProjectPath(canonicalize(usage.projectPath)))
            }
        }
        mergedByParent = nextMerged
        lastScanMergeCount = merges
        return usages
    }
}
