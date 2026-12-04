// Copyright (c) 2026 Karagatan LLC.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import ArpabetValue

/// Sealing against seal.tsv: X25519, HSalsa20, Poly1305, secret and public
/// boxes, and values sealed and opened by Go's Seal and Unseal.
final class SealGoldenTests: XCTestCase {

    private static func bytes(_ field: String) -> [UInt8] {
        field == "=" ? [] : Golden.hex(field)
    }

    private static func hex(_ b: [UInt8]) -> String {
        b.isEmpty ? "=" : Hex.encode(b)
    }

    func testSeal() throws {
        let r = Golden.Report("seal.tsv")
        var kinds = Set<String>()
        for f in try Golden.load("seal.tsv") {
            r.lines += 1
            kinds.insert(f[0])
            let line = String(f.joined(separator: " ").prefix(160))
            let b = SealGoldenTests.bytes
            let hex = SealGoldenTests.hex
            do {
                switch f[0] {
                case "x25519":
                    let (out, ok) = X25519.scalarMult(b(f[1]), b(f[2]))
                    if f[3] == "zero" {
                        r.check(!ok && out == [UInt8](repeating: 0, count: 32), "x25519", line, "zero", hex(out))
                    } else {
                        r.check(ok, "x25519 is not zero", line, true, ok)
                        r.same("x25519", line, f[3], hex(out))
                    }
                case "hsalsa20":
                    r.same("hsalsa20", line, f[3], hex(Salsa20.hsalsa20(key: b(f[1]), input: b(f[2]))))
                case "poly1305":
                    let m = b(f[2])
                    let tag = m.withUnsafeBufferPointer { Poly1305.mac($0, from: 0, count: m.count, key: b(f[1])) }
                    r.same("poly1305", line, f[3], hex(tag))
                case "secretbox":
                    let sealer = try Sealer(sharedKey: b(f[1]))
                    let sealed = sealer.box(nonce: b(f[2]), b(f[3]))
                    r.same("secretbox", line, f[2] + f[4], Hex.encode(sealed))
                    r.same("secretbox opened", line, f[3], hex(try sealer.unsealBytes(b(f[2] + f[4]))))
                case "box":
                    let senderPrivate = b(f[1])
                    let senderPublic = b(f[2])
                    let recipientPrivate = b(f[3])
                    let recipientPublic = b(f[4])
                    let m = b(f[5])
                    let sealed = b(f[6])
                    r.same("public key", line, f[2], hex(try Sealer.publicKey(senderPrivate)))
                    r.same("public key", line, f[4], hex(try Sealer.publicKey(recipientPrivate)))
                    let sender = try Sealer(publicKey: recipientPublic, privateKey: senderPrivate)
                    let recipient = try Sealer(publicKey: senderPublic, privateKey: recipientPrivate)
                    r.same("box", line, f[6], hex(sender.box(nonce: Array(sealed[0..<24]), m)))
                    r.same("box opened", line, f[5], hex(try recipient.unsealBytes(sealed)))
                    r.same("box opened by its sender", line, f[5], hex(try sender.unsealBytes(sealed)))
                    // Under a nonce of its own the bytes differ and open the same.
                    let fresh = sender.sealBytes(m)
                    r.check(fresh.count == m.count + Sealer.overhead && fresh != sealed,
                            "sealBytes", line, "other bytes of the same length", hex(fresh))
                    r.same("sealBytes opened", line, f[5], hex(try recipient.unsealBytes(fresh)))
                case "smallorder":
                    // A public key that is nobody's: Go seals to it, and so
                    // must this.
                    let priv = b(f[1])
                    let other = b(f[2])
                    let pub = b(f[3])
                    let m = b(f[4])
                    let sealed = b(f[5])
                    r.same("box to a point of small order", line, f[5],
                           hex(try Sealer(publicKey: pub, privateKey: priv).box(nonce: Array(sealed[0..<24]), m)))
                    r.same("opened", line, f[4], hex(try Sealer(publicKey: pub, privateKey: priv).unsealBytes(sealed)))
                    r.same("opened under another private key", line, f[4],
                           hex(try Sealer(publicKey: pub, privateKey: other).unsealBytes(sealed)))
                case "seal":
                    let senderPrivate = b(f[1])
                    let senderPublic = b(f[2])
                    let recipientPrivate = b(f[3])
                    let recipientPublic = b(f[4])
                    let sealed = b(f[6])
                    let opened = try Value.unseal(sealed, from: senderPublic, to: recipientPrivate)
                    r.same("unseal", line, f[5], opened.hex)
                    // What Go sealed is what is sealed here, given its nonce.
                    let plain = opened.pack()
                    r.same("seal", line, f[6],
                           hex(try Sealer(publicKey: recipientPublic, privateKey: senderPrivate).box(nonce: Array(sealed[0..<24]), plain)))
                    let fresh = try opened.seal(to: recipientPublic, from: senderPrivate)
                    r.same("seal and unseal", line, f[5], try Value.unseal(fresh, from: senderPublic, to: recipientPrivate).hex)
                case "unseal":
                    let got: String
                    do {
                        got = try Value.unseal(b(f[3]), from: b(f[1]), to: b(f[2])).hex
                    } catch is ValueError {
                        got = "err"
                    }
                    r.same("unseal", line, f[4], got)
                default:
                    r.check(false, "kind", line, "a known kind", f[0])
                }
            } catch {
                r.check(false, f[0] + " threw", line, "an answer", "\(error)")
            }
        }
        r.done()
        let all: Set<String> = ["x25519", "hsalsa20", "poly1305", "secretbox", "box", "smallorder", "seal", "unseal"]
        XCTAssertTrue(kinds.isSuperset(of: all), "seal.tsv lacks a kind: \(kinds)")
    }
}
