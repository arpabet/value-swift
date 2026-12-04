// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// Bounds that guard decoding against hostile or corrupt input: generous for
/// normal use and finite, so that a small crafted message cannot exhaust
/// memory or the stack. The defaults are those of the Go implementation; a
/// limit of 0 disables its check.
///
/// ```swift
/// let tight = Limits(maxDepth: 32, maxByteLength: 1 << 20)
/// let value = try Value.unpack(bytes, limits: tight)
/// ```
///
/// Decoding, packing, comparing, hashing and printing a value keep their
/// place in it on a stack of their own, so how deep a value may be is a
/// matter of these limits and not of the thread's stack. Releasing a value is
/// Swift's own work and recursive: a value of several thousand levels cannot
/// be released on a secondary thread's 512 KiB stack, while one of the
/// default depth can. Raise `maxDepth` only for trusted input.
public struct Limits: Sendable, Hashable {

    /// The nesting depth of a decoded value. Go's `MaxParseDepth`.
    public var maxDepth: Int
    /// The number of elements of one decoded list or map, and the largest
    /// index a decoded sparse list may have. Go's `MaxParseCollectionLen`.
    public var maxCollectionLength: Int
    /// The length of one decoded string, binary or extension. Go's
    /// `MaxParseByteLen`.
    public var maxByteLength: Int
    /// The absolute base-10 exponent of a decoded decimal, and the number of
    /// characters of a number in JSON: a huge exponent is cheap to encode and
    /// makes later arithmetic materialize an enormous integer. Go's
    /// `MaxDecimalExponent`.
    public var maxDecimalExponent: Int

    /// Depth 1000, 16,777,216 elements, 1 GiB, decimal exponent 1,048,576.
    public static let `default` = Limits()

    /// No limit at all, for trusted input only.
    public static let none = Limits(maxDepth: 0, maxCollectionLength: 0, maxByteLength: 0, maxDecimalExponent: 0)

    public init(maxDepth: Int = 1000, maxCollectionLength: Int = 1 << 24,
                maxByteLength: Int = 1 << 30, maxDecimalExponent: Int = 1 << 20) {
        self.maxDepth = max(0, maxDepth)
        self.maxCollectionLength = max(0, maxCollectionLength)
        self.maxByteLength = max(0, maxByteLength)
        self.maxDecimalExponent = max(0, maxDecimalExponent)
    }

    func checkDepth(_ depth: Int) throws {
        if maxDepth > 0 && depth > maxDepth {
            throw ValueError.limit("max depth \(maxDepth) exceeded")
        }
    }

    func checkCollectionLength(_ count: UInt64) throws -> Int {
        if maxCollectionLength > 0 && count > UInt64(maxCollectionLength) {
            throw ValueError.limit("collection length \(count) exceeds limit \(maxCollectionLength)")
        }
        guard count <= UInt64(Int.max / 16) else {
            throw ValueError.limit("collection length \(count) is too large")
        }
        return Int(count)
    }

    func checkByteLength(_ count: UInt64) throws -> Int {
        if maxByteLength > 0 && count > UInt64(maxByteLength) {
            throw ValueError.limit("byte length \(count) exceeds limit \(maxByteLength)")
        }
        guard count <= UInt64(Int.max / 2) else {
            throw ValueError.limit("byte length \(count) is too large")
        }
        return Int(count)
    }

    func checkDecimalExponent(_ exponent: Int64) throws {
        if maxDecimalExponent > 0 && (exponent > Int64(maxDecimalExponent) || exponent < -Int64(maxDecimalExponent)) {
            throw ValueError.limit("decimal exponent \(exponent) exceeds limit \(maxDecimalExponent)")
        }
    }

    /// Reports whether a decoded integer map key is the index of a sparse list.
    func isListIndex(_ key: Int64) -> Bool {
        guard key >= 0 else { return false }
        if maxCollectionLength > 0 {
            return key <= Int64(maxCollectionLength)
        }
        return key <= Int64(Int.max)
    }
}
