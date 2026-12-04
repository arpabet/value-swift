// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// Lower-case hexadecimal, as Go's encoding/hex writes and reads it.
enum Hex {

    static let digits: [UInt8] = Array("0123456789abcdef".utf8)

    static func encode<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count * 2)
        for b in bytes {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func append(_ b: UInt8, to out: inout [UInt8]) {
        out.append(digits[Int(b >> 4)])
        out.append(digits[Int(b & 0x0f)])
    }

    /// Decodes hex of either case; an odd length or another character is
    /// refused.
    static func decode<S: StringProtocol>(_ text: S) throws -> [UInt8] {
        let utf8 = Array(text.utf8)
        guard utf8.count % 2 == 0 else {
            throw ValueError.malformed("hex of odd length \(utf8.count)")
        }
        var out = [UInt8]()
        out.reserveCapacity(utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let hi = digit(utf8[i]) else {
                throw ValueError.malformed("invalid hex character at \(i)")
            }
            guard let lo = digit(utf8[i + 1]) else {
                throw ValueError.malformed("invalid hex character at \(i + 1)")
            }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    static func digit(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return c - UInt8(ascii: "A") + 10
        default:
            return nil
        }
    }
}
