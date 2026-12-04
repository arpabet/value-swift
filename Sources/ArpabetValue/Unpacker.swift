// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Reads values from MessagePack bytes, one after another.
///
/// ```swift
/// var unpacker = Unpacker(bytes)
/// while let value = try unpacker.next() {
///     ...
/// }
/// ```
///
/// It reads every MessagePack form, canonical or not, and gives the value the
/// Go implementation gives for the same bytes: an integer in any integer
/// form, a float 32 as the double it widens to, a `uint 64` above the range of
/// a long as a big integer, the extensions 1, 2 and -1 as big integer, decimal
/// and timestamp, any other extension as an `ExtensionValue`. A map whose keys
/// are all integers from 0 to `Limits.maxCollectionLength` is a sparse list;
/// any other map is a `MapValue`, a key that is not text being its
/// `description`.
///
/// Bytes can arrive in pieces: `next()` throws `ValueError.Code.unexpectedEnd`
/// when the bytes end inside a value and leaves them unread, so that once
/// `append(_:)` has added the rest the value can be read.
public struct Unpacker {

    private var buffer: [UInt8]
    private var start: Int
    /// The decoding limits.
    public var limits: Limits

    /// Reads the bytes.
    public init<C: Collection>(_ bytes: C, limits: Limits = .default) where C.Element == UInt8 {
        buffer = Array(bytes)
        start = 0
        self.limits = limits
    }

    /// Reads the bytes of the data.
    public init(_ data: Data, limits: Limits = .default) {
        self.init([UInt8](data), limits: limits)
    }

    /// Reads nothing until bytes are appended.
    public init(limits: Limits = .default) {
        self.init([UInt8](), limits: limits)
    }

    /// The position of the next byte to read, counted from the first byte
    /// given or appended (and not yet dropped as read).
    public var offset: Int {
        start
    }

    /// The number of bytes not read yet.
    public var remaining: Int {
        buffer.count - start
    }

    /// Reports whether bytes are left.
    public var hasNext: Bool {
        start < buffer.count
    }

    /// Adds bytes after the ones there are, dropping the ones already read.
    public mutating func append<C: Collection>(_ bytes: C) where C.Element == UInt8 {
        if start > 0 && start >= buffer.count / 2 {
            buffer.removeSubrange(0..<start)
            start = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// Adds the bytes of the data.
    public mutating func append(_ data: Data) {
        append([UInt8](data))
    }

    /// Reads the next value; nil when no bytes are left.
    ///
    /// - Throws: `ValueError` when the bytes are not a value or exceed a
    ///   limit; with the code `unexpectedEnd` when they end inside one, which
    ///   is then left unread.
    public mutating func next() throws -> Value? {
        let (value, end) = try buffer.withUnsafeBufferPointer { buf -> (Value?, Int) in
            var reader = Reader(buf: buf, pos: start, limits: limits)
            let v = try reader.parse(base: 0, top: true)
            return (v, reader.pos)
        }
        start = end
        return value
    }
}

extension Value {
    /// Reads the value at the start of the bytes. Bytes after it are not
    /// looked at; an `Unpacker` tells where a value ends. Go's `Unpack`.
    ///
    /// - Throws: `ValueError` when the bytes are not a value or exceed a
    ///   limit.
    public static func unpack<C: Collection>(_ bytes: C, limits: Limits = .default) throws -> Value
        where C.Element == UInt8 {
        if let r = try bytes.withContiguousStorageIfAvailable({ try unpack(buffer: $0, limits: limits) }) {
            return r
        }
        return try Array(bytes).withUnsafeBufferPointer { try unpack(buffer: $0, limits: limits) }
    }

    /// Reads the value at the start of the data.
    public static func unpack(_ data: Data, limits: Limits = .default) throws -> Value {
        try data.withUnsafeBytes { raw in
            try unpack(buffer: raw.bindMemory(to: UInt8.self), limits: limits)
        }
    }

    static func unpack(buffer: UnsafeBufferPointer<UInt8>, limits: Limits) throws -> Value {
        var reader = Reader(buf: buffer, pos: 0, limits: limits)
        guard let v = try reader.parse(base: 0, top: true) else {
            throw ValueError(.unexpectedEnd, "no value: the input is empty")
        }
        return v
    }
}

/// The parser over a buffer.
struct Reader {
    let buf: UnsafeBufferPointer<UInt8>
    var pos: Int
    let limits: Limits

    @inline(__always)
    mutating func byte() throws -> UInt8 {
        guard pos < buf.count else {
            throw ValueError.unexpectedEnd
        }
        let b = buf[pos]
        pos += 1
        return b
    }

    /// An unsigned big-endian integer of 1, 2, 4 or 8 bytes.
    @inline(__always)
    mutating func uint(_ n: Int) throws -> UInt64 {
        guard buf.count - pos >= n else {
            throw ValueError.unexpectedEnd
        }
        var v: UInt64 = 0
        for i in 0..<n {
            v = v << 8 | UInt64(buf[pos + i])
        }
        pos += n
        return v
    }

    mutating func bytes(_ n: Int) throws -> [UInt8] {
        guard buf.count - pos >= n else {
            throw ValueError.unexpectedEnd
        }
        let out = Array(UnsafeBufferPointer(rebasing: buf[pos..<pos + n]))
        pos += n
        return out
    }

    mutating func text(_ n: Int) throws -> Text {
        guard buf.count - pos >= n else {
            throw ValueError.unexpectedEnd
        }
        let t = Text(bytes: UnsafeBufferPointer(rebasing: buf[pos..<pos + n]))
        pos += n
        return t
    }

    /// The text of a str token, or nil when the token is something else, of
    /// which nothing more is read.
    @inline(__always)
    mutating func textIfString(_ code: UInt8) throws -> Text? {
        switch code {
        case 0xa0...0xbf:
            return try text(limits.checkByteLength(UInt64(code & 0x1f)))
        case 0xd9:
            return try text(limits.checkByteLength(uint(1)))
        case 0xda:
            return try text(limits.checkByteLength(uint(2)))
        case 0xdb:
            return try text(limits.checkByteLength(uint(4)))
        default:
            return nil
        }
    }

    /// Reads one value, whose depth is `base`. The lists and maps that are
    /// open while their elements are read are kept on a stack of their own
    /// rather than on the thread's, so that how deep a value may nest is a
    /// matter of the limit and not of the stack the caller happens to run on.
    ///
    /// - Returns: the value, or nil at the end of the input when `top`
    mutating func parse(base: Int, top: Bool) throws -> Value? {
        var stack = [Frame]()
        while true {
            try limits.checkDepth(base + stack.count)
            guard pos < buf.count else {
                if stack.isEmpty && top {
                    return nil
                }
                throw ValueError.unexpectedEnd
            }
            let code = buf[pos]
            pos += 1
            if let last = stack.last, last.wantsKey {
                // Text is by far the usual key and is read without a value
                // around it.
                if let t = try textIfString(code) {
                    stack[stack.count - 1].takeKey(t)
                    continue
                }
            }
            var v: Value
            switch code {
            case 0x90...0x9f, 0xdc, 0xdd:
                let n = try limits.checkCollectionLength(
                    code <= 0x9f ? UInt64(code & 0x0f) : uint(code == 0xdc ? 2 : 4))
                if n != 0 {
                    stack.append(Frame(list: n))
                    continue
                }
                v = .list(.empty)
            case 0x80...0x8f, 0xde, 0xdf:
                let n = try limits.checkCollectionLength(
                    code <= 0x8f ? UInt64(code & 0x0f) : uint(code == 0xde ? 2 : 4))
                if n != 0 {
                    stack.append(Frame(map: n))
                    continue
                }
                v = .map(.empty)
            default:
                v = try scalar(code)
            }
            // The value goes to the list or map it is an element of, which may
            // complete it, and so on outwards.
            while true {
                guard !stack.isEmpty else {
                    return v
                }
                if !stack[stack.count - 1].add(v, limits: limits) {
                    break
                }
                v = stack.removeLast().build()
            }
        }
    }

    /// The value of a token that is not the header of a list or a map.
    mutating func scalar(_ code: UInt8) throws -> Value {
        switch code {
        case 0x00...0x7f:
            return .number(.long(Int64(code)))
        case 0xe0...0xff:
            return .number(.long(Int64(Int8(bitPattern: code))))
        case 0xa0...0xbf, 0xd9, 0xda, 0xdb:
            return .string(StringValue(text: try textIfString(code)!))
        case 0xc0, 0xc1: // 0xc1 is never used by MessagePack; Go reads it as nil
            return .null
        case 0xc2:
            return .bool(false)
        case 0xc3:
            return .bool(true)
        case 0xc4, 0xc5, 0xc6:
            let n = try limits.checkByteLength(uint(code == 0xc4 ? 1 : code == 0xc5 ? 2 : 4))
            return .string(StringValue(storage: .raw(try bytes(n))))
        case 0xc7, 0xc8, 0xc9:
            let n = try limits.checkByteLength(uint(code == 0xc7 ? 1 : code == 0xc8 ? 2 : 4))
            return try ext(n)
        case 0xca:
            return .number(.double(Double(bitPattern: Reader.widen(UInt32(try uint(4))))))
        case 0xcb:
            return .number(.double(Double(bitPattern: try uint(8))))
        case 0xcc:
            return .number(.long(Int64(try uint(1))))
        case 0xcd:
            return .number(.long(Int64(try uint(2))))
        case 0xce:
            return .number(.long(Int64(try uint(4))))
        case 0xcf:
            // An integer above the range of a long is the big integer of that
            // number, not the negative long of the same bits.
            return .number(Number(try uint(8)))
        case 0xd0:
            return .number(.long(Int64(Int8(truncatingIfNeeded: try uint(1)))))
        case 0xd1:
            return .number(.long(Int64(Int16(truncatingIfNeeded: try uint(2)))))
        case 0xd2:
            return .number(.long(Int64(Int32(truncatingIfNeeded: try uint(4)))))
        case 0xd3:
            return .number(.long(Int64(bitPattern: try uint(8))))
        case 0xd4:
            return try ext(1)
        case 0xd5:
            return try ext(2)
        case 0xd6:
            return try ext(4)
        case 0xd7:
            return try ext(8)
        case 0xd8:
            return try ext(16)
        default:
            throw ValueError.malformed("invalid MessagePack code 0x" + String(code, radix: 16))
        }
    }

    /// The bits of the double a float 32 widens to. A NaN keeps its payload,
    /// moved to the top of the wider fraction, and becomes quiet, which is
    /// what the conversion does in hardware; doing it here gives the same bits
    /// on every platform.
    static func widen(_ bits: UInt32) -> UInt64 {
        let f = Float(bitPattern: bits)
        if f.isNaN {
            return UInt64(bits & 0x8000_0000) << 32 | 0x7ff8_0000_0000_0000 | UInt64(bits & 0x007f_ffff) << 29
        }
        return Double(f).bitPattern
    }

    private mutating func ext(_ n: Int) throws -> Value {
        let type = Int8(bitPattern: try byte())
        return try Reader.extension(type: type, data: try bytes(n), limits: limits)
    }

    /// The value of an extension: a big integer, a decimal or a timestamp for
    /// the types the format defines, and an `ExtensionValue` otherwise.
    static func `extension`(type: Int8, data: [UInt8], limits: Limits) throws -> Value {
        switch type {
        case ExtensionValue.bigIntType:
            if ValueSettings.legacyBigNumbers {
                return .number(.bigInt(try Legacy.bigInt(data[...])))
            }
            guard !data.isEmpty else {
                throw ValueError.malformed("empty big integer payload")
            }
            return .number(.bigInt(BigInt(twosComplement: data)))
        case ExtensionValue.decimalType:
            if ValueSettings.legacyBigNumbers {
                return .number(.decimal(try Legacy.decimal(data, limits: limits)))
            }
            return .number(.decimal(try decimal(payload: data, limits: limits)))
        case ExtensionValue.timestampType:
            return .timestamp(try Timestamp.unpack(payload: data))
        default:
            return .unknown(ExtensionValue(type: type, data: data))
        }
    }

    /// The decimal of the portable payload. Go's `UnpackDecimal`.
    static func decimal(payload data: [UInt8], limits: Limits) throws -> BigDecimal {
        guard data.count >= 5 else {
            throw ValueError.malformed("decimal payload of \(data.count) bytes, want at least 5")
        }
        let scale = Int32(bitPattern: Unpacker.readUInt32(data, 0))
        let exponent = -Int64(scale)
        try limits.checkDecimalExponent(exponent)
        return BigDecimal(coefficient: BigInt(twosComplement: data[4...]),
                          exponent: Int32(truncatingIfNeeded: exponent))
    }

    /// A list or a map being read: a map turns out to be a sparse list when
    /// every key is an index, and a map of text keys otherwise.
    struct Frame {
        let isMap: Bool
        let total: Int
        var n = 0
        var vals: [Value] = []
        /// Whether the next token is the key of a map entry.
        var wantsKey: Bool
        var keyText: Text?
        var keyValue: Value?
        var sparse = false
        var sorted = true
        var prevIndex = 0
        var prevKey = Text.empty
        var indexes: [Int] = []
        var keys: [Text] = []

        init(list total: Int) {
            isMap = false
            self.total = total
            wantsKey = false
            // Start small and grow: a header that claims a length the input
            // does not deliver fails at the first missing element.
            vals.reserveCapacity(Swift.min(total, 4096))
        }

        init(map total: Int) {
            isMap = true
            self.total = total
            wantsKey = true
            vals.reserveCapacity(Swift.min(total, 4096))
        }

        mutating func takeKey(_ text: Text) {
            keyText = text
            keyValue = nil
            wantsKey = false
        }

        /// Takes the next element; true when it was the last.
        mutating func add(_ v: Value, limits: Limits) -> Bool {
            if !isMap {
                vals.append(v)
                n += 1
                return n == total
            }
            if wantsKey {
                keyText = nil
                keyValue = v
                wantsKey = false
                return false
            }
            entry(v, limits: limits)
            wantsKey = true
            n += 1
            return n == total
        }

        private mutating func entry(_ val: Value, limits: Limits) {
            let i = n
            var index: Int?
            if case .number(.long(let k))? = keyValue, limits.isListIndex(k) {
                index = Int(k)
            }
            if i == 0 {
                sparse = index != nil
            }
            if sparse, let k = index {
                if i > 0 && prevIndex > k {
                    sorted = false
                }
                indexes.append(k)
                prevIndex = k
            } else {
                // A key that is not text is the text of its description.
                let name = keyText ?? keyValue!.descriptionText
                if sparse {
                    // Not a list after all: the indexes read so far become the
                    // keys they spell, and the order has to be established.
                    sparse = false
                    sorted = false
                    keys = indexes.map { Text(String($0)) }
                    indexes = []
                } else if i > 0 && Text.compare(prevKey, name) > 0 {
                    sorted = false
                }
                keys.append(name)
                prevKey = name
            }
            vals.append(val)
        }

        func build() -> Value {
            if !isMap {
                return .list(ListValue(vals))
            }
            if sparse {
                let items = zip(indexes, vals).map { ListValue.Item(index: $0.0, value: $0.1) }
                return .list(ListValue(storage: .sparse(sorted ? items : ListValue.sorted(items))))
            }
            let slots = zip(keys, vals).map { MapValue.Slot(key: $0.0, value: $0.1) }
            return .map(MapValue(slots: sorted ? slots : MapValue.sorted(slots)))
        }
    }
}

extension Unpacker {
    static func readUInt32<C: RandomAccessCollection>(_ b: C, _ at: Int) -> UInt32 where C.Element == UInt8, C.Index == Int {
        let s = b.startIndex + at
        return UInt32(b[s]) << 24 | UInt32(b[s + 1]) << 16 | UInt32(b[s + 2]) << 8 | UInt32(b[s + 3])
    }

    static func readUInt64<C: RandomAccessCollection>(_ b: C, _ at: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
        UInt64(readUInt32(b, at)) << 32 | UInt64(readUInt32(b, at + 4))
    }
}

/// The payloads of big integers and decimals before v1.5.0, read while
/// `ValueSettings.legacyBigNumbers` is set or by `Legacy.unpack...`.
public enum Legacy {

    /// The big integer of a payload written before v1.5.0: Go's
    /// `math/big.Int.GobEncode`, a byte holding the version of the encoding
    /// (1) above the sign, then the magnitude; no bytes at all is zero. Go's
    /// `UnpackLegacyBigInt`.
    public static func unpackBigInt<C: Collection>(_ payload: C) throws -> BigInt where C.Element == UInt8 {
        try bigInt(Array(payload)[...])
    }

    /// The decimal of a payload written before v1.5.0: shopspring's
    /// `MarshalBinary`, a 4-byte exponent and then the coefficient as above.
    /// Go's `UnpackLegacyDecimal`.
    public static func unpackDecimal<C: Collection>(_ payload: C, limits: Limits = .default) throws -> BigDecimal
        where C.Element == UInt8 {
        try decimal(Array(payload), limits: limits)
    }

    static func bigInt(_ data: ArraySlice<UInt8>) throws -> BigInt {
        guard let head = data.first else {
            return .zero
        }
        guard head >> 1 == 1 else {
            throw ValueError.malformed("legacy big integer payload: encoding version \(head >> 1) not supported")
        }
        return BigInt(magnitude: data.dropFirst(), negative: head & 1 != 0)
    }

    static func decimal(_ data: [UInt8], limits: Limits) throws -> BigDecimal {
        guard data.count >= 4 else {
            throw ValueError.malformed("legacy decimal payload of \(data.count) bytes, want at least 4")
        }
        let exponent = Int32(bitPattern: Unpacker.readUInt32(data, 0))
        let coefficient = try bigInt(data[4...])
        try limits.checkDecimalExponent(Int64(exponent))
        return BigDecimal(coefficient: coefficient, exponent: exponent)
    }
}
