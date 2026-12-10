import AppKit
import SwiftUI

/// Settings › Widgets: a live gallery of every widget plus the global widget settings.
/// (Placing widgets in the Dock happens in the Dock pane.)
@MainActor
enum WidgetsPane {
    static func register() {
        SettingsRegistry.register(SettingsPane(
            id: "widgets", title: "Widgets", symbol: "square.grid.2x2.fill", color: .orange,
            section: .customization, order: 10,
            keywords: ["widgets", "clock", "weather", "calendar", "clipboard", "pomodoro", "timer", "battery", "cpu",
                       "memory", "network", "music", "now playing", "sun", "sunrise", "habit", "notes", "to-do",
                       "ambient", "noise", "calculator", "color picker", "caffeinate", "dark mode", "24-hour", "seconds",
                       "temperature", "fahrenheit", "celsius", "location"]) {
            AnyView(WidgetsSettingsView())
        })
    }
}

private struct WidgetsSettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case gallery = "Gallery", settings = "Settings"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .gallery

    var body: some View {
        SettingsPage(title: "Widgets") {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            switch tab {
            case .gallery: WidgetGallery()
            case .settings: WidgetGlobalSettings()
            }
        }
    }
}

// MARK: - Gallery

private struct WidgetGallery: View {
    @State private var vertical = false
    @State private var query = ""
    private let unit: CGFloat = 56

    var body: some View {
        let all = WidgetRegistry.all.filter { d in
            query.isEmpty || d.name.localizedCaseInsensitiveContains(query) || d.summary.localizedCaseInsensitiveContains(query)
                || d.category.localizedCaseInsensitiveContains(query)
        }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("\(WidgetRegistry.all.count) widgets. Add them to your Dock from the Dock pane; click a placed widget for more.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                TextField("Filter widgets", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Spacer()
                Toggle("Preview vertical dock", isOn: $vertical).toggleStyle(.checkbox)
            }
            let categories = WCat.order.filter { c in all.contains { $0.category == c } }
                + Set(all.map(\.category)).subtracting(WCat.order).sorted()
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(categories, id: \.self) { cat in
                    SettingsGroup(title: cat) {
                        ForEach(all.filter { $0.category == cat }) { d in
                            WidgetGalleryRow(descriptor: d, unit: unit, vertical: vertical)
                            if d.id != all.last(where: { $0.category == cat })?.id { Divider() }
                        }
                    }
                }
            }
        }
    }
}

private struct WidgetGalleryRow: View {
    let descriptor: WidgetDescriptor
    let unit: CGFloat
    let vertical: Bool
    @State private var showExpanded = false
    private static let previewID = UUID(uuidString: "5A7C0000-0000-4000-8000-00000000A11E")!

    var body: some View {
        let d = descriptor
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: d.symbol)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.orange.gradient))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(d.name).font(.system(size: 13, weight: .semibold))
                        if d.usesNetwork { badge("Online", "network", .blue) }
                        if let p = WidgetCatalog.permissions[d.id] { badge("Needs \(p)", "lock.fill", .orange) }
                        if d.makeExpanded != nil { badge("Click to expand", "rectangle.expand.vertical", .gray) }
                    }
                    Text(d.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if d.makeExpanded != nil {
                    Button(showExpanded ? "Hide" : "Preview popover") { showExpanded.toggle() }.controlSize(.small)
                }
            }
            ScrollView(.horizontal) {
                HStack(alignment: vertical ? .top : .center, spacing: 14) {
                    ForEach(d.supportedSizes) { size in
                        VStack(spacing: 6) {
                            preview(d, size: size)
                            Text(size.rawValue.capitalized + (size == d.defaultSize ? " · default" : ""))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    if showExpanded, let e = d.makeExpanded {
                        e(WidgetContext(instanceID: Self.previewID, size: CGSize(width: unit * 2, height: unit), isVertical: false, widgetSize: .wide))
                            .background(HatchBackground(cornerRadius: 16))
                            .padding(8)
                            .environment(\.wPreview, true)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.never)
        }
        .padding(.vertical, 2)
    }

    private func preview(_ d: WidgetDescriptor, size: WidgetSize) -> some View {
        let long = unit * size.units
        let s = vertical ? CGSize(width: unit, height: long) : CGSize(width: long, height: unit)
        return d.make(WidgetContext(instanceID: Self.previewID, size: s, isVertical: vertical, widgetSize: size))
            .frame(width: s.width, height: s.height)
            .padding(7)
            .background(HatchBackground(cornerRadius: 16))
            .environment(\.wPreview, true)
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.13)))
    }
}

// MARK: - Global settings

private struct WidgetGlobalSettings: View {
    @ObservedObject private var prefs = WidgetPrefs.store
    @ObservedObject private var clip = WClipboard.shared
    @ObservedObject private var weather = WWeather.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsGroup(title: "Clocks") {
                ToggleRow(title: "24-hour time", isOn: $prefs.value.use24Hour)
                ToggleRow(title: "Show seconds", help: "Digital, flip and pixel clocks show seconds when there's room.",
                          isOn: $prefs.value.showSeconds)
            }

            SettingsGroup(title: "Weather & sun",
                          footer: "Weather comes from Open-Meteo (open-meteo.com), a free service with no account or API key. Only the coordinates of the location you set are sent, at most every 30 minutes while a weather widget is visible. The Sun Cycle widget is calculated on your Mac and works offline.") {
                ToggleRow(title: "Allow online weather (Open-Meteo)",
                          help: "Off by default. Also enables city search below.",
                          isOn: $prefs.value.weatherOnline)
                PickerRow(title: "Temperature", selection: $prefs.value.temperatureUnit,
                          options: WidgetPreferences.TemperatureUnit.allCases) { Text($0.title) }
                Text("Location").font(.system(size: 13))
                WLocationPicker()
                if let err = weather.lastError, prefs.value.weatherOnline {
                    Text(err).font(.caption).foregroundStyle(.orange)
                }
            }

            SettingsGroup(title: "Clipboard history",
                          footer: "Off by default. When on, Hatch checks the clipboard twice a second and remembers recent items in memory only — nothing is written to disk and history is cleared when Hatch quits. Items that password managers mark as concealed or transient are never recorded.") {
                ToggleRow(title: "Remember clipboard history", isOn: $prefs.value.clipboardEnabled)
                SliderRow(title: "Items to keep", value: Binding(get: { Double(prefs.value.clipboardMaxItems) },
                                                                 set: { prefs.value.clipboardMaxItems = Int($0) }),
                          range: 5...100, step: 5)
                ToggleRow(title: "Include images", isOn: $prefs.value.clipboardImages)
                HStack {
                    Text("\(clip.items.count) items in history").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear History") { clip.clear() }.disabled(clip.items.isEmpty)
                }
            }

            SettingsGroup(title: "Pomodoro") {
                SliderRow(title: "Focus", value: $prefs.value.pomodoroWork, range: 5...90, step: 5, unit: "min")
                SliderRow(title: "Short break", value: $prefs.value.pomodoroShortBreak, range: 1...30, step: 1, unit: "min")
                SliderRow(title: "Long break", value: $prefs.value.pomodoroLongBreak, range: 5...60, step: 5, unit: "min")
                SliderRow(title: "Focus sessions before a long break",
                          value: Binding(get: { Double(prefs.value.pomodoroCycles) }, set: { prefs.value.pomodoroCycles = Int($0) }),
                          range: 2...8, step: 1)
                ToggleRow(title: "Start the next phase automatically", isOn: $prefs.value.pomodoroAutoStart)
                ToggleRow(title: "Play a sound at each transition",
                          help: "A notification is also shown when Hatch runs as an app bundle.", isOn: $prefs.value.pomodoroSound)
            }

            SettingsGroup(title: "Ambient sounds", footer: "Sounds are synthesised live on your Mac — nothing is downloaded.") {
                PickerRow(title: "Sound", selection: Binding(get: { prefs.value.ambientKind }, set: { WAmbient.shared.setKindQuietly($0) }),
                          options: WidgetNoise.Kind.allCases) { Text($0.title) }
                SliderRow(title: "Volume", value: Binding(get: { prefs.value.ambientVolume }, set: { WAmbient.shared.setVolume($0) }),
                          range: 0...1, format: "%.2f")
                PickerRow(title: "Sleep timer", selection: Binding(get: { WSleepOption(prefs.value.ambientSleepMinutes) },
                                                                   set: { prefs.value.ambientSleepMinutes = $0.minutes }),
                          options: WSleepOption.all, segmented: false) { Text($0.title) }
            }

            SettingsGroup(title: "System monitors") {
                SliderRow(title: "Update every", value: $prefs.value.systemInterval, range: 1...10, step: 1, unit: "s")
                SliderRow(title: "Recent files from the last",
                          value: Binding(get: { Double(prefs.value.recentFilesDays) }, set: { prefs.value.recentFilesDays = Int($0) }),
                          range: 1...14, step: 1, unit: "days")
            }

            HStack {
                Spacer()
                Button("Reset Widget Settings") { prefs.reset() }
            }
        }
    }
}

private struct WSleepOption: Hashable, Identifiable {
    let minutes: Double
    init(_ m: Double) { minutes = m }
    var id: Double { minutes }
    var title: String { minutes == 0 ? "Never" : "\(Int(minutes)) minutes" }
    static let all = [0.0, 15, 30, 60, 90].map(WSleepOption.init)
}
