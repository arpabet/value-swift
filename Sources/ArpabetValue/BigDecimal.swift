// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// A decimal: an integer coefficient and a base-10 exponent, the number
/// coefficient × 10^exponent. The number of the format's decimal extension
/// (type 2).
///
/// Both parts are significant, as in Go's shopspring decimal and Java's
/// `BigDecimal`: 1.10 (110 × 10^-2) and 1.1 (11 × 10^-1) are the same number
/// and different decimals, with different bytes, and `==` tells them apart.
/// `compare(_:)` compares the numbers.
public struct BigDecimal: Sendable, Hashable, CustomStringConvertible, ExpressibleByIntegerLiteral {

    /// The integer that is scaled.
    public let coefficient: BigInt
    /// The power of ten the coefficient is multiplied by.
    public let exponent: Int32

    public init(coefficient: BigInt, exponent: Int32 = 0) {
        self.coefficient = coefficient
        self.exponent = exponent
    }

    public init(_ value: Int64) {
        self.init(coefficient: BigInt(value), exponent: 0)
    }

    public init(_ value: Int) {
        self.init(Int64(value))
    }

    public init(_ value: BigInt) {
        self.init(coefficient: value, exponent: 0)
    }

    public init(integerLiteral value: Int64) {
        self.init(value)
    }

    public static let zero = BigDecimal(coefficient: .zero, exponent: 0)

    /// -1, 0 or 1.
    public var signum: Int {
        coefficient.signum
    }

    public var isZero: Bool {
        coefficient.isZero
    }

    // MARK: - Text

    /// The exact text: the digits of the coefficient and the exponent, so that
    /// 1.10 keeps its trailing zero, 1e3 its exponent and 1e-400 does not spell
    /// out its zeros. `BigDecimal(_:)` reads it back to the same coefficient
    /// and exponent. Go's `DecimalText`.
    public var description: String {
        let digits = coefficient.magnitudeValue.description
        let e = Int(exponent)
        var out = coefficient.isNegative ? "-" : ""
        let scale = -e
        if e == 0 {
            out += digits
        } else if e > 0 || scale - digits.count > 6 {
            out += digits + "e" + String(e)
        } else if scale < digits.count {
            let cut = digits.index(digits.endIndex, offsetBy: -scale)
            out += digits[..<cut] + "." + digits[cut...]
        } else {
            out += "0." + String(repeating: "0", count: scale - digits.count) + digits
        }
        return out
    }

    /// Reads a decimal from its text: an optional sign, digits with an
    /// optional decimal point, and an optional exponent (`1.10`, `-0.5`,
    /// `12e5`, `1E-400`, `.5`, `5.`). The coefficient is all the digits and the
    /// exponent says where the point is, so `1.10` is 110 × 10^-2. Nil for
    /// anything else, and for an exponent beyond the range of `Int32`.
    public init?(_ text: String) {
        guard let d = BigDecimal.parse(Array(text.utf8), json: false) else {
            return nil
        }
        self = d
    }

    /// Parses a decimal; with `json`, only the number grammar of RFC 8259.
    static func parse(_ s: [UInt8], json: Bool) -> BigDecimal? {
        var i = 0
        let n = s.count
        var negative = false
        if i < n && (s[i] == UInt8(ascii: "-") || (!json && s[i] == UInt8(ascii: "+"))) {
            negative = s[i] == UInt8(ascii: "-")
            i += 1
        }
        var digits = [UInt8]()
        var fraction = 0
        var sawPoint = false
        let intStart = i
        while i < n {
            let c = s[i]
            if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") {
                digits.append(c)
                if sawPoint {
                    fraction += 1
                }
            } else if c == UInt8(ascii: ".") && !sawPoint {
                sawPoint = true
                if json && (i == intStart || i + 1 >= n || !isDigit(s[i + 1])) {
                    return nil
                }
            } else {
                break
            }
            i += 1
        }
        guard !digits.isEmpty else {
            return nil
        }
        if json && s[intStart] == UInt8(ascii: "0") && intStart + 1 < n && isDigit(s[intStart + 1]) {
            return nil // a leading zero
        }
        var exp: Int64 = 0
        if i < n && (s[i] == UInt8(ascii: "e") || s[i] == UInt8(ascii: "E")) {
            i += 1
            var expNegative = false
            if i < n && (s[i] == UInt8(ascii: "-") || s[i] == UInt8(ascii: "+")) {
                expNegative = s[i] == UInt8(ascii: "-")
                i += 1
            }
            guard i < n else {
                return nil
            }
            while i < n {
                guard isDigit(s[i]) else {
                    return nil
                }
                exp = exp * 10 + Int64(s[i] - UInt8(ascii: "0"))
                if exp > Int64(Int32.max) + Int64(fraction) + 1 {
                    return nil
                }
                i += 1
            }
            if expNegative {
                exp = -exp
            }
        }
        guard i == n else {
            return nil
        }
        exp -= Int64(fraction)
        guard exp >= Int64(Int32.min) && exp <= Int64(Int32.max) else {
            return nil
        }
        guard let magnitude = BigInt(String(decoding: digits, as: UTF8.self)) else {
            return nil
        }
        return BigDecimal(coefficient: negative ? -magnitude : magnitude, exponent: Int32(exp))
    }

    private static func isDigit(_ c: UInt8) -> Bool {
        c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9")
    }

    // MARK: - Arithmetic

    /// The two decimals with the coefficients at the smaller exponent.
    static func rescalePair(_ a: BigDecimal, _ b: BigDecimal) -> (BigInt, BigInt, Int32) {
        if a.exponent == b.exponent {
            return (a.coefficient, b.coefficient, a.exponent)
        }
        if a.exponent < b.exponent {
            return (a.coefficient, b.coefficient.timesPow10(Int(b.exponent) - Int(a.exponent)), a.exponent)
        }
        return (a.coefficient.timesPow10(Int(a.exponent) - Int(b.exponent)), b.coefficient, b.exponent)
    }

    /// The sum, at the smaller exponent of the two: shopspring's `Add`.
    public static func + (a: BigDecimal, b: BigDecimal) -> BigDecimal {
        let (x, y, e) = rescalePair(a, b)
        return BigDecimal(coefficient: x + y, exponent: e)
    }

    /// The difference, at the smaller exponent of the two.
    public static func - (a: BigDecimal, b: BigDecimal) -> BigDecimal {
        let (x, y, e) = rescalePair(a, b)
        return BigDecimal(coefficient: x - y, exponent: e)
    }

    public static prefix func - (a: BigDecimal) -> BigDecimal {
        BigDecimal(coefficient: -a.coefficient, exponent: a.exponent)
    }

    /// Compares the numbers: -1, 0 or 1. 1.10 and 1.1 compare as the same.
    public func compare(_ other: BigDecimal) -> Int {
        let (s1, s2) = (signum, other.signum)
        if s1 != s2 {
            return s1 < s2 ? -1 : 1
        }
        if s1 == 0 {
            return 0
        }
        // The position of the leading digit tells the larger magnitude apart
        // without materializing a power of ten as large as the exponents.
        let a1 = Int64(coefficient.decimalDigitCount) + Int64(exponent)
        let a2 = Int64(other.coefficient.decimalDigitCount) + Int64(other.exponent)
        if a1 != a2 {
            return (a1 < a2) == (s1 > 0) ? -1 : 1
        }
        let (x, y, _) = BigDecimal.rescalePair(self, other)
        return BigInt.compare(x, y)
    }

    /// The integer part, rounded toward zero: shopspring's `BigInt` and
    /// `IntPart`.
    public var integerPart: BigInt {
        if exponent >= 0 {
            return coefficient.timesPow10(Int(exponent))
        }
        let k = -Int(exponent)
        if coefficient.bitLength < Int(Double(k) * 3.3) - 1 {
            return .zero // fewer digits than the exponent takes away
        }
        return coefficient.quotientAndRemainder(dividingBy: BigInt.pow10(k)).quotient
    }

    /// Reports whether the number is an integer.
    public var isInteger: Bool {
        exponent >= 0 || coefficient.isDivisible(byPow10: -Int(exponent))
    }

    // MARK: - Binary floating point

    /// The nearest double, a tie to the even one; ±infinity beyond the range.
    /// shopspring's `Float64`, which rounds the exact rational.
    public var doubleValue: Double {
        rounded(to: .double)
    }

    /// The nearest float, rounded once from the exact number (not through a
    /// double): Go's `strconv.ParseFloat(text, 32)`.
    public var floatValue: Float {
        Float(rounded(to: .float))
    }

    func rounded(to format: BigInt.FloatFormat) -> Double {
        if coefficient.isZero {
            return 0
        }
        let negative = coefficient.isNegative
        // log10 of the number, give or take one, decides the far ranges.
        let digits = Double(coefficient.bitLength) * 0.30103
        let magnitude = digits + Double(exponent)
        if magnitude > 400 {
            return negative ? -.infinity : .infinity
        }
        if magnitude < -400 {
            return negative ? -0.0 : 0.0
        }
        let m = coefficient.magnitudeValue
        if exponent >= 0 {
            let n = m.timesPow10(Int(exponent))
            return BigInt.roundToFloat(magnitude: n.magnitude, binaryExponent: 0, sticky: false,
                                       negative: negative, format: format)
        }
        let den = BigInt.pow10(-Int(exponent))
        // A quotient of at least 66 bits holds the bits of the format, the
        // rounding bit and more; the remainder is the sticky bit.
        let shift = max(0, den.bitLength - m.bitLength + 66)
        let (q, r) = (m << shift).quotientAndRemainder(dividingBy: den)
        return BigInt.roundToFloat(magnitude: q.magnitude, binaryExponent: -shift, sticky: !r.isZero,
                                   negative: negative, format: format)
    }
}

extension BigInt {
    /// The number of decimal digits of the magnitude; 1 for zero.
    var decimalDigitCount: Int {
        if isZero {
            return 1
        }
        // An estimate from the bits, then corrected against powers of ten.
        var n = Int(Double(bitLength - 1) * 0.30102999566398120) + 1
        let m = magnitudeValue
        while n > 1 && BigInt.compare(m, BigInt.pow10(n - 1)) < 0 {
            n -= 1
        }
        while BigInt.compare(m, BigInt.pow10(n)) >= 0 {
            n += 1
        }
        return n
    }
}

extension BigDecimal: Codable {
    /// Another encoder than this library's writes the exact text.
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let d = BigDecimal(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a decimal: \(text)")
        }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
