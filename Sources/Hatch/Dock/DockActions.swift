import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What a drop at the current drag location would do.
enum DockDropAction: Equatable {
    /// Pin / move into the dock at an index of `DockViewModel.dropOrder`.
    case insert(Int)
    case openWith(Int)
    case moveToFolder(Int)
    case trash(Int)
    case tray(Int)
    case addToGroup(Int)
    /// An internal item dropped onto the Trash: remove it from the dock.
    case removeItem(Int)

    var targetEntry: Int? {
        switch self {
        case .insert: return nil
        case .openWith(let i), .moveToFolder(let i), .trash(let i), .tray(let i), .addToGroup(let i), .removeItem(let i): return i
        }
    }
}

// MARK: - Clicks

extension DockWindowController {
    var profileID: UUID? { model.profileID }

    func click(entryIndex i: Int, modifiers: NSEvent.ModifierFlags) {
        guard i < model.entries.count else { return }
        let entry = model.entries[i]
        let anchor = entryScreenRect(i)
        switch entry.kind {
        case .profileButton:
            toggleControlCenter(anchor: anchor)
        case .running:
            if let app = entry.app { activate(app, entry: entry, modifiers: modifiers) }
        case .sectionSeparator, .widgets:
            break
        case .item:
            guard let item = entry.item else { return }
            DockPopover.shared.close()
            switch item.kind {
            case .app:
                if let app = entry.app {
                    activate(app, entry: entry, modifiers: modifiers)
                } else if let url = entry.appURL ?? item.appRef?.url {
                    if modifiers.contains(.command) { NSWorkspace.shared.activateFileViewerSelecting([url]); return }
                    Services.previews?.hideImmediately()
                    model.startBounce(entryID: entry.id, app: nil)
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                        if let error { Log.dock.error("Launch failed: \(error.localizedDescription)") }
                    }
                } else {
                    NSSound.beep()
                }
            case .folder:
                guard let url = item.fileURL else { return }
                if modifiers.contains(.command) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else if let previews = Services.previews {
                    previews.showFolder(url, anchor: anchor, edge: edge)
                } else {
                    NSWorkspace.shared.open(url)
                }
            case .file:
                guard let url = item.fileURL else { return }
                if modifiers.contains(.command) { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
            case .link:
                if let url = item.linkURL { NSWorkspace.shared.open(url) }
            case .group:
                Services.previews?.hideImmediately()
                showGroup(item, anchor: anchor)
            case .tray:
                Services.previews?.hideImmediately()
                showTray(item, anchor: anchor)
            case .trash:
                DockFileActions.openTrash()
            case .separator, .spacer, .flexibleSpacer:
                break
            }
        }
    }

    private func activate(_ app: NSRunningApplication, entry: DockEntry, modifiers: NSEvent.ModifierFlags) {
        DockPopover.shared.close()
        if modifiers.contains(.command), let url = app.bundleURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        Services.previews?.hideImmediately()
        if modifiers.contains(.option) && !modifiers.contains(.command) {
            // ⌥-click: switch to the app and hide the others, like the system Dock.
            WindowManager.shared.activate(app)
            for other in WindowManager.regularApps() where other.processIdentifier != app.processIdentifier { other.hide() }
            return
        }
        if app.isActive && !app.isHidden {
            switch model.settings.frontmostClick {
            case .minimize: WindowManager.shared.minimizeAll(of: app); return
            case .hide: app.hide(); return
            case .nothing: break
            }
        }
        if !app.isFinishedLaunching { model.startBounce(entryID: entry.id, app: app) }
        WindowManager.shared.activate(app)
    }

    // MARK: Popovers

    private func toggleControlCenter(anchor: CGRect) {
        if DockPopover.shared.ownerID == "control-center" { DockPopover.shared.close(); return }
        Services.previews?.hideImmediately()
        DockPopover.shared.show(id: "control-center", anchor: anchor, edge: edge, acceptsKey: true) {
            DockControlCenterView(profileID: model.profileID, screenID: screenID)
        }
    }

    func showGroup(_ item: DockItem, anchor: CGRect) {
        let id = "group-\(item.id)"
        if DockPopover.shared.ownerID == id { DockPopover.shared.close(); return }
        let pid = model.profileID
        DockPopover.shared.show(id: id, anchor: anchor, edge: edge) {
            DockGroupPopoverView(itemID: item.id, profileID: pid)
        }
    }

    func showTray(_ item: DockItem, anchor: CGRect) {
        let id = "tray-\(item.id)"
        if DockPopover.shared.ownerID == id { DockPopover.shared.close(); return }
        let pid = model.profileID
        DockPopover.shared.show(id: id, anchor: anchor, edge: edge) {
            DockTrayPopoverView(itemID: item.id, profileID: pid)
        }
    }

    func openWidget(entry: DockEntry, instance: DockWidgetInstance) {
        let id = "widget-\(instance.id)"
        if DockPopover.shared.ownerID == id { DockPopover.shared.close(); return }
        guard let i = model.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        guard let descriptor = WidgetRegistry.descriptor(instance.widgetID), let expanded = descriptor.makeExpanded else { return }
        Services.previews?.hideImmediately()
        let ctx = WidgetContext(instanceID: instance.id, size: CGSize(width: 320, height: 260), isVertical: false,
                                widgetSize: instance.size)
        DockPopover.shared.show(id: id, anchor: entryScreenRect(i), edge: edge, acceptsKey: true) {
            VStack(alignment: .leading, spacing: 10) {
                DockPopoverHeader(title: descriptor.name, symbol: descriptor.symbol)
                expanded(ctx).frame(minWidth: 220, minHeight: 100)
            }
        }
    }
}

// MARK: - Drag & drop

extension DockWindowController {
    func beginInternalDrag(entryID: String) {
        model.draggingEntryID = entryID
        Services.previews?.hideImmediately()
        DockPopover.shared.close()
        model.requestTick()
    }

    /// True if releasing an internal drag here removes the item (outside every dock).
    func internalDragWouldRemove(at screenPoint: CGPoint) -> Bool {
        guard let id = model.draggingEntryID, let entry = model.entries.first(where: { $0.id == id }),
              case .item = entry.kind else { return false }
        return !dock.isInsideAnyDock(screenPoint)
    }

    func endInternalDrag(at screenPoint: CGPoint, operation: NSDragOperation) {
        defer {
            model.draggingEntryID = nil
            model.dropGap = nil
            model.dropTargetEntry = nil
            model.requestTick()
        }
        guard operation.isEmpty, internalDragWouldRemove(at: screenPoint),
              let id = model.draggingEntryID, let entry = model.entries.first(where: { $0.id == id }),
              let item = entry.item, let pid = model.profileID else { return }
        DockProfileManager.shared.remove(item.id, from: pid)
        DockPoof.show(at: screenPoint, size: model.iconSize)
    }

    private func droppedFileURLs(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private func droppedWebURLs(_ info: NSDraggingInfo) -> [URL] {
        let all = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        return all.filter { !$0.isFileURL && ($0.scheme == "http" || $0.scheme == "https" || $0.scheme != nil) }
    }

    /// Whether `p` is in the central part of entry `i` (drop *onto* it rather than next to it).
    private func isCentral(_ p: CGPoint, _ i: Int) -> Bool {
        guard i < model.frame.rects.count else { return false }
        let r = model.frame.rects[i]
        let main = model.mainCoordinate(p)
        let a = model.isVertical ? r.minY : r.minX, len = model.isVertical ? r.height : r.width
        return main >= a + len * 0.18 && main <= a + len * 0.82
    }

    private func action(for info: NSDraggingInfo, at p: CGPoint) -> DockDropAction? {
        let pb = info.draggingPasteboard
        let hovered = model.entryIndex(at: p)
        if let id = pb.string(forType: .hatchDockEntry) {
            guard model.draggingEntryID == id, let dragged = model.entries.first(where: { $0.id == id }) else { return nil }
            if let h = hovered, h < model.entries.count, model.entries[h].id != id, isCentral(p, h) {
                let target = model.entries[h]
                if target.itemKind == .trash, case .item = dragged.kind { return .removeItem(h) }
                if target.itemKind == .group, dragged.isApp, dragged.appURL != nil { return .addToGroup(h) }
            }
            return .insert(model.insertionIndex(at: p))
        }
        let files = droppedFileURLs(info)
        if !files.isEmpty {
            if let h = hovered, h < model.entries.count, isCentral(p, h) {
                let target = model.entries[h]
                if target.isApp && target.item?.kind != .group { return .openWith(h) }
                switch target.itemKind {
                case .folder: return .moveToFolder(h)
                case .trash: return .trash(h)
                case .tray: return .tray(h)
                case .group where files.allSatisfy({ $0.pathExtension == "app" }): return .addToGroup(h)
                default: break
                }
            }
            return .insert(model.insertionIndex(at: p))
        }
        if !droppedWebURLs(info).isEmpty { return .insert(model.insertionIndex(at: p)) }
        return nil
    }

    func dragUpdated(_ info: NSDraggingInfo, at p: CGPoint) -> NSDragOperation {
        guard model.interactiveRect.insetBy(dx: -8, dy: -8).contains(p) || model.dropGap != nil,
              let action = action(for: info, at: p) else {
            dragExited()
            return []
        }
        pendingDrop = action
        if case .insert(let k) = action { model.dropGap = k } else { model.dropGap = nil }
        model.dropTargetEntry = action.targetEntry
        model.requestTick()
        Services.previews?.hideImmediately()
        let isInternal = info.draggingPasteboard.string(forType: .hatchDockEntry) != nil
        switch action {
        case .insert: return isInternal ? .move : .copy
        case .openWith: return .generic
        case .moveToFolder: return NSEvent.modifierFlags.contains(.option) ? .copy : .move
        case .trash, .removeItem: return .delete
        case .tray, .addToGroup: return isInternal ? .move : .copy
        }
    }

    func dragExited() {
        pendingDrop = nil
        if model.dropGap != nil || model.dropTargetEntry != nil {
            model.dropGap = nil
            model.dropTargetEntry = nil
            model.requestTick()
        }
    }

    func performDrop(_ info: NSDraggingInfo, at p: CGPoint) -> Bool {
        defer { dragExited() }
        guard let action = action(for: info, at: p), let pid = model.profileID else { return false }
        let manager = DockProfileManager.shared
        let internalID = info.draggingPasteboard.string(forType: .hatchDockEntry)
        let dragged = internalID.flatMap { id in model.entries.first { $0.id == id } }
        let files = droppedFileURLs(info)

        switch action {
        case .insert(let k):
            let location = model.location(forInsertion: k)
            if let dragged {
                if let item = dragged.item {
                    manager.move(item.id, to: location, in: pid)
                } else if let url = dragged.appURL {
                    manager.insert(.app(url), at: location, in: pid)
                }
            } else if !files.isEmpty {
                for (n, url) in files.enumerated() {
                    manager.insert(.fileOrFolder(url), at: DockLocation(section: location.section, index: location.index + n), in: pid)
                }
            } else {
                for (n, url) in droppedWebURLs(info).enumerated() {
                    manager.insert(.link(url), at: DockLocation(section: location.section, index: location.index + n), in: pid)
                }
            }
            return true
        case .openWith(let i):
            guard let appURL = model.entries[i].appURL ?? model.entries[i].app?.bundleURL else { return false }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open(files, withApplicationAt: appURL, configuration: config) { _, error in
                if let error { Log.dock.error("Open with failed: \(error.localizedDescription)") }
            }
            model.startBounce(entryID: model.entries[i].id, app: model.entries[i].app)
            return true
        case .moveToFolder(let i):
            guard let folder = model.entries[i].item?.fileURL else { return false }
            DockFileActions.transfer(files, to: folder, copy: NSEvent.modifierFlags.contains(.option))
            return true
        case .trash:
            NSWorkspace.shared.recycle(files) { _, error in
                if let error { Log.dock.error("Trash failed: \(error.localizedDescription)") }
            }
            return true
        case .tray(let i):
            guard let itemID = model.entries[i].item?.id else { return false }
            manager.updateItem(itemID, in: pid) { item in
                var list = item.files ?? []
                for url in files where !list.contains(where: { $0.path == url.standardizedFileURL.path }) {
                    list.append(DockFileRef(url: url))
                }
                item.files = list
            }
            return true
        case .addToGroup(let i):
            guard let groupID = model.entries[i].item?.id else { return false }
            let urls: [URL] = dragged.flatMap { $0.appURL.map { [$0] } } ?? files
            manager.updateItem(groupID, in: pid) { item in
                var apps = item.apps ?? []
                for url in urls {
                    let ref = DockAppRef(url: url)
                    if !apps.contains(where: { $0.path == ref.path }) { apps.append(ref) }
                }
                item.apps = apps
            }
            if let dragged, let item = dragged.item { manager.remove(item.id, from: pid) }
            return true
        case .removeItem:
            guard let item = dragged?.item else { return false }
            manager.remove(item.id, from: pid)
            DockPoof.show(at: NSEvent.mouseLocation, size: model.iconSize)
            return true
        }
    }
}

// MARK: - File helpers

@MainActor
enum DockFileActions {
    static var trashURL: URL {
        FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
    }

    static func openTrash() { NSWorkspace.shared.open(trashURL) }

    /// Best-effort: the Trash may not be readable without Full Disk Access.
    static func trashHasItems() -> Bool {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: trashURL.path) else { return false }
        return items.contains { $0 != ".DS_Store" && $0 != ".localized" }
    }

    static func emptyTrashWithConfirmation() {
        let alert = NSAlert()
        alert.messageText = "Are you sure you want to permanently erase the items in the Trash?"
        alert.informativeText = "You can't undo this action."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runAboveHUD() == .alertFirstButtonReturn else { return }
        DockScript.run("tell application \"Finder\" to empty trash")
    }

    /// Moves (or copies) files into a folder, never overwriting: conflicts get " 2", " 3"…
    static func transfer(_ urls: [URL], to folder: URL, copy: Bool) {
        let fm = FileManager.default
        for url in urls {
            var dest = folder.appendingPathComponent(url.lastPathComponent)
            if dest.standardizedFileURL == url.standardizedFileURL { continue }
            var n = 2
            let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
            while fm.fileExists(atPath: dest.path) {
                dest = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            let sameVolume = (try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject)
                == (try? folder.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject)
            do {
                if copy || !sameVolume { try fm.copyItem(at: url, to: dest) } else { try fm.moveItem(at: url, to: dest) }
            } catch {
                Log.dock.error("File transfer failed: \(error.localizedDescription)")
                NSSound.beep()
            }
        }
    }
}

/// Runs AppleScript off the main thread via osascript (Restart, Shut Down, Empty Trash, Login Items).
enum DockScript {
    static func run(_ source: String, completion: (@Sendable (Bool) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", source]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            var ok = false
            do {
                try p.run()
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            } catch {}
            if let completion { DispatchQueue.main.async { completion(ok) } }
        }
    }

    /// Escapes a string for use inside an AppleScript string literal.
    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

// MARK: - Group & tray popovers

struct DockGroupPopoverView: View {
    let itemID: UUID
    let profileID: UUID?
    @ObservedObject private var store = DockStores.profiles
    @Environment(\.dockPopoverClose) private var close

    private var item: DockItem? { DockProfileManager.shared.profile(profileID)?.item(itemID) }

    var body: some View {
        let apps = item?.apps ?? []
        let running = WindowManager.regularApps()
        VStack(alignment: .leading, spacing: 12) {
            DockPopoverHeader(title: item?.displayTitle ?? "Group", symbol: item?.symbol ?? "square.grid.2x2")
            if apps.isEmpty {
                Text("Drag apps onto this group to add them.")
                    .font(.callout).foregroundStyle(.secondary).frame(width: 240)
            } else {
                let columns = Array(repeating: GridItem(.fixed(76), spacing: 8), count: min(4, max(1, apps.count)))
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(apps, id: \.self) { ref in
                        let app = ref.runningApp(in: running)
                        Button {
                            close()
                            if let app { WindowManager.shared.activate(app) } else if let url = ref.url {
                                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                            }
                        } label: {
                            VStack(spacing: 4) {
                                Image(nsImage: DockIcons.app(ref, running: app)).resizable().interpolation(.high)
                                    .frame(width: 52, height: 52)
                                Text(ref.name).font(.caption).lineLimit(1).truncationMode(.middle)
                                Circle().fill(Color.primary.opacity(app != nil ? 0.7 : 0)).frame(width: 4, height: 4)
                            }
                            .frame(width: 76)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DockTileButtonStyle())
                        .contextMenu {
                            Button("Remove from Group") { removeApp(ref) }
                            if let url = ref.url { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                        }
                    }
                }
            }
        }
    }

    private func removeApp(_ ref: DockAppRef) {
        guard let pid = profileID else { return }
        DockProfileManager.shared.updateItem(itemID, in: pid) { $0.apps?.removeAll { $0 == ref } }
    }
}

struct DockTrayPopoverView: View {
    let itemID: UUID
    let profileID: UUID?
    @ObservedObject private var store = DockStores.profiles
    @State private var targeted = false

    private var item: DockItem? { DockProfileManager.shared.profile(profileID)?.item(itemID) }

    var body: some View {
        let files = item?.files ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                DockPopoverHeader(title: item?.displayTitle ?? "File Tray", symbol: "tray.full")
                if !files.isEmpty {
                    Button("Clear") { update { $0.files = [] } }.buttonStyle(.borderless)
                }
            }
            if files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("Drop files on the tray to keep them handy.\nDrag them out again when you need them.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(width: 280, height: 110)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 8), count: columns(files.count)), spacing: 10) {
                        ForEach(files) { ref in DockTrayFileTile(ref: ref, remove: { remove(ref) }) }
                    }
                    .padding(2)
                }
                .frame(width: CGFloat(columns(files.count)) * 92 + 8,
                       height: min(CGFloat((files.count + columns(files.count) - 1) / columns(files.count)) * 100 + 4, 320))
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: targeted ? 2 : 0))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { add(url) } }
                }
            }
            return true
        }
    }

    private func columns(_ count: Int) -> Int { min(4, max(2, count)) }

    private func update(_ change: (inout DockItem) -> Void) {
        guard let pid = profileID else { return }
        DockProfileManager.shared.updateItem(itemID, in: pid, change)
    }

    private func add(_ url: URL) {
        update { item in
            var list = item.files ?? []
            if !list.contains(where: { $0.path == url.standardizedFileURL.path }) { list.append(DockFileRef(url: url)) }
            item.files = list
        }
    }

    private func remove(_ ref: DockFileRef) { update { $0.files?.removeAll { $0.path == ref.path } } }
}

private struct DockTrayFileTile: View {
    let ref: DockFileRef
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        let url = ref.resolved()
        VStack(spacing: 4) {
            Image(nsImage: DockIcons.file(url?.path ?? ref.path)).resizable().interpolation(.high)
                .frame(width: 50, height: 50)
                .opacity(url == nil ? 0.4 : 1)
            Text(FileManager.default.displayName(atPath: url?.path ?? ref.path))
                .font(.caption).lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
                .frame(height: 30, alignment: .top)
        }
        .frame(width: 84)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical).font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .help("Remove from tray")
            }
        }
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if let url { NSWorkspace.shared.open(url) } }
        .onDrag { url.map { NSItemProvider(contentsOf: $0) ?? NSItemProvider() } ?? NSItemProvider() }
        .contextMenu {
            if let url {
                Button("Open") { NSWorkspace.shared.open(url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("Remove from Tray", action: remove)
        }
        .help(url?.path ?? "\(ref.path) (missing)")
    }
}

struct DockTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}
