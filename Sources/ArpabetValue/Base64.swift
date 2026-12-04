// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// Standard-alphabet base64, with and without padding, read exactly as Go's
/// encoding/base64 reads it: line breaks are skipped, the bits left over in
/// the last character are not checked, and anything else out of place is
/// refused. Foundation's decoder differs in all three, so the library has its
/// own.
enum Base64 {

    static let alphabet: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    static let decodeMap: [UInt8] = {
        var map = [UInt8](repeating: 0xff, count: 256)
        for (i, c) in alphabet.enumerated() {
            map[Int(c)] = UInt8(i)
        }
        return map
    }()

    /// Go's `base64.StdEncoding.EncodeToString`.
    static func encodeStd<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        var out = [UInt8]()
        encode(bytes, padded: true, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    /// Go's `base64.RawStdEncoding.EncodeToString`.
    static func encodeRawStd<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        var out = [UInt8]()
        encode(bytes, padded: false, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    static func encode<C: Collection>(_ bytes: C, padded: Bool, into out: inout [UInt8]) where C.Element == UInt8 {
        let count = bytes.count
        out.reserveCapacity(out.count + (count + 2) / 3 * 4)
        var it = bytes.makeIterator()
        var remaining = count
        while remaining >= 3 {
            let v = UInt32(it.next()!) << 16 | UInt32(it.next()!) << 8 | UInt32(it.next()!)
            out.append(alphabet[Int(v >> 18)])
            out.append(alphabet[Int(v >> 12 & 63)])
            out.append(alphabet[Int(v >> 6 & 63)])
            out.append(alphabet[Int(v & 63)])
            remaining -= 3
        }
        if remaining == 1 {
            let v = UInt32(it.next()!) << 16
            out.append(alphabet[Int(v >> 18)])
            out.append(alphabet[Int(v >> 12 & 63)])
            if padded {
                out.append(UInt8(ascii: "="))
                out.append(UInt8(ascii: "="))
            }
        } else if remaining == 2 {
            let v = UInt32(it.next()!) << 16 | UInt32(it.next()!) << 8
            out.append(alphabet[Int(v >> 18)])
            out.append(alphabet[Int(v >> 12 & 63)])
            out.append(alphabet[Int(v >> 6 & 63)])
            if padded {
                out.append(UInt8(ascii: "="))
            }
        }
    }

    /// Go's `base64.StdEncoding.DecodeString`.
    static func decodeStd<S: StringProtocol>(_ text: S) throws -> [UInt8] {
        try decode(Array(text.utf8), padded: true)
    }

    /// Go's `base64.RawStdEncoding.DecodeString`.
    static func decodeRawStd<S: StringProtocol>(_ text: S) throws -> [UInt8] {
        try decode(Array(text.utf8), padded: false)
    }

    /// Standard base64, padded or not, as the JSON wrappers take it: padded
    /// when the text ends in padding or has a multiple of four characters.
    static func decodeJSON(_ text: [UInt8], limits: Limits) throws -> [UInt8] {
        var n = text.count
        while n > 0 && text[n - 1] == UInt8(ascii: "=") {
            n -= 1
        }
        _ = try limits.checkByteLength(UInt64(n) * 6 / 8)
        if text.last == UInt8(ascii: "=") || text.count % 4 == 0 {
            return try decode(text, padded: true)
        }
        return try decode(text, padded: false)
    }

    static func decode(_ src: [UInt8], padded: Bool) throws -> [UInt8] {
        let n = src.count
        var out = [UInt8]()
        out.reserveCapacity(n / 4 * 3 + 3)
        var si = 0
        let newline = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r"), pad = UInt8(ascii: "=")
        while si < n {
            var d: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
            var dlen = 4
            var j = 0
            quantum: while j < 4 {
                if si == n {
                    if j == 0 {
                        return out
                    }
                    if j == 1 || padded {
                        throw corrupt(si - j)
                    }
                    dlen = j
                    break quantum
                }
                let c = src[si]
                si += 1
                let v = decodeMap[Int(c)]
                if v != 0xff {
                    switch j {
                    case 0: d.0 = UInt32(v)
                    case 1: d.1 = UInt32(v)
                    case 2: d.2 = UInt32(v)
                    default: d.3 = UInt32(v)
                    }
                    j += 1
                    continue
                }
                if c == newline || c == cr {
                    continue
                }
                if !padded || c != pad {
                    throw corrupt(si - 1)
                }
                // The end, with padding.
                switch j {
                case 0, 1:
                    throw corrupt(si - 1)
                case 2:
                    // "==" is expected; the first "=" is consumed.
                    while si < n && (src[si] == newline || src[si] == cr) {
                        si += 1
                    }
                    if si == n {
                        throw corrupt(n)
                    }
                    if src[si] != pad {
                        throw corrupt(si - 1)
                    }
                    si += 1
                default:
                    break
                }
                while si < n && (src[si] == newline || src[si] == cr) {
                    si += 1
                }
                if si < n {
                    throw corrupt(si)
                }
                dlen = j
                break quantum
            }
            let val = d.0 << 18 | d.1 << 12 | d.2 << 6 | d.3
            switch dlen {
            case 4:
                out.append(UInt8(truncatingIfNeeded: val >> 16))
                out.append(UInt8(truncatingIfNeeded: val >> 8))
                out.append(UInt8(truncatingIfNeeded: val))
            case 3:
                out.append(UInt8(truncatingIfNeeded: val >> 16))
                out.append(UInt8(truncatingIfNeeded: val >> 8))
            default:
                out.append(UInt8(truncatingIfNeeded: val >> 16))
            }
        }
        return out
    }

    private static func corrupt(_ at: Int) -> ValueError {
        ValueError.malformed("illegal base64 data at input byte \(at)")
    }
}
