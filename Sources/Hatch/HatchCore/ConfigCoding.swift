import Foundation

/// Decoding that is forward/backward compatible: keys missing from saved JSON fall back
/// to the defaults, unknown keys are ignored. Works by deep-merging the saved JSON over
/// the JSON-encoded defaults before decoding.
public enum ConfigCoding {
    public static func decode<T: Codable>(_ data: Data, defaults: T) -> T {
        let encoder = JSONEncoder()
        guard let defaultData = try? encoder.encode(defaults),
              let base = try? JSONSerialization.jsonObject(with: defaultData),
              let saved = try? JSONSerialization.jsonObject(with: data)
        else { return defaults }
        let merged = deepMerge(base, saved)
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged, options: [.fragmentsAllowed]),
              let value = try? JSONDecoder().decode(T.self, from: mergedData)
        else {
            // Merge produced something undecodable (e.g. a type change); try saved alone, then defaults.
            return (try? JSONDecoder().decode(T.self, from: data)) ?? defaults
        }
        return value
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    /// Encodes `value`, writing explicit `null` for keys that `defaults` has but `value` omits
    /// (Swift omits nil optionals). Without this, clearing an optional whose default is
    /// non-nil (e.g. a default shortcut) would be undone by the defaults merge on next load.
    public static func encode<T: Encodable>(_ value: T, defaults: T) throws -> Data {
        let plain = JSONEncoder()
        guard let v = try JSONSerialization.jsonObject(with: plain.encode(value)) as? [String: Any],
              let d = try JSONSerialization.jsonObject(with: plain.encode(defaults)) as? [String: Any]
        else { return try encode(value) }
        let marked = markMissingAsNull(v, defaults: d)
        return try JSONSerialization.data(withJSONObject: marked, options: [.prettyPrinted, .sortedKeys])
    }

    static func markMissingAsNull(_ value: [String: Any], defaults: [String: Any]) -> [String: Any] {
        var out = value
        for (key, def) in defaults {
            if let v = value[key] {
                if let vd = v as? [String: Any], let dd = def as? [String: Any] {
                    out[key] = markMissingAsNull(vd, defaults: dd)
                }
            } else {
                out[key] = NSNull()
            }
        }
        return out
    }

    /// Dictionaries merge recursively; any other value in `overlay` replaces `base`.
    public static func deepMerge(_ base: Any, _ overlay: Any) -> Any {
        guard var baseDict = base as? [String: Any], let overlayDict = overlay as? [String: Any] else {
            return overlay
        }
        for (key, value) in overlayDict {
            if let existing = baseDict[key] {
                baseDict[key] = deepMerge(existing, value)
            } else {
                baseDict[key] = value
            }
        }
        return baseDict
    }
}
