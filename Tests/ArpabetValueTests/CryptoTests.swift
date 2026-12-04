// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A generator of the same numbers on every run and platform: SplitMix64.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }

    mutating func bytes(_ n: Int) -> [UInt8] {
        (0..<n).map { _ in UInt8.random(in: 0...255, using: &self) }
    }
}

final class CryptoTests: XCTestCase {

    private static let p = (BigInt(1) << 255) - BigInt(19)

    private static func hex(_ s: String) -> [UInt8] {
        try! Hex.decode(s)
    }

    private static func x25519(_ scalar: String, _ point: String) -> String {
        Hex.encode(X25519.scalarMult(hex(scalar), hex(point)).out)
    }

    // MARK: X25519

    func testX25519VectorsOfRFC7748() {
        XCTAssertEqual("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552",
                       CryptoTests.x25519("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
                                          "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"))
        XCTAssertEqual("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957",
                       CryptoTests.x25519("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d",
                                          "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493"))
    }

    func testX25519IteratedAsRFC7748Tells() {
        var k = CryptoTests.hex("0900000000000000000000000000000000000000000000000000000000000000")
        var u = k
        for i in 1...1000 {
            let out = X25519.scalarMult(k, u).out
            u = k
            k = out
            if i == 1 {
                XCTAssertEqual("422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079", Hex.encode(k))
            }
        }
        XCTAssertEqual("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51", Hex.encode(k))
    }

    func testDiffieHellmanOfRFC7748() throws {
        let alice = CryptoTests.hex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        let bob = CryptoTests.hex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
        let alicePublic = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
        let bobPublic = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"
        XCTAssertEqual(alicePublic, Hex.encode(try Sealer.publicKey(alice)))
        XCTAssertEqual(bobPublic, Hex.encode(try Sealer.publicKey(bob)))
        let shared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
        XCTAssertEqual(shared, CryptoTests.x25519(Hex.encode(alice), bobPublic))
        XCTAssertEqual(shared, CryptoTests.x25519(Hex.encode(bob), alicePublic))
    }

    func testPointsOfSmallOrderGiveZero() {
        let small = [
            "0000000000000000000000000000000000000000000000000000000000000000",
            "0100000000000000000000000000000000000000000000000000000000000000",
            "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
            "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
            "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            // The same points with the bit above the coordinate set.
            "0000000000000000000000000000000000000000000000000000000000000080",
            "0100000000000000000000000000000000000000000000000000000000000080",
            "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
            "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
            "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
        ]
        let scalar = CryptoTests.hex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        for point in small {
            let (out, nonZero) = X25519.scalarMult(scalar, CryptoTests.hex(point))
            XCTAssertFalse(nonZero, point)
            XCTAssertEqual([UInt8](repeating: 0, count: 32), out, point)
        }
    }

    #if canImport(CryptoKit)
    /// CryptoKit computes the same function.
    func testX25519AgreesWithCryptoKit() throws {
        var random = SeededRandom(seed: 20261118)
        for i in 0..<500 {
            let scalar = random.bytes(32)
            var point = random.bytes(32)
            if i % 7 == 0 {
                // The public key of another scalar, as keys are in use.
                point = X25519.scalarBase(point)
            }
            var masked = point
            masked[31] &= 0x7f
            let priv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: scalar)
            let pub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: masked)
            let want = try priv.sharedSecretFromKeyAgreement(with: pub).withUnsafeBytes { Array($0) }
            let (got, nonZero) = X25519.scalarMult(scalar, point)
            XCTAssertTrue(nonZero)
            XCTAssertEqual(want, got, "scalar \(Hex.encode(scalar)) point \(Hex.encode(point))")
            // And the public key is the function of the base point.
            XCTAssertEqual(Array(priv.publicKey.rawRepresentation), try Sealer.publicKey(scalar))
        }
    }

    func testSHA256AgreesWithCryptoKit() {
        var random = SeededRandom(seed: 99)
        for n in 0..<300 {
            let data = random.bytes(n)
            XCTAssertEqual(Array(SHA256.hash(data: data)), SHA256Digest.hash(data), "length \(n)")
        }
        let large = random.bytes(1 << 20)
        XCTAssertEqual(Array(SHA256.hash(data: large)), SHA256Digest.hash(large))
    }
    #endif

    // MARK: The field

    private static func little(_ b: [UInt8]) -> BigInt {
        BigInt(magnitude: Array(b.reversed()), negative: false)
    }

    /// The integer the limbs stand for, which may be negative or above the
    /// modulus.
    private static func number(_ h: [Int64]) -> BigInt {
        var n = BigInt(0)
        for i in 0..<10 {
            n = n + (BigInt(h[i]) << ((51 * i + 1) / 2))
        }
        return n
    }

    private static func mod(_ a: BigInt) -> BigInt {
        let r = a % p
        return r.isNegative ? r + p : r
    }

    private static func canonical(_ h: FieldElement, file: StaticString = #filePath, line: UInt = #line) -> BigInt {
        let n = little(h.bytes)
        XCTAssertTrue(n < p, "not reduced: \(n)", file: file, line: line)
        return n
    }

    /// Limbs as large as the operands of a multiplication get, of either sign.
    private static func limbs(_ random: inout SeededRandom, _ kind: Int) -> [Int64] {
        let bound: Int64 = (1 << 27) + (1 << 19)
        return (0..<10).map { i in
            switch kind {
            case 0:
                return bound
            case 1:
                return -bound
            case 2:
                return i & 1 == 0 ? bound : -bound
            case 3:
                return Bool.random(using: &random) ? bound : -bound
            case 4:
                return Int64.random(in: -1...1, using: &random) // tiny, around zero
            default:
                return Int64.random(in: -bound...bound, using: &random)
            }
        }
    }

    func testFieldArithmeticAgreesWithBigInt() {
        var random = SeededRandom(seed: 7)
        for round in 0..<5000 {
            let f = CryptoTests.limbs(&random, round % 8)
            let g = CryptoTests.limbs(&random, (round / 8) % 8)
            let a = CryptoTests.number(f)
            let b = CryptoTests.number(g)
            let fe = FieldElement(limbs: f)
            let ge = FieldElement(limbs: g)

            let h = fe * ge
            XCTAssertEqual(CryptoTests.mod(a * b), CryptoTests.canonical(h), "mul")
            for limb in h.limbs {
                XCTAssertLessThanOrEqual(Swift.abs(limb), (1 << 26) + (1 << 17), "a product is not carried")
            }
            XCTAssertEqual(CryptoTests.mod(a * a), CryptoTests.canonical(fe.squared()), "sq")
            XCTAssertEqual(CryptoTests.mod(a + b), CryptoTests.canonical(fe + ge), "add")
            XCTAssertEqual(CryptoTests.mod(a - b), CryptoTests.canonical(fe - ge), "sub")
            XCTAssertEqual(CryptoTests.mod(a * BigInt(121665)), CryptoTests.canonical(fe.times121665()), "times 121665")
        }
    }

    func testInversion() {
        var random = SeededRandom(seed: 11)
        for _ in 0..<300 {
            let f = FieldElement(limbs: CryptoTests.limbs(&random, 5)).carried()
            let a = CryptoTests.mod(CryptoTests.number(f.limbs))
            let inverse = f.inverted()
            if a.isZero {
                XCTAssertEqual(BigInt(0), CryptoTests.canonical(inverse))
            } else {
                XCTAssertEqual(BigInt(1), CryptoTests.canonical(f * inverse))
            }
        }
        XCTAssertEqual(BigInt(0), CryptoTests.canonical(FieldElement.zero.inverted()))
    }

    /// Limbs that stand for a number, with random amounts moved between
    /// neighbours.
    private static func split(_ n: BigInt, _ random: inout SeededRandom, _ spread: Int) -> [Int64] {
        var h = [Int64](repeating: 0, count: 10)
        var rest = n
        for i in 0..<9 {
            let width = 26 - (i & 1)
            let unit = BigInt(1) << width
            var (q, r) = rest.quotientAndRemainder(dividingBy: unit)
            if r.isNegative {
                r = r + unit
                q = q - BigInt(1)
            }
            var limb = r.int64Value!
            if spread > 0 {
                // Borrow from, or lend to, the next limb.
                let move = Int64.random(in: Int64(-spread)...Int64(spread), using: &random)
                limb += move << width
                q = q - BigInt(move)
            }
            h[i] = limb
            rest = q
        }
        h[9] = rest.int64Value!
        return h
    }

    /// Every number near a multiple of the modulus, however its limbs are
    /// spread, comes out reduced.
    func testBytesOfAnElementAreTheReducedNumber() {
        var random = SeededRandom(seed: 13)
        let p = CryptoTests.p
        let around = [BigInt(0), p, p << 1, -p, p * BigInt(3), BigInt(1) << 255, BigInt(1) << 256, p * BigInt(-2)]
        for center in around {
            for delta in -40...40 {
                let n = center + BigInt(delta)
                for spread in 0..<6 {
                    let h = CryptoTests.split(n, &random, spread)
                    XCTAssertEqual(n, CryptoTests.number(h))
                    XCTAssertEqual(CryptoTests.mod(n), CryptoTests.canonical(FieldElement(limbs: h)), "bytes of \(n)")
                }
            }
        }
        // And what is read from bytes is the number they are, without the
        // top bit.
        for i in 0..<2000 {
            var b = random.bytes(32)
            if i % 5 == 0 {
                b = [UInt8](repeating: 0xff, count: 32)
                b[0] = UInt8(0xda + i % 40)
            }
            var top = b
            top[31] &= 0x7f
            let h = FieldElement(bytes: b)
            XCTAssertEqual(CryptoTests.little(top), CryptoTests.number(h.limbs))
            XCTAssertEqual(CryptoTests.mod(CryptoTests.little(top)), CryptoTests.canonical(h))
        }
    }

    // MARK: Poly1305

    private static func poly1305(_ key: String, _ message: [UInt8]) -> String {
        let k = hex(key)
        let tag = message.withUnsafeBufferPointer { Poly1305.mac($0, from: 0, count: message.count, key: k) }
        let ok = message.withUnsafeBufferPointer { m in
            tag.withUnsafeBufferPointer { t in Poly1305.verify(tag: t, at: 0, m, from: 0, count: message.count, key: k) }
        }
        XCTAssertTrue(ok)
        return Hex.encode(tag)
    }

    func testPoly1305VectorOfRFC8439() {
        XCTAssertEqual("a8061dc1305136c6c22b8baf0c0127a9",
                       CryptoTests.poly1305("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b",
                                            Array("Cryptographic Forum Research Group".utf8)))
    }

    /// The vectors of RFC 8439 A.3 that push the accumulator past the modulus
    /// and through its carries.
    func testPoly1305AtTheEdgesOfTheModulus() {
        let zeros = "00000000000000000000000000000000"
        let hex = CryptoTests.hex
        // 2^130 - 5 is the modulus: a block of all ones under r = 2 wraps.
        XCTAssertEqual("03000000000000000000000000000000",
                       CryptoTests.poly1305("02000000000000000000000000000000" + zeros, hex("ffffffffffffffffffffffffffffffff")))
        // The pad of all ones added to 2 wraps past 2^128.
        XCTAssertEqual("03000000000000000000000000000000",
                       CryptoTests.poly1305("02000000000000000000000000000000" + "ffffffffffffffffffffffffffffffff",
                                            hex("02000000000000000000000000000000")))
        XCTAssertEqual("05000000000000000000000000000000",
                       CryptoTests.poly1305("01000000000000000000000000000000" + zeros,
                                            hex("ffffffffffffffffffffffffffffffff" + "f0ffffffffffffffffffffffffffffff"
                                                + "11000000000000000000000000000000")))
        XCTAssertEqual("00000000000000000000000000000000",
                       CryptoTests.poly1305("01000000000000000000000000000000" + zeros,
                                            hex("ffffffffffffffffffffffffffffffff" + "fbfefefefefefefefefefefefefefefe"
                                                + "01010101010101010101010101010101")))
        XCTAssertEqual("faffffffffffffffffffffffffffffff",
                       CryptoTests.poly1305("02000000000000000000000000000000" + zeros, hex("fdffffffffffffffffffffffffffffff")))
        XCTAssertEqual("14000000000000005500000000000000",
                       CryptoTests.poly1305("01000000000000000400000000000000" + zeros,
                                            hex("e33594d7505e43b900000000000000003394d7505e4379cd01000000000000000000000000000000"
                                                + "0000000000000000" + "01000000000000000000000000000000")))
        XCTAssertEqual("13000000000000000000000000000000",
                       CryptoTests.poly1305("01000000000000000400000000000000" + zeros,
                                            hex("e33594d7505e43b900000000000000003394d7505e4379cd0100000000000000"
                                                + "00000000000000000000000000000000")))
        // No message at all: the tag is the pad.
        XCTAssertEqual("0102030405060708090a0b0c0d0e0f10",
                       CryptoTests.poly1305("ffffffffffffffffffffffffffffffff" + "0102030405060708090a0b0c0d0e0f10", []))
    }

    func testPoly1305RejectsAnotherTag() {
        let key = CryptoTests.hex("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")
        let message = Array("Cryptographic Forum Research Group".utf8)
        message.withUnsafeBufferPointer { m in
            let tag = Poly1305.mac(m, from: 0, count: m.count, key: key)
            for bit in 0..<128 {
                var other = tag
                other[bit >> 3] ^= UInt8(1 << (bit & 7))
                let ok = other.withUnsafeBufferPointer { Poly1305.verify(tag: $0, at: 0, m, from: 0, count: m.count, key: key) }
                XCTAssertFalse(ok, "bit \(bit)")
            }
        }
    }

    // MARK: SHA-256

    func testSHA256OfFIPS180() {
        XCTAssertEqual("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Hex.encode(SHA256Digest.hash([UInt8]())))
        XCTAssertEqual("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Hex.encode(SHA256Digest.hash(Array("abc".utf8))))
        XCTAssertEqual("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
                       Hex.encode(SHA256Digest.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))))
        XCTAssertEqual("cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0",
                       Hex.encode(SHA256Digest.hash([UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000))))
        // Of the canonical bytes of a value, and the same from any collection.
        let v: Value = ["to": "bob", "amount": 100]
        XCTAssertEqual(SHA256Digest.hash(v.pack()), v.sha256())
        XCTAssertEqual(v.sha256(), SHA256Digest.hash(v.packData()))
        XCTAssertEqual(v.pack().count, v.digest { $0.count })
    }
}
