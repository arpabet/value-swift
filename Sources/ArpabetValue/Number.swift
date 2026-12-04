// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// The type of a number, which decides its encoding. Go's `NumberType`.
public enum NumberType: String, Sendable, Hashable, CustomStringConvertible {
    case long
    case double
    case bigInt = "bigint"
    case decimal

    public var description: String {
        rawValue
    }
}

/// A number: a 64-bit integer, a double, an integer of any size or a decimal.
///
/// The four types are distinct values with distinct encodings, and none
/// equals another whatever the number: equality follows the canonical bytes.
/// A double compares by its bits, so a NaN equals itself and 0.0 is not -0.0;
/// a decimal by its coefficient and exponent, so 1.10 is not 1.1. To compare
/// across types, use `approxEquals(_:)`.
///
/// The `xValue` properties convert as the Go implementation does, truncating
/// and wrapping; the `exactX()` methods convert only when nothing is lost.
public enum Number: Sendable {
    case long(Int64)
    /// A double, kept by its bits: a NaN read from bytes packs back to them.
    case double(Double)
    case bigInt(BigInt)
    case decimal(BigDecimal)

    /// Go's `math.NaN()`, the NaN of the canonical form: `cb7ff8000000000001`.
    public static let nan = Number.double(Double(bitPattern: 0x7ff8_0000_0000_0001))
    public static let zero = Number.long(0)
    public static let one = Number.long(1)

    // MARK: - Creating

    /// A long while the integer fits one, and a big integer beyond the range
    /// of a long (an unsigned integer above `Int64.max`): the number is the
    /// integer in both cases. Go's `Long` and `Unsigned`.
    public init<T: BinaryInteger>(_ value: T) {
        if let v = Int64(exactly: value) {
            self = .long(v)
        } else if let v = UInt64(exactly: value) {
            self = .bigInt(BigInt(v))
        } else {
            self = .bigInt(BigInt(String(value))!)
        }
    }

    /// A double; any NaN is Go's NaN, the one of the canonical form.
    public init(_ value: Double) {
        self = value.isNaN ? Number.nan : .double(value)
    }

    /// A double of the float, as Go widens a `float32`.
    public init(_ value: Float) {
        self = .double(Double(value))
    }

    public init(_ value: BigInt) {
        self = .bigInt(value)
    }

    public init(_ value: BigDecimal) {
        self = .decimal(value)
    }

    // MARK: - Reading

    /// The type of the number.
    public var type: NumberType {
        switch self {
        case .long: return .long
        case .double: return .double
        case .bigInt: return .bigInt
        case .decimal: return .decimal
        }
    }

    /// Reports whether this is a double that is not a number.
    public var isNaN: Bool {
        if case .double(let d) = self {
            return d.isNaN
        }
        return false
    }

    /// The number as a long: a double or a decimal without its fraction, a
    /// big integer by its low 64 bits, NaN as 0, a double beyond the range of
    /// a long as the nearest one. Go's `Long`.
    public var int64Value: Int64 {
        switch self {
        case .long(let v):
            return v
        case .double(let d):
            return Number.saturatingInt64(d)
        case .bigInt(let b):
            return b.truncatedInt64
        case .decimal(let d):
            return d.integerPart.truncatedInt64
        }
    }

    /// The number as the nearest double, a tie to the even one. Go's `Double`.
    public var doubleValue: Double {
        switch self {
        case .long(let v):
            return Double(v)
        case .double(let d):
            return d
        case .bigInt(let b):
            return b.doubleValue
        case .decimal(let d):
            return d.doubleValue
        }
    }

    /// The number as an integer: a double or a decimal without its fraction,
    /// NaN as 0. Nil for an infinite double, where Go panics. Go's `BigInt`.
    public var bigIntValue: BigInt? {
        switch self {
        case .long(let v):
            return BigInt(v)
        case .double(let d):
            if d.isNaN {
                return .zero
            }
            return d.isInfinite ? nil : BigInt(truncating: d)
        case .bigInt(let b):
            return b
        case .decimal(let d):
            return d.integerPart
        }
    }

    /// The number as a decimal: a double by its shortest digits (100.0 is
    /// 1e2), NaN as 0. Nil for an infinite double, where Go panics. Go's
    /// `Decimal`.
    public var decimalValue: BigDecimal? {
        switch self {
        case .long(let v):
            return BigDecimal(v)
        case .double(let d):
            if d.isNaN {
                return .zero
            }
            return d.isInfinite ? nil : DoubleFormat.shortestDecimal(d)
        case .bigInt(let b):
            return BigDecimal(b)
        case .decimal(let d):
            return d
        }
    }

    static func saturatingInt64(_ d: Double) -> Int64 {
        if d.isNaN {
            return 0
        }
        if d >= 9_223_372_036_854_775_808.0 {
            return .max
        }
        if d <= -9_223_372_036_854_775_808.0 {
            return .min
        }
        return Int64(d)
    }

    // MARK: - Arithmetic

    /// The sum, in the type of this number: longs wrap, a double with a NaN is
    /// NaN, a decimal takes the smaller exponent of the two. A big integer or
    /// a decimal plus an infinite double, which neither can hold, is that
    /// infinity. Go's `Add`.
    public func adding(_ other: Number) -> Number {
        combine(other, subtract: false)
    }

    /// The difference, in the type of this number. Go's `Subtract`.
    public func subtracting(_ other: Number) -> Number {
        combine(other, subtract: true)
    }

    private func combine(_ other: Number, subtract: Bool) -> Number {
        switch self {
        case .long(let v):
            let o = other.int64Value
            return .long(subtract ? v &- o : v &+ o)
        case .double(let d):
            let o = other.doubleValue
            if d.isNaN || o.isNaN {
                return .nan
            }
            return Number(subtract ? d - o : d + o)
        case .bigInt(let b):
            guard let o = other.bigIntValue else {
                return Number(subtract ? -other.doubleValue : other.doubleValue)
            }
            return .bigInt(subtract ? b - o : b + o)
        case .decimal(let d):
            guard let o = other.decimalValue else {
                return Number(subtract ? -other.doubleValue : other.doubleValue)
            }
            return .decimal(subtract ? d - o : d + o)
        }
    }

    /// Reports whether two numbers are close: their doubles differ by less
    /// than `ValueSettings.precisionLevel`. It compares across types, is not
    /// consistent with the encoding and is not transitive, so it is no basis
    /// for hashing; NaN is close to nothing. Go's `ApproxEqual`.
    public func approxEquals(_ other: Number) -> Bool {
        if isNaN || other.isNaN {
            return false
        }
        return Swift.abs(doubleValue - other.doubleValue) < ValueSettings.precisionLevel
    }

    // MARK: - Exact conversions

    /// The number as an integer, when it is one: a double or a decimal must
    /// have no fraction. Go's `ExactBigInt`.
    public func exactBigInt() throws -> BigInt {
        switch self {
        case .long(let v):
            return BigInt(v)
        case .bigInt(let b):
            return b
        case .double(let d):
            if !d.isFinite || d != d.rounded(.towardZero) {
                throw ValueError.conversion("double \(DoubleFormat.text(d)) is not an integer")
            }
            return BigInt(truncating: d)
        case .decimal(let d):
            if !d.isInteger {
                throw ValueError.conversion("decimal \(d) is not an integer")
            }
            return d.integerPart
        }
    }

    /// The number as a decimal: a double through its shortest text, which
    /// must be finite (100.0 is 100 and 1200000.0 is 12e5, as Go reads them
    /// from the text). Go's `ExactDecimal`.
    public func exactDecimal() throws -> BigDecimal {
        switch self {
        case .long(let v):
            return BigDecimal(v)
        case .bigInt(let b):
            return BigDecimal(b)
        case .double(let d):
            if !d.isFinite {
                throw ValueError.conversion("double \(DoubleFormat.text(d)) is not a decimal")
            }
            return DoubleFormat.exactDecimal(d)
        case .decimal(let d):
            return d
        }
    }

    /// The number as a signed integer of the bit size (8, 16, 32 or 64): it
    /// must be an integer within range. Go's `ExactInt`.
    public func exactInt(bits: Int = 64) throws -> Int64 {
        precondition(bits > 0 && bits <= 64, "bits must be within 1...64")
        let i = try exactBigInt()
        let limit = BigInt.one << (bits - 1)
        if i < -limit || i >= limit {
            throw ValueError.conversion("\(self) overflows int\(bits)")
        }
        return i.truncatedInt64
    }

    /// The number as an unsigned integer of the bit size (8, 16, 32 or 64):
    /// it must be an integer within range, not negative. Go's `ExactUint`.
    public func exactUInt(bits: Int = 64) throws -> UInt64 {
        precondition(bits > 0 && bits <= 64, "bits must be within 1...64")
        let i = try exactBigInt()
        if i.isNegative || i.bitLength > bits {
            throw ValueError.conversion("\(self) overflows uint\(bits)")
        }
        return i.lowBits
    }

    /// The number as a double: a double always, any other number when the
    /// shortest text of the nearest double reads back as the same number (1.10
    /// is 1.1; 0.12345678901234567890 and 2^53 + 1 are not doubles). Go's
    /// `ExactFloat(n, 64)`.
    public func exactDouble() throws -> Double {
        if case .double(let d) = self {
            return d
        }
        let exact = try exactDecimal()
        let f = exact.doubleValue
        if f.isInfinite || DoubleFormat.shortestDecimal(f).compare(exact) != 0 {
            throw ValueError.conversion("\(self) is not exactly a float64")
        }
        return f
    }

    /// The number as a float: a double when it is one, any other number when
    /// the shortest text of the nearest float reads back as the same number.
    /// Go's `ExactFloat(n, 32)`.
    public func exactFloat() throws -> Float {
        if case .double(let d) = self {
            if !d.isNaN && Double(Float(d)) != d {
                throw ValueError.conversion("double \(DoubleFormat.text(d)) is not a float32")
            }
            return Float(d)
        }
        let exact = try exactDecimal()
        let f = exact.floatValue
        if f.isInfinite || DoubleFormat.shortestDecimal(f).compare(exact) != 0 {
            throw ValueError.conversion("\(self) is not exactly a float32")
        }
        return f
    }

    // MARK: - Text

    /// Reads a number as the typed getters do for a value that is not one, in
    /// the texts `description` writes and a few more: an integer is a long,
    /// or a big integer beyond the range of one; a text with a period, an
    /// exponent, `inf` or `nan` is a double; `0x7b` is a big integer and
    /// `0x01e2afx-03` a decimal, in the hexadecimal form big numbers print in;
    /// the empty text and `null` are 0; anything else is NaN. Go's
    /// `ParseNumber`.
    public static func parse(_ text: String, limits: Limits = .default) -> Number {
        Coerce.parseNumber(Array(text.utf8), limits: limits)
    }

    /// `0x7b`, `-0x7b`, `0x0`: the magnitude in whole bytes. Go's
    /// `formatBigInt`.
    static func formatBigInt(_ n: BigInt) -> String {
        var out = [UInt8]()
        if n.isNegative {
            out.append(UInt8(ascii: "-"))
        }
        out.append(UInt8(ascii: "0"))
        out.append(UInt8(ascii: "x"))
        appendMagnitude(n, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    /// `0x01e2afx-03`: the coefficient, then the base-10 exponent after the
    /// delimiter, both in whole bytes. Go's `formatDecimal`.
    static func formatDecimal(_ d: BigDecimal) -> String {
        var out = [UInt8]()
        if d.coefficient.isNegative {
            out.append(UInt8(ascii: "-"))
        }
        out.append(UInt8(ascii: "0"))
        out.append(UInt8(ascii: "x"))
        appendMagnitude(d.coefficient, into: &out)
        if d.exponent != 0 {
            out.append(ValueSettings.current.decimalExpDelimiter)
            var e = Int64(d.exponent)
            if e < 0 {
                out.append(UInt8(ascii: "-"))
                e = -e
            }
            var started = false
            for shift in stride(from: 24, through: 0, by: -8) {
                let octet = UInt8(truncatingIfNeeded: e >> Int64(shift))
                if octet != 0 || started {
                    Hex.append(octet, to: &out)
                    started = true
                }
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func appendMagnitude(_ n: BigInt, into out: inout [UInt8]) {
        let mag = n.magnitudeBytes
        if mag.isEmpty {
            out.append(UInt8(ascii: "0"))
            return
        }
        for b in mag {
            Hex.append(b, to: &out)
        }
    }
}

extension Number: CustomStringConvertible {
    /// The text Go's `String()` writes: a long in decimal, a double by its
    /// shortest digits without an exponent (`NaN`, `+Inf`, `-Inf`), a big
    /// integer or a decimal in hexadecimal (`0x7b`, `-0x01e2afx-03`).
    public var description: String {
        switch self {
        case .long(let v):
            return String(v)
        case .double(let d):
            return DoubleFormat.plain(d)
        case .bigInt(let b):
            return Number.formatBigInt(b)
        case .decimal(let d):
            return Number.formatDecimal(d)
        }
    }
}

extension Number: Hashable {
    /// The same type and the same canonical bytes.
    public static func == (a: Number, b: Number) -> Bool {
        switch (a, b) {
        case (.long(let x), .long(let y)):
            return x == y
        case (.double(let x), .double(let y)):
            return x.bitPattern == y.bitPattern
        case (.bigInt(let x), .bigInt(let y)):
            return x == y
        case (.decimal(let x), .decimal(let y)):
            return x == y
        default:
            return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .long(let v):
            hasher.combine(0 as UInt8)
            hasher.combine(v)
        case .double(let d):
            hasher.combine(1 as UInt8)
            hasher.combine(d.bitPattern)
        case .bigInt(let b):
            hasher.combine(2 as UInt8)
            hasher.combine(b)
        case .decimal(let d):
            hasher.combine(3 as UInt8)
            hasher.combine(d)
        }
    }
}

extension Number: ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    public init(integerLiteral value: Int64) {
        self = .long(value)
    }

    public init(floatLiteral value: Double) {
        self.init(value)
    }
}
