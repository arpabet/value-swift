// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// ValueCodec, StructCodec and the Codable conformances, beyond what Go's
/// corpus pins.
final class CodecTests: XCTestCase {

    private static func message(_ attempt: () throws -> Any) -> String? {
        do {
            _ = try attempt()
            return nil
        } catch let e as ValueError {
            return e.message
        } catch {
            return "\(error)"
        }
    }

    // MARK: ValueCodec

    struct Record: Codable, Equatable, ValueFields {
        var id = ""
        var note = ""
        var data: [UInt8] = []

        static let fieldOptions: [String: FieldOptions] = ["note": .omitEmpty, "data": .omitEmpty]
    }

    /// Go's TestMarshalOmitEmpty and TestUnmarshalRequired.
    func testRequiredAndOptionalFields() throws {
        let codec = ValueCodec.default
        XCTAssertEqual(["id": "x"], try codec.marshal(Record(id: "x")))
        XCTAssertEqual(["id": "x", "note": "hi", "data": .binary([1])], try codec.marshal(Record(id: "x", note: "hi", data: [1])))

        XCTAssertEqual(#"missing required field "id""#, CodecTests.message { try codec.unmarshal(["note": "hi"], as: Record.self) })
        XCTAssertEqual(Record(id: "x"), try codec.unmarshal(["id": "x"], as: Record.self))
        XCTAssertEqual(Record(id: "y"), try codec.unmarshal(codec.marshal(Record(id: "y")), as: Record.self))
        // A codec that allows missing fields reads what an older writer wrote.
        XCTAssertEqual(Record(note: "hi"), try codec.allowMissing().unmarshal(["note": "hi"], as: Record.self))
        // Keys the type does not have are not looked at.
        XCTAssertEqual(Record(id: "x"), try codec.unmarshal(["id": "x", "extra": 1], as: Record.self))
        // What is not a map is not a struct.
        XCTAssertNotNil(CodecTests.message { try codec.unmarshal([1, 2], as: Record.self) })
        XCTAssertNotNil(CodecTests.message { try codec.unmarshal("x", as: Record.self) })
    }

    struct Nullable: Codable, Equatable {
        var s = "s"
        var n = 5
        var v: Value = 1
        var ov: Value? = 1
        var oi: Int? = 1
        var inner: Inner? = Inner(epoch: 1)
        var plain = Inner(epoch: 1)
        var list: [Int] = [1]
    }

    /// Present but null leaves a field at its zero value, as Go leaves it:
    /// nil for an optional, a `Value?` included.
    func testNullLeavesTheZeroValue() throws {
        let null: Value = ["s": nil, "n": nil, "v": nil, "ov": nil, "oi": nil, "inner": nil, "plain": nil, "list": nil]
        let got = try ValueCodec.default.unmarshal(null, as: Nullable.self)
        XCTAssertEqual(Nullable(s: "", n: 0, v: .null, ov: nil, oi: nil, inner: nil, plain: Inner(), list: []), got)
        // Nil is written as null.
        XCTAssertEqual(["s": "", "n": 0, "v": nil, "ov": nil, "oi": nil, "inner": nil, "plain": ["epoch": 0, "root": .binary([])], "list": []],
                       try ValueCodec.default.marshal(got))
        // A null that is not a struct's field is the zero value too, but
        // not of a type that has none.
        XCTAssertEqual(0, try ValueCodec.default.unmarshal(nil, as: Int.self))
        XCTAssertEqual([Int?.none, 1], try ValueCodec.default.unmarshal([nil, 1], as: [Int?].self))
        XCTAssertNotNil(CodecTests.message { try ValueCodec.default.unmarshal(nil, as: URL.self) })
    }

    struct Numbers: Codable {
        var i8: Int8 = 0
        var u16: UInt16 = 0
        var f: Float = 0
    }

    func testLossyNumbersConvertAsGoConvertsThemOrAreRefused() throws {
        let wide: Value = ["i8": 300, "u16": -1, "f": 0.1]
        let got = try ValueCodec.default.unmarshal(wide, as: Numbers.self)
        XCTAssertEqual(44, got.i8)
        XCTAssertEqual(65535, got.u16)
        XCTAssertEqual(Float(0.1), got.f)
        let message = CodecTests.message { try ValueCodec.default.lossless().unmarshal(wide, as: Numbers.self) }
        XCTAssertTrue(message?.hasPrefix(#"field "i8": "#) == true, message ?? "no error")
        XCTAssertNotNil(CodecTests.message { try ValueCodec.default.lossless().unmarshal(["i8": 1, "u16": -1, "f": 0], as: Numbers.self) })
        XCTAssertNotNil(CodecTests.message { try ValueCodec.default.lossless().unmarshal(["i8": 1, "u16": 1, "f": 0.1], as: Numbers.self) })
        XCTAssertNoThrow(try ValueCodec.default.lossless().unmarshal(["i8": 1, "u16": 1, "f": 0.5], as: Numbers.self))
        // A number of another kind is not a number.
        XCTAssertNotNil(CodecTests.message { try ValueCodec.default.unmarshal(["i8": "1", "u16": 1, "f": 0], as: Numbers.self) })
    }

    struct Signed: Codable, ValueFields {
        var domain = "d"
        var data: [UInt8] = []
        var other = 5

        enum CodingKeys: String, CodingKey {
            case domain = "dom", data, other
        }

        static let fieldOptions: [String: FieldOptions] = [
            "dom": .sign("sign"), "data": FieldOptions(omitEmpty: true, sign: ["sign", "other"]),
        ]
    }

    /// The same fields in another order.
    struct SignedAgain: Codable, ValueFields {
        var other = 5
        var data: [UInt8] = []
        var dom = "d"

        static let fieldOptions: [String: FieldOptions] = [
            "dom": .sign("sign"), "data": FieldOptions(omitEmpty: true, sign: ["sign", "other"]),
        ]
    }

    /// Go's TestSignProjection, TestSignIgnoresOmitEmpty and
    /// TestSignMultiMarker.
    func testSigningProjections() throws {
        let codec = ValueCodec.default
        let s = Signed()
        // Every selected field, empty and omitEmpty or not: the signed shape
        // is fixed.
        XCTAssertEqual(Value(["dom": "d", "data": .binary([])]).pack(), try codec.signBytes(s, selector: "sign"))
        XCTAssertEqual(Value(["data": .binary([])]).pack(), try codec.signBytes(s, selector: "other"))
        XCTAssertEqual(Value([:]).pack(), try codec.signBytes(s, selector: "none"))
        XCTAssertEqual(try codec.signBytes(s, selector: "sign"), try codec.signBytes(SignedAgain(), selector: "sign"))
        XCTAssertEqual(SHA256Digest.hash(try codec.signBytes(s, selector: "sign")), try codec.signHash(s, selector: "sign"))
        XCTAssertEqual(try codec.signBytes(s, selector: "sign").count, try codec.signHash(s, selector: "sign") { $0.count })
        // Marshal leaves the empty field out.
        XCTAssertEqual(["dom": "d", "other": 5], try codec.marshal(s))

        XCTAssertNotNil(CodecTests.message { try codec.signBytes(s, selector: "") })
        XCTAssertNotNil(CodecTests.message { try codec.signBytes(5, selector: "sign") })
        XCTAssertNotNil(CodecTests.message { try codec.signBytes([1, 2], selector: "sign") })
    }

    enum Color: String, Codable {
        case red, green
    }

    enum Level: Int, Codable {
        case low = 1, high = 2
    }

    struct Swifty: Codable, Equatable {
        var color = Color.red
        var level = Level.high
        var date = Date(timeIntervalSince1970: 1_793_345_319.075)
        var id = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
        var url = URL(string: "https://example.com/a?b=c")!
        var data = Data([1, 2])
        var set: Set<String> = ["x"]
        var nested: [[String: [Int]]] = [["a": [1, 2]], [:]]
        var byNumber: [Int: String] = [7: "seven"]
        var big = BigInt("-123456789012345678901234567890")!
        var dec = BigDecimal("1.10")!
        var time = Timestamp(seconds: 1, nanoseconds: 2)
        var number: Number = 1.5
        var map: MapValue = ["k": [1]]
        var list: ListValue = [1, "a"]
        var text: StringValue = "t"
    }

    func testSwiftTypes() throws {
        let x = Swifty()
        let v = try ValueCodec.default.marshal(x)
        XCTAssertEqual("red", v["color"])
        XCTAssertEqual(2, v["level"])
        XCTAssertEqual(.timestamp(Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_000)), v["date"])
        XCTAssertEqual(.binary(Array(1...16)), v["id"])
        XCTAssertEqual("https://example.com/a?b=c", v["url"])
        XCTAssertEqual(.binary([1, 2]), v["data"])
        XCTAssertEqual(["x"], v["set"])
        XCTAssertEqual([["a": [1, 2]], [:]], v["nested"])
        XCTAssertEqual(["7": "seven"], v["byNumber"])
        XCTAssertEqual(.number(.bigInt(x.big)), v["big"])
        XCTAssertEqual("1.10", v["dec"]?.number?.decimalValue?.description)
        XCTAssertEqual(.map(x.map), v["map"])
        XCTAssertEqual(x, try ValueCodec.default.unmarshal(v, as: Swifty.self))
        XCTAssertEqual(x, try ValueCodec.default.lossless().unpack(ValueCodec.default.pack(x), as: Swifty.self))
        // A UUID reads from its text as well.
        XCTAssertEqual(x.id, try ValueCodec.default.unmarshal(Value(x.id.uuidString), as: UUID.self))
        // Java's datesAreTimestampsOfMilliseconds.
        struct Event: Codable {
            var at: Date
        }
        XCTAssertEqual("81a26174d7ff11e1a3006ae44727", try ValueCodec.default.marshal(Event(at: x.date)).hex)
        // A number of Unix milliseconds, as Go wrote a time before v1.5.0.
        XCTAssertEqual(x.date, try ValueCodec.default.unmarshal(["at": 1_793_345_319_075], as: Event.self).at)
        XCTAssertEqual(Timestamp(seconds: -1, nanoseconds: 999_000_000), try ValueCodec.default.unmarshal(-1, as: Timestamp.self))
    }

    func testTopLevelValues() throws {
        let codec = ValueCodec.default
        XCTAssertEqual(5, try codec.marshal(5))
        XCTAssertEqual(nil, try codec.marshal(Int?.none))
        XCTAssertEqual([1, nil], try codec.marshal([1, nil] as [Int?]))
        XCTAssertEqual(["a": 1], try codec.marshal(["a": 1]))
        XCTAssertEqual(["a": 1], try codec.unmarshal(["a": 1], as: [String: Int].self))
        XCTAssertEqual(Int?.none, try codec.unmarshal(nil, as: Int?.self))
        XCTAssertEqual(Value([1, "a"]), try codec.unmarshal([1, "a"], as: Value.self))
        XCTAssertEqual(UInt64.max, try codec.unpack(codec.pack(UInt64.max), as: UInt64.self))
        XCTAssertEqual(.number(.bigInt(BigInt(UInt64.max))), try codec.marshal(UInt64.max))
    }

    // MARK: StructCodec

    struct Plain: Codable, Equatable {
        var a: Int?
        var b: String?

        enum CodingKeys: Int, CodingKey {
            case b = 2, a = 1
        }
    }

    struct Named: Codable {
        var a = 1
    }

    struct Many: Codable, Equatable, ValueFields {
        var one: StringValue?
        var all: [StringValue]?
        var any: Value?

        enum CodingKeys: Int, CodingKey {
            case one = 1, all = 2, any = 3
        }

        static let fieldOptions: [String: FieldOptions] = ["all": .repeated]
    }

    func testStructCodecRules() throws {
        // Fields in the order of their numbers, nil fields left out.
        XCTAssertEqual("82010502a162", Hex.encode(try StructCodec.pack(Plain(a: 5, b: "b"))))
        XCTAssertEqual("8102a162", Hex.encode(try StructCodec.pack(Plain(b: "b"))))
        XCTAssertEqual(Plain(a: 5, b: "b"), try StructCodec.unpack(Hex.decode("82010502a162"), as: Plain.self))
        XCTAssertEqual(Plain(a: 5, b: "b"), try StructCodec.unpack(Hex.decode("8202a1620105"), as: Plain.self))
        XCTAssertEqual(Plain(), try StructCodec.unpack([0x80], as: Plain.self))

        // A number the type does not read is refused, after the rest is read.
        let unknown = CodecTests.message { try StructCodec.unpack(Hex.decode("82010503c0"), as: Plain.self) }
        XCTAssertEqual("unknown tag 3 on position 1 of Plain", unknown)
        // A field of another kind, null included, is refused.
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack(Hex.decode("8101a131"), as: Plain.self) })
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack(Hex.decode("8101c0"), as: Plain.self) })
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack(Hex.decode("8101cb3ff8000000000000"), as: Plain.self) })
        // Keys are numbers.
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack(Hex.decode("81a16101"), as: Plain.self) })
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack([0x91, 0x01], as: Plain.self) })
        // A type whose keys have no numbers is not of this schema.
        XCTAssertNotNil(CodecTests.message { try StructCodec.pack(Named()) })
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack([0x80], as: Named.self) })

        // A repeated field is an entry per element, under one number.
        let many = Many(one: "x", all: ["a", "b"], any: .null)
        let wire = try StructCodec.pack(many)
        XCTAssertEqual("8401a178" + "02a161" + "02a162" + "03c0", Hex.encode(wire))
        XCTAssertEqual(many, try StructCodec.unpack(wire, as: Many.self))
        XCTAssertEqual("8101a178", Hex.encode(try StructCodec.pack(Many(one: "x", all: []))))
        // A field that is not repeated and comes twice is the last of them;
        // each is read.
        XCTAssertEqual(Many(one: "z"), try StructCodec.unpack(Hex.decode("8201a17801a17a"), as: Many.self))
        XCTAssertNotNil(CodecTests.message { try StructCodec.unpack(Hex.decode("820101" + "01a17a"), as: Many.self) })

        // A value is its own bytes.
        XCTAssertEqual(Value([1, "a"]).pack(), try StructCodec.pack(Value([1, "a"])))
        XCTAssertEqual([0xc0], try StructCodec.pack(Value.null))
    }

    // MARK: Codable through other coders

    static let kinds: [Value] = [
        nil, true, false, 0, -1, .number(.long(.max)), .number(.long(.min)),
        1.5, -0.1, 2.0, -0.0, .number(.nan), .number(.double(.infinity)), .number(.double(-.infinity)), 1e300, .number(.double(.leastNonzeroMagnitude)),
        .number(.bigInt(BigInt("123456789012345678901234567890")!)), .number(.bigInt(BigInt(UInt64.max))),
        .number(.decimal(BigDecimal("1.10")!)), .number(.decimal(BigDecimal("-1e-30")!)),
        "", "text ✓", .binary([]), .binary([0, 1, 0xff]),
        .timestamp(Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_123)), .timestamp(Timestamp(seconds: -62_135_596_800)),
        [], [1, "a", nil, [2]], .list(ListValue(sparse: [.init(index: 0, value: "a"), .init(index: 5, value: "b")])),
        [:], ["a": 1, "b": ["c": nil]], ["$bin": "x"], ["$map": ["$long": "5"]], ["$bin": "x", "other": 1], ["my_key": 1],
        .unknown(ExtensionValue(type: 7, data: [1, 2, 3])),
    ]

    func testValuesThroughOtherCodersComeBackTheSame() throws {
        for v in CodecTests.kinds {
            let wrapped = ["v": v]
            let json = try JSONEncoder().encode(wrapped)
            XCTAssertEqual(v, try JSONDecoder().decode([String: Value].self, from: json)["v"], String(decoding: json, as: UTF8.self))
            let snake = JSONDecoder()
            snake.keyDecodingStrategy = .convertFromSnakeCase
            XCTAssertEqual(v, try snake.decode([String: Value].self, from: json)["v"], String(decoding: json, as: UTF8.self))
            let plist = try PropertyListEncoder().encode(wrapped)
            XCTAssertEqual(v, try PropertyListDecoder().decode([String: Value].self, from: plist)["v"], "\(v)")
        }
        // What a coder has, it writes as it is.
        XCTAssertEqual(#"[null,true,5,1.5,"a",[1],{"k":"v"}]"#,
                       String(decoding: try JSONEncoder().encode([nil, true, 5, 1.5, "a", [1], ["k": "v"]] as Value), as: UTF8.self))
        XCTAssertEqual(#"{"$double":"2"}"#, String(decoding: try JSONEncoder().encode(2.0 as Value), as: UTF8.self))
        // A value that is not valid UTF-8 has no form there.
        XCTAssertThrowsError(try JSONEncoder().encode(Value.string(StringValue(utf8: [0xff]))))

        // JSON that was not written so reads as the value it is.
        let foreign = #"{"n":18446744073709551615,"d":0.25,"list":[{"$bigint":"5"}],"t":{"$timestamp":"2026-10-30T07:28:39.075Z"}}"#
        let v = try JSONDecoder().decode(Value.self, from: Data(foreign.utf8))
        XCTAssertEqual(.number(.bigInt(BigInt(UInt64.max))), v["n"])
        XCTAssertEqual(0.25, v["d"])
        XCTAssertEqual([.number(.bigInt(BigInt(5)))], v["list"])
        XCTAssertEqual(.timestamp(Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_000)), v["t"])
        XCTAssertThrowsError(try JSONDecoder().decode(Value.self, from: Data(#"{"$long":"x"}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(Value.self, from: Data(#"{"$map":1}"#.utf8)))
    }

    struct Kinds: Codable, Equatable {
        var number: Number = 1
        var text: StringValue = "t"
        var list: ListValue = [1]
        var map: MapValue = ["k": 1]
        var time = Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_000)
        var ext = ExtensionValue(type: 9, data: [1])
        var big = BigInt(-5)
        var dec = BigDecimal("2.50")!
    }

    func testTheKindsThroughOtherCoders() throws {
        let k = Kinds()
        let json = try JSONEncoder().encode(k)
        XCTAssertEqual(k, try JSONDecoder().decode(Kinds.self, from: json))
        XCTAssertEqual(k, try PropertyListDecoder().decode(Kinds.self, from: PropertyListEncoder().encode(k)))
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertTrue(text.contains(#""time":"2026-10-30T07:28:39.075Z""#), text)
        XCTAssertTrue(text.contains(#""big":"-5""#), text)
        XCTAssertTrue(text.contains(#""dec":"2.50""#), text)
        // A kind is checked.
        XCTAssertThrowsError(try JSONDecoder().decode(Kinds.self, from: Data(text.replacingOccurrences(of: #""number":1"#, with: #""number":"1""#).utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(Timestamp.self, from: Data(#""not a time""#.utf8)))
        XCTAssertEqual(k.time, try JSONDecoder().decode(Timestamp.self, from: Data(#"{"$timestamp":"2026-10-30T07:28:39.075Z"}"#.utf8)))
    }
}
