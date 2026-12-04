// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The settings that are package variables in the Go implementation, kept
/// the same way: one setting for the whole process, on every thread. Set them
/// when the program starts.
///
/// | Go variable | Swift | Unless set |
/// |---|---|---|
/// | `LegacyBigNumbers` | `legacyBigNumbers` | `false` |
/// | `Base64Prefix` | `base64Prefix` | `base64,` |
/// | `UnknownPrefix` | `unknownPrefix` | `data:application/x-msgpack-ext;` |
/// | `DecimalExpDelim` | `decimalExpDelimiter` | `x` |
/// | `PrecisionLevel` | `precisionLevel` | `0.00001` |
/// | `FirstIndexKey` | `firstIndexKey` | `0` |
///
/// The two prefixes and the delimiter shape the human-readable text of values
/// (`description`, `jsonify()`) and what the typed getters read back from it;
/// they never change the canonical bytes or the lossless JSON.
public enum ValueSettings {

    struct State {
        var legacyBigNumbers = false
        var base64Prefix = "base64,"
        var unknownPrefix = "data:application/x-msgpack-ext;"
        var decimalExpDelimiter: UInt8 = UInt8(ascii: "x")
        var precisionLevel = 0.00001
        var firstIndexKey = 0
    }

    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var state = State()
    }

    private static let store = Store()

    static var current: State {
        store.lock.lock()
        defer { store.lock.unlock() }
        return store.state
    }

    private static func update(_ body: (inout State) -> Void) {
        store.lock.lock()
        defer { store.lock.unlock() }
        body(&store.state)
    }

    /// Decoders read the payloads of big integers and decimals in the layouts
    /// of Go versions before v1.5.0 (gob and shopspring's `MarshalBinary`);
    /// packing always writes the portable ones. For migrating stored data.
    public static var legacyBigNumbers: Bool {
        get { current.legacyBigNumbers }
        set { update { $0.legacyBigNumbers = newValue } }
    }

    /// What the text of binary starts with: `base64,` and the unpadded base64.
    public static var base64Prefix: String {
        get { current.base64Prefix }
        set { update { $0.base64Prefix = newValue } }
    }

    /// What the text of an unknown extension starts with, before the base64
    /// prefix.
    public static var unknownPrefix: String {
        get { current.unknownPrefix }
        set { update { $0.unknownPrefix = newValue } }
    }

    /// The character between the coefficient and the exponent in the
    /// hexadecimal text of a decimal (`0x01e2afx-03`). It must be ASCII.
    public static var decimalExpDelimiter: Character {
        get { Character(Unicode.Scalar(current.decimalExpDelimiter)) }
        set {
            guard let ascii = newValue.asciiValue else {
                preconditionFailure("the decimal exponent delimiter must be an ASCII character, got \(newValue)")
            }
            update { $0.decimalExpDelimiter = ascii }
        }
    }

    /// How close two numbers are when `Number.approxEquals` says they are.
    public static var precisionLevel: Double {
        get { current.precisionLevel }
        set { update { $0.precisionLevel = newValue } }
    }

    /// The index that appending to an empty sparse list puts a value at.
    public static var firstIndexKey: Int {
        get { current.firstIndexKey }
        set { update { $0.firstIndexKey = newValue } }
    }

    /// Puts every setting back as the library comes.
    public static func reset() {
        update { $0 = State() }
    }
}
