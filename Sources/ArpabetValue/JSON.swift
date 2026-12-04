// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How `json(_:)` writes the kinds plain JSON lacks. Go's `JSONMode`.
///
/// Plain JSON has numbers, strings, booleans, null, arrays and objects; a
/// value has more kinds. Each kind JSON lacks is written as an object with a
/// single wrapper key, and `Value.parseJSON(_:)` reads it back:
///
///     {"$long": "5"}                              a 64-bit integer
///     {"$double": "1.5"}                          a double; also "NaN", "Infinity", "-Infinity"
///     {"$bigint": "123"}                          a big integer, in decimal
///     {"$decimal": "1.10"}                        a decimal, with its exact digits
///     {"$bin": "AQI="}                            binary, in standard base64
///     {"$timestamp": "2026-10-30T07:28:39.075Z"}  an instant, RFC 3339 in UTC
///     {"$sparse": {"0": "a", "5": "b"}}           a sparse list, by index
///     {"$ext": {"base64": "AQ==", "type": 7}}     an extension the library does not know
///     {"$map": {"$bin": "x"}}                     a map whose only key is a wrapper key
public enum JSONMode: String, Sendable, Hashable, CustomStringConvertible {
    /// Longs, doubles and decimals as JSON numbers with their exact digits,
    /// the rest wrapped: for people and for plain JSON tools. Its numbers read
    /// back as decimals.
    case relaxed
    /// Every kind plain JSON lacks wrapped, numbers included, so that
    /// `parseJSON` reads back the same value.
    case canonical

    public var description: String {
        rawValue
    }
}

/// The wrapper keys of lossless JSON.
enum JSONKey {
    static let long = "$long"
    static let double = "$double"
    static let bigInt = "$bigint"
    static let decimal = "$decimal"
    static let binary = "$bin"
    static let timestamp = "$timestamp"
    static let sparse = "$sparse"
    static let ext = "$ext"
    static let map = "$map"

    static let all: Set<String> = [long, double, bigInt, decimal, binary, timestamp, sparse, ext, map]

    static func isWrapper(_ key: Text) -> Bool {
        guard case .string(let s) = key.storage, s.utf8.first == UInt8(ascii: "$") else {
            return false
        }
        return all.contains(s)
    }
}

extension Value {

    /// The lossless JSON of the value in the mode. Go's `FormatJSON`.
    ///
    /// - Throws: `ValueError` for text that is not valid UTF-8, which has no
    ///   JSON form, and for a value nested deeper than `limits.maxDepth`.
    public func json(_ mode: JSONMode = .canonical, limits: Limits = .default) throws -> String {
        var out = [UInt8]()
        try JSONWriter(mode: mode, limits: limits).write(self, depth: 0, into: &out)
        return String(decoding: out, as: UTF8.self)
    }

    /// The lossless JSON of the value as UTF-8 bytes.
    public func jsonData(_ mode: JSONMode = .canonical, limits: Limits = .default) throws -> Data {
        var out = [UInt8]()
        try JSONWriter(mode: mode, limits: limits).write(self, depth: 0, into: &out)
        return Data(out)
    }

    /// Reads a value from JSON text written in either mode. A bare number is
    /// a decimal from its exact text, integers included; an object whose only
    /// key is a wrapper key is the wrapped kind, and a malformed wrapper fails
    /// rather than reading as a map. Duplicate keys, lone surrogates, raw
    /// control characters and text after the value fail too. The limits
    /// apply, and a number may have at most `limits.maxDecimalExponent`
    /// characters. Go's `ParseJSON`.
    public static func parseJSON(_ text: String, limits: Limits = .default) throws -> Value {
        var text = text
        return try text.withUTF8 { try JSONParser.parse($0, limits: limits) }
    }

    /// Reads a value from JSON in UTF-8; a string that is not valid UTF-8
    /// fails.
    public static func parseJSON<C: Collection>(_ bytes: C, limits: Limits = .default) throws -> Value
        where C.Element == UInt8 {
        if let r = try bytes.withContiguousStorageIfAvailable({ try JSONParser.parse($0, limits: limits) }) {
            return r
        }
        return try Array(bytes).withUnsafeBufferPointer { try JSONParser.parse($0, limits: limits) }
    }

    /// Reads a value from JSON in UTF-8.
    public static func parseJSON(_ data: Data, limits: Limits = .default) throws -> Value {
        try data.withUnsafeBytes { raw in
            try JSONParser.parse(raw.bindMemory(to: UInt8.self), limits: limits)
        }
    }
}

// MARK: - Writing

struct JSONWriter {
    let mode: JSONMode
    let limits: Limits

    /// A list or a map the writer is in: its elements yet to write, the text
    /// that closes it, and the depth of its elements.
    private struct Open {
        var children: Children
        let close: String
        let depth: Int
    }

    /// Writes a value whose depth is `base`, its lists and maps open on a
    /// stack of their own (`Children`).
    func write(_ root: Value, depth base: Int, into out: inout [UInt8]) throws {
        var open = [Open]()
        var v = root
        var depth = base
        while true {
            try limits.checkDepth(depth)
            switch v {
            case .null:
                out.append(contentsOf: "null".utf8)
            case .bool(let b):
                out.append(contentsOf: (b ? "true" : "false").utf8)
            case .number(let n):
                writeNumber(n, into: &out)
            case .string(let s):
                switch s.storage {
                case .raw(let b):
                    JSONWriter.wrapper(JSONKey.binary, Base64.encodeStd(b), into: &out)
                case .text(let t):
                    try JSONWriter.string(t, into: &out)
                }
            case .timestamp(let t):
                JSONWriter.wrapper(JSONKey.timestamp, t.description, into: &out)
            case .unknown(let x):
                out.append(contentsOf: "{\"\(JSONKey.ext)\":{\"base64\":\"".utf8)
                Base64.encode(x.data, padded: true, into: &out)
                out.append(contentsOf: "\",\"type\":".utf8)
                out.append(contentsOf: String(x.type).utf8)
                out.append(contentsOf: "}}".utf8)
            case .list, .map:
                let c = Children(v)!
                let close: String
                var inner = depth + 1
                switch c.kind {
                case .dense:
                    out.append(UInt8(ascii: "["))
                    close = "]"
                case .sparse:
                    out.append(contentsOf: "{\"\(JSONKey.sparse)\":{".utf8)
                    close = "}}"
                case .map:
                    if c.count == 1 && JSONKey.isWrapper(c.slots[0].key) {
                        // The map would read back as the wrapped kind: escape
                        // it.
                        out.append(contentsOf: "{\"\(JSONKey.map)\":{".utf8)
                        close = "}}"
                        inner = depth + 2
                    } else {
                        out.append(UInt8(ascii: "{"))
                        close = "}"
                    }
                }
                if c.count > 0 {
                    open.append(Open(children: c, close: close, depth: inner))
                } else {
                    out.append(contentsOf: close.utf8)
                }
            }
            // The next element, closing the lists and maps that are done.
            while !open.isEmpty && open[open.count - 1].children.next == open[open.count - 1].children.count {
                out.append(contentsOf: open[open.count - 1].close.utf8)
                open.removeLast()
            }
            guard !open.isEmpty else {
                return
            }
            let top = open.count - 1
            let i = open[top].children.next
            open[top].children.next = i + 1
            if i > 0 {
                out.append(UInt8(ascii: ","))
            }
            depth = open[top].depth
            switch open[top].children.kind {
            case .dense:
                v = open[top].children.dense[i]
            case .sparse:
                out.append(UInt8(ascii: "\""))
                out.append(contentsOf: String(open[top].children.items[i].index).utf8)
                out.append(contentsOf: "\":".utf8)
                v = open[top].children.items[i].value
            case .map:
                try JSONWriter.string(open[top].children.slots[i].key, into: &out)
                out.append(UInt8(ascii: ":"))
                v = open[top].children.slots[i].value
            }
        }
    }

    private func writeNumber(_ n: Number, into out: inout [UInt8]) {
        switch n {
        case .long(let v):
            if mode == .canonical {
                JSONWriter.wrapper(JSONKey.long, String(v), into: &out)
            } else {
                out.append(contentsOf: String(v).utf8)
            }
        case .double(let d):
            if mode == .canonical || !d.isFinite {
                JSONWriter.wrapper(JSONKey.double, DoubleFormat.text(d), into: &out)
            } else {
                out.append(contentsOf: DoubleFormat.text(d).utf8)
            }
        case .bigInt(let b):
            JSONWriter.wrapper(JSONKey.bigInt, b.description, into: &out)
        case .decimal(let d):
            if mode == .canonical {
                JSONWriter.wrapper(JSONKey.decimal, d.description, into: &out)
            } else {
                out.append(contentsOf: d.description.utf8)
            }
        }
    }

    /// `{"key":"text"}`; the texts are ASCII that needs no escape.
    static func wrapper(_ key: String, _ text: String, into out: inout [UInt8]) {
        out.append(contentsOf: "{\"".utf8)
        out.append(contentsOf: key.utf8)
        out.append(contentsOf: "\":\"".utf8)
        out.append(contentsOf: text.utf8)
        out.append(contentsOf: "\"}".utf8)
    }

    /// A JSON string, escaping only what JSON requires.
    static func string(_ t: Text, into out: inout [UInt8]) throws {
        guard t.isValid else {
            throw ValueError.malformed("a string that is not valid UTF-8 has no JSON form")
        }
        out.append(UInt8(ascii: "\""))
        t.withUTF8 { b in
            for c in b {
                switch c {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"):
                    out.append(UInt8(ascii: "\\"))
                    out.append(c)
                case 0x0a:
                    out.append(contentsOf: "\\n".utf8)
                case 0x0d:
                    out.append(contentsOf: "\\r".utf8)
                case 0x09:
                    out.append(contentsOf: "\\t".utf8)
                case 0x08:
                    out.append(contentsOf: "\\b".utf8)
                case 0x0c:
                    out.append(contentsOf: "\\f".utf8)
                case 0x00..<0x20:
                    out.append(contentsOf: "\\u00".utf8)
                    out.append(Hex.digits[Int(c >> 4)])
                    out.append(Hex.digits[Int(c & 0xf)])
                default:
                    out.append(c)
                }
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}

// MARK: - Reading

/// The parser reads JSON into nodes first: a leaf is its value, an array a
/// list of nodes and an object a list of entries. Only when an object is
/// complete is it known whether it is a wrapper, and whether the object inside
/// a `$map` escape is a plain map, so wrappers are read when the nodes are
/// built.
struct JSONParser {
    let data: UnsafeBufferPointer<UInt8>
    let limits: Limits
    var pos = 0

    init(data: UnsafeBufferPointer<UInt8>, limits: Limits) {
        self.data = data
        self.limits = limits
    }

    static func parse(_ data: UnsafeBufferPointer<UInt8>, limits: Limits) throws -> Value {
        var p = JSONParser(data: data, limits: limits)
        return try p.parseAll()
    }

    /// A JSON value read: a leaf is its value, an array and an object refer
    /// to their elements by their positions among the nodes, which are kept
    /// in one flat array, so that letting go of them takes no recursion.
    enum Node {
        case leaf(Value)
        case array([Int])
        case object(at: Int, entries: [(key: Text, node: Int)])
    }

    static func error(_ at: Int, _ message: String) -> ValueError {
        ValueError.malformed("json at offset \(at): \(message)")
    }

    /// An error of a part of the text, at its offset: a limit stays a limit.
    static func error(_ at: Int, _ e: ValueError) -> ValueError {
        ValueError(e.code, "json at offset \(at): \(e.message)")
    }

    func error(_ message: String) -> ValueError {
        JSONParser.error(pos, message)
    }

    mutating func parseAll() throws -> Value {
        space()
        let nodes = try tree()
        space()
        if pos != data.count {
            throw error("text after the value")
        }
        return try JSONParser.build(nodes, limits: limits)
    }

    mutating func space() {
        while pos < data.count {
            switch data[pos] {
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                pos += 1
            default:
                return
            }
        }
    }

    mutating func next(_ c: UInt8) -> Bool {
        if pos < data.count && data[pos] == c {
            pos += 1
            return true
        }
        return false
    }

    /// An array or an object the parser is in: its elements so far, and the
    /// key of the entry being read.
    private struct OpenNode {
        let at: Int
        let isObject: Bool
        var items: [Int] = []
        var entries: [(key: Text, node: Int)] = []
        var key = Text("")

        init(at: Int, isObject: Bool) {
            self.at = at
            self.isObject = isObject
        }

        var count: Int {
            isObject ? entries.count : items.count
        }
    }

    /// Reads one value into nodes, the arrays and objects that are open kept
    /// on a stack of their own rather than on the thread's, as the
    /// MessagePack reader keeps them. The value is the last node.
    mutating func tree() throws -> [Node] {
        var nodes = [Node]()
        var open = [OpenNode]()
        while true {
            try limits.checkDepth(open.count)
            guard pos < data.count else {
                throw error("unexpected end")
            }
            var n: Node
            let c = data[pos]
            switch c {
            case UInt8(ascii: "{"):
                let at = pos
                pos += 1
                space()
                if next(UInt8(ascii: "}")) {
                    n = .object(at: at, entries: [])
                } else {
                    var o = OpenNode(at: at, isObject: true)
                    o.key = try key()
                    open.append(o)
                    continue
                }
            case UInt8(ascii: "["):
                let at = pos
                pos += 1
                space()
                if next(UInt8(ascii: "]")) {
                    n = .array([])
                } else {
                    open.append(OpenNode(at: at, isObject: false))
                    continue
                }
            case UInt8(ascii: "\""):
                n = .leaf(.string(StringValue(text: try string())))
            case UInt8(ascii: "t"):
                n = try literal("true", .bool(true))
            case UInt8(ascii: "f"):
                n = try literal("false", .bool(false))
            case UInt8(ascii: "n"):
                n = try literal("null", .null)
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                let at = pos
                guard let end = JSONParser.scanNumber(data, from: pos) else {
                    throw error("malformed number")
                }
                pos = end
                do {
                    n = .leaf(.number(.decimal(try JSONParser.decimalText(Array(data[at..<end]), limits: limits))))
                } catch let e as ValueError {
                    throw JSONParser.error(at, e)
                }
            default:
                throw error("unexpected character 0x" + String(c, radix: 16))
            }
            // The value is an element of the array or object it is in, which
            // it may complete, and so on outwards.
            while true {
                nodes.append(n)
                guard !open.isEmpty else {
                    return nodes
                }
                let top = open.count - 1
                if open[top].isObject {
                    open[top].entries.append((open[top].key, nodes.count - 1))
                } else {
                    open[top].items.append(nodes.count - 1)
                }
                _ = try limits.checkCollectionLength(UInt64(open[top].count))
                space()
                if next(UInt8(ascii: ",")) {
                    space()
                    if open[top].isObject {
                        open[top].key = try key()
                    }
                    break
                }
                if next(open[top].isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")) {
                    let o = open.removeLast()
                    n = o.isObject ? .object(at: o.at, entries: o.entries) : .array(o.items)
                    continue
                }
                throw error(open[top].isObject ? "expected ',' or '}'" : "expected ',' or ']'")
            }
        }
    }

    /// The key of an entry, and the colon after it.
    private mutating func key() throws -> Text {
        space()
        guard pos < data.count, data[pos] == UInt8(ascii: "\"") else {
            throw error("expected a key")
        }
        let key = try string()
        space()
        guard next(UInt8(ascii: ":")) else {
            throw error("expected ':'")
        }
        space()
        return key
    }

    private mutating func literal(_ word: String, _ v: Value) throws -> Node {
        let w = Array(word.utf8)
        guard data.count - pos >= w.count, data[pos..<pos + w.count].elementsEqual(w) else {
            throw error("unexpected text")
        }
        pos += w.count
        return .leaf(v)
    }

    /// A string: escapes decoded, surrogate pairs joined; lone surrogates, raw
    /// control characters and invalid UTF-8 refused.
    private mutating func string() throws -> Text {
        pos += 1
        var b = [UInt8]()
        var from = pos
        while pos < data.count {
            let c = data[pos]
            if c == UInt8(ascii: "\"") {
                b.append(contentsOf: UnsafeBufferPointer(rebasing: data[from..<pos]))
                pos += 1
                guard UTF8Validation.isValid(b) else {
                    throw error("string is not valid UTF-8")
                }
                _ = try limits.checkByteLength(UInt64(b.count))
                return Text(bytes: b)
            } else if c == UInt8(ascii: "\\") {
                b.append(contentsOf: UnsafeBufferPointer(rebasing: data[from..<pos]))
                let r = try escape()
                JSONParser.appendUTF8(r, to: &b)
                from = pos
            } else if c < 0x20 {
                throw error("control character in a string")
            } else {
                pos += 1
            }
        }
        throw error("unterminated string")
    }

    private mutating func escape() throws -> UInt32 {
        pos += 1
        guard pos < data.count else {
            throw error("unterminated escape")
        }
        let c = data[pos]
        pos += 1
        switch c {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"):
            return UInt32(c)
        case UInt8(ascii: "b"):
            return 0x08
        case UInt8(ascii: "f"):
            return 0x0c
        case UInt8(ascii: "n"):
            return 0x0a
        case UInt8(ascii: "r"):
            return 0x0d
        case UInt8(ascii: "t"):
            return 0x09
        case UInt8(ascii: "u"):
            var r = try hex4()
            if r >= 0xd800 && r < 0xe000 {
                guard r < 0xdc00, next(UInt8(ascii: "\\")), next(UInt8(ascii: "u")) else {
                    throw error("lone surrogate")
                }
                let r2 = try hex4()
                guard r2 >= 0xdc00 && r2 < 0xe000 else {
                    throw error("lone surrogate")
                }
                r = 0x10000 + ((r - 0xd800) << 10) + (r2 - 0xdc00)
            }
            return r
        default:
            throw error("unknown escape")
        }
    }

    private mutating func hex4() throws -> UInt32 {
        guard pos + 4 <= data.count else {
            throw error("short \\u escape")
        }
        var r: UInt32 = 0
        for c in data[pos..<pos + 4] {
            guard let d = Hex.digit(c) else {
                throw error("malformed \\u escape")
            }
            r = r << 4 | UInt32(d)
        }
        pos += 4
        return r
    }

    static func appendUTF8(_ r: UInt32, to b: inout [UInt8]) {
        switch r {
        case 0..<0x80:
            b.append(UInt8(r))
        case 0x80..<0x800:
            b.append(UInt8(0xc0 | r >> 6))
            b.append(UInt8(0x80 | r & 0x3f))
        case 0x800..<0x10000:
            b.append(UInt8(0xe0 | r >> 12))
            b.append(UInt8(0x80 | (r >> 6) & 0x3f))
            b.append(UInt8(0x80 | r & 0x3f))
        default:
            b.append(UInt8(0xf0 | r >> 18))
            b.append(UInt8(0x80 | (r >> 12) & 0x3f))
            b.append(UInt8(0x80 | (r >> 6) & 0x3f))
            b.append(UInt8(0x80 | r & 0x3f))
        }
    }

    /// The end of the JSON number at `from`, by RFC 8259's grammar.
    static func scanNumber(_ b: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
        var i = from
        func digits() -> Int {
            var n = 0
            while i < b.count && b[i] >= UInt8(ascii: "0") && b[i] <= UInt8(ascii: "9") {
                i += 1
                n += 1
            }
            return n
        }
        if i < b.count && b[i] == UInt8(ascii: "-") {
            i += 1
        }
        if i < b.count && b[i] == UInt8(ascii: "0") {
            i += 1
        } else if digits() == 0 {
            return nil
        }
        if i < b.count && b[i] == UInt8(ascii: ".") {
            i += 1
            if digits() == 0 {
                return nil
            }
        }
        if i < b.count && (b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E")) {
            i += 1
            if i < b.count && (b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-")) {
                i += 1
            }
            if digits() == 0 {
                return nil
            }
        }
        return i
    }

    /// Reports whether the text is one whole JSON number.
    static func isNumber(_ s: [UInt8]) -> Bool {
        s.withUnsafeBufferPointer { scanNumber($0, from: 0) == s.count }
    }

    /// The decimal of the exact text of a number. Go's `parseDecimalText`.
    static func decimalText(_ text: [UInt8], limits: Limits) throws -> BigDecimal {
        if limits.maxDecimalExponent > 0 && text.count > limits.maxDecimalExponent {
            throw ValueError.limit("number of \(text.count) characters exceeds limit \(limits.maxDecimalExponent)")
        }
        guard let d = BigDecimal.parse(text, json: false) else {
            throw ValueError.malformed("number \"\(String(decoding: text, as: UTF8.self))\" is not a decimal")
        }
        try limits.checkDecimalExponent(Int64(d.exponent))
        return d
    }

    // MARK: - Building

    /// An array or object whose value is being built: the nodes of its
    /// elements, and the values of those built so far.
    private struct Building {
        enum Mode {
            case array
            case object
            /// An object of a single wrapper key: the kind it wraps.
            case wrapper(String)
            /// `$map`: the object inside, taken as it is.
            case escape
        }

        let mode: Mode
        let at: Int
        let nodes: [Int]
        let keys: [Text]
        var values: [Value] = []

        init(_ mode: Mode, at: Int, nodes: [Int], keys: [Text] = []) {
            self.mode = mode
            self.at = at
            self.nodes = nodes
            self.keys = keys
            values.reserveCapacity(nodes.count)
        }

        func finish(_ limits: Limits) throws -> Value {
            switch mode {
            case .array:
                return .list(ListValue(values))
            case .object:
                var slots = [MapValue.Slot]()
                slots.reserveCapacity(keys.count)
                for (k, v) in zip(keys, values) {
                    slots.append(MapValue.Slot(key: k, value: v))
                }
                slots = MapValue.sorted(slots)
                for i in slots.indices.dropFirst() where slots[i - 1].key == slots[i].key {
                    throw JSONParser.error(at, "duplicate key \"\(slots[i].key.string)\"")
                }
                return .map(MapValue(slots: slots))
            case .wrapper(let key):
                do {
                    return try JSONParser.wrapped(key, values[0], limits: limits)
                } catch let e as ValueError {
                    throw JSONParser.error(at, e)
                }
            case .escape:
                return values[0]
            }
        }
    }

    /// The value of the nodes: wrappers read as the kinds they wrap, and the
    /// object inside a `$map` escape taken as it is. The arrays and objects
    /// being built are kept on a stack of their own.
    static func build(_ nodes: [Node], limits: Limits) throws -> Value {
        var open = [Building]()
        var n = nodes.count - 1
        // Whether an object is taken as it is, wrapper key or not.
        var literal = false
        while true {
            var v: Value
            switch nodes[n] {
            case .leaf(let x):
                v = x
            case .array(let items):
                guard !items.isEmpty else {
                    v = .list(.empty)
                    break
                }
                open.append(Building(.array, at: 0, nodes: items))
                n = items[0]
                literal = false
                continue
            case .object(let at, let entries):
                if !literal && entries.count == 1 && JSONKey.isWrapper(entries[0].key) {
                    let key = entries[0].key.string
                    let inner = entries[0].node
                    if key == JSONKey.map {
                        guard case .object = nodes[inner] else {
                            throw error(at, "\(key) wants an object")
                        }
                        open.append(Building(.escape, at: at, nodes: [inner]))
                        n = inner
                        literal = true
                    } else {
                        open.append(Building(.wrapper(key), at: at, nodes: [inner]))
                        n = inner
                        literal = false
                    }
                    continue
                }
                guard !entries.isEmpty else {
                    v = .map(.empty)
                    break
                }
                open.append(Building(.object, at: at, nodes: entries.map(\.node), keys: entries.map(\.key)))
                n = entries[0].node
                literal = false
                continue
            }
            // The value is an element of the array or object being built,
            // which it may complete, and so on outwards.
            while true {
                guard !open.isEmpty else {
                    return v
                }
                let top = open.count - 1
                open[top].values.append(v)
                let done = open[top].values.count
                if done < open[top].nodes.count {
                    n = open[top].nodes[done]
                    literal = false
                    break
                }
                v = try open.removeLast().finish(limits)
            }
        }
    }

    /// The value of a wrapper key. Go's `jsonWrapped`.
    static func wrapped(_ key: String, _ v: Value, limits: Limits) throws -> Value {
        func text() throws -> [UInt8] {
            guard case .string(let s) = v, case .text(let t) = s.storage else {
                throw ValueError.malformed("\(key) holds \(v.kind), want a string")
            }
            return t.bytes
        }
        func shown(_ s: [UInt8]) -> String {
            String(decoding: s, as: UTF8.self)
        }
        func isInteger(_ s: [UInt8]) -> Bool {
            isNumber(s) && !s.contains(where: { $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "e") || $0 == UInt8(ascii: "E") })
        }
        switch key {
        case JSONKey.long:
            let s = try text()
            guard isInteger(s) else {
                throw ValueError.malformed("\(key) \"\(shown(s))\" is not an integer")
            }
            guard let n = Int64(shown(s)) else {
                throw ValueError.malformed("\(key) \"\(shown(s))\" is out of range")
            }
            return .number(.long(n))
        case JSONKey.double:
            let s = try text()
            switch shown(s) {
            case "NaN":
                return .number(.nan)
            case "Infinity":
                return .number(.double(.infinity))
            case "-Infinity":
                return .number(.double(-.infinity))
            default:
                break
            }
            guard isNumber(s), let d = Coerce.parseFloat(s) else {
                throw ValueError.malformed("\(key) \"\(shown(s))\" is not a number")
            }
            return .number(.double(d))
        case JSONKey.bigInt:
            let s = try text()
            guard isInteger(s) else {
                throw ValueError.malformed("\(key) \"\(shown(s))\" is not an integer")
            }
            if limits.maxDecimalExponent > 0 && s.count > limits.maxDecimalExponent {
                throw ValueError.limit("\(key) of \(s.count) digits exceeds limit \(limits.maxDecimalExponent)")
            }
            guard let n = BigInt(shown(s)) else {
                throw ValueError.malformed("\(key) \"\(shown(s))\" is not an integer")
            }
            return .number(.bigInt(n))
        case JSONKey.decimal:
            let s = try text()
            guard isNumber(s) else {
                throw ValueError.malformed("\(key) \"\(shown(s))\" is not a number")
            }
            return .number(.decimal(try decimalText(s, limits: limits)))
        case JSONKey.binary:
            return .string(StringValue(storage: .raw(try Base64.decodeJSON(try text(), limits: limits))))
        case JSONKey.timestamp:
            return .timestamp(try RFC3339.parse(try text()))
        case JSONKey.sparse:
            guard case .map(let m) = v else {
                throw ValueError.malformed("\(key) holds \(v.kind), want an object")
            }
            var items = [ListValue.Item]()
            items.reserveCapacity(m.slots.count)
            for slot in m.slots {
                let k = slot.key.bytes
                guard !k.isEmpty, k.count <= 10, k[0] != UInt8(ascii: "0") || k.count == 1,
                      k.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else {
                    throw ValueError.malformed("\(key) index \"\(shown(k))\" is not a non-negative integer")
                }
                let i = Int(shown(k))!
                if limits.maxCollectionLength > 0 && i > limits.maxCollectionLength {
                    throw ValueError.limit("\(key) index \"\(shown(k))\" out of range")
                }
                items.append(ListValue.Item(index: i, value: slot.value))
            }
            return .list(ListValue(storage: .sparse(ListValue.sorted(items))))
        case JSONKey.ext:
            guard case .map(let m) = v, m.slots.count == 2,
                  case .string(let s)? = m["base64"], case .text(let b64) = s.storage,
                  case .number(let n)? = m["type"] else {
                throw ValueError.malformed("\(key) wants an object with base64 and type")
            }
            guard let t = n.decimalValue, t.isInteger,
                  t.compare(BigDecimal(-128)) >= 0, t.compare(BigDecimal(127)) <= 0 else {
                throw ValueError.malformed("\(key) type \(n) is not an extension type")
            }
            let type = Int8(t.integerPart.truncatedInt64)
            let data = try Base64.decodeJSON(b64.bytes, limits: limits)
            return try Reader.extension(type: type, data: data, limits: limits)
        default:
            throw ValueError.malformed("unknown wrapper \(key)")
        }
    }
}
