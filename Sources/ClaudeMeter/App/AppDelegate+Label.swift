import AppKit
import ClaudeMeterCore
import Combine

// MARK: - Menu-bar label

extension AppDelegate {
    /// Redraw the bar on usage/auth/settings changes (an async refresh, a mode switch) and
    /// on appearance changes. One usage refresh mutates several `@Published` properties, so
    /// the four publishers are merged and coalesced into one redraw on the next run-loop
    /// turn (when the new values are in place — `objectWillChange` fires before them).
    func installLabelRedraws(auth: AuthModel) {
        Publishers.Merge4(store.objectWillChange, auth.objectWillChange, settings.objectWillChange,
                          chatGPTAuth.objectWillChange)
            .sink { [weak self] _ in self?.scheduleLabelUpdate() }
            .store(in: &cancellables)
        // The menu bar's own appearance (dark mode, a light/dark wallpaper behind it).
        appearanceObservation = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.scheduleLabelUpdate() }
        }
    }

    /// Queue one redraw for the next run-loop turn; further requests until then join it.
    func scheduleLabelUpdate() {
        guard !labelUpdateScheduled else { return }
        labelUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.labelUpdateScheduled = false
            self?.updateLabel()
        }
    }

    /// Draws the menu-bar item, unless nothing it depends on changed (`MenuBarRenderKey`).
    func updateLabel() {
        guard let button = statusItem.button else { return }
        let appearance = button.effectiveAppearance
        let key = renderKey(appearance: appearance.name, now: Date())
        guard key != lastRenderKey else { return }
        lastRenderKey = key
        var image = NSImage()
        appearance.performAsCurrentDrawingAppearance { image = key.render() }
        button.image = image
        button.imagePosition = .imageOnly
        button.title = ""
        // Classic modes keep a fixed slot per mode and scale; the battery's slot follows its
        // image, which follows the figures.
        applySlotLength(for: image, mode: key.mode, codexShown: key.codexShown, scale: key.scale)
    }

    /// Only connected, shown tools: both = the split battery, one = that tool's own
    /// battery, none = the "Sign in" pill.
    private func renderKey(appearance: NSAppearance.Name, now: Date) -> MenuBarRenderKey {
        let tools = menuBarTools(claudeSignedIn: authSignedIn)
        let claudeLeft = store.snapshot?.primary?.percentRemaining
        let codexLeft = sessionMonitor.codexLimits?.primary?.percentRemaining
        let drawing: MenuBarRenderKey.Drawing = switch tools {
        case [.claude, .codex]: .both(claudeLeft: claudeLeft, codexLeft: codexLeft)
        case [.codex]: .codex(left: codexLeft)
        default: .claude(MenuBarLabel.content(
                mode: settings.displayMode, signedIn: tools == [.claude], bucket: store.snapshot?.primary,
                burn: store.insights.burn, errorMessage: store.errorMessage, now: now,
            ))
        }
        return MenuBarRenderKey(drawing: drawing, mode: settings.displayMode, scale: settings.textScale,
                                appearance: appearance)
    }

    /// Resizing the item while the popover is open shifts the button under it, so a new
    /// length waits for `popoverDidClose`; an unchanged one is skipped.
    private func applySlotLength(for image: NSImage, mode: DisplayMode, codexShown: Bool, scale: TextScale) {
        let length = MenuBarLabel.followsFigures(mode: mode, codexShown: codexShown)
            ? MenuBarLabel.batterySlotWidth(imageWidth: image.size.width)
            : MenuBarLabel.slotWidth(mode: mode, codexShown: codexShown, for: scale)
        guard popover.isShown else {
            pendingSlotLength = nil
            if statusItem.length != length { statusItem.length = length }
            return
        }
        pendingSlotLength = length
    }
}
