import Foundation

/// An item parsed from the macOS Dock preferences (com.apple.dock.plist), used to import
/// the system Dock into a Hatch profile.
public struct ImportedDockItem: Equatable, Sendable {
    public enum Kind: String, Sendable { case app, folder, file, url, spacer, smallSpacer, flexSpacer }
    public var kind: Kind
    public var label: String
    public var url: URL?
    public var bundleIdentifier: String?

    public init(kind: Kind, label: String, url: URL?, bundleIdentifier: String?) {
        self.kind = kind; self.label = label; self.url = url; self.bundleIdentifier = bundleIdentifier
    }
}

public enum DockPlist {
    /// Parses `persistent-apps` and `persistent-others` from a com.apple.dock preferences dictionary.
    public static func parse(_ prefs: [String: Any]) -> (apps: [ImportedDockItem], others: [ImportedDockItem]) {
        func items(_ key: String) -> [ImportedDockItem] {
            guard let arr = prefs[key] as? [[String: Any]] else { return [] }
            return arr.compactMap(parseTile)
        }
        return (items("persistent-apps"), items("persistent-others"))
    }

    static func parseTile(_ tile: [String: Any]) -> ImportedDockItem? {
        let tileType = tile["tile-type"] as? String ?? ""
        switch tileType {
        case "spacer-tile": return ImportedDockItem(kind: .spacer, label: "", url: nil, bundleIdentifier: nil)
        case "small-spacer-tile": return ImportedDockItem(kind: .smallSpacer, label: "", url: nil, bundleIdentifier: nil)
        case "flex-spacer-tile": return ImportedDockItem(kind: .flexSpacer, label: "", url: nil, bundleIdentifier: nil)
        default: break
        }
        guard let data = tile["tile-data"] as? [String: Any] else { return nil }
        let label = data["file-label"] as? String ?? data["label"] as? String ?? ""
        let bundleID = data["bundle-identifier"] as? String
        var url: URL?
        if let fileData = data["file-data"] as? [String: Any], let s = fileData["_CFURLString"] as? String {
            url = URL(string: s) ?? URL(fileURLWithPath: s)
        } else if let s = data["url"] as? [String: Any], let str = s["_CFURLString"] as? String {
            url = URL(string: str)
        }
        let kind: ImportedDockItem.Kind
        switch tileType {
        case "file-tile":
            kind = (url?.pathExtension == "app" || bundleID != nil) ? .app : .file
        case "directory-tile": kind = .folder
        case "url-tile": kind = .url
        default:
            kind = bundleID != nil ? .app : .file
        }
        return ImportedDockItem(kind: kind, label: label, url: url, bundleIdentifier: bundleID)
    }
}
