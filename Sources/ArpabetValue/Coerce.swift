// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// What the typed getters of a list or a map give for a value of another
/// kind, exactly as the Go implementation's GetBool, GetNumber, GetString,
/// GetList and GetMap do: a value that is not of the kind asked for is read
/// from its text, and a missing or null one is false, 0, the empty text, the
/// empty list or the empty map.
enum Coerce {

    static func toBool(_ v: Value?) -> Bool {
        guard let v = v else {
            return false
        }
        switch v {
        case .null:
            return false
        case .bool(let b):
            return b
        default:
            return parseBoolean(v.descriptionText.bytes)
        }
    }

    static func toNumber(_ v: Value?) -> Number {
        guard let v = v else {
            return .zero
        }
        switch v {
        case .null:
            return .zero
        case .number(let n):
            return n
        default:
            return parseNumber(v.descriptionText.bytes, limits: .default)
        }
    }

    static func toString(_ v: Value?) -> StringValue {
        guard let v = v else {
            return .empty
        }
        switch v {
        case .null:
            return .empty
        case .string(let s):
            return s
        default:
            return StringValue.parse(v.descriptionText)
        }
    }

    static func toList(_ v: Value?) -> ListValue {
        switch v {
        case .list(let l)?:
            return l
        case .map(let m)?:
            return ListValue(m.values)
        default:
            return .empty
        }
    }

    static func toMap(_ v: Value?) -> MapValue {
        switch v {
        case .map(let m)?:
            return m
        case .list(let l)?:
            return l.indexMap
        default:
            return .empty
        }
    }

    // MARK: - Booleans

    /// Go's `strconv.ParseBool`, false for a text that is not a boolean.
    static func parseBoolean(_ s: [UInt8]) -> Bool {
        switch String(decoding: s, as: UTF8.self) {
        case "1", "t", "T", "TRUE", "true", "True":
            return UTF8Validation.isValid(s)
        default:
            return false
        }
    }

    // MARK: - Numbers

    private static let dot = UInt8(ascii: "."), minus = UInt8(ascii: "-"), plus = UInt8(ascii: "+")

    /// Go's `ParseNumber`.
    static func parseNumber(_ s: [UInt8], limits: Limits) -> Number {
        if s.isEmpty || s == Array("null".utf8) {
            return .zero
        }
        if s == Array("nan".utf8) {
            return .nan
        }
        if s.contains(dot) {
            return parseDouble(s)
        }
        if hasHexPrefix(s), let n = parseHexNumber(s) {
            return n
        }
        if isInteger(s) {
            if let v = parseInt64(s) {
                return .long(v)
            }
            // Beyond the range of a long: the big integer it spells, where a
            // double would lose its low digits.
            if limits.maxDecimalExponent <= 0 || s.count <= limits.maxDecimalExponent {
                if let b = BigInt(String(decoding: s, as: UTF8.self)) {
                    return .bigInt(b)
                }
            }
        }
        return parseDouble(s)
    }

    private static func parseDouble(_ s: [UInt8]) -> Number {
        guard let d = parseFloat(s) else {
            return .nan
        }
        return Number(d)
    }

    /// An optional sign and decimal digits, as Go's `strconv.ParseInt` takes
    /// in base 10.
    private static func isInteger(_ s: [UInt8]) -> Bool {
        var i = 0
        if let c = s.first, c == plus || c == minus {
            i = 1
        }
        guard i < s.count else {
            return false
        }
        return s[i...].allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    /// The integer of a text that `isInteger` accepts, or nil beyond the range
    /// of an `Int64`.
    private static func parseInt64(_ s: [UInt8]) -> Int64? {
        var i = 0
        var negative = false
        if s[0] == plus || s[0] == minus {
            negative = s[0] == minus
            i = 1
        }
        var m: UInt64 = 0
        while i < s.count {
            let (a, o1) = m.multipliedReportingOverflow(by: 10)
            let (b, o2) = a.addingReportingOverflow(UInt64(s[i] - UInt8(ascii: "0")))
            if o1 || o2 {
                return nil
            }
            m = b
            i += 1
        }
        if negative {
            return m <= UInt64(Int64.max) + 1 ? Int64(truncatingIfNeeded: 0 &- m) : nil
        }
        return m <= UInt64(Int64.max) ? Int64(m) : nil
    }

    private static func hasHexPrefix(_ s: [UInt8]) -> Bool {
        let i = s.first == minus ? 1 : 0
        return s.count >= i + 2 && s[i] == UInt8(ascii: "0") && (s[i + 1] | 0x20) == UInt8(ascii: "x")
    }

    /// The hexadecimal text big numbers print in: `[-]0x<magnitude>` is a big
    /// integer and `[-]0x<coefficient>x[-]<exponent>` a decimal; nil when the
    /// text is not of that form. (An exponent of more than four bytes, where
    /// Go panics, is not of that form.)
    static func parseHexNumber(_ text: [UInt8]) -> Number? {
        var s = text[...]
        var negative = false
        if s.first == minus {
            s = s.dropFirst()
            negative = true
        }
        if s.count >= 2 && s[s.startIndex] == UInt8(ascii: "0") && (s[s.startIndex + 1] | 0x20) == UInt8(ascii: "x") {
            s = s.dropFirst(2)
        }
        var exp: Int32 = 0
        if let at = s.firstIndex(of: ValueSettings.current.decimalExpDelimiter) {
            var e = s[(at + 1)...]
            var negativeExp = false
            if e.first == minus {
                e = e.dropFirst()
                negativeExp = true
            }
            guard let bytes = hexBytes(e), bytes.count <= 4 else {
                return nil
            }
            var bits: UInt32 = 0
            for b in bytes {
                bits = bits << 8 | UInt32(b)
            }
            exp = Int32(bitPattern: bits)
            if negativeExp {
                exp = 0 &- exp
            }
            s = s[..<at]
        }
        guard let magnitude = hexBytes(s) else {
            return nil
        }
        let mantissa = BigInt(magnitude: magnitude, negative: negative)
        if exp == 0 {
            return .bigInt(mantissa)
        }
        return .decimal(BigDecimal(coefficient: mantissa, exponent: exp))
    }

    /// Go's `hex.DecodeString` of the text with a 0 before an odd length.
    private static func hexBytes(_ s: ArraySlice<UInt8>) -> [UInt8]? {
        var digits = [UInt8]()
        digits.reserveCapacity(s.count + 1)
        if s.count % 2 == 1 {
            digits.append(0)
        }
        for c in s {
            guard let d = Hex.digit(c) else {
                return nil
            }
            digits.append(d)
        }
        var out = [UInt8]()
        out.reserveCapacity(digits.count / 2)
        var i = 0
        while i < digits.count {
            out.append(digits[i] << 4 | digits[i + 1])
            i += 2
        }
        return out
    }

    // MARK: - strconv.ParseFloat

    /// Go's `strconv.ParseFloat(s, 64)`: decimal and hexadecimal floats in
    /// Go's syntax, underscores between digits, `inf`, `infinity` and `nan` in
    /// any case; nil where Go gives an error, for text that is not a float or
    /// one beyond the range of a double. The result is correctly rounded by
    /// exact arithmetic, the same on every platform.
    static func parseFloat(_ s: [UInt8]) -> Double? {
        if let special = special(s) {
            return special
        }
        return readFloat(s)
    }

    private static func lower(_ c: UInt8) -> UInt8 {
        c | 0x20
    }

    private static func special(_ s: [UInt8]) -> Double? {
        guard let c = s.first else {
            return nil
        }
        if c == plus || c == minus || c == UInt8(ascii: "i") || c == UInt8(ascii: "I") {
            let sign = c == plus || c == minus ? 1 : 0
            var n = commonPrefixIgnoringCase(s, from: sign, Array("infinity".utf8))
            if n > 3 && n < 8 {
                n = 3
            }
            if (n == 3 || n == 8) && sign + n == s.count {
                return c == minus ? -.infinity : .infinity
            }
            return nil
        }
        if lower(c) == UInt8(ascii: "n") && s.count == 3 && commonPrefixIgnoringCase(s, from: 0, Array("nan".utf8)) == 3 {
            return Double(bitPattern: 0x7ff8_0000_0000_0001)
        }
        return nil
    }

    private static func commonPrefixIgnoringCase(_ s: [UInt8], from: Int, _ word: [UInt8]) -> Int {
        let n = Swift.min(s.count - from, word.count)
        for i in 0..<n {
            var c = s[from + i]
            if c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z") {
                c += 0x20
            }
            if c != word[i] {
                return i
            }
        }
        return Swift.max(0, n)
    }

    private static func isDigit(_ c: UInt8) -> Bool {
        c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9")
    }

    /// The significant digits a decimal keeps; beyond them only whether any
    /// is not zero matters, which no double's halfway point can tell apart.
    private static let maxDecimalDigits = 800
    /// The hexadecimal digits a hexadecimal float keeps: 128 bits.
    private static let maxHexDigits = 32

    /// Go's `readFloat` and the rounding after it.
    private static func readFloat(_ s: [UInt8]) -> Double? {
        let n = s.count
        var i = 0
        guard n > 0 else {
            return nil
        }
        var negative = false
        if s[0] == plus || s[0] == minus {
            negative = s[0] == minus
            i += 1
        }
        var hex = false
        if i + 2 < n && s[i] == UInt8(ascii: "0") && lower(s[i + 1]) == UInt8(ascii: "x") {
            hex = true
            i += 2
        }
        let limit = hex ? maxHexDigits : maxDecimalDigits
        var digits = [UInt8]() // digit values, the leading zeros left out
        var dropped = false // a digit that is not zero beyond the limit
        var shift = 0 // digits, in the base, the point is to the right of the kept ones
        var underscores = false
        var sawDot = false
        var sawDigits = false
        loop: while i < n {
            let c = s[i]
            var d: UInt8
            if c == UInt8(ascii: "_") {
                underscores = true
                i += 1
                continue
            } else if c == dot {
                if sawDot {
                    break loop
                }
                sawDot = true
                i += 1
                continue
            } else if isDigit(c) {
                d = c - UInt8(ascii: "0")
            } else if hex && lower(c) >= UInt8(ascii: "a") && lower(c) <= UInt8(ascii: "f") {
                d = lower(c) - UInt8(ascii: "a") + 10
            } else {
                break loop
            }
            sawDigits = true
            i += 1
            if digits.isEmpty && d == 0 {
                if sawDot {
                    shift -= 1
                }
                continue
            }
            if digits.count < limit {
                digits.append(d)
                if sawDot {
                    shift -= 1
                }
            } else {
                if d != 0 {
                    dropped = true
                }
                if !sawDot {
                    shift += 1
                }
            }
        }
        guard sawDigits else {
            return nil
        }
        var exp = 0
        if i < n && lower(s[i]) == (hex ? UInt8(ascii: "p") : UInt8(ascii: "e")) {
            i += 1
            guard i < n else {
                return nil
            }
            var expNegative = false
            if s[i] == plus || s[i] == minus {
                expNegative = s[i] == minus
                i += 1
            }
            guard i < n, isDigit(s[i]) else {
                return nil
            }
            while i < n && (isDigit(s[i]) || s[i] == UInt8(ascii: "_")) {
                if s[i] == UInt8(ascii: "_") {
                    underscores = true
                } else if exp < 10000 {
                    // Go stops adding digits here: a longer exponent moves the
                    // point just as far, which is beyond any double.
                    exp = exp * 10 + Int(s[i] - UInt8(ascii: "0"))
                }
                i += 1
            }
            if expNegative {
                exp = -exp
            }
        } else if hex {
            return nil // a hexadecimal mantissa requires an exponent
        }
        guard i == n else {
            return nil
        }
        if underscores && !underscoreOK(s) {
            return nil
        }
        if digits.isEmpty {
            return negative ? -0.0 : 0.0
        }
        let d: Double
        if hex {
            var m = [UInt8]()
            m.reserveCapacity((digits.count + 1) / 2)
            var k = digits.count % 2 == 1 ? -1 : 0
            while k < digits.count {
                let hi = k < 0 ? 0 : digits[k]
                m.append(hi << 4 | digits[k + 1])
                k += 2
            }
            let mantissa = BigInt(magnitude: m)
            d = BigInt.roundToFloat(magnitude: mantissa.magnitude, binaryExponent: 4 * shift + exp,
                                    sticky: dropped, negative: negative, format: .double)
        } else {
            var text = digits.map { $0 + UInt8(ascii: "0") }
            var e = shift + exp
            if dropped {
                text.append(UInt8(ascii: "1"))
                e -= 1
            }
            let clamped = Int32(Swift.max(-1_000_000, Swift.min(1_000_000, e)))
            let c = BigInt(String(decoding: text, as: UTF8.self))!
            d = BigDecimal(coefficient: negative ? -c : c, exponent: clamped).doubleValue
        }
        return d.isInfinite ? nil : d
    }

    /// Go's `underscoreOK`: an underscore only between digits, or between a
    /// base prefix and a digit.
    static func underscoreOK(_ text: [UInt8]) -> Bool {
        var s = text[...]
        var saw = UInt8(ascii: "^")
        if let c = s.first, c == minus || c == plus {
            s = s.dropFirst()
        }
        var hex = false
        var i = s.startIndex
        if s.count >= 2 && s[i] == UInt8(ascii: "0") {
            let b = lower(s[i + 1])
            if b == UInt8(ascii: "b") || b == UInt8(ascii: "o") || b == UInt8(ascii: "x") {
                i += 2
                saw = UInt8(ascii: "0")
                hex = b == UInt8(ascii: "x")
            }
        }
        while i < s.endIndex {
            let c = s[i]
            i += 1
            if isDigit(c) || (hex && lower(c) >= UInt8(ascii: "a") && lower(c) <= UInt8(ascii: "f")) {
                saw = UInt8(ascii: "0")
                continue
            }
            if c == UInt8(ascii: "_") {
                if saw != UInt8(ascii: "0") {
                    return false
                }
                saw = UInt8(ascii: "_")
                continue
            }
            if saw == UInt8(ascii: "_") {
                return false
            }
            saw = UInt8(ascii: "!")
        }
        return saw != UInt8(ascii: "_")
    }
}
