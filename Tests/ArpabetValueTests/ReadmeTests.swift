// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue
#if canImport(CryptoKit)
import CryptoKit
#endif

/// The examples of README.md, as they are written there, and what it says
/// they give.
final class ReadmeTests: XCTestCase {

    override func setUp() {
        super.setUp()
        ValueSettings.reset()
    }

    override func tearDown() {
        ValueSettings.reset()
        super.tearDown()
    }

    private func code(_ attempt: () throws -> Any) -> ValueError.Code? {
        do {
            _ = try attempt()
            return nil
        } catch let e as ValueError {
            return e.code
        } catch {
            XCTFail("not a ValueError: \(error)")
            return nil
        }
    }

    // MARK: - Values

    func testValues() throws {
        let payment: Value = ["amount": 100, "to": "alice"]

        let bytes = payment.pack()
        XCTAssertEqual(payment.hex, "82a6616d6f756e7464a2746fa5616c696365")

        let back = try Value.unpack(bytes)
        XCTAssertTrue(back == payment)
        XCTAssertEqual(back["amount"]?.int, 100)
    }

    func testTheTableOfKinds() {
        let null: Value = nil
        let items = [ListValue.Item(index: 0, value: 10), ListValue.Item(index: 5, value: 50)]
        let dictionary: [String: Value] = ["a": 1, "b": 2]
        let date = Date(timeIntervalSince1970: 1_793_345_319)
        let rows: [(String, [Value])] = [
            ("c0", [null, .null]),
            ("c3", [true, Value(true)]),
            ("7b", [123, Value(123)]),
            ("cb3ff8000000000000", [1.5, Value(1.5)]),
            ("d4017b", [Value(BigInt(123))]),
            ("c70602000000023039", [Value(BigDecimal("123.45")!)]),
            ("a568656c6c6f", ["hello", Value("hello")]),
            ("c403010203", [.binary([1, 2, 3])]),
            ("d6ff6ae44727", [Value(Timestamp(seconds: 1_793_345_319)), Value(date)]),
            ("9201a178", [[1, "x"]]),
            ("82000a0532", [.list(ListValue(sparse: items))]),
            ("82a16101a16202", [["a": 1, "b": 2], Value(dictionary)]),
            ("d5070102", [.unknown(ExtensionValue(type: 7, data: [1, 2]))]),
        ]
        for (hex, values) in rows {
            for v in values {
                XCTAssertEqual(v.hex, hex, "\(v)")
            }
        }
    }

    func testEquality() throws {
        // The four number types are four values.
        let ones: [Value] = [Value(1), Value(1.0), Value(BigInt(1)), Value(BigDecimal(1))]
        for (i, a) in ones.enumerated() {
            for (j, b) in ones.enumerated() {
                XCTAssertEqual(a == b, i == j, "\(a.hex) == \(b.hex)")
            }
        }
        XCTAssertNotEqual(Value(BigDecimal("1.0")!), Value(BigDecimal("1.00")!))
        XCTAssertNotEqual(BigDecimal("1.10")!, BigDecimal("1.1")!)
        let nan = Value.number(.double(Double(bitPattern: 0x7ff8_0000_0000_0005)))
        XCTAssertEqual(nan, Value.number(.double(Double(bitPattern: 0x7ff8_0000_0000_0005))))
        XCTAssertNotEqual(nan, Value.number(.double(Double(bitPattern: 0x7ff8_0000_0000_0006))))

        // Of the same kind and with the same bytes; otherwise not.
        let empty = Value.list(.emptySparse)
        XCTAssertEqual(empty.hex, "80")
        XCTAssertEqual(try Value.unpack(empty.pack()), .map(MapValue()))
        XCTAssertNotEqual(empty, .map(MapValue()))
        let unknown = Value.unknown(ExtensionValue(type: 1, data: [0x7b]))
        XCTAssertEqual(unknown.hex, Value(BigInt(123)).hex)
        XCTAssertNotEqual(unknown, Value(BigInt(123)))

        // Where Go's Equal is looser.
        XCTAssertNotEqual(Value.list(ListValue([1])), .list(ListValue(sparse: [.init(index: 0, value: 1)])))
        XCTAssertNotEqual(Value("a"), .binary([0x61]))
        XCTAssertNotEqual(Value.binary([0x61]), Value("a"))
    }

    func testOrderDoesNotMatter() {
        var a = MapValue()
        a.put(1, forKey: "zebra")
        a.put(2, forKey: "apple")
        let b: MapValue = ["apple": 2, "zebra": 1]

        XCTAssertEqual(Value(a).hex, "82a56170706c6502a57a6562726101")
        XCTAssertTrue(a == b)
    }

    func testChangingAValue() {
        var event: Value = ["op": "put"]
        event["keys"] = ["k1"]
        event["keys"]?[1] = "k2"
        XCTAssertEqual(event.description, #"{"keys": ["k1","k2"],"op": "put"}"#)
        let sent = event
        event["op"] = "del"
        XCTAssertEqual(sent["op"], "put")
        XCTAssertEqual(event["op"], "del")

        // The typed getters coerce as Go's do.
        let m: MapValue = ["n": "12", "b": "true"]
        XCTAssertEqual(m.number(forKey: "n"), 12)
        XCTAssertEqual(m.number(forKey: "missing"), 0)
        XCTAssertTrue(m.bool(forKey: "b"))
        var list = ListValue(["x"])
        list.append("y")
        XCTAssertEqual(list.appending("z").count, 3)
        XCTAssertEqual(MapValue().putting("v", forKey: "k")["k"], "v")
    }

    func testHashing() {
        let digest = Value(123).sha256()
        XCTAssertEqual(digest.count, 32)
        XCTAssertEqual(Hex.encode(digest), "021fb596db81e6d02bf3d2586ee3981fe519f275c0ac9ca76bbcf2ebb4097d96")
        XCTAssertEqual(digest, SHA256Digest.hash([0x7b]))
        #if canImport(CryptoKit)
        let payment: Value = ["amount": 100, "to": "alice"]
        let other = payment.digest { Array(SHA512.hash(data: $0)) }
        XCTAssertEqual(other, Array(SHA512.hash(data: payment.pack())))
        XCTAssertEqual(Value(123).digest { Array(SHA512.hash(data: $0)) }, Array(SHA512.hash(data: [0x7b])))
        #endif
    }

    // MARK: - Sealing

    func testSealing() throws {
        let alicePrivate = Sealer.newPrivateKey()
        let alicePublic = try Sealer.publicKey(alicePrivate)
        let bobPrivate = Sealer.newPrivateKey()
        let bobPublic = try Sealer.publicKey(bobPrivate)
        XCTAssertEqual(alicePrivate.count, 32)
        XCTAssertEqual(alicePublic.count, 32)

        let sealed = try Value("secret message").seal(to: bobPublic, from: alicePrivate)
        let opened = try Value.unseal(sealed, from: alicePublic, to: bobPrivate)
        XCTAssertEqual(opened, "secret message")

        // 40 bytes more than the canonical bytes; altered, they do not open.
        XCTAssertEqual(sealed.count, Value("secret message").pack().count + 40)
        XCTAssertEqual(Sealer.overhead, 40)
        for i in [0, 23, 24, 39, 40, sealed.count - 1] {
            var altered = sealed
            altered[i] ^= 1
            XCTAssertEqual(code { try Value.unseal(altered, from: alicePublic, to: bobPrivate) }, .unseal, "byte \(i)")
        }
        XCTAssertEqual(code { try Value.unseal(sealed, from: bobPublic, to: bobPrivate) }, .unseal)

        // A Sealer per peer.
        let toBob = try Sealer(publicKey: bobPublic, privateKey: alicePrivate)
        let payment: Value = ["amount": 100, "to": "alice"]
        let sealed2 = toBob.seal(payment)
        let opened2 = try Sealer(publicKey: alicePublic, privateKey: bobPrivate).unseal(sealed2)
        XCTAssertEqual(opened2, payment)

        let rpc = RPCFrame(method: "get", trace: ["a"])
        let frame = try toBob.sealBytes(StructCodec.pack(rpc))
        let fromAlice = try Sealer(publicKey: alicePublic, privateKey: bobPrivate)
        XCTAssertEqual(try StructCodec.unpack(fromAlice.unsealBytes(frame), as: RPCFrame.self), rpc)

        // Any 32 bytes are a public key; any other length is not.
        XCTAssertNoThrow(try Sealer(publicKey: [UInt8](repeating: 0, count: 32), privateKey: alicePrivate))
        XCTAssertEqual(code { try Sealer(publicKey: [UInt8](repeating: 1, count: 31), privateKey: alicePrivate) }, .argument)
    }

    // MARK: - Objects

    struct License: Codable, Equatable, ValueFields {
        var domain = "license/v1"
        var product: String
        var seats: Int
        var signature: [UInt8] = []

        enum CodingKeys: String, CodingKey {
            case domain = "_dom", product, seats, signature = "sig"
        }

        static let fieldOptions: [String: FieldOptions] = [
            "_dom": .sign("license"),
            "product": .sign("license", "audit"),
            "seats": .sign("license"),
            "sig": .omitEmpty,
        ]
    }

    func testObjects() throws {
        var license = License(product: "editor", seats: 5)

        let toSign = try ValueCodec.default.signBytes(license, selector: "license")
        XCTAssertEqual(try Value.unpack(toSign), ["_dom": "license/v1", "product": "editor", "seats": 5])
        XCTAssertEqual(try Value.unpack(ValueCodec.default.signBytes(license, selector: "audit")), ["product": "editor"])
        XCTAssertEqual(try Value.unpack(ValueCodec.default.pack(license)), ["_dom": "license/v1", "product": "editor", "seats": 5])

        license.signature = [1, 2, 3]
        let wire = try ValueCodec.default.pack(license)
        XCTAssertEqual(try Value.unpack(wire)["sig"], .binary([1, 2, 3]))
        XCTAssertEqual(try ValueCodec.default.signBytes(license, selector: "license"), toSign)
        let back = try ValueCodec.default.unpack(wire, as: License.self)
        XCTAssertEqual(back, license)

        // Required unless omitEmpty; allowMissing lifts it.
        let partial: Value = ["product": "editor", "seats": 5]
        XCTAssertNotNil(code { try ValueCodec.default.unmarshal(partial, as: License.self) })
        XCTAssertEqual(try ValueCodec.default.allowMissing().unmarshal(partial, as: License.self).product, "editor")
        // Numbers convert as Go converts them; lossless refuses a loss.
        let fraction: Value = ["_dom": "d", "product": "p", "seats": 5.9]
        XCTAssertEqual(try ValueCodec.default.unmarshal(fraction, as: License.self).seats, 5)
        XCTAssertEqual(code { try ValueCodec.default.lossless().unmarshal(fraction, as: License.self) }, .conversion)
    }

    struct RPCFrame: Codable, Equatable, ValueFields {
        var method: StringValue?
        var payload: StringValue?
        var trace: [StringValue]?

        enum CodingKeys: Int, CodingKey {
            case method = 1, payload = 2, trace = 3
        }

        static let fieldOptions: [String: FieldOptions] = ["trace": .repeated]
    }

    func testNumericSchema() throws {
        let frame = RPCFrame(method: "get", trace: ["a", "b"])
        let wire = try StructCodec.pack(frame)
        // Nil fields left out, a repeated field an entry per element.
        XCTAssertEqual(Hex.encode(wire), "8301a367657403a16103a162")
        let back = try StructCodec.unpack(wire, as: RPCFrame.self)
        XCTAssertEqual(back, frame)
        // A field number the type does not read is refused.
        XCTAssertEqual(code { try StructCodec.unpack(Hex.decode("8104a178"), as: RPCFrame.self) }, .codec)
    }

    func testValuesInOtherCoders() throws {
        struct Envelope: Codable, Equatable {
            var body: Value
            var at: Timestamp
            var big: BigInt
        }
        let envelope = Envelope(body: ["qty": 5, "raw": .binary([1, 2]), "ratio": 0.5],
                                at: Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_000), big: BigInt(123))
        let json = try JSONEncoder().encode(envelope)
        let object = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        XCTAssertEqual(object["at"] as? String, "2026-10-30T07:28:39.075Z")
        XCTAssertEqual(object["big"] as? String, "123")
        let body = object["body"] as! [String: Any]
        XCTAssertEqual(body["qty"] as? Int, 5)
        XCTAssertEqual(body["ratio"] as? Double, 0.5)
        XCTAssertEqual(body["raw"] as? [String: String], ["$bin": "AQI="])
        XCTAssertEqual(try JSONDecoder().decode(Envelope.self, from: json), envelope)
    }

    // MARK: - JSON

    func testLosslessJSON() throws {
        let m: Value = ["qty": 5, "raw": .binary([1, 2])]

        XCTAssertEqual(try m.json(.canonical), #"{"qty":{"$long":"5"},"raw":{"$bin":"AQI="}}"#)
        XCTAssertEqual(try m.json(.relaxed), #"{"qty":5,"raw":{"$bin":"AQI="}}"#)
        XCTAssertEqual(try Value.parseJSON(m.json(.canonical)), m)
        XCTAssertEqual(try Value.parseJSON(m.json(.relaxed))["qty"], Value(BigDecimal(5)))

        let v = try Value.parseJSON(#"{"price": 1.10}"#)
        XCTAssertEqual(v["price"], Value(BigDecimal("1.10")!))
    }

    func testTheHumanText() throws {
        XCTAssertEqual(Value.binary([1, 2]).description, "base64,AQI")
        XCTAssertEqual(Value.unknown(ExtensionValue(type: 7, data: [1, 2])).description,
                       "data:application/x-msgpack-ext;base64,BwEC")
        XCTAssertEqual(Value(BigDecimal("123.567")!).description, "0x01e2afx-03")
        XCTAssertEqual(StringValue.parse("base64,AQI"), StringValue(raw: [1, 2]))
        XCTAssertEqual(Number.parse("0x01e2afx-03"), Number(BigDecimal("123.567")!))

        // JSON for every value.
        XCTAssertEqual(Value(Double.infinity).jsonify(), "null")
        // The escape of a UTF-16 unit, built from the code of the backslash.
        let escape = { (unit: String) in String(UnicodeScalar(UInt8(0x5c))) + "u" + unit }
        XCTAssertEqual(Value.string(StringValue(utf8: [0x61, 0xff])).jsonify(), "\"a" + escape("fffd") + "\"")
        XCTAssertEqual(Value("\u{7f}\u{2028}\u{e9}").jsonify(), "\"" + escape("007f") + escape("2028") + "\u{e9}\"")
    }

    // MARK: - Untrusted input

    func testLimits() throws {
        XCTAssertEqual(Limits.default, Limits(maxDepth: 1000, maxCollectionLength: 16_777_216,
                                              maxByteLength: 1 << 30, maxDecimalExponent: 1_048_576))
        let tight = Limits(maxDepth: 32, maxByteLength: 1 << 20)
        var deep: Value = 1
        for _ in 0..<40 {
            deep = [deep]
        }
        XCTAssertEqual(code { try Value.unpack(deep.pack(), limits: tight) }, .limit)
        let payment: Value = ["amount": 100, "to": "alice"]
        XCTAssertEqual(try Value.unpack(payment.pack(), limits: tight), payment)
        XCTAssertEqual(code { try Value.unpack(Value.binary([UInt8](repeating: 0, count: 2 << 20)).pack(), limits: tight) },
                       .limit)
    }

    func testAnUnpackerTakesBytesAsTheyArrive() throws {
        let payment: Value = ["amount": 100, "to": "alice"]
        let stream = payment.pack() + Value(123).pack() + Value("tail").pack()
        var handled = [Value]()
        func handle(_ value: Value) {
            handled.append(value)
        }

        var unpacker = Unpacker()

        func received(_ chunk: ArraySlice<UInt8>) throws {
            unpacker.append(chunk)
            do {
                while let value = try unpacker.next() {
                    handle(value)
                }
            } catch let e as ValueError where e.code == .unexpectedEnd {
                // the rest of a value is still to come: it stays unread until then
            }
        }

        try received(stream[0..<5])
        XCTAssertEqual(handled, [])
        try received(stream[5..<20])
        XCTAssertEqual(handled, [payment, 123])
        try received(stream[20...])
        XCTAssertEqual(handled, [payment, 123, "tail"])
        XCTAssertFalse(unpacker.hasNext)
    }

    func testBytesWrittenBeforeV150() throws {
        // A big integer of before v1.5.0: Go's gob encoding of 123.
        let stored: [UInt8] = [0xd5, 0x01, 0x02, 0x7b]
        XCTAssertEqual(try Value.unpack(stored), Value(BigInt(0x027b)))

        ValueSettings.legacyBigNumbers = true
        let migrated = try Value.unpack(stored).pack()
        ValueSettings.legacyBigNumbers = false
        XCTAssertEqual(Hex.encode(migrated), "d4017b")
        XCTAssertEqual(try Legacy.unpackBigInt([0x02, 0x7b]), BigInt(123))
    }

    func testSettingsOfTheProcess() throws {
        XCTAssertFalse(ValueSettings.legacyBigNumbers)
        XCTAssertEqual(ValueSettings.base64Prefix, "base64,")
        XCTAssertEqual(ValueSettings.unknownPrefix, "data:application/x-msgpack-ext;")
        XCTAssertEqual(ValueSettings.decimalExpDelimiter, "x")
        XCTAssertEqual(ValueSettings.precisionLevel, 0.00001)
        XCTAssertEqual(ValueSettings.firstIndexKey, 0)
        // A key that is not text is the text of the key, as in Go.
        XCTAssertEqual(try Value.unpack(Hex.decode("81c4016101")), ["base64,YQ": 1])
    }

    // MARK: - Compatibility

    func testTheDifferencesFromGo() throws {
        // NaN.
        XCTAssertEqual(Value(Double(bitPattern: 0x7ff8_0000_0000_0000)).hex, "cb7ff8000000000001")
        XCTAssertEqual(Value.number(Number(Double(bitPattern: 0xfff8_0000_0000_0002))).hex, "cb7ff8000000000001")
        XCTAssertEqual(Value.number(.double(Double(bitPattern: 0x7ff8_0000_0000_0000))).hex, "cb7ff8000000000000")
        XCTAssertEqual(try Value.unpack(Hex.decode("cb7ff8000000000000")).hex, "cb7ff8000000000000")

        // Text that is not UTF-8.
        let text = try Value.unpack([0xa2, 0x61, 0xff])
        XCTAssertEqual(text.pack(), [0xa2, 0x61, 0xff])
        XCTAssertEqual(text.string, "a\u{fffd}")
        XCTAssertNotNil(code { try text.json() })

        // A map that repeats a key.
        let repeated = try Value.unpack(Hex.decode("82a16102a16101"))
        XCTAssertEqual(repeated.hex, "82a16102a16101")
        XCTAssertEqual(repeated.map?.select("a"), [2, 1])

        // A double beyond the range of a long.
        XCTAssertEqual(Number(1e300).int64Value, Int64.max)
        XCTAssertEqual(Number(-1e300).int64Value, Int64.min)
    }
}
