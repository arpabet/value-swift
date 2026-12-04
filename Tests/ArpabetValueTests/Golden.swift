// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// The golden files written by the Go implementation (conformance/): for a
/// corpus of bytes, texts and numbers, what go.arpabet.com/value gives is what
/// this library must give. The committed corpus is in Resources/golden; a
/// larger one, written with `go run . -out DIR -scale N`, is read instead when
/// the environment variable VALUE_GOLDEN_DIR names it.
enum Golden {

    static var directory: URL {
        if let dir = ProcessInfo.processInfo.environment["VALUE_GOLDEN_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir)
        }
        return resources.appendingPathComponent("golden")
    }

    static var resources: URL {
        Bundle.module.url(forResource: "Resources", withExtension: nil)!
    }

    /// The tab-separated fields of each line.
    static func load(_ name: String) throws -> [[String]] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name))
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: true).map {
            $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }
    }

    /// The bytes of a base64 field; "=" is no bytes.
    static func bytes(_ field: String) -> [UInt8] {
        field == "=" ? [] : [UInt8](Data(base64Encoded: field)!)
    }

    /// The UTF-8 text of a base64 field.
    static func text(_ field: String) -> String {
        String(decoding: bytes(field), as: UTF8.self)
    }

    static func hex(_ field: String) -> [UInt8] {
        try! Hex.decode(field)
    }

    /// Collects the lines that disagree, to report them together.
    final class Report {
        let file: String
        var failures: [String] = []
        var lines = 0

        init(_ file: String) {
            self.file = file
        }

        func check(_ ok: Bool, _ what: String, _ line: Any, _ want: Any?, _ got: Any?) {
            if !ok {
                failures.append("\(what) of \(line)\n      want \(want.map { "\($0)" } ?? "nil")\n      got  \(got.map { "\($0)" } ?? "nil")")
            }
        }

        func same<T: Equatable>(_ what: String, _ line: Any, _ want: T, _ got: T) {
            check(want == got, what, line, want, got)
        }

        func done(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertGreaterThan(lines, 0, "\(self.file) is empty", file: file, line: line)
            if !failures.isEmpty {
                var b = "\(failures.count) disagreements with Go in \(self.file) (\(lines) lines):"
                for f in failures.prefix(25) {
                    b += "\n  " + f
                }
                XCTFail(b, file: file, line: line)
            }
        }
    }
}

extension Value {
    /// The bytes of `description`, which for foreign text may not be UTF-8.
    var descriptionBytes: [UInt8] {
        descriptionText.bytes
    }
}
