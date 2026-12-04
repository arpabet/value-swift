// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// Hostile and corrupt input: limits, truncation, random bytes, depth.
final class HardeningTests: XCTestCase {

    /// Runs a closure on a thread with the stack a secondary thread gets on
    /// Apple platforms: 512 KiB.
    static func onSecondaryThreadStack(_ body: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            body()
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
    }

    /// A value whose innermost element is at the depth, lists and maps in
    /// turn, built without recursion. It has no number, which canonical JSON
    /// would wrap one level deeper.
    static func nested(_ depth: Int, leaf: Value = true) -> Value {
        var v = leaf
        for i in 0..<depth {
            v = i % 2 == 0 ? [v, "a"] : ["k": v, "z": "x"]
        }
        return v
    }

    private static func code(_ attempt: () throws -> Any) -> ValueError.Code? {
        do {
            _ = try attempt()
            return nil
        } catch let e as ValueError {
            return e.code
        } catch {
            return nil
        }
    }

    // MARK: Depth

    /// A value as deep as the default limit allows is decoded, packed,
    /// compared, hashed, printed and released on a secondary thread, in a
    /// debug build too: the walks over it keep their lists and maps on a
    /// stack of their own.
    func testAValueAsDeepAsTheLimitIsSafeOnASecondaryThread() {
        let failures = Counter()
        let check: @Sendable (Bool, String) -> Void = { ok, what in
            if !ok {
                print("failed: \(what)")
                failures.increment()
            }
        }
        HardeningTests.onSecondaryThreadStack {
            let v = HardeningTests.nested(1000)
            let bytes = v.pack()
            guard let back = try? Value.unpack(bytes) else {
                check(false, "unpack")
                return
            }
            check(back == v, "==")
            check(back != HardeningTests.nested(1000, leaf: false), "!=")
            check(back.hashValue == v.hashValue, "hash")
            check(Set([v, back]).count == 1, "set")
            check(back.pack() == bytes, "pack")
            check(back.sha256() == v.sha256(), "sha256")
            check(v.description == v.jsonify() && v.jsonify().hasSuffix(#""z": "x"}"#), "description")
            check((try? Value.parseJSON(v.json())) == v, "json")
            check((try? Value.parseJSON(v.json(.relaxed))) != nil, "relaxed json")
            check((try? ValueCodec.default.unmarshal(ValueCodec.default.marshal(v), as: Value.self)) == v, "ValueCodec")
            check((try? StructCodec.unpack(StructCodec.pack(v), as: Value.self)) == v, "StructCodec")
            var u = Unpacker(bytes + bytes)
            check((try? u.next()) == v && (try? u.next()) == v, "Unpacker")
            let sealer = try? Sealer(publicKey: Sealer.publicKey(Sealer.newPrivateKey()), privateKey: Sealer.newPrivateKey())
            check((try? sealer.map { try $0.unseal($0.seal(v)) }) == v, "seal")
        }
        XCTAssertEqual(0, failures.value)
    }

    func testDepthBeyondTheLimitIsRefused() throws {
        let deepest = HardeningTests.nested(1000)
        XCTAssertNoThrow(try Value.unpack(deepest.pack()))
        XCTAssertNoThrow(try Value.parseJSON(deepest.json()))
        XCTAssertNoThrow(try StructCodec.unpack(deepest.pack(), as: Value.self))

        let deeper = HardeningTests.nested(1001)
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack(deeper.pack()) })
        XCTAssertEqual(.limit, HardeningTests.code { try deeper.json() })
        XCTAssertEqual(.limit, HardeningTests.code { try Value.parseJSON(deeper.json(limits: .none)) })
        XCTAssertEqual(.limit, HardeningTests.code { try StructCodec.unpack(deeper.pack(), as: Value.self) })
        var u = Unpacker(deeper.pack())
        XCTAssertEqual(.limit, HardeningTests.code { try u.next() as Any })
        // Go's TestUnpackRejectsDeepNesting.
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack([UInt8](repeating: 0x91, count: 1010)) })

        // A limit of its own, or none.
        XCTAssertEqual(deeper, try Value.unpack(deeper.pack(), limits: .none))
        var shallow = Limits.default
        shallow.maxDepth = 2
        XCTAssertNoThrow(try Value.unpack(Value([[1]]).pack(), limits: shallow))
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack(Value([[[1]]]).pack(), limits: shallow) })
        XCTAssertEqual(.limit, HardeningTests.code { try Value.parseJSON("[[[1]]]", limits: shallow) })
    }

    // MARK: Lengths

    func testAHeaderThatClaimsTooMuchIsRefusedWithoutAllocatingForIt() {
        for blob: [UInt8] in [
            [0xdd, 0xff, 0xff, 0xff, 0xff], // list 32 of 2^32-1 elements
            [0xdf, 0xff, 0xff, 0xff, 0xff], // map 32
            [0xdb, 0xff, 0xff, 0xff, 0xff], // str 32 of 2^32-1 bytes
            [0xc6, 0xff, 0xff, 0xff, 0xff], // bin 32
            [0xc9, 0xff, 0xff, 0xff, 0xff, 0x05], // ext 32
        ] {
            XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack(blob) }, Hex.encode(blob))
            XCTAssertEqual(.limit, HardeningTests.code { try StructCodec.unpack(blob, as: Value.self) }, Hex.encode(blob))
            // Without limits, what is not there is not there.
            XCTAssertEqual(.unexpectedEnd, HardeningTests.code { try Value.unpack(blob, limits: .none) }, Hex.encode(blob))
        }
        // Within the limits, a header that claims more than the input holds
        // ends at the first missing element.
        let claim: [UInt8] = [0xdd, 0x00, 0xff, 0xff, 0xff]
        XCTAssertEqual(.unexpectedEnd, HardeningTests.code { try Value.unpack(claim) })
        XCTAssertEqual(.unexpectedEnd, HardeningTests.code { try StructCodec.unpack([0x81, 0x01] + claim, as: [Int: [Int]].self) })
    }

    func testTheLimitsAreConfigurable() {
        var limits = Limits.default
        limits.maxCollectionLength = 2
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack([0x93, 0x01, 0x02, 0x03], limits: limits) })
        XCTAssertEqual(Value([1, 2]), try Value.unpack([0x92, 0x01, 0x02], limits: limits))
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack(Value(["a": 1, "b": 2, "c": 3]).pack(), limits: limits) })
        XCTAssertEqual(.limit, HardeningTests.code { try Value.parseJSON("[1,2,3]", limits: limits) })
        XCTAssertEqual(.limit, HardeningTests.code { try Value.parseJSON(#"{"a":1,"b":2,"c":3}"#, limits: limits) })

        limits = .default
        limits.maxByteLength = 4
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack([0xd9, 0x05] + Array("hello".utf8), limits: limits) })
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack(Value.binary([1, 2, 3, 4, 5]).pack(), limits: limits) })
        XCTAssertEqual("hell", try Value.unpack([0xa4] + Array("hell".utf8), limits: limits))

        limits = .default
        limits.maxDecimalExponent = 10
        XCTAssertEqual(.limit, HardeningTests.code { try Value.unpack(Value(BigDecimal("1e11")!).pack(), limits: limits) })
        XCTAssertEqual(.limit, HardeningTests.code { try Value.parseJSON("1e11", limits: limits) })
        XCTAssertNoThrow(try Value.unpack(Value(BigDecimal("1e10")!).pack(), limits: limits))
    }

    /// Go's TestUnpackHugeSparseIndexBecomesMap: a map whose integer keys go
    /// beyond the collection limit is a map, not a sparse list that would
    /// fill the gaps when its values are asked for.
    func testAHugeIndexIsAKeyOfAMap() throws {
        let blob: [UInt8] = [0x81, 0xcf, 0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]
        let v = try Value.unpack(blob)
        XCTAssertEqual(.map, v.kind)
        XCTAssertEqual(1, v["9223372036854775807"])
        XCTAssertEqual(.list, try Value.unpack([0x81, 0x05, 0x01]).kind)
    }

    // MARK: Corrupt input

    /// A value of every kind and form.
    static let sample: Value = [
        "list": [1, -1, 300, -70000, 5_000_000_000, 1.5, "text", .binary([1, 2, 3]), .null, true],
        "map": ["a": ["b": ["c": 1]]], "big": .number(.bigInt(BigInt("123456789012345678901234567890")!)),
        "dec": .number(.decimal(BigDecimal("-1.25")!)), "at": .timestamp(Timestamp(seconds: 1_793_345_319, nanoseconds: 75)),
        "ext": .unknown(ExtensionValue(type: 7, data: [1, 2, 3])), "sparse": .list(ListValue(sparse: [.init(index: 3, value: 1)])),
        "long": Value(String(repeating: "x", count: 300)),
    ]

    func testEveryCutOfAValueEndsUnexpectedly() throws {
        let v = HardeningTests.sample
        let bytes = v.pack()
        for n in 0..<bytes.count {
            let cut = Array(bytes[0..<n])
            XCTAssertEqual(.unexpectedEnd, HardeningTests.code { try Value.unpack(cut) }, "\(n) bytes")
            XCTAssertEqual(.unexpectedEnd, HardeningTests.code { try StructCodec.unpack(cut, as: Value.self) }, "\(n) bytes")
            var u = Unpacker(cut)
            XCTAssertEqual(n == 0 ? nil : .unexpectedEnd, HardeningTests.code { try u.next() as Any }, "\(n) bytes")
        }
        XCTAssertEqual(v, try Value.unpack(bytes))

        // In pieces: a value that has not arrived yet is not lost.
        var u = Unpacker()
        var got = [Value]()
        for b in bytes + bytes {
            u.append([b])
            do {
                if let x = try u.next() {
                    got.append(x)
                }
            } catch let e as ValueError where e.code == .unexpectedEnd {
                continue
            }
        }
        XCTAssertEqual([v, v], got)
    }

    /// Random bytes and random changes to valid bytes are refused or read,
    /// never more.
    func testRandomBytesAreRefusedOrRead() throws {
        var rng = SeededRandom(seed: 20261204)
        let valid = try Value.unpack(HardeningTests.sample.pack())
        let template = valid.pack()
        for round in 0..<20000 {
            var b: [UInt8]
            if round % 2 == 0 {
                b = rng.bytes(Int.random(in: 0...64, using: &rng))
            } else {
                b = template
                for _ in 0..<Int.random(in: 1...4, using: &rng) {
                    b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                }
            }
            if let v = try? Value.unpack(b) {
                // What reads, reads back from its own bytes.
                XCTAssertEqual(v, try Value.unpack(v.pack()), Hex.encode(b))
                _ = v.description
                _ = try? v.json()
            }
            _ = try? StructCodec.unpack(b, as: Value.self)
            _ = try? StructCodec.unpack(b, as: Frame.self)
            _ = try? ValueCodec.default.unpack(b, as: AllTypes.self)
            var u = Unpacker(b)
            while (try? u.next()) != nil {}
            _ = try? Value.parseJSON(b)
        }
    }

    /// Skipping a value ends where reading it does.
    func testSkippingAValueEndsWhereReadingItDoes() throws {
        var values: [Value] = [HardeningTests.sample, HardeningTests.nested(50), .null, [], [:]]
        for f in try Golden.load("unpack.tsv") {
            if let v = try? Value.unpack(Golden.hex(f[0])) {
                values.append(v)
            }
            if values.count > 3000 {
                break
            }
        }
        for v in values {
            let bytes = v.pack() + [0xc0]
            try bytes.withUnsafeBufferPointer { buf in
                var r = Reader(buf: buf, pos: 0, limits: .default)
                var s = Reader(buf: buf, pos: 0, limits: .default)
                XCTAssertNoThrow(try r.parse(base: 0, top: false))
                XCTAssertNoThrow(try s.skip(base: 0))
                XCTAssertEqual(r.pos, s.pos, v.hex)
                XCTAssertEqual(bytes.count - 1, s.pos, v.hex)
            }
        }
        // And refuses what reading refuses.
        var limits = Limits.default
        limits.maxDepth = 3
        let deep = HardeningTests.nested(4).pack()
        try deep.withUnsafeBufferPointer { buf in
            var s = Reader(buf: buf, pos: 0, limits: limits)
            XCTAssertThrowsError(try s.skip(base: 0))
        }
        try [UInt8]([0x92, 0x01]).withUnsafeBufferPointer { buf in
            var s = Reader(buf: buf, pos: 0, limits: .default)
            XCTAssertThrowsError(try s.skip(base: 0))
        }
    }
}
