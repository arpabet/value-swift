// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

final class SealerTests: XCTestCase {

    // The keys of RFC 7748.
    static let alice = try! Hex.decode("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
    static let alicePublic = try! Hex.decode("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
    static let bob = try! Hex.decode("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
    static let bobPublic = try! Hex.decode("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")

    static let message: Value = ["to": "bob", "amount": 100, "memo": .binary([1, 2, 3])]

    func testWhatOneSealsTheOtherOpens() throws {
        let (alice, alicePublic, bob, bobPublic, message) = (Self.alice, Self.alicePublic, Self.bob, Self.bobPublic, Self.message)
        let sealed = try message.seal(to: bobPublic, from: alice)
        XCTAssertEqual(message.pack().count + Sealer.overhead, sealed.count)
        XCTAssertEqual(message, try Value.unseal(sealed, from: alicePublic, to: bob))
        // The two pairs of keys agree on one key: the writer opens its own.
        XCTAssertEqual(message, try Value.unseal(sealed, from: bobPublic, to: alice))

        let toBob = try Sealer(publicKey: bobPublic, privateKey: alice)
        let toAlice = try Sealer(publicKey: alicePublic, privateKey: bob)
        XCTAssertEqual(message, try toAlice.unseal(toBob.seal(message)))
        XCTAssertEqual(message, try toBob.unseal(toAlice.seal(message)))
        XCTAssertEqual(message, try toAlice.unseal(sealed))
        XCTAssertEqual(.null, try toAlice.unseal(toBob.seal(.null)))
        // From Data as well.
        XCTAssertEqual(message, try Value.unseal(Data(sealed), from: Data(alicePublic), to: Data(bob)))

        // A nonce of its own every time: the same value never seals to the
        // same bytes.
        XCTAssertNotEqual(toBob.seal(message), toBob.seal(message))
        // Nothing of the value shows.
        let plain = message.pack()
        let again = toBob.seal(message)
        var same = 0
        for i in plain.indices where plain[i] == again[Sealer.overhead + i] {
            same += 1
        }
        XCTAssertLessThan(same, plain.count / 2, "sealed bytes look like the value")
    }

    func testAnythingAlteredDoesNotOpen() throws {
        let toAlice = try Sealer(publicKey: Self.alicePublic, privateKey: Self.bob)
        let sealed = try Self.message.seal(to: Self.bobPublic, from: Self.alice)
        for i in sealed.indices {
            for bit in stride(from: 0, to: 8, by: 3) {
                var altered = sealed
                altered[i] ^= UInt8(1 << bit)
                XCTAssertThrowsError(try toAlice.unseal(altered), "byte \(i)") { e in
                    XCTAssertEqual(ValueError(.unseal, "unseal error"), e as? ValueError)
                }
            }
        }
        for n in 0..<sealed.count {
            let cut = Array(sealed[0..<n])
            XCTAssertThrowsError(try toAlice.unseal(cut), "length \(n)")
            XCTAssertThrowsError(try toAlice.unsealBytes(cut), "length \(n)")
        }
        XCTAssertThrowsError(try toAlice.unseal(sealed + [0]))

        // Other keys.
        let eve = Sealer.newPrivateKey()
        XCTAssertThrowsError(try Value.unseal(sealed, from: Self.alicePublic, to: eve))
        XCTAssertThrowsError(try Value.unseal(sealed, from: Sealer.publicKey(eve), to: Self.bob))
        XCTAssertThrowsError(try Value.unseal(sealed, from: Self.alicePublic, to: Self.alice))
    }

    func testKeys() throws {
        XCTAssertEqual(32, Sealer.keyLength)
        XCTAssertNotEqual(Sealer.newPrivateKey(), Sealer.newPrivateKey())
        XCTAssertEqual(32, Sealer.newPrivateKey().count)
        XCTAssertEqual(Self.alicePublic, try Sealer.publicKey(Self.alice))

        // The bits of a private key that the agreement sets itself do not
        // matter.
        var other = Self.alice
        other[0] ^= 7
        other[31] ^= 0x80
        XCTAssertEqual(Self.alicePublic, try Sealer.publicKey(other))

        for length in [0, 1, 31, 33, 64] {
            let wrong = [UInt8](repeating: 0, count: length)
            for attempt in [
                { _ = try Sealer.publicKey(wrong) },
                { _ = try Sealer(publicKey: wrong, privateKey: Self.alice) },
                { _ = try Sealer(publicKey: Self.bobPublic, privateKey: wrong) },
                { _ = try Self.message.seal(to: wrong, from: Self.alice) },
                { _ = try Value.unseal([UInt8](repeating: 0, count: 60), from: wrong, to: Self.bob) },
            ] as [() throws -> Void] {
                XCTAssertThrowsError(try attempt(), "length \(length)") { e in
                    XCTAssertEqual(.argument, (e as? ValueError)?.code)
                }
            }
        }
    }

    /// Any 32 bytes are taken as a public key, as NaCl and the Go
    /// implementation take them. A few of them are nobody's: every private key
    /// agrees with one of them on the same key, so what is sealed to it anyone
    /// opens.
    func testAPublicKeyIsNotJudged() throws {
        let eve = Sealer.newPrivateKey()
        for nobody in [
            "0000000000000000000000000000000000000000000000000000000000000000",
            "0100000000000000000000000000000000000000000000000000000000000000",
            "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
            "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
            "ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
            "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
        ] {
            let key = try Hex.decode(nobody)
            let sealed = try Self.message.seal(to: key, from: Self.alice)
            XCTAssertEqual(Self.message, try Value.unseal(sealed, from: key, to: eve), nobody)
        }
        // A key that somebody has is another matter.
        let sealed = try Self.message.seal(to: Self.bobPublic, from: Self.alice)
        XCTAssertThrowsError(try Value.unseal(sealed, from: Self.bobPublic, to: eve))
        XCTAssertThrowsError(try Value.unseal(sealed, from: Self.alicePublic, to: eve))
    }

    func testBytesThatAreNotAValue() throws {
        let toBob = try Sealer(publicKey: Self.bobPublic, privateKey: Self.alice)
        let toAlice = try Sealer(publicKey: Self.alicePublic, privateKey: Self.bob)

        // A value sealed is its canonical bytes sealed.
        XCTAssertEqual(Self.message.pack(), try toAlice.unsealBytes(toBob.seal(Self.message)))
        XCTAssertEqual(Self.message, try toAlice.unseal(toBob.sealBytes(Self.message.pack())))

        // No bytes at all seal and open; they are not a value.
        let empty = toBob.sealBytes([UInt8]())
        XCTAssertEqual(Sealer.overhead, empty.count)
        XCTAssertEqual([], try toAlice.unsealBytes(empty))
        XCTAssertThrowsError(try toAlice.unseal(empty))
        // Nor is every authentic message one.
        XCTAssertThrowsError(try toAlice.unseal(toBob.sealBytes([0x92, 1])))
        // As when unpacking, what follows the first value is not looked at.
        XCTAssertEqual(1, try toAlice.unseal(toBob.sealBytes([1, 0xff])))

        // Every length around the blocks of the cipher and of the tag.
        for n in 0..<200 {
            let plain = (0..<n).map { UInt8(truncatingIfNeeded: $0 * 31 + n) }
            XCTAssertEqual(plain, try toAlice.unsealBytes(toBob.sealBytes(plain)), "length \(n)")
        }
        let large = [UInt8](repeating: 0x5a, count: 1 << 20)
        XCTAssertEqual(large, try toAlice.unsealBytes(toBob.sealBytes(large)))
    }

    func testTheLimitsOfDecodingApplyToWhatIsOpened() throws {
        let deep: Value = [[[1]]]
        let sealed = try deep.seal(to: Self.bobPublic, from: Self.alice)
        var limits = Limits.default
        limits.maxDepth = 3
        XCTAssertEqual(deep, try Value.unseal(sealed, from: Self.alicePublic, to: Self.bob, limits: limits))
        limits.maxDepth = 2
        XCTAssertThrowsError(try Value.unseal(sealed, from: Self.alicePublic, to: Self.bob, limits: limits))
        XCTAssertThrowsError(try Sealer(publicKey: Self.alicePublic, privateKey: Self.bob).unseal(sealed, limits: limits))
    }

    func testASealerIsSharedBetweenThreads() throws {
        let toBob = try Sealer(publicKey: Self.bobPublic, privateKey: Self.alice)
        let toAlice = try Sealer(publicKey: Self.alicePublic, privateKey: Self.bob)
        let failures = Counter()
        DispatchQueue.concurrentPerform(iterations: 8) { thread in
            for i in 0..<300 {
                let v: Value = [Value(thread), Value(i), Value(String(repeating: "x", count: i % 97))]
                if (try? toAlice.unseal(toBob.seal(v))) != v {
                    failures.increment()
                }
            }
        }
        XCTAssertEqual(0, failures.value)
    }
}

/// A count shared between threads.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
