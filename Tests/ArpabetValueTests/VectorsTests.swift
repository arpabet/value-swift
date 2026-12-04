// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// The conformance vectors of the canonical form: canonical.json is
/// testdata/canonical.json of go.arpabet.com/value, copied unchanged. Every
/// implementation must produce exactly these bytes for these values and decode
/// them back to equal values, give the String and JSON renderings where the
/// file specifies them, and write and read the canonical lossless JSON of each.
final class VectorsTests: XCTestCase {

    override func setUp() {
        ValueSettings.reset()
    }

    static func build(_ v: MapValue) throws -> Value {
        let kind = try XCTUnwrap(v["kind"]?.string)
        let text = v["text"]?.string ?? ""
        switch kind {
        case "null":
            return .null
        case "bool":
            return try XCTUnwrap(v["value"])
        case "long":
            return .number(.long(try XCTUnwrap(Int64(text))))
        case "double":
            return .number(.double(try XCTUnwrap(Double(text))))
        case "bigint":
            return .number(.bigInt(try XCTUnwrap(BigInt(text))))
        case "decimal":
            return .number(.decimal(try XCTUnwrap(BigDecimal(text))))
        case "str":
            return Value(text)
        case "bin":
            return .binary(try Hex.decode(try XCTUnwrap(v["hex"]?.string)))
        case "timestamp":
            let seconds = try XCTUnwrap(v["seconds"]?.int64)
            let nanos = try XCTUnwrap(v["nanos"]?.int64)
            return .timestamp(Timestamp(seconds: seconds, nanoseconds: nanos))
        case "ext":
            let tag = try XCTUnwrap(v["tag"]?.int64)
            return .unknown(ExtensionValue(type: Int8(tag), data: try Hex.decode(try XCTUnwrap(v["hex"]?.string))))
        case "list":
            return .list(ListValue(try XCTUnwrap(v["items"]?.list).map { try build(XCTUnwrap($0.map)) }))
        case "map":
            var m = MapValue()
            for e in try XCTUnwrap(v["entries"]?.map) {
                m.put(try build(XCTUnwrap(e.value.map)), forKey: e.key)
            }
            return .map(m)
        default:
            throw ValueError(.argument, "unknown vector kind \(kind)")
        }
    }

    func testCanonicalVectors() throws {
        // Found as the golden files are: Foundation 5.9 on Linux crashes when
        // url(forResource:withExtension:) is given a path in the name.
        let data = try Data(contentsOf: Golden.resources.appendingPathComponent("canonical.json"))
        let vectors = try XCTUnwrap(Value.parseJSON(data)["vectors"]?.list)
        XCTAssertGreaterThanOrEqual(vectors.count, 80, "the file holds the vectors")

        var seen = Set<String>()
        for item in vectors {
            let vec = try XCTUnwrap(item.map)
            let name = try XCTUnwrap(vec["name"]?.string)
            XCTAssertTrue(seen.insert(name).inserted, "duplicate vector \(name)")
            let hex = try XCTUnwrap(vec["hex"]?.string)

            let v = try VectorsTests.build(XCTUnwrap(vec["value"]?.map))
            XCTAssertEqual(hex, v.hex, "encoding of \(name)")

            let back = try Value.unpack(Hex.decode(hex))
            XCTAssertEqual(v, back, "\(name) decodes to an equal value")
            XCTAssertEqual(v.hashValue, back.hashValue, name)
            XCTAssertEqual(hex, back.hex, "re-encoding of \(name)")

            if let text = vec["text"]?.string {
                XCTAssertEqual(text, v.description, "description of \(name)")
            }
            if let json = vec["json"]?.string {
                XCTAssertEqual(json, v.jsonify(), "JSON of \(name)")
            }
            let canonical = try XCTUnwrap(vec["jsonCanonical"]?.string, "\(name) has its canonical JSON")
            XCTAssertEqual(canonical, try v.json(.canonical), "canonical JSON of \(name)")
            XCTAssertEqual(hex, try Value.parseJSON(canonical).hex, "canonical JSON of \(name) read back")
        }
        XCTAssertFalse(seen.isEmpty)
    }
}
