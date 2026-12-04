// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

// Twins of the Go structs of conformance/codec.go, field for field.

struct Inner: Codable, Equatable {
    var epoch: UInt64 = 0
    var root: [UInt8] = []
}

struct Message: Codable, Equatable {
    var account = ""
    var device = ""
    var count: UInt32 = 0
    var seq: Int64 = 0
    var live = false
    var dhPub: [UInt8] = []
    var opks: [String: [UInt8]] = [:]
    var names: [String] = []
    var bundle = Inner()
    /// Not on the wire: Go's `value:"-"`.
    var skipped = ""

    enum CodingKeys: String, CodingKey {
        case account = "acc", device = "dev", count, seq, live, dhPub = "dh", opks = "opk", names, bundle
    }
}

struct AllTypes: Codable {
    var b = false
    var i8: Int8 = 0
    var i16: Int16 = 0
    var i32: Int32 = 0
    var i64: Int64 = 0
    var u8: UInt8 = 0
    var u16: UInt16 = 0
    var u32: UInt32 = 0
    var u64: UInt64 = 0
    var f32: Float = 0
    var f64: Double = 0
    var s = ""
    var bin: [UInt8] = []
    var big: BigInt?
    var dec = BigDecimal.zero
    /// Go's zero time.Time.
    var at = Timestamp(seconds: -62_135_596_800)
    var pi: Int64?
    var ps: Inner?
    var li: [Int64] = []
    var lu: [UInt64] = []
    var lb: [[UInt8]] = []
    var ls: [Inner] = []
    var ms: [String: String] = [:]
    var mu: [String: UInt64] = [:]
    var v: Value = .null
    var any: Value = .null
    var plain = 0

    enum CodingKeys: String, CodingKey {
        case b, i8, i16, i32, i64, u8, u16, u32, u64, f32, f64, s, bin, big, dec, at, pi, ps, li, lu, lb, ls, ms, mu, v, any
        case plain = "Plain"
    }
}

struct OptionalFields: Codable, ValueFields {
    var id = ""
    var note = ""
    var data: [UInt8] = []
    var n = 0
    var f = 0.0
    var on = false
    var p: Inner?
    var l: [String] = []
    var m: [String: Int64] = [:]
    var v: Value?
    var u: UInt64 = 0

    static let fieldOptions: [String: FieldOptions] = [
        "note": .omitEmpty, "data": .omitEmpty, "n": .omitEmpty, "f": .omitEmpty, "on": .omitEmpty,
        "p": .omitEmpty, "l": .omitEmpty, "m": .omitEmpty, "v": .omitEmpty, "u": .omitEmpty,
    ]
}

struct License: Codable, ValueFields {
    var domain = ""
    var product = ""
    var seats = 0
    var note = ""
    var sig: [UInt8] = []
    var nested = Inner()

    enum CodingKeys: String, CodingKey {
        case domain = "_dom", product, seats, note, sig, nested
    }

    static let fieldOptions: [String: FieldOptions] = [
        "_dom": .sign("license"),
        "product": .sign("license", "audit"),
        "seats": .sign("license"),
        "note": FieldOptions(omitEmpty: true, sign: ["license"]),
        "nested": .sign("audit"),
    ]
}

struct Leaf: Codable, Equatable {
    var text: StringValue?

    enum CodingKeys: Int, CodingKey {
        case text = 1
    }
}

struct Frame: Codable, ValueFields {
    var boolField: Bool?
    var numberField: Number?
    var stringField: StringValue?
    var listField: ListValue?
    var mapField: MapValue?
    var timeField: Timestamp?
    var any: Value?
    var strings: [StringValue]?
    var trace: [StringValue]?
    var leaves: [Leaf]?
    var hops: [Leaf]?
    var leaf: Leaf?
    var negative: Number?

    enum CodingKeys: Int, CodingKey {
        case boolField = 1, numberField = 2, stringField = 3, listField = 4, mapField = 5, timeField = 6, any = 7
        case strings = 20, trace = 21, leaves = 30, hops = 31, leaf = 100, negative = -5
    }

    static let fieldOptions: [String: FieldOptions] = ["trace": .repeated, "hops": .repeated]
}

/// A field of one type, named x.
struct Field<T: Codable>: Codable {
    var x: T
}

/// Codec.tsv: what Go's Marshal, Unmarshal, SignBytes and PackStruct write
/// for the twins, and a number unmarshaled into each numeric type.
final class CodecGoldenTests: XCTestCase {

    /// What a test does with one case, whatever its type.
    struct Case {
        let marshal: () throws -> Value
        let pack: () throws -> [UInt8]
        /// Unpacks into the type with a codec, and marshals what it read.
        let remarshal: (ValueCodec, [UInt8]) throws -> Value
        let sign: (String) throws -> [UInt8]
        let packStruct: () throws -> [UInt8]
        /// Unpacks a struct of numbered fields, and packs what it read.
        let repackStruct: ([UInt8]) throws -> [UInt8]

        init<T: Codable>(_ x: T) {
            marshal = { try ValueCodec.default.marshal(x) }
            pack = { try ValueCodec.default.pack(x) }
            remarshal = { codec, wire in try ValueCodec.default.marshal(codec.unpack(wire, as: T.self)) }
            sign = { try ValueCodec.default.signBytes(x, selector: $0) }
            packStruct = { try StructCodec.pack(x) }
            repackStruct = { try StructCodec.pack(StructCodec.unpack($0, as: T.self)) }
        }
    }

    static var cases: [String: Case] {
        var c = [String: Case]()
        c["message/zero"] = Case(Message())
        c["message/full"] = Case(Message(
            account: "vox-abc", device: "dev-1", count: 42, seq: -7, live: true, dhPub: [1, 2, 3, 4],
            opks: ["k1": [9, 9], "k2": [8], "": []], names: ["alice", "bob", ""],
            bundle: Inner(epoch: 100, root: [0xaa, 0xbb]), skipped: "not on the wire"))

        c["all/zero"] = Case(AllTypes())
        var full = AllTypes()
        full.b = true
        full.i8 = -8
        full.i16 = -1600
        full.i32 = -320_000
        full.i64 = -64_000_000_000
        full.u8 = 200
        full.u16 = 60000
        full.u32 = 4_000_000_000
        full.u64 = 18_000_000_000_000_000_000
        full.f32 = 0.1
        full.f64 = 0.1
        full.s = "héllo ✓ 😀"
        full.bin = [0, 1, 0xfe, 0xff]
        full.big = BigInt("1267650600228229401496703205376")!
        full.dec = BigDecimal("-1234.5600")!
        full.at = Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_000)
        full.pi = 7
        full.ps = Inner(epoch: 1, root: [1])
        full.li = [1, -2, .max, .min]
        full.lu = [0, UInt64(Int64.max), UInt64(Int64.max) + 1, .max]
        full.lb = [[1], [], []]
        full.ls = [Inner(epoch: 5), Inner(root: [5])]
        full.ms = ["b": "2", "a": "1", "B": "3", "aa": "4"]
        full.mu = ["max": .max, "one": 1]
        full.v = [1, "x", .null]
        full.any = "text"
        full.plain = 5
        c["all/full"] = Case(full)

        var limits = AllTypes()
        limits.i8 = .min
        limits.i16 = .min
        limits.i32 = .min
        limits.i64 = .min
        limits.u8 = .max
        limits.u16 = .max
        limits.u32 = .max
        limits.u64 = .max
        limits.f32 = .greatestFiniteMagnitude
        limits.f64 = .leastNonzeroMagnitude
        limits.big = BigInt(0)
        limits.dec = BigDecimal(coefficient: 1, exponent: 3)
        limits.at = Timestamp(seconds: -1, nanoseconds: 500_000_000)
        c["all/limits"] = Case(limits)

        var nan = AllTypes()
        // Go's float32(math.NaN()) and math.NaN().
        nan.f32 = Float(bitPattern: 0x7fc0_0000)
        nan.f64 = Double(bitPattern: 0x7ff8_0000_0000_0001)
        nan.any = ["a": 1]
        c["all/nan"] = Case(nan)

        c["optional/empty"] = Case(OptionalFields(id: "x"))
        c["optional/full"] = Case(OptionalFields(id: "x", note: "hi", data: [1], n: 1, f: 0.5, on: true, p: Inner(),
                                                 l: ["a"], m: ["k": 0], v: .some(.null), u: 1))
        c["optional/blank"] = Case(OptionalFields(id: "", data: [], f: -0.0, l: [], m: [:]))

        c["license"] = Case(License(domain: "license/v1", product: "mailnite", seats: 5, sig: [0xde, 0xad],
                                    nested: Inner(epoch: 9, root: [9])))

        c["frame/empty"] = Case(Frame())
        let leaf = Leaf(text: "leaf")
        var frame = Frame()
        frame.boolField = true
        frame.numberField = 123
        frame.stringField = "test"
        frame.listField = [1, 2]
        frame.mapField = ["k": .null]
        frame.timeField = Timestamp(seconds: 1_793_345_319, nanoseconds: 75_000_000)
        frame.any = .binary([1, 2])
        frame.strings = ["a", StringValue(raw: Array("b".utf8))]
        frame.trace = ["edge", "relay"]
        frame.leaves = [leaf, Leaf()]
        frame.hops = [leaf, leaf]
        frame.leaf = leaf
        frame.negative = .double(-0.5)
        c["frame/full"] = Case(frame)
        var blank = Frame()
        blank.strings = []
        blank.trace = []
        blank.leaves = []
        blank.hops = []
        blank.any = .some(.null)
        c["frame/blank"] = Case(blank)
        return c
    }

    func testWritesWhatGoWrites() throws {
        let cases = CodecGoldenTests.cases
        let r = Golden.Report("codec.tsv")
        var written = [String: String]()
        var seen = Set<String>()
        for f in try Golden.load("codec.tsv") where f[0] != "convert" {
            r.lines += 1
            let what = f[0] + " " + f[1]
            guard let x = cases[f[0]] else {
                r.check(false, "case", what, "a twin in CodecGoldenTests", nil)
                continue
            }
            seen.insert(f[0])
            do {
                switch f[1] {
                case "marshal":
                    written[f[0]] = f[2]
                    r.same("marshal", what, f[2], try x.marshal().hex)
                    r.same("pack", what, f[2], Hex.encode(try x.pack()))
                case "remarshal":
                    // What Go wrote reads into the type, and the object read
                    // writes what the Go struct read from the same bytes
                    // writes.
                    let wire = Golden.hex(written[f[0]]!)
                    r.same("unmarshal then marshal", what, f[2], try x.remarshal(.default, wire).hex)
                    r.same("lossless unmarshal then marshal", what, f[2], try x.remarshal(ValueCodec.default.lossless(), wire).hex)
                case let s where s.hasPrefix("sign:"):
                    r.same("signBytes", what, f[2], Hex.encode(try x.sign(String(s.dropFirst(5)))))
                case "struct":
                    r.same("struct pack", what, f[2], Hex.encode(try x.packStruct()))
                    r.same("struct unpack then pack", what, f[2], Hex.encode(try x.repackStruct(Golden.hex(f[2]))))
                default:
                    r.check(false, "kind", what, "a known kind", f[1])
                }
            } catch {
                r.check(false, "threw", what, f[2], "\(error)")
            }
        }
        r.done()
        XCTAssertEqual(Set(cases.keys), seen, "every case has a line")
    }

    // MARK: A number into a field of each numeric type

    private static func field<T: Codable>(_ codec: ValueCodec, _ n: Value, _ type: T.Type, _ show: (T) -> String) -> String {
        do {
            return show(try codec.unmarshal(Value(["x": n]), as: Field<T>.self).x)
        } catch is ValueError {
            return "ERR"
        } catch {
            return "THREW \(error)"
        }
    }

    private static func bits<B: BinaryInteger>(_ b: B, _ width: Int) -> String {
        let h = String(b, radix: 16)
        return String(repeating: "0", count: max(0, width - h.count)) + h
    }

    static func row(_ codec: ValueCodec, _ n: Value) -> String {
        [
            field(codec, n, Int8.self) { String($0) },
            field(codec, n, Int16.self) { String($0) },
            field(codec, n, Int32.self) { String($0) },
            field(codec, n, Int64.self) { String($0) },
            field(codec, n, UInt8.self) { String($0) },
            field(codec, n, UInt16.self) { String($0) },
            field(codec, n, UInt32.self) { String($0) },
            field(codec, n, UInt64.self) { String($0) },
            field(codec, n, Float.self) { $0.isNaN ? "nan" : bits($0.bitPattern, 8) },
            field(codec, n, Double.self) { $0.isNaN ? "nan" : bits($0.bitPattern, 16) },
            field(codec, n, BigInt.self) { $0.description },
            field(codec, n, BigDecimal.self) { GoldenTests.parts($0) },
        ].joined(separator: ",")
    }

    func testConvertsNumbersAsGoConverts() throws {
        let r = Golden.Report("codec.tsv (convert)")
        for f in try Golden.load("codec.tsv") where f[0] == "convert" {
            r.lines += 1
            let n = try Value.unpack(Golden.hex(f[1]))
            r.same("default codec", "\(f[1]) \(n)", f[2], CodecGoldenTests.row(.default, n))
            r.same("lossless codec", "\(f[1]) \(n)", f[3], CodecGoldenTests.row(ValueCodec.default.lossless(), n))
        }
        r.done()
    }
}
