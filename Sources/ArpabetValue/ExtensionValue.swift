// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

/// A MessagePack extension this library does not interpret: its type and its
/// payload, passed through byte for byte. The extensions it does interpret
/// (big integers, decimals, timestamps) are numbers and timestamps instead.
public struct ExtensionValue: Sendable, Hashable {

    /// The extension type of big integers.
    public static let bigIntType: Int8 = 1
    /// The extension type of decimals.
    public static let decimalType: Int8 = 2
    /// The extension type of timestamps.
    public static let timestampType: Int8 = -1

    /// The extension type: -128 to 127.
    public let type: Int8
    /// The payload.
    public let data: [UInt8]

    public init<C: Collection>(type: Int8, data: C) where C.Element == UInt8 {
        self.type = type
        self.data = Array(data)
    }

    /// The type byte followed by the payload: Go's `Native`, the bytes of its
    /// unknown value.
    public var native: [UInt8] {
        [UInt8(bitPattern: type)] + data
    }
}

extension ExtensionValue: CustomStringConvertible {
    /// `data:application/x-msgpack-ext;base64,` and the unpadded base64 of the
    /// type byte and the payload (or what `ValueSettings` sets). Go's
    /// `String()` of an unknown value.
    public var description: String {
        let settings = ValueSettings.current
        return settings.unknownPrefix + settings.base64Prefix + Base64.encodeRawStd(native)
    }
}
