import SwiftUI

enum SettingsSection: Int, CaseIterable, Identifiable {
    case general, features, customization, system
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .general: return ""
        case .features: return "Features"
        case .customization: return "Customization"
        case .system: return "System"
        }
    }
}

struct SettingsPane: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var color: Color = .accentColor
    let section: SettingsSection
    let order: Int
    /// Extra words matched by the settings search box.
    var keywords: [String] = []
    let content: @MainActor () -> AnyView
}

/// Modules register their own panes in `start()`; the settings window lists them by section.
@MainActor
enum SettingsRegistry {
    private(set) static var panes: [SettingsPane] = []

    static func register(_ pane: SettingsPane) {
        panes.removeAll { $0.id == pane.id }
        panes.append(pane)
        panes.sort { ($0.section.rawValue, $0.order) < ($1.section.rawValue, $1.order) }
    }
}

// MARK: - Shared form building blocks so every pane looks the same.

struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(title).font(.largeTitle.weight(.semibold)).padding(.bottom, 2)
                content
            }
            .padding(28)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 14) { content }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct ToggleRow: View {
    let title: String
    var help: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: $isOn).toggleStyle(.checkbox)
            if let help { Text(help).font(.caption).foregroundStyle(.secondary).padding(.leading, 20) }
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var unit: String = ""
    var format: String = "%.0f"
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            HStack {
                if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
                Text(String(format: format, value) + (unit.isEmpty ? "" : " \(unit)"))
                    .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 64, alignment: .trailing)
            }
        }
    }
}

struct PickerRow<T: Hashable & Identifiable, Label: View>: View {
    let title: String
    @Binding var selection: T
    let options: [T]
    var segmented = true
    @ViewBuilder let label: (T) -> Label
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Picker("", selection: $selection) {
                ForEach(options) { label($0).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .modifier(SegmentedIf(segmented && options.count <= 5))
        }
    }
}

private struct SegmentedIf: ViewModifier {
    let on: Bool
    init(_ on: Bool) { self.on = on }
    func body(content: Content) -> some View {
        if on { content.pickerStyle(.segmented) } else { content.pickerStyle(.menu) }
    }
}

struct ShortcutRow: View {
    let title: String
    @Binding var combo: KeyCombo?
    var help: String? = nil
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let help { Text(help).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            KeyRecorder(combo: $combo)
        }
    }
}
