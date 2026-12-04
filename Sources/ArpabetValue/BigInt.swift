// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// An integer of any size: the number of the format's big integer extension
/// (type 1) and the coefficient of a decimal.
///
/// It is a value: arithmetic gives a new integer and never changes one that
/// is shared. It has what the format needs (the two's-complement bytes of the
/// wire, decimal and hexadecimal text, comparison, the arithmetic of decimals)
/// rather than every operation of a numeric library.
public struct BigInt: Sendable, Hashable, Comparable, CustomStringConvertible, ExpressibleByIntegerLiteral {

    /// The magnitude in 64-bit limbs, least significant first, without
    /// leading zero limbs: zero has none.
    var magnitude: [UInt64]
    /// The sign; never set for zero.
    var negative: Bool

    init(magnitude: [UInt64], negative: Bool) {
        var m = magnitude
        BigInt.normalize(&m)
        self.magnitude = m
        self.negative = negative && !m.isEmpty
    }

    public init(_ value: Int64) {
        if value == 0 {
            self.init(magnitude: [], negative: false)
        } else {
            self.init(magnitude: [value.magnitude], negative: value < 0)
        }
    }

    public init(_ value: Int) {
        self.init(Int64(value))
    }

    public init(_ value: UInt64) {
        self.init(magnitude: value == 0 ? [] : [value], negative: false)
    }

    public init(integerLiteral value: Int64) {
        self.init(value)
    }

    public static let zero = BigInt(magnitude: [], negative: false)
    public static let one = BigInt(Int64(1))

    // MARK: - Bytes

    /// The integer of big-endian bytes of its magnitude.
    public init<C: Collection>(magnitude bytes: C, negative: Bool = false) where C.Element == UInt8 {
        var limbs = [UInt64](repeating: 0, count: (bytes.count + 7) / 8)
        var shift: UInt64 = 0
        var limb = 0
        for b in bytes.reversed() {
            limbs[limb] |= UInt64(b) << shift
            shift += 8
            if shift == 64 {
                shift = 0
                limb += 1
            }
        }
        self.init(magnitude: limbs, negative: negative)
    }

    /// The integer of its two's-complement big-endian bytes, of any length;
    /// no bytes is zero.
    public init<C: Collection>(twosComplement bytes: C) where C.Element == UInt8 {
        guard let first = bytes.first, first & 0x80 != 0 else {
            self.init(magnitude: bytes, negative: false)
            return
        }
        // The magnitude of a negative number is the complement plus one.
        var inverted = bytes.map { ~$0 }
        var i = inverted.count - 1
        while i >= 0 {
            inverted[i] = inverted[i] &+ 1
            if inverted[i] != 0 {
                break
            }
            i -= 1
        }
        self.init(magnitude: inverted, negative: true)
    }

    /// The big-endian bytes of the magnitude, without leading zero bytes:
    /// none for zero. Go's `big.Int.Bytes`.
    public var magnitudeBytes: [UInt8] {
        guard let top = magnitude.last else {
            return []
        }
        let topBytes = (64 - top.leadingZeroBitCount + 7) / 8
        var out = [UInt8]()
        out.reserveCapacity(topBytes + 8 * (magnitude.count - 1))
        for k in stride(from: topBytes - 1, through: 0, by: -1) {
            out.append(UInt8(truncatingIfNeeded: top >> (UInt64(k) * 8)))
        }
        for limb in magnitude.dropLast().reversed() {
            for k in stride(from: 7, through: 0, by: -1) {
                out.append(UInt8(truncatingIfNeeded: limb >> (UInt64(k) * 8)))
            }
        }
        return out
    }

    /// The two's-complement big-endian bytes in the minimal length that still
    /// holds the sign, at least one byte: the payload of the big integer
    /// extension. `java.math.BigInteger.toByteArray()`.
    public var twosComplementBytes: [UInt8] {
        if !negative {
            let mag = magnitudeBytes
            if mag.isEmpty || mag[0] & 0x80 != 0 {
                return [0] + mag
            }
            return mag
        }
        // The complement of magnitude - 1, with a byte of ones for the sign
        // when the top bit is not set.
        var m = BigInt.subtractMagnitudes(magnitude, [1])
        BigInt.normalize(&m)
        var bytes = BigInt(magnitude: m, negative: false).magnitudeBytes
        for i in bytes.indices {
            bytes[i] = ~bytes[i]
        }
        if bytes.isEmpty || bytes[0] & 0x80 == 0 {
            bytes.insert(0xff, at: 0)
        }
        return bytes
    }

    // MARK: - Properties

    /// -1, 0 or 1.
    public var signum: Int {
        magnitude.isEmpty ? 0 : (negative ? -1 : 1)
    }

    public var isZero: Bool {
        magnitude.isEmpty
    }

    public var isNegative: Bool {
        negative
    }

    /// The number of bits of the magnitude: 0 for zero. Go's `BitLen`.
    public var bitLength: Int {
        guard let top = magnitude.last else {
            return 0
        }
        return 64 * magnitude.count - top.leadingZeroBitCount
    }

    /// The integer as an `Int64` when it is within range.
    public var int64Value: Int64? {
        guard magnitude.count <= 1 else {
            return nil
        }
        let m = magnitude.first ?? 0
        if negative {
            return m <= UInt64(Int64.max) + 1 ? Int64(truncatingIfNeeded: 0 &- m) : nil
        }
        return m <= UInt64(Int64.max) ? Int64(m) : nil
    }

    /// The integer as a `UInt64` when it is within range.
    public var uint64Value: UInt64? {
        guard !negative, magnitude.count <= 1 else {
            return nil
        }
        return magnitude.first ?? 0
    }

    /// The low 64 bits of the magnitude with the sign applied, wrapping: Go's
    /// `big.Int.Int64` of any integer.
    var truncatedInt64: Int64 {
        let low = Int64(truncatingIfNeeded: magnitude.first ?? 0)
        return negative ? 0 &- low : low
    }

    /// The low 64 bits of the two's complement of the integer.
    var lowBits: UInt64 {
        let low = magnitude.first ?? 0
        return negative ? 0 &- low : low
    }

    // MARK: - Comparison

    public static func == (a: BigInt, b: BigInt) -> Bool {
        a.negative == b.negative && a.magnitude == b.magnitude
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(negative)
        hasher.combine(magnitude)
    }

    public static func < (a: BigInt, b: BigInt) -> Bool {
        compare(a, b) < 0
    }

    static func compare(_ a: BigInt, _ b: BigInt) -> Int {
        if a.negative != b.negative {
            return a.negative ? -1 : 1
        }
        let c = compareMagnitudes(a.magnitude, b.magnitude)
        return a.negative ? -c : c
    }

    // MARK: - Arithmetic

    public static prefix func - (a: BigInt) -> BigInt {
        BigInt(magnitude: a.magnitude, negative: !a.negative)
    }

    public var magnitudeValue: BigInt {
        BigInt(magnitude: magnitude, negative: false)
    }

    public static func + (a: BigInt, b: BigInt) -> BigInt {
        if a.negative == b.negative {
            return BigInt(magnitude: addMagnitudes(a.magnitude, b.magnitude), negative: a.negative)
        }
        let c = compareMagnitudes(a.magnitude, b.magnitude)
        if c == 0 {
            return .zero
        }
        if c > 0 {
            return BigInt(magnitude: subtractMagnitudes(a.magnitude, b.magnitude), negative: a.negative)
        }
        return BigInt(magnitude: subtractMagnitudes(b.magnitude, a.magnitude), negative: b.negative)
    }

    public static func - (a: BigInt, b: BigInt) -> BigInt {
        a + (-b)
    }

    public static func * (a: BigInt, b: BigInt) -> BigInt {
        if a.isZero || b.isZero {
            return .zero
        }
        return BigInt(magnitude: multiplyMagnitudes(a.magnitude, b.magnitude), negative: a.negative != b.negative)
    }

    public static func += (a: inout BigInt, b: BigInt) {
        a = a + b
    }

    public static func -= (a: inout BigInt, b: BigInt) {
        a = a - b
    }

    public static func *= (a: inout BigInt, b: BigInt) {
        a = a * b
    }

    /// The quotient rounded toward zero and the remainder, which has the sign
    /// of the dividend: Go's `QuoRem`.
    public func quotientAndRemainder(dividingBy divisor: BigInt) -> (quotient: BigInt, remainder: BigInt) {
        precondition(!divisor.isZero, "division by zero")
        let (q, r) = BigInt.divideMagnitudes(magnitude, divisor.magnitude)
        return (BigInt(magnitude: q, negative: negative != divisor.negative), BigInt(magnitude: r, negative: negative))
    }

    public static func / (a: BigInt, b: BigInt) -> BigInt {
        a.quotientAndRemainder(dividingBy: b).quotient
    }

    public static func % (a: BigInt, b: BigInt) -> BigInt {
        a.quotientAndRemainder(dividingBy: b).remainder
    }

    public static func << (a: BigInt, bits: Int) -> BigInt {
        if bits < 0 {
            return a >> -bits
        }
        return BigInt(magnitude: shiftLeft(a.magnitude, bits), negative: a.negative)
    }

    /// The magnitude shifted right, with the sign: rounds toward zero.
    public static func >> (a: BigInt, bits: Int) -> BigInt {
        if bits < 0 {
            return a << -bits
        }
        return BigInt(magnitude: shiftRight(a.magnitude, bits), negative: a.negative)
    }

    /// 10 to the power, which is at least 0.
    public static func pow10(_ n: Int) -> BigInt {
        precondition(n >= 0)
        if n < smallPowers.count {
            return BigInt(smallPowers[n])
        }
        // 10^n = 5^n × 2^n.
        var result: [UInt64] = [1]
        var base: [UInt64] = [5]
        var e = n
        while e > 0 {
            if e & 1 == 1 {
                result = multiplyMagnitudes(result, base)
            }
            e >>= 1
            if e > 0 {
                base = multiplyMagnitudes(base, base)
            }
        }
        return BigInt(magnitude: shiftLeft(result, n), negative: false)
    }

    static let smallPowers: [UInt64] = {
        var p: [UInt64] = [1]
        for _ in 1...19 {
            p.append(p.last! * 10)
        }
        return p
    }()

    /// The integer times 10^n, which is at least 0.
    func timesPow10(_ n: Int) -> BigInt {
        if n == 0 || isZero {
            return self
        }
        if n < BigInt.smallPowers.count {
            return BigInt(magnitude: BigInt.multiplySmall(magnitude, BigInt.smallPowers[n]), negative: negative)
        }
        return self * BigInt.pow10(n)
    }

    /// Reports whether 10^n divides the integer.
    func isDivisible(byPow10 n: Int) -> Bool {
        if n <= 0 || isZero {
            return true
        }
        // A multiple of 10^n has at least n trailing zero bits.
        var zeros = 0
        for limb in magnitude {
            if limb == 0 {
                zeros += 64
            } else {
                zeros += limb.trailingZeroBitCount
                break
            }
        }
        if zeros < n {
            return false
        }
        return quotientAndRemainder(dividingBy: BigInt.pow10(n)).remainder.isZero
    }

    // MARK: - Text

    /// The decimal digits, with a minus sign when negative.
    public var description: String {
        if isZero {
            return "0"
        }
        // Chunks of 19 digits, least significant first.
        var chunks = [UInt64]()
        var m = magnitude
        let ten19: UInt64 = 10_000_000_000_000_000_000
        while !m.isEmpty {
            let r = BigInt.divideSmallInPlace(&m, ten19)
            chunks.append(r)
        }
        var out = negative ? "-" : ""
        out += String(chunks.last!)
        for chunk in chunks.dropLast().reversed() {
            let s = String(chunk)
            out += String(repeating: "0", count: 19 - s.count) + s
        }
        return out
    }

    /// Parses an integer in decimal (radix 10) or hexadecimal (radix 16): an
    /// optional sign and at least one digit, nothing else.
    public init?<S: StringProtocol>(_ text: S, radix: Int = 10) {
        precondition(radix == 10 || radix == 16, "radix must be 10 or 16")
        var utf8 = Substring(text).utf8[...]
        var negative = false
        if let c = utf8.first, c == UInt8(ascii: "-") || c == UInt8(ascii: "+") {
            negative = c == UInt8(ascii: "-")
            utf8 = utf8.dropFirst()
        }
        guard !utf8.isEmpty else {
            return nil
        }
        var limbs: [UInt64] = []
        if radix == 16 {
            var digits = [UInt8]()
            digits.reserveCapacity(utf8.count)
            for c in utf8 {
                guard let d = Hex.digit(c) else {
                    return nil
                }
                digits.append(d)
            }
            limbs = [UInt64](repeating: 0, count: (digits.count + 15) / 16)
            var shift: UInt64 = 0
            var limb = 0
            for d in digits.reversed() {
                limbs[limb] |= UInt64(d) << shift
                shift += 4
                if shift == 64 {
                    shift = 0
                    limb += 1
                }
            }
        } else {
            var chunk: UInt64 = 0
            var chunkDigits = 0
            for c in utf8 {
                guard c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") else {
                    return nil
                }
                chunk = chunk * 10 + UInt64(c - UInt8(ascii: "0"))
                chunkDigits += 1
                if chunkDigits == 19 {
                    limbs = BigInt.multiplyAddSmall(limbs, BigInt.smallPowers[19], chunk)
                    chunk = 0
                    chunkDigits = 0
                }
            }
            if chunkDigits > 0 {
                limbs = BigInt.multiplyAddSmall(limbs, BigInt.smallPowers[chunkDigits], chunk)
            }
        }
        self.init(magnitude: limbs, negative: negative)
    }

    // MARK: - Floating point

    /// The nearest double, a tie to the even one; ±infinity beyond the range.
    /// Go's `big.Float.SetInt(x).Float64()`.
    public var doubleValue: Double {
        BigInt.roundToFloat(magnitude: magnitude, binaryExponent: 0, sticky: false, negative: negative, format: .double)
    }

    /// The integer of a finite double without its fraction, rounded toward
    /// zero. Go's `big.Float.SetFloat64(d).Int(nil)`.
    init(truncating d: Double) {
        precondition(d.isFinite)
        let a = Swift.abs(d)
        if a < 1 {
            self = .zero
            return
        }
        let bits = a.bitPattern
        let exponent = Int((bits >> 52) & 0x7ff) - 1075
        let mantissa = (bits & 0xf_ffff_ffff_ffff) | (1 << 52)
        let m = BigInt(mantissa)
        let r = exponent >= 0 ? m << exponent : m >> -exponent
        self = d < 0 ? -r : r
    }

    // MARK: - Magnitudes

    static func normalize(_ m: inout [UInt64]) {
        while let last = m.last, last == 0 {
            m.removeLast()
        }
    }

    static func compareMagnitudes(_ a: [UInt64], _ b: [UInt64]) -> Int {
        if a.count != b.count {
            return a.count < b.count ? -1 : 1
        }
        var i = a.count - 1
        while i >= 0 {
            if a[i] != b[i] {
                return a[i] < b[i] ? -1 : 1
            }
            i -= 1
        }
        return 0
    }

    static func addMagnitudes(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let (long, short) = a.count >= b.count ? (a, b) : (b, a)
        var out = long
        var carry: UInt64 = 0
        for i in 0..<long.count {
            let (s1, o1) = out[i].addingReportingOverflow(i < short.count ? short[i] : 0)
            let (s2, o2) = s1.addingReportingOverflow(carry)
            out[i] = s2
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
            if carry == 0 && i >= short.count {
                break
            }
        }
        if carry != 0 {
            out.append(carry)
        }
        return out
    }

    /// a - b, where a >= b.
    static func subtractMagnitudes(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let (d1, o1) = out[i].subtractingReportingOverflow(i < b.count ? b[i] : 0)
            let (d2, o2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
            if borrow == 0 && i >= b.count {
                break
            }
        }
        normalize(&out)
        return out
    }

    static func multiplyMagnitudes(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        if a.isEmpty || b.isEmpty {
            return []
        }
        if a.count == 1 {
            return multiplySmall(b, a[0])
        }
        if b.count == 1 {
            return multiplySmall(a, b[0])
        }
        if a.count >= karatsubaThreshold && b.count >= karatsubaThreshold {
            return karatsuba(a, b)
        }
        var out = [UInt64](repeating: 0, count: a.count + b.count)
        for i in 0..<a.count {
            var carry: UInt64 = 0
            let ai = a[i]
            if ai == 0 {
                continue
            }
            for j in 0..<b.count {
                let (hi, lo) = ai.multipliedFullWidth(by: b[j])
                let (s1, o1) = lo.addingReportingOverflow(out[i + j])
                let (s2, o2) = s1.addingReportingOverflow(carry)
                out[i + j] = s2
                carry = hi &+ (o1 ? 1 : 0) &+ (o2 ? 1 : 0)
            }
            out[i + b.count] = carry
        }
        normalize(&out)
        return out
    }

    static let karatsubaThreshold = 48

    private static func karatsuba(_ a: [UInt64], _ b: [UInt64]) -> [UInt64] {
        let half = (max(a.count, b.count) + 1) / 2
        func split(_ x: [UInt64]) -> ([UInt64], [UInt64]) {
            if x.count <= half {
                return (x, [])
            }
            var low = Array(x[0..<half])
            normalize(&low)
            return (low, Array(x[half...]))
        }
        let (a0, a1) = split(a)
        let (b0, b1) = split(b)
        let z0 = multiplyMagnitudes(a0, b0)
        let z2 = multiplyMagnitudes(a1, b1)
        let z1 = subtractMagnitudes(
            subtractMagnitudes(multiplyMagnitudes(addMagnitudes(a0, a1), addMagnitudes(b0, b1)), z0), z2)
        var out = [UInt64](repeating: 0, count: a.count + b.count + 1)
        func addInto(_ x: [UInt64], at offset: Int) {
            var carry: UInt64 = 0
            var i = 0
            while i < x.count || carry != 0 {
                let (s1, o1) = out[offset + i].addingReportingOverflow(i < x.count ? x[i] : 0)
                let (s2, o2) = s1.addingReportingOverflow(carry)
                out[offset + i] = s2
                carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
                i += 1
            }
        }
        addInto(z0, at: 0)
        addInto(z1, at: half)
        addInto(z2, at: 2 * half)
        normalize(&out)
        return out
    }

    static func multiplySmall(_ a: [UInt64], _ k: UInt64) -> [UInt64] {
        multiplyAddSmall(a, k, 0)
    }

    /// a × k + add.
    static func multiplyAddSmall(_ a: [UInt64], _ k: UInt64, _ add: UInt64) -> [UInt64] {
        var out = [UInt64]()
        out.reserveCapacity(a.count + 1)
        var carry = add
        for limb in a {
            let (hi, lo) = limb.multipliedFullWidth(by: k)
            let (s, o) = lo.addingReportingOverflow(carry)
            out.append(s)
            carry = hi &+ (o ? 1 : 0)
        }
        if carry != 0 {
            out.append(carry)
        }
        normalize(&out)
        return out
    }

    /// Divides in place by a small divisor and returns the remainder.
    static func divideSmallInPlace(_ a: inout [UInt64], _ d: UInt64) -> UInt64 {
        var r: UInt64 = 0
        var i = a.count - 1
        while i >= 0 {
            let (q, rem) = d.dividingFullWidth((r, a[i]))
            a[i] = q
            r = rem
            i -= 1
        }
        normalize(&a)
        return r
    }

    static func shiftLeft(_ a: [UInt64], _ bits: Int) -> [UInt64] {
        if a.isEmpty || bits == 0 {
            return a
        }
        let limbs = bits / 64
        let shift = UInt64(bits % 64)
        var out = [UInt64](repeating: 0, count: limbs)
        out.reserveCapacity(limbs + a.count + 1)
        if shift == 0 {
            out.append(contentsOf: a)
            return out
        }
        var carry: UInt64 = 0
        for limb in a {
            out.append((limb << shift) | carry)
            carry = limb >> (64 - shift)
        }
        if carry != 0 {
            out.append(carry)
        }
        return out
    }

    static func shiftRight(_ a: [UInt64], _ bits: Int) -> [UInt64] {
        let limbs = bits / 64
        if limbs >= a.count {
            return []
        }
        let shift = UInt64(bits % 64)
        var out = Array(a[limbs...])
        if shift != 0 {
            for i in 0..<out.count {
                let high = i + 1 < out.count ? out[i + 1] << (64 - shift) : 0
                out[i] = (out[i] >> shift) | high
            }
        }
        normalize(&out)
        return out
    }

    /// Reports whether any of the low bits of the magnitude is set.
    static func hasBits(_ a: [UInt64], below bits: Int) -> Bool {
        let limbs = bits / 64
        for i in 0..<min(limbs, a.count) where a[i] != 0 {
            return true
        }
        let rest = bits % 64
        if rest != 0 && limbs < a.count {
            return a[limbs] & ((1 << UInt64(rest)) - 1) != 0
        }
        return false
    }

    /// Long division of magnitudes: Knuth's algorithm D on 64-bit limbs.
    static func divideMagnitudes(_ u: [UInt64], _ v: [UInt64]) -> (quotient: [UInt64], remainder: [UInt64]) {
        precondition(!v.isEmpty, "division by zero")
        if compareMagnitudes(u, v) < 0 {
            return ([], u)
        }
        if v.count == 1 {
            var q = u
            let r = divideSmallInPlace(&q, v[0])
            return (q, r == 0 ? [] : [r])
        }
        let s = v[v.count - 1].leadingZeroBitCount
        let vn = shiftLeft(v, s)
        var un = shiftLeft(u, s)
        while un.count < u.count + 1 {
            un.append(0)
        }
        let n = vn.count
        let m = un.count - n - 1
        var q = [UInt64](repeating: 0, count: m + 1)
        let vTop = vn[n - 1]
        let vNext = vn[n - 2]
        var j = m
        while j >= 0 {
            var qhat: UInt64
            var rhat: UInt64
            var rhatOverflow = false
            if un[j + n] >= vTop {
                qhat = UInt64.max
                let (r, o) = un[j + n - 1].addingReportingOverflow(vTop)
                rhat = r
                rhatOverflow = o
            } else {
                (qhat, rhat) = vTop.dividingFullWidth((un[j + n], un[j + n - 1]))
            }
            while !rhatOverflow {
                let (ph, pl) = qhat.multipliedFullWidth(by: vNext)
                if ph > rhat || (ph == rhat && pl > un[j + n - 2]) {
                    qhat &-= 1
                    let (r, o) = rhat.addingReportingOverflow(vTop)
                    rhat = r
                    rhatOverflow = o
                } else {
                    break
                }
            }
            // un[j...j+n] -= qhat × vn
            var borrow: UInt64 = 0
            var carry: UInt64 = 0
            for i in 0..<n {
                let (ph, pl) = qhat.multipliedFullWidth(by: vn[i])
                let (p, c) = pl.addingReportingOverflow(carry)
                carry = ph &+ (c ? 1 : 0)
                let (d1, b1) = un[i + j].subtractingReportingOverflow(p)
                let (d2, b2) = d1.subtractingReportingOverflow(borrow)
                un[i + j] = d2
                borrow = (b1 ? 1 : 0) + (b2 ? 1 : 0)
            }
            let (d1, b1) = un[j + n].subtractingReportingOverflow(carry)
            let (d2, b2) = d1.subtractingReportingOverflow(borrow)
            un[j + n] = d2
            if b1 || b2 {
                // qhat was one too large: add vn back.
                qhat &-= 1
                var c: UInt64 = 0
                for i in 0..<n {
                    let (s1, o1) = un[i + j].addingReportingOverflow(vn[i])
                    let (s2, o2) = s1.addingReportingOverflow(c)
                    un[i + j] = s2
                    c = (o1 ? 1 : 0) + (o2 ? 1 : 0)
                }
                un[j + n] = un[j + n] &+ c
            }
            q[j] = qhat
            j -= 1
        }
        normalize(&q)
        var r = Array(un[0..<n])
        normalize(&r)
        return (q, shiftRight(r, s))
    }

    // MARK: - Rounding to binary floating point

    struct FloatFormat {
        /// Bits of the significand, the leading one included.
        let precision: Int
        /// The exponent of the smallest normal number.
        let minExponent: Int
        /// The exponent of the largest finite number.
        let maxExponent: Int

        static let double = FloatFormat(precision: 53, minExponent: -1022, maxExponent: 1023)
        static let float = FloatFormat(precision: 24, minExponent: -126, maxExponent: 127)
    }

    /// The nearest floating-point number of the format to
    /// magnitude × 2^binaryExponent, a tie to the even one, where `sticky`
    /// says that the exact number is a little above that. The result is a
    /// double that holds a number of the format exactly.
    static func roundToFloat(magnitude: [UInt64], binaryExponent: Int, sticky: Bool, negative: Bool,
                             format: FloatFormat) -> Double {
        let bitLength = magnitude.isEmpty ? 0 : 64 * magnitude.count - magnitude[magnitude.count - 1].leadingZeroBitCount
        if bitLength == 0 {
            return negative ? -0.0 : 0.0
        }
        // Keep the top 64 bits and fold the rest into the sticky bit.
        var m: UInt64
        var e = binaryExponent
        var st = sticky
        if bitLength > 64 {
            let drop = bitLength - 64
            m = shiftRight(magnitude, drop).first ?? 0
            st = st || hasBits(magnitude, below: drop)
            e += drop
        } else {
            m = magnitude[0]
        }
        let msb = 63 - m.leadingZeroBitCount
        let top = msb + e // the number is in [2^top, 2^(top+1))
        if top > format.maxExponent {
            return negative ? -.infinity : .infinity
        }
        // The weight of the last bit that is kept.
        let lsb = max(top - (format.precision - 1), format.minExponent - (format.precision - 1))
        let shift = lsb - e
        if shift <= 0 {
            // Every bit is kept: the number is exact, and a sticky fraction
            // below it is less than half of its last bit.
            let r = Double(sign: .plus, exponent: e, significand: Double(m))
            return negative ? -r : r
        }
        var kept: UInt64
        if shift >= 64 {
            // Below the last bit: at most half of it, or more when exactly
            // half and a little more.
            let up = shift == 64 && (m > 1 << 63 || (m == 1 << 63 && st))
            kept = up ? 1 : 0
        } else {
            kept = m >> UInt64(shift)
            let dropped = m & ((1 << UInt64(shift)) - 1)
            let half: UInt64 = 1 << UInt64(shift - 1)
            if dropped > half || (dropped == half && (st || kept & 1 == 1)) {
                kept += 1
            }
        }
        var r = Double(sign: .plus, exponent: lsb, significand: Double(kept))
        if r > format.largestFinite {
            r = .infinity
        }
        return negative ? -r : r
    }
}

extension BigInt.FloatFormat {
    var largestFinite: Double {
        precision == 53 ? Double.greatestFiniteMagnitude : Double(Float.greatestFiniteMagnitude)
    }
}

extension BigInt: Codable {
    /// Another encoder than this library's writes the decimal text.
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let text = try c.decode(String.self)
        guard let n = BigInt(text) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an integer: \(text)")
        }
        self = n
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
