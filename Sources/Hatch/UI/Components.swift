import AppKit
import SwiftUI

struct AppIconView: View {
    let app: NSRunningApplication?
    var url: URL? = nil
    var size: CGFloat = 32

    var body: some View {
        Image(nsImage: icon)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }

    private var icon: NSImage {
        if let i = app?.icon { return i }
        if let url { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }
}

/// macOS-style close / minimize / zoom buttons used on previews and switcher cards.
struct TrafficLights: View {
    var onClose: (() -> Void)?
    var onMinimize: (() -> Void)?
    var onZoom: (() -> Void)?
    var size: CGFloat = 13
    @State private var hovering = false

    var body: some View {
        HStack(spacing: size * 0.6) {
            if let onClose { light(.red, "xmark", onClose) }
            if let onMinimize { light(.yellow, "minus", onMinimize) }
            if let onZoom { light(.green, "arrow.up.left.and.arrow.down.right", onZoom) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Capsule().fill(.black.opacity(0.18)))
        .onHover { hovering = $0 }
    }

    private func light(_ color: Color, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(color.opacity(hovering ? 1 : 0.55))
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.55, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.55))
                        .opacity(hovering ? 1 : 0))
        }
        .buttonStyle(.plain)
    }
}

/// Middle-truncating label that matches the look in previews ("Lisbon gui…le Chrome").
struct TitlePill: View {
    let text: String
    var font: Font = .system(size: 13, weight: .medium)

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(.black.opacity(0.18)))
    }
}

extension View {
    /// Applies the user's global animation preferences.
    func hatchAnimation<V: Equatable>(value: V) -> some View {
        animation(Appearance.current.animation(), value: value)
    }
}
