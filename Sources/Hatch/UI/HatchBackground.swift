import AppKit
import SwiftUI

/// The single background treatment used by every Hatch surface. Honours the user's material
/// choice (Liquid Glass on macOS 26+, frosted, clear, solid), opacity, tint and border.
struct HatchBackground: View {
    @ObservedObject private var appearance = Appearance.store
    var cornerRadius: CGFloat? = nil
    var materialOverride: AppearanceSettings.Material? = nil

    var body: some View {
        let s = appearance.value
        let radius: CGFloat = cornerRadius ?? CGFloat(s.cornerRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            switch materialOverride ?? s.material {
            case .glass:
                GlassLayer(shape: shape, opacity: s.opacity)
            case .frosted:
                VisualEffectBlur(material: .hudWindow).clipShape(shape)
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(s.opacity * 0.5))
            case .clear:
                VisualEffectBlur(material: .underWindowBackground).clipShape(shape).opacity(0.6)
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(s.opacity * 0.25))
            case .solid:
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.75 + s.opacity * 0.25))
            }
            if let tint = s.tintColor { shape.fill(tint.opacity(0.18)) }
            if s.showBorder {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
            }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
    }
}

private struct GlassLayer<S: Shape>: View {
    let shape: S
    let opacity: Double

    var body: some View {
        // Liquid Glass needs the macOS 26 SDK (Swift 6.2 toolchain); older toolchains, such as
        // CI's, compile only the frosted fallback.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: shape)
                .overlay(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(opacity * 0.35)))
        } else {
            frosted
        }
        #else
        frosted
        #endif
    }

    private var frosted: some View {
        ZStack {
            VisualEffectBlur(material: .popover).clipShape(shape)
            shape.fill(Color(nsColor: .windowBackgroundColor).opacity(opacity * 0.3))
        }
    }
}

struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

/// Rounded "card" used for a single item inside a surface (a window preview, a list row…).
struct CardBackground: View {
    var selected: Bool
    var hovered: Bool = false
    var cornerRadius: CGFloat = 14
    @ObservedObject private var appearance = Appearance.store

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(Color.primary.opacity(hovered || selected ? 0.10 : 0.05))
            if selected {
                shape.strokeBorder(appearance.value.highlightColor, lineWidth: 2.5)
            } else {
                shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
        }
    }
}
