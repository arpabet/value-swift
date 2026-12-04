# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/), and the project aims to follow
[Semantic Versioning](https://semver.org/).

## v0.1.0 — 2026-12-04

The first version: [`go.arpabet.com/value`](https://github.com/arpabet/value)
v1.7.1 in Swift, binary compatible with it and with
[value-java](https://github.com/arpabet/value-java).

### Added

- `Value`: the kinds of the format as a Swift enum with value semantics
  (`Sendable`, `Hashable`, copied on write), with literals for every kind,
  the library's own `BigInt` and `BigDecimal`, and `Timestamp`. `==` is the
  format's equality contract: the same kind and the same canonical bytes.
- Canonical MessagePack: `pack()`, `hex`, `Value.unpack`, and `Unpacker` for
  values in a row and for bytes that arrive in pieces. The big number layouts
  of before Go v1.5.0 are read behind `ValueSettings.legacyBigNumbers`, as Go
  reads them behind `LegacyBigNumbers`, and by `Legacy`.
- Lossless JSON (`json(_:)` in the canonical and relaxed modes,
  `Value.parseJSON`), and Go's human-readable text (`description`,
  `jsonify()`), with Go's table of printable characters so that the text is
  the same on every OS release.
- Objects: `ValueCodec` (Go's `Marshal`, `Unmarshal`, `SignBytes`,
  `SignHash`) and `StructCodec` (`PackStruct`, `UnpackStruct`) over
  `Codable`, with `ValueFields` for what a Go struct tag says beyond a name.
  The kinds are `Codable` for other coders too, in the form of lossless JSON.
- Sealing: `seal(to:from:)`, `Value.unseal` and `Sealer`, Go's NaCl box
  (X25519, XSalsa20, Poly1305) in pure Swift; `sha256()` and `digest(_:)`.
- Untrusted input: `Limits`, with Go's defaults, and walks over a value that
  keep their place on a stack of their own, so that the depth a value may
  have does not depend on the thread's stack.
- Verification: the format's conformance vectors, a golden corpus written by
  the Go implementation (`conformance/`) with Swift twins of its structs, the
  examples of the README, and CI on macOS and Linux that also checks the
  corpus against the generator and runs a corpus 40 times its size.

### Compatibility

- Where the Swift implementation differs from Go on purpose (`==` for a dense
  and a sparse list, NaN, dates to the microsecond, repeated field numbers in
  `StructCodec`, among others) is listed in the README, under
  "Compatibility with the Go implementation".
