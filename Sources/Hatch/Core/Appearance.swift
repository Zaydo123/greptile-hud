import SwiftUI

/// Visual settings shared by every surface (previews, switcher, dock, widgets) so the app
/// looks like one coherent system. Feature-specific sizing lives in each module's own store.
struct AppearanceSettings: Codable, Equatable {
    enum Material: String, Codable, CaseIterable, Identifiable {
        case glass, frosted, clear, solid
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .glass: return "Liquid Glass"
            case .frosted: return "Frosted"
            case .clear: return "Clear"
            case .solid: return "Solid"
            }
        }
    }

    enum Theme: String, Codable, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var displayName: String { rawValue.capitalized }
        var colorScheme: ColorScheme? {
            switch self { case .system: return nil; case .light: return .light; case .dark: return .dark }
        }
    }

    var material: Material = .glass
    var theme: Theme = .system
    /// 0 = most transparent, 1 = most opaque.
    var opacity: Double = 0.5
    var cornerRadius: Double = 22
    var spacingScale: Double = 1.0
    var unselectedOpacity: Double = 0.85
    var roundedPreviewCorners: Bool = true
    var showBorder: Bool = true
    var useAccentColor: Bool = true
    /// Hex like "#4F8CFF"; used when `useAccentColor` is false.
    var highlightHex: String = "#4F8CFF"
    var tintHex: String = ""
    var animationSpeed: Double = 1.0
    var reduceMotion: Bool = false

    var highlightColor: Color {
        useAccentColor ? .accentColor : (Color(hex: highlightHex) ?? .accentColor)
    }

    var tintColor: Color? { tintHex.isEmpty ? nil : Color(hex: tintHex) }

    func animation(_ base: Animation = .spring(response: 0.28, dampingFraction: 0.82)) -> Animation? {
        reduceMotion ? nil : base.speed(animationSpeed)
    }
}

@MainActor
enum Appearance {
    static let store = PersistedStore(name: "appearance", default: AppearanceSettings())
    static var current: AppearanceSettings { store.value }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: Double
        if s.count == 8 {
            r = Double((v >> 24) & 0xFF) / 255; g = Double((v >> 16) & 0xFF) / 255
            b = Double((v >> 8) & 0xFF) / 255; a = Double(v & 0xFF) / 255
        } else {
            r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255
            b = Double(v & 0xFF) / 255; a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02X%02X%02X", Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
    }
}
