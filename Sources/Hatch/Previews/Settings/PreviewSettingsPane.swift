import AppKit
import SwiftUI

/// Settings › Dock Previews.
struct PreviewSettingsPane: View {
    @ObservedObject private var store = PreviewStores.previews
    @ObservedObject private var permissions = Permissions.shared

    var body: some View {
        SettingsPage(title: "Dock Previews") {
            if !permissions.screenRecording {
                SettingsGroup(title: "Permission") {
                    PermissionRow(title: "Screen Recording (for live window images)", granted: false) {
                        permissions.requestScreenRecording()
                    }
                }
            }

            SettingsGroup(title: "Preview", footer: "A live mock-up of your settings. Hover cards to see the highlight.") {
                PreviewMockView()
            }

            SettingsGroup(title: "Behavior") {
                ToggleRow(title: "Show window previews when hovering Dock icons", isOn: $store.value.enabled)
                SliderRow(title: "Hover delay", value: $store.value.hoverDelay, range: 0...1, step: 0.02, unit: "s", format: "%.2f")
                SliderRow(title: "Hide delay", value: $store.value.hideDelay, range: 0.05...1, step: 0.05, unit: "s", format: "%.2f")
                ToggleRow(title: "Include minimized windows", isOn: $store.value.includeMinimized)
                ToggleRow(title: "Include windows of hidden apps", isOn: $store.value.includeHiddenApps)
                ToggleRow(title: "Show a panel for apps without windows",
                          help: "Offers New Window and Open buttons.", isOn: $store.value.showEmptyState)
            }

            SettingsGroup(title: "Layout") {
                PickerRow(title: "Layout", selection: $store.value.layout, options: PreviewLayoutMode.allCases) { Text($0.displayName) }
                if store.value.layout == .thumbnails {
                    SliderRow(title: "Maximum per row", value: intBinding(\.maxColumns), range: 1...8, step: 1)
                }
                ToggleRow(title: "Switch to the compact list for many windows", isOn: $store.value.autoCompact)
                if store.value.autoCompact {
                    SliderRow(title: "When an app has more than", value: intBinding(\.autoCompactThreshold),
                              range: 2...20, step: 1, unit: "windows")
                }
                PickerRow(title: "Window title", selection: $store.value.titleStyle, options: PreviewTitleStyle.allCases) { Text($0.displayName) }
                ToggleRow(title: "Show window count in the header", isOn: $store.value.showWindowCount)
                ToggleRow(title: "Show status badges", help: "Minimized, hidden app, and other-Space markers.", isOn: $store.value.showBadges)
            }

            SettingsGroup(title: "Window preview size",
                          footer: "Window images are scaled to fit this size while keeping their proportions. Previews shrink automatically when there isn't room on screen.") {
                ToggleRow(title: "Lock aspect ratio (16:10)", isOn: $store.value.lockAspectRatio)
                ToggleRow(title: "Dynamic image sizing",
                          help: "Scale previews to match each window's real proportions instead of fixed dimensions.",
                          isOn: $store.value.dynamicSizing)
                SliderRow(title: "Preview width", value: $store.value.previewWidth, range: 160...520, step: 5, unit: "px")
                SliderRow(title: "Preview height", value: heightBinding, range: 100...400, step: 5, unit: "px")
                    .disabled(store.value.lockAspectRatio)
                    .opacity(store.value.lockAspectRatio ? 0.55 : 1)
            }

            SettingsGroup(title: "Window buttons") {
                PickerRow(title: "Show buttons", selection: $store.value.buttonVisibility, options: PreviewButtonVisibility.allCases) { Text($0.displayName) }
                PickerRow(title: "Position", selection: $store.value.buttonPlacement, options: PreviewButtonPlacement.allCases) { Text($0.displayName) }
                HStack(spacing: 18) {
                    Toggle("Close", isOn: $store.value.showCloseButton)
                    Toggle("Minimize", isOn: $store.value.showMinimizeButton)
                    Toggle("Zoom", isOn: $store.value.showZoomButton)
                }
                .toggleStyle(.checkbox)
                .disabled(store.value.buttonVisibility == .never)
                PickerRow(title: "Green button", selection: $store.value.zoomAction, options: PreviewZoomAction.allCases) { Text($0.displayName) }
                ToggleRow(title: "Middle-click a preview to close the window", isOn: $store.value.middleClickCloses)
            }

            SettingsGroup(title: "Header actions") {
                HStack(spacing: 18) {
                    Toggle("Minimize All", isOn: $store.value.headerMinimizeAll)
                    Toggle("Close All", isOn: $store.value.headerCloseAll)
                    Toggle("Quit", isOn: $store.value.headerQuit)
                }
                .toggleStyle(.checkbox)
                Text("Right-click the header for more: Restore All, Gather Windows, Hide, Relaunch…")
                    .font(.caption).foregroundStyle(.secondary)
            }

            SettingsGroup(title: "Live thumbnails") {
                ToggleRow(title: "Keep window images updating while the preview is open", isOn: $store.value.liveRefresh)
                if store.value.liveRefresh {
                    SliderRow(title: "Refresh every", value: $store.value.refreshInterval, range: 0.5...5, step: 0.25, unit: "s", format: "%.2f")
                }
            }

            SettingsGroup(title: "Expand on hover",
                          footer: "Resting the pointer on a preview opens a large view of that window. Moving away closes it.") {
                ToggleRow(title: "Show a large preview when hovering a window", isOn: $store.value.expandOnHover)
                if store.value.expandOnHover {
                    SliderRow(title: "After", value: $store.value.expandDelay, range: 0.3...3, step: 0.1, unit: "s", format: "%.1f")
                }
            }

            SettingsGroup(title: "Gestures",
                          footer: "Swipe with two fingers on a trackpad while the pointer is over a preview. Shake: drag a preview quickly back and forth.") {
                ToggleRow(title: "Swipe down to minimize", isOn: $store.value.swipeToMinimize)
                ToggleRow(title: "Swipe up to fill the screen", isOn: $store.value.swipeToFill)
                ToggleRow(title: "Swipe left / right to tile to that half", isOn: $store.value.swipeToTile)
                ToggleRow(title: "Shake a preview to minimize every other window on its display", isOn: $store.value.shakeToFocus)
            }

            HStack {
                Spacer()
                Button("Restore Defaults") { store.reset() }
            }
        }
        .onAppear { permissions.refresh() }
    }

    private var heightBinding: Binding<Double> {
        Binding(get: { store.value.effectiveHeight }, set: { store.value.previewHeight = $0 })
    }

    private func intBinding(_ key: WritableKeyPath<PreviewSettings, Int>) -> Binding<Double> {
        Binding(get: { Double(store.value[keyPath: key]) }, set: { store.value[keyPath: key] = Int($0.rounded()) })
    }
}

/// Renders the real preview views with mock windows so changes are visible immediately.
private struct PreviewMockView: View {
    @ObservedObject private var store = PreviewStores.previews
    @ObservedObject private var appearance = Appearance.store
    @StateObject private var model = PreviewMockView.makeModel()

    private let maxWidth: CGFloat = 600

    var body: some View {
        let layout = PreviewLayoutEngine.compute(entries: model.entries, settings: store.value, appearance: appearance.value,
                                                 edge: .bottom, available: CGSize(width: 1500, height: 900),
                                                 media: nil, mediaPlacement: .above)
        let size = layout.panelSize
        let scale = min(1, maxWidth / max(size.width, 1), 300 / max(size.height, 1))
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.18, blue: 0.42), Color(red: 0.42, green: 0.27, blue: 0.62),
                                    Color(red: 0.2, green: 0.45, blue: 0.75)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            PreviewWindowsPanel(model: model, thumbnails: model.thumbnails, layout: layout)
                .frame(width: size.width, height: size.height)
                .background(HatchBackground())
                .clipShape(RoundedRectangle(cornerRadius: layout.metrics.panelRadius, style: .continuous))
                .scaleEffect(scale)
                .frame(width: size.width * scale, height: size.height * scale)
                .padding(18)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .frame(height: size.height * scale + 36)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { inside in model.hoveredID = inside ? 2 : nil }
        .animation(appearance.value.animation(), value: layout)
    }

    @MainActor
    static func makeModel() -> PreviewPanelModel {
        let model = PreviewPanelModel()
        model.content = .windows
        model.appName = "Safari"
        model.appIcon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        model.entries = [
            PreviewEntry(id: 1, title: "Harbor Club — Shows", appName: "Safari", aspect: 1.6),
            PreviewEntry(id: 2, title: "Four days in Lisbon", appName: "Safari", aspect: 1.45),
            PreviewEntry(id: 3, title: "Grotesk No. 4 — Specimen", appName: "Safari", aspect: 1.78, isMinimized: true),
        ]
        var images: [CGWindowID: CGImage] = [:]
        let palettes: [[Color]] = [[.indigo, .pink], [.orange, .yellow], [.teal, .blue]]
        for (i, entry) in model.entries.enumerated() {
            let w: CGFloat = 480, h = (w / entry.aspect).rounded()
            let renderer = ImageRenderer(content: PreviewMockWindowArt(colors: palettes[i % palettes.count], size: CGSize(width: w, height: h)))
            renderer.scale = 1
            if let cg = renderer.cgImage { images[entry.id] = cg }
        }
        model.thumbnails.setStatic(images)
        return model
    }
}

/// Fake window content for the mock: a title bar and a few blocks.
private struct PreviewMockWindowArt: View {
    let colors: [Color]
    let size: CGSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { c in Circle().fill(c).frame(width: 9, height: 9) }
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.6)).frame(width: size.width * 0.45, height: 12)
                    .padding(.leading, 30)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color(white: 0.93))
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.75)).frame(width: size.width * 0.38, height: 18)
                    RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.75)).frame(width: size.width * 0.3, height: 18)
                    ForEach(0..<4) { _ in
                        RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.2)).frame(width: size.width * 0.36, height: 7)
                    }
                }
                RoundedRectangle(cornerRadius: 10)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(Circle().fill(Color.white.opacity(0.35)).padding(size.height * 0.12))
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(white: 0.98))
        }
        .frame(width: size.width, height: size.height)
    }
}
