// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// The shortest decimal digits of a double and the texts made from them.
///
/// The digits are the ones Go's strconv and JavaScript's Number::toString
/// give: the fewest that read back as the same double, and among those the
/// closest to it. Swift's own `description` computes exactly these (the
/// standard library's SwiftDtoa, the same on every platform); this type only
/// takes them apart and writes them in Go's forms. The golden corpus checks the
/// digits against Go's.
enum DoubleFormat {

    /// Digits without leading or trailing zeros: the number is
    /// 0.digits × 10^point.
    struct Digits: Equatable {
        var digits: [UInt8]
        var point: Int

        var count: Int {
            digits.count
        }
    }

    /// The shortest digits of a finite double above zero.
    static func shortest(_ d: Double) -> Digits {
        parse(d.description)
    }

    /// The shortest digits of a finite float above zero: the fewest that read
    /// back as the same float.
    static func shortest(_ f: Float) -> Digits {
        parse(f.description)
    }

    /// Takes apart the text Swift writes for a finite number above zero:
    /// `123.456`, `0.0001`, `1e-05`, `1.5e+20`.
    static func parse(_ text: String) -> Digits {
        var digits = [UInt8]()
        digits.reserveCapacity(20)
        var point = 0
        var sawPoint = false
        var exponent = 0
        var utf8 = text.utf8.makeIterator()
        while let c = utf8.next() {
            if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") {
                digits.append(c)
                if !sawPoint {
                    point += 1
                }
            } else if c == UInt8(ascii: ".") {
                sawPoint = true
            } else if c == UInt8(ascii: "e") || c == UInt8(ascii: "E") {
                var negative = false
                while let e = utf8.next() {
                    if e == UInt8(ascii: "-") {
                        negative = true
                    } else if e >= UInt8(ascii: "0") && e <= UInt8(ascii: "9") {
                        exponent = exponent * 10 + Int(e - UInt8(ascii: "0"))
                    }
                }
                if negative {
                    exponent = -exponent
                }
            }
        }
        point += exponent
        var lead = 0
        while lead < digits.count - 1 && digits[lead] == UInt8(ascii: "0") {
            lead += 1
        }
        var end = digits.count
        while end > lead + 1 && digits[end - 1] == UInt8(ascii: "0") {
            end -= 1
        }
        return Digits(digits: Array(digits[lead..<end]), point: point - lead)
    }

    private static func zeros(_ n: Int, into out: inout [UInt8]) {
        if n > 0 {
            out.append(contentsOf: repeatElement(UInt8(ascii: "0"), count: n))
        }
    }

    /// Go's `strconv.FormatFloat(d, 'f', -1, 64)`: the shortest digits written
    /// out without an exponent, `NaN`, `+Inf` and `-Inf`. It is how a double
    /// prints in `description`.
    static func plain(_ d: Double) -> String {
        if d.isNaN {
            return "NaN"
        }
        if d.isInfinite {
            return d > 0 ? "+Inf" : "-Inf"
        }
        if d == 0 {
            return d.sign == .minus ? "-0" : "0"
        }
        let g = shortest(Swift.abs(d))
        let k = g.count
        var out = [UInt8]()
        out.reserveCapacity(Swift.max(k, Swift.abs(g.point)) + 4)
        if d < 0 {
            out.append(UInt8(ascii: "-"))
        }
        if g.point <= 0 {
            out.append(UInt8(ascii: "0"))
            out.append(UInt8(ascii: "."))
            zeros(-g.point, into: &out)
            out.append(contentsOf: g.digits)
        } else if g.point >= k {
            out.append(contentsOf: g.digits)
            zeros(g.point - k, into: &out)
        } else {
            out.append(contentsOf: g.digits[0..<g.point])
            out.append(UInt8(ascii: "."))
            out.append(contentsOf: g.digits[g.point...])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The shortest text that reads back as the double, in the form
    /// JavaScript's Number.prototype.toString writes: plain digits from 1e-7
    /// to 1e21, an exponent outside. -0 keeps its sign; the non-finite doubles
    /// are `NaN`, `Infinity` and `-Infinity`. Go's `DoubleText`.
    static func text(_ d: Double) -> String {
        if d.isNaN {
            return "NaN"
        }
        if d.isInfinite {
            return d > 0 ? "Infinity" : "-Infinity"
        }
        if d == 0 {
            return d.sign == .minus ? "-0" : "0"
        }
        let g = shortest(Swift.abs(d))
        let k = g.count
        let n = g.point
        var out = [UInt8]()
        out.reserveCapacity(k + 8)
        if d < 0 {
            out.append(UInt8(ascii: "-"))
        }
        if k <= n && n <= 21 {
            out.append(contentsOf: g.digits)
            zeros(n - k, into: &out)
        } else if 0 < n && n <= 21 {
            out.append(contentsOf: g.digits[0..<n])
            out.append(UInt8(ascii: "."))
            out.append(contentsOf: g.digits[n...])
        } else if -6 < n && n <= 0 {
            out.append(UInt8(ascii: "0"))
            out.append(UInt8(ascii: "."))
            zeros(-n, into: &out)
            out.append(contentsOf: g.digits)
        } else {
            out.append(g.digits[0])
            if k > 1 {
                out.append(UInt8(ascii: "."))
                out.append(contentsOf: g.digits[1...])
            }
            out.append(UInt8(ascii: "e"))
            if n - 1 >= 0 {
                out.append(UInt8(ascii: "+"))
            }
            out.append(contentsOf: String(n - 1).utf8)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func integer(_ digits: [UInt8]) -> BigInt {
        BigInt(String(decoding: digits, as: UTF8.self))!
    }

    /// The decimal of the shortest digits, with no trailing zero in its
    /// coefficient: 100.0 is 1e2. A zero of either sign is 0. shopspring's
    /// `NewFromFloat`.
    static func shortestDecimal(_ d: Double) -> BigDecimal {
        if d == 0 {
            return .zero
        }
        return decimal(shortest(Swift.abs(d)), negative: d < 0)
    }

    /// The decimal of the shortest digits of a float.
    static func shortestDecimal(_ f: Float) -> BigDecimal {
        if f == 0 {
            return .zero
        }
        return decimal(shortest(Swift.abs(f)), negative: f < 0)
    }

    private static func decimal(_ g: Digits, negative: Bool) -> BigDecimal {
        let c = integer(g.digits)
        return BigDecimal(coefficient: negative ? -c : c, exponent: Int32(g.point - g.count))
    }

    /// The decimal Go reads from the shortest text of the double in its 'g'
    /// form, which spells an integer below a million out and gives every other
    /// double its shortest digits and an exponent: 100.0 is 100 and 1200000.0
    /// is 12e5. Go's `ExactDecimal` of a double.
    static func exactDecimal(_ d: Double) -> BigDecimal {
        if d == 0 {
            return .zero
        }
        let g = shortest(Swift.abs(d))
        let k = g.count
        let x = g.point - 1
        var c = integer(g.digits)
        var exponent = g.point - k
        if x >= -4 && x < 6 && g.point >= k {
            c = c.timesPow10(g.point - k)
            exponent = 0
        }
        return BigDecimal(coefficient: d < 0 ? -c : c, exponent: Int32(exponent))
    }
}
