// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// UTF-8 text that loses no byte.
///
/// A MessagePack `str` holds bytes, and the Go implementation keeps them
/// whatever they are: a string that is not valid UTF-8 packs again to the
/// bytes it was read from. A Swift `String` is always valid Unicode, so valid
/// text is kept as a `String` and anything else as its bytes. Equality,
/// hashing and order are those of the bytes, never Swift's canonical
/// equivalence, under which "é" and "e\u{301}" would be one key.
struct Text: Sendable {

    enum Storage: Sendable {
        case string(String)
        case invalid([UInt8])
    }

    let storage: Storage

    init(_ string: String) {
        storage = .string(string)
    }

    /// Text of the bytes: a `String` when they are valid UTF-8.
    init<C: Collection>(bytes: C) where C.Element == UInt8 {
        if UTF8Validation.isValid(bytes) {
            storage = .string(String(decoding: bytes, as: UTF8.self))
        } else {
            storage = .invalid(Array(bytes))
        }
    }

    static let empty = Text("")

    var isValid: Bool {
        if case .string = storage {
            return true
        }
        return false
    }

    /// The text as a `String`: bytes that are not UTF-8 become U+FFFD.
    var string: String {
        switch storage {
        case .string(let s):
            return s
        case .invalid(let b):
            return String(decoding: b, as: UTF8.self)
        }
    }

    var bytes: [UInt8] {
        switch storage {
        case .string(let s):
            return Array(s.utf8)
        case .invalid(let b):
            return b
        }
    }

    var utf8Count: Int {
        switch storage {
        case .string(let s):
            return s.utf8.count
        case .invalid(let b):
            return b.count
        }
    }

    var isEmpty: Bool {
        utf8Count == 0
    }

    func withUTF8<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        switch storage {
        case .string(var s):
            return try s.withUTF8(body)
        case .invalid(let b):
            return try b.withUnsafeBufferPointer(body)
        }
    }

    /// Compares the bytes: <0, 0 or >0.
    static func compare(_ a: Text, _ b: Text) -> Int {
        a.withUTF8 { x in
            b.withUTF8 { y in
                compareBytes(x, y)
            }
        }
    }

    /// Compares the bytes of the text with those of a string.
    func compare(_ s: String) -> Int {
        var s = s
        return withUTF8 { x in
            s.withUTF8 { y in
                Text.compareBytes(x, y)
            }
        }
    }

    static func compareBytes(_ x: UnsafeBufferPointer<UInt8>, _ y: UnsafeBufferPointer<UInt8>) -> Int {
        let n = Swift.min(x.count, y.count)
        if n > 0, let xb = x.baseAddress, let yb = y.baseAddress {
            for i in 0..<n where xb[i] != yb[i] {
                return xb[i] < yb[i] ? -1 : 1
            }
        }
        return x.count == y.count ? 0 : (x.count < y.count ? -1 : 1)
    }
}

extension Text: Hashable, Comparable {
    static func == (a: Text, b: Text) -> Bool {
        switch (a.storage, b.storage) {
        case (.string(let x), .string(let y)):
            guard x.utf8.count == y.utf8.count else {
                return false
            }
            return a.withUTF8 { p in
                b.withUTF8 { q in
                    p.count == 0 || memcmp(p.baseAddress!, q.baseAddress!, p.count) == 0
                }
            }
        case (.invalid(let x), .invalid(let y)):
            return x == y
        default:
            return false // valid and invalid bytes are never the same
        }
    }

    static func < (a: Text, b: Text) -> Bool {
        compare(a, b) < 0
    }

    func hash(into hasher: inout Hasher) {
        withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        hasher.combine(utf8Count)
    }
}

/// UTF-8 read exactly as Go's unicode/utf8 reads it.
enum UTF8Validation {

    /// Go's `utf8.Valid`.
    static func isValid<C: Collection>(_ bytes: C) -> Bool where C.Element == UInt8 {
        if let r = bytes.withContiguousStorageIfAvailable({ isValid(buffer: $0) }) {
            return r
        }
        return Array(bytes).withUnsafeBufferPointer { isValid(buffer: $0) }
    }

    static func isValid(buffer b: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0
        let n = b.count
        while i < n {
            if b[i] < 0x80 {
                i += 1
                continue
            }
            let (r, size) = decode(b, at: i)
            if r == 0xfffd && size == 1 {
                return false
            }
            i += size
        }
        return true
    }

    /// Go's `utf8.DecodeRune` at an offset: the character and its length in
    /// bytes, or U+FFFD and 1 for a byte that does not begin a valid
    /// sequence.
    @inline(__always)
    static func decode(_ b: UnsafeBufferPointer<UInt8>, at i: Int) -> (UInt32, Int) {
        let n = b.count - i
        let c0 = b[i]
        if c0 < 0x80 {
            return (UInt32(c0), 1)
        }
        let invalid: (UInt32, Int) = (0xfffd, 1)
        if c0 < 0xc2 || c0 > 0xf4 {
            return invalid
        }
        if c0 < 0xe0 {
            guard n >= 2, b[i + 1] & 0xc0 == 0x80 else {
                return invalid
            }
            return (UInt32(c0 & 0x1f) << 6 | UInt32(b[i + 1] & 0x3f), 2)
        }
        guard n >= 2 else {
            return invalid
        }
        let c1 = b[i + 1]
        // The range the second byte must lie in.
        let lo: UInt8, hi: UInt8
        switch c0 {
        case 0xe0: (lo, hi) = (0xa0, 0xbf)
        case 0xed: (lo, hi) = (0x80, 0x9f)
        case 0xf0: (lo, hi) = (0x90, 0xbf)
        case 0xf4: (lo, hi) = (0x80, 0x8f)
        default: (lo, hi) = (0x80, 0xbf)
        }
        guard c1 >= lo && c1 <= hi else {
            return invalid
        }
        if c0 < 0xf0 {
            guard n >= 3, b[i + 2] & 0xc0 == 0x80 else {
                return invalid
            }
            return (UInt32(c0 & 0x0f) << 12 | UInt32(c1 & 0x3f) << 6 | UInt32(b[i + 2] & 0x3f), 3)
        }
        guard n >= 4, b[i + 2] & 0xc0 == 0x80, b[i + 3] & 0xc0 == 0x80 else {
            return invalid
        }
        return (UInt32(c0 & 0x07) << 18 | UInt32(c1 & 0x3f) << 12 | UInt32(b[i + 2] & 0x3f) << 6
                    | UInt32(b[i + 3] & 0x3f), 4)
    }
}

/// How `jsonify()` writes text: Go's `quoteJSON` (v1.6.2).
enum GoQuote {

    /// Go's `strconv.IsPrint`, by the table of the Go release the corpus is
    /// written with, whatever Unicode version the platform has.
    static func isPrint(_ r: UInt32) -> Bool {
        if r < 0x80 {
            return r >= 0x20 && r < 0x7f
        }
        let ranges = GoPrint.ranges
        var lo = 0
        var hi = ranges.count / 2 - 1
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if ranges[2 * mid] <= r {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return ranges[2 * lo] <= r && r <= ranges[2 * lo + 1]
    }

    /// Writes text as a JSON string, in the rendering of `jsonify()`: a
    /// printable character as it is, any other escaped. It is
    /// `strconv.Quote` wherever that gives JSON, and JSON where it does not:
    /// `\a`, `\v` and `\xNN` of a control character are written `\u00NN`, a
    /// character beyond the basic plane that is not printable is written as
    /// its surrogate pair, and a byte that is not UTF-8 as U+FFFD.
    static func quote(_ text: Text, into out: inout [UInt8]) {
        text.withUTF8 { quote($0, into: &out) }
    }

    static func quote(_ b: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        var i = 0
        let n = b.count
        while i < n {
            let c = b[i]
            if c < 0x80 {
                i += 1
                switch c {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"):
                    out.append(UInt8(ascii: "\\"))
                    out.append(c)
                case 0x08:
                    out.append(UInt8(ascii: "\\"))
                    out.append(UInt8(ascii: "b"))
                case 0x0c:
                    out.append(UInt8(ascii: "\\"))
                    out.append(UInt8(ascii: "f"))
                case 0x0a:
                    out.append(UInt8(ascii: "\\"))
                    out.append(UInt8(ascii: "n"))
                case 0x0d:
                    out.append(UInt8(ascii: "\\"))
                    out.append(UInt8(ascii: "r"))
                case 0x09:
                    out.append(UInt8(ascii: "\\"))
                    out.append(UInt8(ascii: "t"))
                default:
                    if c >= 0x20 && c != 0x7f {
                        out.append(c)
                    } else {
                        escape(UInt32(c), into: &out)
                    }
                }
                continue
            }
            let (r, size) = UTF8Validation.decode(b, at: i)
            if r == 0xfffd && size == 1 {
                escape(0xfffd, into: &out)
            } else if isPrint(r) {
                out.append(contentsOf: UnsafeBufferPointer(rebasing: b[i..<i + size]))
            } else if r < 0x10000 {
                escape(r, into: &out)
            } else {
                let v = r - 0x10000
                escape(0xd800 + (v >> 10), into: &out)
                escape(0xdc00 + (v & 0x3ff), into: &out)
            }
            i += size
        }
        out.append(UInt8(ascii: "\""))
    }

    /// The `\uNNNN` escape of a UTF-16 code unit, in lower case.
    static func escape(_ unit: UInt32, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\\"))
        out.append(UInt8(ascii: "u"))
        for shift in stride(from: 12, through: 0, by: -4) {
            out.append(Hex.digits[Int((unit >> UInt32(shift)) & 0xf)])
        }
    }
}
