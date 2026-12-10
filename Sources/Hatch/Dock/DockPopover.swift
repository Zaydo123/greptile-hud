import AppKit
import SwiftUI

/// A single floating popover panel anchored to a dock item (app groups, File Tray, widget
/// expanded views, Search Menus, Control Center). Closes on Esc, on clicks outside, or when
/// another popover opens.
@MainActor
final class DockPopover {
    static let shared = DockPopover()

    private var panel: HatchPanel?
    private var monitors: [Any] = []
    /// Identifies what the popover shows (so clicking the same icon again toggles it).
    private(set) var ownerID: String?
    private var onClose: (() -> Void)?
    private var anchor: CGRect = .zero
    private var edge: ScreenEdge = .bottom

    var isVisible: Bool { panel?.isVisible == true }

    private init() {}

    /// Shows `content` next to `anchor` (Cocoa screen coordinates) on the side away from `edge`.
    func show<V: View>(id: String, anchor: CGRect, edge: ScreenEdge, acceptsKey: Bool = false,
                       onClose: (() -> Void)? = nil, @ViewBuilder content: () -> V) {
        close()
        let panel = HatchPanel(level: .popUpMenu, acceptsKey: acceptsKey)
        panel.onKeyDown = { [weak self] event in
            if event.keyCode == 53 { self?.close(); return true }  // Esc
            return false
        }
        let root = content()
            .padding(14)
            .background(HatchBackground())
            .padding(20)  // room for the shadow
            .environment(\.dockPopoverClose, { [weak self] in self?.close() })
        let hosting = DockPopoverHostingView(rootView: AnyView(root.preferredColorScheme(Appearance.current.theme.colorScheme)))
        hosting.onSizeChange = { [weak self] in self?.resizeToFit() }
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        let size = hosting.fittingSize
        hosting.frame = CGRect(origin: .zero, size: size)
        panel.contentView = hosting
        let screen = NSScreen.containing(cocoaPoint: anchor.center) ?? NSScreen.main
        let frame = PanelPlacement.frame(size: size, anchor: anchor, edge: edge, gap: -12, screen: screen)
        panel.present(frame: frame)
        if acceptsKey { panel.makeKey() }
        self.panel = panel
        self.anchor = anchor
        self.edge = edge
        self.ownerID = id
        self.onClose = onClose

        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                // Clicks on the dock itself are handled by the dock (it may toggle us).
                if event.window !== panel && event.window?.identifier != .hatchDockPanel { self.close() }
            }
            return event
        } as Any)
    }

    /// Re-measures the content after it changed size (e.g. search results).
    private func resizeToFit() {
        guard let panel, let hosting = panel.contentView else { return }
        let size = hosting.fittingSize
        guard size != panel.frame.size, size.width > 0, size.height > 0 else { return }
        let screen = NSScreen.containing(cocoaPoint: anchor.center) ?? NSScreen.main
        panel.setFrame(PanelPlacement.frame(size: size, anchor: anchor, edge: edge, gap: -12, screen: screen), display: true)
    }

    func close() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        panel?.dismiss()
        panel = nil
        ownerID = nil
        let cb = onClose
        onClose = nil
        cb?()
    }

    func contains(screenPoint p: CGPoint) -> Bool { panel.map { $0.isVisible && $0.frame.contains(p) } ?? false }
}

/// Reports content size changes so the popover panel can grow / shrink with its content.
private final class DockPopoverHostingView: NSHostingView<AnyView> {
    var onSizeChange: (() -> Void)?
    private var pending = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.onSizeChange?()
        }
    }
}

private struct DockPopoverCloseKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    /// Closes the dock popover hosting this view.
    var dockPopoverClose: () -> Void {
        get { self[DockPopoverCloseKey.self] }
        set { self[DockPopoverCloseKey.self] = newValue }
    }
}

/// Small header used at the top of dock popovers.
struct DockPopoverHeader: View {
    let title: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(title).font(.headline)
            Spacer(minLength: 0)
        }
    }
}
