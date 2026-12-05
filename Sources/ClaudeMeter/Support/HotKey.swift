import AppKit
import Carbon.HIToolbox
import OSLog

/// A single global hotkey via Carbon (no Accessibility permission required, works for an
/// agent app). Defaults to ⌥⌘U to toggle the popover.
///
/// Global means it shadows the same shortcut in every app (⌥⌘U is View Source in Safari
/// and Chrome), so it is a setting (`Settings.globalHotKeyEnabled`): `register` and
/// `unregister` may be called any number of times, in any order.
final class HotKey {
    private static let log = Logger(subsystem: "com.jakubzak.claudemeter", category: "hotkey")

    var onActivate: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    var isRegistered: Bool { hotKeyRef != nil }

    /// `keyCode` is a Carbon virtual key (e.g. `kVK_ANSI_U`); `modifiers` a Carbon mask
    /// (`cmdKey | optionKey`). A failure (another app already owns the combination) is
    /// logged and leaves the hotkey off.
    func register(keyCode: UInt32 = UInt32(kVK_ANSI_U), modifiers: UInt32 = UInt32(cmdKey | optionKey)) {
        guard hotKeyRef == nil, installHandlerIfNeeded() else { return }
        let id = EventHotKeyID(signature: OSType(0x434D_5452), id: 1) // 'CMTR'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Self.log.notice("RegisterEventHotKey failed: OSStatus \(status, privacy: .public)")
            return
        }
        hotKeyRef = ref
    }

    func unregister() {
        if let hotKeyRef {
            let status = UnregisterEventHotKey(hotKeyRef)
            if status != noErr {
                Self.log.notice("UnregisterEventHotKey failed: OSStatus \(status, privacy: .public)")
            }
        }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        hotKeyRef = nil
        handlerRef = nil
    }

    private func installHandlerIfNeeded() -> Bool {
        if handlerRef != nil { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed),
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
                hotKey.onActivate?()
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef,
        )
        guard status == noErr else {
            Self.log.notice("InstallEventHandler failed: OSStatus \(status, privacy: .public)")
            handlerRef = nil
            return false
        }
        return true
    }

    deinit { unregister() }
}
