import AppKit
import QuickLookThumbnailing

/// Icons and QuickLook thumbnails for Folder Pop, cached in memory.
@MainActor
final class FolderPopThumbnails {
    static let shared = FolderPopThumbnails()

    private let icons = NSCache<NSURL, NSImage>()
    private let thumbnails = NSCache<NSString, NSImage>()
    /// Files QuickLook couldn't render; don't ask again this session.
    private var failed = Set<String>()

    private init() {
        icons.countLimit = 600
        thumbnails.countLimit = 400
    }

    func icon(for url: URL) -> NSImage {
        if let cached = icons.object(forKey: url as NSURL) { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        icons.setObject(image, forKey: url as NSURL)
        return image
    }

    private func key(_ url: URL, _ size: CGFloat, _ modified: Date?) -> String {
        "\(url.path)|\(Int(size))|\(modified?.timeIntervalSince1970 ?? 0)"
    }

    func cachedThumbnail(for url: URL, size: CGFloat, modified: Date?) -> NSImage? {
        thumbnails.object(forKey: key(url, size, modified) as NSString)
    }

    /// A QuickLook thumbnail (falls back to nil, in which case the icon stays).
    func thumbnail(for url: URL, size: CGFloat, modified: Date?) async -> NSImage? {
        let k = key(url, size, modified)
        if let cached = thumbnails.object(forKey: k as NSString) { return cached }
        if failed.contains(k) { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale,
                                                   representationTypes: [.thumbnail, .icon])
        do {
            let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            let image = rep.nsImage
            thumbnails.setObject(image, forKey: k as NSString)
            return image
        } catch {
            failed.insert(k)
            return nil
        }
    }
}
