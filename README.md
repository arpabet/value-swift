# value-swift

**Deterministic, canonical serialization for Swift**: the Swift implementation
of [`go.arpabet.com/value`](https://github.com/arpabet/value), for apps, games
and servers that exchange payloads with services written in Go and Java. The
same value always encodes to exactly the same MessagePack bytes, so those
bytes can be **hashed and signed** reproducibly, and the implementations are
**binary compatible**: bytes written by any of them read back to the same
value in the others, and an object signed on one side verifies on the other.

* **One wire format.** The canonical form is specified in the Go repository's
  [CANONICAL.md](https://github.com/arpabet/value/blob/main/CANONICAL.md). This
  library passes its conformance vectors unchanged and is checked against the
  Go implementation itself on a corpus of values, bytes and texts
  ([Compatibility](#compatibility-with-the-go-implementation)).
* **Pure Swift, no dependencies** beyond Foundation. Everything that must be
  the same bit for bit on every platform is computed by the library itself:
  the shortest digits of a double, base64, RFC 3339, Go's table of printable
  characters, the cryptography of sealing.
* **Swift values.** A `Value` is an enum with value semantics: `Sendable`,
  `Hashable`, copied on write, safe to pass between threads and tasks.
* **Codable objects.** `ValueCodec` and `StructCodec` read and write your
  `Codable` types as the Go implementation's `Marshal` and `PackStruct` read
  and write the Go structs of the same schema ([Objects](#objects)).
* **Sealing included.** `seal` and `unseal` are the Go implementation's NaCl
  box in pure Swift, so a protocol encrypts its messages without a crypto
  library ([Sealing](#sealing)).
* **Hardened.** Decoding is bounded by limits, and the walks over a value
  (decoding, packing, comparing, hashing, printing) keep their place on a
  stack of their own, not the thread's ([Untrusted input](#untrusted-input)).

It matches version 1.7.1 of the Go implementation. Swift 5.9 or newer, in the
Swift 5 and Swift 6 language modes; macOS 10.15, iOS 13, tvOS 13, watchOS 6
and Linux.

## Install

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/arpabet/value-swift.git", from: "0.1.0"),
],
targets: [
    .target(name: "App", dependencies: [
        .product(name: "ArpabetValue", package: "value-swift"),
    ]),
]
```

In Xcode: File ▸ Add Package Dependencies…, and the URL above. The module is
`ArpabetValue`.

## Values

A `Value` is null, a boolean, a number (long, double, big integer or decimal),
a string (text or binary), a timestamp, a list (dense or sparse), a map with
text keys, or an extension the format does not define. Swift literals make
values:

```swift
import ArpabetValue

let payment: Value = ["amount": 100, "to": "alice"]

let bytes = payment.pack()              // canonical MessagePack
payment.hex                             // 82a6616d6f756e7464a2746fa5616c696365

let back = try Value.unpack(bytes)
back == payment                         // true
back["amount"]?.int                     // 100
```

| Kind | Swift | MessagePack | Example |
|---|---|---|---|
| NULL | `nil`, `.null` | nil | `c0` |
| BOOL | `true`, `Value(true)` | true / false | `c3` |
| NUMBER / long | `123`, `Value(123)` | smallest integer form | `7b` |
| NUMBER / double | `1.5`, `Value(1.5)` | always float 64 | `cb3ff8000000000000` |
| NUMBER / big integer | `Value(BigInt(123))` | ext 1, two's complement | `d4017b` |
| NUMBER / decimal | `Value(BigDecimal("123.45")!)` | ext 2, scale + unscaled | `c70602000000023039` |
| STRING / text | `"hello"`, `Value("hello")` | str | `a568656c6c6f` |
| STRING / binary | `.binary([1, 2, 3])` | bin | `c403010203` |
| TIMESTAMP | `Value(Timestamp(seconds: 1793345319))`, `Value(date)` | ext -1, smallest form | `d6ff6ae44727` |
| LIST / dense | `[1, "x"]` | array | `9201a178` |
| LIST / sparse | `.list(ListValue(sparse: items))` | map with integer keys | `82000a0532` |
| MAP | `["a": 1, "b": 2]`, `Value(dictionary)` | map with text keys, sorted | `82a16101a16202` |
| UNKNOWN | `.unknown(ExtensionValue(type: 7, data: [1, 2]))` | any other extension, kept as it is | `d5070102` |

**Two values are equal when they are of the same kind and have the same
canonical bytes**: the equality contract of the format, which `==` keeps
without exception. So the four number types are distinct values with
distinct encodings: the long 1, the double 1.0, the big integer 1 and the
decimal 1 are never equal, 1.0 and 1.00 are different decimals, and a NaN
equals a NaN of the same bits. A sparse list with nothing in it has the bytes
of the empty map (`80`) and is read back as one.

`BigInt` and `BigDecimal` are the library's own arbitrary-precision numbers.
A `BigDecimal` is a coefficient and an exponent, as Go's `decimal.Decimal`
is, so it keeps its digits: `BigDecimal("1.10")` is not `BigDecimal("1.1")`.

### Order does not matter

Map keys are sorted by their UTF-8 bytes before encoding, so the bytes depend
on the contents and never on how the map was built:

```swift
var a = MapValue()
a.put(1, forKey: "zebra")
a.put(2, forKey: "apple")
let b: MapValue = ["apple": 2, "zebra": 1]

Value(a).hex                            // 82a56170706c6502a57a6562726101
a == b                                  // true
```

### Changing a value

A value is a Swift value: a `let` never changes, a `var` changes in place, and
a copy is a copy, so nothing is shared between two values.

```swift
var event: Value = ["op": "put"]
event["keys"] = ["k1"]
event["keys"]?[1] = "k2"                // {"keys": ["k1","k2"],"op": "put"}
let sent = event
event["op"] = "del"                     // sent is unchanged
```

`MapValue` and `ListValue` have the operations of Go's maps and lists (`put`,
`insert`, `remove`, `update`, the typed getters `number(forKey:)` and the
like, which coerce as Go's do) and value-returning forms of them (`putting`,
`appending`).

### Hashing and signing

```swift
let digest = Value(123).sha256()    // the 32 bytes of SHA-256 of the canonical bytes 7b:
                                    // 021fb596db81e6d02bf3d2586ee3981fe519f275c0ac9ca76bbcf2ebb4097d96
import CryptoKit
let other = payment.digest { Array(SHA512.hash(data: $0)) }   // any hash of the canonical bytes
```

Sign the canonical bytes with any signature scheme; verification is stable
because the same value always packs to the same bytes, here, in Go and in
Java.

### Sealing

`seal` encrypts the canonical bytes of a value for one reader and
authenticates them as coming from one writer. It is the Go implementation's
`Seal`/`Unseal`, a NaCl box (X25519, XSalsa20, Poly1305): bytes sealed by
any implementation open in the others.

```swift
let alicePrivate = Sealer.newPrivateKey()           // 32 random bytes
let alicePublic  = try Sealer.publicKey(alicePrivate)
let bobPrivate   = Sealer.newPrivateKey()
let bobPublic    = try Sealer.publicKey(bobPrivate)

let sealed = try Value("secret message").seal(to: bobPublic, from: alicePrivate)
let opened = try Value.unseal(sealed, from: alicePublic, to: bobPrivate)   // throws unless authentic
```

```go
sealed, _ := value.Seal(value.Utf8("secret message"), bobPublic, alicePrivate)
opened, _ := value.Unseal(sealed, alicePublic, bobPrivate)
```

Most of the work of sealing is the agreement between the two keys, which is
the same for every message between them. A `Sealer` does it once; keep one per
peer:

```swift
let toBob = try Sealer(publicKey: bobPublic, privateKey: alicePrivate)  // about 35 µs on an Apple M4
let sealed = toBob.seal(payment)                                         // about 1 µs for a small value
let opened = try Sealer(publicKey: alicePublic, privateKey: bobPrivate).unseal(sealed)

let frame = try toBob.sealBytes(StructCodec.pack(rpc))   // bytes that are not a value, in the same form
```

Sealed bytes are a random 24-byte nonce, a 16-byte tag and the encrypted
bytes: 40 bytes more than what they seal, whose length they do not hide.
Opening proves the bytes were sealed with one of the two private keys and not
altered; it is not a signature, since either party could have sealed them.
Keys are 32 bytes: Go's `box.GenerateKey` and `Sealer.newPrivateKey` /
`Sealer.publicKey` make the same kind. Any 32 bytes are taken as a public key,
here as in Go: sealing protects a message from everyone but the holder of
that key, so what matters is knowing whose key it is. A `Sealer` is
`Sendable`: share one between threads.

## Objects

`ValueCodec` maps `Codable` types to values and back, and gives the bytes to
sign for them. It is the Go implementation's `Marshal`, `Unmarshal` and
`SignBytes`: an object written here reads there into the struct of the same
schema. The names are the coding keys; what a Go struct tag says beyond the
name, a type says in `fieldOptions`:

```swift
struct License: Codable, ValueFields {
    var domain = "license/v1"
    var product: String
    var seats: Int
    var signature: [UInt8] = []

    enum CodingKeys: String, CodingKey {
        case domain = "_dom", product, seats, signature = "sig"
    }

    static let fieldOptions: [String: FieldOptions] = [
        "_dom": .sign("license"),
        "product": .sign("license", "audit"),
        "seats": .sign("license"),
        "sig": .omitEmpty,
    ]
}

let license = License(product: "editor", seats: 5)
let wire   = try ValueCodec.default.pack(license)                          // the whole object
let toSign = try ValueCodec.default.signBytes(license, selector: "license") // only the fields of the selector
let back   = try ValueCodec.default.unpack(wire, as: License.self)
```

The Go struct of the same schema:

```go
type License struct {
    Domain    string `value:"_dom" sign:"license"`
    Product   string `value:"product" sign:"license,audit"`
    Seats     int    `value:"seats" sign:"license"`
    Signature []byte `value:"sig,omitempty"`
}
```

| Go tag | Swift | Meaning |
|---|---|---|
| `value:"name"` | the coding key: `case product`, `case domain = "_dom"` | the key of the field in the map |
| `value:",omitempty"` | `"name": .omitEmpty` | left out while empty; optional when reading |
| `sign:"a,b"` | `"name": .sign("a", "b")` | part of the signing projections `a` and `b` |
| `value:"-"` | no coding key (and a default value) | not on the wire |
| `tag:"N"` | `case name = N` (`Int` coding keys) | the number of a field for `StructCodec` |
| `repeated:"true"` | `"name": .repeated` | an entry per element for `StructCodec` |

| Swift | Value | Go |
|---|---|---|
| `Bool` | bool | `bool` |
| `Int`, `Int8` … `Int64` | long | `int`, `int8` … `int64` |
| `UInt`, `UInt8` … `UInt64` | long, or big integer above 2^63-1 | `uint`, `uint8` … `uint64` |
| `Float`, `Double` | double | `float32`, `float64` |
| `String` | text | `string` |
| `[UInt8]`, `Data`, `UUID` | binary | `[]byte`, `[N]byte` |
| `BigInt`, `BigDecimal` | big integer, decimal | `*big.Int`, `decimal.Decimal` |
| `Date`, `Timestamp` | timestamp | `time.Time` |
| arrays, sets | dense list | slice |
| `[String: T]` | map | `map[string]T` |
| `Value` and its kinds (`Number`, `StringValue`, `ListValue`, `MapValue`) | itself | `value.Value` and its kinds |
| a `Codable` struct | map of its fields | struct, `*struct` |
| `nil` | null | a nil pointer or interface |

Any other `Codable` type is what its own `encode(to:)` writes: an enum with raw
values is its raw value, a `URL` its text.

**Null.** An optional is Go's pointer or interface: `nil` is the null value.
What is not optional is never null, as a Go field that is not a pointer is
never nil: an empty `String`, `[UInt8]`, array or dictionary is written as the
empty text, binary, list or map, which is also what Go writes for a nil slice
or map. So a type whose fields are the Go struct's, optional where Go has a
pointer, signs the same bytes.

**Reading.** A field must be present unless it is `omitEmpty`
(`ValueCodec.default.allowMissing()` lifts that); unknown keys are ignored. A
field present as null is left at its zero value: nil for an optional, as Go
leaves a pointer. A number goes into a numeric field as Go converts it,
truncating and wrapping; `ValueCodec.default.lossless()` sets a field only
when the number survives the conversion and fails naming the field otherwise.
A `BigInt` or `BigDecimal` field takes only a number it holds exactly. A
`Date` holds an instant to the microsecond, a `Timestamp` to the nanosecond.

| Go | Swift |
|---|---|
| `Marshal`, `Unmarshal` | `ValueCodec.default.marshal(_:)`, `.unmarshal(_:as:)`; `pack`, `unpack` for bytes |
| `SignBytes`, `SignHash` | `signBytes(_:selector:)`, `signHash(_:selector:)` (SHA-256, or any hash) |
| `DefaultValueCodec()`, `codec.AllowMissing()`, `codec.Lossless()` | `ValueCodec.default`, `codec.allowMissing()`, `codec.lossless()` |
| `JSONValueCodec()`, `MsgpackValueCodec()` | `ValueCodec.default.allowMissing()`, which is what they do: the coding keys name the fields for every coder, so there are no `json` or `msgpack` tags to read |

### Numeric schema

`StructCodec` is the compact, protobuf-style dialect of the Go implementation's
`PackStruct` and `UnpackStruct`: field numbers on the wire instead of names,
the coding keys' `Int` raw values.

```swift
struct RPCFrame: Codable, ValueFields {
    var method: StringValue?
    var payload: StringValue?
    var trace: [StringValue]?

    enum CodingKeys: Int, CodingKey {
        case method = 1, payload = 2, trace = 3
    }

    static let fieldOptions: [String: FieldOptions] = ["trace": .repeated]
}

let frame = RPCFrame(method: "get", trace: ["a", "b"])
let wire = try StructCodec.pack(frame)      // 83 01a3676574 03a161 03a162: payload left out,
                                            // an entry per element of trace
let back = try StructCodec.unpack(wire, as: RPCFrame.self)
```

```go
type RPCFrame struct {
    Method  value.String   `tag:"1"`
    Payload value.String   `tag:"2"`
    Trace   []value.String `tag:"3" repeated:"true"`
}
```

A field is a `Value` (or one of its kinds), another schema type, or an array
of either, optional as Go's are nil-able; a nil field is left out. A field
number the type does not read is refused, as in Go. It is a different wire
shape from `ValueCodec`; peers must agree on which one defines a payload.

### Values in other coders

`Value`, its kinds and `Timestamp` are `Codable`, so they can be fields of a
type that goes through another library's coder, such as Foundation's
`JSONEncoder` or `PropertyListEncoder`. They are written in the form of
lossless JSON (below), so that a value comes back as the value it was: what
the coder has (null, booleans, 64-bit integers, doubles that are not whole
numbers, strings, arrays, objects) as it is, and every other kind wrapped. A
`Timestamp` is its RFC 3339 text, a `BigInt` or `BigDecimal` its decimal text.

## Lossless JSON

In its canonical mode, the default, `json()` writes JSON that `parseJSON`
reads back to the same value, kinds and digits included. Kinds plain JSON
lacks become single-key wrappers (`$long`, `$double`, `$bigint`, `$decimal`,
`$bin`, `$timestamp`, `$sparse`, `$ext`, and `$map` around a map whose only
key is one of these). The relaxed mode writes numbers bare, for people and
plain JSON tools; a bare number has no type, and reads back as a decimal with
its exact digits:

```swift
let m: Value = ["qty": 5, "raw": .binary([1, 2])]

try m.json(.canonical)      // {"qty":{"$long":"5"},"raw":{"$bin":"AQI="}}
try m.json(.relaxed)        // {"qty":5,"raw":{"$bin":"AQI="}}

let v = try Value.parseJSON(#"{"price": 1.10}"#)
// price is the decimal 1.10, both digits kept
```

The canonical text is a function of the value, and is the same text the Go
implementation writes, digit for digit. JSON is not the canonical form: hash
and sign the MessagePack bytes.

`description` and `jsonify()` are the Go implementation's human-readable
`String()` and `Jsonify` (binary as `base64,…`, big numbers in hexadecimal).
`jsonify()` is JSON for every value: a character that is not printable is
escaped, a byte that is not UTF-8 is written as U+FFFD, and a double that is
NaN or infinite is `null`. It does not tell every kind apart, as `json()`
does. What is printable is decided by Go's Unicode tables (of Go 1.27, Unicode
17.0), carried in the library, so the text is the same on every OS release.

## Untrusted input

Decoding is bounded by `Limits`, with the defaults of the Go implementation:
depth 1000, 16,777,216 elements per list or map, 1 GiB per string, binary or
extension, decimal exponent 1,048,576. A header that claims a length the input
does not deliver allocates nothing.

```swift
let tight = Limits(maxDepth: 32, maxByteLength: 1 << 20)
let v = try Value.unpack(bytes, limits: tight)      // ValueError beyond a limit
```

Within the limits, nothing the library does with a value depends on the
thread's stack: decoding MessagePack and JSON, packing, comparing, hashing,
printing and writing JSON keep the lists and maps they are in on a stack of
their own. A value of the full default depth is decoded, used and released on
a secondary thread's 512 KiB stack, in a debug build too. Releasing a value is
Swift's own work and recursive, so a value of several thousand levels cannot
be released there (on a 512 KiB stack, about 2,500 levels in a debug build
and 3,000 or more in a release build): raise `maxDepth` only for trusted
input, or on a thread with a larger stack. A sparse list read into an array
of a `Codable` type becomes as long as its largest index, at most
`maxCollectionLength`.

`Value.unpack` reads the first value of the bytes and does not look at what
follows it, as Go's `Unpack` does; an `Unpacker` reads values in a row, tells
where each one ends, and takes bytes as they arrive:

```swift
var unpacker = Unpacker()

func received(_ chunk: [UInt8]) throws {
    unpacker.append(chunk)
    do {
        while let value = try unpacker.next() {
            handle(value)
        }
    } catch let e as ValueError where e.code == .unexpectedEnd {
        // the rest of a value is still to come: it stays unread until then
    }
}
```

Errors are `ValueError`, whose `code` tells the cases apart: `unexpectedEnd`,
`limit`, `malformed`, `conversion`, `codec`, `unseal`, `argument`.

### Bytes written before v1.5.0

Before v1.5.0 of the Go implementation a big integer travelled as Go's gob
encoding and a decimal as shopspring's `MarshalBinary`. Those layouts cannot
be told from the portable ones by looking at the bytes, so a decoder never
guesses: it reads them while a switch is on. The switch is Go's
`LegacyBigNumbers`, and like it one for the whole process:

```swift
ValueSettings.legacyBigNumbers = true               // Go: value.LegacyBigNumbers = true
let migrated = try Value.unpack(stored).pack()      // packing always writes the portable layout
ValueSettings.legacyBigNumbers = false
```

`Legacy.unpackBigInt` and `Legacy.unpackDecimal` read one such payload
whatever the switch says, as Go's `UnpackLegacyBigInt` and
`UnpackLegacyDecimal` do.

## Settings of the process

What the Go implementation keeps in package variables is kept here the same
way: one setting for the whole process, on every thread. Set them when the
program starts.

| Go variable | Swift | Unless set |
|---|---|---|
| `LegacyBigNumbers` | `ValueSettings.legacyBigNumbers` | `false` |
| `Base64Prefix` | `ValueSettings.base64Prefix` | `base64,` |
| `UnknownPrefix` | `ValueSettings.unknownPrefix` | `data:application/x-msgpack-ext;` |
| `DecimalExpDelim`, `DecimalExpDelimStr` | `ValueSettings.decimalExpDelimiter` | `x` |
| `PrecisionLevel` | `ValueSettings.precisionLevel` | `0.00001` |
| `FirstIndexKey` | `ValueSettings.firstIndexKey` | `0` |
| `MaxParseDepth`, `MaxParseCollectionLen`, `MaxParseByteLen`, `MaxDecimalExponent` | a `Limits` passed to the call | Go's values |
| `AllowFastAppends` | none: nothing here shares storage | |

The two prefixes and the delimiter shape the text of `description` and
`jsonify()`, which `StringValue.parse` and `Number.parse` read back: a binary
prints as `base64,AQI`, an extension as
`data:application/x-msgpack-ext;base64,BwEC`, the decimal 123.567 as
`0x01e2afx-03`. They never change the canonical bytes or the lossless JSON,
with one exception that Go has too: a map read from foreign bytes whose key
is not text gets the text of that key as its key.

## Compatibility with the Go implementation

What `swift test` checks:

* **The conformance vectors** of the format (`testdata/canonical.json` of the
  Go repository, copied unchanged): bytes, decoding, text and canonical JSON.
* **A golden corpus written by the Go implementation** (`conformance/`, about
  14,400 cases in `Tests/ArpabetValueTests/Resources/golden`): for canonical,
  non-canonical, mutated and random bytes, what Go decodes, re-encodes and
  renders (both JSON modes, `String()`, `Jsonify`); JSON texts and what they
  parse to; the shortest text of doubles and floats; timestamps both ways;
  every number conversion, exact and wrapping; base64; the typed getters; and
  structs through `Marshal`, `Unmarshal`, `SignBytes` and `PackStruct`, with
  Swift twins of the Go structs.
* **The quoting of text**, against Go's own tables: which characters
  `strconv.IsPrint` calls printable, for every character of Unicode, and
  texts from every plane as `Jsonify` quotes them.
* **Sealing**, against `golang.org/x/crypto`: X25519 (with the points of small
  order and the encodings above the modulus), HSalsa20, Poly1305, and boxes of
  every length around a block, also to the public keys that are nobody's. With
  the nonce given, the bytes sealed here are the very bytes Go sealed, and
  what Go's `Unseal` says to altered, cut and foreign bytes is what `unseal`
  says. X25519 and SHA-256 are also checked against CryptoKit, and the field
  arithmetic against `BigInt`.
* **The layouts of before v1.5.0**, against Go with `LegacyBigNumbers` set.
* **The other package variables**, against Go with them changed.

A larger corpus takes seconds to write (it needs Go 1.25+):

```sh
cd conformance && go run . -out /tmp/golden -scale 50 -seed 7 && cd ..
VALUE_GOLDEN_DIR=/tmp/golden swift test      # about 460,000 cases
```

Where the two differ, on purpose:

* **Values are Swift values.** A `var` changes in place and a copy is a copy,
  so two values never share what they hold; Go's `AllowFastAppends`, under
  which an append to a sparse list may reuse the storage of the list it
  extends, has no counterpart.
* **`==` keeps the equality contract without exception.** A dense and a
  sparse list with the same elements are different, as their bytes are; Go's
  `Equal` calls them equal, the subtlety CANONICAL.md notes. Text and binary
  over the same bytes are different too, where Go calls the binary equal to
  the text but not the text equal to the binary.
* **NaN.** `Value(Double)` and `Number(Double)` of any NaN give the NaN of the
  canonical form, Go's `math.NaN()` (`cb7ff8000000000001`); `.double(x)` keeps
  the bits it is given, and a NaN read from bytes keeps its bits.
* **Text that is not UTF-8** is kept byte for byte, as in Go, by
  `StringValue`; a Swift `String` cannot hold it, so `string` gives it with
  U+FFFD in place of each byte that is not UTF-8. Such text has no JSON form,
  as in Go.
* **A map read from foreign bytes** that repeats a key keeps the repeats in
  the order they came in; Go's order for more than 12 entries is an accident
  of its sort. A canonical writer never repeats a key.
* **A double outside the range of a long** converts to the nearest long; Go
  leaves that to the platform.
* **`Codable` takes the place of struct tags**, so there is one dialect: the
  coding keys name the fields for every coder.
* **`StructCodec` reads a field when the type asks for it.** A field number
  that comes twice is its last occurrence, every occurrence read; Go reads a
  struct field that comes twice into the same struct, merging them. A
  canonical writer never repeats a number.
* **The decoding limits** are a value passed to a call (`Limits`), where Go
  has the variables `MaxParseDepth` and the like.

## Building

```sh
swift build
swift test                                   # the tests and the committed corpus
swift test -Xswiftc -swift-version -Xswiftc 6   # in the Swift 6 language mode
```

`.github/workflows/ci.yml` tests every push to `main` and every pull request:
on macOS in both language modes and optimized, on Linux with Swift 5.9 and
6.2; and it checks that the committed corpus and `GoPrint.swift` are what the
generator writes, then runs the tests against a corpus 40 times the size,
written on the spot. To regenerate the corpus after a change of the Go
implementation: `cd conformance && go run .`, and
`go run . -swift-table ../Sources/ArpabetValue/GoPrint.swift` for the table
of printable characters.

## License

[Apache-2.0](LICENSE).
