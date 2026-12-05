import Foundation

/// The product of one Codex scan: Codex sessions (sorted by total tokens,
/// descending), the live Codex processes, which sessions may be armed, the
/// account's newest limit reading and whether Codex is "present" at all.
public struct CodexScanResult: Sendable, Equatable {
    public let sessions: [SessionUsage]
    public let processes: [LiveProcess]
    public let armableSessionIDs: [String]
    /// Owning terminal per running session with a unique live process.
    public let terminalKinds: [String: TerminalKind]
    /// Session id → its rollout, for reading its tail.
    public let transcriptURLs: [String: URL]
    /// `CodexLimits.newest` over every per-id reading of every non-import session.
    public let limits: CodexLimitReading?
    /// At least one non-import session has used tokens or carries a limit reading.
    /// Gates every Codex surface in the UI.
    public let isPresent: Bool

    public init(sessions: [SessionUsage], processes: [LiveProcess], armableSessionIDs: [String],
                terminalKinds: [String: TerminalKind] = [:], transcriptURLs: [String: URL] = [:],
                limits: CodexLimitReading?, isPresent: Bool) {
        self.sessions = sessions
        self.processes = processes
        self.armableSessionIDs = armableSessionIDs
        self.terminalKinds = terminalKinds
        self.transcriptURLs = transcriptURLs
        self.limits = limits
        self.isPresent = isPresent
    }
}

/// Codex counterpart of `SessionScanner`: discovers `rollout-*.jsonl` transcripts,
/// folds each file's newly appended lines into its cached `CodexSessionState`
/// (unchanged files aren't opened), resolves liveness from Codex CLI processes and
/// computes the armable set.
///
/// Imported Claude threads are re-evaluated **every scan** against the current
/// imports file, not the flag cached at fold time: the imports file can appear
/// after a transcript was first folded.
public actor CodexScanner {
    /// The only originator a terminal session writes; nothing else is ever armable.
    static let terminalOriginator = "codex-tui"

    private let source: CodexTranscriptDiscovering
    private let processProbe: ProcessProbing
    private let resolver: RunningResolver
    private let canonicalize: @Sendable (String) -> String
    private let executablePathForPID: @Sendable (Int32) -> String?
    private let parentPIDForPID: @Sendable (Int32) -> Int32
    private let terminalDetector = TerminalDetector()
    private var files = IncrementalFileCache<CodexSessionState>()
    /// Paths of the last scan's non-import transcripts.
    private var includedPaths: [String] = []

    public init(
        source: CodexTranscriptDiscovering,
        processProbe: ProcessProbing,
        resolver: RunningResolver = RunningResolver(),
        canonicalize: @escaping @Sendable (String) -> String = SessionScanner.realPath,
        executablePathForPID: @escaping @Sendable (Int32) -> String? = { LibprocProcessProbe.executablePathForPID($0) },
        parentPIDForPID: @escaping @Sendable (Int32) -> Int32 = { LibprocProcessProbe.parentPIDForPID($0) },
    ) {
        self.source = source
        self.processProbe = processProbe
        self.resolver = resolver
        self.canonicalize = canonicalize
        self.executablePathForPID = executablePathForPID
        self.parentPIDForPID = parentPIDForPID
    }

    public func scan(now: Date) -> CodexScanResult {
        let source = source
        let refs = source.discover()
        let importedIDs = source.importedIDs()
        let folded = files.update(
            refs: refs,
            read: { source.readLines(of: $0, fromByteOffset: $1, $2) },
            fresh: { CodexSessionState() },
            fold: { state, line in state.fold(line: line, importedIDs: importedIDs) },
        )
        let included = folded
            .filter { !Self.isImport($0.entry.state, refID: $0.ref.id, importedIDs: importedIDs) }
            .map { (ref: $0.ref, state: $0.entry.state) }
        includedPaths = included.map(\.ref.url.path)

        let usages = included.map { usage(ref: $0.ref, state: $0.state) }
        let processes = processProbe.liveCodexProcesses()
        let resolved = resolver.resolve(
            sessions: usages, tool: .codex,
            liveCwdCounts: LibprocProcessProbe.tally(processes: processes),
            desktopAppRunning: false,
            activityAt: Dictionary(included.map { ($0.ref.id, $0.ref.modifiedAt) }, uniquingKeysWith: max),
            now: now,
        )
        let terminalIDs = Set(included.filter { $0.state.originator == Self.terminalOriginator }.map(\.ref.id))
        let kinds = SessionTerminals.kinds(sessions: resolved, processes: processes, detect: detectTerminal)
        return CodexScanResult(
            sessions: resolved.sorted { $0.totalTokens > $1.totalTokens },
            processes: processes,
            armableSessionIDs: SessionTerminals.armableIDs(sessions: resolved, kinds: kinds) {
                $0.origin == .codexCLI && terminalIDs.contains($0.id)
            },
            terminalKinds: kinds,
            transcriptURLs: Dictionary(
                included.map { ($0.ref.id, $0.ref.url) },
                uniquingKeysWith: { first, _ in first },
            ),
            limits: CodexLimits.newest(included.compactMap(\.state.latestLimits)),
            isPresent: included.contains { $0.state.isCodexWork },
        )
    }

    /// Every past limit reading the last scan's non-import transcripts carry (one per
    /// minute per session and `limit_id`, unordered), to seed Codex's history.
    public func limitReadingHistory() -> [CodexLimitReading] {
        includedPaths.compactMap { files.entry(forPath: $0) }.flatMap { $0.state.limitHistoryByID.values.joined() }
    }

    /// An imported Claude thread that has not accrued Codex tokens. Checked against
    /// this scan's imports file as well as the flag set when its lines were folded.
    static func isImport(_ state: CodexSessionState, refID: String, importedIDs: Set<String>) -> Bool {
        guard state.isLegacyHistory, state.tokens.total == 0 else { return false }
        return state.isImportedLegacy || importedIDs.contains(state.id ?? refID)
    }

    private func usage(ref: TranscriptRef, state: CodexSessionState) -> SessionUsage {
        SessionUsage(
            id: ref.id,
            origin: ref.origin,
            projectPath: state.cwd.map(canonicalize) ?? "",
            title: ref.title,
            models: state.models,
            lastModel: state.model,
            tokens: state.tokens,
            messageCount: state.turnCount,
            firstActivity: state.firstActivity ?? ref.modifiedAt,
            lastActivity: state.lastActivity ?? ref.modifiedAt,
            // Codex reports cumulative totals, not per-turn usage: no burn window.
            burnRate: 0,
            tool: .codex,
        )
    }

    private func detectTerminal(_ pid: Int32) -> TerminalKind {
        terminalDetector.detect(startPID: pid, executablePathForPID: executablePathForPID,
                                parentPIDForPID: parentPIDForPID)
    }
}
