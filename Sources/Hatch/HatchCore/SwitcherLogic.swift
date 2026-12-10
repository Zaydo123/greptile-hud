import CoreGraphics
import Foundation

/// Arrow-key style direction used by the window switcher's grid navigation.
public enum SwitcherDirection: Sendable, Equatable {
    case left, right, up, down
}

/// Row/column layout of switcher cards that wraps into rows and scales to fit the screen.
public struct SwitcherGridLayout: Equatable, Sendable {
    public var count: Int
    public var columns: Int
    public var rows: Int
    /// Scale applied to the base item size and spacing.
    public var scale: CGFloat
    /// True when even at the minimum scale not every row fits; the view must scroll.
    public var scrolls: Bool
    /// Rows that fit in the available height (equals `rows` unless `scrolls`).
    public var visibleRows: Int

    public init(count: Int, columns: Int, rows: Int, scale: CGFloat, scrolls: Bool, visibleRows: Int) {
        self.count = count; self.columns = columns; self.rows = rows
        self.scale = scale; self.scrolls = scrolls; self.visibleRows = visibleRows
    }

    /// Chooses the row count that lets `count` items of `itemSize` (with `spacing`, both at
    /// scale 1) appear as large as possible inside `available`, never above `maxScale`.
    /// Rows are balanced (7 items in two rows become 4 + 3, not 6 + 1). Ties prefer fewer rows.
    public static func fit(count: Int, itemSize: CGSize, spacing: CGFloat, available: CGSize,
                           minScale: CGFloat = 0.5, maxScale: CGFloat = 1, maxColumns: Int? = nil) -> SwitcherGridLayout {
        let n = max(0, count)
        guard n > 0, itemSize.width > 0, itemSize.height > 0, available.width > 0, available.height > 0 else {
            return SwitcherGridLayout(count: n, columns: max(1, min(n, maxColumns ?? n)), rows: n > 0 ? 1 : 0,
                                      scale: maxScale, scrolls: false, visibleRows: n > 0 ? 1 : 0)
        }
        let colLimit = max(1, maxColumns ?? n)
        var best: (cols: Int, scale: CGFloat)?
        let minRows = Int(ceil(Double(n) / Double(colLimit)))
        for rows in minRows...n {
            let cols = min(colLimit, Int(ceil(Double(n) / Double(rows))))
            let actualRows = Int(ceil(Double(n) / Double(cols)))
            guard actualRows == rows else { continue }  // e.g. 5 items in 4 rows is really 3 rows
            let w = CGFloat(cols) * itemSize.width + CGFloat(cols - 1) * spacing
            let h = CGFloat(rows) * itemSize.height + CGFloat(rows - 1) * spacing
            let s = min(maxScale, available.width / w, available.height / h)
            if best == nil || s > best!.scale + 0.0001 { best = (cols, s) }
        }
        let chosen = best ?? (colLimit, minScale)
        if chosen.scale >= minScale {
            let rows = Int(ceil(Double(n) / Double(chosen.cols)))
            return SwitcherGridLayout(count: n, columns: chosen.cols, rows: rows, scale: chosen.scale,
                                      scrolls: false, visibleRows: rows)
        }
        // Too many items: use the minimum scale, as many columns as fit, and scroll vertically.
        let s = minScale
        let fitCols = Int(floor((available.width / s + spacing) / (itemSize.width + spacing)))
        let cols = max(1, min(n, colLimit, fitCols))
        let rows = Int(ceil(Double(n) / Double(cols)))
        let fitRows = max(1, Int(floor((available.height / s + spacing) / (itemSize.height + spacing))))
        return SwitcherGridLayout(count: n, columns: cols, rows: rows, scale: s,
                                  scrolls: rows > fitRows, visibleRows: min(rows, fitRows))
    }

    /// Index ranges of each row, top to bottom.
    public var rowRanges: [Range<Int>] {
        guard count > 0, columns > 0 else { return [] }
        return stride(from: 0, to: count, by: columns).map { $0..<min(count, $0 + columns) }
    }

    public func move(_ index: Int, _ direction: SwitcherDirection) -> Int {
        Self.move(index, direction, count: count, columns: columns)
    }

    /// Moves a selection through a row-major grid. Left/right wrap through the whole list;
    /// up/down keep the column, wrapping between the first and last rows.
    public static func move(_ index: Int, _ direction: SwitcherDirection, count: Int, columns: Int) -> Int {
        guard count > 0 else { return 0 }
        let cols = max(1, columns)
        let i = min(max(index, 0), count - 1)
        let lastRow = (count - 1) / cols
        let row = i / cols, col = i % cols
        switch direction {
        case .left: return (i - 1 + count) % count
        case .right: return (i + 1) % count
        case .up:
            if cols == 1 { return (i - 1 + count) % count }
            if row > 0 { return i - cols }
            return min(lastRow * cols + col, count - 1)
        case .down:
            if cols == 1 { return (i + 1) % count }
            if i + cols < count { return i + cols }
            if row < lastRow { return count - 1 }   // partial last row below
            return col
        }
    }
}

/// Fuzzy ranking for the switcher's search field.
public enum SwitcherSearch {
    /// Indices of items whose fields match `query`, best first. Equal scores keep the original
    /// (most-recently-used) order. An empty query returns every index in order.
    public static func rank(_ query: String, fields: [[String]]) -> [Int] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return Array(fields.indices) }
        let scored: [(index: Int, score: Int)] = fields.enumerated().compactMap { i, f in
            FuzzyMatch.bestScore(q, in: f).map { (i, $0) }
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }.map(\.index)
    }
}

/// Modifier keys, independent of AppKit so the key logic can be unit-tested.
public struct SwitcherKeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = SwitcherKeyModifiers(rawValue: 1 << 0)
    public static let option = SwitcherKeyModifiers(rawValue: 1 << 1)
    public static let control = SwitcherKeyModifiers(rawValue: 1 << 2)
    public static let shift = SwitcherKeyModifiers(rawValue: 1 << 3)
}

/// Virtual key codes (layout independent) the switcher handles by position.
public enum SwitcherKeyCode {
    public static let tab: UInt16 = 48
    public static let returnKey: UInt16 = 36
    public static let keypadEnter: UInt16 = 76
    public static let escape: UInt16 = 53
    public static let delete: UInt16 = 51
    public static let space: UInt16 = 49
    public static let left: UInt16 = 123
    public static let right: UInt16 = 124
    public static let down: UInt16 = 125
    public static let up: UInt16 = 126
}

/// What a key press means while the switcher is open.
public enum SwitcherKeyCommand: Equatable, Sendable {
    case next, previous
    case move(SwitcherDirection)
    case select, cancel
    /// Enter search mode, optionally with the first typed text.
    case beginSearch(String)
    /// Leave search mode and clear the query.
    case endSearch
    case insert(String)
    case deleteBackward
    /// ⌘ + key, identified by its unmodified character (lowercased).
    case command(String)
    case fullScreen
    /// Swallow the key and do nothing.
    case ignore
}

public struct SwitcherKeyContext: Equatable, Sendable {
    /// Key code of the shortcut that opened the switcher, if any; pressing it again advances.
    public var triggerKeyCode: UInt16?
    public var searching: Bool
    /// When true, typing any printable character starts a search (otherwise only "/").
    public var typeToSearch: Bool

    public init(triggerKeyCode: UInt16?, searching: Bool, typeToSearch: Bool) {
        self.triggerKeyCode = triggerKeyCode; self.searching = searching; self.typeToSearch = typeToSearch
    }
}

public enum SwitcherKeyInterpreter {
    /// - Parameters:
    ///   - modifiers: modifiers held *in addition to* the ones holding the switcher open.
    ///   - baseCharacter: the key's character with no modifiers (layout aware), e.g. "w".
    ///   - text: the text the key would type with only Shift applied, e.g. "W".
    public static func interpret(keyCode: UInt16, modifiers: SwitcherKeyModifiers, baseCharacter: String,
                                 text: String, context: SwitcherKeyContext) -> SwitcherKeyCommand {
        switch keyCode {
        case SwitcherKeyCode.escape:
            return context.searching ? .endSearch : .cancel
        case SwitcherKeyCode.returnKey, SwitcherKeyCode.keypadEnter:
            return .select
        case SwitcherKeyCode.left: return .move(.left)
        case SwitcherKeyCode.right: return .move(.right)
        case SwitcherKeyCode.up: return .move(.up)
        case SwitcherKeyCode.down: return .move(.down)
        default: break
        }
        if keyCode == SwitcherKeyCode.tab || keyCode == context.triggerKeyCode {
            return modifiers.contains(.shift) ? .previous : .next
        }
        if modifiers.contains(.command) {
            let c = baseCharacter.lowercased()
            return c.isEmpty ? .ignore : .command(c)
        }
        if modifiers.contains(.control) { return .ignore }
        if keyCode == SwitcherKeyCode.delete {
            return context.searching ? .deleteBackward : .ignore
        }
        let printable = isPrintable(text)
        if context.searching {
            return printable ? .insert(text) : .ignore
        }
        if baseCharacter == "/" || text == "/" { return .beginSearch("") }
        if context.typeToSearch, printable, text != " " { return .beginSearch(text) }
        if baseCharacter.lowercased() == "f" { return .fullScreen }
        return .ignore
    }

    static func isPrintable(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && !(0xF700...0xF8FF).contains(scalar.value)  // function-key private use area
        }
    }
}
