// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Seals values between two parties: authenticated public-key encryption with
/// a NaCl box (X25519, XSalsa20 and Poly1305), which is what the Go
/// implementation's `Seal` and `Unseal` do. Bytes sealed by any of the
/// implementations open in the others.
///
///     let alicePrivate = Sealer.newPrivateKey()
///     let alicePublic = try Sealer.publicKey(alicePrivate)
///     let bobPrivate = Sealer.newPrivateKey()
///     let bobPublic = try Sealer.publicKey(bobPrivate)
///
///     let sealed = try Value("secret message").seal(to: bobPublic, from: alicePrivate)
///     let opened = try Value.unseal(sealed, from: alicePublic, to: bobPrivate)
///
/// A sealer is the pair of a peer's public key and one's own private key with
/// the key agreement between them already done, which is most of the work of
/// sealing: keep one per peer rather than calling `Value.seal(to:from:)` for
/// every message. Both parties arrive at the same sealer, so each opens what
/// the other sealed.
///
///     let toBob = try Sealer(publicKey: bobPublic, privateKey: alicePrivate)
///     let sealed = toBob.seal(message)                                                   // Alice
///     let opened = try Sealer(publicKey: alicePublic, privateKey: bobPrivate).unseal(sealed) // Bob
///
/// Sealed bytes are a random nonce of 24 bytes, a tag of 16 bytes and the
/// encrypted canonical bytes of the value, `overhead` bytes more than what
/// they seal; the length of the value is not hidden. Opening proves that the
/// bytes were sealed with one of the two private keys and not altered since.
/// That is not a signature: either party can seal anything the other could
/// have, so sealed bytes convince nobody else.
///
/// Keys are 32 bytes. A private key is any 32 random bytes, and the public key
/// is derived from it; keep the private key and give the public key out.
///
/// Any 32 bytes are taken as a public key, as NaCl and the Go implementation
/// take them. A few of them are nobody's key: with 32 zero bytes, for one, the
/// two sides agree on the same key whatever the private key is, so what is
/// sealed to it anyone can open. No key derived from a private key is one of
/// these, and a sealer does not look for them. What protects a message is
/// knowing whose public key it is sealed to, as with any public key.
public struct Sealer: Sendable {

    /// The length of a public key and of a private key, in bytes.
    public static let keyLength = 32

    /// How many bytes longer sealed bytes are than what they seal.
    public static let overhead = 40

    static let nonceLength = 24

    /// The key the two parties share. It never leaves the sealer.
    private let key: [UInt8]

    /// A new private key: 32 bytes from the system's secure random source.
    public static func newPrivateKey() -> [UInt8] {
        random(keyLength)
    }

    private static func random(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        var out = [UInt8](repeating: 0, count: n)
        var i = 0
        while i < n {
            var r = g.next()
            for _ in 0..<Swift.min(8, n - i) {
                out[i] = UInt8(truncatingIfNeeded: r)
                r >>= 8
                i += 1
            }
        }
        return out
    }

    /// The public key of a private key.
    ///
    /// - Throws: `ValueError` with code `.argument` when the key is not 32 bytes.
    public static func publicKey<C: Collection>(_ privateKey: C) throws -> [UInt8] where C.Element == UInt8 {
        X25519.scalarBase(try check(privateKey, "private key"))
    }

    /// The sealer between a peer's public key and one's own private key.
    ///
    /// - Throws: `ValueError` with code `.argument` when a key is not 32 bytes.
    public init<P: Collection, Q: Collection>(publicKey: P, privateKey: Q) throws
        where P.Element == UInt8, Q.Element == UInt8 {
        let pub = try Sealer.check(publicKey, "public key")
        let priv = try Sealer.check(privateKey, "private key")
        var shared = X25519.scalarMult(priv, pub).out
        key = Salsa20.hsalsa20(key: shared, input: [UInt8](repeating: 0, count: 16))
        for i in shared.indices {
            shared[i] = 0
        }
    }

    /// The sealer of a key the two parties already share, which is what a box
    /// is once the keys have agreed.
    init<C: Collection>(sharedKey: C) throws where C.Element == UInt8 {
        key = try Sealer.check(sharedKey, "shared key")
    }

    private static func check<C: Collection>(_ key: C, _ what: String) throws -> [UInt8] where C.Element == UInt8 {
        let k = Array(key)
        guard k.count == keyLength else {
            throw ValueError(.argument, "\(what) must be \(keyLength) bytes, got \(k.count)")
        }
        return k
    }

    /// Seals the canonical bytes of a value under a new random nonce.
    public func seal(_ value: Value) -> [UInt8] {
        box(nonce: Sealer.random(Sealer.nonceLength), value.pack())
    }

    /// Opens sealed bytes and reads the value in them, within the limits.
    ///
    /// - Throws: `ValueError` with code `.unseal` when the bytes were not
    ///   sealed between these two keys or were altered, and the error of
    ///   `Value.unpack` when what they hold is not a value.
    public func unseal<C: Collection>(_ sealed: C, limits: Limits = .default) throws -> Value where C.Element == UInt8 {
        try Value.unpack(try unsealBytes(sealed), limits: limits)
    }

    /// Seals bytes that are not the bytes of a value, such as a struct packed
    /// by `StructCodec`, in the same form.
    public func sealBytes<C: Collection>(_ plain: C) -> [UInt8] where C.Element == UInt8 {
        box(nonce: Sealer.random(Sealer.nonceLength), Array(plain))
    }

    /// Opens sealed bytes and gives what they hold.
    ///
    /// - Throws: `ValueError` with code `.unseal` when the bytes were not
    ///   sealed between these two keys or were altered.
    public func unsealBytes<C: Collection>(_ sealed: C) throws -> [UInt8] where C.Element == UInt8 {
        let sealed = Array(sealed)
        guard sealed.count >= Sealer.overhead else {
            throw Sealer.failed
        }
        let count = sealed.count - Sealer.overhead
        var sub = Salsa20.keyWords(Salsa20.hsalsa20(key: key, input: sealed[0..<16]))
        var first = Salsa20.block(key: sub, nonce: sealed[16..<24], counter: 0)
        defer {
            for i in sub.indices {
                sub[i] = 0
            }
            for i in first.indices {
                first[i] = 0
            }
        }
        let ok = sealed.withUnsafeBufferPointer { s in
            Poly1305.verify(tag: s, at: Sealer.nonceLength, s, from: Sealer.overhead, count: count, key: first[0..<32])
        }
        guard ok else {
            throw Sealer.failed
        }
        var out = [UInt8](repeating: 0, count: count)
        let head = Swift.min(count, 32)
        for i in 0..<head {
            out[i] = sealed[Sealer.overhead + i] ^ first[32 + i]
        }
        sealed.withUnsafeBufferPointer { s in
            Salsa20.xor(&out, at: head, s, from: Sealer.overhead + head, count: count - head,
                        key: sub, nonce: sealed[16..<24], counter: 1)
        }
        return out
    }

    private static let failed = ValueError(.unseal, "unseal error")

    /// The box of a message under a nonce: the nonce, the tag and the
    /// encrypted bytes. A nonce must never seal two messages.
    ///
    /// The key of the message is derived from the shared key and the first 16
    /// bytes of the nonce; its stream, under the last 8, gives the one-time
    /// key of the tag in its first 32 bytes and encrypts with the rest.
    func box(nonce: [UInt8], _ m: [UInt8]) -> [UInt8] {
        precondition(nonce.count == Sealer.nonceLength)
        let count = m.count
        var out = [UInt8](repeating: 0, count: Sealer.overhead + count)
        out.replaceSubrange(0..<Sealer.nonceLength, with: nonce)
        var sub = Salsa20.keyWords(Salsa20.hsalsa20(key: key, input: nonce[0..<16]))
        var first = Salsa20.block(key: sub, nonce: nonce[16..<24], counter: 0)
        let head = Swift.min(count, 32)
        for i in 0..<head {
            out[Sealer.overhead + i] = m[i] ^ first[32 + i]
        }
        m.withUnsafeBufferPointer { p in
            Salsa20.xor(&out, at: Sealer.overhead + head, p, from: head, count: count - head,
                        key: sub, nonce: nonce[16..<24], counter: 1)
        }
        let tag = out.withUnsafeBufferPointer { o in
            Poly1305.mac(o, from: Sealer.overhead, count: count, key: first[0..<32])
        }
        out.replaceSubrange(Sealer.nonceLength..<Sealer.overhead, with: tag)
        for i in sub.indices {
            sub[i] = 0
        }
        for i in first.indices {
            first[i] = 0
        }
        return out
    }
}

extension Value {

    /// Seals the value for a recipient: its canonical bytes, encrypted so that
    /// only the holder of the recipient's private key reads them, and
    /// authenticated as coming from the holder of the sender's. It is the Go
    /// implementation's `Seal`; see `Sealer`, which also makes the keys, and
    /// which does the work the two keys share once when there are several
    /// messages to seal.
    ///
    /// - Throws: `ValueError` with code `.argument` when a key is not 32 bytes.
    public func seal<P: Collection, Q: Collection>(to recipientPublicKey: P, from senderPrivateKey: Q) throws -> [UInt8]
        where P.Element == UInt8, Q.Element == UInt8 {
        try Sealer(publicKey: recipientPublicKey, privateKey: senderPrivateKey).seal(self)
    }

    /// Opens bytes sealed for the holder of the recipient's private key by the
    /// holder of the sender's, and reads the value in them. Go's `Unseal`.
    ///
    /// - Throws: `ValueError` with code `.unseal` when the bytes were not
    ///   sealed between these two keys or were altered since, and the error of
    ///   `unpack` when what they hold is not a value.
    public static func unseal<C: Collection, P: Collection, Q: Collection>(
        _ sealed: C, from senderPublicKey: P, to recipientPrivateKey: Q, limits: Limits = .default
    ) throws -> Value where C.Element == UInt8, P.Element == UInt8, Q.Element == UInt8 {
        try Sealer(publicKey: senderPublicKey, privateKey: recipientPrivateKey).unseal(sealed, limits: limits)
    }

    /// The SHA-256 digest of the canonical bytes. Equal values hash
    /// identically, in every process and in every implementation.
    public func sha256() -> [UInt8] {
        SHA256Digest.hash(pack())
    }

    /// The digest of the canonical bytes by any hash function, such as one of
    /// CryptoKit's: `value.digest { Array(SHA512.hash(data: $0)) }`. Go's
    /// `Hash`.
    public func digest<R>(_ hash: ([UInt8]) throws -> R) rethrows -> R {
        try hash(pack())
    }
}
