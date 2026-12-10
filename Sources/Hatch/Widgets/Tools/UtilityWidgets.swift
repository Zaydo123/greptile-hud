import AppKit
import Combine
import IOKit.pwr_mgt
import SwiftUI

@MainActor
enum WToolWidgets {
    static func register() {
        wRegister("tools.clipboard", "Clipboard History", WCat.focus, symbol: "list.clipboard.fill",
                  summary: "Recently copied text, links and images. Off until you turn it on; kept in memory only.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WClipboardTile(ctx: $0) }, expanded: { _ in WClipboardExpanded() })
        wRegister("tools.recentfiles", "Recent Files", WCat.focus, symbol: "clock.arrow.circlepath",
                  summary: "Files you opened recently. Click to open, drag to use elsewhere.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WRecentFilesTile(ctx: $0) }, expanded: { _ in WRecentFilesExpanded() })
        wRegister("tools.screenshots", "Screenshots", WCat.focus, symbol: "camera.viewfinder",
                  summary: "Your latest screenshots, ready to drag into any app.",
                  sizes: [.small, .wide, .large], defaultSize: .wide,
                  view: { WScreenshotsTile(ctx: $0) }, expanded: { _ in WScreenshotsExpanded() })
        wRegister("tools.colorpicker", "Color Picker", WCat.focus, symbol: "eyedropper.halffull",
                  summary: "Pick any colour on screen; click a swatch to copy its hex code.",
                  sizes: [.small, .wide, .large],
                  view: { WColorTile(ctx: $0) }, expanded: { _ in WColorExpanded() })
        wRegister("tools.calculator", "Calculator", WCat.focus, symbol: "plus.forwardslash.minus",
                  summary: "Quick maths with a full keypad. Type or click; click the result to copy it.",
                  sizes: [.small, .wide], view: { WCalcTile(ctx: $0) }, expanded: { _ in WCalcExpanded() })
        wRegister("tools.caffeinate", "Caffeinate", WCat.focus, symbol: "cup.and.saucer.fill",
                  summary: "Keep your Mac awake. Click to toggle; right-click for timed options.",
                  sizes: [.small, .wide], view: { WCaffeinateTile(ctx: $0) })
        wRegister("tools.darkmode", "Dark Mode", WCat.focus, symbol: "circle.lefthalf.filled",
                  summary: "Switch macOS between light and dark appearance.",
                  sizes: [.small, .wide], permission: "Automation", view: { WDarkModeTile(ctx: $0) })
    }
}

// MARK: - Color picker

@MainActor
enum WColors {
    static let store = PersistedStore<[String]>(name: "widgets-colors", default: [])
    private static var sampler: NSColorSampler?

    static func pick() {
        let s = NSColorSampler()
        sampler = s
        s.show { color in
            Task { @MainActor in
                WColors.sampler = nil
                guard let color, let srgb = color.usingColorSpace(.sRGB) else { return }
                let hex = String(format: "#%02X%02X%02X", Int((srgb.redComponent * 255).rounded()),
                                 Int((srgb.greenComponent * 255).rounded()), Int((srgb.blueComponent * 255).rounded()))
                var list = store.value.filter { $0 != hex }
                list.insert(hex, at: 0)
                store.value = Array(list.prefix(24))
                WSystem.copy(hex)
            }
        }
    }

    static func rgb(_ hex: String) -> (Int, Int, Int) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return (Int((v >> 16) & 0xFF), Int((v >> 8) & 0xFF), Int(v & 0xFF))
    }

    static func rgbString(_ hex: String) -> String {
        let (r, g, b) = rgb(hex)
        return "rgb(\(r), \(g), \(b))"
    }

    static func hslString(_ hex: String) -> String {
        let (r8, g8, b8) = rgb(hex)
        let r = Double(r8) / 255, g = Double(g8) / 255, b = Double(b8) / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        var h = 0.0, s = 0.0
        if mx != mn {
            let d = mx - mn
            s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
            switch mx {
            case r: h = (g - b) / d + (g < b ? 6 : 0)
            case g: h = (b - r) / d + 2
            default: h = (r - g) / d + 4
            }
            h /= 6
        }
        return "hsl(\(Int((h * 360).rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    /// Black or white, whichever reads better on the colour.
    static func contrast(_ hex: String) -> Color {
        let (r, g, b) = rgb(hex)
        return (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) > 150 ? .black : .white
    }
}

struct WColorTile: View {
    let ctx: WidgetContext
    @ObservedObject private var store = WColors.store
    @Environment(\.wPreview) private var preview
    @State private var copied: String?

    var body: some View {
        let m = WM(ctx)
        let colors = store.value.isEmpty && preview ? ["#FF6B6B", "#4ECDC4", "#FFD93D", "#6C5CE7"] : store.value
        WTile(ctx, padding: m.short * 0.1) {
            if m.isSmall {
                ZStack {
                    Circle().fill(colors.first.flatMap { Color(hex: $0) } ?? Color.primary.opacity(0.08))
                    Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    Image(systemName: "eyedropper.halffull").font(m.font(0.26))
                        .foregroundStyle(colors.first.map(WColors.contrast) ?? .primary)
                }
                .padding(m.short * 0.04)
            } else {
                m.axis(spacing: m.short * 0.07) {
                    Button { WColors.pick() } label: {
                        Image(systemName: "eyedropper.halffull").font(m.font(0.24)).foregroundStyle(.white)
                            .frame(width: m.short * 0.52, height: m.short * 0.52)
                            .background(Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)))
                    }
                    .buttonStyle(WPressStyle())
                    .help("Pick a colour from the screen")
                    ForEach(colors.prefix(m.isLarge ? 6 : 2), id: \.self) { hex in
                        Button {
                            WSystem.copy(hex)
                            copied = hex
                        } label: {
                            RoundedRectangle(cornerRadius: m.short * 0.12, style: .continuous)
                                .fill(Color(hex: hex) ?? .clear)
                                .overlay(RoundedRectangle(cornerRadius: m.short * 0.12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                                .overlay {
                                    Text(copied == hex ? "Copied" : hex.dropFirst())
                                        .font(.system(size: max(7, m.short * 0.11), weight: .semibold, design: .monospaced))
                                        .foregroundStyle(WColors.contrast(hex))
                                        .lineLimit(1).minimumScaleFactor(0.5)
                                        .padding(2)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .buttonStyle(WPressStyle())
                        .help("Copy \(hex)")
                    }
                    if colors.isEmpty {
                        Text("Pick a colour").font(m.font(0.14, .medium)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

struct WColorExpanded: View {
    @ObservedObject private var store = WColors.store
    @State private var copied: String?

    var body: some View {
        WPopover("Color Picker", symbol: "eyedropper.halffull", color: .purple, accessory: {
            if !store.value.isEmpty { WPillButton(title: "Clear", tint: .secondary) { store.value = [] } }
        }) {
            VStack(spacing: 12) {
                if let hex = store.value.first {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: hex) ?? .clear)
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.15)))
                            .frame(width: 74, height: 74)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach([hex, WColors.rgbString(hex), WColors.hslString(hex)], id: \.self) { s in
                                Button { WSystem.copy(s); copied = s } label: {
                                    HStack {
                                        Text(s).font(.system(size: 11.5, design: .monospaced))
                                        Spacer()
                                        Image(systemName: copied == s ? "checkmark" : "doc.on.doc").font(.system(size: 10))
                                            .foregroundStyle(copied == s ? .green : .secondary)
                                    }
                                    .padding(.horizontal, 7).padding(.vertical, 4)
                                    .background(WRowCard(radius: 6))
                                }
                                .buttonStyle(WPressStyle())
                            }
                        }
                    }
                }
                WPillButton(title: "Pick Color", symbol: "eyedropper", tint: .purple, prominent: true) { WColors.pick() }
                if store.value.isEmpty {
                    WPopoverMessage(symbol: "paintpalette", title: "No colours yet",
                                    message: "Pick a colour anywhere on screen. Its hex code is copied automatically.")
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                        ForEach(store.value, id: \.self) { hex in
                            Button { WSystem.copy(hex); copied = hex } label: {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(hex: hex) ?? .clear)
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                                    .overlay { if copied == hex { Image(systemName: "checkmark").foregroundStyle(WColors.contrast(hex)) } }
                                    .frame(height: 34)
                            }
                            .buttonStyle(WPressStyle())
                            .help(hex)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - Calculator

@MainActor
final class WCalcModel: ObservableObject {
    static let shared = WCalcModel()
    @Published var expression = ""
    @Published private(set) var lastResult: String?
    @Published private(set) var history: [(String, String)] = []
    @Published private(set) var error = false

    var preview: String? {
        guard !expression.isEmpty, let v = WidgetExpression.evaluate(expression) else { return nil }
        return WidgetExpression.format(v)
    }

    func press(_ key: String) {
        error = false
        switch key {
        case "C": expression = ""
        case "⌫": if !expression.isEmpty { expression.removeLast() }
        case "=": evaluate()
        case "±":
            if expression.hasPrefix("−(") && expression.hasSuffix(")") {
                expression = String(expression.dropFirst(2).dropLast())
            } else if !expression.isEmpty {
                expression = "−(" + expression + ")"
            }
        default:
            // Start a new calculation from the last result when an operator is pressed.
            if expression.isEmpty, let last = lastResult, ["+", "−", "×", "÷", "^", "%"].contains(key) { expression = last }
            expression += key
        }
    }

    func evaluate() {
        guard !expression.isEmpty else { return }
        do {
            let v = try WidgetExpression.evaluateThrowing(expression)
            let r = WidgetExpression.format(v)
            history.insert((expression, r), at: 0)
            if history.count > 8 { history.removeLast() }
            lastResult = r
            expression = ""
        } catch {
            self.error = true
        }
    }

    /// Keyboard input from the popover.
    func handle(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers == "c" { WSystem.copy(preview ?? lastResult ?? ""); return true }
            if event.charactersIgnoringModifiers == "v", let s = NSPasteboard.general.string(forType: .string) {
                expression += s.trimmingCharacters(in: .whitespacesAndNewlines)
                return true
            }
            return false
        }
        switch event.keyCode {
        case 51: press("⌫"); return true
        case 36, 76: press("="); return true
        case 53: press("C"); return true
        default: break
        }
        guard let chars = event.characters, !chars.isEmpty else { return false }
        let map: [Character: String] = ["*": "×", "/": "÷", "-": "−", "x": "×"]
        var handled = false
        for c in chars {
            if let mapped = map[c] { press(mapped); handled = true }
            else if "0123456789.+()^%".contains(c) { press(String(c)); handled = true }
            else if c == "=" { press("="); handled = true }
        }
        return handled
    }
}

/// Receives key presses for its own window while on screen.
struct WKeyCatcher: NSViewRepresentable {
    let onKey: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let v = KeyView()
        v.onKey = onKey
        return v
    }

    func updateNSView(_ nsView: KeyView, context: Context) { nsView.onKey = onKey }

    static func dismantleNSView(_ nsView: KeyView, coordinator: ()) { nsView.removeMonitor() }

    final class KeyView: NSView {
        var onKey: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                if event.window?.firstResponder is NSTextView { return event }
                return self.onKey?(event) == true ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct WCalcTile: View {
    let ctx: WidgetContext
    @ObservedObject private var calc = WCalcModel.shared

    var body: some View {
        let m = WM(ctx)
        WTile(ctx, padding: m.short * 0.1) {
            if m.isSmall {
                VStack(spacing: m.short * 0.03) {
                    Image(systemName: "plus.forwardslash.minus").font(m.font(0.26)).foregroundStyle(.orange)
                    if let r = calc.lastResult {
                        Text(r).font(m.font(0.15, .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                    }
                }
            } else {
                VStack(alignment: m.horizontal ? .trailing : .center, spacing: 1) {
                    Text(calc.history.first?.0 ?? "Calculator").font(m.font(0.13, .medium)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                    Text(calc.lastResult ?? "0").font(m.font(0.3, .semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: m.horizontal ? .trailing : .center)
            }
        }
    }
}

struct WCalcExpanded: View {
    @ObservedObject private var calc = WCalcModel.shared

    private let rows: [[String]] = [
        ["C", "(", ")", "÷"],
        ["7", "8", "9", "×"],
        ["4", "5", "6", "−"],
        ["1", "2", "3", "+"],
        ["±", "0", ".", "="],
    ]

    var body: some View {
        WPopover("Calculator", symbol: "plus.forwardslash.minus", color: .orange, accessory: {
            HStack(spacing: 4) {
                WCircleButton(symbol: "delete.left", size: 24, help: "Delete") { calc.press("⌫") }
                Menu {
                    ForEach(["^", "%", "√", "π"], id: \.self) { k in Button(k) { calc.press(k) } }
                    if !calc.history.isEmpty {
                        Divider()
                        ForEach(Array(calc.history.enumerated()), id: \.offset) { _, h in
                            Button("\(h.0) = \(h.1)") { calc.expression += h.1 }
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }) {
            VStack(spacing: 8) {
                Button {
                    WSystem.copy(calc.preview ?? calc.lastResult ?? "0")
                } label: {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(calc.expression.isEmpty ? (calc.history.first.map { $0.0 + " =" } ?? " ") : calc.expression)
                            .font(.system(size: 13, design: .rounded)).foregroundStyle(calc.error ? .red : .secondary)
                            .lineLimit(1).truncationMode(.head)
                        Text(calc.error ? "Error" : (calc.preview ?? (calc.expression.isEmpty ? (calc.lastResult ?? "0") : " ")))
                            .font(.system(size: 30, weight: .medium, design: .rounded)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.4)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(WRowCard())
                }
                .buttonStyle(WPressStyle())
                .help("Click to copy the result")
                VStack(spacing: 6) {
                    ForEach(rows, id: \.self) { row in
                        HStack(spacing: 6) {
                            ForEach(row, id: \.self) { key in keyButton(key) }
                        }
                    }
                }
            }
        }
        .background(WKeyFocusEnabler())
        .background(WKeyCatcher { calc.handle($0) })
    }

    private func keyButton(_ key: String) -> some View {
        let isOp = ["÷", "×", "−", "+", "="].contains(key)
        let isFn = ["C", "(", ")", "±"].contains(key)
        return Button { calc.press(key) } label: {
            Text(key)
                .font(.system(size: 19, weight: isOp ? .semibold : .medium, design: .rounded))
                .foregroundStyle(isOp ? Color.white : Color.primary)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOp ? AnyShapeStyle(Color.orange.gradient) : AnyShapeStyle(Color.primary.opacity(isFn ? 0.13 : 0.07))))
        }
        .buttonStyle(WPressStyle())
    }
}

// MARK: - Caffeinate

@MainActor
final class WCaffeinate: ObservableObject {
    static let shared = WCaffeinate()
    @Published private(set) var active = false
    @Published private(set) var until: Date?
    @Published var keepDisplayOn = true
    private var assertion: IOPMAssertionID = 0
    private var timer: Timer?

    func toggle() { active ? stop() : start(minutes: nil) }

    func start(minutes: Double?) {
        stop()
        let type = (keepDisplayOn ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
        var id: IOPMAssertionID = 0
        let ok = IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             "Hatch Caffeinate widget" as CFString, &id)
        guard ok == kIOReturnSuccess else { return }
        assertion = id
        active = true
        if let minutes {
            until = Date().addingTimeInterval(minutes * 60)
            timer = Timer.scheduledTimer(withTimeInterval: minutes * 60, repeats: false) { _ in
                MainActor.assumeIsolated { WCaffeinate.shared.stop() }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
        active = false
        until = nil
    }
}

struct WCaffeinateTile: View {
    let ctx: WidgetContext
    @ObservedObject private var caf = WCaffeinate.shared

    var body: some View {
        let m = WM(ctx)
        TimelineView(.periodic(from: .now, by: 30)) { tl in
            Button { caf.toggle() } label: {
                WTile(ctx, tint: caf.active ? .brown : nil, padding: m.short * 0.1) {
                    m.axis(spacing: m.pad) {
                        Image(systemName: caf.active ? "cup.and.saucer.fill" : "cup.and.saucer")
                            .font(m.font(m.isSmall ? 0.36 : 0.3))
                            .foregroundStyle(caf.active ? Color.orange : Color.secondary)
                            .compatBounce(value: caf.active)
                        if !m.isSmall {
                            VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                                Text(caf.active ? "Awake" : "Off").font(m.font(0.19, .bold))
                                    .foregroundStyle(caf.active ? Color.orange : Color.primary)
                                Text(caf.until.map { WidgetFormat.compactDuration($0.timeIntervalSince(tl.date)) + " left" }
                                     ?? (caf.active ? "Until turned off" : "Sleep as usual"))
                                    .font(m.font(0.12, .medium)).foregroundStyle(.secondary)
                            }
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                        }
                    }
                }
            }
            .buttonStyle(WPressStyle())
            .help(caf.active ? "Keeping your Mac awake — click to stop" : "Keep your Mac awake")
            .contextMenu {
                Button("Indefinitely") { caf.start(minutes: nil) }
                Button("15 minutes") { caf.start(minutes: 15) }
                Button("30 minutes") { caf.start(minutes: 30) }
                Button("1 hour") { caf.start(minutes: 60) }
                Button("2 hours") { caf.start(minutes: 120) }
                Button("4 hours") { caf.start(minutes: 240) }
                Divider()
                Toggle("Keep display on", isOn: $caf.keepDisplayOn)
                if caf.active { Button("Turn Off") { caf.stop() } }
            }
        }
    }
}

// MARK: - Dark mode

@MainActor
final class WDarkMode: ObservableObject {
    static let shared = WDarkMode()
    @Published private(set) var isDark = WDarkMode.read()
    @Published private(set) var failed = false
    private var observer: NSObjectProtocol?

    private init() {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                // The preference is written just before the notification; read it a beat later.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    MainActor.assumeIsolated { WDarkMode.shared.isDark = WDarkMode.read() }
                }
            }
        }
    }

    static func read() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let v = CFPreferencesCopyValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication,
                                       kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
        return v?.lowercased() == "dark"
    }

    func toggle() {
        let target = !isDark
        isDark = target
        Task.detached(priority: .userInitiated) {
            let r = WAppleScript.run("tell application \"System Events\" to tell appearance preferences to set dark mode to \(target)")
            var ok = true
            if case .failure = r { ok = false }
            let succeeded = ok
            await MainActor.run {
                WDarkMode.shared.failed = !succeeded
                WDarkMode.shared.isDark = WDarkMode.read()
            }
        }
    }
}

struct WDarkModeTile: View {
    let ctx: WidgetContext
    @ObservedObject private var dm = WDarkMode.shared

    var body: some View {
        let m = WM(ctx)
        Button { dm.toggle() } label: {
            WTile(ctx, tint: dm.isDark ? .indigo : .yellow, padding: m.short * 0.1) {
                m.axis(spacing: m.pad) {
                    Image(systemName: dm.isDark ? "moon.stars.fill" : "sun.max.fill")
                        .font(m.font(m.isSmall ? 0.38 : 0.3))
                        .foregroundStyle(dm.isDark ? Color.indigo : Color.orange)
                        .compatSymbolReplace()
                    if !m.isSmall {
                        VStack(alignment: m.horizontal ? .leading : .center, spacing: 1) {
                            Text(dm.isDark ? "Dark" : "Light").font(m.font(0.19, .bold))
                            Text(dm.failed ? "Allow Automation" : "Appearance").font(m.font(0.12, .medium))
                                .foregroundStyle(dm.failed ? Color.orange : Color.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, alignment: m.horizontal ? .leading : .center)
                    }
                }
            }
        }
        .buttonStyle(WPressStyle())
        .help(dm.failed ? "Hatch needs Automation access to System Events (System Settings › Privacy & Security › Automation)."
                        : "Switch to \(dm.isDark ? "Light" : "Dark") Mode")
    }
}
