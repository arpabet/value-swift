// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Writes MessagePack in the canonical form: integers in their smallest
/// form, every double as float 64, the smallest headers.
struct Packer {

    var out: [UInt8]

    init(capacity: Int = 64) {
        out = []
        out.reserveCapacity(capacity)
    }

    init(appendingTo out: [UInt8]) {
        self.out = out
    }

    static func bigEndian(_ v: UInt16) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }

    static func bigEndian(_ v: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16),
         UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }

    static func bigEndian(_ v: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: v >> (56 - 8 * UInt64($0))) }
    }

    @inline(__always)
    mutating func put16(_ v: UInt16) {
        out.append(UInt8(truncatingIfNeeded: v >> 8))
        out.append(UInt8(truncatingIfNeeded: v))
    }

    @inline(__always)
    mutating func put32(_ v: UInt32) {
        out.append(UInt8(truncatingIfNeeded: v >> 24))
        out.append(UInt8(truncatingIfNeeded: v >> 16))
        out.append(UInt8(truncatingIfNeeded: v >> 8))
        out.append(UInt8(truncatingIfNeeded: v))
    }

    @inline(__always)
    mutating func put64(_ v: UInt64) {
        put32(UInt32(truncatingIfNeeded: v >> 32))
        put32(UInt32(truncatingIfNeeded: v))
    }

    mutating func packNil() {
        out.append(0xc0)
    }

    mutating func packBool(_ b: Bool) {
        out.append(b ? 0xc3 : 0xc2)
    }

    mutating func packLong(_ v: Int64) {
        if v >= 0 {
            packUnsigned(UInt64(v))
        } else if v >= -32 {
            out.append(UInt8(truncatingIfNeeded: v))
        } else if v >= Int64(Int8.min) {
            out.append(0xd0)
            out.append(UInt8(truncatingIfNeeded: v))
        } else if v >= Int64(Int16.min) {
            out.append(0xd1)
            put16(UInt16(truncatingIfNeeded: v))
        } else if v >= Int64(Int32.min) {
            out.append(0xd2)
            put32(UInt32(truncatingIfNeeded: v))
        } else {
            out.append(0xd3)
            put64(UInt64(bitPattern: v))
        }
    }

    mutating func packUnsigned(_ v: UInt64) {
        if v <= 0x7f {
            out.append(UInt8(v))
        } else if v <= 0xff {
            out.append(0xcc)
            out.append(UInt8(v))
        } else if v <= 0xffff {
            out.append(0xcd)
            put16(UInt16(v))
        } else if v <= 0xffff_ffff {
            out.append(0xce)
            put32(UInt32(v))
        } else {
            out.append(0xcf)
            put64(v)
        }
    }

    mutating func packDouble(_ d: Double) {
        out.append(0xcb)
        put64(d.bitPattern)
    }

    private static func length32(_ n: Int) -> UInt32 {
        guard let v = UInt32(exactly: n) else {
            preconditionFailure("a MessagePack string, binary or collection holds at most 4 GiB - 1, got \(n)")
        }
        return v
    }

    mutating func strHeader(_ n: Int) {
        if n < 32 {
            out.append(0xa0 | UInt8(n))
        } else if n <= 0xff {
            out.append(0xd9)
            out.append(UInt8(n))
        } else if n <= 0xffff {
            out.append(0xda)
            put16(UInt16(n))
        } else {
            out.append(0xdb)
            put32(Packer.length32(n))
        }
    }

    mutating func packText(_ t: Text) {
        t.withUTF8 { b in
            strHeader(b.count)
            out.append(contentsOf: b)
        }
    }

    mutating func packString(_ s: String) {
        packText(Text(s))
    }

    mutating func binHeader(_ n: Int) {
        if n <= 0xff {
            out.append(0xc4)
            out.append(UInt8(n))
        } else if n <= 0xffff {
            out.append(0xc5)
            put16(UInt16(n))
        } else {
            out.append(0xc6)
            put32(Packer.length32(n))
        }
    }

    mutating func packBinary(_ b: [UInt8]) {
        binHeader(b.count)
        out.append(contentsOf: b)
    }

    mutating func packExt(_ type: Int8, _ data: [UInt8]) {
        let t = UInt8(bitPattern: type)
        switch data.count {
        case 1: out.append(0xd4)
        case 2: out.append(0xd5)
        case 4: out.append(0xd6)
        case 8: out.append(0xd7)
        case 16: out.append(0xd8)
        case let n where n < 256:
            out.append(0xc7)
            out.append(UInt8(n))
        case let n where n < 65536:
            out.append(0xc8)
            put16(UInt16(n))
        case let n:
            out.append(0xc9)
            put32(Packer.length32(n))
        }
        out.append(t)
        out.append(contentsOf: data)
    }

    mutating func listHeader(_ n: Int) {
        if n < 16 {
            out.append(0x90 | UInt8(n))
        } else if n <= 0xffff {
            out.append(0xdc)
            put16(UInt16(n))
        } else {
            out.append(0xdd)
            put32(Packer.length32(n))
        }
    }

    mutating func mapHeader(_ n: Int) {
        if n < 16 {
            out.append(0x80 | UInt8(n))
        } else if n <= 0xffff {
            out.append(0xde)
            put16(UInt16(n))
        } else {
            out.append(0xdf)
            put32(Packer.length32(n))
        }
    }

    /// The payload of a big integer extension: its minimal two's complement.
    static func bigIntPayload(_ b: BigInt) -> [UInt8] {
        b.twosComplementBytes
    }

    /// The payload of a decimal extension: a 4-byte big-endian scale (the
    /// negated exponent; -2^31, whose negation is not an `Int32`, takes the
    /// largest scale), then the two's complement of the coefficient.
    static func decimalPayload(_ d: BigDecimal) -> [UInt8] {
        let scale = d.exponent == Int32.min ? Int32.max : -d.exponent
        return bigEndian(UInt32(bitPattern: scale)) + d.coefficient.twosComplementBytes
    }

    mutating func pack(_ n: Number) {
        switch n {
        case .long(let v):
            packLong(v)
        case .double(let d):
            packDouble(d)
        case .bigInt(let b):
            packExt(ExtensionValue.bigIntType, Packer.bigIntPayload(b))
        case .decimal(let d):
            packExt(ExtensionValue.decimalType, Packer.decimalPayload(d))
        }
    }

    /// Writes a value, its lists and maps open on a stack of their own
    /// (`Children`).
    mutating func pack(_ root: Value) {
        var open = [Children]()
        var v = root
        while true {
            switch v {
            case .null:
                packNil()
            case .bool(let b):
                packBool(b)
            case .number(let n):
                pack(n)
            case .string(let s):
                switch s.storage {
                case .text(let t):
                    packText(t)
                case .raw(let b):
                    packBinary(b)
                }
            case .list, .map:
                let c = Children(v)!
                if c.kind == .dense {
                    listHeader(c.count)
                } else {
                    mapHeader(c.count)
                }
                if c.count > 0 {
                    open.append(c)
                }
            case .timestamp(let t):
                packExt(ExtensionValue.timestampType, t.payload)
            case .unknown(let x):
                packExt(x.type, x.data)
            }
            guard let (top, i) = open.advance() else {
                return
            }
            switch open[top].kind {
            case .dense:
                v = open[top].dense[i]
            case .sparse:
                packLong(Int64(open[top].items[i].index))
                v = open[top].items[i].value
            case .map:
                packText(open[top].slots[i].key)
                v = open[top].slots[i].value
            }
        }
    }
}

extension Value {
    /// The canonical MessagePack bytes of the value. Go's `Pack`.
    public func pack() -> [UInt8] {
        var p = Packer()
        p.pack(self)
        return p.out
    }

    /// Appends the canonical bytes of the value. Go's `Write`.
    public func pack(into out: inout [UInt8]) {
        var p = Packer(appendingTo: out)
        out = []
        p.pack(self)
        out = p.out
    }

    /// The canonical bytes as `Data`.
    public func packData() -> Data {
        Data(pack())
    }

    /// The canonical bytes in lower-case hexadecimal. Go's `Hex`.
    public var hex: String {
        Hex.encode(pack())
    }
}
