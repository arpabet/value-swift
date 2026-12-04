// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A string: UTF-8 text (MessagePack's `str`) or raw binary (`bin`). The two
/// are distinct in the canonical form and never equal, even over the same
/// bytes.
///
/// Text keeps its bytes exactly, also when they are not valid UTF-8 (as
/// foreign bytes may be): it packs back to the bytes it was read from.
public struct StringValue: Sendable, Hashable {

    /// Text or binary: Go's `StringType`.
    public enum StringType: String, Sendable, Hashable, CustomStringConvertible {
        /// UTF-8 text.
        case utf8
        /// Raw binary.
        case raw

        public var description: String {
            rawValue
        }
    }

    enum Storage: Sendable, Hashable {
        case text(Text)
        case raw([UInt8])
    }

    let storage: Storage

    init(storage: Storage) {
        self.storage = storage
    }

    init(text: Text) {
        storage = .text(text)
    }

    /// Text.
    public init(_ text: String) {
        storage = .text(Text(text))
    }

    /// Text of its UTF-8 bytes, kept as they are even when they are not
    /// valid UTF-8.
    public init<C: Collection>(utf8 bytes: C) where C.Element == UInt8 {
        storage = .text(Text(bytes: bytes))
    }

    /// Binary.
    public init<C: Collection>(raw bytes: C) where C.Element == UInt8 {
        storage = .raw(Array(bytes))
    }

    /// Binary.
    public init(raw data: Data) {
        storage = .raw([UInt8](data))
    }

    /// The empty text.
    public static let empty = StringValue("")

    /// Text or binary.
    public var type: StringType {
        if case .raw = storage {
            return .raw
        }
        return .utf8
    }

    /// The length in bytes: of the UTF-8 for text. Go's `Len`.
    public var count: Int {
        switch storage {
        case .text(let t):
            return t.utf8Count
        case .raw(let b):
            return b.count
        }
    }

    public var isEmpty: Bool {
        count == 0
    }

    /// The string as text: the text itself, or the bytes of a binary read as
    /// UTF-8. A byte that is not UTF-8 reads as U+FFFD. Go's `Utf8`.
    public var utf8: String {
        switch storage {
        case .text(let t):
            return t.string
        case .raw(let b):
            return String(decoding: b, as: UTF8.self)
        }
    }

    /// The bytes: the UTF-8 of text, as it came. Go's `Raw`.
    public var bytes: [UInt8] {
        switch storage {
        case .text(let t):
            return t.bytes
        case .raw(let b):
            return b
        }
    }

    /// The bytes as `Data`.
    public var data: Data {
        Data(bytes)
    }

    /// Reports whether the text is valid UTF-8; binary is not text.
    public var isValidUTF8: Bool {
        if case .text(let t) = storage {
            return t.isValid
        }
        return false
    }

    var text: Text {
        switch storage {
        case .text(let t):
            return t
        case .raw(let b):
            return Text(bytes: b)
        }
    }

    /// Reads a string as the typed getters do for a value that is not one:
    /// text that starts with `base64,` (or what `ValueSettings.base64Prefix`
    /// sets) followed by unpadded base64 is the binary it prints as, and any
    /// other text is itself. Go's `ParseString`.
    public static func parse(_ text: String) -> StringValue {
        parse(Text(text))
    }

    static func parse(_ text: Text) -> StringValue {
        let prefix = ValueSettings.base64Prefix
        let bytes = text.bytes
        let p = Array(prefix.utf8)
        if bytes.count >= p.count && bytes[0..<p.count].elementsEqual(p) {
            if let raw = try? Base64.decode(Array(bytes[p.count...]), padded: false) {
                return StringValue(storage: .raw(raw))
            }
        }
        return StringValue(text: text)
    }
}

extension StringValue: CustomStringConvertible {
    /// Text as it is; binary as `base64,` and its unpadded base64. Go's
    /// `String()`.
    public var description: String {
        switch storage {
        case .text(let t):
            return t.string
        case .raw(let b):
            return ValueSettings.base64Prefix + Base64.encodeRawStd(b)
        }
    }

    /// The text of `description` with its bytes: for text, the bytes as they
    /// came, valid or not.
    var descriptionText: Text {
        switch storage {
        case .text(let t):
            return t
        case .raw:
            return Text(description)
        }
    }
}

extension StringValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}
