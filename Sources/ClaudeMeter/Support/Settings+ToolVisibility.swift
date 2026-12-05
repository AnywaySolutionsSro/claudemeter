import ClaudeMeterCore

extension Settings {
    /// The Show Claude / Show Codex toggles, resolved — the one place the app builds a
    /// `ToolVisibility`, so the menu bar, the dropdown and Settings can't disagree.
    /// - Parameters:
    ///   - codexPresent: Codex transcripts were found on this Mac.
    ///   - codexConnected: signed in to ChatGPT (Codex's limits can be shown).
    func toolVisibility(codexPresent: Bool, codexConnected: Bool) -> ToolVisibility {
        ToolVisibility(showClaude: showClaude, showCodex: showCodex,
                       codexAvailable: Self.codexAvailable(present: codexPresent, connected: codexConnected),
                       codexConnected: codexConnected)
    }

    /// Codex is on this Mac or signed in — when its toggles and Settings groups appear.
    static func codexAvailable(present: Bool, connected: Bool) -> Bool {
        present || connected
    }
}
