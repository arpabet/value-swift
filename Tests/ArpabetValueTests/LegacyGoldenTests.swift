// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// The payloads of big integers and decimals in the layouts of Go versions
/// before v1.5.0, against legacy.tsv: read by `Legacy` always, and by the
/// decoders while `ValueSettings.legacyBigNumbers` is set.
final class LegacyGoldenTests: XCTestCase {

    override func setUp() {
        ValueSettings.reset()
    }

    override func tearDown() {
        ValueSettings.reset()
    }

    private static func bytes(_ field: String) -> [UInt8] {
        field == "=" ? [] : Golden.hex(field)
    }

    func testLegacy() throws {
        let r = Golden.Report("legacy.tsv")
        ValueSettings.legacyBigNumbers = true
        for f in try Golden.load("legacy.tsv") {
            r.lines += 1
            let line = f[0] + " " + f[1]
            let want = f[2] == "PANIC" ? "err" : f[2]
            var got: String
            do {
                switch f[0] {
                case "bigint":
                    let payload = LegacyGoldenTests.bytes(f[1])
                    got = "\(try Legacy.unpackBigInt(payload))"
                    // The decoder gives the same number for the same payload.
                    let v = try Reader.extension(type: ExtensionValue.bigIntType, data: payload, limits: .default)
                    r.same("type", line, NumberType.bigInt, v.number?.type)
                    r.same("as an extension", line, got, v.number?.bigIntValue.map { "\($0)" })
                case "decimal":
                    let payload = LegacyGoldenTests.bytes(f[1])
                    got = GoldenTests.parts(try Legacy.unpackDecimal(payload))
                    let v = try Reader.extension(type: ExtensionValue.decimalType, data: payload, limits: .default)
                    r.same("type", line, NumberType.decimal, v.number?.type)
                    r.same("as an extension", line, got, v.number?.decimalValue.map(GoldenTests.parts))
                case "unpack":
                    let data = LegacyGoldenTests.bytes(f[1])
                    let v = try Value.unpack(data)
                    got = v.hex
                    var unpacker = Unpacker(data)
                    r.same("unpacker", line, got, try unpacker.next()?.hex)
                case "json":
                    got = try Value.parseJSON(Golden.bytes(f[1])).hex
                default:
                    got = "unknown kind"
                }
            } catch is ValueError {
                got = "err"
            } catch {
                got = "threw \(error)"
            }
            r.same(f[0], line, want, got)
        }
        r.done()
    }

    /// The test of the Go implementation, bignum_test.go.
    func testTheLayoutIsChosenByTheSwitch() throws {
        let legacyBigInt = try Hex.decode("d501027b") // 123
        let legacyDecimal = try Hex.decode("d702fffffffd0201e2af") // 123.567

        // Without the switch the same bytes are another number: nothing tells
        // the layouts apart.
        XCTAssertFalse(ValueSettings.legacyBigNumbers)
        XCTAssertEqual(BigInt(635), try Value.unpack(legacyBigInt).number?.bigIntValue)

        ValueSettings.legacyBigNumbers = true
        XCTAssertTrue(ValueSettings.legacyBigNumbers)
        XCTAssertEqual(Value(BigInt(123)), try Value.unpack(legacyBigInt))
        XCTAssertEqual(Value(try XCTUnwrap(BigDecimal("123.567"))), try Value.unpack(legacyDecimal))
        // Packing writes the layout in use now, so reading and packing
        // migrates.
        XCTAssertEqual("d4017b", try Value.unpack(legacyBigInt).hex)
        XCTAssertEqual("c7070200000003" + "01e2af", try Value.unpack(legacyDecimal).hex)
        // The limits apply as ever.
        var shallow = Limits.default
        shallow.maxDepth = 1
        XCTAssertThrowsError(try Value.unpack(Hex.decode("9191d501027b"), limits: shallow))

        ValueSettings.legacyBigNumbers = false
        XCTAssertEqual(BigInt(635), try Value.unpack(legacyBigInt).number?.bigIntValue)

        // The two functions read the old layouts whatever the switch says.
        XCTAssertEqual(BigInt(-123), try Legacy.unpackBigInt([0x03, 0x7b]))
        XCTAssertEqual(try XCTUnwrap(BigDecimal("123.567")), try Legacy.unpackDecimal(Hex.decode("fffffffd0201e2af")))
        XCTAssertThrowsError(try Legacy.unpackBigInt([0x09]))
        XCTAssertThrowsError(try Legacy.unpackDecimal([0x00]))
    }
}
