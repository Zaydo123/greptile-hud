import AppKit
import Combine
import SwiftUI

// Shared building blocks for every Hatch widget: size metrics, the tile card, rings, sparklines,
// the expanded-popover chrome, and the visibility-driven sampler base class.

// MARK: - Metrics

/// Size-derived measurements so one widget view scales from a 44pt tile to a 4-wide strip,
/// horizontally or vertically.
struct WM {
    let size: CGSize
    let isVertical: Bool
    let widgetSize: WidgetSize

    init(_ ctx: WidgetContext) {
        size = ctx.size
        isVertical = ctx.isVertical
        widgetSize = ctx.widgetSize
    }

    var w: CGFloat { size.width }
    var h: CGFloat { size.height }
    var short: CGFloat { max(1, min(w, h)) }
    var long: CGFloat { max(w, h) }
    /// Lays out along the long axis horizontally (true for horizontal docks and squares).
    var horizontal: Bool { w >= h }
    /// Square-ish: one dock icon.
    var isSmall: Bool { long / short < 1.4 }
    /// Roughly 2:1.
    var isWide: Bool { !isSmall && long / short < 3 }
    /// Roughly 4:1.
    var isLarge: Bool { long / short >= 3 }
    var radius: CGFloat { short * 0.24 }
    var pad: CGFloat { max(3, short * 0.11) }
    var tiny: Bool { short < 54 }

    func font(_ fraction: CGFloat, _ weight: Font.Weight = .semibold, design: Font.Design = .rounded) -> Font {
        .system(size: max(6, short * fraction), weight: weight, design: design)
    }

    /// HStack on horizontal tiles, VStack on vertical ones.
    func axis<C: View>(spacing: CGFloat? = nil, @ViewBuilder _ content: () -> C) -> some View {
        let s = spacing ?? pad
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: s)) : AnyLayout(VStackLayout(spacing: s))
        return layout { content() }
    }
}

// MARK: - Environment

private struct WPreviewKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True inside galleries/previews: widgets show sample data and never prompt for permissions.
    var wPreview: Bool {
        get { self[WPreviewKey.self] }
        set { self[WPreviewKey.self] = newValue }
    }
}

// MARK: - Tile

/// The subtle rounded card every widget sits on. Transparent enough for the dock's glass.
struct WCard: View {
    var radius: CGFloat
    var tint: Color? = nil
    var strength: Double = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = scheme == .dark
        ZStack {
            shape.fill(Color.primary.opacity((dark ? 0.09 : 0.055) * strength))
            if let tint {
                shape.fill(LinearGradient(colors: [tint.opacity(dark ? 0.34 : 0.26), tint.opacity(dark ? 0.16 : 0.10)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(dark ? 0.16 : 0.55), Color.white.opacity(dark ? 0.04 : 0.15)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        }
    }
}

/// Fixed-size container: frames content to the widget size and draws the card.
struct WTile<Content: View>: View {
    let m: WM
    var tint: Color? = nil
    var card = true
    var padding: CGFloat? = nil
    @ViewBuilder var content: () -> Content

    init(_ ctx: WidgetContext, tint: Color? = nil, card: Bool = true, padding: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.m = WM(ctx)
        self.tint = tint
        self.card = card
        self.padding = padding
        self.content = content
    }

    var body: some View {
        content()
            .padding(padding ?? m.pad)
            .frame(width: m.w, height: m.h)
            .background { if card { WCard(radius: m.radius, tint: tint) } }
            .clipShape(RoundedRectangle(cornerRadius: m.radius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: m.radius, style: .continuous))
    }
}

// MARK: - Primitives

struct WRing: View {
    var progress: Double
    var color: Color = .accentColor
    var lineWidth: CGFloat
    var track: Color = Color.primary.opacity(0.12)
    var gradient = true

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(gradient ? AnyShapeStyle(AngularGradient(colors: [color.opacity(0.75), color], center: .center,
                                                                startAngle: .degrees(0), endAngle: .degrees(360 * max(0.01, min(1, progress)))))
                                 : AnyShapeStyle(color),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0.002 ? 1 : 0)
        }
        .padding(lineWidth / 2)
    }
}

/// Filled sparkline for 0…1 values (oldest first).
struct WSparkline: View {
    var values: [Double]
    var color: Color = .accentColor
    var maxValue: Double = 1
    var lineWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            if pts.count > 1 {
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                    Path { p in
                        p.move(to: pts[0])
                        pts.dropFirst().forEach { p.addLine(to: $0) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let top = max(maxValue, values.max() ?? 0, 0.0001)
        let step = size.width / CGFloat(values.count - 1)
        return values.enumerated().map { i, v in
            CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(min(1, max(0, v / top))) * (size.height - 1))
        }
    }
}

/// Horizontal/vertical capsule meter.
struct WMeter: View {
    var value: Double
    var color: Color
    var vertical = false

    var body: some View {
        GeometryReader { geo in
            let v = CGFloat(min(1, max(0, value)))
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(color)
                    .frame(width: vertical ? nil : max(geo.size.height, geo.size.width * v),
                           height: vertical ? max(geo.size.width, geo.size.height * v) : nil)
                    .opacity(v > 0.001 ? 1 : 0)
            }
        }
    }
}

/// Symbol + caption for empty/permission states inside a tile.
struct WTileMessage: View {
    let m: WM
    let symbol: String
    var text: String? = nil
    var color: Color = .secondary

    var body: some View {
        let showText = text != nil && (!m.isSmall || m.short >= 60)
        m.axis(spacing: m.pad * 0.6) {
            Image(systemName: symbol)
                .font(.system(size: m.short * (showText && m.isSmall ? 0.3 : 0.38), weight: .semibold))
                .foregroundStyle(color)
            if showText, let text {
                Text(text)
                    .font(m.font(m.isSmall ? 0.13 : 0.18, .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(m.horizontal && !m.isSmall ? .leading : .center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Buttons

struct WPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Round icon button used in tiles and popovers.
struct WCircleButton: View {
    let symbol: String
    var size: CGFloat = 30
    var tint: Color? = nil
    var filled = false
    var help: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(filled ? Color.white : (tint ?? .primary))
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? AnyShapeStyle(tint ?? .accentColor) : AnyShapeStyle(Color.primary.opacity(0.08))))
        }
        .buttonStyle(WPressStyle())
        .help(help ?? "")
    }
}

/// Capsule text button for popovers.
struct WPillButton: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .accentColor
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : tint)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Capsule().fill(prominent ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.14))))
        }
        .buttonStyle(WPressStyle())
    }
}

// MARK: - Expanded popover chrome

enum WExpandedSize {
    static let size = CGSize(width: 300, height: 360)
}

/// Standard layout for a widget's click-to-expand popover: header + content, 300×360.
struct WPopover<Content: View, Accessory: View>: View {
    let title: String
    var symbol: String
    var color: Color = .accentColor
    var subtitle: String? = nil
    var scroll = false
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, symbol: String, color: Color = .accentColor, subtitle: String? = nil, scroll: Bool = false,
         @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.subtitle = subtitle
        self.scroll = scroll
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.gradient))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                accessory()
            }
            if scroll {
                ScrollView { content().frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollIndicators(.never)
            } else {
                content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(14)
        .frame(width: WExpandedSize.size.width, height: WExpandedSize.size.height, alignment: .top)
    }
}

extension WPopover where Accessory == EmptyView {
    init(_ title: String, symbol: String, color: Color = .accentColor, subtitle: String? = nil, scroll: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title, symbol: symbol, color: color, subtitle: subtitle, scroll: scroll, accessory: { EmptyView() }, content: content)
    }
}

/// Row card used inside popovers.
struct WRowCard: View {
    var radius: CGFloat = 10
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.06))
    }
}

/// Empty / permission state for popovers.
struct WPopoverMessage: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var buttonTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
            if let message {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let buttonTitle, let action { WPillButton(title: buttonTitle, prominent: true, action: action).padding(.top, 4) }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 10)
    }
}

// MARK: - Key focus for text entry in popovers

/// Hatch panels are non-activating and don't take key focus by default; popovers that contain
/// text fields embed this so typing works (the panel becomes key without activating Hatch).
struct WKeyFocusEnabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { KeyView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class KeyView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if let panel = window as? HatchPanel { panel.acceptsKey = true }
            DispatchQueue.main.async { [weak window] in
                guard let window, window.canBecomeKey, !window.isKeyWindow else { return }
                window.makeKey()
            }
        }
    }
}

// MARK: - Scroll wheel capture without blocking clicks

/// Calls `onScroll(deltaY)` for scroll-wheel events over the modified view. Doesn't intercept clicks.
struct WScrollCatcher: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onScroll = onScroll
        return v
    }

    func updateNSView(_ nsView: CatcherView, context: Context) { nsView.onScroll = onScroll }

    static func dismantleNSView(_ nsView: CatcherView, coordinator: ()) { nsView.removeMonitor() }

    final class CatcherView: NSView {
        var onScroll: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let p = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return event }
                var dy = event.scrollingDeltaY
                if event.isDirectionInvertedFromDevice { dy = -dy }
                if !event.hasPreciseScrollingDeltas { dy *= 6 }
                if abs(dy) > 0.01 { self.onScroll?(dy) }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct WScrollModifier: ViewModifier {
    let action: (CGFloat) -> Void
    @Environment(\.wPreview) private var preview

    func body(content: Content) -> some View {
        if preview { content } else { content.overlay(WScrollCatcher(onScroll: action)) }
    }
}

extension View {
    /// Scroll-wheel handler (not installed in gallery previews).
    func wOnScroll(_ action: @escaping (CGFloat) -> Void) -> some View {
        modifier(WScrollModifier(action: action))
    }
}

// MARK: - Shared sampler lifecycle

/// Base for shared data sources: runs only while at least one widget using it is on screen.
@MainActor
class WSampler: ObservableObject {
    /// Samplers that read personal data (files, the playing track) or go online. The widget
    /// gallery's previews never start these, so browsing it can't trigger a folder or
    /// Automation prompt or a network request.
    var touchesPrivateData: Bool { false }

    private(set) var users = 0
    var isActive: Bool { users > 0 }

    func retain() {
        users += 1
        if users == 1 { begin() }
    }

    func release() {
        guard users > 0 else { return }
        users -= 1
        if users == 0 { end() }
    }

    /// Stop everything regardless of users (module stop).
    func shutdown() {
        if users > 0 { users = 0; end() }
    }

    func begin() {}
    func end() {}
}

/// A sampler that polls on a timer while active.
@MainActor
class WPollingSampler: WSampler {
    private var timer: AnyCancellable?
    var interval: TimeInterval { 2 }

    override func begin() {
        poll()
        restartTimer()
    }

    override func end() {
        timer = nil
    }

    func restartTimer() {
        guard isActive else { return }
        timer = Timer.publish(every: max(0.25, interval), tolerance: interval * 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.poll() }
    }

    func poll() {}
}

private struct WSubscribeModifier: ViewModifier {
    let samplers: [WSampler]
    @Environment(\.wPreview) private var preview
    @State private var subscribed: [WSampler] = []

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard subscribed.isEmpty else { return }
                subscribed = preview ? samplers.filter { !$0.touchesPrivateData } : samplers
                subscribed.forEach { $0.retain() }
            }
            .onDisappear {
                subscribed.forEach { $0.release() }
                subscribed = []
            }
    }
}

extension View {
    /// Keeps the samplers running while this view is on screen.
    func wSubscribe(_ samplers: WSampler...) -> some View {
        modifier(WSubscribeModifier(samplers: samplers))
    }
}

// MARK: - Misc helpers

enum WSystem {
    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    /// True when running from a proper .app bundle (needed for UNUserNotificationCenter).
    static var isBundled: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }
}

extension Color {
    /// Traffic-light style colour for a 0…1 load value.
    static func wLoad(_ v: Double) -> Color {
        v < 0.6 ? .green : (v < 0.85 ? .orange : .red)
    }
}
