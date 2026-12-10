import AppKit
import Combine
import SwiftUI
import Foundation

/// The HUD stays nonactivating for normal peeks, but must be allowed to become
/// key when an interactive control explicitly requests keyboard focus.
private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = PRStore()
    let vibecoders = VibecodersStore()
    let statuses = StatusStore()
    private let usage = UsageTracker()
    private let updater = UpdateController()
    private let shots = ScreenshotShelf()
    private var historySync: AnyCancellable?

    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var escMonitor: Any?
    private var localEscMonitor: Any?
    private var refreshTimer: Timer?
    private var liveTimer: Timer?
    private var hideToken = 0
    private var updateCheckTimer: Timer?
    private var vibecodersTimer: Timer?
    private var heartbeatTimer: Timer?
    private var statusGuardTimer: Timer?

    private var rightShiftDown = false
    private var latchTimer: Timer?

    /// Latched-open state, mirrored into `hudState` so the overlay can show it.
    private let hudState = HUDState()
    private var pinned: Bool {
        get { hudState.pinned }
        set { hudState.pinned = newValue }
    }
    private var textFieldEditing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildStatusItem()
        buildPanel()
        installMonitors()
        promptAccessibilityIfNeeded()

        Task { await store.refresh() }
        Task { await vibecoders.refresh() }
        vibecoders.publishStatus(statuses.active)
        usage.start()
        shots.start()
        HatchFeature.shared.hudVisible = { [weak self] in self?.panel?.isVisible ?? false }
        HatchFeature.shared.start()
        // Completed statuses go to the server shortly after they change
        // (stop, rename, auto-stop), and once at launch to catch up.
        historySync = statuses.$sessions
            .map { $0.filter { !$0.isActive } }
            .removeDuplicates()
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.vibecoders.syncStatusHistory(self.statuses)
            }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await updater.checkForUpdates(userInitiated: false)
        }
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { await self?.updater.checkForUpdates(userInitiated: false) }
        }
        // Keep GitHub and crew network sweeps quiet while the overlay is hidden.
        // A show refreshes both immediately; visible Actions retain their 20s tick.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            Task { await self?.store.refresh() }
        }
        vibecodersTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            Task { await self?.vibecoders.refresh() }
        }
        // Presence and usage uploads must not inherit the slower display cadence.
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.vibecoders.heartbeatIfActive()
            self.vibecoders.flushUsage(self.usage)
        }
        // Auto-stop guard: end Focus when the user goes idle, and end ANY
        // activity that has run past the 8-hour cap. Runs on a short interval so
        // a walk-away doesn't keep accruing focus time for long.
        statusGuardTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            let idle = VibecodersStore.secondsSinceLastInput()
            let stopped = self.statuses.applyAutoStop(now: Date(),
                                                      idleSeconds: idle,
                                                      idleCutoff: VibecodersStore.presenceCutoff)
            if stopped != nil {
                self.vibecoders.publishStatus(self.statuses.active)
                self.updateStatusItemButton()
            }
        }
    }

    // MARK: Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "eyes", accessibilityDescription: "Greptile HUD")
            b.toolTip = "Greptile HUD — hold Right ⇧ to peek"
        }

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        populateMenu(menu)
        updateStatusItemButton()
    }

    // MARK: Menu (rebuilt on open so leaderboard/online stay fresh)

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let show = NSMenuItem(title: "Show HUD (pinned)", action: #selector(togglePinned), keyEquivalent: "")
        let refresh = NSMenuItem(title: "Refresh now", action: #selector(refreshNow), keyEquivalent: "r")
        let updates: NSMenuItem
        switch updater.phase {
        case .downloading(let p):
            updates = NSMenuItem(title: "Downloading Update… \(Int(p * 100))%", action: nil, keyEquivalent: "")
        case .installing:
            updates = NSMenuItem(title: "Installing Update…", action: nil, keyEquivalent: "")
        case .idle:
            if let next = updater.available {
                updates = NSMenuItem(title: "Install Update \(next.version)…", action: #selector(installUpdate), keyEquivalent: "")
            } else {
                updates = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
            }
        }
        let reset = NSMenuItem(title: "Reset Position & Size", action: #selector(resetPanelFrame), keyEquivalent: "")
        [show, refresh, updates, reset].forEach { $0.target = self }
        menu.addItem(show)
        menu.addItem(refresh)
        menu.addItem(updates)
        menu.addItem(reset)
        addScreenshotMenu(menu)
        addHatchMenu(menu)

        menu.addItem(.separator())
        addStatusMenu(menu)
        menu.addItem(.separator())
        addVibecodersMenu(menu)
        menu.addItem(.separator())

        let hint = NSMenuItem(title: "Tip: hold Right Shift to peek", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        let about = NSMenuItem(title: "About Greptile HUD…", action: #selector(showAbout), keyEquivalent: "")
        let access = NSMenuItem(title: "Grant Accessibility Access…", action: #selector(openAccessibility), keyEquivalent: "")
        let quit = NSMenuItem(title: "Quit Greptile HUD", action: #selector(quitApp), keyEquivalent: "q")
        [about, access, quit].forEach { $0.target = self }
        menu.addItem(hint)
        menu.addItem(.separator())
        menu.addItem(about)
        menu.addItem(access)
        menu.addItem(quit)
    }

    /// Opt-in screenshot shelf: on/off and how long each thumbnail stays put.
    private func addScreenshotMenu(_ menu: NSMenu) {
        let root = NSMenuItem(title: "Screenshot Shelf", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let on = shots.isEnabled

        let toggle = NSMenuItem(title: "Copy Screenshots & Keep Them in the Corner",
                                action: #selector(toggleScreenshotShelf), keyEquivalent: "")
        toggle.target = self
        toggle.state = on ? .on : .off
        sub.addItem(toggle)
        let note = NSMenuItem(title: on ? "Replaces macOS’s screenshot thumbnail while on"
                                        : "Off — macOS’s own thumbnail is in charge",
                              action: nil, keyEquivalent: "")
        note.isEnabled = false
        sub.addItem(note)
        let paste = NSMenuItem(title: "⌘V pastes the newest · ⌘⇧V pastes all on the shelf",
                               action: nil, keyEquivalent: "")
        paste.isEnabled = false
        sub.addItem(paste)

        sub.addItem(.separator())
        let header = NSMenuItem(title: "Keep on Screen", action: nil, keyEquivalent: "")
        header.isEnabled = false
        sub.addItem(header)
        for (index, option) in ScreenshotShelf.lifetimes.enumerated() {
            let item = NSMenuItem(title: option.label, action: #selector(setScreenshotLifetime(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = shots.lifetime == option.seconds ? .on : .off
            item.isEnabled = on
            sub.addItem(item)
        }

        sub.addItem(.separator())
        let folder = NSMenuItem(title: "Open Screenshots Folder", action: #selector(openScreenshotsFolder), keyEquivalent: "")
        folder.target = self
        sub.addItem(folder)

        root.submenu = sub
        menu.addItem(root)
    }

    @objc private func toggleScreenshotShelf() { shots.setEnabled(!shots.isEnabled) }

    @objc private func setScreenshotLifetime(_ sender: NSMenuItem) {
        guard ScreenshotShelf.lifetimes.indices.contains(sender.tag) else { return }
        shots.lifetime = ScreenshotShelf.lifetimes[sender.tag].seconds
    }

    @objc private func openScreenshotsFolder() { shots.openFolder() }

    /// Opt-in Hatch: Dock previews, window switcher, Dock replacement and widgets.
    private func addHatchMenu(_ menu: NSMenu) {
        let hatch = HatchFeature.shared
        let root = NSMenuItem(title: "Dock & Window Switcher", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let on = hatch.isEnabled

        let toggle = NSMenuItem(title: "Enable Hatch (Dock Previews, ⌥⇥ Switcher, Dock)",
                                action: #selector(toggleHatch), keyEquivalent: "")
        toggle.target = self
        toggle.state = on ? .on : .off
        sub.addItem(toggle)
        let note = NSMenuItem(title: on ? "Local only — weather, lyrics & Spotify art go online if you turn them on"
                                        : "Off — no shortcuts, overlays or permission prompts",
                              action: nil, keyEquivalent: "")
        note.isEnabled = false
        sub.addItem(note)

        if on {
            sub.addItem(.separator())
            if hatch.needsPermissions {
                let perms = NSMenuItem(title: "Grant Permissions…", action: #selector(openHatchPermissions), keyEquivalent: "")
                perms.target = self
                sub.addItem(perms)
            }
            if hatch.canShowSwitcher {
                let switcher = NSMenuItem(title: "Show Window Switcher", action: #selector(showHatchSwitcher), keyEquivalent: "")
                switcher.target = self
                sub.addItem(switcher)
            }
            if let dock = Services.dock {
                let item = NSMenuItem(title: "Replace the macOS Dock", action: #selector(toggleHatchDock), keyEquivalent: "")
                item.target = self
                item.state = dock.isEnabled ? .on : .off
                sub.addItem(item)
            }
            let settings = NSMenuItem(title: "Hatch Settings…", action: #selector(openHatchSettings), keyEquivalent: "")
            settings.target = self
            sub.addItem(settings)
        }

        root.submenu = sub
        menu.addItem(root)
    }

    @objc private func toggleHatch() { HatchFeature.shared.setEnabled(!HatchFeature.shared.isEnabled) }
    @objc private func openHatchPermissions() { HatchFeature.shared.openPermissions() }
    @objc private func showHatchSwitcher() { HatchFeature.shared.showSwitcher() }
    @objc private func openHatchSettings() { HatchFeature.shared.openSettings() }
    @objc private func toggleHatchDock() { Services.dock.map { $0.setEnabled(!$0.isEnabled) } }

    func applicationWillTerminate(_ notification: Notification) {
        HatchFeature.shared.terminate()
    }

    private func addStatusMenu(_ menu: NSMenu) {
        let header = NSMenuItem(title: "Status", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        guard let status = statuses.active else {
            let empty = NSMenuItem(title: "No status running", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }

        let emoji = status.emoji.isEmpty ? "●" : status.emoji
        let message = status.displayLabel
        let current = NSMenuItem(title: "\(emoji) \(message) — \(hudDuration(status.startedAt, Date()))",
                                 action: nil, keyEquivalent: "")
        current.isEnabled = false
        menu.addItem(current)

        let stop = NSMenuItem(title: "Stop and save status", action: #selector(stopCurrentStatus), keyEquivalent: "")
        stop.target = self
        menu.addItem(stop)
    }

    private func addVibecodersMenu(_ menu: NSMenu) {
        let header = NSMenuItem(title: "Vibecoders", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if !vibecoders.hasUsername {
            let join = NSMenuItem(title: "Join the devtime leaderboard…", action: #selector(vibecodersSetUsername), keyEquivalent: "")
            join.target = self
            menu.addItem(join)
            return
        }

        let who = NSMenuItem(title: "Crew as @\(vibecoders.username)", action: nil, keyEquivalent: "")
        who.isEnabled = false
        menu.addItem(who)
        let today = NSMenuItem(title: "Devtime today: \(vcDuration(vibecoders.devtimeToday))", action: nil, keyEquivalent: "")
        today.isEnabled = false
        menu.addItem(today)

        if !vibecoders.online.isEmpty {
            menu.addItem(.separator())
            let onl = NSMenuItem(title: "Online now", action: nil, keyEquivalent: "")
            onl.isEnabled = false
            menu.addItem(onl)
            for u in vibecoders.online.prefix(6) {
                let item = NSMenuItem(title: "● \(vcDisplayName(u.name) ?? u.login) — \(vcDuration(u.devtimeToday))", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        let lb = NSMenuItem(title: "Leaderboard", action: nil, keyEquivalent: "")
        let lbMenu = NSMenu()
        for e in vibecoders.board.prefix(8) {
            let item = NSMenuItem(title: "\(e.rank).  \(vcDisplayName(e.name) ?? e.login)  \(vcDuration(e.value))",
                                  action: nil, keyEquivalent: "")
            item.isEnabled = false
            lbMenu.addItem(item)
        }
        lb.submenu = lbMenu
        menu.addItem(lb)

        let refreshVC = NSMenuItem(title: "Refresh vibecoders", action: #selector(vibecodersRefresh), keyEquivalent: "")
        let change = NSMenuItem(title: "Change username…", action: #selector(vibecodersSetUsername), keyEquivalent: "")
        let out = NSMenuItem(title: "Forget username", action: #selector(vibecodersForget), keyEquivalent: "")
        [refreshVC, change, out].forEach { $0.target = self }
        menu.addItem(refreshVC)
        menu.addItem(change)
        menu.addItem(out)
    }

    @objc private func vibecodersSetUsername() {
        let alert = NSAlert()
        alert.messageText = "Vibecoders username"
        alert.informativeText = "Pick the name shown on the devtime leaderboard. No GitHub account, no tokens, no tracking — we take your word for it."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "username"
        field.stringValue = vibecoders.username
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            vibecoders.setUsername(field.stringValue)
            vibecoders.publishStatus(statuses.active)
            vibecoders.syncStatusHistory(statuses)
        }
    }

    @objc private func vibecodersRefresh() { Task { await vibecoders.refresh() } }
    @objc private func vibecodersForget() { vibecoders.clearUsername() }

    // MARK: Overlay panel

    private func buildPanel() {
        let p = HUDPanel(contentRect: NSRect(x: 0, y: 0,
                                            width: HUDMetrics.panelWidth,
                                            height: HUDMetrics.panelHeight),
                         styleMask: [.borderless, .nonactivatingPanel, .resizable],
                         backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovableByWindowBackground = true   // drag the HUD anywhere by its background
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true   // let text fields take typing without stealing focus on every peek
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentMinSize = NSSize(width: HUDMetrics.minPanelWidth, height: HUDMetrics.minPanelHeight)
        p.contentMaxSize = NSSize(width: 4000, height: 3000)
        p.delegate = self

        let host = NSHostingView(rootView: HUDView(store: store, vibecoders: vibecoders,
                                                  statuses: statuses, hud: hudState, updater: updater, onClose: { [weak self] in
            self?.dismissOverlay()
        }, onTextEditing: { [weak self] editing in
            self?.textFieldEditing = editing
        }, onStatusChanged: { [weak self] in
            self?.updateStatusItemButton()
        }, onResize: { [weak self] translation in
            self?.resizePanel(translation: translation)
        }, onResizeEnded: { [weak self] in
            self?.endResizePanel()
        }))
        host.autoresizingMask = [.width, .height]
        host.frame = p.contentView?.bounds ?? .zero
        p.contentView = host
        self.panel = p
    }

    /// Put the HUD back where you left it. Only falls back to centring under the
    /// mouse when there's no usable saved frame — e.g. first run, or the screen
    /// it was parked on is gone.
    private func positionPanel() {
        if let saved = savedFrame() {
            panel.setFrame(saved, display: false)
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.frame else { return }
        let f = panel.frame
        panel.setFrameOrigin(NSPoint(x: visible.midX - f.width / 2,
                                     y: visible.midY - f.height / 2))
    }

    // MARK: Frame persistence + resize

    private static let frameKey = "hud.panel.frame"

    /// The remembered frame, if it still lands on a connected screen.
    private func savedFrame() -> NSRect? {
        guard let raw = UserDefaults.standard.string(forKey: Self.frameKey) else { return nil }
        let rect = NSRectFromString(raw)
        guard rect.width >= HUDMetrics.minPanelWidth,
              rect.height >= HUDMetrics.minPanelHeight else { return nil }
        // Needs a decent chunk on-screen, or a since-disconnected display would
        // strand the HUD somewhere you can't reach it.
        let visible = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(rect)
            return overlap.width > 120 && overlap.height > 80
        }
        return visible ? rect : nil
    }

    private func saveFrame() {
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Self.frameKey)
    }

    private var resizeStart: NSRect?

    /// Corner-drag resize. The top-left corner stays put while the bottom-right
    /// follows the cursor, clamped to the minimum size and the current screen.
    private func resizePanel(translation: CGSize) {
        let start = resizeStart ?? panel.frame
        if resizeStart == nil { resizeStart = start }
        let limit = (panel.screen ?? NSScreen.main)?.visibleFrame.size
            ?? NSSize(width: 4000, height: 3000)
        let w = min(limit.width, max(HUDMetrics.minPanelWidth, start.width + translation.width))
        let h = min(limit.height, max(HUDMetrics.minPanelHeight, start.height + translation.height))
        panel.setFrame(NSRect(x: start.minX, y: start.maxY - h, width: w, height: h), display: true)
    }

    private func endResizePanel() {
        resizeStart = nil
        saveFrame()
    }

    @objc private func resetPanelFrame() {
        UserDefaults.standard.removeObject(forKey: Self.frameKey)
        panel.setContentSize(NSSize(width: HUDMetrics.panelWidth, height: HUDMetrics.panelHeight))
        positionPanel()
        saveFrame()
    }

    private func showOverlay(pinned: Bool) {
        if pinned { self.pinned = true }
        Task { await store.refresh() }
        if vibecoders.hasUsername,
           vibecoders.lastRefresh.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            Task { await vibecoders.refresh() }
        }
        startLiveRefresh()
        hideToken += 1   // supersede any fade-out still in flight

        // A latched overlay stays where it is — only a fresh show re-centers it,
        // so tapping Right Shift doesn't make a pinned HUD hop between screens.
        if !panel.isVisible {
            positionPanel()
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            positionPanel()
        }
        // Covers the re-peek-mid-fade case too: the panel is still "visible" but
        // halfway transparent, so fade it back in rather than leaving it dim.
        if panel.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    /// While the HUD is actually on screen, poll far more often than the
    /// once-a-minute background sweep — Actions runs and their steps move
    /// second to second. Stops the moment the overlay goes away.
    private func startLiveRefresh() {
        guard liveTimer == nil else { return }
        liveTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { await self?.store.refreshLive() }
        }
    }

    private func stopLiveRefresh() {
        liveTimer?.invalidate()
        liveTimer = nil
    }

    /// Every explicit close (✕, Esc, the pin button) goes through here: drop the
    /// latch, cancel any in-flight hold so it can't re-latch a hidden HUD, hide.
    private func dismissOverlay() {
        pinned = false
        textFieldEditing = false
        latchTimer?.invalidate()
        latchTimer = nil
        hudState.holdStartedAt = nil
        hideOverlay(force: true)
    }

    private func hideOverlay(force: Bool = false) {
        if pinned && !force { return }
        hideToken += 1
        let token = hideToken
        let panel = self.panel!
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A show that landed during the fade wins — don't order out under it.
                guard let self, self.hideToken == token else { return }
                panel.orderOut(nil)
            }
        })
        stopLiveRefresh()
    }

    // MARK: Hotkey + monitors

    private func installMonitors() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] e in
            self?.handleFlags(e)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) { [weak self] e in
            self?.handleFlags(e); return e
        }
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
            guard let self else { return }
            if e.keyCode == 53, self.pinned || self.textFieldEditing {   // Esc closes a pinned HUD (or while typing)
                self.dismissOverlay()
            }
        }
        // Global monitors don't fire for our own events; once the app is active
        // (text-field editing) Esc must be caught here instead.
        localEscMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
            guard let self else { return e }
            if e.keyCode == 53, self.pinned || self.textFieldEditing {
                self.dismissOverlay()
            }
            return e
        }
    }

    private func handleFlags(_ e: NSEvent) {
        guard e.keyCode == 60 else { return }   // 60 = Right Shift
        let down = e.modifierFlags.contains(.shift)
        if down && !rightShiftDown {
            rightShiftDown = true
            // Already latched? Then Right Shift is the toggle that closes it —
            // same key in, same key out, no hold needed.
            if pinned {
                dismissOverlay()
                return
            }
            hudState.holdStartedAt = Date()
            showOverlay(pinned: false)
            // Keep holding and the peek latches into a pinned HUD — see
            // `latchFromHold`. Dropping it again is a click, not a hold.
            latchTimer?.invalidate()
            latchTimer = Timer.scheduledTimer(withTimeInterval: HUDState.latchDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.latchFromHold() }
            }
        } else if !down && rightShiftDown {
            rightShiftDown = false
            hudState.holdStartedAt = nil
            latchTimer?.invalidate()
            latchTimer = nil
            if !textFieldEditing { hideOverlay() }   // no-op once latched; don't vanish mid-typing either
        }
    }

    /// Fired once Right Shift has been held for `HUDState.latchDelay`: latch the
    /// overlay open so it survives the release. Unlatching is a click on the pin
    /// (or Esc / ✕) — never another hold.
    private func latchFromHold() {
        latchTimer = nil
        guard rightShiftDown, panel.isVisible, !pinned else { return }
        pinned = true
    }

    // MARK: Menu actions

    @objc private func togglePinned() {
        if pinned || panel.isVisible {
            pinned = false
            hideOverlay(force: true)
        } else {
            showOverlay(pinned: true)
        }
    }

    @objc private func refreshNow() { Task { await store.refresh(force: true) } }

    @objc private func stopCurrentStatus() {
        statuses.stop()
        vibecoders.publishStatus(nil)
        updateStatusItemButton()
    }

    @objc private func checkForUpdates() {
        Task { await updater.checkForUpdates(userInitiated: true) }
    }

    @objc private func installUpdate() {
        Task { await updater.presentAvailable() }
    }

    @objc private func showAbout() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let a = NSAlert()
        a.messageText = "Greptile HUD"
        a.informativeText = "Greptile HUD \(version)\n\nA menu-bar overlay for your pull requests, review trains, and devtime crew.\n\nzaydo123/greptile-hud · ad-hoc signed"
        a.addButton(withTitle: "Visit GitHub")
        a.addButton(withTitle: "OK")
        if a.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "https://github.com/Zaydo123/greptile-hud") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    @objc private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    private func updateStatusItemButton() {
        guard let button = statusItem?.button else { return }
        if let status = statuses.active {
            button.image = nil
            button.title = status.emoji.isEmpty ? "●" : status.emoji
            let message = status.displayLabel
            button.toolTip = "\(button.title) \(message) — running locally"
        } else {
            button.title = ""
            button.image = NSImage(systemSymbolName: "eyes", accessibilityDescription: "Greptile HUD")
            button.toolTip = "Greptile HUD — hold Right ⇧ to peek"
        }
    }

    private func promptAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if trusted { return }
        let a = NSAlert()
        a.messageText = "Enable Right-Shift Peek"
        a.informativeText = """
        Greptile HUD needs Accessibility access to notice when you hold the Right Shift key.

        Open System Settings ▸ Privacy & Security ▸ Accessibility, switch on “GreptileHUD”, then relaunch the app.
        """
        a.addButton(withTitle: "Open Settings")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn { openAccessibility() }
    }
}

// MARK: - Menu rebuild on open (fresh leaderboard/online state)

extension AppDelegate: NSWindowDelegate {
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu(menu)
    }
}

// MARK: - Entry point

@MainActor
func launch() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu-bar agent, no Dock icon
    app.run()
}

MainActor.assumeIsolated { launch() }
