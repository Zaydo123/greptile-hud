import AppKit
import SwiftUI

/// Entry point for the Widgets feature module. Called once from AppDelegate after launch.
/// Registers every widget with `WidgetRegistry` (the Dock module hosts them) and the
/// Settings › Widgets pane (gallery + global widget settings).
@MainActor
enum WidgetsModule {
    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        WTimeWidgets.register()
        WDayWidgets.register()
        WMediaWidgets.register()
        WSystemWidgets.register()
        WFocusWidgets.register()
        WToolWidgets.register()
        WWeatherWidgets.register()
        WidgetsPane.register()
        WServices.startBackground()
    }

    static func stop() {
        WServices.stopAll()
        started = false
    }
}

/// Widget categories (also the gallery's section order).
enum WCat {
    static let time = "Time"
    static let day = "Your day"
    static let media = "Media & sound"
    static let system = "System"
    static let focus = "Focus & tools"
    static let weather = "Weather"
    static let order = [time, day, media, system, focus, weather]
}

/// Extra metadata the gallery shows (permission badges).
@MainActor
enum WidgetCatalog {
    private(set) static var permissions: [String: String] = [:]
    private(set) static var ids: [String] = []

    static func note(id: String, permission: String?) {
        if let permission { permissions[id] = permission }
        if !ids.contains(id) { ids.append(id) }
    }
}

@MainActor
func wRegister<V: View>(_ id: String, _ name: String, _ category: String, symbol: String, summary: String,
                        sizes: [WidgetSize] = [.small, .wide], defaultSize: WidgetSize = .small,
                        network: Bool = false, permission: String? = nil,
                        view: @escaping @MainActor (WidgetContext) -> V) {
    WidgetCatalog.note(id: id, permission: permission)
    WidgetRegistry.register(WidgetDescriptor(
        id: id, name: name, category: category, symbol: symbol, summary: summary,
        supportedSizes: sizes, defaultSize: defaultSize, usesNetwork: network,
        make: { ctx in AnyView(view(ctx).frame(width: ctx.size.width, height: ctx.size.height)) },
        makeExpanded: nil))
}

@MainActor
func wRegister<V: View, E: View>(_ id: String, _ name: String, _ category: String, symbol: String, summary: String,
                                 sizes: [WidgetSize] = [.small, .wide], defaultSize: WidgetSize = .small,
                                 network: Bool = false, permission: String? = nil,
                                 view: @escaping @MainActor (WidgetContext) -> V,
                                 expanded: @escaping @MainActor (WidgetContext) -> E) {
    WidgetCatalog.note(id: id, permission: permission)
    WidgetRegistry.register(WidgetDescriptor(
        id: id, name: name, category: category, symbol: symbol, summary: summary,
        supportedSizes: sizes, defaultSize: defaultSize, usesNetwork: network,
        make: { ctx in AnyView(view(ctx).frame(width: ctx.size.width, height: ctx.size.height)) },
        makeExpanded: { ctx in AnyView(expanded(ctx)) }))
}
