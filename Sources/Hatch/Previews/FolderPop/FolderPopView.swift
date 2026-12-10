import AppKit
import SwiftUI

/// Folder Pop: browse a Dock folder in place.
struct FolderPopView: View {
    @ObservedObject var model: FolderPopModel

    private typealias M = FolderPopMetrics

    var body: some View {
        VStack(spacing: M.gap) {
            FolderPopHeader(model: model)
                .frame(height: M.headerHeight)
            FolderPopToolbar(model: model)
                .frame(height: M.toolbarHeight)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(M.padding)
    }

    @ViewBuilder private var content: some View {
        if let message = model.errorMessage {
            FolderPopMessage(symbol: "lock.fill", title: "Can’t open this folder", detail: message)
        } else if model.items.isEmpty {
            if model.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FolderPopMessage(symbol: "folder", title: "This folder is empty",
                                 detail: model.prefs.showHidden ? nil : "Hidden files aren’t shown.")
            }
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                if model.prefs.viewMode == .grid { grid } else { list }
            }
            .id(model.currentURL)
        }
    }

    private var list: some View {
        LazyVStack(spacing: M.rowSpacing) {
            ForEach(model.items) { item in
                FolderPopRow(item: item, model: model)
                    .frame(height: M.rowHeight)
            }
            if model.hasMore { moreButton.frame(height: M.rowHeight) }
        }
        .padding(.vertical, 4)
    }

    private var grid: some View {
        let cols = M.gridColumns(width: model.panelSize.width)
        return VStack(spacing: M.gridSpacing) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: M.gridSpacing), count: cols),
                      spacing: M.gridSpacing) {
                ForEach(model.items) { item in
                    FolderPopGridCell(item: item, model: model)
                        .frame(height: M.gridCellHeight)
                }
            }
            if model.hasMore { moreButton.frame(height: M.rowHeight) }
        }
        .padding(.vertical, 4)
    }

    private var moreButton: some View {
        Button {
            model.showMore()
        } label: {
            Text("Show \(model.totalCount - model.items.count) More…")
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct FolderPopHeader: View {
    @ObservedObject var model: FolderPopModel

    var body: some View {
        HStack(spacing: 10) {
            if !model.stack.isEmpty {
                Button(action: model.goBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Back")
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Image(nsImage: FolderPopThumbnails.shared.icon(for: model.currentURL))
                .resizable().interpolation(.high)
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.stack.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    breadcrumb
                }
            }
            Spacer(minLength: 6)
            Button(action: model.openInFinder) {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Open in Finder")
        }
        .animation(Appearance.current.animation(), value: model.stack)
    }

    private var subtitle: String {
        let n = model.totalCount
        return n == 1 ? "Folder · 1 item" : "Folder · \(n) items"
    }

    private var breadcrumb: some View {
        let names = [model.rootURL] + model.stack
        return HStack(spacing: 3) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, url in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                }
                let isLast = index == names.count - 1
                Button(FileManager.default.displayName(atPath: url.path)) { model.goTo(level: index - 1) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: isLast ? .semibold : .regular))
                    .foregroundStyle(isLast ? .primary : .secondary)
                    .lineLimit(1)
                    .disabled(isLast)
            }
        }
        .truncationMode(.head)
    }
}

private struct FolderPopToolbar: View {
    @ObservedObject var model: FolderPopModel

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("Sort By", selection: $model.prefs.sort) {
                    ForEach(FolderPopSort.allCases) { sort in
                        Label(sort.displayName, systemImage: sort.symbol).tag(sort)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.prefs.sort.symbol).font(.system(size: 12))
                    Text(model.prefs.sort.displayName).font(.system(size: 12.5, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.leading, 8)

            Spacer(minLength: 4)

            toolButton(model.prefs.ascending ? "arrow.up" : "arrow.down",
                       help: model.prefs.ascending ? "Ascending" : "Descending", active: false) {
                model.prefs.ascending.toggle()
            }
            toolButton(model.prefs.viewMode == .list ? FolderPopViewMode.grid.symbol : FolderPopViewMode.list.symbol,
                       help: model.prefs.viewMode == .list ? "Show as Grid" : "Show as List", active: false) {
                model.prefs.viewMode = model.prefs.viewMode == .list ? .grid : .list
            }
            toolButton(model.prefs.showHidden ? "eye" : "eye.slash",
                       help: model.prefs.showHidden ? "Hide Hidden Files" : "Show Hidden Files", active: model.prefs.showHidden) {
                model.prefs.showHidden.toggle()
            }
        }
        .padding(4)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func toolButton(_ symbol: String, help: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 34, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(active ? 0.12 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Icon that upgrades to a QuickLook thumbnail when one is available.
private struct FolderPopIcon: View {
    let item: FolderPopItem
    let size: CGFloat
    @State private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? FolderPopThumbnails.shared.icon(for: item.url))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .task(id: item.url) {
                guard !item.isFolder else { return }
                if let cached = FolderPopThumbnails.shared.cachedThumbnail(for: item.url, size: size, modified: item.modified) {
                    thumbnail = cached
                    return
                }
                let image = await FolderPopThumbnails.shared.thumbnail(for: item.url, size: size, modified: item.modified)
                if !Task.isCancelled, let image { thumbnail = image }
            }
    }
}

private struct FolderPopRow: View {
    let item: FolderPopItem
    @ObservedObject var model: FolderPopModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            FolderPopIcon(item: item, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.isFolder && PreviewStores.folderPop.value.navigateIntoFolders {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardBackground(selected: false, hovered: hovering, cornerRadius: 12))
        .opacity(item.isHidden ? 0.6 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.open(item) }
        .onDrag { FolderPopDrag.provider(for: item.url) }
        .contextMenu { FolderPopContextMenu(item: item, model: model) }
        .help(item.name)
    }

    private var detail: String {
        var parts = [item.kind]
        if let date = item.modified { parts.append(FolderPopFormat.relative(date)) }
        if let size = item.size, !item.isFolder, model.prefs.sort == .size { parts.append(FolderPopFormat.size(size)) }
        return parts.joined(separator: " · ")
    }
}

private struct FolderPopGridCell: View {
    let item: FolderPopItem
    @ObservedObject var model: FolderPopModel
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            FolderPopIcon(item: item, size: 48)
            Text(item.name)
                .font(.system(size: 11, weight: .medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hovering ? 0.1 : 0)))
        .opacity(item.isHidden ? 0.6 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.open(item) }
        .onDrag { FolderPopDrag.provider(for: item.url) }
        .contextMenu { FolderPopContextMenu(item: item, model: model) }
        .help(item.name)
    }
}

private struct FolderPopContextMenu: View {
    let item: FolderPopItem
    let model: FolderPopModel

    var body: some View {
        Button(item.isFolder ? "Open in Finder" : "Open") {
            if item.isFolder {
                NSWorkspace.shared.open(item.url)
                model.onDismiss?()
            } else {
                model.open(item)
            }
        }
        if item.isFolder {
            Button("Show Contents Here") { model.navigate(to: item.url) }
        }
        Button("Show in Finder") { model.reveal(item) }
        Divider()
        Button("Copy") { model.copyPath(item) }
        Divider()
        Button("Move to Trash") { model.moveToTrash(item) }
    }
}

private struct FolderPopMessage: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 13, weight: .semibold))
            if let detail {
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum FolderPopDrag {
    static func provider(for url: URL) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.lastPathComponent
        return provider
    }
}

enum FolderPopFormat {
    nonisolated(unsafe) private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static func relative(_ date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 60 { return "Just now" }
        return relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
