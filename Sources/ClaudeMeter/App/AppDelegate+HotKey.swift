import Combine
import Foundation

// MARK: - Global hotkey

extension AppDelegate {
    /// ⌥⌘U toggles the dropdown while the setting is on; flipping it in Settings registers
    /// or releases the combination at once (the publisher also delivers the launch value).
    func installHotKey() {
        hotKey.onActivate = { [weak self] in self?.togglePopover() }
        settings.$globalHotKeyEnabled
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled { self.hotKey.register() } else { self.hotKey.unregister() }
            }
            .store(in: &cancellables)
    }
}
