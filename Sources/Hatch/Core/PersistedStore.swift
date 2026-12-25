import Combine
import Foundation

/// Where everything Hatch stores lives. Nothing leaves this directory unless the user exports it.
enum AppPaths {
    /// The folder, without creating it (for read-only probes while Hatch is off).
    static let supportURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Kept apart from a standalone Hatch.app's own folder so the two never share state.
        return base.appendingPathComponent("GreptileHUD/Hatch", isDirectory: true)
    }()

    static let support: URL = {
        try? FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
        return supportURL
    }()

    static func file(_ name: String) -> URL { support.appendingPathComponent(name) }

    static func directory(_ name: String) -> URL {
        let dir = support.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// A Codable value persisted as `~/Library/Application Support/GreptileHUD/Hatch/<name>.json`.
///
/// Every feature module owns one or more stores for its own settings struct, so modules never
/// edit a shared settings type. Missing keys fall back to the struct's defaults (see
/// `ConfigCoding`), so adding options never breaks existing user files.
///
///     struct PreviewSettings: Codable, Equatable { var width: Double = 280 }
///     let previews = PersistedStore(name: "previews", default: PreviewSettings())
///     Slider(value: $previews.value.width, in: 100...600)   // in SwiftUI, via @ObservedObject
@MainActor
final class PersistedStore<Value: Codable & Equatable>: ObservableObject {
    let name: String
    let defaultValue: Value
    @Published var value: Value {
        didSet { if value != oldValue { scheduleSave(); changes.send(value) } }
    }
    /// Fires *after* `value` changed (unlike `$value`, which fires before the property is set).
    let changes = PassthroughSubject<Value, Never>()

    private var saveWork: DispatchWorkItem?
    private var url: URL { AppPaths.file("\(name).json") }

    init(name: String, default defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
        let url = AppPaths.file("\(name).json")
        if let data = try? Data(contentsOf: url) {
            value = ConfigCoding.decode(data, defaults: defaultValue)
        } else {
            value = defaultValue
        }
        StoreRegistry.register(name: name, export: { [unowned self] in try? ConfigCoding.encode(self.value, defaults: self.defaultValue) },
                               import: { [unowned self] data in self.value = ConfigCoding.decode(data, defaults: self.defaultValue) },
                               reset: { [unowned self] in self.value = self.defaultValue })
    }

    func reset() { value = defaultValue }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        guard let data = try? ConfigCoding.encode(value, defaults: defaultValue) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Lets Settings › General export/import/reset every store as a single JSON bundle.
@MainActor
enum StoreRegistry {
    struct Entry {
        let export: () -> Data?
        let `import`: (Data) -> Void
        let reset: () -> Void
    }

    private(set) static var entries: [String: Entry] = [:]

    static func register(name: String, export: @escaping () -> Data?, import: @escaping (Data) -> Void, reset: @escaping () -> Void) {
        entries[name] = Entry(export: export, import: `import`, reset: reset)
    }

    static func exportAll() -> Data? {
        var bundle: [String: Any] = ["format": "hatch-settings", "version": 1]
        var stores: [String: Any] = [:]
        for (name, entry) in entries {
            if let data = entry.export(), let obj = try? JSONSerialization.jsonObject(with: data) { stores[name] = obj }
        }
        bundle["stores"] = stores
        return try? JSONSerialization.data(withJSONObject: bundle, options: [.prettyPrinted, .sortedKeys])
    }

    static func importAll(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["format"] as? String == "hatch-settings",
              let stores = obj["stores"] as? [String: Any] else { return false }
        for (name, value) in stores {
            guard let entry = entries[name], let d = try? JSONSerialization.data(withJSONObject: value) else { continue }
            entry.import(d)
        }
        return true
    }

    static func resetAll() { entries.values.forEach { $0.reset() } }
}
