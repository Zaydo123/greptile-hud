import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettings: Codable, Equatable {
    var showMenuBarIcon = true
    var includeOtherSpaces = true
    var checkedOnboarding = false
}

@MainActor
enum CoreSettings {
    static let general = PersistedStore(name: "general", default: GeneralSettings())

    static func registerPanes() {
        SettingsRegistry.register(SettingsPane(id: "general", title: "General", symbol: "gearshape.fill", color: .gray,
                                               section: .general, order: 0,
                                               keywords: ["login", "permissions", "export", "import", "menu bar"]) {
            AnyView(GeneralPane())
        })
        SettingsRegistry.register(SettingsPane(id: "appearance", title: "Appearance", symbol: "paintbrush.pointed.fill", color: .pink,
                                               section: .customization, order: 0,
                                               keywords: ["glass", "frosted", "theme", "dark", "light", "corner", "opacity", "color"]) {
            AnyView(AppearancePane())
        })
        SettingsRegistry.register(SettingsPane(id: "about", title: "About & Privacy", symbol: "lock.shield.fill", color: .green,
                                               section: .system, order: 100, keywords: ["license", "privacy", "version"]) {
            AnyView(AboutPane())
        })
    }
}

struct GeneralPane: View {
    @ObservedObject private var general = CoreSettings.general
    @ObservedObject private var permissions = Permissions.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var message: String?
    @State private var pollClaim: UUID?

    var body: some View {
        SettingsPage(title: "General") {
            SettingsGroup(title: "Permissions",
                          footer: "Hatch runs fully on your Mac. Accessibility lets it read and arrange windows and see Dock hovers; Screen Recording is used only to draw live window thumbnails, which stay in memory.") {
                PermissionRow(title: "Accessibility", granted: permissions.accessibility) { permissions.requestAccessibility() }
                PermissionRow(title: "Screen Recording", granted: permissions.screenRecording) { permissions.requestScreenRecording() }
                if !permissions.allGranted {
                    HStack {
                        Text("Already allowed in System Settings? Relaunch so macOS applies it.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Relaunch Greptile HUD") { permissions.relaunch() }
                    }
                }
            }
            SettingsGroup(title: "Startup") {
                Toggle("Launch Greptile HUD at login", isOn: $launchAtLogin)
                    .toggleStyle(.checkbox)
                    .compatOnChange(of: launchAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { message = "Couldn't change login item: \(error.localizedDescription)" }
                    }
            }
            SettingsGroup(title: "Windows") {
                ToggleRow(title: "Include windows on other Spaces",
                          help: "Shows windows from every desktop in previews and the switcher.",
                          isOn: $general.value.includeOtherSpaces)
            }
            SettingsGroup(title: "Backup", footer: "Settings, profiles and widgets are plain JSON in ~/Library/Application Support/GreptileHUD/Hatch.") {
                HStack {
                    Button("Export Settings…", action: exportSettings)
                    Button("Import Settings…", action: importSettings)
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppPaths.support]) }
                    Spacer()
                    Button("Reset All…", role: .destructive, action: resetAll)
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .onAppear { if pollClaim == nil { pollClaim = permissions.startPolling() } }
        .onDisappear { permissions.stopPolling(pollClaim); pollClaim = nil }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Hatch Settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runAboveHUD() == .OK, let url = panel.url, let data = StoreRegistry.exportAll() else { return }
        do { try data.write(to: url); message = "Exported to \(url.lastPathComponent)." }
        catch { message = error.localizedDescription }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runAboveHUD() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        message = StoreRegistry.importAll(data) ? "Imported settings." : "That file isn't a Hatch settings export."
    }

    private func resetAll() {
        let alert = NSAlert()
        alert.messageText = "Reset all Hatch settings?"
        alert.informativeText = "Profiles, widgets and preferences return to their defaults."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        if alert.runAboveHUD() == .alertFirstButtonReturn { StoreRegistry.resetAll(); message = "Settings reset." }
    }
}

struct PermissionRow: View {
    let title: String
    let granted: Bool
    let request: () -> Void
    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            Spacer()
            if granted { Text("Granted").foregroundStyle(.secondary) } else { Button("Grant…", action: request) }
        }
    }
}

struct AppearancePane: View {
    @ObservedObject private var store = Appearance.store

    var body: some View {
        SettingsPage(title: "Appearance") {
            SettingsGroup(title: "Background",
                          footer: store.value.material == .glass && !isTahoe ? "Liquid Glass needs macOS 26; a frosted look is used instead." : nil) {
                PickerRow(title: "Style", selection: $store.value.material, options: AppearanceSettings.Material.allCases) { Text($0.displayName) }
                SliderRow(title: "Opacity", value: $store.value.opacity, range: 0...1, format: "%.2f")
                SliderRow(title: "Corner radius", value: $store.value.cornerRadius, range: 0...40, unit: "pt")
                ToggleRow(title: "Border highlight", isOn: $store.value.showBorder)
                HStack {
                    Text("Tint")
                    Spacer()
                    ColorPicker("", selection: Binding(get: { store.value.tintColor ?? .clear },
                                                       set: { store.value.tintHex = $0.hexString }))
                        .labelsHidden()
                    Button("None") { store.value.tintHex = "" }.disabled(store.value.tintHex.isEmpty)
                }
            }
            SettingsGroup(title: "General appearance") {
                PickerRow(title: "Appearance", selection: $store.value.theme, options: AppearanceSettings.Theme.allCases) { Text($0.displayName) }
                SliderRow(title: "Spacing scale", value: $store.value.spacingScale, range: 0.5...1.6, unit: "×", format: "%.1f")
                SliderRow(title: "Unselected content opacity", value: $store.value.unselectedOpacity, range: 0.3...1, format: "%.2f")
                ToggleRow(title: "Rounded corners on window images", isOn: $store.value.roundedPreviewCorners)
                ToggleRow(title: "Use system accent color for selection", isOn: $store.value.useAccentColor)
                if !store.value.useAccentColor {
                    HStack {
                        Text("Selection color")
                        Spacer()
                        ColorPicker("", selection: Binding(get: { Color(hex: store.value.highlightHex) ?? .blue },
                                                           set: { store.value.highlightHex = $0.hexString })).labelsHidden()
                    }
                }
            }
            SettingsGroup(title: "Motion") {
                ToggleRow(title: "Reduce motion", help: "Turns off springs and fades everywhere in Hatch.", isOn: $store.value.reduceMotion)
                SliderRow(title: "Animation speed", value: $store.value.animationSpeed, range: 0.5...2, unit: "×", format: "%.1f")
            }
            SettingsGroup(title: "Preview") {
                HStack(spacing: 16) {
                    ForEach(0..<3) { i in
                        ZStack {
                            CardBackground(selected: i == 1)
                            Image(systemName: ["safari", "terminal", "doc.text"][i]).font(.largeTitle).foregroundStyle(.secondary)
                        }
                        .frame(width: 150, height: 96)
                        .opacity(i == 1 ? 1 : store.value.unselectedOpacity)
                    }
                }
                .padding(18)
                .background(HatchBackground())
                .padding(8)
                .background(LinearGradient(colors: [.indigo, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .clipShape(RoundedRectangle(cornerRadius: 12)))
            }
        }
    }

    private var isTahoe: Bool { if #available(macOS 26, *) { return true } else { return false } }
}

struct AboutPane: View {
    var body: some View {
        SettingsPage(title: "About & Privacy") {
            SettingsGroup(title: "Hatch") {
                Text("Hatch, bundled with Greptile HUD \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                    .font(.headline)
                Text("A free, open-source (MIT) window previewer, window switcher and Dock replacement for macOS. No accounts, no licence keys, no trials — every feature is included.")
                    .foregroundStyle(.secondary)
            }
            SettingsGroup(title: "Privacy") {
                Label("No analytics, telemetry, crash reporting or ads.", systemImage: "eye.slash")
                Label("Window images are captured into memory only and never saved.", systemImage: "memorychip")
                Label("No network access unless you enable an online widget (Weather, Lyrics) — each is off by default and labelled.", systemImage: "network.slash")
                Label("All data lives in ~/Library/Application Support/GreptileHUD/Hatch as readable JSON.", systemImage: "folder")
            }
        }
    }
}
