// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// How `jsonify()` quotes text, against isprint.tsv (the characters Go's
/// strconv.IsPrint calls printable) and quote.tsv (texts and map keys quoted
/// by Go's Jsonify).
final class QuoteGoldenTests: XCTestCase {

    func testEveryCharacterIsPrintableAsInGo() throws {
        let lines = try Golden.load("isprint.tsv")
        XCTAssertEqual("unicode", lines[0][0])
        XCTAssertEqual(lines[0][1], GoPrint.unicode,
                       "GoPrint.swift is of another Unicode version than the corpus: in conformance/, "
                           + "go run . -swift-table ../Sources/ArpabetValue/GoPrint.swift")
        var printable = [Bool](repeating: false, count: 0x110000)
        for f in lines.dropFirst() {
            let first = try XCTUnwrap(Int(f[0], radix: 16))
            let last = try XCTUnwrap(Int(f[1], radix: 16))
            for c in first...last {
                printable[c] = true
            }
        }
        var wrong = 0
        var firstWrong = -1
        for c in 0..<0x110000 where GoQuote.isPrint(UInt32(c)) != printable[c] {
            wrong += 1
            if firstWrong < 0 {
                firstWrong = c
            }
        }
        XCTAssertEqual(0, wrong, "\(wrong) characters are printable where Go says otherwise, the first U+"
            + String(Swift.max(firstWrong, 0), radix: 16))
    }

    func testTextIsQuotedAsInGo() throws {
        let r = Golden.Report("quote.tsv")
        for f in try Golden.load("quote.tsv") {
            r.lines += 1
            // The text may be bytes that are not UTF-8, which a Text keeps.
            let text = Text(bytes: Golden.bytes(f[0]))
            r.same("jsonify of text", f[0], Golden.bytes(f[1]), Array(Value.string(StringValue(text: text)).jsonify().utf8))
            let map = MapValue(slots: [MapValue.Slot(key: text, value: .bool(true))])
            r.same("jsonify of a key", f[0], Golden.bytes(f[2]), Array(Value.map(map).jsonify().utf8))
        }
        r.done()
    }

    func testCharactersOfRecentUnicodeArePrintable() {
        // Assigned in Unicode 14 to 17: written as they are, as Go writes
        // them, whatever Unicode the platform knows.
        for c: UInt32 in [0x1FAE0, 0x1FAE8, 0x0870, 0x1E030, 0x31350] {
            XCTAssertTrue(GoQuote.isPrint(c), "U+" + String(c, radix: 16))
            let s = String(Character(Unicode.Scalar(c)!))
            XCTAssertEqual("\"" + s + "\"", Value(s).jsonify())
        }
    }
}
