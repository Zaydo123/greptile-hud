import Foundation

/// A small, safe arithmetic evaluator for the Calculator widget.
///
/// Grammar (usual precedence, `^` is right-associative):
///
///     expr    := term (('+' | '-') term)*
///     term    := unary (('*' | '/' | implicit-multiplication) unary)*
///     unary   := ('-' | '+' | '√') unary | power
///     power   := postfix ('^' unary)?
///     postfix := primary '%'*
///     primary := number | 'π' | 'pi' | 'e' | '(' expr ')' | func '(' expr ')'
///
/// Accepts the display symbols × ÷ − as well as * / -. `50%` means 0.5.
public enum WidgetExpression {
    public enum Failure: Error, Equatable { case syntax, divisionByZero, notFinite }

    public static func evaluate(_ text: String) -> Double? {
        try? evaluateThrowing(text)
    }

    public static func evaluateThrowing(_ text: String) throws -> Double {
        var parser = Parser(tokens: try tokenize(text))
        let value = try parser.expression()
        guard parser.atEnd else { throw Failure.syntax }
        guard value.isFinite else { throw Failure.notFinite }
        return value == 0 ? 0 : value   // normalise -0
    }

    /// Formats a result for display: no trailing zeros, up to 10 significant digits,
    /// scientific notation for very large/small magnitudes.
    public static func format(_ value: Double) -> String {
        guard value.isFinite else { return "Error" }
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e12 || magnitude < 1e-9 {
            var s = String(format: "%.6e", value)
            // 1.500000e+12 -> 1.5e12
            if let eIndex = s.firstIndex(of: "e") {
                var mantissa = String(s[..<eIndex])
                var exponent = String(s[s.index(after: eIndex)...])
                if mantissa.contains(".") {
                    while mantissa.hasSuffix("0") { mantissa.removeLast() }
                    if mantissa.hasSuffix(".") { mantissa.removeLast() }
                }
                if exponent.hasPrefix("+") { exponent.removeFirst() }
                while exponent.count > 1, exponent.hasPrefix("0") { exponent.removeFirst() }
                if exponent.hasPrefix("-0") { exponent = "-" + exponent.dropFirst(2) }
                s = mantissa + "e" + exponent
            }
            return s
        }
        let digitsBeforePoint = Int(floor(log10(magnitude))) + 1
        let decimals = max(0, min(15, 10 - digitsBeforePoint))
        var s = String(format: "%.\(decimals)f", value)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "-0" { s = "0" }
        return s
    }

    // MARK: Tokens

    enum Token: Equatable {
        case number(Double)
        case op(Character)      // + - * / ^ % √
        case lparen, rparen
        case ident(String)
    }

    static func tokenize(_ text: String) throws -> [Token] {
        var tokens: [Token] = []
        var chars = Array(text)
        // Normalise display symbols.
        chars = chars.map { c in
            switch c {
            case "×", "x", "X", "·": return "*"
            case "÷", ":": return "/"
            case "−", "–": return "-"
            case ",": return "."
            default: return c
            }
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c.isNumber || c == "." {
                var j = i
                var seenDot = false
                while j < chars.count, chars[j].isNumber || chars[j] == "." {
                    if chars[j] == "." { if seenDot { throw Failure.syntax }; seenDot = true }
                    j += 1
                }
                // Exponent part: 1e5, 2.5E-3
                if j < chars.count, chars[j] == "e" || chars[j] == "E" {
                    var k = j + 1
                    if k < chars.count, chars[k] == "+" || chars[k] == "-" { k += 1 }
                    if k < chars.count, chars[k].isNumber {
                        while k < chars.count, chars[k].isNumber { k += 1 }
                        j = k
                    }
                }
                guard let v = Double(String(chars[i..<j])) else { throw Failure.syntax }
                tokens.append(.number(v))
                i = j
                continue
            }
            if c.isLetter || c == "π" {
                if c == "π" { tokens.append(.ident("pi")); i += 1; continue }
                var j = i
                while j < chars.count, chars[j].isLetter { j += 1 }
                tokens.append(.ident(String(chars[i..<j]).lowercased()))
                i = j
                continue
            }
            switch c {
            case "+", "-", "*", "/", "^", "%", "√": tokens.append(.op(c))
            case "(": tokens.append(.lparen)
            case ")": tokens.append(.rparen)
            default: throw Failure.syntax
            }
            i += 1
        }
        return tokens
    }

    // MARK: Parser

    struct Parser {
        let tokens: [Token]
        var pos = 0
        var atEnd: Bool { pos >= tokens.count }
        var peek: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func next() -> Token? {
            defer { pos += 1 }
            return peek
        }

        mutating func expression() throws -> Double {
            var value = try term()
            while case .op(let o)? = peek, o == "+" || o == "-" {
                pos += 1
                let rhs = try term()
                value = o == "+" ? value + rhs : value - rhs
            }
            return value
        }

        mutating func term() throws -> Double {
            var value = try unary()
            while true {
                if case .op(let o)? = peek, o == "*" || o == "/" {
                    pos += 1
                    let rhs = try unary()
                    if o == "/" {
                        if rhs == 0 { throw Failure.divisionByZero }
                        value /= rhs
                    } else {
                        value *= rhs
                    }
                } else if startsPrimary(peek) {
                    // Implicit multiplication: 2(3+4), 2π, (1+2)(3+4)
                    value *= try unary()
                } else {
                    return value
                }
            }
        }

        func startsPrimary(_ t: Token?) -> Bool {
            switch t {
            case .lparen?, .ident?: return true
            case .op(let o)?: return o == "√"
            default: return false
            }
        }

        mutating func power() throws -> Double {
            let base = try postfix()
            if case .op("^")? = peek {
                pos += 1
                let exp = try unary()
                return Foundation.pow(base, exp)
            }
            return base
        }

        mutating func unary() throws -> Double {
            if case .op(let o)? = peek {
                switch o {
                case "-": pos += 1; return -(try unary())
                case "+": pos += 1; return try unary()
                case "√":
                    pos += 1
                    let v = try unary()
                    guard v >= 0 else { throw Failure.notFinite }
                    return v.squareRoot()
                default: break
                }
            }
            return try power()
        }

        mutating func postfix() throws -> Double {
            var v = try primary()
            while case .op("%")? = peek {
                pos += 1
                v /= 100
            }
            return v
        }

        mutating func primary() throws -> Double {
            guard let t = next() else { throw Failure.syntax }
            switch t {
            case .number(let v): return v
            case .lparen:
                let v = try expression()
                guard case .rparen? = next() else { throw Failure.syntax }
                return v
            case .ident(let name):
                switch name {
                case "pi": return .pi
                case "e": return M_E
                default:
                    guard case .lparen? = next() else { throw Failure.syntax }
                    let arg = try expression()
                    guard case .rparen? = next() else { throw Failure.syntax }
                    return try apply(name, arg)
                }
            default:
                throw Failure.syntax
            }
        }

        func apply(_ name: String, _ x: Double) throws -> Double {
            switch name {
            case "sqrt":
                guard x >= 0 else { throw Failure.notFinite }
                return x.squareRoot()
            case "sin": return sin(x)
            case "cos": return cos(x)
            case "tan": return tan(x)
            case "ln": guard x > 0 else { throw Failure.notFinite }; return log(x)
            case "log": guard x > 0 else { throw Failure.notFinite }; return log10(x)
            case "abs": return abs(x)
            default: throw Failure.syntax
            }
        }
    }
}
