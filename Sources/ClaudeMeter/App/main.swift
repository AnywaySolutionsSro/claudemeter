import AppKit
import ClaudeMeterCore

// Headless smoke/diagnostic mode: scan local transcripts once, print a summary, and exit.
// Used to verify the sessions engine end-to-end without launching the menu-bar UI.
if CommandLine.arguments.contains("--dump-sessions") {
    let scanner = SessionScanner(
        discoverer: TranscriptSource(),
        processProbe: LibprocProcessProbe(),
        desktopDetector: DesktopAppProbe(),
    )
    let codexScanner = SessionMonitor.makeDefaultCodexScanner()
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        let now = Date()
        let result = await scanner.scan(now: now)
        let codex = await codexScanner.scan(now: now)
        let claudeRunning = result.sessions.filter { $0.running == .running }.count
        let total = result.sessions.reduce(0) { $0 + $1.totalTokens }
        print("sessions: \(result.sessions.count)  running: \(claudeRunning)  total: \(Formatting.tokenCount(total))")
        let rows = (result.sessions.prefix(20) + codex.sessions.prefix(20)).sorted { $0.totalTokens > $1.totalTokens }
        for s in rows {
            let dot = s.running == .running ? "●" : "○"
            let origin = s.origin.isTerminal ? "CLI" : "APP"
            let tool = s.effectiveTool == .codex ? "CODEX " : "CLAUDE"
            let burn = String(format: "%.0f", s.burnRate)
            print(
                "\(dot) \(tool) \(origin)  \(Formatting.tokenCount(s.totalTokens).padding(toLength: 6, withPad: " ", startingAt: 0))  +\(Formatting.tokenCount(s.cacheReadTokens)) cached  \(burn) t/m  \(s.projectName)",
            )
        }
        let running = codex.sessions.filter { $0.running == .running }.count
        print(
            "codex: present \(codex.isPresent)  sessions: \(codex.sessions.count)  running: \(running)  processes: \(codex.processes.count)  armable: \(codex.armableSessionIDs.count)",
        )
        if let reading = codex.limits {
            for gauge in CodexLimits.snapshot(from: reading, now: now).gauges {
                print(
                    "codex limit: \(gauge.label) \(Int(gauge.percentLeft))% left  resets \(gauge.resetsAt.map { "\($0)" } ?? "—")  as of \(reading.observedAt)",
                )
            }
        }
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
}

// Diagnostic: fetch live Codex usage with the stored ChatGPT login and print the
// response's STRUCTURE only — key paths and value types, never values or tokens.
if CommandLine.arguments.contains("--codex-usage-dump") {
    // Never refreshes: a refresh here would rotate the token the running app holds.
    let semaphore = DispatchSemaphore(value: 0)
    var status: Int32 = 0
    Task {
        defer { semaphore.signal() }
        let account = ChatGPTAccountStore()
        guard account.exists else {
            print("not signed in to ChatGPT (Settings → Codex → Sign in to ChatGPT)")
            status = 1
            return
        }
        do {
            let now = Date()
            let data = try await ChatGPTUsageClient(account: account).fetchRaw(now: now, allowRefresh: false)
            print("GET \(ChatGPTAuth.usageURL.absoluteString): \(data.count) bytes")
            JSONShape.describe(data).forEach { print("  \($0)") }
            if let reading = WhamUsageDecoder.decode(data, observedAt: now) {
                let minutes = reading.windows.map { "\($0.windowMinutes) min" }.joined(separator: ", ")
                print(
                    "decoded: \(reading.windows.count) window(s) [\(minutes)]  reached: \(reading.reachedType != nil)",
                )
            } else {
                print("decoded: NO — unrecognised shape, the app keeps the previous reading")
            }
        } catch ChatGPTError.tokenExpired {
            print("token expired; let the app refresh it (open the ClaudeMeter dropdown), then retry")
            status = 1
        } catch {
            print("FAILED: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            status = 1
        }
    }
    semaphore.wait()
    exit(status)
}

// Diagnostic: report where the widget snapshot resolves and whether writing works.
if CommandLine.arguments.contains("--snapshot-test") {
    let inbox = SessionMonitor.widgetInboxURL()
    FileHandle.standardError.write(Data("widget inbox URL: \(inbox.path)\n".utf8))
    let snapshot = SessionSnapshot.make(from: [], now: Date())
    let store = SnapshotStore()
    do {
        try store.write(snapshot, to: inbox)
        FileHandle.standardError.write(Data("widget inbox write: OK\n".utf8))
    } catch {
        FileHandle.standardError.write(Data("widget inbox write FAILED: \(error)\n".utf8))
    }
    exit(0)
}

// Diagnostics: `--update-check` runs the updater's check + download + verification
// headlessly and prints every decision (nothing installed, staged bundle deleted).
// `--update-install` additionally performs the real swap + relaunch when the
// bundle is in place (quit the GUI instance first: `pkill -x ClaudeMeter`).
if CommandLine.arguments.contains("--update-check") || CommandLine.arguments.contains("--update-install") {
    let performInstall = CommandLine.arguments.contains("--update-install")
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    let mode = UpdatePolicy.installMode(
        bundleURL: Bundle.main.bundleURL,
        homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
        canWriteParent: { FileManager.default.isWritableFile(atPath: $0.path) },
    )
    print("running: \(version)  bundle: \(Bundle.main.bundleURL.path)\ninstall mode: \(mode)")
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        defer { semaphore.signal() }
        do {
            let latest = try await GitHubReleaseClient().fetchLatest()
            let decision = UpdatePolicy.decide(current: AppVersion(version), latest: latest, skipped: nil)
            print("latest: \(latest?.tagName ?? "none")  decision: \(decision)")
            guard let latest else { return }
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ClaudeMeterUpdateCheck-\(UUID().uuidString)", isDirectory: true)
            let staged = try await UpdateInstaller().stage(latest, into: root) { print(String(
                format: "  download %3.0f%%",
                $0 * 100,
            )) }
            print("staged + verified: \(staged.bundlePath)")
            if performInstall, case let .inPlace(bundleURL) = mode, case .available = decision {
                print("installing over \(bundleURL.path) and relaunching…")
                try await UpdateInstaller().install(staged, over: bundleURL)
                return
            }
            try? FileManager.default.removeItem(at: root)
        } catch {
            print("FAILED: \(error.localizedDescription)")
        }
    }
    semaphore.wait()
    exit(0)
}

// Menu-bar–only agent: no Dock icon, no main window, no Cmd-Tab entry.
// Top-level code is nonisolated, but it executes on the main thread, so we assume main-actor
// isolation to construct the @MainActor delegate. `run()` blocks here, keeping `delegate` alive.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}
