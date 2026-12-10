import SwiftUI

/// Hatch Dock widgets. Widgets are plain SwiftUI views registered in `WidgetRegistry`;
/// the Dock module hosts them, the Widgets module provides them. Adding a widget is one file:
/// implement a view, add a `WidgetDescriptor` in `WidgetsModule.start()`.
enum WidgetSize: String, Codable, CaseIterable, Identifiable {
    /// Same footprint as one dock icon.
    case small
    /// Two icons wide (or tall on a vertical dock).
    case wide
    /// Four icons wide.
    case large
    var id: String { rawValue }
    var units: CGFloat { switch self { case .small: return 1; case .wide: return 2; case .large: return 4 } }
}

struct WidgetContext {
    /// Unique per placed widget; use it to key per-instance state (see `WidgetStorage`).
    let instanceID: UUID
    /// Point size available to the widget's view.
    let size: CGSize
    let isVertical: Bool
    let widgetSize: WidgetSize
}

struct WidgetDescriptor: Identifiable {
    let id: String              // stable, e.g. "clock.flip"
    let name: String
    let category: String        // "Time", "Your day", "Media & sound", "System", "Focus & tools", "Weather"
    let symbol: String          // SF Symbol for galleries
    let summary: String
    var supportedSizes: [WidgetSize] = [.small, .wide]
    var defaultSize: WidgetSize = .small
    /// True if the widget talks to the network (only when the user enables it).
    var usesNetwork = false
    /// Compact content shown in the dock.
    let make: @MainActor (WidgetContext) -> AnyView
    /// Optional larger popover shown when the widget is clicked.
    var makeExpanded: (@MainActor (WidgetContext) -> AnyView)? = nil
}

@MainActor
enum WidgetRegistry {
    private(set) static var all: [WidgetDescriptor] = []

    static func register(_ d: WidgetDescriptor) {
        all.removeAll { $0.id == d.id }
        all.append(d)
    }

    static func descriptor(_ id: String) -> WidgetDescriptor? { all.first { $0.id == id } }

    static var categories: [String] { Array(Set(all.map(\.category))).sorted() }
}

/// Tiny per-widget-instance key/value storage persisted to Application Support.
@MainActor
final class WidgetStorage: ObservableObject {
    static let shared = WidgetStorage()
    private let store = PersistedStore<[String: [String: String]]>(name: "widget-data", default: [:])

    func get(_ instance: UUID, _ key: String) -> String? { store.value[instance.uuidString]?[key] }

    func set(_ instance: UUID, _ key: String, _ value: String?) {
        objectWillChange.send()
        var dict = store.value[instance.uuidString] ?? [:]
        dict[key] = value
        store.value[instance.uuidString] = dict
    }

    func binding(_ instance: UUID, _ key: String, default def: String = "") -> Binding<String> {
        Binding(get: { self.get(instance, key) ?? def }, set: { self.set(instance, key, $0) })
    }
}
