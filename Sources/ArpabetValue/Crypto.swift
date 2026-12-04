// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

// The primitives of a NaCl box, which is what the Go implementation's Seal and
// Unseal use (golang.org/x/crypto/nacl/box): X25519, XSalsa20 and Poly1305,
// and SHA-256 for digests. They are written here, in Swift alone, so that the
// library needs no other package on any platform and seals to every public key
// Go seals to; none of them branches on, or indexes by, a secret.

// MARK: - X25519

/// X25519, the Diffie-Hellman function of RFC 7748 on Curve25519.
enum X25519 {

    static let length = 32

    /// The u-coordinate of `scalar` times the point of u-coordinate `point`,
    /// both 32 bytes; the scalar is clamped as the RFC tells. `nonZero` is
    /// whether the result is other than zero: zero is what a point of small
    /// order gives whatever the scalar, so it is no secret.
    static func scalarMult(_ scalar: [UInt8], _ point: [UInt8]) -> (out: [UInt8], nonZero: Bool) {
        precondition(scalar.count == length && point.count == length)
        var e = scalar
        e[0] &= 248
        e[31] &= 127
        e[31] |= 64
        let x1 = FieldElement(bytes: point)
        var x2 = FieldElement.one
        var z2 = FieldElement.zero
        var x3 = x1
        var z3 = FieldElement.one
        var swap: Int64 = 0
        for i in stride(from: 254, through: 0, by: -1) {
            let bit = Int64((e[i >> 3] >> UInt8(i & 7)) & 1)
            swap ^= bit
            FieldElement.cswap(&x2, &x3, swap)
            FieldElement.cswap(&z2, &z3, swap)
            swap = bit
            let a = x2 + z2
            let aa = a.squared()
            let b = x2 - z2
            let bb = b.squared()
            let c = x3 + z3
            let d = x3 - z3
            let da = d * a
            let cb = c * b
            x3 = (da + cb).squared()
            z3 = x1 * (da - cb).squared()
            x2 = aa * bb
            let ee = aa - bb
            z2 = ee * (aa + ee.times121665())
        }
        FieldElement.cswap(&x2, &x3, swap)
        FieldElement.cswap(&z2, &z3, swap)
        let out = (x2 * z2.inverted()).bytes
        for i in e.indices {
            e[i] = 0
        }
        var any: UInt8 = 0
        for b in out {
            any |= b
        }
        return (out, any != 0)
    }

    /// The public key of a private key: the scalar times the base point,
    /// whose u-coordinate is 9.
    static func scalarBase(_ scalar: [UInt8]) -> [UInt8] {
        var base = [UInt8](repeating: 0, count: length)
        base[0] = 9
        return scalarMult(scalar, base).out
    }
}

/// An element of the field of integers modulo 2^255 - 19, as ten limbs: limb
/// i weighs 2^ceil(25.5 i), so the limbs are 26 and 25 bits wide in turn. A
/// limb may be negative and wider than its width; what the arithmetic needs is
/// that the limbs of the operands of a multiplication are below 2^27.4 in
/// magnitude, which holds for a sum or a difference of two products, the only
/// operands the ladder has.
struct FieldElement {
    var h0, h1, h2, h3, h4, h5, h6, h7, h8, h9: Int64

    static let zero = FieldElement(limbs: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    static let one = FieldElement(limbs: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0])

    init(h0: Int64, h1: Int64, h2: Int64, h3: Int64, h4: Int64, h5: Int64, h6: Int64, h7: Int64, h8: Int64, h9: Int64) {
        (self.h0, self.h1, self.h2, self.h3, self.h4) = (h0, h1, h2, h3, h4)
        (self.h5, self.h6, self.h7, self.h8, self.h9) = (h5, h6, h7, h8, h9)
    }

    init(limbs h: [Int64]) {
        (h0, h1, h2, h3, h4, h5, h6, h7, h8, h9) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9])
    }

    var limbs: [Int64] {
        [h0, h1, h2, h3, h4, h5, h6, h7, h8, h9]
    }

    /// Reads the low 255 bits of 32 little-endian bytes; the top bit is not
    /// part of a coordinate.
    init(bytes s: [UInt8]) {
        var h = [Int64](repeating: 0, count: 10)
        var acc: UInt64 = 0
        var bits = 0
        var at = 0
        for i in 0..<10 {
            let width = 26 - (i & 1)
            while bits < width {
                acc |= UInt64(s[at]) << UInt64(bits)
                at += 1
                bits += 8
            }
            h[i] = Int64(acc & ((1 << UInt64(width)) - 1))
            acc >>= UInt64(width)
            bits -= width
        }
        self.init(limbs: h)
    }

    /// The one representative below 2^255 - 19, as 32 little-endian bytes.
    var bytes: [UInt8] {
        // Three rounds leave every limb within its width, whatever the sign
        // the element came with: a round takes the multiple of 2^255 above
        // the limbs, or the one below when they are negative, and puts back
        // 19 times as much, which is the same number modulo 2^255 - 19.
        var t = self.carried().carried().carried().limbs
        // Now 0 <= t < 2^255, and t - (2^255 - 19) is the answer when it is
        // not negative: that is when adding 19 carries out of the top limb.
        var u = t
        u[0] &+= 19
        var c: Int64 = 0
        for i in 0..<10 {
            let width = Int64(26 - (i & 1))
            u[i] &+= c
            c = u[i] >> width
            u[i] &-= c << width
        }
        let mask = 0 &- c
        for i in 0..<10 {
            t[i] ^= mask & (t[i] ^ u[i])
        }
        var out = [UInt8](repeating: 0, count: 32)
        var acc: UInt64 = 0
        var bits = 0
        var at = 0
        for i in 0..<10 {
            acc |= UInt64(bitPattern: t[i]) << UInt64(bits)
            bits += 26 - (i & 1)
            while bits >= 8 {
                out[at] = UInt8(truncatingIfNeeded: acc)
                at += 1
                acc >>= 8
                bits -= 8
            }
        }
        out[at] = UInt8(truncatingIfNeeded: acc)
        return out
    }

    static func + (f: FieldElement, g: FieldElement) -> FieldElement {
        FieldElement(h0: f.h0 &+ g.h0, h1: f.h1 &+ g.h1, h2: f.h2 &+ g.h2, h3: f.h3 &+ g.h3, h4: f.h4 &+ g.h4,
                     h5: f.h5 &+ g.h5, h6: f.h6 &+ g.h6, h7: f.h7 &+ g.h7, h8: f.h8 &+ g.h8, h9: f.h9 &+ g.h9)
    }

    static func - (f: FieldElement, g: FieldElement) -> FieldElement {
        FieldElement(h0: f.h0 &- g.h0, h1: f.h1 &- g.h1, h2: f.h2 &- g.h2, h3: f.h3 &- g.h3, h4: f.h4 &- g.h4,
                     h5: f.h5 &- g.h5, h6: f.h6 &- g.h6, h7: f.h7 &- g.h7, h8: f.h8 &- g.h8, h9: f.h9 &- g.h9)
    }

    /// Exchanges two elements when `bit` is 1 and leaves them when it is 0,
    /// in the same time.
    static func cswap(_ f: inout FieldElement, _ g: inout FieldElement, _ bit: Int64) {
        let mask = 0 &- bit
        var x: Int64
        x = mask & (f.h0 ^ g.h0); f.h0 ^= x; g.h0 ^= x
        x = mask & (f.h1 ^ g.h1); f.h1 ^= x; g.h1 ^= x
        x = mask & (f.h2 ^ g.h2); f.h2 ^= x; g.h2 ^= x
        x = mask & (f.h3 ^ g.h3); f.h3 ^= x; g.h3 ^= x
        x = mask & (f.h4 ^ g.h4); f.h4 ^= x; g.h4 ^= x
        x = mask & (f.h5 ^ g.h5); f.h5 ^= x; g.h5 ^= x
        x = mask & (f.h6 ^ g.h6); f.h6 ^= x; g.h6 ^= x
        x = mask & (f.h7 ^ g.h7); f.h7 ^= x; g.h7 ^= x
        x = mask & (f.h8 ^ g.h8); f.h8 ^= x; g.h8 ^= x
        x = mask & (f.h9 ^ g.h9); f.h9 ^= x; g.h9 ^= x
    }

    func carried() -> FieldElement {
        FieldElement.carry(h0, h1, h2, h3, h4, h5, h6, h7, h8, h9)
    }

    /// The element with the limbs h0 to h9, each brought within its width;
    /// the second limb alone may end a little outside, by the carry of what
    /// the top limb gave back to the first.
    static func carry(_ h0: Int64, _ h1: Int64, _ h2: Int64, _ h3: Int64, _ h4: Int64,
                      _ h5: Int64, _ h6: Int64, _ h7: Int64, _ h8: Int64, _ h9: Int64) -> FieldElement {
        var (h0, h1, h2, h3, h4, h5, h6, h7, h8, h9) = (h0, h1, h2, h3, h4, h5, h6, h7, h8, h9)
        var c: Int64
        c = h0 >> 26; h1 &+= c; h0 &-= c << 26
        c = h1 >> 25; h2 &+= c; h1 &-= c << 25
        c = h2 >> 26; h3 &+= c; h2 &-= c << 26
        c = h3 >> 25; h4 &+= c; h3 &-= c << 25
        c = h4 >> 26; h5 &+= c; h4 &-= c << 26
        c = h5 >> 25; h6 &+= c; h5 &-= c << 25
        c = h6 >> 26; h7 &+= c; h6 &-= c << 26
        c = h7 >> 25; h8 &+= c; h7 &-= c << 25
        c = h8 >> 26; h9 &+= c; h8 &-= c << 26
        c = h9 >> 25; h0 &+= 19 &* c; h9 &-= c << 25 // 2^255 is 19
        c = h0 >> 26; h1 &+= c; h0 &-= c << 26
        return FieldElement(h0: h0, h1: h1, h2: h2, h3: h3, h4: h4, h5: h5, h6: h6, h7: h7, h8: h8, h9: h9)
    }

    /// f g. The product of limb i and limb j belongs to limb i + j, twice when
    /// both are odd (their weights are half a bit above 2^25.5 each), and to
    /// limb i + j - 10 times 19 when i + j passes the tenth.
    static func * (f: FieldElement, g: FieldElement) -> FieldElement {
        let (f0, f1, f2, f3, f4, f5, f6, f7, f8, f9) = (f.h0, f.h1, f.h2, f.h3, f.h4, f.h5, f.h6, f.h7, f.h8, f.h9)
        let (g0, g1, g2, g3, g4, g5, g6, g7, g8, g9) = (g.h0, g.h1, g.h2, g.h3, g.h4, g.h5, g.h6, g.h7, g.h8, g.h9)
        let g1_19: Int64 = 19 &* g1, g2_19: Int64 = 19 &* g2, g3_19: Int64 = 19 &* g3
        let g4_19: Int64 = 19 &* g4, g5_19: Int64 = 19 &* g5, g6_19: Int64 = 19 &* g6
        let g7_19: Int64 = 19 &* g7, g8_19: Int64 = 19 &* g8, g9_19: Int64 = 19 &* g9
        let f1_2: Int64 = 2 &* f1, f3_2: Int64 = 2 &* f3, f5_2: Int64 = 2 &* f5
        let f7_2: Int64 = 2 &* f7, f9_2: Int64 = 2 &* f9

        var h0: Int64 = f0 &* g0
        h0 &+= f1_2 &* g9_19; h0 &+= f2 &* g8_19; h0 &+= f3_2 &* g7_19; h0 &+= f4 &* g6_19
        h0 &+= f5_2 &* g5_19; h0 &+= f6 &* g4_19; h0 &+= f7_2 &* g3_19; h0 &+= f8 &* g2_19; h0 &+= f9_2 &* g1_19
        var h1: Int64 = f0 &* g1
        h1 &+= f1 &* g0; h1 &+= f2 &* g9_19; h1 &+= f3 &* g8_19; h1 &+= f4 &* g7_19
        h1 &+= f5 &* g6_19; h1 &+= f6 &* g5_19; h1 &+= f7 &* g4_19; h1 &+= f8 &* g3_19; h1 &+= f9 &* g2_19
        var h2: Int64 = f0 &* g2
        h2 &+= f1_2 &* g1; h2 &+= f2 &* g0; h2 &+= f3_2 &* g9_19; h2 &+= f4 &* g8_19
        h2 &+= f5_2 &* g7_19; h2 &+= f6 &* g6_19; h2 &+= f7_2 &* g5_19; h2 &+= f8 &* g4_19; h2 &+= f9_2 &* g3_19
        var h3: Int64 = f0 &* g3
        h3 &+= f1 &* g2; h3 &+= f2 &* g1; h3 &+= f3 &* g0; h3 &+= f4 &* g9_19
        h3 &+= f5 &* g8_19; h3 &+= f6 &* g7_19; h3 &+= f7 &* g6_19; h3 &+= f8 &* g5_19; h3 &+= f9 &* g4_19
        var h4: Int64 = f0 &* g4
        h4 &+= f1_2 &* g3; h4 &+= f2 &* g2; h4 &+= f3_2 &* g1; h4 &+= f4 &* g0
        h4 &+= f5_2 &* g9_19; h4 &+= f6 &* g8_19; h4 &+= f7_2 &* g7_19; h4 &+= f8 &* g6_19; h4 &+= f9_2 &* g5_19
        var h5: Int64 = f0 &* g5
        h5 &+= f1 &* g4; h5 &+= f2 &* g3; h5 &+= f3 &* g2; h5 &+= f4 &* g1
        h5 &+= f5 &* g0; h5 &+= f6 &* g9_19; h5 &+= f7 &* g8_19; h5 &+= f8 &* g7_19; h5 &+= f9 &* g6_19
        var h6: Int64 = f0 &* g6
        h6 &+= f1_2 &* g5; h6 &+= f2 &* g4; h6 &+= f3_2 &* g3; h6 &+= f4 &* g2
        h6 &+= f5_2 &* g1; h6 &+= f6 &* g0; h6 &+= f7_2 &* g9_19; h6 &+= f8 &* g8_19; h6 &+= f9_2 &* g7_19
        var h7: Int64 = f0 &* g7
        h7 &+= f1 &* g6; h7 &+= f2 &* g5; h7 &+= f3 &* g4; h7 &+= f4 &* g3
        h7 &+= f5 &* g2; h7 &+= f6 &* g1; h7 &+= f7 &* g0; h7 &+= f8 &* g9_19; h7 &+= f9 &* g8_19
        var h8: Int64 = f0 &* g8
        h8 &+= f1_2 &* g7; h8 &+= f2 &* g6; h8 &+= f3_2 &* g5; h8 &+= f4 &* g4
        h8 &+= f5_2 &* g3; h8 &+= f6 &* g2; h8 &+= f7_2 &* g1; h8 &+= f8 &* g0; h8 &+= f9_2 &* g9_19
        var h9: Int64 = f0 &* g9
        h9 &+= f1 &* g8; h9 &+= f2 &* g7; h9 &+= f3 &* g6; h9 &+= f4 &* g5
        h9 &+= f5 &* g4; h9 &+= f6 &* g3; h9 &+= f7 &* g2; h9 &+= f8 &* g1; h9 &+= f9 &* g0
        return carry(h0, h1, h2, h3, h4, h5, h6, h7, h8, h9)
    }

    /// f f, with the products that come twice taken once.
    func squared() -> FieldElement {
        let (f0, f1, f2, f3, f4, f5, f6, f7, f8, f9) = (h0, h1, h2, h3, h4, h5, h6, h7, h8, h9)
        let f0_2: Int64 = 2 &* f0, f1_2: Int64 = 2 &* f1, f2_2: Int64 = 2 &* f2, f3_2: Int64 = 2 &* f3
        let f4_2: Int64 = 2 &* f4, f5_2: Int64 = 2 &* f5, f6_2: Int64 = 2 &* f6, f7_2: Int64 = 2 &* f7
        let f8_2: Int64 = 2 &* f8
        let f5_38: Int64 = 38 &* f5, f6_19: Int64 = 19 &* f6, f7_19: Int64 = 19 &* f7, f7_38: Int64 = 38 &* f7
        let f8_19: Int64 = 19 &* f8, f9_19: Int64 = 19 &* f9, f9_38: Int64 = 38 &* f9

        var h0: Int64 = f0 &* f0
        h0 &+= f1_2 &* f9_38; h0 &+= f2_2 &* f8_19; h0 &+= f3_2 &* f7_38; h0 &+= f4_2 &* f6_19; h0 &+= f5 &* f5_38
        var h1: Int64 = f0_2 &* f1
        h1 &+= f2_2 &* f9_19; h1 &+= f3_2 &* f8_19; h1 &+= f4_2 &* f7_19; h1 &+= f5_2 &* f6_19
        var h2: Int64 = f0_2 &* f2
        h2 &+= f1 &* f1_2; h2 &+= f3_2 &* f9_38; h2 &+= f4_2 &* f8_19; h2 &+= f5_2 &* f7_38; h2 &+= f6 &* f6_19
        var h3: Int64 = f0_2 &* f3
        h3 &+= f1_2 &* f2; h3 &+= f4_2 &* f9_19; h3 &+= f5_2 &* f8_19; h3 &+= f6_2 &* f7_19
        var h4: Int64 = f0_2 &* f4
        h4 &+= f1_2 &* f3_2; h4 &+= f2 &* f2; h4 &+= f5_2 &* f9_38; h4 &+= f6_2 &* f8_19; h4 &+= f7 &* f7_38
        var h5: Int64 = f0_2 &* f5
        h5 &+= f1_2 &* f4; h5 &+= f2_2 &* f3; h5 &+= f6_2 &* f9_19; h5 &+= f7_2 &* f8_19
        var h6: Int64 = f0_2 &* f6
        h6 &+= f1_2 &* f5_2; h6 &+= f2_2 &* f4; h6 &+= f3 &* f3_2; h6 &+= f7_2 &* f9_38; h6 &+= f8 &* f8_19
        var h7: Int64 = f0_2 &* f7
        h7 &+= f1_2 &* f6; h7 &+= f2_2 &* f5; h7 &+= f3_2 &* f4; h7 &+= f8_2 &* f9_19
        var h8: Int64 = f0_2 &* f8
        h8 &+= f1_2 &* f7_2; h8 &+= f2_2 &* f6; h8 &+= f3_2 &* f5_2; h8 &+= f4 &* f4; h8 &+= f9 &* f9_38
        var h9: Int64 = f0_2 &* f9
        h9 &+= f1_2 &* f8; h9 &+= f2_2 &* f7; h9 &+= f3_2 &* f6; h9 &+= f4_2 &* f5
        return FieldElement.carry(h0, h1, h2, h3, h4, h5, h6, h7, h8, h9)
    }

    func squared(times: Int) -> FieldElement {
        var h = squared()
        for _ in 1..<times {
            h = h.squared()
        }
        return h
    }

    /// 121665 f, the constant (486662 - 2) / 4 of the curve.
    func times121665() -> FieldElement {
        let k: Int64 = 121665
        return FieldElement.carry(h0 &* k, h1 &* k, h2 &* k, h3 &* k, h4 &* k, h5 &* k, h6 &* k, h7 &* k, h8 &* k, h9 &* k)
    }

    /// z^(2^255 - 21), which is 1 / z; 0 stays 0.
    func inverted() -> FieldElement {
        let z = self
        var t0 = z.squared()          // 2
        var t1 = t0.squared(times: 2) // 8
        t1 = z * t1                   // 9
        t0 = t0 * t1                  // 11
        var t2 = t0.squared()         // 22
        t1 = t1 * t2                  // 31 = 2^5 - 1
        t2 = t1.squared(times: 5)
        t1 = t2 * t1                  // 2^10 - 1
        t2 = t1.squared(times: 10)
        t2 = t2 * t1                  // 2^20 - 1
        var t3 = t2.squared(times: 20)
        t2 = t3 * t2                  // 2^40 - 1
        t2 = t2.squared(times: 10)
        t1 = t2 * t1                  // 2^50 - 1
        t2 = t1.squared(times: 50)
        t2 = t2 * t1                  // 2^100 - 1
        t3 = t2.squared(times: 100)
        t2 = t3 * t2                  // 2^200 - 1
        t2 = t2.squared(times: 50)
        t1 = t2 * t1                  // 2^250 - 1
        t1 = t1.squared(times: 5)     // 2^255 - 32
        return t1 * t0                // 2^255 - 21
    }
}

// MARK: - Salsa20

/// The Salsa20 stream cipher with 20 rounds and a 256-bit key, and HSalsa20,
/// the function that derives a key from a key and 16 more bytes; XSalsa20,
/// the cipher of a NaCl box, is the one after the other.
enum Salsa20 {

    static let blockLength = 64

    // "expand 32-byte k"
    private static let sigma0: UInt32 = 0x61707865
    private static let sigma1: UInt32 = 0x3320646e
    private static let sigma2: UInt32 = 0x79622d32
    private static let sigma3: UInt32 = 0x6b206574

    @inline(__always)
    static func le32<C: RandomAccessCollection>(_ b: C, _ at: Int) -> UInt32 where C.Element == UInt8, C.Index == Int {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }

    @inline(__always)
    static func put32(_ v: UInt32, _ out: inout [UInt8], _ at: Int) {
        out[at] = UInt8(truncatingIfNeeded: v)
        out[at + 1] = UInt8(truncatingIfNeeded: v >> 8)
        out[at + 2] = UInt8(truncatingIfNeeded: v >> 16)
        out[at + 3] = UInt8(truncatingIfNeeded: v >> 24)
    }

    /// The eight words of a 32-byte key.
    static func keyWords<C: RandomAccessCollection>(_ key: C) -> [UInt32] where C.Element == UInt8, C.Index == Int {
        let s = key.startIndex
        return (0..<8).map { le32(key, s + 4 * $0) }
    }

    @inline(__always)
    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        x &<< n | x &>> (32 &- n)
    }

    /// The 16 words the rounds leave from the state of a key and four words of
    /// input (a nonce and a block counter, for the cipher); with
    /// `feedForward`, each plus the word it started as, which is a block of
    /// the stream.
    static func core(_ k: [UInt32], _ i0: UInt32, _ i1: UInt32, _ i2: UInt32, _ i3: UInt32,
                     feedForward: Bool, into out: inout [UInt32]) {
        let j0 = sigma0, j1 = k[0], j2 = k[1], j3 = k[2], j4 = k[3], j5 = sigma1
        let j6 = i0, j7 = i1, j8 = i2, j9 = i3
        let j10 = sigma2, j11 = k[4], j12 = k[5], j13 = k[6], j14 = k[7], j15 = sigma3
        var (x0, x1, x2, x3, x4, x5, x6, x7) = (j0, j1, j2, j3, j4, j5, j6, j7)
        var (x8, x9, x10, x11, x12, x13, x14, x15) = (j8, j9, j10, j11, j12, j13, j14, j15)
        for _ in 0..<10 {
            x4 ^= rotl(x0 &+ x12, 7)
            x8 ^= rotl(x4 &+ x0, 9)
            x12 ^= rotl(x8 &+ x4, 13)
            x0 ^= rotl(x12 &+ x8, 18)
            x9 ^= rotl(x5 &+ x1, 7)
            x13 ^= rotl(x9 &+ x5, 9)
            x1 ^= rotl(x13 &+ x9, 13)
            x5 ^= rotl(x1 &+ x13, 18)
            x14 ^= rotl(x10 &+ x6, 7)
            x2 ^= rotl(x14 &+ x10, 9)
            x6 ^= rotl(x2 &+ x14, 13)
            x10 ^= rotl(x6 &+ x2, 18)
            x3 ^= rotl(x15 &+ x11, 7)
            x7 ^= rotl(x3 &+ x15, 9)
            x11 ^= rotl(x7 &+ x3, 13)
            x15 ^= rotl(x11 &+ x7, 18)
            x1 ^= rotl(x0 &+ x3, 7)
            x2 ^= rotl(x1 &+ x0, 9)
            x3 ^= rotl(x2 &+ x1, 13)
            x0 ^= rotl(x3 &+ x2, 18)
            x6 ^= rotl(x5 &+ x4, 7)
            x7 ^= rotl(x6 &+ x5, 9)
            x4 ^= rotl(x7 &+ x6, 13)
            x5 ^= rotl(x4 &+ x7, 18)
            x11 ^= rotl(x10 &+ x9, 7)
            x8 ^= rotl(x11 &+ x10, 9)
            x9 ^= rotl(x8 &+ x11, 13)
            x10 ^= rotl(x9 &+ x8, 18)
            x12 ^= rotl(x15 &+ x14, 7)
            x13 ^= rotl(x12 &+ x15, 9)
            x14 ^= rotl(x13 &+ x12, 13)
            x15 ^= rotl(x14 &+ x13, 18)
        }
        if feedForward {
            x0 &+= j0; x1 &+= j1; x2 &+= j2; x3 &+= j3; x4 &+= j4; x5 &+= j5; x6 &+= j6; x7 &+= j7
            x8 &+= j8; x9 &+= j9; x10 &+= j10; x11 &+= j11; x12 &+= j12; x13 &+= j13; x14 &+= j14; x15 &+= j15
        }
        out[0] = x0; out[1] = x1; out[2] = x2; out[3] = x3; out[4] = x4; out[5] = x5; out[6] = x6; out[7] = x7
        out[8] = x8; out[9] = x9; out[10] = x10; out[11] = x11; out[12] = x12; out[13] = x13; out[14] = x14; out[15] = x15
    }

    /// The 32-byte key HSalsa20 derives from a 32-byte key and 16 bytes of
    /// input.
    static func hsalsa20<K, I>(key: K, input: I) -> [UInt8]
        where K: RandomAccessCollection, K.Element == UInt8, K.Index == Int,
              I: RandomAccessCollection, I.Element == UInt8, I.Index == Int {
        let s = input.startIndex
        var x = [UInt32](repeating: 0, count: 16)
        core(keyWords(key), le32(input, s), le32(input, s + 4), le32(input, s + 8), le32(input, s + 12),
             feedForward: false, into: &x)
        var out = [UInt8](repeating: 0, count: 32)
        for (i, w) in [x[0], x[5], x[10], x[15], x[6], x[7], x[8], x[9]].enumerated() {
            put32(w, &out, 4 * i)
        }
        for i in x.indices {
            x[i] = 0
        }
        return out
    }

    /// Block `counter` of the stream of a key and 8 bytes of nonce: 64 bytes.
    static func block<N>(key: [UInt32], nonce: N, counter: UInt64) -> [UInt8]
        where N: RandomAccessCollection, N.Element == UInt8, N.Index == Int {
        var x = [UInt32](repeating: 0, count: 16)
        let s = nonce.startIndex
        core(key, le32(nonce, s), le32(nonce, s + 4), UInt32(truncatingIfNeeded: counter), UInt32(truncatingIfNeeded: counter >> 32),
             feedForward: true, into: &x)
        var out = [UInt8](repeating: 0, count: blockLength)
        for i in 0..<16 {
            put32(x[i], &out, 4 * i)
        }
        return out
    }

    /// XORs `count` bytes of `input` from `inputOffset` with the stream of a
    /// key and 8 bytes of nonce, from the start of block `counter` on, and
    /// writes them to `out` from `outOffset`.
    static func xor<N>(_ out: inout [UInt8], at outOffset: Int, _ input: UnsafeBufferPointer<UInt8>, from inputOffset: Int,
                       count: Int, key: [UInt32], nonce: N, counter: UInt64)
        where N: RandomAccessCollection, N.Element == UInt8, N.Index == Int {
        guard count > 0 else {
            return
        }
        let s = nonce.startIndex
        let n0 = le32(nonce, s), n1 = le32(nonce, s + 4)
        var x = [UInt32](repeating: 0, count: 16)
        var counter = counter
        var done = 0
        out.withUnsafeMutableBufferPointer { o in
            while done < count {
                core(key, n0, n1, UInt32(truncatingIfNeeded: counter), UInt32(truncatingIfNeeded: counter >> 32),
                     feedForward: true, into: &x)
                let n = Swift.min(count - done, blockLength)
                for i in 0..<n {
                    let w = x[i >> 2] >> (UInt32(i & 3) << 3)
                    o[outOffset + done + i] = input[inputOffset + done + i] ^ UInt8(truncatingIfNeeded: w)
                }
                done += n
                counter &+= 1
            }
        }
        for i in x.indices {
            x[i] = 0
        }
    }
}

// MARK: - Poly1305

/// The Poly1305 one-time authenticator: a 16-byte tag of a message under a
/// 32-byte key that authenticates one message only. The accumulator and the
/// multiplier are five limbs of 26 bits, so that a product and the sum of
/// five of them fit in 64 bits.
enum Poly1305 {

    static let tagLength = 16
    private static let mask: UInt64 = 0x3ffffff

    @inline(__always)
    private static func le32<C: RandomAccessCollection>(_ b: C, _ at: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
        UInt64(b[at]) | UInt64(b[at + 1]) << 8 | UInt64(b[at + 2]) << 16 | UInt64(b[at + 3]) << 24
    }

    /// The tag of `count` bytes of `m` from `offset` under a 32-byte key.
    static func mac<K>(_ m: UnsafeBufferPointer<UInt8>, from offset: Int, count: Int, key: K) -> [UInt8]
        where K: RandomAccessCollection, K.Element == UInt8, K.Index == Int {
        let k = key.startIndex
        // The multiplier r is the first half of the key with 22 bits cleared.
        let r0 = le32(key, k) & 0x3ffffff
        let r1 = (le32(key, k + 3) >> 2) & 0x3ffff03
        let r2 = (le32(key, k + 6) >> 4) & 0x3ffc0ff
        let r3 = (le32(key, k + 9) >> 6) & 0x3f03fff
        let r4 = (le32(key, k + 12) >> 8) & 0x00fffff
        let s1 = r1 &* 5, s2 = r2 &* 5, s3 = r3 &* 5, s4 = r4 &* 5
        var h0: UInt64 = 0, h1: UInt64 = 0, h2: UInt64 = 0, h3: UInt64 = 0, h4: UInt64 = 0
        var last = [UInt8](repeating: 0, count: 16)
        var at = offset
        var left = count
        while left > 0 {
            let b0, b1, b2, b3, b4: UInt64
            let high: UInt64
            if left >= 16 {
                b0 = le32(m, at); b1 = le32(m, at + 3); b2 = le32(m, at + 6); b3 = le32(m, at + 9); b4 = le32(m, at + 12)
                high = 1 << 24 // the bit above the 16 bytes of a whole block
                at += 16
                left -= 16
            } else {
                // What is left, a 1 byte after it, and zeros.
                for i in 0..<left {
                    last[i] = m[at + i]
                }
                last[left] = 1
                b0 = le32(last, 0); b1 = le32(last, 3); b2 = le32(last, 6); b3 = le32(last, 9); b4 = le32(last, 12)
                high = 0
                left = 0
            }
            h0 &+= b0 & mask
            h1 &+= (b1 >> 2) & mask
            h2 &+= (b2 >> 4) & mask
            h3 &+= (b3 >> 6) & mask
            h4 &+= (b4 >> 8) | high
            // h *= r, modulo 2^130 - 5: a product that reaches 2^130 comes
            // back times 5.
            var d0 = h0 &* r0; d0 &+= h1 &* s4; d0 &+= h2 &* s3; d0 &+= h3 &* s2; d0 &+= h4 &* s1
            var d1 = h0 &* r1; d1 &+= h1 &* r0; d1 &+= h2 &* s4; d1 &+= h3 &* s3; d1 &+= h4 &* s2
            var d2 = h0 &* r2; d2 &+= h1 &* r1; d2 &+= h2 &* r0; d2 &+= h3 &* s4; d2 &+= h4 &* s3
            var d3 = h0 &* r3; d3 &+= h1 &* r2; d3 &+= h2 &* r1; d3 &+= h3 &* r0; d3 &+= h4 &* s4
            var d4 = h0 &* r4; d4 &+= h1 &* r3; d4 &+= h2 &* r2; d4 &+= h3 &* r1; d4 &+= h4 &* r0
            var c = d0 >> 26
            h0 = d0 & mask
            d1 &+= c
            c = d1 >> 26
            h1 = d1 & mask
            d2 &+= c
            c = d2 >> 26
            h2 = d2 & mask
            d3 &+= c
            c = d3 >> 26
            h3 = d3 & mask
            d4 &+= c
            c = d4 >> 26
            h4 = d4 & mask
            h0 &+= c &* 5
            c = h0 >> 26
            h0 &= mask
            h1 &+= c
        }
        for i in last.indices {
            last[i] = 0
        }
        // Carry h through.
        var c = h1 >> 26
        h1 &= mask
        h2 &+= c
        c = h2 >> 26
        h2 &= mask
        h3 &+= c
        c = h3 >> 26
        h3 &= mask
        h4 &+= c
        c = h4 >> 26
        h4 &= mask
        h0 &+= c &* 5
        c = h0 >> 26
        h0 &= mask
        h1 &+= c
        // g = h - (2^130 - 5), which is h + 5 - 2^130.
        var g0 = h0 &+ 5
        c = g0 >> 26
        g0 &= mask
        var g1 = h1 &+ c
        c = g1 >> 26
        g1 &= mask
        var g2 = h2 &+ c
        c = g2 >> 26
        g2 &= mask
        var g3 = h3 &+ c
        c = g3 >> 26
        g3 &= mask
        let g4 = h4 &+ c &- (1 << 26)
        // Take g when it is not negative, which is when h was not below the
        // modulus.
        let take = (g4 >> 63) &- 1
        let keep = ~take
        h0 = (h0 & keep) | (g0 & take)
        h1 = (h1 & keep) | (g1 & take)
        h2 = (h2 & keep) | (g2 & take)
        h3 = (h3 & keep) | (g3 & take)
        h4 = (h4 & keep) | (g4 & take)
        // The low 128 bits of h, plus the second half of the key.
        var out = [UInt8](repeating: 0, count: tagLength)
        var f = ((h0 | (h1 << 26)) & 0xffffffff) &+ le32(key, k + 16)
        Salsa20.put32(UInt32(truncatingIfNeeded: f), &out, 0)
        f = (((h1 >> 6) | (h2 << 20)) & 0xffffffff) &+ le32(key, k + 20) &+ (f >> 32)
        Salsa20.put32(UInt32(truncatingIfNeeded: f), &out, 4)
        f = (((h2 >> 12) | (h3 << 14)) & 0xffffffff) &+ le32(key, k + 24) &+ (f >> 32)
        Salsa20.put32(UInt32(truncatingIfNeeded: f), &out, 8)
        f = (((h3 >> 18) | (h4 << 8)) & 0xffffffff) &+ le32(key, k + 28) &+ (f >> 32)
        Salsa20.put32(UInt32(truncatingIfNeeded: f), &out, 12)
        return out
    }

    /// Reports whether the 16 bytes of the tag from `tagOffset` are the tag
    /// of the message, in a time that does not depend on where they differ.
    static func verify<K>(tag: UnsafeBufferPointer<UInt8>, at tagOffset: Int, _ m: UnsafeBufferPointer<UInt8>,
                          from offset: Int, count: Int, key: K) -> Bool
        where K: RandomAccessCollection, K.Element == UInt8, K.Index == Int {
        let want = mac(m, from: offset, count: count, key: key)
        var diff: UInt8 = 0
        for i in 0..<tagLength {
            diff |= want[i] ^ tag[tagOffset + i]
        }
        return diff == 0
    }
}

// MARK: - SHA-256

/// SHA-256 of FIPS 180-4.
enum SHA256Digest {

    static let length = 32

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private static let initial: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        x &>> n | x &<< (32 &- n)
    }

    /// The digest of the bytes.
    static func hash<C: Collection>(_ data: C) -> [UInt8] where C.Element == UInt8 {
        if let d = data.withContiguousStorageIfAvailable({ hash(buffer: $0) }) {
            return d
        }
        return Array(data).withUnsafeBufferPointer { hash(buffer: $0) }
    }

    static func hash(buffer data: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var h = initial
        var w = [UInt32](repeating: 0, count: 64)
        let whole = data.count / 64
        for b in 0..<whole {
            compress(&h, &w, data, 64 * b)
        }
        // The rest, a 1 bit, zeros and the length in bits: one block or two.
        var tail = [UInt8](repeating: 0, count: data.count % 64 < 56 ? 64 : 128)
        let rest = data.count % 64
        for i in 0..<rest {
            tail[i] = data[64 * whole + i]
        }
        tail[rest] = 0x80
        let bits = UInt64(data.count) &* 8
        for i in 0..<8 {
            tail[tail.count - 1 - i] = UInt8(truncatingIfNeeded: bits >> (8 * UInt64(i)))
        }
        tail.withUnsafeBufferPointer { t in
            for b in 0..<(t.count / 64) {
                compress(&h, &w, t, 64 * b)
            }
        }
        var out = [UInt8](repeating: 0, count: length)
        for i in 0..<8 {
            out[4 * i] = UInt8(truncatingIfNeeded: h[i] >> 24)
            out[4 * i + 1] = UInt8(truncatingIfNeeded: h[i] >> 16)
            out[4 * i + 2] = UInt8(truncatingIfNeeded: h[i] >> 8)
            out[4 * i + 3] = UInt8(truncatingIfNeeded: h[i])
        }
        return out
    }

    private static func compress(_ h: inout [UInt32], _ w: inout [UInt32], _ p: UnsafeBufferPointer<UInt8>, _ at: Int) {
        for i in 0..<16 {
            let j = at + 4 * i
            w[i] = UInt32(p[j]) << 24 | UInt32(p[j + 1]) << 16 | UInt32(p[j + 2]) << 8 | UInt32(p[j + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj
            hh = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
        }
        h[0] &+= a
        h[1] &+= b
        h[2] &+= c
        h[3] &+= d
        h[4] &+= e
        h[5] &+= f
        h[6] &+= g
        h[7] &+= hh
    }
}
