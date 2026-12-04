// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// What the library throws: bytes or text that are not a value, a decoding
/// limit exceeded, a number that does not convert without loss, an object the
/// codec cannot map, sealed bytes that do not open.
public struct ValueError: Error, Sendable, Equatable, CustomStringConvertible {

    /// What went wrong, for a program to tell the cases apart.
    public enum Code: String, Sendable, Equatable {
        /// The input ended inside a value: more bytes may complete it.
        case unexpectedEnd
        /// A decoding limit was exceeded.
        case limit
        /// The bytes or the text are not a value.
        case malformed
        /// A number does not convert without loss.
        case conversion
        /// The codec cannot map an object to a value or back.
        case codec
        /// Sealed bytes were not sealed between the two keys, or were altered.
        case unseal
        /// A key or another argument is not valid.
        case argument
    }

    public let code: Code
    public let message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var description: String {
        "value: " + message
    }

    static func malformed(_ message: String) -> ValueError {
        ValueError(.malformed, message)
    }

    static func limit(_ message: String) -> ValueError {
        ValueError(.limit, message)
    }

    static func conversion(_ message: String) -> ValueError {
        ValueError(.conversion, message)
    }

    static func codec(_ message: String) -> ValueError {
        ValueError(.codec, message)
    }

    static let unexpectedEnd = ValueError(.unexpectedEnd, "unexpected end of input")
}
