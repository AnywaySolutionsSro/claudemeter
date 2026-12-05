import AppKit
import ClaudeMeterCore

/// Everything the menu-bar image and slot depend on. `AppDelegate.updateLabel` skips the
/// rasterisation when it is unchanged: one usage refresh fires several `objectWillChange`s,
/// and the 30 s tick mostly finds the same figures.
struct MenuBarRenderKey: Equatable {
    /// What gets drawn, per the tools the battery shows.
    enum Drawing: Equatable {
        /// Claude and Codex: the split battery, whatever the mode.
        case both(claudeLeft: Double?, codexLeft: Double?)
        /// Codex alone: its own battery, whatever the mode.
        case codex(left: Double?)
        /// Claude alone, or nothing connected ("Sign in"): the mode's own label.
        case claude(MenuBarContent)
    }

    let drawing: Drawing
    /// Decides the fixed slot width of the classic modes.
    let mode: DisplayMode
    let scale: TextScale
    /// Colours are resolved against it when drawing (light / dark / vibrant menu bar).
    let appearance: NSAppearance.Name

    var codexShown: Bool {
        switch drawing {
        case .both, .codex: true
        case .claude: false
        }
    }

    func render() -> NSImage {
        switch drawing {
        case let .both(claudeLeft, codexLeft):
            MenuBarLabel.dualBattery(claudeLeft: claudeLeft, codexLeft: codexLeft, scale: scale)
        case let .codex(left):
            MenuBarLabel.battery(left: left, tool: .codex, scale: scale)
        case let .claude(content):
            MenuBarLabel.image(content: content, scale: scale)
        }
    }
}
