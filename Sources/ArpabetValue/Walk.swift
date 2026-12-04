// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// The elements of a list or a map that a walk over a value has yet to visit.
///
/// The walks over a value (packing it, comparing, hashing, writing its text)
/// keep the lists and maps that are open on a stack of their own rather than
/// on the thread's, as decoding does, so that how deep a value may nest is a
/// matter of the limits and not of the stack the caller happens to run on: a
/// value as deep as the default limit allows is packed, compared and printed
/// on a secondary thread's 512 KiB stack, in a debug build too.
struct Children {
    enum Kind: UInt8 {
        case dense, sparse, map
    }

    let kind: Kind
    let dense: [Value]
    let items: [ListValue.Item]
    let slots: [MapValue.Slot]
    let count: Int
    /// The element to visit next.
    var next = 0

    /// The elements of a list or a map, nil for any other kind.
    @inline(__always)
    init?(_ v: Value) {
        switch v {
        case .list(let l):
            switch l.storage {
            case .dense(let values):
                kind = .dense
                dense = values
                items = []
                count = values.count
            case .sparse(let list):
                kind = .sparse
                dense = []
                items = list
                count = list.count
            }
            slots = []
        case .map(let m):
            kind = .map
            dense = []
            items = []
            slots = m.slots
            count = m.slots.count
        default:
            return nil
        }
    }

    /// Whether the indexes of a sparse list or the keys of a map are the
    /// other's, in order.
    func sameKeys(_ other: Children) -> Bool {
        switch kind {
        case .dense:
            return true
        case .sparse:
            for i in 0..<count where items[i].index != other.items[i].index {
                return false
            }
            return true
        case .map:
            for i in 0..<count where slots[i].key != other.slots[i].key {
                return false
            }
            return true
        }
    }
}

extension Array where Element == Children {
    /// The index of the next element of the innermost list or map that has
    /// one, dropping the ones done, and the position of that list or map on
    /// the stack; nil when the walk is over.
    @inline(__always)
    mutating func advance() -> (top: Int, index: Int)? {
        // Through the stored properties: a copy of an element would retain
        // its arrays.
        while !isEmpty && self[count - 1].next == self[count - 1].count {
            removeLast()
        }
        guard !isEmpty else {
            return nil
        }
        let top = count - 1
        let i = self[top].next
        self[top].next = i + 1
        return (top, i)
    }
}

extension Value {

    /// Two values are equal when they are of the same kind and have the same
    /// canonical bytes: a dense and a sparse list are never equal, nor are a
    /// long and a double of the same number.
    public static func == (a: Value, b: Value) -> Bool {
        var open = [(Children, Children)]()
        var x = a
        var y = b
        while true {
            switch (x, y) {
            case (.null, .null):
                break
            case (.bool(let p), .bool(let q)):
                guard p == q else {
                    return false
                }
            case (.number(let p), .number(let q)):
                guard p == q else {
                    return false
                }
            case (.string(let p), .string(let q)):
                guard p == q else {
                    return false
                }
            case (.timestamp(let p), .timestamp(let q)):
                guard p == q else {
                    return false
                }
            case (.unknown(let p), .unknown(let q)):
                guard p == q else {
                    return false
                }
            case (.list, .list), (.map, .map):
                let p = Children(x)!
                let q = Children(y)!
                guard p.kind == q.kind, p.count == q.count, p.sameKeys(q) else {
                    return false
                }
                if p.count > 0 {
                    open.append((p, q))
                }
            default:
                return false
            }
            while !open.isEmpty && open[open.count - 1].0.next == open[open.count - 1].0.count {
                open.removeLast()
            }
            guard !open.isEmpty else {
                return true
            }
            let top = open.count - 1
            let i = open[top].0.next
            open[top].0.next = i + 1
            switch open[top].0.kind {
            case .dense:
                x = open[top].0.dense[i]
                y = open[top].1.dense[i]
            case .sparse:
                x = open[top].0.items[i].value
                y = open[top].1.items[i].value
            case .map:
                x = open[top].0.slots[i].value
                y = open[top].1.slots[i].value
            }
        }
    }

    public func hash(into hasher: inout Hasher) {
        var open = [Children]()
        var v = self
        while true {
            switch v {
            case .null:
                hasher.combine(0 as UInt8)
            case .bool(let b):
                hasher.combine(1 as UInt8)
                hasher.combine(b)
            case .number(let n):
                hasher.combine(2 as UInt8)
                hasher.combine(n)
            case .string(let s):
                hasher.combine(3 as UInt8)
                hasher.combine(s)
            case .timestamp(let t):
                hasher.combine(4 as UInt8)
                hasher.combine(t)
            case .unknown(let x):
                hasher.combine(5 as UInt8)
                hasher.combine(x)
            case .list, .map:
                let c = Children(v)!
                hasher.combine(6 + c.kind.rawValue)
                hasher.combine(c.count)
                if c.count > 0 {
                    open.append(c)
                }
            }
            guard let (top, i) = open.advance() else {
                return
            }
            switch open[top].kind {
            case .dense:
                v = open[top].dense[i]
            case .sparse:
                hasher.combine(open[top].items[i].index)
                v = open[top].items[i].value
            case .map:
                hasher.combine(open[top].slots[i].key)
                v = open[top].slots[i].value
            }
        }
    }
}
