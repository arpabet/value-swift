// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// Checks the library against the golden files written by the Go
/// implementation (conformance/main.go).
final class GoldenTests: XCTestCase {

    override func setUp() {
        ValueSettings.reset()
    }

    func testUnpack() throws {
        let r = Golden.Report("unpack.tsv")
        for f in try Golden.load("unpack.tsv") {
            r.lines += 1
            let input = f[0]
            let data = Golden.hex(input)
            var v: Value?
            var error: String?
            do {
                v = try Value.unpack(data)
            } catch let e as ValueError {
                error = e.description
            } catch {
                r.check(false, "unpack threw", input, "a value or a ValueError", "\(error)")
                continue
            }
            if f[1] != "ok" {
                r.check(v == nil, "unpack", input, "an error", v?.hex)
                continue
            }
            guard let v = v else {
                r.check(false, "unpack", input, f[2], error)
                continue
            }
            r.same("repack", input, f[2], v.hex)

            // The same value from an unpacker fed a byte at a time, and from
            // its own canonical bytes.
            var unpacker = Unpacker()
            var streamed: Value?
            for b in data {
                unpacker.append([b])
                do {
                    streamed = try unpacker.next()
                    break
                } catch let e as ValueError where e.code == .unexpectedEnd {
                    continue
                }
            }
            r.check(streamed == v, "fed a byte at a time", input, v.hex, streamed?.hex)
            let again = try Value.unpack(v.pack())
            r.check(v == again && again == v && v.hashValue == again.hashValue, "equality after repack", input, v, again)

            for col in 3...4 {
                let mode: JSONMode = col == 3 ? .canonical : .relaxed
                let json = try? v.json(mode)
                if f[col] == "ERR" {
                    r.check(json == nil, "json \(mode)", input, "an error", json)
                    continue
                }
                r.same("json \(mode)", input, Golden.bytes(f[col]), json.map { Array($0.utf8) } ?? [])
                if let json = json, mode == .canonical {
                    let back = (try? Value.parseJSON(json).hex) ?? "ERR"
                    r.same("canonical json read back", input, f[7], back)
                }
            }
            if f[5] != "-" {
                r.same("description", input, Golden.bytes(f[5]), v.descriptionBytes)
                r.same("jsonify", input, Golden.bytes(f[6]), Array(v.jsonify().utf8))
            }
        }
        r.done()
    }

    func testJSON() throws {
        let r = Golden.Report("json.tsv")
        for f in try Golden.load("json.tsv") {
            r.lines += 1
            let data = Golden.bytes(f[0])
            let shown = String(decoding: data, as: UTF8.self)
            var v: Value?
            var failure: String?
            do {
                v = try Value.parseJSON(data)
            } catch {
                failure = "\(error)"
            }
            if f[1] == "ok" {
                r.same("parseJSON", shown, f[2], v?.hex ?? failure ?? "")
                if v != nil, UTF8Validation.isValid(data) {
                    let s = String(decoding: data, as: UTF8.self)
                    // The text is the same from a String.
                    r.same("parseJSON of a String", shown, f[2], (try? Value.parseJSON(s).hex) ?? "ERR")
                }
            } else {
                // Where Go refuses the text, and where it panics, there is no
                // value.
                r.check(v == nil, "parseJSON", shown, "an error", v?.hex)
            }
        }
        r.done()
    }

    static func parts(_ d: BigDecimal) -> String {
        "\(d.coefficient)|\(d.exponent)"
    }

    func testDoubles() throws {
        let r = Golden.Report("double.tsv")
        for f in try Golden.load("double.tsv") {
            r.lines += 1
            let bits = UInt64(f[0], radix: 16)!
            let d = Double(bitPattern: bits)
            let n = Number.double(d)
            r.same("text", f[0], f[1], DoubleFormat.text(d))
            r.same("description", f[0], f[2], n.description)
            r.same("jsonify", f[0], f[3], Value.number(n).jsonify())
            let exact = (try? n.exactDecimal()).map(GoldenTests.parts) ?? "ERR"
            r.same("exact decimal", f[0], f[4], exact)
            let dec = n.decimalValue.map(GoldenTests.parts) ?? "PANIC"
            r.same("decimal", f[0], f[5], dec)
            if d.isFinite {
                // The shortest text reads back as the same double.
                let back = Coerce.parseFloat(Array(DoubleFormat.text(d).utf8)).map { String(format: "%016llx", $0.bitPattern) }
                r.same("text read back", f[0], f[0], back ?? "nil")
            }
        }
        r.done()
    }

    func testFloats() throws {
        let r = Golden.Report("float.tsv")
        for f in try Golden.load("float.tsv") {
            r.lines += 1
            let x = Float(bitPattern: UInt32(f[0], radix: 16)!)
            let g = DoubleFormat.shortest(Swift.abs(x))
            r.same("shortest digits", f[0], f[1] + " " + f[2], String(decoding: g.digits, as: UTF8.self) + " \(g.point)")
        }
        r.done()
    }

    func testTimestamps() throws {
        let r = Golden.Report("timestamp.tsv")
        for f in try Golden.load("timestamp.tsv") {
            r.lines += 1
            let t = Timestamp(seconds: Int64(f[0])!, nanoseconds: Int64(f[1])!)
            let line = f[0] + " " + f[1]
            r.same("description", line, f[2], t.description)
            r.same("pack", line, f[3], Value.timestamp(t).hex)
            r.same("unpack", line, Value.timestamp(t), try Value.unpack(Golden.hex(f[3])))
        }
        r.done()
    }

    func testTimestampParse() throws {
        let r = Golden.Report("timestamp_parse.tsv")
        for f in try Golden.load("timestamp_parse.tsv") {
            r.lines += 1
            let text = Golden.bytes(f[0])
            var got: String
            do {
                let t = try RFC3339.parse(text)
                got = "ok \(t.seconds) \(t.nanoseconds)"
            } catch {
                got = "err"
            }
            r.same("parse", String(decoding: text, as: UTF8.self), f[1] == "ok" ? "ok \(f[2]) \(f[3])" : "err", got)
        }
        r.done()
    }

    private static func attempt(_ onConversion: String, _ body: () throws -> String) -> String {
        do {
            return try body()
        } catch let e as ValueError where e.code == .conversion {
            return onConversion
        } catch {
            return "\(error)"
        }
    }

    func testNumbers() throws {
        let r = Golden.Report("number.tsv")
        for f in try Golden.load("number.tsv") {
            r.lines += 1
            let input = f[0]
            guard case .number(let n) = try Value.unpack(Golden.hex(input)) else {
                r.check(false, "unpack", input, "a number", nil as String?)
                continue
            }
            r.same("description", input, f[1], n.description)
            if f[2] != "-" {
                r.same("int64Value", input, f[2], String(n.int64Value))
            }
            if f[3] == "nan" {
                r.check(n.isNaN && n.doubleValue.isNaN, "doubleValue", input, "NaN", n.doubleValue)
            } else {
                r.same("doubleValue", input, f[3], String(format: "%016llx", n.doubleValue.bitPattern))
            }
            r.same("bigIntValue", input, f[4], n.bigIntValue.map { "\($0)" } ?? "PANIC")
            r.same("decimalValue", input, f[5], n.decimalValue.map(GoldenTests.parts) ?? "PANIC")
            r.same("exactBigInt", input, f[6], GoldenTests.attempt("ERR") { "\(try n.exactBigInt())" })
            r.same("exactDecimal", input, f[7], GoldenTests.attempt("ERR") { GoldenTests.parts(try n.exactDecimal()) })
            let ints = f[8].split(separator: ",").map(String.init)
            for (i, bits) in [8, 16, 32, 64].enumerated() {
                r.same("int\(bits)", input, ints[2 * i], GoldenTests.attempt("ERR") { "\(try n.exactInt(bits: bits))" })
                r.same("uint\(bits)", input, ints[2 * i + 1], GoldenTests.attempt("ERR") { "\(try n.exactUInt(bits: bits))" })
            }
            let f64 = GoldenTests.attempt("ERR") {
                let d = try n.exactDouble()
                return d.isNaN ? "nan" : String(format: "%016llx", d.bitPattern)
            }
            let want64 = f[9] != "ERR" && Double(bitPattern: UInt64(f[9], radix: 16)!).isNaN ? "nan" : f[9]
            r.same("exactDouble", input, want64, f64)
            let f32 = GoldenTests.attempt("ERR") {
                let x = try n.exactFloat()
                return x.isNaN ? "nan" : String(format: "%08x", x.bitPattern)
            }
            let want32 = f[10] != "ERR" && Float(bitPattern: UInt32(f[10], radix: 16)!).isNaN ? "nan" : f[10]
            r.same("exactFloat", input, want32, f32)
        }
        r.done()
    }

    func testParse() throws {
        let r = Golden.Report("parse.tsv")
        for f in try Golden.load("parse.tsv") {
            r.lines += 1
            let text = Golden.bytes(f[0])
            let shown = String(decoding: text, as: UTF8.self)
            let n = Coerce.parseNumber(text, limits: .default) // Go may panic; this must not
            if f[1] != "PANIC" {
                r.same("Number.parse", shown, f[1], Value.number(n).hex)
            }
            r.same("parseBoolean", shown, f[2], Coerce.parseBoolean(text) ? "true" : "false")
            r.same("StringValue.parse", shown, f[3], Value.string(StringValue.parse(Text(bytes: text))).hex)
        }
        r.done()
    }

    func testBase64() throws {
        let r = Golden.Report("base64.tsv")
        for f in try Golden.load("base64.tsv") {
            r.lines += 1
            let text = Golden.bytes(f[0])
            let shown = String(decoding: text, as: UTF8.self)
            r.same("padded", shown, f[1], GoldenTests.attemptBase64(text, padded: true))
            r.same("raw", shown, f[2], GoldenTests.attemptBase64(text, padded: false))
        }
        r.done()
    }

    private static func attemptBase64(_ text: [UInt8], padded: Bool) -> String {
        guard let b = try? Base64.decode(text, padded: padded) else {
            return "ERR"
        }
        return "ok:" + Hex.encode(b)
    }
}
