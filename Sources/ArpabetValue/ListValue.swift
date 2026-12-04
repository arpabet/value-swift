// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// A list: dense, a MessagePack array, or sparse, a map keyed by index.
///
/// A dense list holds its values at the indexes 0 to `count - 1`. A sparse
/// list holds values at the indexes they were put at, in ascending order, and
/// may hold several at one index (the format allows repeated keys); its
/// `count` is one more than its largest index. A dense and a sparse list are
/// never equal, whatever they hold: they encode differently.
///
/// A list is a value: changing one changes no other, and a list read from
/// bytes or shared between threads is never changed behind its holder's back.
public struct ListValue: Sendable, Hashable {

    /// A value of a list and its index.
    public struct Item: Sendable, Hashable {
        public var index: Int
        public var value: Value

        public init(index: Int, value: Value) {
            self.index = index
            self.value = value
        }
    }

    enum Storage: Sendable, Hashable {
        case dense([Value])
        /// Ascending by index; equal indexes keep the order they were given in.
        case sparse([Item])
    }

    var storage: Storage

    init(storage: Storage) {
        self.storage = storage
    }

    /// A dense list of the values.
    public init(_ values: [Value] = []) {
        storage = .dense(values)
    }

    /// A sparse list of the items, put in order of their indexes (items at one
    /// index keep their order).
    public init(sparse items: [Item]) {
        storage = .sparse(ListValue.sorted(items))
    }

    /// A sparse list of the values at their positions, nulls left out: Go's
    /// `SparseListOf`.
    public init(sparseValues values: [Value]) {
        var items = [Item]()
        for (i, v) in values.enumerated() where v != .null {
            items.append(Item(index: i, value: v))
        }
        storage = .sparse(items)
    }

    /// The empty dense list.
    public static let empty = ListValue()
    /// The empty sparse list.
    public static let emptySparse = ListValue(storage: .sparse([]))

    static func sorted(_ items: [Item]) -> [Item] {
        var ascending = true
        for i in items.indices.dropFirst() where items[i - 1].index > items[i].index {
            ascending = false
            break
        }
        if ascending {
            return items
        }
        // A stable sort: by index, then by position.
        return items.enumerated().sorted {
            $0.element.index != $1.element.index ? $0.element.index < $1.element.index : $0.offset < $1.offset
        }.map(\.element)
    }

    // MARK: - Reading

    /// Reports whether the list is keyed by index and encodes as a map.
    public var isSparse: Bool {
        if case .sparse = storage {
            return true
        }
        return false
    }

    /// The length of the list: for a sparse list, one more than its largest
    /// index. Go's `Len`.
    public var count: Int {
        switch storage {
        case .dense(let v):
            return v.count
        case .sparse(let items):
            guard let last = items.last else {
                return 0
            }
            return Swift.max(0, last.index + 1)
        }
    }

    /// The number of values the list holds, which is its length unless it is
    /// sparse.
    public var itemCount: Int {
        switch storage {
        case .dense(let v):
            return v.count
        case .sparse(let items):
            return items.count
        }
    }

    public var isEmpty: Bool {
        itemCount == 0
    }

    /// The values by index, of a sparse list with nulls where it has none
    /// (and the last value where it has several, as in Go). Go's `Values`.
    public var values: [Value] {
        switch storage {
        case .dense(let v):
            return v
        case .sparse(let items):
            var out = [Value](repeating: .null, count: count)
            for item in items where item.index >= 0 {
                out[item.index] = item.value
            }
            return out
        }
    }

    /// The values the list holds, each with its index, in the order they
    /// encode in. Go's `Items`.
    public var items: [Item] {
        switch storage {
        case .dense(let v):
            return v.enumerated().map { Item(index: $0.offset, value: $0.element) }
        case .sparse(let items):
            return items
        }
    }

    /// The first position of a sparse list whose index is not below `index`.
    private static func lowerBound(_ items: [Item], _ index: Int) -> Int {
        var lo = 0
        var hi = items.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if items[mid].index < index {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    /// The value at an index, or nil where the list has none (of a sparse
    /// list, the first of the values there). Setting puts the value there as
    /// `put(_:at:)` does; setting nil removes it as `remove(at:)` does.
    public subscript(index: Int) -> Value? {
        get {
            switch storage {
            case .dense(let v):
                return index >= 0 && index < v.count ? v[index] : nil
            case .sparse(let items):
                let i = ListValue.lowerBound(items, index)
                return i < items.count && items[i].index == index ? items[i].value : nil
            }
        }
        set {
            if let v = newValue {
                put(v, at: index)
            } else {
                remove(at: index)
            }
        }
    }

    /// The value at an index; the null value where there is none. Go's
    /// `GetAt`.
    public func value(at index: Int) -> Value {
        self[index] ?? .null
    }

    /// The boolean at an index; false where there is none or it is null. A
    /// value of another kind is read from its text. Go's `GetBoolAt`.
    public func bool(at index: Int) -> Bool {
        Coerce.toBool(self[index])
    }

    /// The number at an index; 0 where there is none or it is null. A value of
    /// another kind is read from its text. Go's `GetNumberAt`.
    public func number(at index: Int) -> Number {
        Coerce.toNumber(self[index])
    }

    /// The string at an index; the empty text where there is none or it is
    /// null. A value of another kind is its text. Go's `GetStringAt`.
    public func string(at index: Int) -> StringValue {
        Coerce.toString(self[index])
    }

    /// The list at an index; a map gives its values, and anything else the
    /// empty list. Go's `GetListAt`.
    public func list(at index: Int) -> ListValue {
        Coerce.toList(self[index])
    }

    /// The map at an index; a list gives its items keyed by the text of their
    /// index, and anything else the empty map. Go's `GetMapAt`.
    public func map(at index: Int) -> MapValue {
        Coerce.toMap(self[index])
    }

    /// Every value at the index: several only in a sparse list. A dense list
    /// has none where its value is null. Go's `Select`.
    public func select(_ index: Int) -> [Value] {
        switch storage {
        case .dense(let v):
            guard index >= 0 && index < v.count, v[index] != .null else {
                return []
            }
            return [v[index]]
        case .sparse(let items):
            var i = ListValue.lowerBound(items, index)
            var out = [Value]()
            while i < items.count && items[i].index == index {
                out.append(items[i].value)
                i += 1
            }
            return out
        }
    }

    /// The items as a map keyed by the decimal text of their index. Go's
    /// `Entries` in a map.
    public var indexMap: MapValue {
        MapValue(sortingSlots: items.map { MapValue.Slot(key: Text(String($0.index)), value: $0.value) })
    }

    // MARK: - Changing

    /// Adds the value after the last one: at the index after the largest of a
    /// sparse list, or at `ValueSettings.firstIndexKey` when it is empty. Go's
    /// `Append`.
    public mutating func append(_ value: Value) {
        switch storage {
        case .dense(var v):
            storage = .dense([])
            v.append(value)
            storage = .dense(v)
        case .sparse(var items):
            storage = .sparse([])
            let index = items.last.map { $0.index + 1 } ?? ValueSettings.firstIndexKey
            items.append(Item(index: index, value: value))
            storage = .sparse(items)
        }
    }

    /// Puts the value at the index: in place of the value there (the first
    /// one of a sparse list), or new. A dense list grows with nulls up to the
    /// index; a negative index changes nothing in it. Go's `PutAt`.
    public mutating func put(_ value: Value, at index: Int) {
        switch storage {
        case .dense(var v):
            guard index >= 0 else {
                return
            }
            storage = .dense([])
            if index < v.count {
                v[index] = value
            } else {
                v.reserveCapacity(index + 1)
                while v.count < index {
                    v.append(.null)
                }
                v.append(value)
            }
            storage = .dense(v)
        case .sparse(var items):
            storage = .sparse([])
            let i = ListValue.lowerBound(items, index)
            if i < items.count && items[i].index == index {
                items[i].value = value
            } else {
                items.insert(Item(index: index, value: value), at: i)
            }
            storage = .sparse(items)
        }
    }

    /// Inserts the value at the index: a dense list moves the values from
    /// there on up by one (past the end, it appends; a negative index changes
    /// nothing); a sparse list adds it before any it has there. Go's
    /// `InsertAt`.
    public mutating func insert(_ value: Value, at index: Int) {
        insertAll([value], at: index)
    }

    /// Inserts the values at the index, in their order. Go's `InsertAll`.
    public mutating func insertAll(_ values: [Value], at index: Int) {
        guard !values.isEmpty else {
            return
        }
        switch storage {
        case .dense(var v):
            guard index >= 0 else {
                return
            }
            storage = .dense([])
            v.insert(contentsOf: values, at: Swift.min(index, v.count))
            storage = .dense(v)
        case .sparse(var items):
            storage = .sparse([])
            let i = ListValue.lowerBound(items, index)
            items.insert(contentsOf: values.map { Item(index: index, value: $0) }, at: i)
            storage = .sparse(items)
        }
    }

    /// Removes the value at the index (the first one of a sparse list); a
    /// dense list closes the gap. Go's `RemoveAt`.
    public mutating func remove(at index: Int) {
        switch storage {
        case .dense(var v):
            guard index >= 0 && index < v.count else {
                return
            }
            storage = .dense([])
            v.remove(at: index)
            storage = .dense(v)
        case .sparse(var items):
            let i = ListValue.lowerBound(items, index)
            guard i < items.count && items[i].index == index else {
                return
            }
            storage = .sparse([])
            items.remove(at: i)
            storage = .sparse(items)
        }
    }

    /// Removes every value at the index. Go's `DeleteAll`.
    public mutating func removeAll(at index: Int) {
        switch storage {
        case .dense:
            remove(at: index)
        case .sparse(var items):
            let i = ListValue.lowerBound(items, index)
            var j = i
            while j < items.count && items[j].index == index {
                j += 1
            }
            guard j > i else {
                return
            }
            storage = .sparse([])
            items.removeSubrange(i..<j)
            storage = .sparse(items)
        }
    }

    /// Replaces the value at the index (the first one of a sparse list) by
    /// what the function makes of it; nothing where the list has no value.
    /// Go's `UpdateAt`.
    @discardableResult
    public mutating func update(at index: Int, _ body: (Value) throws -> Value) rethrows -> Bool {
        guard let old = self[index] else {
            return false
        }
        put(try body(old), at: index)
        return true
    }

    // MARK: - Making new lists

    /// The list with the value appended.
    public func appending(_ value: Value) -> ListValue {
        var l = self
        l.append(value)
        return l
    }

    /// The list with the value put at the index.
    public func putting(_ value: Value, at index: Int) -> ListValue {
        var l = self
        l.put(value, at: index)
        return l
    }

    /// The list with the value inserted at the index.
    public func inserting(_ value: Value, at index: Int) -> ListValue {
        var l = self
        l.insert(value, at: index)
        return l
    }

    /// The list without the value at the index.
    public func removing(at index: Int) -> ListValue {
        var l = self
        l.remove(at: index)
        return l
    }
}

extension ListValue: Sequence {
    /// Iterates over `values`.
    public func makeIterator() -> IndexingIterator<[Value]> {
        values.makeIterator()
    }
}

extension ListValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: Value...) {
        self.init(elements)
    }
}

extension ListValue: CustomStringConvertible {
    /// `jsonify()`: Go's `String()` of a list.
    public var description: String {
        Value.list(self).jsonify()
    }
}
