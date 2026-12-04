// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// The numbered struct schema: objects written directly as canonical
/// MessagePack maps keyed by field number, the compact dialect for RPC
/// payloads and binary protocols whose peers share a schema. It is the Go
/// implementation's `PackStruct` and `UnpackStruct`; the bytes are the same on
/// both sides.
///
///     struct RPCFrame: Codable, ValueFields {
///         var method: StringValue?
///         var payload: StringValue?
///         var trace: [StringValue]?
///
///         enum CodingKeys: Int, CodingKey {
///             case method = 1, payload = 2, trace = 3
///         }
///
///         static let fieldOptions: [String: FieldOptions] = ["trace": .repeated]
///     }
///
///     let wire = try StructCodec.pack(frame)
///     let back = try StructCodec.unpack(wire, as: RPCFrame.self)
///
/// It is a different wire shape from `ValueCodec`, which keys a map by name;
/// peers must agree on which one defines a payload. The rules of a schema:
///
/// - every field has a coding key with an `Int` raw value, its number, unique
///   in the type; a number is never changed or used again once a protocol has
///   shipped;
/// - a field is a `Value` or one of its kinds (`Bool`, `Number`,
///   `StringValue`, `ListValue`, `MapValue`, `Timestamp`), another schema
///   type, or an array of either; a Swift scalar (`String`, an integer, a
///   float, `[UInt8]`, `Data`, `Date`, `BigInt`, `BigDecimal`) is written as the
///   kind it maps to in `ValueCodec`, and reads back only without loss;
/// - an array travels as one list under its number, or, with the
///   `repeated` option, as one entry per element under the same number;
/// - a nil field is absent from the wire, and the fields are written in the
///   order of their numbers, whatever their order in the type;
/// - a number the type does not read is refused when reading, so adding a
///   field takes a version both peers know.
public enum StructCodec {

    /// The canonical bytes of an object of a schema type. Nil is the null
    /// value and a `Value` its own bytes. Go's `PackStruct`.
    ///
    /// - Throws: `ValueError` for a field without a number.
    public static func pack<T: Encodable>(_ object: T) throws -> [UInt8] {
        var p = Packer()
        if let v = Coding.value(of: object) {
            p.pack(v)
            return p.out
        }
        let node = EncodedNode()
        let encoder = ValueEncoderImpl(mode: .tagged, codingPath: [], node: node, options: Coding.options(of: T.self), selector: nil)
        try object.encode(to: encoder)
        try write(node, into: &p)
        return p.out
    }

    /// The object of a schema type in bytes written by `pack`. Bytes after
    /// the object are not looked at. Go's `UnpackStruct`.
    ///
    /// - Throws: `ValueError` for bytes that are not such an object: a number
    ///   the type does not read, a field of another kind, malformed bytes, a
    ///   limit exceeded.
    public static func unpack<T: Decodable, C: Collection>(_ bytes: C, as type: T.Type = T.self, limits: Limits = .default) throws -> T
        where C.Element == UInt8 {
        let buf = Array(bytes)
        return try buf.withUnsafeBufferPointer { b in
            try TaggedContext(buf: b, limits: limits).decode(T.self, .single(0), depth: 0, path: [])
        }
    }

    // MARK: Writing

    static func write(_ slot: EncodedSlot, into p: inout Packer) throws {
        switch slot {
        case .value(let v):
            p.pack(v)
        case .node(let n):
            try write(n, into: &p)
        }
    }

    static func write(_ node: EncodedNode, into p: inout Packer) throws {
        if let fields = node.fields {
            var numbered = [(tag: Int, field: EncodedField)]()
            numbered.reserveCapacity(fields.count)
            for f in fields {
                guard let tag = f.key.intValue else {
                    throw ValueError.codec("field \(f.key.stringValue) has no number: give the coding keys of a struct of StructCodec Int raw values")
                }
                numbered.append((tag, f))
            }
            // In the order of their numbers, as Go writes them.
            numbered = numbered.enumerated()
                .sorted { $0.element.tag != $1.element.tag ? $0.element.tag < $1.element.tag : $0.offset < $1.offset }
                .map(\.element)
            var count = 0
            for (_, f) in numbered {
                count += repeatedItems(f)?.count ?? 1
            }
            p.mapHeader(count)
            for (tag, f) in numbered {
                if let items = repeatedItems(f) {
                    for item in items {
                        p.packLong(Int64(tag))
                        try write(item, into: &p)
                    }
                } else {
                    p.packLong(Int64(tag))
                    try write(f.slot, into: &p)
                }
            }
        } else if let items = node.items {
            p.listHeader(items.count)
            for item in items {
                try write(item, into: &p)
            }
        } else if let s = node.single {
            try write(s, into: &p)
        } else {
            p.packNil()
        }
    }

    /// The elements of a repeated array field, each an entry of its own.
    private static func repeatedItems(_ f: EncodedField) -> [EncodedSlot]? {
        guard f.options.repeated, case .node(let n) = f.slot, n.fields == nil else {
            return nil
        }
        return n.items
    }
}

// MARK: - Reading

/// Where a field's bytes are: one value, or the values of the entries of a
/// repeated field.
enum TaggedSource {
    case single(Int)
    case occurrences([Int])

    /// The value a field that is not repeated reads: the last of its
    /// entries, as in Go.
    var last: Int {
        switch self {
        case .single(let at):
            return at
        case .occurrences(let all):
            return all[all.count - 1]
        }
    }
}

/// The numbered fields of a struct as its map has them: where the value of
/// each is, in order, and the numbers in the order they come.
struct TaggedFields {
    var starts: [Int: [Int]] = [:]
    var order: [Int] = []
}

struct TaggedContext {
    let buf: UnsafeBufferPointer<UInt8>
    let limits: Limits

    /// A struct of numbered fields reads numbers only without loss, and null
    /// only into a `Value`, as Go assigns only the value itself.
    static let rules = Coding.Rules(lossless: true, allowMissing: true, strictNull: false)
    static let valueRules = Coding.Rules(lossless: true, allowMissing: true, strictNull: true)

    /// Reads an object from the value at a source, whose depth is `depth`.
    /// Struct fields are a level deeper than their struct, and the elements
    /// of an array field at the level of the field, as Go counts them.
    func decode<T: Decodable>(_ type: T.Type, _ source: TaggedSource, depth: Int, path: [CodingKey]) throws -> T {
        if Coding.isDirect(T.self) {
            return try Coding.decode(T.self, from: value(at: source.last, depth: depth), at: path, rules: TaggedContext.valueRules)
        }
        let decoder = TaggedDecoder(context: self, source: source, depth: depth, codingPath: path,
                                    options: Coding.options(of: T.self), typeName: "\(T.self)")
        let object = try T(from: decoder)
        try decoder.checkKnown()
        return object
    }

    func value(at start: Int, depth: Int) throws -> Value {
        var r = Reader(buf: buf, pos: start, limits: limits)
        guard let v = try r.parse(base: depth, top: false) else {
            throw ValueError.unexpectedEnd
        }
        return v
    }

    func isNil(at start: Int) -> Bool {
        start < buf.count && (buf[start] == 0xc0 || buf[start] == 0xc1)
    }
}

final class TaggedDecoder: Decoder {
    let context: TaggedContext
    let source: TaggedSource
    let depth: Int
    let codingPath: [CodingKey]
    let options: [String: FieldOptions]
    let typeName: String
    /// The fields of the struct, once read.
    private var fields: TaggedFields?
    /// The numbers the type has asked for.
    var requested = Set<Int>()

    var userInfo: [CodingUserInfoKey: Any] {
        [:]
    }

    init(context: TaggedContext, source: TaggedSource, depth: Int, codingPath: [CodingKey], options: [String: FieldOptions], typeName: String) {
        self.context = context
        self.source = source
        self.depth = depth
        self.codingPath = codingPath
        self.options = options
        self.typeName = typeName
    }

    /// Reads the map of the struct: the number of each entry, and where its
    /// value is, which is read when the type asks for the field.
    private func scan() throws -> TaggedFields {
        if let f = fields {
            return f
        }
        let limits = context.limits
        try limits.checkDepth(depth)
        var r = Reader(buf: context.buf, pos: source.last, limits: limits)
        let code = try r.byte()
        let n: Int
        switch code {
        case 0x80...0x8f:
            n = try limits.checkCollectionLength(UInt64(code & 0x0f))
        case 0xde, 0xdf:
            n = try limits.checkCollectionLength(r.uint(code == 0xde ? 2 : 4))
        default:
            throw ValueError.codec("expected a map for \(typeName), got \(TaggedDecoder.describe(code))")
        }
        var f = TaggedFields()
        for i in 0..<n {
            guard case .number(let key)? = try r.parse(base: depth + 1, top: false) else {
                throw ValueError.codec("expected a number for the key on position \(i) of \(typeName)")
            }
            let tag = Int(truncatingIfNeeded: key.int64Value)
            f.starts[tag, default: []].append(r.pos)
            f.order.append(tag)
            try r.skip(base: depth + 1)
        }
        fields = f
        return f
    }

    /// Refuses a number in the map that the type did not ask for.
    func checkKnown() throws {
        guard let f = fields else {
            return
        }
        for (i, tag) in f.order.enumerated() where !requested.contains(tag) {
            throw ValueError.codec("unknown tag \(tag) on position \(i) of \(typeName)")
        }
    }

    static func describe(_ code: UInt8) -> String {
        switch code {
        case 0x90...0x9f, 0xdc, 0xdd:
            return "a list"
        case 0xc0, 0xc1:
            return "null"
        default:
            return "the code 0x" + String(code, radix: 16)
        }
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(TaggedKeyed<Key>(decoder: self, fields: try scan()))
    }

    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        switch source {
        case .occurrences(let starts):
            return TaggedUnkeyed(decoder: self, starts: starts)
        case .single(let start):
            let limits = context.limits
            var r = Reader(buf: context.buf, pos: start, limits: limits)
            let code = try r.byte()
            let n: Int
            switch code {
            case 0x90...0x9f:
                n = try limits.checkCollectionLength(UInt64(code & 0x0f))
            case 0xdc, 0xdd:
                n = try limits.checkCollectionLength(r.uint(code == 0xdc ? 2 : 4))
            default:
                throw ValueError.codec("expected a list for \(typeName), got \(TaggedDecoder.describe(code))")
            }
            var starts = [Int]()
            // Start small and grow: a header that claims a length the input
            // does not deliver fails at the first missing element.
            starts.reserveCapacity(Swift.min(n, 4096))
            for _ in 0..<n {
                starts.append(r.pos)
                try r.skip(base: depth)
            }
            return TaggedUnkeyed(decoder: self, starts: starts)
        }
    }

    func singleValueContainer() throws -> SingleValueDecodingContainer {
        TaggedSingle(decoder: self)
    }
}

struct TaggedKeyed<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let decoder: TaggedDecoder
    let fields: TaggedFields

    var codingPath: [CodingKey] {
        decoder.codingPath
    }

    var allKeys: [Key] {
        fields.starts.keys.sorted().compactMap { Key(intValue: $0) }
    }

    func contains(_ key: Key) -> Bool {
        key.intValue.map { fields.starts[$0] != nil } ?? false
    }

    /// Where the value of a field is, or nil when the map lacks it, and the
    /// earlier occurrences of a field that is not repeated but comes more
    /// than once, which the last overrides.
    private func source(_ key: Key) throws -> (source: TaggedSource, earlier: ArraySlice<Int>)? {
        guard let tag = key.intValue else {
            throw ValueError.codec("field \(key.stringValue) has no number: give the coding keys of a struct of StructCodec Int raw values")
        }
        decoder.requested.insert(tag)
        guard let starts = fields.starts[tag] else {
            return nil
        }
        if decoder.options[key.stringValue]?.repeated == true {
            return (.occurrences(starts), [])
        }
        return (.single(starts[starts.count - 1]), starts.dropLast())
    }

    /// Reads a field that the map has. Go reads every occurrence of a field
    /// into it, so that the last one wins; so is each read here, and all but
    /// the last dropped. (Go reads a struct that comes twice into the same
    /// struct, which merges them; here the last stands alone.)
    private func read<T: Decodable>(_ type: T.Type, _ key: Key, _ s: TaggedSource, _ earlier: ArraySlice<Int>) throws -> T {
        let path = codingPath + [key]
        for start in earlier {
            _ = try decoder.context.decode(T.self, .single(start), depth: decoder.depth + 1, path: path)
        }
        return try decoder.context.decode(T.self, s, depth: decoder.depth + 1, path: path)
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        guard let (s, _) = try source(key) else {
            return true
        }
        return decoder.context.isNil(at: s.last)
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        do {
            guard let (s, earlier) = try source(key) else {
                // An absent field is at its zero value, as Go leaves it.
                return try Coding.decode(T.self, from: .null, at: codingPath + [key], rules: TaggedContext.rules)
            }
            return try read(T.self, key, s, earlier)
        } catch let e as ValueError {
            throw e.inField(key.stringValue)
        }
    }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        do {
            guard let (s, earlier) = try source(key) else {
                return nil
            }
            // A `Value` holds a null itself, as Go assigns it.
            return try read(T.self, key, s, earlier)
        } catch let e as ValueError {
            throw e.inField(key.stringValue)
        }
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try decode(T: type, key) }
    func decode(_ type: String.Type, forKey key: Key) throws -> String { try decode(T: type, key) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try decode(T: type, key) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try decode(T: type, key) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try decode(T: type, key) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try decode(T: type, key) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try decode(T: type, key) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try decode(T: type, key) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try decode(T: type, key) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try decode(T: type, key) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try decode(T: type, key) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try decode(T: type, key) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try decode(T: type, key) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try decode(T: type, key) }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? { try decodeIfPresent(T: type, key) }
    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? { try decodeIfPresent(T: type, key) }

    private func decode<T: Decodable>(T type: T.Type, _ key: Key) throws -> T {
        try decode(type, forKey: key)
    }

    private func decodeIfPresent<T: Decodable>(T type: T.Type, _ key: Key) throws -> T? {
        try decodeIfPresent(type, forKey: key)
    }

    private func nested(_ key: Key) throws -> TaggedDecoder {
        guard let (s, _) = try source(key) else {
            throw ValueError.codec("missing field \(key.stringValue)")
        }
        return TaggedDecoder(context: decoder.context, source: s, depth: decoder.depth + 1, codingPath: codingPath + [key],
                             options: [:], typeName: "a nested container")
    }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
        try nested(key).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer {
        try nested(key).unkeyedContainer()
    }

    func superDecoder() throws -> Decoder {
        throw ValueError.codec("a struct of numbered fields has no super decoder")
    }

    func superDecoder(forKey key: Key) throws -> Decoder {
        try nested(key)
    }
}

struct TaggedUnkeyed: UnkeyedDecodingContainer {
    let decoder: TaggedDecoder
    let starts: [Int]
    var currentIndex = 0

    init(decoder: TaggedDecoder, starts: [Int]) {
        self.decoder = decoder
        self.starts = starts
    }

    var codingPath: [CodingKey] {
        decoder.codingPath
    }

    var count: Int? {
        starts.count
    }

    var isAtEnd: Bool {
        currentIndex >= starts.count
    }

    private func next() throws -> Int {
        guard !isAtEnd else {
            throw ValueError.codec("no element \(currentIndex) in a list of \(starts.count)")
        }
        return starts[currentIndex]
    }

    mutating func decodeNil() throws -> Bool {
        if decoder.context.isNil(at: try next()) {
            currentIndex += 1
            return true
        }
        return false
    }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let start = try next()
        let r = try decoder.context.decode(T.self, .single(start), depth: decoder.depth,
                                           path: codingPath + [AnyCodingKey(intValue: currentIndex)])
        currentIndex += 1
        return r
    }

    mutating func decodeIfPresent<T: Decodable>(_ type: T.Type) throws -> T? {
        if T.self != Value.self, try decodeNil() {
            return nil
        }
        return try decode(T.self)
    }

    private mutating func nestedDecoder() throws -> TaggedDecoder {
        let d = TaggedDecoder(context: decoder.context, source: .single(try next()), depth: decoder.depth,
                              codingPath: codingPath + [AnyCodingKey(intValue: currentIndex)], options: [:], typeName: "a nested container")
        currentIndex += 1
        return d
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
        try nestedDecoder().container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer {
        try nestedDecoder().unkeyedContainer()
    }

    mutating func superDecoder() throws -> Decoder {
        try nestedDecoder()
    }
}

struct TaggedSingle: SingleValueDecodingContainer {
    let decoder: TaggedDecoder

    var codingPath: [CodingKey] {
        decoder.codingPath
    }

    func decodeNil() -> Bool {
        decoder.context.isNil(at: decoder.source.last)
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try decoder.context.decode(T.self, .single(decoder.source.last), depth: decoder.depth, path: codingPath)
    }
}

extension Reader {

    /// Steps over one value without building it, whose depth is `base`,
    /// within the limits.
    mutating func skip(base: Int) throws {
        // The values still to read in each list or map that is open.
        var open = [Int]()
        while true {
            try limits.checkDepth(base + open.count)
            let code = try byte()
            var n = 0
            switch code {
            case 0x00...0x7f, 0xe0...0xff, 0xc0, 0xc1, 0xc2, 0xc3:
                break
            case 0x80...0x8f:
                n = 2 * (try limits.checkCollectionLength(UInt64(code & 0x0f)))
            case 0xde, 0xdf:
                n = 2 * (try limits.checkCollectionLength(uint(code == 0xde ? 2 : 4)))
            case 0x90...0x9f:
                n = try limits.checkCollectionLength(UInt64(code & 0x0f))
            case 0xdc, 0xdd:
                n = try limits.checkCollectionLength(uint(code == 0xdc ? 2 : 4))
            case 0xa0...0xbf:
                try advance(limits.checkByteLength(UInt64(code & 0x1f)))
            case 0xd9, 0xc4:
                try advance(limits.checkByteLength(uint(1)))
            case 0xda, 0xc5:
                try advance(limits.checkByteLength(uint(2)))
            case 0xdb, 0xc6:
                try advance(limits.checkByteLength(uint(4)))
            case 0xc7, 0xc8, 0xc9:
                try advance(limits.checkByteLength(uint(code == 0xc7 ? 1 : code == 0xc8 ? 2 : 4)) + 1)
            case 0xcc, 0xd0:
                try advance(1)
            case 0xcd, 0xd1:
                try advance(2)
            case 0xca, 0xce, 0xd2:
                try advance(4)
            case 0xcb, 0xcf, 0xd3:
                try advance(8)
            case 0xd4:
                try advance(2)
            case 0xd5:
                try advance(3)
            case 0xd6:
                try advance(5)
            case 0xd7:
                try advance(9)
            case 0xd8:
                try advance(17)
            default:
                throw ValueError.malformed("invalid MessagePack code 0x" + String(code, radix: 16))
            }
            if n > 0 {
                open.append(n)
                continue
            }
            // A whole value: it counts against the lists and maps it
            // completes, outwards.
            while let last = open.last {
                if last > 1 {
                    open[open.count - 1] = last - 1
                    break
                }
                open.removeLast()
            }
            if open.isEmpty {
                return
            }
        }
    }

    mutating func advance(_ n: Int) throws {
        guard buf.count - pos >= n else {
            throw ValueError.unexpectedEnd
        }
        pos += n
    }
}
