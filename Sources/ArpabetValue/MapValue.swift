// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// A map of text keys, kept in the order of the keys' UTF-8 bytes, which is
/// the order they encode in.
///
/// The format allows a key more than once, and so does a map: entries under
/// one key keep the order they were given in. `subscript`, `put` and `remove`
/// act on the first entry under a key; `select`, `insertAll` and `removeAll`
/// on all of them.
///
/// A map is a value: changing one changes no other.
public struct MapValue: Sendable, Hashable {

    /// A key and its value.
    public struct Entry: Sendable, Hashable {
        let text: Text
        public let value: Value

        public init(key: String, value: Value) {
            self.text = Text(key)
            self.value = value
        }

        init(text: Text, value: Value) {
            self.text = text
            self.value = value
        }

        /// The key; a byte of a foreign key that is not UTF-8 reads as U+FFFD.
        public var key: String {
            text.string
        }

        /// The UTF-8 bytes of the key, as they came.
        public var keyBytes: [UInt8] {
            text.bytes
        }
    }

    struct Slot: Sendable, Hashable {
        var key: Text
        var value: Value
    }

    /// Ascending by key; equal keys keep the order they were given in.
    var slots: [Slot]

    init(slots: [Slot]) {
        self.slots = slots
    }

    /// The map of the slots, put in order of their keys.
    init(sortingSlots slots: [Slot]) {
        self.slots = MapValue.sorted(slots)
    }

    /// The empty map.
    public init() {
        slots = []
    }

    /// A map of the dictionary's entries.
    public init(_ dictionary: [String: Value]) {
        self.init(sortingSlots: dictionary.map { Slot(key: Text($0.key), value: $0.value) })
    }

    /// A map of the entries, put in order of their keys; entries under one key
    /// keep their order.
    public init<S: Sequence>(entries: S) where S.Element == (String, Value) {
        self.init(sortingSlots: entries.map { Slot(key: Text($0.0), value: $0.1) })
    }

    /// The empty map.
    public static let empty = MapValue()

    static func sorted(_ slots: [Slot]) -> [Slot] {
        var ascending = true
        for i in slots.indices.dropFirst() where Text.compare(slots[i - 1].key, slots[i].key) > 0 {
            ascending = false
            break
        }
        if ascending {
            return slots
        }
        // A stable sort: by the bytes of the key, then by position.
        return slots.enumerated().sorted {
            let c = Text.compare($0.element.key, $1.element.key)
            return c != 0 ? c < 0 : $0.offset < $1.offset
        }.map(\.element)
    }

    /// The first position whose key is not below the key.
    func lowerBound(_ key: Text) -> Int {
        var lo = 0
        var hi = slots.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if Text.compare(slots[mid].key, key) < 0 {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// The position of the first entry under the key.
    func position(of key: Text) -> Int? {
        let i = lowerBound(key)
        return i < slots.count && slots[i].key == key ? i : nil
    }

    // MARK: - Reading

    /// The keys in their order, one per entry.
    public var keys: [String] {
        slots.map { $0.key.string }
    }

    /// The values in the order of their keys.
    public var values: [Value] {
        slots.map(\.value)
    }

    /// The entries in the order of their keys, which is the order they encode
    /// in.
    public var entries: [Entry] {
        slots.map { Entry(text: $0.key, value: $0.value) }
    }

    /// The entries as a dictionary; where the map has several entries under a
    /// key, the last one. Go's `HashMap`.
    public var dictionary: [String: Value] {
        var out = [String: Value](minimumCapacity: slots.count)
        for slot in slots {
            out[slot.key.string] = slot.value
        }
        return out
    }

    /// Reports whether the map has an entry under the key, whatever its value.
    public func contains(key: String) -> Bool {
        position(of: Text(key)) != nil
    }

    /// The value of the first entry under the key, or nil when the map has
    /// none. Setting puts the value as `put(_:forKey:)` does; setting nil
    /// removes the entry as `remove(forKey:)` does.
    public subscript(key: String) -> Value? {
        get {
            position(of: Text(key)).map { slots[$0].value }
        }
        set {
            if let v = newValue {
                put(v, forKey: key)
            } else {
                remove(forKey: key)
            }
        }
    }

    /// The value under the key; the null value when there is none. Go's `Get`.
    public func value(forKey key: String) -> Value {
        self[key] ?? .null
    }

    /// The boolean under a key; false when there is none or it is null. A
    /// value of another kind is read from its text. Go's `GetBool`.
    public func bool(forKey key: String) -> Bool {
        Coerce.toBool(self[key])
    }

    /// The number under a key; 0 when there is none or it is null. A value of
    /// another kind is read from its text. Go's `GetNumber`.
    public func number(forKey key: String) -> Number {
        Coerce.toNumber(self[key])
    }

    /// The string under a key; the empty text when there is none or it is
    /// null. A value of another kind is its text. Go's `GetString`.
    public func string(forKey key: String) -> StringValue {
        Coerce.toString(self[key])
    }

    /// The list under a key; a map gives its values, and anything else the
    /// empty list. Go's `GetList`.
    public func list(forKey key: String) -> ListValue {
        Coerce.toList(self[key])
    }

    /// The map under a key; a list gives its items keyed by the text of their
    /// index, and anything else the empty map. Go's `GetMap`.
    public func map(forKey key: String) -> MapValue {
        Coerce.toMap(self[key])
    }

    /// Every value under the key. Go's `Select`.
    public func select(_ key: String) -> [Value] {
        let k = Text(key)
        var i = lowerBound(k)
        var out = [Value]()
        while i < slots.count && slots[i].key == k {
            out.append(slots[i].value)
            i += 1
        }
        return out
    }

    // MARK: - Changing

    /// Puts the value under the key: in place of the first entry there, or
    /// new. Go's `Put`.
    public mutating func put(_ value: Value, forKey key: String) {
        put(value, forKey: Text(key))
    }

    mutating func put(_ value: Value, forKey key: Text) {
        let i = lowerBound(key)
        if i < slots.count && slots[i].key == key {
            slots[i].value = value
        } else {
            slots.insert(Slot(key: key, value: value), at: i)
        }
    }

    /// Adds an entry under the key, before any the map has there. Go's
    /// `Insert`.
    public mutating func insert(_ value: Value, forKey key: String) {
        insertAll([value], forKey: key)
    }

    /// Adds an entry under the key for each of the values, in their order,
    /// before any the map has there. Go's `InsertAll`.
    public mutating func insertAll(_ values: [Value], forKey key: String) {
        guard !values.isEmpty else {
            return
        }
        let k = Text(key)
        slots.insert(contentsOf: values.map { Slot(key: k, value: $0) }, at: lowerBound(k))
    }

    /// Removes the first entry under the key. Go's `Remove`.
    public mutating func remove(forKey key: String) {
        if let i = position(of: Text(key)) {
            slots.remove(at: i)
        }
    }

    /// Removes every entry under the key. Go's `DeleteAll`.
    public mutating func removeAll(forKey key: String) {
        let k = Text(key)
        let i = lowerBound(k)
        var j = i
        while j < slots.count && slots[j].key == k {
            j += 1
        }
        if j > i {
            slots.removeSubrange(i..<j)
        }
    }

    /// Replaces the value of the first entry under the key by what the
    /// function makes of it; nothing where the map has no such key. Go's
    /// `Update`.
    @discardableResult
    public mutating func update(forKey key: String, _ body: (Value) throws -> Value) rethrows -> Bool {
        guard let i = position(of: Text(key)) else {
            return false
        }
        slots[i].value = try body(slots[i].value)
        return true
    }

    // MARK: - Making new maps

    /// The map with the value put under the key.
    public func putting(_ value: Value, forKey key: String) -> MapValue {
        var m = self
        m.put(value, forKey: key)
        return m
    }

    /// The map without the first entry under the key.
    public func removing(forKey key: String) -> MapValue {
        var m = self
        m.remove(forKey: key)
        return m
    }
}

extension MapValue: RandomAccessCollection {
    public var startIndex: Int {
        0
    }

    public var endIndex: Int {
        slots.count
    }

    public subscript(position: Int) -> Entry {
        Entry(text: slots[position].key, value: slots[position].value)
    }
}

extension MapValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, Value)...) {
        self.init(entries: elements)
    }
}

extension MapValue: CustomStringConvertible {
    /// `jsonify()`: Go's `String()` of a map.
    public var description: String {
        Value.map(self).jsonify()
    }
}
