// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A value of the format: null, a boolean, a number, a string, a list, a map,
/// a timestamp, or an extension this library does not interpret.
///
/// Every value has one canonical encoding, its MessagePack bytes
/// (`pack()`), and two values are equal exactly when they are of the same
/// kind and encode to the same bytes. A value is a value in Swift's sense too:
/// a `let` never changes, a `var` changes in place, and nothing is shared
/// between two values, so a value can be passed between threads freely.
///
/// ```swift
/// let v: Value = ["name": "Alex", "score": 42, "tags": ["a", "b"]]
/// let bytes = v.pack()
/// let back = try Value.unpack(bytes)   // back == v
/// back["score"]?.int                   // 42
/// ```
public enum Value: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Number)
    case string(StringValue)
    case list(ListValue)
    case map(MapValue)
    case timestamp(Timestamp)
    /// An extension this library does not interpret, kept byte for byte.
    case unknown(ExtensionValue)

    /// The kind of a value. Go's `Kind`.
    public enum Kind: String, Sendable, Hashable, CustomStringConvertible {
        case null = "NULL"
        case bool = "BOOL"
        case number = "NUMBER"
        case string = "STRING"
        case list = "LIST"
        case map = "MAP"
        case unknown = "UNKNOWN"
        case timestamp = "TIMESTAMP"

        public var description: String {
            rawValue
        }
    }

    // MARK: - Creating

    public init(_ value: Bool) {
        self = .bool(value)
    }

    /// A long, or a big integer beyond the range of one.
    public init<T: BinaryInteger>(_ value: T) {
        self = .number(Number(value))
    }

    /// A double; any NaN is Go's NaN, the one of the canonical form.
    public init(_ value: Double) {
        self = .number(Number(value))
    }

    /// The double a float widens to.
    public init(_ value: Float) {
        self = .number(Number(value))
    }

    public init(_ value: Number) {
        self = .number(value)
    }

    public init(_ value: BigInt) {
        self = .number(.bigInt(value))
    }

    public init(_ value: BigDecimal) {
        self = .number(.decimal(value))
    }

    /// Text.
    public init(_ value: String) {
        self = .string(StringValue(value))
    }

    public init(_ value: StringValue) {
        self = .string(value)
    }

    public init(_ value: Timestamp) {
        self = .timestamp(value)
    }

    /// The timestamp of a date.
    public init(_ value: Date) {
        self = .timestamp(Timestamp(value))
    }

    public init(_ value: ListValue) {
        self = .list(value)
    }

    /// A dense list.
    public init(_ values: [Value]) {
        self = .list(ListValue(values))
    }

    public init(_ value: MapValue) {
        self = .map(value)
    }

    public init(_ dictionary: [String: Value]) {
        self = .map(MapValue(dictionary))
    }

    public init(_ value: ExtensionValue) {
        self = .unknown(value)
    }

    /// Binary.
    public static func binary<C: Collection>(_ bytes: C) -> Value where C.Element == UInt8 {
        .string(StringValue(raw: bytes))
    }

    /// Binary.
    public static func binary(_ data: Data) -> Value {
        .string(StringValue(raw: data))
    }

    // MARK: - Reading

    /// The kind of the value.
    public var kind: Kind {
        switch self {
        case .null: return .null
        case .bool: return .bool
        case .number: return .number
        case .string: return .string
        case .list: return .list
        case .map: return .map
        case .timestamp: return .timestamp
        case .unknown: return .unknown
        }
    }

    public var isNull: Bool {
        if case .null = self {
            return true
        }
        return false
    }

    /// The boolean, of a boolean.
    public var bool: Bool? {
        if case .bool(let b) = self {
            return b
        }
        return nil
    }

    /// The number, of a number.
    public var number: Number? {
        if case .number(let n) = self {
            return n
        }
        return nil
    }

    /// The number as an `Int`, of a number that is an integer within range.
    public var int: Int? {
        guard let n = number, let v = try? n.exactInt(bits: Int.bitWidth) else {
            return nil
        }
        return Int(v)
    }

    /// The number as an `Int64`, of a number that is an integer within range.
    public var int64: Int64? {
        try? number?.exactInt(bits: 64)
    }

    /// The number as the nearest double, of a number.
    public var double: Double? {
        number?.doubleValue
    }

    /// The text, of a string that is text (not binary). A byte of foreign text
    /// that is not UTF-8 reads as U+FFFD.
    public var string: String? {
        if case .string(let s) = self, s.type == .utf8 {
            return s.utf8
        }
        return nil
    }

    /// The string, text or binary.
    public var stringValue: StringValue? {
        if case .string(let s) = self {
            return s
        }
        return nil
    }

    /// The bytes of a string: the binary, or the UTF-8 of text.
    public var bytes: [UInt8]? {
        stringValue?.bytes
    }

    /// The list, of a list.
    public var list: ListValue? {
        if case .list(let l) = self {
            return l
        }
        return nil
    }

    /// The map, of a map.
    public var map: MapValue? {
        if case .map(let m) = self {
            return m
        }
        return nil
    }

    /// The timestamp, of a timestamp.
    public var timestamp: Timestamp? {
        if case .timestamp(let t) = self {
            return t
        }
        return nil
    }

    /// The extension, of one this library does not interpret.
    public var extensionValue: ExtensionValue? {
        if case .unknown(let x) = self {
            return x
        }
        return nil
    }

    /// The value under a key of a map, or nil. Setting on a map puts or (with
    /// nil) removes the first entry under the key; setting on null makes it a
    /// map first; setting on a value of another kind does nothing.
    public subscript(key: String) -> Value? {
        get {
            map?[key]
        }
        set {
            var m: MapValue
            switch self {
            case .map(let existing):
                m = existing
            case .null:
                m = MapValue()
            default:
                return
            }
            self = .null
            m[key] = newValue
            self = .map(m)
        }
    }

    /// The value at an index of a list, or nil. Setting on a list puts or
    /// (with nil) removes the value at the index; setting on null makes it a
    /// list first; setting on a value of another kind does nothing.
    public subscript(index: Int) -> Value? {
        get {
            list?[index]
        }
        set {
            var l: ListValue
            switch self {
            case .list(let existing):
                l = existing
            case .null:
                l = ListValue()
            default:
                return
            }
            self = .null
            l[index] = newValue
            self = .list(l)
        }
    }

    // MARK: - Text

    /// The human-readable text of the value as Go's `String()` writes it: the
    /// text of a string, the decimal of a long, a big number in hexadecimal,
    /// RFC 3339 for a timestamp, `jsonify()` for a list or a map.
    var descriptionText: Text {
        if case .string(let s) = self {
            return s.descriptionText
        }
        return Text(description)
    }

    /// The JSON of the value, as Go's `Jsonify` writes it (the rendering
    /// value-rpc's JSON speaks): text quoted as `strconv.Quote` quotes it
    /// where that is JSON, a double that is not finite as `null`, a big
    /// number, binary, a timestamp and an extension as quoted text, a sparse
    /// list as an object keyed by index. It does not tell every kind apart;
    /// `json(_:)` does.
    public func jsonify() -> String {
        var out = [UInt8]()
        Value.jsonify(self, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    static func jsonify(_ root: Value, into out: inout [UInt8]) {
        var open = [Children]()
        var v = root
        while true {
            switch v {
            case .null:
                out.append(contentsOf: "null".utf8)
            case .bool(let b):
                out.append(contentsOf: (b ? "true" : "false").utf8)
            case .number(let n):
                switch n {
                case .long(let x):
                    out.append(contentsOf: String(x).utf8)
                case .double(let d):
                    out.append(contentsOf: (d.isFinite ? DoubleFormat.plain(d) : "null").utf8)
                case .bigInt, .decimal:
                    quoted(n.description, into: &out)
                }
            case .string(let s):
                switch s.storage {
                case .text(let t):
                    GoQuote.quote(t, into: &out)
                case .raw:
                    quoted(s.description, into: &out)
                }
            case .list, .map:
                // A sparse list is an object keyed by index.
                let c = Children(v)!
                out.append(c.kind == .dense ? UInt8(ascii: "[") : UInt8(ascii: "{"))
                if c.count > 0 {
                    open.append(c)
                } else {
                    out.append(c.kind == .dense ? UInt8(ascii: "]") : UInt8(ascii: "}"))
                }
            case .timestamp(let t):
                quoted(t.description, into: &out)
            case .unknown(let x):
                quoted(x.description, into: &out)
            }
            // The next element, closing the lists and maps that are done.
            while !open.isEmpty && open[open.count - 1].next == open[open.count - 1].count {
                out.append(open[open.count - 1].kind == .dense ? UInt8(ascii: "]") : UInt8(ascii: "}"))
                open.removeLast()
            }
            guard !open.isEmpty else {
                return
            }
            let top = open.count - 1
            let i = open[top].next
            open[top].next = i + 1
            if i != 0 {
                out.append(UInt8(ascii: ","))
            }
            switch open[top].kind {
            case .dense:
                v = open[top].dense[i]
            case .sparse:
                out.append(UInt8(ascii: "\""))
                out.append(contentsOf: String(open[top].items[i].index).utf8)
                out.append(contentsOf: "\": ".utf8)
                v = open[top].items[i].value
            case .map:
                GoQuote.quote(open[top].slots[i].key, into: &out)
                out.append(contentsOf: ": ".utf8)
                v = open[top].slots[i].value
            }
        }
    }

    /// Text in quotes, not escaped, as Go writes these texts.
    private static func quoted(_ s: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        out.append(contentsOf: s.utf8)
        out.append(UInt8(ascii: "\""))
    }
}

extension Value: CustomStringConvertible {
    /// The human-readable text of the value, as Go's `String()` writes it: the
    /// text of a string (binary as `base64,` and its base64), `null`, `true`,
    /// the decimal of a long, the shortest digits of a double, a big integer
    /// or a decimal in hexadecimal (`0x7b`, `0x01e2afx-03`), RFC 3339 for a
    /// timestamp, `jsonify()` for a list or a map.
    public var description: String {
        switch self {
        case .null:
            return "null"
        case .bool(let b):
            return b ? "true" : "false"
        case .number(let n):
            return n.description
        case .string(let s):
            return s.description
        case .list, .map:
            return jsonify()
        case .timestamp(let t):
            return t.description
        case .unknown(let x):
            return x.description
        }
    }
}

extension Value: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral {

    public init(nilLiteral: ()) {
        self = .null
    }

    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }

    public init(integerLiteral value: Int64) {
        self = .number(.long(value))
    }

    public init(floatLiteral value: Double) {
        self = .number(Number(value))
    }

    public init(stringLiteral value: String) {
        self = .string(StringValue(value))
    }

    public init(arrayLiteral elements: Value...) {
        self = .list(ListValue(elements))
    }

    public init(dictionaryLiteral elements: (String, Value)...) {
        self = .map(MapValue(entries: elements))
    }
}
