import AppKit
import QuartzCore
import SwiftUI

extension NSUserInterfaceItemIdentifier {
    static let hatchDockPanel = NSUserInterfaceItemIdentifier("org.hatchapp.dock-panel")
}

extension NSPasteboard.PasteboardType {
    /// Internal drag of a dock entry (value: entry ID).
    static let hatchDockEntry = NSPasteboard.PasteboardType("org.hatchapp.dock-entry")
}

/// Hosting view that takes the first click even while Hatch isn't active.
final class DockHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Content view of a dock panel: hosts the SwiftUI drawing, drives the display link, and handles
/// mouse input and drag & drop itself (hit-testing against the model's layout), except over
/// widgets, which receive events directly so their controls work.
final class DockContainerView: NSView, NSDraggingSource {
    weak var controller: DockWindowController?
    let model: DockViewModel
    private let hosting: DockHostingView
    private var link: FrameTicker?
    private var downIndex: Int?
    private var downPoint: CGPoint = .zero
    private var dragStarted = false

    init(model: DockViewModel) {
        self.model = model
        hosting = DockHostingView(rootView: AnyView(DockRootView(model: model)))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        addSubview(hosting)
        registerForDraggedTypes([.fileURL, .URL, .hatchDockEntry])
        model.requestTick = { [weak self] in self?.resumeTicking() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        hosting.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if let i = model.entryIndex(at: local), model.entries[i].isWidgets {
            return hosting.hitTest(local) ?? self
        }
        return self
    }

    // MARK: Display link

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = FrameTicker(view: self) { [weak self] now in self?.step(now: now) ?? false }
    }

    func resumeTicking() { link?.isPaused = false }

    func stopTicking() {
        link?.invalidate()
        link = nil
    }

    /// Returns whether another frame is needed.
    private func step(now: CFTimeInterval) -> Bool {
        MainActor.assumeIsolated {
            let more = model.tick(now: now)
            controller?.didTick()
            return more
        }
    }

    // MARK: Mouse

    private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            if event.modifierFlags.contains(.control) {
                controller?.showMenu(at: location(event), event: event, in: self)
                return
            }
            downPoint = location(event)
            downIndex = model.entryIndex(at: downPoint)
            dragStarted = false
            model.pressedEntry = downIndex.flatMap { model.entries[$0].isWidgets ? nil : $0 }
            resumeTicking()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        MainActor.assumeIsolated {
            guard !dragStarted, let i = downIndex, i < model.entries.count, model.entries[i].isDraggable else { return }
            let p = location(event)
            guard hypot(p.x - downPoint.x, p.y - downPoint.y) > 5 else { return }
            dragStarted = true
            model.pressedEntry = nil
            beginDrag(entryIndex: i, event: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        MainActor.assumeIsolated {
            model.pressedEntry = nil
            resumeTicking()
            defer { downIndex = nil }
            guard !dragStarted, let i = downIndex else { return }
            if model.entryIndex(at: location(event)) == i {
                controller?.click(entryIndex: i, modifiers: event.modifierFlags)
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            controller?.showMenu(at: location(event), event: event, in: self)
        }
    }

    // MARK: Drag source

    private func beginDrag(entryIndex i: Int, event: NSEvent) {
        let entry = model.entries[i]
        let item = NSPasteboardItem()
        item.setString(entry.id, forType: .hatchDockEntry)
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        let rect = i < model.frame.rects.count ? model.frame.rects[i] : CGRect(origin: downPoint, size: CGSize(width: 48, height: 48))
        let image = DockIcons.image(for: entry) ?? dragImage(for: entry, size: rect.size)
        dragItem.setDraggingFrame(rect, contents: image)
        controller?.beginInternalDrag(entryID: entry.id)
        let session = beginDraggingSession(with: [dragItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    /// Snapshot for entries without an image icon (links, groups, trays).
    private func dragImage(for entry: DockEntry, size: CGSize) -> NSImage {
        let renderer = ImageRenderer(content: DockEntryView(entry: entry, size: size, model: model, isDropTarget: false, isPressed: false))
        renderer.scale = window?.backingScaleFactor ?? 2
        return renderer.nsImage ?? NSImage(size: size)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        MainActor.assumeIsolated {
            let removing = controller?.internalDragWouldRemove(at: screenPoint) ?? false
            session.animatesToStartingPositionsOnCancelOrFail = !removing
            (removing ? NSCursor.disappearingItem : NSCursor.arrow).set()
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated {
            NSCursor.arrow.set()
            controller?.endInternalDrag(at: screenPoint, operation: operation)
        }
    }

    // MARK: Drag destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { controller?.dragUpdated(sender, at: convert(sender.draggingLocation, from: nil)) ?? [] }
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { controller?.dragUpdated(sender, at: convert(sender.draggingLocation, from: nil)) ?? [] }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        MainActor.assumeIsolated { controller?.dragExited() }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        MainActor.assumeIsolated { controller?.performDrop(sender, at: convert(sender.draggingLocation, from: nil)) ?? false }
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        MainActor.assumeIsolated { controller?.dragExited() }
    }
}

/// One dock on one display: owns the panel, positions it, handles auto-hide and click-through.
@MainActor
final class DockWindowController {
    let screenID: String
    private(set) var screen: NSScreen
    let model: DockViewModel
    let panel: HatchPanel
    let container: DockContainerView
    unowned let dock: DockController
    private(set) var edge: ScreenEdge = .bottom

    // Auto-hide
    var overlapped = false
    var fullScreenActive = false
    private var revealWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var lastPointer: CGPoint = .zero
    private var hoverWork: DispatchWorkItem?

    // Drag state
    var pendingDrop: DockDropAction?

    init(screen: NSScreen, dock: DockController) {
        self.screen = screen
        self.screenID = screen.stableID
        self.dock = dock
        model = DockViewModel(screenID: screen.stableID)
        panel = HatchPanel(level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow))))
        panel.identifier = .hatchDockPanel
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        container = DockContainerView(model: model)
        container.controller = self
        panel.contentView = container
        model.onHoverChange = { [weak self] i in self?.hoverChanged(i) }
        model.onWidgetTap = { [weak self] entry, instance in self?.openWidget(entry: entry, instance: instance) }
    }

    func close() {
        hoverWork?.cancel(); revealWork?.cancel(); hideWork?.cancel()
        container.stopTicking()
        panel.dismiss()
    }

    // MARK: Geometry

    func update(screen: NSScreen, settings: DockSettings) {
        self.screen = screen
        let cfg = settings.displays[screenID]
        edge = cfg?.edge ?? settings.edge
        let vertical = edge.isVertical
        let cross = DockViewModel.crossSize(settings, vertical: vertical)
        let f = screen.frame
        // Keep docks below the menu bar.
        let top = min(f.maxY, screen.visibleFrame.maxY)
        let frame: CGRect
        switch edge {
        case .bottom: frame = CGRect(x: f.minX, y: f.minY, width: f.width, height: cross)
        case .top: frame = CGRect(x: f.minX, y: top - cross, width: f.width, height: cross)
        case .left: frame = CGRect(x: f.minX, y: f.minY, width: cross, height: top - f.minY)
        case .right: frame = CGRect(x: f.maxX - cross, y: f.minY, width: cross, height: top - f.minY)
        }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        container.frame = CGRect(origin: .zero, size: frame.size)
        model.configure(settings: settings, edge: edge, viewSize: frame.size)
        if !panel.isVisible { panel.orderFrontRegardless() }
        applyAutoHide(animated: false)
    }

    /// Converts a rect in container (flipped view) coordinates to Cocoa screen coordinates.
    func screenRect(_ r: CGRect) -> CGRect {
        let inWindow = container.convert(r, to: nil)
        return panel.convertToScreen(inWindow)
    }

    func viewPoint(fromScreen p: CGPoint) -> CGPoint {
        container.convert(panel.convertPoint(fromScreen: p), from: nil)
    }

    func entryScreenRect(_ i: Int) -> CGRect {
        guard i < model.frame.rects.count, !model.frame.rects[i].isNull else { return .zero }
        return screenRect(model.frame.rects[i])
    }

    var backgroundScreenRect: CGRect { screenRect(model.frame.background) }

    // MARK: Pointer tracking

    func pointerMoved(_ p: CGPoint) {
        lastPointer = p
        let local = viewPoint(fromScreen: p)
        let interactive = panel.isVisible && model.interactiveRect.contains(local)
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }
        let wasInside = model.pointerInside
        model.pointer = local
        model.pointerInside = interactive
        if interactive || wasInside { model.requestTick() }
        if wasInside && !interactive {
            hoverWork?.cancel()
        }
        updateAutoHide(pointer: p, inside: interactive)
    }

    // MARK: Auto-hide

    var shouldAutoHide: Bool {
        let s = model.settings
        switch s.autoHide {
        case .always: return true
        case .whenOverlapped: if overlapped { return true }
        case .off: break
        }
        return s.hideInFullScreen && fullScreenActive
    }

    private var isBusy: Bool {
        DockPopover.shared.isVisible || model.menuOpen || model.draggingEntryID != nil || model.dropGap != nil
            || (Services.previews?.containsMouse ?? false)
    }

    func applyAutoHide(animated: Bool) {
        if !shouldAutoHide {
            revealWork?.cancel(); hideWork?.cancel()
            setHidden(false)
        } else if !model.pointerInside && !isBusy {
            scheduleHide(after: animated ? 0.35 : 0)
        }
    }

    private func setHidden(_ hidden: Bool) {
        let target: Double = hidden ? 1 : 0
        guard model.hideTarget != target else { return }
        model.hideTarget = target
        if hidden { panel.ignoresMouseEvents = true }
        model.requestTick()
    }

    private func scheduleHide(after delay: Double) {
        guard hideWork == nil, model.hideTarget == 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            if self.shouldAutoHide && !self.model.pointerInside && !self.isBusy { self.setHidden(true) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func updateAutoHide(pointer p: CGPoint, inside: Bool) {
        guard shouldAutoHide else { return }
        if model.hideTarget == 1 {
            if pointerAtEdge(p) {
                guard revealWork == nil else { return }
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.revealWork = nil
                    if self.pointerAtEdge(NSEvent.mouseLocation) { self.setHidden(false) }
                }
                revealWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + model.settings.revealDelay, execute: work)
            } else {
                revealWork?.cancel(); revealWork = nil
            }
        } else {
            if inside || isBusy {
                hideWork?.cancel(); hideWork = nil
            } else {
                scheduleHide(after: 0.45)
            }
        }
    }

    private func pointerAtEdge(_ p: CGPoint) -> Bool {
        let f = screen.frame
        guard f.insetBy(dx: -1, dy: -1).contains(p) else { return false }
        let bg = backgroundScreenRect
        let margin: CGFloat = 40
        switch edge {
        case .bottom: return p.y <= f.minY + 2 && p.x >= bg.minX - margin && p.x <= bg.maxX + margin
        case .top: return p.y >= f.maxY - 2 && p.x >= bg.minX - margin && p.x <= bg.maxX + margin
        case .left: return p.x <= f.minX + 2 && p.y >= bg.minY - margin && p.y <= bg.maxY + margin
        case .right: return p.x >= f.maxX - 2 && p.y >= bg.minY - margin && p.y <= bg.maxY + margin
        }
    }

    /// Called after every animation frame.
    func didTick() {
        if model.frame.hideProgress > 0.5 && !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
    }

    // MARK: Hover → previews

    private func hoverChanged(_ i: Int?) {
        hoverWork?.cancel()
        hoverWork = nil
        guard let previews = Services.previews else { return }
        guard let i, i < model.entries.count, !DockPopover.shared.isVisible, model.draggingEntryID == nil else {
            previews.requestHide()
            return
        }
        let entry = model.entries[i]
        let s = model.settings
        let action: (() -> Void)?
        if let app = entry.app, s.hoverPreviews, entry.item?.kind != .group {
            action = { [weak self] in
                guard let self, let idx = self.model.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                previews.showWindows(for: app, anchor: self.entryScreenRect(idx), edge: self.edge)
            }
        } else if entry.itemKind == .folder, s.hoverFolders, let url = entry.item?.fileURL {
            action = { [weak self] in
                guard let self, let idx = self.model.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                previews.showFolder(url, anchor: self.entryScreenRect(idx), edge: self.edge)
            }
        } else {
            action = nil
        }
        guard let action else { previews.requestHide(); return }
        if previews.isVisible {
            action()
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.frame.hovered == i else { return }
                action()
            }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        }
    }
}
