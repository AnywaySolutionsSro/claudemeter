import AppKit

/// The Settings window, which keeps text fields from taking focus on their own.
///
/// AppKit gives focus to the first text field in the key-view loop whenever the window
/// becomes key — on General that is the admin-key field at the very bottom — and the
/// form scrolls down to reveal it, so Settings always opened scrolled to the bottom with
/// a cursor in that field. Undoing the focus afterwards loses a race with app activation
/// (the window becomes key at different moments depending on where Settings was opened
/// from), so instead a text field may only become first responder once the person has
/// clicked or typed in this window since it was last shown. A click into a field and Tab
/// navigation both arrive as events first, so they still work.
final class SettingsWindow: NSWindow {
    private var userHasInteracted = false

    /// Call before showing the window, so each opening starts unfocused.
    func resetInteraction() {
        userHasInteracted = false
        _ = makeFirstResponder(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if Self.interactionTypes.contains(event.type) { userHasInteracted = true }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if !userHasInteracted, Self.isTextInput(responder) { return false }
        return super.makeFirstResponder(responder)
    }

    private static let interactionTypes: Set<NSEvent.EventType> = [
        .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown,
    ]

    private static func isTextInput(_ responder: NSResponder?) -> Bool {
        responder is NSText || responder is NSTextField
    }
}
