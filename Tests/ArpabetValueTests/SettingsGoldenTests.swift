// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// The settings that are package variables in Go, against settings.tsv: under
/// each configuration, the texts of values, the getters that read them back,
/// the parsers of those texts, map keys made from them, approximate equality
/// and appending to a sparse list.
final class SettingsGoldenTests: XCTestCase {

    override func setUp() {
        ValueSettings.reset()
    }

    override func tearDown() {
        ValueSettings.reset()
    }

    func testSettings() throws {
        let r = Golden.Report("settings.tsv")
        var kinds = Set<String>()
        var set = ""
        for f in try Golden.load("settings.tsv") {
            r.lines += 1
            kinds.insert(f[0])
            let line = set + " | " + f.joined(separator: " ")
            switch f[0] {
            case "set":
                ValueSettings.base64Prefix = Golden.text(f[1])
                ValueSettings.unknownPrefix = Golden.text(f[2])
                ValueSettings.decimalExpDelimiter = Character(Unicode.Scalar(UInt8(f[3])!))
                ValueSettings.precisionLevel = Double(f[4])!
                ValueSettings.firstIndexKey = Int(f[5])!
                set = "[\(ValueSettings.base64Prefix) \(ValueSettings.unknownPrefix) \(ValueSettings.decimalExpDelimiter)]"
            case "text":
                let v = try Value.unpack(Golden.hex(f[1]))
                r.same("description", line, Golden.bytes(f[2]), v.descriptionBytes)
                r.same("jsonify", line, Golden.bytes(f[3]), Array(v.jsonify().utf8))
            case "getters":
                // Where Go panics there is nothing to agree with, and nothing
                // may trap.
                let one = ListValue([try Value.unpack(Golden.hex(f[1]))])
                let string = Value.string(one.string(at: 0)).hex
                let number = Value.number(one.number(at: 0)).hex
                if f[2] != "PANIC" {
                    r.same("string(at:)", line, f[2], string)
                }
                if f[3] != "PANIC" {
                    r.same("number(at:)", line, f[3], number)
                }
            case "parsestring":
                let parsed = StringValue.parse(Text(bytes: Golden.bytes(f[1])))
                r.same("StringValue.parse", line, f[2], Value.string(parsed).hex)
            case "parsenumber":
                let got = Value.number(Coerce.parseNumber(Golden.bytes(f[1]), limits: .default)).hex
                if f[2] != "PANIC" {
                    r.same("Number.parse", line, f[2], got)
                }
            case "unpack":
                let got = (try? Value.unpack(Golden.hex(f[1])).hex) ?? "err"
                r.same("unpack", line, f[2] == "PANIC" ? "err" : f[2], got)
            case "approx":
                guard case .number(let a) = try Value.unpack(Golden.hex(f[1])),
                      case .number(let b) = try Value.unpack(Golden.hex(f[2])) else {
                    r.check(false, "approx", line, "two numbers", nil as String?)
                    continue
                }
                r.same("approxEquals", line, f[3], String(a.approxEquals(b)))
                r.same("approxEquals the other way", line, f[3], String(b.approxEquals(a)))
            case "append":
                var list = ListValue.emptySparse
                list.append(7)
                list.append(8)
                r.same("append", line, f[1], Value.list(list).hex)
                r.same("appending", line, f[1], Value.list(ListValue.emptySparse.appending(7).appending(8)).hex)
            case "appendafter":
                var list = ListValue.emptySparse
                list.put(1, at: 4)
                list.append(2)
                r.same("append after an index", line, f[1], Value.list(list).hex)
                r.same("appending after an index", line, f[1],
                       Value.list(ListValue.emptySparse.putting(1, at: 4).appending(2)).hex)
            default:
                r.check(false, "kind", line, "a known kind", f[0])
            }
        }
        r.done()
        let all: Set<String> = ["set", "text", "getters", "parsestring", "parsenumber", "unpack", "approx", "append", "appendafter"]
        XCTAssertTrue(kinds.isSuperset(of: all), "settings.tsv lacks a kind: \(kinds)")
    }

    func testTheyAreAsInGoUntilSet() throws {
        XCTAssertEqual("base64,", ValueSettings.base64Prefix)
        XCTAssertEqual("data:application/x-msgpack-ext;", ValueSettings.unknownPrefix)
        XCTAssertEqual("x", ValueSettings.decimalExpDelimiter)
        XCTAssertEqual(0.00001, ValueSettings.precisionLevel)
        XCTAssertEqual(0, ValueSettings.firstIndexKey)
        XCTAssertFalse(ValueSettings.legacyBigNumbers)

        let binary = Value.binary([1, 2])
        let ext = Value.unknown(ExtensionValue(type: 7, data: [1, 2]))
        let decimal = Value(try XCTUnwrap(BigDecimal("123.567")))
        XCTAssertEqual("base64,AQI", binary.description)
        XCTAssertEqual("\"base64,AQI\"", binary.jsonify())
        XCTAssertEqual("data:application/x-msgpack-ext;base64,BwEC", ext.description)
        XCTAssertEqual("0x01e2afx-03", decimal.description)
        XCTAssertEqual(binary, .string(StringValue.parse("base64,AQI")))
        XCTAssertEqual(decimal, .number(Number.parse("0x01e2afx-03")))
        XCTAssertTrue(Number(1.0).approxEquals(Number(1.000001)))
        XCTAssertFalse(Number(1.0).approxEquals(Number(1.1)))
        XCTAssertEqual("810007", Value.list(ListValue.emptySparse.appending(7)).hex)
    }

    func testTheyChangeTheTextAndNotTheBytes() throws {
        let binary = Value.binary([1, 2])
        let ext = Value.unknown(ExtensionValue(type: 7, data: [1, 2]))
        let decimal = Value(try XCTUnwrap(BigDecimal("123.567")))
        let all: Value = [binary, ext, decimal]
        let bytes = all.hex
        let json = try all.json(.canonical)

        ValueSettings.base64Prefix = "b64:"
        ValueSettings.unknownPrefix = "ext:"
        ValueSettings.decimalExpDelimiter = "^"
        XCTAssertEqual("b64:AQI", binary.description)
        XCTAssertEqual("ext:b64:BwEC", ext.description)
        XCTAssertEqual("0x01e2af^-03", decimal.description)
        XCTAssertEqual("[\"b64:AQI\",\"ext:b64:BwEC\",\"0x01e2af^-03\"]", all.description)
        // And is read back by the same settings, and no longer by the old.
        XCTAssertEqual(binary, .string(StringValue.parse("b64:AQI")))
        XCTAssertEqual(Value("base64,AQI"), .string(StringValue.parse("base64,AQI")))
        XCTAssertEqual(decimal, .number(Number.parse("0x01e2af^-03")))
        // A getter that reads a string out of another kind goes through its
        // text: an extension whose text starts as a binary's does is read as
        // that binary.
        XCTAssertEqual(StringValue("ext:b64:BwEC"), ListValue([ext]).string(at: 0))
        ValueSettings.unknownPrefix = ""
        XCTAssertEqual(StringValue(raw: [7, 1, 2]), ListValue([ext]).string(at: 0))
        ValueSettings.unknownPrefix = "ext:"
        // The canonical bytes and the lossless JSON are what they were.
        XCTAssertEqual(bytes, all.hex)
        XCTAssertEqual(json, try all.json(.canonical))
        XCTAssertEqual(all, try Value.unpack(Hex.decode(bytes)))

        ValueSettings.precisionLevel = 0.5
        XCTAssertTrue(Number(1).approxEquals(Number(1.4)))
        XCTAssertFalse(Number(1).approxEquals(Number(1.6)))

        ValueSettings.firstIndexKey = 1
        XCTAssertEqual("8201070208", Value.list(ListValue.emptySparse.appending(7).appending(8)).hex)
        var sparse = ListValue.emptySparse
        sparse.append(7)
        XCTAssertEqual("810107", Value.list(sparse).hex)
        // A dense list has no index to start from.
        XCTAssertEqual("9107", Value.list(ListValue.empty.appending(7)).hex)

        XCTAssertEqual("^", ValueSettings.decimalExpDelimiter)
        XCTAssertEqual(BigInt(123), Number.parse("0x7b").bigIntValue)
    }
}
