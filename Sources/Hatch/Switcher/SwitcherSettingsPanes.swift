import AppKit
import SwiftUI

@MainActor
enum SwitcherSettingsPanes {
    static func register() {
        SettingsRegistry.register(SettingsPane(
            id: "switcher", title: "Window Switcher", symbol: "rectangle.stack.fill", color: .blue,
            section: .features, order: 20,
            keywords: ["alt tab", "option tab", "switch", "search", "shortcut", "trigger", "mru", "keyboard"]) {
            AnyView(SwitcherSettingsPane())
        })
        SettingsRegistry.register(SettingsPane(
            id: "cmd-tab", title: "Cmd+Tab", symbol: "command.square.fill", color: .indigo,
            section: .features, order: 22,
            keywords: ["command tab", "app switcher", "native", "windows"]) {
            AnyView(CmdTabSettingsPane())
        })
        SettingsRegistry.register(SettingsPane(
            id: "gestures", title: "Gestures & Keybinds", symbol: "hand.draw.fill", color: .orange,
            section: .features, order: 24,
            keywords: ["trackpad", "swipe", "pinch", "scroll", "dock", "menu bar", "title bar", "snap", "tile",
                       "lock", "display", "quit", "minimize", "shortcut"]) {
            AnyView(GestureSettingsPane())
        })
    }
}

// MARK: - Window Switcher

private struct SwitcherSettingsPane: View {
    @ObservedObject private var store = SwitcherStores.switcher
    @ObservedObject private var general = CoreSettings.general

    var body: some View {
        SettingsPage(title: "Window Switcher") {
            SettingsGroup(title: "Activation",
                          footer: "Hold the modifier and tap the key to move through windows; let go to switch. A quick tap switches straight to the previous window without showing anything.") {
                ToggleRow(title: "Enable window switcher", isOn: $store.value.enabled)
                HStack {
                    Text("Shortcut")
                    Spacer()
                    RequiredKeyRecorder(combo: $store.value.trigger)
                }
                SliderRow(title: "Show switcher after", value: $store.value.showDelayMs, range: 0...400, step: 10, unit: "ms")
            }
            SettingsGroup(title: "Filtered shortcuts",
                          footer: "Open the switcher showing only some windows. Pressing a filtered shortcut while the switcher is open switches to that filter.") {
                ShortcutRow(title: "Current app's windows", combo: shortcut(\.currentAppShortcut))
                ShortcutRow(title: "Windows on this Space", combo: shortcut(\.currentSpaceShortcut))
                ShortcutRow(title: "Windows on this display", combo: shortcut(\.currentDisplayShortcut))
            }
            SettingsGroup(title: "Windows",
                          footer: general.value.includeOtherSpaces ? nil
                              : "Windows on other Spaces are turned off for all of Hatch in General.") {
                ToggleRow(title: "Include minimized windows", isOn: $store.value.includeMinimized)
                ToggleRow(title: "Include hidden apps", isOn: $store.value.includeHiddenApps)
                ToggleRow(title: "Include windows on other Spaces", isOn: $store.value.includeOtherSpaces)
                ToggleRow(title: "One card per app", help: "Shows each app once, with its most recent window.",
                          isOn: $store.value.onePerApp)
                PickerRow(title: "Show on display", selection: $store.value.screen,
                          options: SwitcherScreenChoice.allCases) { Text($0.displayName) }
            }
            SettingsGroup(title: "Layout") {
                PickerRow(title: "Style", selection: $store.value.layout, options: SwitcherLayoutStyle.allCases) { Text($0.displayName) }
                if store.value.layout == .grid {
                    PickerRow(title: "Window title", selection: $store.value.titleStyle,
                              options: SwitcherTitleStyle.allCases) { Text($0.displayName) }
                    SliderRow(title: "Preview size", value: $store.value.cardWidth, range: 160...480, step: 10, unit: "pt")
                }
                SliderRow(title: "Maximum size", value: Binding(get: { store.value.maxScreenFraction * 100 },
                                                                set: { store.value.maxScreenFraction = $0 / 100 }),
                          range: 40...100, step: 5, unit: "% of screen")
                ToggleRow(title: "Show window buttons", isOn: $store.value.showTrafficLights)
                ToggleRow(title: "Show minimized / hidden / other Space badges", isOn: $store.value.showStateBadges)
                ToggleRow(title: "Highlight window under the pointer", isOn: $store.value.hoverToSelect)
                SwitcherStylePreview(settings: store.value)
            }
            SettingsGroup(title: "Search",
                          footer: "Searching keeps the switcher open after you let go of the modifier. Press Return to switch or Esc to stop searching.") {
                PickerRow(title: "Start searching by", selection: $store.value.searchActivation,
                          options: SwitcherSearchActivation.allCases) { Text($0.displayName) }
                ToggleRow(title: "Show search hint above the switcher", isOn: $store.value.showSearchHint)
            }
            SettingsGroup(title: "While the switcher is open") {
                SwitcherKeyLegend(rows: [
                    ("⇥  ⇧⇥  ← → ↑ ↓", "Move the highlight"),
                    ("↩  or release", "Switch to the window"),
                    ("⎋", "Cancel"),
                    ("⌘W  ⌘M", "Close / minimize the window"),
                    ("⌘Q  ⌘H", "Quit / hide the app"),
                    ("F", store.value.searchActivation == .typing ? "Full screen (not available while type-to-search is on)" : "Toggle full screen"),
                    ("/", "Search windows"),
                ])
                Text("Add your own ⌘-key actions in Gestures & Keybinds.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func shortcut(_ path: WritableKeyPath<SwitcherSettings, SwitcherShortcut>) -> Binding<KeyCombo?> {
        Binding(get: { store.value[keyPath: path].combo },
                set: { store.value[keyPath: path] = SwitcherShortcut($0) })
    }
}

/// Small live sample of the chosen card style, using a few real windows (cached images only,
/// nothing is captured) or placeholders when no windows are open.
private struct SwitcherStylePreview: View {
    let settings: SwitcherSettings
    @State private var samples: [SwitcherItem] = []

    var body: some View {
        let style: SwitcherCardStyle = settings.layout == .list ? .list : (settings.titleStyle == .embedded ? .embedded : .above)
        let metrics = SwitcherMetrics.make(count: samples.count, style: style, baseWidth: CGFloat(settings.cardWidth),
                                           available: CGSize(width: 560, height: style == .list ? 200 : 170), showPill: false)
        let buttons = SwitcherCardButtons(close: {}, minimize: {}, zoom: {})
        HStack {
            Spacer(minLength: 0)
            Group {
                if style == .list {
                    VStack(spacing: metrics.spacing) {
                        ForEach(Array(samples.enumerated()), id: \.offset) { i, item in
                            SwitcherListRow(item: item, selected: i == 1, metrics: metrics,
                                            showTrafficLights: settings.showTrafficLights, showBadges: false, buttons: buttons)
                        }
                    }
                } else {
                    HStack(spacing: metrics.spacing) {
                        ForEach(Array(samples.enumerated()), id: \.offset) { i, item in
                            SwitcherCard(item: item, image: Thumbnailer.shared.cached(item.id), selected: i == 1, metrics: metrics,
                                         showTrafficLights: settings.showTrafficLights, showBadges: false, buttons: buttons)
                        }
                    }
                }
            }
            .padding(metrics.outerPadding)
            .background(HatchBackground())
            .allowsHitTesting(false)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(LinearGradient(colors: [.indigo, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
            .clipShape(RoundedRectangle(cornerRadius: 12)))
        .onAppear { if samples.isEmpty { samples = Self.sampleItems() } }
    }

    private static func sampleItems() -> [SwitcherItem] {
        let real = WindowFilters.apply(WindowManager.shared.allWindows(scope: .currentSpace, includeMinimized: false))
        if real.count >= 3 { return real.prefix(3).map { SwitcherItem(window: $0) } }
        let me = NSRunningApplication.current
        let element = AXUIElement.application(me.processIdentifier)
        return ["Lisbon guide", "Grotesk No. 4", "Harbor Club"].enumerated().map { i, title in
            SwitcherItem(window: WindowInfo(id: CGWindowID(UInt32.max - UInt32(i)), pid: me.processIdentifier, element: element,
                                            title: title, frame: .zero, isMinimized: false, isFullscreen: false,
                                            isOnScreen: true, app: me))
        }
    }
}

private struct SwitcherKeyLegend: View {
    let rows: [(String, String)]
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0).font(.system(.body, design: .rounded).weight(.medium)).frame(minWidth: 130, alignment: .leading)
                    Text(row.1).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Cmd+Tab

private struct CmdTabSettingsPane: View {
    @ObservedObject private var store = SwitcherStores.cmdTab

    var body: some View {
        SettingsPage(title: "Cmd+Tab") {
            SettingsGroup(title: "Enhanced app switcher",
                          footer: "While the macOS ⌘⇥ switcher is open, Hatch shows the selected app's windows above it. If you pick a window, Hatch focuses that exact window when you let go of ⌘; otherwise macOS behaves as usual.") {
                ToggleRow(title: "Show windows above the ⌘⇥ switcher", isOn: $store.value.enabled)
                ToggleRow(title: "Include minimized windows", isOn: $store.value.includeMinimized)
                ToggleRow(title: "Show window buttons", isOn: $store.value.showTrafficLights)
                SliderRow(title: "Preview size", value: $store.value.cardWidth, range: 160...420, step: 10, unit: "pt")
            }
            SettingsGroup(title: "Choosing a window",
                          footer: "Hold ⌘ and press one of these to move through the selected app's windows (add ⇧ to go back; ⌘↑ also goes back). You can also click a window.") {
                ShortcutRow(title: "Next window", combo: shortcut(\.nextWindow))
                ShortcutRow(title: "Next window (alternate)", combo: shortcut(\.nextWindowAlternate))
            }
        }
    }

    private func shortcut(_ path: WritableKeyPath<CmdTabSettings, SwitcherShortcut>) -> Binding<KeyCombo?> {
        Binding(get: { store.value[keyPath: path].combo },
                set: { store.value[keyPath: path] = SwitcherShortcut($0) })
    }
}

// MARK: - Gestures & Keybinds

private struct GestureSettingsPane: View {
    @ObservedObject private var store = SwitcherStores.gestures
    @ObservedObject private var switcher = SwitcherStores.switcher

    private static let snapPositions: [TilePosition] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf,
        .topLeft, .topRight, .bottomLeft, .bottomRight,
        .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
        .maximize, .almostMaximize, .center,
    ]

    var body: some View {
        SettingsPage(title: "Gestures & Keybinds") {
            SettingsGroup(title: "Dock icons", footer: "These work on the macOS Dock.") {
                ToggleRow(title: "⌘ right-click an app to quit it", help: "Add ⌥ to force quit.",
                          isOn: $store.value.dockCommandRightClickQuit)
                ToggleRow(title: "Click the active app's icon to tuck its windows away", isOn: $store.value.dockClickToMinimize)
                if store.value.dockClickToMinimize {
                    PickerRow(title: "Clicking", selection: $store.value.dockClickAction,
                              options: GestureDockClickAction.allCases) { Text($0.displayName) }
                        .padding(.leading, 20)
                }
                ToggleRow(title: "Mouse wheel over an icon", help: "Scroll up to show the app, down to hide it.",
                          isOn: $store.value.dockScrollWheel)
                ToggleRow(title: "Two-finger swipe over an icon",
                          help: "Swipe down to minimize the app's front window, up to restore the last one minimized.",
                          isOn: $store.value.dockTrackpadSwipe)
                ToggleRow(title: "Pinch in over an icon to quit the app", isOn: $store.value.dockPinchToQuit)
            }
            SettingsGroup(title: "Dock locking",
                          footer: "macOS moves the Dock to whichever display you push the pointer against. Locking keeps it on one display by stopping the pointer just short of the Dock edge on the others.") {
                ToggleRow(title: "Keep the Dock on one display", isOn: $store.value.dockLock)
                if store.value.dockLock {
                    HStack {
                        Text("Display")
                        Spacer()
                        Picker("", selection: $store.value.dockLockDisplayID) {
                            Text("Main display").tag("")
                            ForEach(NSScreen.screens, id: \.stableID) { screen in
                                Text(screen.localizedName).tag(screen.stableID)
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            SettingsGroup(title: "Menu bar", footer: "Two-finger swipes with the pointer in the menu bar.") {
                ToggleRow(title: "Menu bar gestures", isOn: $store.value.menuBarGestures)
                SwitcherKeyLegend(rows: [
                    ("Swipe left / right", "Previous / next app (most recent first)"),
                    ("Swipe down", "Minimize every window on that display"),
                    ("Swipe up", "Bring those windows back"),
                ])
                .opacity(store.value.menuBarGestures ? 1 : 0.5)
            }
            SettingsGroup(title: "Title bars", footer: "Two-finger gestures with the pointer over a window's title bar.") {
                ToggleRow(title: "Title bar gestures", isOn: $store.value.titleBarGestures)
                SwitcherKeyLegend(rows: [
                    ("Swipe down", "Minimize"),
                    ("Swipe up", "Fill screen"),
                    ("Swipe left / right", "Tile to the left / right half"),
                    ("Double two-finger tap", "Center"),
                    ("Pinch in / out", "Close / full screen"),
                ])
                .opacity(store.value.titleBarGestures ? 1 : 0.5)
                SliderRow(title: "Title bar height", value: $store.value.titleBarHeight, range: 20...80, step: 2, unit: "pt")
            }
            SettingsGroup(title: "Window snapping shortcuts", footer: "Work on the focused window in any app.") {
                ForEach(Self.snapPositions, id: \.self) { position in
                    ShortcutRow(title: position.displayName, combo: snap(position))
                }
                ShortcutRow(title: "Move to next display", combo: $store.value.nextDisplayShortcut)
                ShortcutRow(title: "Move to previous display", combo: $store.value.previousDisplayShortcut)
            }
            SettingsGroup(title: "Window switcher ⌘-key actions",
                          footer: "Press ⌘ plus the letter while the switcher is open to act on the highlighted window. These take priority over the built-in ⌘W, ⌘M, ⌘Q and ⌘H.") {
                ForEach($switcher.value.customActions) { $action in
                    HStack(spacing: 10) {
                        Toggle("", isOn: $action.enabled).labelsHidden().toggleStyle(.checkbox)
                        Text("⌘")
                        TextField("Key", text: Binding(get: { action.key },
                                                        set: { action.key = String($0.trimmingCharacters(in: .whitespaces).suffix(1)).lowercased() }))
                            .frame(width: 44)
                            .multilineTextAlignment(.center)
                            .textFieldStyle(.roundedBorder)
                        Picker("", selection: $action.action) {
                            ForEach(SwitcherWindowAction.allCases) { Text($0.displayName).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Spacer()
                    }
                    .opacity(action.enabled ? 1 : 0.6)
                }
            }
        }
    }

    private func snap(_ position: TilePosition) -> Binding<KeyCombo?> {
        Binding(get: { store.value.snapShortcuts[position.rawValue] },
                set: { store.value.snapShortcuts[position.rawValue] = $0 })
    }
}
