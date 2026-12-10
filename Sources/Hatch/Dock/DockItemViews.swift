import AppKit
import SwiftUI

/// Icon images and tint colours, cached (icons are requested every frame while animating).
@MainActor
enum DockIcons {
    private static var cache: [String: NSImage] = [:]
    private static var tints: [String: Color] = [:]
    /// Updated by the controller's poll; the Trash icon shows full / empty.
    static var trashIsFull = false

    static func image(for entry: DockEntry) -> NSImage? {
        if let app = entry.app, let icon = app.icon, entry.item?.kind != .group { return icon }
        if let url = entry.appURL { return file(url.path) }
        guard let item = entry.item else { return nil }
        switch item.kind {
        case .app, .folder, .file:
            return item.path.map(file)
        case .trash:
            return NSImage(named: trashIsFull ? NSImage.trashFullName : NSImage.trashEmptyName)
        default:
            return nil
        }
    }

    static func file(_ path: String) -> NSImage {
        if let i = cache[path] { return i }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 256, height: 256)
        cache[path] = icon
        return icon
    }

    static func app(_ ref: DockAppRef, running: NSRunningApplication?) -> NSImage {
        if let icon = running?.icon { return icon }
        return file(ref.url?.path ?? ref.path)
    }

    static func invalidate(path: String) { cache[path] = nil }

    /// Average colour of an icon (for the tinted-card indicator).
    static func tint(for key: String, image: NSImage?) -> Color {
        if let t = tints[key] { return t }
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .accentColor }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .accentColor }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let a = Double(pixel[3]) / 255
        guard a > 0.05 else { return .accentColor }
        var r = Double(pixel[0]) / 255 / a, g = Double(pixel[1]) / 255 / a, b = Double(pixel[2]) / 255 / a
        // Boost saturation a little so greyish averages still read as a colour.
        let mean = (r + g + b) / 3
        r = min(1, mean + (r - mean) * 1.6); g = min(1, mean + (g - mean) * 1.6); b = min(1, mean + (b - mean) * 1.6)
        let color = Color(.sRGB, red: max(0, r), green: max(0, g), blue: max(0, b), opacity: 1)
        tints[key] = color
        return color
    }
}

/// Draws one dock entry inside its (already magnified) box.
struct DockEntryView: View {
    let entry: DockEntry
    let size: CGSize
    let model: DockViewModel
    let isDropTarget: Bool
    let isPressed: Bool

    private var side: CGFloat { min(size.width, size.height) }
    private var settings: DockSettings { model.settings }

    var body: some View {
        content
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topTrailing) { badge }
            .scaleEffect(isDropTarget ? 1.14 : 1)
            .brightness(isPressed ? -0.22 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isDropTarget)
    }

    @ViewBuilder private var content: some View {
        switch entry.kind {
        case .sectionSeparator:
            DockSeparatorView(vertical: model.isVertical, length: model.iconSize, visible: settings.showSeparators)
        case .widgets:
            DockWidgetStackView(entry: entry, model: model, size: size)
        case .profileButton:
            DockProfileButtonView(symbol: DockProfileManager.shared.profile(model.profileID)?.symbol ?? "square.grid.2x2", side: side)
        case .running:
            appIcon
        case .item:
            switch entry.itemKind {
            case .separator:
                DockSeparatorView(vertical: model.isVertical, length: model.iconSize, visible: settings.showSeparators)
            case .spacer, .flexibleSpacer, .none:
                Color.clear
            case .group:
                DockGroupIconView(item: entry.item!, side: side, highlighted: isDropTarget)
            case .tray:
                DockTrayIconView(item: entry.item!, side: side)
            case .link:
                DockLinkIconView(item: entry.item!, side: side)
            case .app:
                appIcon
            default:
                iconImage
            }
        }
    }

    private var appIcon: some View {
        ZStack {
            if settings.indicator == .card, entry.isRunning {
                let tint = DockIcons.tint(for: entry.id, image: DockIcons.image(for: entry))
                RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
                    .fill(tint.opacity(entry.isFrontmost ? 0.55 : 0.3))
                    .overlay(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
                        .strokeBorder(tint.opacity(entry.isFrontmost ? 0.9 : 0.45), lineWidth: 1))
                    .frame(width: side * 1.16, height: side * 1.16)
            }
            iconImage
                .opacity(entry.isHidden ? 0.55 : 1)
        }
    }

    private var iconImage: some View {
        Group {
            if let image = DockIcons.image(for: entry) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "questionmark.app.dashed").resizable().aspectRatio(contentMode: .fit)
                    .foregroundStyle(.secondary).padding(side * 0.1)
            }
        }
        .frame(width: side, height: side)
    }

    @ViewBuilder private var badge: some View {
        if let badge = entry.badge, !badge.isEmpty {
            let font = max(9, side * 0.22)
            Text(badge.count > 4 ? String(badge.prefix(3)) + "…" : badge)
                .font(.system(size: font, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, font * 0.4)
                .frame(minWidth: font * 1.55, minHeight: font * 1.55)
                .background(Capsule().fill(Color.red))
                .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                .offset(x: font * 0.35, y: -font * 0.25)
        }
    }
}

struct DockSeparatorView: View {
    let vertical: Bool
    let length: CGFloat
    let visible: Bool

    var body: some View {
        if visible {
            ZStack {
                if vertical {
                    Capsule().fill(Color.primary.opacity(0.28)).frame(width: length * 0.78, height: 1.2)
                } else {
                    Capsule().fill(Color.primary.opacity(0.28)).frame(width: 1.2, height: length * 0.78)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }
}

/// A folder-like tile showing up to four member app icons.
struct DockGroupIconView: View {
    let item: DockItem
    let side: CGFloat
    var highlighted = false

    var body: some View {
        let apps = Array((item.apps ?? []).prefix(4))
        let running = WindowManager.regularApps()
        let cell = side * 0.36
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                .fill(Color.primary.opacity(0.13))
                .overlay(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                    .strokeBorder(highlighted ? Color.accentColor : Color.white.opacity(0.18), lineWidth: highlighted ? 2 : 1))
            if apps.isEmpty {
                Image(systemName: item.symbol ?? "square.grid.2x2")
                    .font(.system(size: side * 0.4, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.fixed(cell), spacing: side * 0.06), GridItem(.fixed(cell), spacing: side * 0.06)],
                          spacing: side * 0.06) {
                    ForEach(apps, id: \.self) { ref in
                        Image(nsImage: DockIcons.app(ref, running: ref.runningApp(in: running)))
                            .resizable().interpolation(.high).frame(width: cell, height: cell)
                    }
                }
                .frame(width: side * 0.8)
            }
        }
        .frame(width: side * 0.92, height: side * 0.92)
        .frame(width: side, height: side)
    }
}

/// The File Tray shelf icon: fanned file icons, or an empty tray.
struct DockTrayIconView: View {
    let item: DockItem
    let side: CGFloat

    var body: some View {
        let files = Array((item.files ?? []).prefix(3))
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.62, blue: 0.98), Color(red: 0.2, green: 0.42, blue: 0.9)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: side * 0.92, height: side * 0.92)
            if files.isEmpty {
                Image(systemName: "tray")
                    .font(.system(size: side * 0.42, weight: .medium))
                    .foregroundStyle(.white)
            } else {
                ForEach(Array(files.enumerated()), id: \.element.id) { i, f in
                    Image(nsImage: DockIcons.file(f.path))
                        .resizable().interpolation(.high)
                        .frame(width: side * 0.52, height: side * 0.52)
                        .rotationEffect(.degrees(Double(i - (files.count - 1) / 2) * 12 - (files.count == 2 ? 6 : 0)))
                        .offset(x: CGFloat(i) * side * 0.08 - side * 0.06, y: -side * 0.04)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                }
                Image(systemName: "tray.fill")
                    .font(.system(size: side * 0.2, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .offset(y: side * 0.3)
            }
        }
        .frame(width: side, height: side)
    }
}

/// Link tile: SF Symbol on a gradient square.
struct DockLinkIconView: View {
    let item: DockItem
    let side: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.98, green: 0.98, blue: 1), Color(red: 0.84, green: 0.87, blue: 0.93)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous).strokeBorder(.black.opacity(0.08)))
            Image(systemName: item.symbol?.isEmpty == false ? item.symbol! : "globe")
                .font(.system(size: side * 0.46, weight: .medium))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.25, green: 0.55, blue: 1), Color(red: 0.1, green: 0.35, blue: 0.85)],
                                                startPoint: .top, endPoint: .bottom))
        }
        .frame(width: side * 0.9, height: side * 0.9)
        .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
        .frame(width: side, height: side)
    }
}

struct DockProfileButtonView: View {
    let symbol: String
    let side: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.12))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
            Image(systemName: symbol)
                .font(.system(size: side * 0.36, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .frame(width: side * 0.78, height: side * 0.78)
        .frame(width: side, height: side)
    }
}

/// Running-app indicator dot.
struct DockIndicatorDot: View {
    let active: Bool
    let size: CGFloat
    var body: some View {
        Circle()
            .fill(Color.primary.opacity(active ? 0.85 : 0.5))
            .frame(width: size, height: size)
    }
}

/// Name label shown above (or beside) the hovered icon.
struct DockHoverLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(HatchBackground(cornerRadius: 9))
            .fixedSize()
    }
}
