import ClaudeMeterCore
import SwiftUI

/// The dedicated Settings window content. Split into native macOS preference
/// tabs so each pane fits without scrolling.
struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var auth: AuthModel
    @ObservedObject var updates: UpdateService
    @ObservedObject var apiSpend: ApiSpendStore
    @ObservedObject var chatGPT: ChatGPTAuthModel
    /// Whether Codex has been seen on this machine; its alert toggle stays hidden until then.
    var codexPresent = false

    /// Read from `settings` directly rather than the environment: this view sets
    /// the environment value for its own children, and a value set in `body`
    /// does not apply to the view that sets it.
    private var scale: TextScale { settings.textScale }

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            notificationsTab
                .tabItem { Label("Alerts", systemImage: "bell.badge") }
            autoResumeTab
                .tabItem { Label("Auto-Resume", systemImage: "bolt.fill") }
        }
        .frame(width: scale.pt(460), height: scale.pt(470))
        .environment(\.textScale, scale)
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section(header: sectionHeader("Appearance", "paintbrush.fill", .pink)) {
                Picker("Menu-bar style", selection: $settings.displayMode) {
                    ForEach(DisplayMode.allCases) { Text($0.title).tag($0) }
                }
                // With Codex's limits in the menu bar it is always the battery (one or two
                // tools), so the style would change nothing.
                .disabled(menuBarShowsCodex)
                if menuBarShowsCodex {
                    Text("With Codex connected, the menu bar always shows the battery.")
                        .font(scale.font(10)).foregroundStyle(.secondary)
                }
                Picker("Text size", selection: $settings.textScale) {
                    ForEach(TextScale.allCases) { Text($0.title).tag($0) }
                }
                Picker("Time format", selection: $settings.clockStyle) {
                    ForEach(ClockStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if codexAvailable {
                    toolToggle(.claude, isOn: $settings.showClaude)
                    toolToggle(.codex, isOn: $settings.showCodex)
                }
                Toggle(isOn: launchAtLoginBinding) {
                    Label("Start at login", systemImage: "power")
                }
            }

            Section(header: claudeAccountHeader) {
                if auth.isSignedIn {
                    HStack {
                        Label("Connected", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("Sign out", role: .destructive) { auth.signOut() }
                    }
                } else {
                    Button {
                        auth.beginLogin()
                    } label: {
                        Label("Connect Claude account", systemImage: "link")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if codexAvailable {
                Section(header: sectionHeader("Codex account", "circle.hexagongrid.fill", Color(tool: .codex))) {
                    ChatGPTSettingsSection(chatGPT: chatGPT)
                }
            }

            Section(header: sectionHeader("Updates", "arrow.down.circle.fill", .teal)) {
                UpdateSettingsSection(settings: settings, updates: updates)
            }

            Section(header: sectionHeader("Claude API spend", "dollarsign.circle.fill", .green)) {
                ApiSettingsSection(spend: apiSpend)
            }

            Section {
                Toggle(isOn: $settings.globalHotKeyEnabled) {
                    Label("Toggle the usage window with ⌥⌘U", systemImage: "command")
                }
                Text("Works in every app; switch it off if you use ⌥⌘U elsewhere (View Source in Safari and Chrome).")
                    .font(scale.font(10)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Alerts

    private var notificationsTab: some View {
        Form {
            Section(header: sectionHeader("Notifications", "bell.badge.fill", .orange)) {
                Toggle(isOn: $settings.notificationsEnabled) {
                    Label(NotificationIDs.claudeAlertsLabel(codexPresent: codexPresent), systemImage: "bell")
                }
                .onChange(of: settings.notificationsEnabled) { _, enabled in
                    if enabled { NotificationManager().requestAuthorization() }
                }
                if codexPresent {
                    Toggle(isOn: $settings.codexNotificationsEnabled) {
                        Label("Codex limit alerts", systemImage: "bell")
                    }
                    .onChange(of: settings.codexNotificationsEnabled) { _, enabled in
                        if enabled { NotificationManager().requestAuthorization() }
                    }
                }
                Toggle(isOn: $settings.extraUsageNotificationsEnabled) {
                    Label("Extra usage spend", systemImage: "creditcard")
                }
                .onChange(of: settings.extraUsageNotificationsEnabled) { _, enabled in
                    if enabled { NotificationManager().requestAuthorization() }
                }
                Text("Tells you when paid extra usage starts, reaches 80% of your monthly cap, and hits it.")
                    .font(scale.font(10)).foregroundStyle(.secondary)
            }

            Section(header: sectionHeader("Low-usage Shortcut", "bolt.badge.clock", .yellow)) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Run a Shortcut when usage drops to ≤10%.")
                        .font(scale.font(10)).foregroundStyle(.secondary)
                    TextField("Shortcut name", text: $settings.lowUsageShortcut)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Auto-Resume

    private var autoResumeTab: some View {
        Form {
            Section(header: sectionHeader("Overnight Auto-Resume", "bolt.fill", .orange)) {
                Toggle(isOn: $settings.autoResumeEnabled) {
                    Label("Master switch", systemImage: "power")
                }
                // Enabling the feature is the natural moment to surface the macOS
                // Automation consent — not app launch, not 4am.
                .onChange(of: settings.autoResumeEnabled) { _, enabled in
                    if enabled { authorizeITerm() }
                }
                LabeledContent("Continue text") {
                    TextField("continue", text: $settings.autoResumeContinueText)
                        .textFieldStyle(.roundedBorder).frame(width: 160)
                }
                Text(
                    "Enable this first — it sets up the iTerm2 permission. Then arm individual sessions in the "
                        + "Sessions window; only iTerm2 tabs cut off by the usage limit are nudged on quota refresh.",
                )
                .font(scale.font(10)).foregroundStyle(.secondary)
                Text(
                    "Sleep is handled for you: while any session is armed, ClaudeMeter holds a power assertion that "
                        + "keeps the Mac awake — no Energy settings to change. Just leave the lid open (or run closed "
                        + "with an external display and power connected).",
                )
                .font(scale.font(10)).foregroundStyle(.secondary)
            }

            Section(header: sectionHeader("iTerm2 Permission", "lock.shield.fill", .green)) {
                HStack {
                    Button {
                        authorizeITerm()
                    } label: {
                        Label("Authorize iTerm2 control…", systemImage: "checkmark.shield")
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    if let status = authStatus {
                        Text(status.text).font(scale.font(10, weight: .semibold))
                            .foregroundStyle(status.color)
                    }
                }
                if case let .some(status) = authStatus, status.showsSettingsLink {
                    // A recorded denial can only be undone in System Settings —
                    // deep-link straight to the Automation pane.
                    Button {
                        NSWorkspace.shared.open(
                            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!,
                        )
                    } label: {
                        Label("Open Automation settings…", systemImage: "gearshape")
                    }
                }
                Text(
                    "Grants macOS Automation permission now (iTerm2 must be running) "
                        + "so the first resume can fire unattended.",
                )
                .font(scale.font(10)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    /// Codex is on this Mac or signed in: its toggles and account group appear.
    private var codexAvailable: Bool {
        Settings.codexAvailable(present: codexPresent, connected: chatGPT.isSignedIn)
    }

    /// The menu bar draws Codex's battery (alone or split with Claude's), whatever the style.
    private var menuBarShowsCodex: Bool {
        settings.toolVisibility(codexPresent: codexPresent, codexConnected: chatGPT.isSignedIn)
            .limitTools(claudeSignedIn: auth.isSignedIn, codexConnected: chatGPT.isSignedIn)
            .contains(.codex)
    }

    /// "Show Claude" / "Show Codex": a hidden tool leaves the dropdown, menu bar, widget,
    /// alerts and auto-resume. The last one still on can't be switched off.
    private func toolToggle(_ tool: AgentTool, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label("Show \(ToolPalette.name(for: tool))", systemImage: "eye")
        }
        .disabled(isOn.wrappedValue
            && !ToolVisibility.canHide(tool, showClaude: settings.showClaude, showCodex: settings.showCodex,
                                       codexConnected: chatGPT.isSignedIn))
        .help("Hide it if you only use one subscription; the Sessions window still lists everything")
    }

    /// "Account" for a Claude-only user, exactly as before; once Codex has its own account
    /// group, both say whose account they are.
    private var claudeAccountHeader: some View {
        codexAvailable
            ? sectionHeader("Claude account", "person.crop.circle.fill", Color(tool: .claude))
            : sectionHeader("Account", "person.crop.circle.fill", .blue)
    }

    private func sectionHeader(_ title: String, _ symbol: String, _ tint: Color) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .font(scale.font(12, weight: .semibold))
        .textCase(nil)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(get: { LoginItem.isEnabled }, set: { LoginItem.setEnabled($0) })
    }

    // MARK: - iTerm2 authorization

    @State private var authStatus: AuthStatus?

    private struct AuthStatus {
        let text: String
        let color: Color
        var showsSettingsLink = false
    }

    private func authorizeITerm() {
        switch ITermDriver().authorize() {
        case .granted:
            authStatus = AuthStatus(text: "Authorized ✓", color: .green)
        case .notRunning:
            authStatus = AuthStatus(text: "Start iTerm2 first", color: .orange)
        case let .denied(message):
            authStatus = AuthStatus(text: "Denied — \(message)", color: .red, showsSettingsLink: true)
        }
    }
}
