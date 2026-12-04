// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

// MARK: - Field options

/// What a Go struct tag says of a field beyond its name, which the field's
/// coding key gives. A type that adopts `ValueFields` gives the options of its
/// fields to the codecs.
public struct FieldOptions: Sendable, Hashable {

    /// `ValueCodec` leaves the field out at its zero value (false, zero, an
    /// empty string or collection, nil) and does not require it when reading.
    /// Go's `omitempty`.
    public var omitEmpty: Bool

    /// `StructCodec` writes an array field as one entry per element under
    /// the field's number rather than as one list, and reads the entries back
    /// into the array. Go's `repeated:"true"`.
    public var repeated: Bool

    /// The signing projections the field belongs to: `ValueCodec.signBytes`
    /// with any of these selectors includes it. Go's `sign:"a,b"`.
    public var sign: Set<String>

    public init(omitEmpty: Bool = false, repeated: Bool = false, sign: Set<String> = []) {
        self.omitEmpty = omitEmpty
        self.repeated = repeated
        self.sign = sign
    }

    /// Only `omitEmpty`.
    public static let omitEmpty = FieldOptions(omitEmpty: true)

    /// Only `repeated`.
    public static let repeated = FieldOptions(repeated: true)

    /// Only the signing selectors.
    public static func sign(_ selectors: String...) -> FieldOptions {
        FieldOptions(sign: Set(selectors))
    }
}

/// A type whose fields have options for the codecs: what Go says in struct
/// tags beyond the name of a field.
///
///     struct License: Codable, ValueFields {
///         var domain = "license/v1"
///         var product: String
///         var note = ""
///         var sig: [UInt8] = []
///
///         enum CodingKeys: String, CodingKey {
///             case domain = "_dom", product, note, sig
///         }
///
///         static let fieldOptions: [String: FieldOptions] = [
///             "_dom": .sign("license"),
///             "product": .sign("license", "audit"),
///             "note": FieldOptions(omitEmpty: true, sign: ["license"]),
///         ]
///     }
public protocol ValueFields {
    /// The options of the fields that have any, by the string value of their
    /// coding keys: the name a field has in the map for `ValueCodec`, the name
    /// of the case for a field of `StructCodec` numbered by an `Int` raw value.
    static var fieldOptions: [String: FieldOptions] { get }
}

// MARK: - ValueCodec

/// Converts `Codable` objects to and from values: a struct is a map keyed by
/// the string values of its coding keys. It is the Go implementation's
/// `Marshal` and `Unmarshal` (with `ValueCodec`), and maps types as Go maps
/// their twins, so that a Swift struct and a Go struct with the same names
/// write the same bytes and read each other's:
///
/// | Swift | Value | Go |
/// |---|---|---|
/// | `Bool` | bool | `bool` |
/// | `Int`, `Int8` ... `Int64` | number (long) | `int` ... `int64` |
/// | `UInt` ... `UInt64` | number: a long, or a big integer above the range of one | `uint` ... `uint64` |
/// | `Double`, `Float` | number (double) | `float64`, `float32` |
/// | `String` | string | `string` |
/// | `[UInt8]`, `Data`, `UUID` | binary | `[]byte`, `[N]byte` |
/// | `BigInt`, `BigDecimal` | number (big integer, decimal) | `big.Int`, `decimal.Decimal` |
/// | `Date`, `Timestamp` | timestamp | `time.Time` |
/// | `Value`, `Number`, `StringValue`, `ListValue`, `MapValue` | itself | `value.Value` and its kinds |
/// | an array, a set | list | a slice |
/// | `[String: T]` | map | `map[string]T` |
/// | a struct | map | a struct |
/// | `nil` | null | a nil pointer or interface |
///
/// A field is required when reading unless its options (`ValueFields`) say
/// `omitEmpty` or the codec allows missing fields; a field present as null
/// leaves the field at its zero value (nil for an optional). Numbers convert
/// as Go converts them: an integer field takes the integer part and wraps, a
/// float field the nearest float; the lossless codec refuses a number that
/// does not survive the conversion instead. A `BigInt` or `BigDecimal` field
/// takes only a number it holds exactly, in either codec.
///
/// A `ValueCodec` is immutable and safe to share between threads.
public struct ValueCodec: Sendable {

    /// The codec of Go's `Marshal` and `Unmarshal`: missing fields are
    /// required unless `omitEmpty`, and numbers convert as Go converts them.
    public static let `default` = ValueCodec()

    /// Whether reading leaves a field whose key the map lacks at its zero
    /// value instead of failing, as Go's json and msgpack codecs do.
    public let allowsMissingFields: Bool

    /// Whether reading refuses a number that does not convert into its field
    /// without loss.
    public let isLossless: Bool

    public init(allowsMissingFields: Bool = false, isLossless: Bool = false) {
        self.allowsMissingFields = allowsMissingFields
        self.isLossless = isLossless
    }

    /// The codec with absent fields allowed: a reader of a struct that gained
    /// fields reads values written before. Go's `AllowMissing`.
    public func allowMissing() -> ValueCodec {
        ValueCodec(allowsMissingFields: true, isLossless: isLossless)
    }

    /// The codec with lossless number conversion: reading sets a numeric
    /// field only when the number survives the conversion, and fails naming
    /// the field otherwise. Go's `Lossless`.
    public func lossless() -> ValueCodec {
        ValueCodec(allowsMissingFields: allowsMissingFields, isLossless: true)
    }

    /// The value of an object. Go's `Marshal`.
    public func marshal<T: Encodable>(_ object: T) throws -> Value {
        try Coding.encode(object, mode: .named, selector: nil).value
    }

    /// The object a value holds. Go's `Unmarshal`.
    public func unmarshal<T: Decodable>(_ value: Value, as type: T.Type = T.self) throws -> T {
        try Coding.decode(T.self, from: value, at: [], rules: rules)
    }

    /// The canonical bytes of the value of an object: `marshal` and `pack`.
    public func pack<T: Encodable>(_ object: T) throws -> [UInt8] {
        try marshal(object).pack()
    }

    /// The object in canonical bytes: `Value.unpack` and `unmarshal`.
    public func unpack<T: Decodable, C: Collection>(_ bytes: C, as type: T.Type = T.self, limits: Limits = .default) throws -> T
        where C.Element == UInt8 {
        try unmarshal(Value.unpack(bytes, limits: limits), as: T.self)
    }

    /// The canonical bytes of the signing projection of an object for a
    /// selector: the map of only the fields whose options carry that selector
    /// in `sign`, whether empty or not. Sign these bytes and verify against the
    /// same projection rebuilt by the peer: canonical packing makes them the
    /// same in every process and implementation, whatever the order of the
    /// fields. Include a domain field (a constant string with the same
    /// selector) per message type for domain separation. Go's `SignBytes`.
    ///
    /// - Throws: `ValueError` for an empty selector or an object that is not
    ///   a struct.
    public func signBytes<T: Encodable>(_ object: T, selector: String) throws -> [UInt8] {
        guard !selector.isEmpty else {
            throw ValueError.codec("signBytes and signHash require a non-empty selector")
        }
        let (value, keyed) = try Coding.encode(object, mode: .named, selector: selector)
        guard keyed, case .map = value else {
            throw ValueError.codec("signBytes and signHash require a struct, got \(T.self)")
        }
        return value.pack()
    }

    /// The SHA-256 digest of `signBytes`. Go's `SignHash` with `crypto.SHA256`.
    public func signHash<T: Encodable>(_ object: T, selector: String) throws -> [UInt8] {
        SHA256Digest.hash(try signBytes(object, selector: selector))
    }

    /// The digest of `signBytes` by any hash function. Go's `SignHash`.
    public func signHash<T: Encodable, R>(_ object: T, selector: String, hash: ([UInt8]) throws -> R) throws -> R {
        try hash(signBytes(object, selector: selector))
    }

    var rules: Coding.Rules {
        Coding.Rules(lossless: isLossless, allowMissing: allowsMissingFields, strictNull: false)
    }
}

// MARK: - The kinds the codecs know

/// What the two codecs share: the types they write as values themselves, and
/// how a value reads back into each.
enum Coding {

    enum Mode {
        /// A struct is a map keyed by name: `ValueCodec`.
        case named
        /// A struct is a map keyed by number: `StructCodec`.
        case tagged
    }

    struct Rules {
        /// A number converts into a field only without loss.
        var lossless: Bool
        /// A field whose key the map lacks is left at its zero value.
        var allowMissing: Bool
        /// Null reads only into a `Value` (`StructCodec`, where Go assigns the
        /// value itself) rather than as a zero value.
        var strictNull: Bool
    }

    static func options<T>(of type: T.Type) -> [String: FieldOptions] {
        (type as? ValueFields.Type)?.fieldOptions ?? [:]
    }

    /// The value of an object of a type the codecs write directly, or nil for
    /// a type that encodes itself.
    static func value<T>(of object: T) -> Value? {
        if T.self == [UInt8].self {
            // Asked of the type: an empty array of anything casts to [UInt8].
            return .binary(object as! [UInt8])
        }
        switch object {
        case let v as Value:
            return v
        case let v as Bool:
            return .bool(v)
        case let v as String:
            return Value(v)
        case let v as Int:
            return .number(.long(Int64(v)))
        case let v as Int64:
            return .number(.long(v))
        case let v as Int32:
            return .number(.long(Int64(v)))
        case let v as Int16:
            return .number(.long(Int64(v)))
        case let v as Int8:
            return .number(.long(Int64(v)))
        case let v as UInt:
            return .number(Number(v))
        case let v as UInt64:
            return .number(Number(v))
        case let v as UInt32:
            return .number(.long(Int64(v)))
        case let v as UInt16:
            return .number(.long(Int64(v)))
        case let v as UInt8:
            return .number(.long(Int64(v)))
        case let v as Double:
            // The bits as they are, a NaN's included, as Go writes a float64.
            return .number(.double(v))
        case let v as Float:
            return .number(.double(Double(bitPattern: Reader.widen(v.bitPattern))))
        case let v as Data:
            return .binary(v)
        case let v as Number:
            return .number(v)
        case let v as StringValue:
            return .string(v)
        case let v as ListValue:
            return .list(v)
        case let v as MapValue:
            return .map(v)
        case let v as Timestamp:
            return .timestamp(v)
        case let v as ExtensionValue:
            return .unknown(v)
        case let v as BigInt:
            return .number(.bigInt(v))
        case let v as BigDecimal:
            return .number(.decimal(v))
        case let v as Date:
            return .timestamp(Timestamp(v))
        case let v as UUID:
            return .binary(withUnsafeBytes(of: v.uuid) { Array($0) })
        case let v as URL:
            return Value(v.absoluteString)
        default:
            return nil
        }
    }

    /// Whether an object is empty as Go's omitempty sees it: false, zero, an
    /// empty string or collection, nil. A struct and a value of a kind are
    /// never empty, nor are numbers that are not plain integers or floats.
    static func isEmpty<T>(_ object: T) -> Bool {
        if T.self is OptionalType.Type {
            // A cast would look through the optional: ask whether it holds
            // anything. Go's non-nil pointer is not empty, whatever it points
            // to.
            return Mirror(reflecting: object).children.isEmpty
        }
        switch object {
        case is Value, is StringValue, is ListValue, is MapValue, is Number, is Timestamp, is ExtensionValue, is BigInt, is BigDecimal:
            return false
        case let v as Bool:
            return !v
        case let v as Int:
            return v == 0
        case let v as Int64:
            return v == 0
        case let v as Int32:
            return v == 0
        case let v as Int16:
            return v == 0
        case let v as Int8:
            return v == 0
        case let v as UInt:
            return v == 0
        case let v as UInt64:
            return v == 0
        case let v as UInt32:
            return v == 0
        case let v as UInt16:
            return v == 0
        case let v as UInt8:
            return v == 0
        case let v as Double:
            return v == 0
        case let v as Float:
            return v == 0
        case let v as String:
            return v.isEmpty
        case let v as any Collection:
            return v.isEmpty
        default:
            return false
        }
    }

    // MARK: Encoding

    /// Encodes an object, and reports whether its top level was a keyed
    /// container, which is what a struct is.
    static func encode<T: Encodable>(_ object: T, mode: Mode, selector: String?) throws -> (value: Value, keyed: Bool) {
        if let v = value(of: object) {
            return (v, false)
        }
        let node = EncodedNode()
        let encoder = ValueEncoderImpl(mode: mode, codingPath: [], node: node, options: options(of: T.self), selector: selector)
        try object.encode(to: encoder)
        return (try build(node), node.fields != nil)
    }

    static func build(_ slot: EncodedSlot) throws -> Value {
        switch slot {
        case .value(let v):
            return v
        case .node(let n):
            return try build(n)
        }
    }

    /// The value of what an encoder built: a map for a keyed container, in
    /// which a key written twice keeps the last, a list for an unkeyed one.
    static func build(_ node: EncodedNode) throws -> Value {
        if let fields = node.fields {
            var slots = [String: Value](minimumCapacity: fields.count)
            for f in fields {
                slots[f.key.stringValue] = try build(f.slot)
            }
            return .map(MapValue(slots))
        }
        if let items = node.items {
            return .list(ListValue(try items.map { try build($0) }))
        }
        if let s = node.single {
            return try build(s)
        }
        return .null
    }

    // MARK: Decoding

    /// Reads an object from a value.
    static func decode<T: Decodable>(_ type: T.Type, from value: Value, at path: [CodingKey], rules: Rules) throws -> T {
        if let direct = readers[ObjectIdentifier(T.self)] {
            return try direct(value, rules) as! T
        }
        let decoder = ValueDecoderImpl(value: value, codingPath: path, rules: rules,
                                       options: options(of: T.self), typeName: "\(T.self)")
        return try T(from: decoder)
    }

    static func isDirect<T>(_ type: T.Type) -> Bool {
        readers[ObjectIdentifier(type)] != nil
    }

    static func mismatch(_ v: Value, _ type: String) -> ValueError {
        ValueError.codec("cannot unmarshal \(v.kind) into \(type)")
    }

    /// How a value reads into a type the codecs read directly.
    private typealias DirectReader = @Sendable (Value, Rules) throws -> Any

    private static func zero<T>(_ v: Value, _ rules: Rules, _ type: String, _ zero: T) throws -> T {
        if !rules.strictNull, case .null = v {
            return zero
        }
        throw mismatch(v, type)
    }

    private static func signed<I: FixedWidthInteger & SignedInteger>(_ v: Value, _ rules: Rules) throws -> I {
        guard case .number(let n) = v else {
            return try zero(v, rules, "\(I.self)", 0)
        }
        if rules.lossless {
            return I(truncatingIfNeeded: try n.exactInt(bits: I.bitWidth))
        }
        return I(truncatingIfNeeded: n.int64Value)
    }

    private static func unsigned<I: FixedWidthInteger & UnsignedInteger>(_ v: Value, _ rules: Rules) throws -> I {
        guard case .number(let n) = v else {
            return try zero(v, rules, "\(I.self)", 0)
        }
        if rules.lossless {
            return I(truncatingIfNeeded: try n.exactUInt(bits: I.bitWidth))
        }
        return I(truncatingIfNeeded: wrapUnsigned(n))
    }

    /// The default conversion of a number into an unsigned field. A big
    /// integer or a decimal gives the low 64 bits of its integer part, so that
    /// one within the range of the field is that number; any other number
    /// goes through `int64Value`, so that a negative long, which is how an
    /// unsigned field above the range of a long was written before Go's
    /// v1.6.1, wraps back into it. Go's `wrapUnsigned`.
    static func wrapUnsigned(_ n: Number) -> UInt64 {
        switch n {
        case .bigInt(let b):
            return b.lowBits
        case .decimal(let d):
            return d.integerPart.lowBits
        default:
            return UInt64(bitPattern: n.int64Value)
        }
    }

    /// The float nearest a double, as Go's `float32(x)` gives it: a NaN keeps
    /// the top of its payload and is quiet.
    static func narrow(_ d: Double) -> Float {
        if d.isNaN {
            let bits = d.bitPattern
            return Float(bitPattern: UInt32(bits >> 32) & 0x8000_0000 | 0x7fc0_0000 | UInt32(truncatingIfNeeded: bits >> 29) & 0x003f_ffff)
        }
        return Float(d)
    }

    /// The instant of a timestamp, or of a number of Unix milliseconds, which
    /// is how Go wrote a time.Time before v1.5.0.
    private static func instant(_ v: Value, _ rules: Rules, _ type: String) throws -> Timestamp {
        switch v {
        case .timestamp(let t):
            return t
        case .number(let n):
            let ms = n.int64Value
            let (s, r) = ms.quotientAndRemainder(dividingBy: 1000)
            return r < 0 ? Timestamp(seconds: s - 1, nanoseconds: (r + 1000) * 1_000_000)
                : Timestamp(seconds: s, nanoseconds: r * 1_000_000)
        default:
            // Go's zero time.Time, the first instant of the year 1.
            return try zero(v, rules, type, Timestamp(seconds: -62_135_596_800))
        }
    }

    private static let readers: [ObjectIdentifier: DirectReader] = {
        var r = [ObjectIdentifier: DirectReader]()
        r[ObjectIdentifier(Value.self)] = { v, _ in v }
        r[ObjectIdentifier(Bool.self)] = { v, rules in
            if case .bool(let b) = v {
                return b
            }
            return try zero(v, rules, "Bool", false)
        }
        r[ObjectIdentifier(Int.self)] = { v, rules in try signed(v, rules) as Int }
        r[ObjectIdentifier(Int64.self)] = { v, rules in try signed(v, rules) as Int64 }
        r[ObjectIdentifier(Int32.self)] = { v, rules in try signed(v, rules) as Int32 }
        r[ObjectIdentifier(Int16.self)] = { v, rules in try signed(v, rules) as Int16 }
        r[ObjectIdentifier(Int8.self)] = { v, rules in try signed(v, rules) as Int8 }
        r[ObjectIdentifier(UInt.self)] = { v, rules in try unsigned(v, rules) as UInt }
        r[ObjectIdentifier(UInt64.self)] = { v, rules in try unsigned(v, rules) as UInt64 }
        r[ObjectIdentifier(UInt32.self)] = { v, rules in try unsigned(v, rules) as UInt32 }
        r[ObjectIdentifier(UInt16.self)] = { v, rules in try unsigned(v, rules) as UInt16 }
        r[ObjectIdentifier(UInt8.self)] = { v, rules in try unsigned(v, rules) as UInt8 }
        r[ObjectIdentifier(Double.self)] = { v, rules in
            guard case .number(let n) = v else {
                return try zero(v, rules, "Double", 0.0)
            }
            return rules.lossless ? try n.exactDouble() : n.doubleValue
        }
        r[ObjectIdentifier(Float.self)] = { v, rules in
            guard case .number(let n) = v else {
                return try zero(v, rules, "Float", Float(0))
            }
            return rules.lossless ? try n.exactFloat() : narrow(n.doubleValue)
        }
        r[ObjectIdentifier(String.self)] = { v, rules in
            if case .string(let s) = v {
                return s.utf8
            }
            return try zero(v, rules, "String", "")
        }
        r[ObjectIdentifier([UInt8].self)] = { v, rules in
            if case .string(let s) = v {
                return s.bytes
            }
            return try zero(v, rules, "[UInt8]", [UInt8]())
        }
        r[ObjectIdentifier(Data.self)] = { v, rules in
            if case .string(let s) = v {
                return s.data
            }
            return try zero(v, rules, "Data", Data())
        }
        r[ObjectIdentifier(UUID.self)] = { v, rules in
            if case .string(let s) = v {
                let b = s.bytes
                if b.count == 16 {
                    return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                                       b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
                }
                if s.type == .utf8, let u = UUID(uuidString: s.utf8) {
                    return u
                }
                throw ValueError.codec("a string of \(b.count) bytes is not a UUID")
            }
            return try zero(v, rules, "UUID", UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))
        }
        r[ObjectIdentifier(URL.self)] = { v, _ in
            guard case .string(let s) = v, let u = URL(string: s.utf8) else {
                throw mismatch(v, "URL")
            }
            return u
        }
        r[ObjectIdentifier(Number.self)] = { v, rules in
            if case .number(let n) = v {
                return n
            }
            return try zero(v, rules, "Number", Number.zero)
        }
        r[ObjectIdentifier(StringValue.self)] = { v, rules in
            if case .string(let s) = v {
                return s
            }
            return try zero(v, rules, "StringValue", StringValue.empty)
        }
        r[ObjectIdentifier(ListValue.self)] = { v, rules in
            if case .list(let l) = v {
                return l
            }
            return try zero(v, rules, "ListValue", ListValue.empty)
        }
        r[ObjectIdentifier(MapValue.self)] = { v, rules in
            if case .map(let m) = v {
                return m
            }
            return try zero(v, rules, "MapValue", MapValue.empty)
        }
        r[ObjectIdentifier(ExtensionValue.self)] = { v, _ in
            if case .unknown(let x) = v {
                return x
            }
            throw mismatch(v, "ExtensionValue")
        }
        r[ObjectIdentifier(Timestamp.self)] = { v, rules in try instant(v, rules, "Timestamp") }
        r[ObjectIdentifier(Date.self)] = { v, rules in try instant(v, rules, "Date").date }
        r[ObjectIdentifier(BigInt.self)] = { v, rules in
            guard case .number(let n) = v else {
                return try zero(v, rules, "BigInt", BigInt(0))
            }
            return try n.exactBigInt()
        }
        r[ObjectIdentifier(BigDecimal.self)] = { v, rules in
            guard case .number(let n) = v else {
                return try zero(v, rules, "BigDecimal", BigDecimal.zero)
            }
            return try n.exactDecimal()
        }
        return r
    }()
}

/// Optional, whatever it wraps: what `Coding.isEmpty` asks of a type.
private protocol OptionalType {}

extension Optional: OptionalType {}

extension ValueError {
    /// The error as it happened in a field.
    func inField(_ name: String) -> ValueError {
        ValueError(code, "field \"\(name)\": \(message)")
    }
}

/// A coding key for an index or a name the coder made up.
struct AnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

// MARK: - The encoder

/// What a container holds: a value of a kind the codecs know, or what a
/// nested encoder built.
enum EncodedSlot {
    case value(Value)
    case node(EncodedNode)
}

/// What an encoder builds. Containers fill it in, and may hand out nested
/// containers that fill in later.
final class EncodedNode {
    var single: EncodedSlot?
    var items: [EncodedSlot]?
    var fields: [EncodedField]?
}

struct EncodedField {
    let key: CodingKey
    let options: FieldOptions
    let slot: EncodedSlot
}

final class ValueEncoderImpl: Encoder {
    let mode: Coding.Mode
    let codingPath: [CodingKey]
    let node: EncodedNode
    let options: [String: FieldOptions]
    /// The signing projection: only at the top, where it picks the fields.
    let selector: String?

    var userInfo: [CodingUserInfoKey: Any] {
        [:]
    }

    init(mode: Coding.Mode, codingPath: [CodingKey], node: EncodedNode, options: [String: FieldOptions], selector: String?) {
        self.mode = mode
        self.codingPath = codingPath
        self.node = node
        self.options = options
        self.selector = selector
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        if node.fields == nil {
            node.fields = []
        }
        return KeyedEncodingContainer(KeyedEncoding<Key>(encoder: self))
    }

    func unkeyedContainer() -> UnkeyedEncodingContainer {
        if node.items == nil {
            node.items = []
        }
        return UnkeyedEncoding(encoder: self)
    }

    func singleValueContainer() -> SingleValueEncodingContainer {
        SingleEncoding(encoder: self)
    }

    /// What an object is in a container: its value for a kind the codecs
    /// know, what it encodes itself to otherwise.
    func slot<T: Encodable>(_ object: T, at path: [CodingKey]) throws -> EncodedSlot {
        if let v = Coding.value(of: object) {
            return .value(v)
        }
        let node = EncodedNode()
        let sub = ValueEncoderImpl(mode: mode, codingPath: path, node: node, options: Coding.options(of: T.self), selector: nil)
        do {
            try object.encode(to: sub)
        } catch let e as ValueError where !path.isEmpty {
            throw e.inField(path[path.count - 1].stringValue)
        }
        return .node(node)
    }

    /// A nested encoder of a new node.
    func nested(_ path: [CodingKey], keyed: Bool) -> (EncodedNode, ValueEncoderImpl) {
        let node = EncodedNode()
        if keyed {
            node.fields = []
        } else {
            node.items = []
        }
        return (node, ValueEncoderImpl(mode: mode, codingPath: path, node: node, options: [:], selector: nil))
    }
}

struct KeyedEncoding<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let encoder: ValueEncoderImpl

    var codingPath: [CodingKey] {
        encoder.codingPath
    }

    /// The options of a field to write, or nil when it is left out: when it
    /// is not in the signing projection, or empty and `omitEmpty`.
    private func include(_ key: Key, empty: () -> Bool) -> FieldOptions? {
        let options = encoder.options[key.stringValue] ?? FieldOptions()
        guard encoder.mode == .named else {
            return options
        }
        if let s = encoder.selector {
            return options.sign.contains(s) ? options : nil
        }
        if options.omitEmpty && empty() {
            return nil
        }
        return options
    }

    private func append(_ key: Key, _ options: FieldOptions, _ slot: EncodedSlot) {
        encoder.node.fields!.append(EncodedField(key: key, options: options, slot: slot))
    }

    mutating func encodeNil(forKey key: Key) throws {
        // A nil field is not on the wire of a struct of numbered fields.
        guard encoder.mode == .named, let o = include(key, empty: { true }) else {
            return
        }
        append(key, o, .value(.null))
    }

    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        guard let o = include(key, empty: { Coding.isEmpty(value) }) else {
            return
        }
        append(key, o, try encoder.slot(value, at: codingPath + [key]))
    }

    mutating func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }

    mutating func encode(_ value: Bool, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: String, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Double, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Float, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Int, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Int8, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Int16, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Int32, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: Int64, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: UInt, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: UInt8, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: UInt16, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: UInt32, forKey key: Key) throws { try put(value, key) }
    mutating func encode(_ value: UInt64, forKey key: Key) throws { try put(value, key) }

    mutating func encodeIfPresent(_ value: Bool?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: String?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Double?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Float?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Int?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Int8?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Int16?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Int32?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: Int64?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: UInt?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: UInt8?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: UInt16?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: UInt32?, forKey key: Key) throws { try put(value, key) }
    mutating func encodeIfPresent(_ value: UInt64?, forKey key: Key) throws { try put(value, key) }

    private mutating func put<T: Encodable>(_ value: T?, _ key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type, forKey key: Key) -> KeyedEncodingContainer<NestedKey> {
        let (node, sub) = encoder.nested(codingPath + [key], keyed: true)
        append(key, encoder.options[key.stringValue] ?? FieldOptions(), .node(node))
        return KeyedEncodingContainer(KeyedEncoding<NestedKey>(encoder: sub))
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
        let (node, sub) = encoder.nested(codingPath + [key], keyed: false)
        append(key, encoder.options[key.stringValue] ?? FieldOptions(), .node(node))
        return UnkeyedEncoding(encoder: sub)
    }

    mutating func superEncoder() -> Encoder {
        superEncoder(forKey: Key(stringValue: "super")!)
    }

    mutating func superEncoder(forKey key: Key) -> Encoder {
        let node = EncodedNode()
        append(key, encoder.options[key.stringValue] ?? FieldOptions(), .node(node))
        return ValueEncoderImpl(mode: encoder.mode, codingPath: codingPath + [key], node: node, options: [:], selector: nil)
    }
}

struct UnkeyedEncoding: UnkeyedEncodingContainer {
    let encoder: ValueEncoderImpl

    var codingPath: [CodingKey] {
        encoder.codingPath
    }

    var count: Int {
        encoder.node.items!.count
    }

    private var key: CodingKey {
        AnyCodingKey(intValue: count)
    }

    mutating func encodeNil() throws {
        encoder.node.items!.append(.value(.null))
    }

    mutating func encode<T: Encodable>(_ value: T) throws {
        try put(value)
    }

    mutating func encode(_ value: Bool) throws { encoder.node.items!.append(.value(.bool(value))) }
    mutating func encode(_ value: String) throws { encoder.node.items!.append(.value(Value(value))) }
    mutating func encode(_ value: Double) throws { try put(value) }
    mutating func encode(_ value: Float) throws { try put(value) }
    mutating func encode(_ value: Int) throws { try put(value) }
    mutating func encode(_ value: Int8) throws { try put(value) }
    mutating func encode(_ value: Int16) throws { try put(value) }
    mutating func encode(_ value: Int32) throws { try put(value) }
    mutating func encode(_ value: Int64) throws { try put(value) }
    mutating func encode(_ value: UInt) throws { try put(value) }
    mutating func encode(_ value: UInt8) throws { try put(value) }
    mutating func encode(_ value: UInt16) throws { try put(value) }
    mutating func encode(_ value: UInt32) throws { try put(value) }
    mutating func encode(_ value: UInt64) throws { try put(value) }

    private mutating func put<T: Encodable>(_ value: T) throws {
        let slot = try encoder.slot(value, at: codingPath + [key])
        encoder.node.items!.append(slot)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        let (node, sub) = encoder.nested(codingPath + [key], keyed: true)
        encoder.node.items!.append(.node(node))
        return KeyedEncodingContainer(KeyedEncoding<NestedKey>(encoder: sub))
    }

    mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
        let (node, sub) = encoder.nested(codingPath + [key], keyed: false)
        encoder.node.items!.append(.node(node))
        return UnkeyedEncoding(encoder: sub)
    }

    mutating func superEncoder() -> Encoder {
        let node = EncodedNode()
        let path = codingPath + [key]
        encoder.node.items!.append(.node(node))
        return ValueEncoderImpl(mode: encoder.mode, codingPath: path, node: node, options: [:], selector: nil)
    }
}

struct SingleEncoding: SingleValueEncodingContainer {
    let encoder: ValueEncoderImpl

    var codingPath: [CodingKey] {
        encoder.codingPath
    }

    mutating func encodeNil() throws {
        encoder.node.single = .value(.null)
    }

    mutating func encode<T: Encodable>(_ value: T) throws {
        encoder.node.single = try encoder.slot(value, at: codingPath)
    }

    mutating func encode(_ value: Bool) throws { encoder.node.single = .value(.bool(value)) }
    mutating func encode(_ value: String) throws { encoder.node.single = .value(Value(value)) }
    mutating func encode(_ value: Double) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: Float) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: Int) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: Int8) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: Int16) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: Int32) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: Int64) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: UInt) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: UInt8) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: UInt16) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: UInt32) throws { encoder.node.single = .value(Coding.value(of: value)!) }
    mutating func encode(_ value: UInt64) throws { encoder.node.single = .value(Coding.value(of: value)!) }
}

// MARK: - The decoder

final class ValueDecoderImpl: Decoder {
    let value: Value
    let codingPath: [CodingKey]
    let rules: Coding.Rules
    let options: [String: FieldOptions]
    /// The type being read, for errors.
    let typeName: String

    var userInfo: [CodingUserInfoKey: Any] {
        [:]
    }

    init(value: Value, codingPath: [CodingKey], rules: Coding.Rules, options: [String: FieldOptions], typeName: String) {
        self.value = value
        self.codingPath = codingPath
        self.rules = rules
        self.options = options
        self.typeName = typeName
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        switch value {
        case .map(let m):
            // A key the map has more than once gives its last value, as in Go.
            return KeyedDecodingContainer(KeyedDecoding<Key>(decoder: self, entries: m.dictionary, zeroFill: false))
        case .null where !rules.strictNull:
            // Null leaves a struct at its zero value: every field at its own.
            return KeyedDecodingContainer(KeyedDecoding<Key>(decoder: self, entries: [:], zeroFill: true))
        default:
            throw Coding.mismatch(value, typeName)
        }
    }

    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        switch value {
        case .list(let l):
            return UnkeyedDecoding(decoder: self, items: l.values)
        case .null where !rules.strictNull:
            return UnkeyedDecoding(decoder: self, items: [])
        default:
            throw Coding.mismatch(value, typeName)
        }
    }

    func singleValueContainer() throws -> SingleValueDecodingContainer {
        SingleDecoding(decoder: self)
    }

    func decode<T: Decodable>(_ type: T.Type, from value: Value, at path: [CodingKey]) throws -> T {
        try Coding.decode(T.self, from: value, at: path, rules: rules)
    }
}

struct KeyedDecoding<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let decoder: ValueDecoderImpl
    let entries: [String: Value]
    /// The struct is read from null: every field is at its zero value.
    let zeroFill: Bool

    var codingPath: [CodingKey] {
        decoder.codingPath
    }

    var allKeys: [Key] {
        entries.keys.compactMap { Key(stringValue: $0) }
    }

    func contains(_ key: Key) -> Bool {
        entries[key.stringValue] != nil
    }

    /// The value of a field, or nil when the map lacks it and that is
    /// allowed.
    private func entry(_ key: Key) throws -> Value? {
        let name = key.stringValue
        if let v = entries[name] {
            return v
        }
        if zeroFill || decoder.rules.allowMissing || decoder.options[name]?.omitEmpty == true {
            return nil
        }
        throw ValueError.codec("missing required field \"\(name)\"")
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        guard let v = try entry(key) else {
            return true
        }
        return v == .null
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        let v = try entry(key) ?? .null
        do {
            return try decoder.decode(T.self, from: v, at: codingPath + [key])
        } catch let e as ValueError {
            throw e.inField(key.stringValue)
        }
    }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let v = try entry(key) else {
            return nil
        }
        if case .null = v {
            // Present but null leaves the field at its zero value, as Go
            // leaves it: nil, a `Value?` included.
            return nil
        }
        do {
            return try decoder.decode(T.self, from: v, at: codingPath + [key])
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

    private func nested(_ key: Key) throws -> ValueDecoderImpl {
        ValueDecoderImpl(value: try entry(key) ?? .null, codingPath: codingPath + [key], rules: decoder.rules,
                         options: [:], typeName: "a nested container")
    }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> {
        try nested(key).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer {
        try nested(key).unkeyedContainer()
    }

    func superDecoder() throws -> Decoder {
        try superDecoder(forKey: Key(stringValue: "super")!)
    }

    func superDecoder(forKey key: Key) throws -> Decoder {
        try nested(key)
    }
}

struct UnkeyedDecoding: UnkeyedDecodingContainer {
    let decoder: ValueDecoderImpl
    let items: [Value]
    var currentIndex = 0

    init(decoder: ValueDecoderImpl, items: [Value]) {
        self.decoder = decoder
        self.items = items
    }

    var codingPath: [CodingKey] {
        decoder.codingPath
    }

    var count: Int? {
        items.count
    }

    var isAtEnd: Bool {
        currentIndex >= items.count
    }

    private func next() throws -> Value {
        guard !isAtEnd else {
            throw ValueError.codec("no element \(currentIndex) in a list of \(items.count)")
        }
        return items[currentIndex]
    }

    mutating func decodeNil() throws -> Bool {
        if try next() == .null {
            currentIndex += 1
            return true
        }
        return false
    }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let v = try next()
        let r = try decoder.decode(T.self, from: v, at: codingPath + [AnyCodingKey(intValue: currentIndex)])
        currentIndex += 1
        return r
    }

    mutating func decodeIfPresent<T: Decodable>(_ type: T.Type) throws -> T? {
        if case .null = try next() {
            currentIndex += 1
            return nil
        }
        return try decode(T.self)
    }

    mutating func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type) throws -> KeyedDecodingContainer<NestedKey> {
        let d = ValueDecoderImpl(value: try next(), codingPath: codingPath + [AnyCodingKey(intValue: currentIndex)],
                                 rules: decoder.rules, options: [:], typeName: "a nested container")
        currentIndex += 1
        return try d.container(keyedBy: type)
    }

    mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer {
        let d = ValueDecoderImpl(value: try next(), codingPath: codingPath + [AnyCodingKey(intValue: currentIndex)],
                                 rules: decoder.rules, options: [:], typeName: "a nested container")
        currentIndex += 1
        return try d.unkeyedContainer()
    }

    mutating func superDecoder() throws -> Decoder {
        let d = ValueDecoderImpl(value: try next(), codingPath: codingPath + [AnyCodingKey(intValue: currentIndex)],
                                 rules: decoder.rules, options: [:], typeName: "a nested container")
        currentIndex += 1
        return d
    }
}

struct SingleDecoding: SingleValueDecodingContainer {
    let decoder: ValueDecoderImpl

    var codingPath: [CodingKey] {
        decoder.codingPath
    }

    func decodeNil() -> Bool {
        decoder.value == .null
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try decoder.decode(T.self, from: decoder.value, at: codingPath)
    }
}
