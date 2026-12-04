// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

// The kinds of values are Codable for the encoders and decoders of other
// libraries, Foundation's JSONEncoder and PropertyListEncoder among them, so
// that a value can be a field of any Codable type. They are written in the
// form of lossless JSON (`JSONMode`): what such a coder has (null, booleans,
// 64-bit integers, doubles that are not integers, strings, arrays, objects)
// as it is, and every other kind as an object with a single wrapper key, so
// that a value reads back as the value it was:
//
//     {"$double": "2"}                  a double the coder would read back as an integer,
//                                       or has no number for: integral, -0, NaN, infinite
//     {"$bigint": "123"}                a big integer
//     {"$decimal": "1.10"}              a decimal, with its exact digits
//     {"$bin": "AQI="}                  binary, in standard base64
//     {"$timestamp": "2026-10-30T07:28:39.075Z"}
//     {"$sparse": {"0": "a", "5": "b"}} a sparse list, by index
//     {"$ext": {"base64": "AQ==", "type": 7}}
//     {"$map": {"$bin": "x"}}           a map whose only key is a wrapper key
//
// This library's own codecs, `ValueCodec` and `StructCodec`, do not go through
// these conformances: they write the kinds as the kinds they are.

extension Value: Codable {

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null:
            try c.encodeNil()
        case .bool(let b):
            try c.encode(b)
        case .number(let n):
            switch n {
            case .long(let v):
                try c.encode(v)
            case .double(let d):
                if d.isFinite && d.rounded(.towardZero) != d {
                    try c.encode(d)
                } else {
                    try c.encode([JSONKey.double: DoubleFormat.text(d)])
                }
            case .bigInt(let b):
                try c.encode([JSONKey.bigInt: b.description])
            case .decimal(let d):
                try c.encode([JSONKey.decimal: d.description])
            }
        case .string(let s):
            switch s.storage {
            case .raw(let b):
                try c.encode([JSONKey.binary: Base64.encodeStd(b)])
            case .text(let t):
                try c.encode(Value.string(t, self, encoder))
            }
        case .timestamp(let t):
            try c.encode([JSONKey.timestamp: t.description])
        case .list(let l):
            switch l.storage {
            case .dense(let values):
                try c.encode(values)
            case .sparse(let items):
                var byIndex = [String: Value](minimumCapacity: items.count)
                for item in items {
                    byIndex[String(item.index)] = item.value
                }
                try c.encode([JSONKey.sparse: byIndex])
            }
        case .map(let m):
            // A dictionary, whose keys a coder takes as they are, unlike the
            // keys of a keyed container, which it may convert.
            var entries = [String: Value](minimumCapacity: m.slots.count)
            for slot in m.slots {
                entries[try Value.string(slot.key, self, encoder)] = slot.value
            }
            if m.slots.count == 1 && JSONKey.isWrapper(m.slots[0].key) {
                // The map would read back as the wrapped kind: escape it.
                try c.encode([JSONKey.map: entries])
            } else {
                try c.encode(entries)
            }
        case .unknown(let x):
            let body: [String: Value] = ["base64": Value(Base64.encodeStd(x.data)), "type": .number(.long(Int64(x.type)))]
            try c.encode([JSONKey.ext: body])
        }
    }

    private static func string(_ t: Text, _ v: Value, _ encoder: Encoder) throws -> String {
        guard t.isValid else {
            throw EncodingError.invalidValue(v, EncodingError.Context(
                codingPath: encoder.codingPath, debugDescription: "a string that is not valid UTF-8 has no form outside MessagePack"))
        }
        return t.string
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
            return
        }
        if let b = try? c.decode(Bool.self) {
            self = .bool(b)
            return
        }
        if let n = try? c.decode(Int64.self) {
            self = .number(.long(n))
            return
        }
        if let n = try? c.decode(UInt64.self) {
            self = .number(Number(n))
            return
        }
        if let d = try? c.decode(Double.self) {
            self = .number(.double(d))
            return
        }
        if let s = try? c.decode(String.self) {
            self = Value(s)
            return
        }
        if (try? decoder.unkeyedContainer()) != nil {
            self = .list(ListValue(try c.decode([Value].self)))
            return
        }
        if let keyed = try? decoder.container(keyedBy: AnyCodingKey.self) {
            let keys = keyed.allKeys
            if keys.count == 1, JSONKey.all.contains(keys[0].stringValue) {
                let key = keys[0].stringValue
                if key == JSONKey.map {
                    // The object inside is a map, whatever its keys.
                    guard let inner = try c.decode([String: [String: Value]].self).first?.value else {
                        throw DecodingError.dataCorruptedError(in: c, debugDescription: "\(key) wants an object")
                    }
                    self = .map(MapValue(inner))
                    return
                }
                guard let inner = try c.decode([String: Value].self).first?.value else {
                    throw DecodingError.dataCorruptedError(in: c, debugDescription: "\(key) wants a value")
                }
                do {
                    self = try JSONParser.wrapped(key, inner, limits: .default)
                } catch let e as ValueError {
                    throw DecodingError.dataCorruptedError(in: c, debugDescription: e.message)
                }
                return
            }
            self = .map(MapValue(try c.decode([String: Value].self)))
            return
        }
        // What a property list has and JSON lacks.
        if let d = try? c.decode(Data.self) {
            self = .binary(d)
            return
        }
        if let d = try? c.decode(Date.self) {
            self = .timestamp(Timestamp(d))
            return
        }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a value")
    }

    /// The value a decoder holds, of the kind a type wants.
    fileprivate static func decode<T>(_ type: T.Type, from decoder: Decoder, _ kind: String, _ pick: (Value) -> T?) throws -> T {
        let v = try Value(from: decoder)
        guard let x = pick(v) else {
            throw DecodingError.typeMismatch(T.self, DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "expected \(kind), got \(v.kind)"))
        }
        return x
    }
}

extension Number: Codable {
    public init(from decoder: Decoder) throws {
        self = try Value.decode(Number.self, from: decoder, "a number") {
            if case .number(let n) = $0 {
                return n
            }
            return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        try Value.number(self).encode(to: encoder)
    }
}

extension StringValue: Codable {
    public init(from decoder: Decoder) throws {
        self = try Value.decode(StringValue.self, from: decoder, "a string") {
            if case .string(let s) = $0 {
                return s
            }
            return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        try Value.string(self).encode(to: encoder)
    }
}

extension ListValue: Codable {
    public init(from decoder: Decoder) throws {
        self = try Value.decode(ListValue.self, from: decoder, "a list") {
            if case .list(let l) = $0 {
                return l
            }
            return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        try Value.list(self).encode(to: encoder)
    }
}

extension MapValue: Codable {
    public init(from decoder: Decoder) throws {
        self = try Value.decode(MapValue.self, from: decoder, "a map") {
            if case .map(let m) = $0 {
                return m
            }
            return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        try Value.map(self).encode(to: encoder)
    }
}

extension ExtensionValue: Codable {
    public init(from decoder: Decoder) throws {
        self = try Value.decode(ExtensionValue.self, from: decoder, "an extension") {
            if case .unknown(let x) = $0 {
                return x
            }
            return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        try Value.unknown(self).encode(to: encoder)
    }
}

extension Timestamp: Codable {
    /// RFC 3339 text, or a value that is a timestamp.
    public init(from decoder: Decoder) throws {
        if let c = try? decoder.singleValueContainer(), let text = try? c.decode(String.self) {
            do {
                self = try Timestamp.parse(text)
            } catch let e as ValueError {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: e.message)
            }
            return
        }
        self = try Value.decode(Timestamp.self, from: decoder, "a timestamp") {
            if case .timestamp(let t) = $0 {
                return t
            }
            return nil
        }
    }

    /// The RFC 3339 text in UTC: `2026-10-30T07:28:39.075Z`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}
