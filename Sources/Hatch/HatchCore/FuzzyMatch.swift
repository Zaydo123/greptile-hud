import Foundation

/// Small, fast subsequence matcher used by the window switcher, menu search and settings search.
/// Returns nil when `query` is not a (case-insensitive) subsequence of `candidate`.
/// Higher scores are better: contiguous runs, word starts and prefix matches are rewarded.
public enum FuzzyMatch {
    public static func score(_ query: String, in candidate: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        if q.isEmpty { return 0 }
        let c = Array(candidate.lowercased())
        let original = Array(candidate)
        var score = 0
        var qi = 0
        var lastMatch = -2
        var firstMatch = -1
        for (ci, ch) in c.enumerated() where qi < q.count {
            guard ch == q[qi] else { continue }
            if firstMatch < 0 { firstMatch = ci }
            var s = 1
            if ci == lastMatch + 1 { s += 5 }                      // contiguous
            if ci == 0 { s += 8 }                                  // prefix
            else {
                let prev = original[ci - 1]
                if prev == " " || prev == "-" || prev == "_" || prev == "." || prev == "/" { s += 6 } // word start
                else if original[ci].isUppercase && prev.isLowercase { s += 4 } // camelCase hump
            }
            score += s
            lastMatch = ci
            qi += 1
        }
        guard qi == q.count else { return nil }
        // Prefer shorter candidates and earlier first matches.
        score -= min(firstMatch, 10)
        score -= min(c.count / 20, 5)
        return score
    }

    /// Best score across several fields (e.g. app name and window title), nil if none match.
    public static func bestScore(_ query: String, in fields: [String]) -> Int? {
        fields.compactMap { score(query, in: $0) }.max()
    }
}
