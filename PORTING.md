# Porting go.arpabet.com/value to Swift

This is the plan this port follows, and the record of the decisions behind
it. The Go implementation ([arpabet/value](https://github.com/arpabet/value))
is the reference: the format, the conformance vectors and every behavior the
corpus below pins come from it. The Java port
([arpabet/value-java](https://github.com/arpabet/value-java)) is the second
implementation and a guide to what a port needs beyond Go.

## 1. What the research found

**Go (v1.7.1, the reference).** The canonical form is the MessagePack bytes
(CANONICAL.md, normative): minimal integer forms, every double as float 64,
smallest headers, maps sorted by the bytes of their keys, big integers and
decimals as extensions 1 and 2 in a portable two's-complement layout (since
v1.5.0), timestamps as extension -1 in their smallest form, unknown extensions
passed through byte for byte. Equality is equality of canonical bytes within a
kind. Around it: lossless JSON (canonical and relaxed, `$long` … `$map`
wrappers, v1.6.0), the human-readable `String()`/`Jsonify` (JSON for every
value since v1.6.2), legacy coercions behind the typed getters, the struct
codecs (`Marshal`/`Unmarshal`/`SignBytes` with name tags, `PackStruct` with
numeric tags), sealing (NaCl box), decoding limits, and the pre-v1.5.0 big
number layouts behind `LegacyBigNumbers`.

- v1.7.1 ("parse fields only once") caches the parsed struct tags per type and
  dialect. It changes nothing on the wire or in the errors; it is speed only.
- v1.6.2 ("improve Jsonify, PrintJSON and MarshalJSON quoted text") quotes
  text as `strconv.Quote` does wherever that is JSON.
- v1.6.1 ("support long int64", b62d9a5) came from the Java port: an unsigned
  field above the range of a long is a BIGINT, and `cf` above 2^63-1 decodes
  as one.

**Java (0.4.0-SNAPSHOT, format 1.6.2).** A faithful port, checked against a
golden corpus that its `conformance/` generator writes with Go.

- Its committed corpus is byte for byte what Go v1.7.1 writes, and its tests
  pass on a 40× corpus (344,501 cases) written by Go v1.7.1.
- It already caches what it learns about a class (`ValueCodec`: one
  `ConcurrentHashMap<Class, ClassInfo>` per naming; `StructCodec`: its
  schemas), which is what Go v1.7.1 added. Nothing to add.
- `jsonify()` decides what is printable with the JDK's Unicode tables. Go
  1.27 has Unicode 17.0, JDK 17 has 13.0: 15,933 code points (every character
  assigned since, such as the emoji 🫠 U+1FAE0) are escaped by Java and
  written as they are by Go, and the result changes with the JDK and the
  Android release. **Fix:** embed Go's table (741 ranges) in Java, generated
  from Go, and check it against a new golden file; add a corpus of texts
  across all planes (`quote.tsv`) that the random byte corpus does not reach.

## 2. Swift package

- Repository `value-swift`, SwiftPM, one library product **`ArpabetValue`**
  (a module named `Value` would shadow its own `Value` type in qualified
  names). Swift tools 5.9, builds in Swift 5 and Swift 6 language modes,
  `Sendable` throughout. macOS 10.15, iOS 13, tvOS 13, watchOS 6, Linux.
- No dependencies beyond Foundation. Everything that must be bit-exact
  across platforms is computed by the library itself, not taken from the
  platform: shortest double digits (checked against the corpus), base64,
  RFC 3339, Go's printable table, X25519, XSalsa20, Poly1305, SHA-256.
- No walk over a value recurses on the thread's stack: decoding MessagePack
  and JSON, packing, `==`, hashing, `description`, `jsonify()` and `json()`
  keep the open lists and maps on a stack of their own (`Walk.swift`), so the
  depth a value may have is a matter of `Limits`, as in Go, whose goroutine
  stacks grow. A value of the default depth (1000) is decoded, used and
  released on a 512 KiB secondary thread in a debug build. Only releasing a
  value is recursive, which is Swift's own work: about 2,500 levels fit in
  512 KiB in a debug build, 3,000 or more in a release build.

### Type model

Value semantics replace Go's mutable/immutable split: a `let` value never
changes, a `var` value is mutated in place (copy-on-write), and nothing is
shared between two values, so every value is `Sendable` and thread-safe.

```swift
public enum Value {            // the 8 kinds of the format
    case null
    case bool(Bool)
    case number(Number)        // enum: long(Int64), double(Double), bigInt(BigInt), decimal(BigDecimal)
    case string(StringValue)   // UTF-8 text (kept byte for byte, also when not valid UTF-8) or raw binary
    case list(ListValue)       // dense (array) or sparse (integer-keyed map, repeats allowed)
    case map(MapValue)         // text keys sorted by their UTF-8 bytes, repeats allowed
    case timestamp(Timestamp)  // seconds + nanoseconds
    case unknown(ExtensionValue)
}
```

- `BigInt`: arbitrary precision, own implementation (two's-complement
  payloads, decimal and hex text, the arithmetic decimals need).
- `BigDecimal`: `coefficient: BigInt`, `exponent: Int32` (shopspring's
  model, so 1.10 and 1.1 differ). Not `Foundation.Decimal`, which has 38
  digits and would clash by name.
- Literals: `nil`, `true`, `5`, `1.5`, `"text"`, `[...]`, `["k": ...]` build
  values. `Value(Double)` and `Number(Double)` give Go's NaN
  (`7ff8000000000001`) for any NaN; the `.double` case keeps the bits it is
  given, as Go's `Double` does.

### Go to Swift

| Go | Swift |
|---|---|
| `Pack`, `Hex`, `Write` | `value.pack()`, `value.hex`, `value.pack(into:)` |
| `Unpack`, `Read`, `MessageUnpacker` | `Value.unpack(_:limits:)`, `Unpacker` (values in a row, clean end vs truncated) |
| `Hash` | `value.sha256()`; `value.digest(_:)` with any hash function, such as CryptoKit's |
| `Seal`, `Unseal`, `box.GenerateKey` | `value.seal(to:from:)`, `Value.unseal(_:from:to:)`, `Sealer`, `Sealer.newPrivateKey()` |
| `FormatJSON`, `ParseJSON`, `JSONCanonical`/`JSONRelaxed` | `value.json(_:)`, `Value.parseJSON(_:limits:)`, `JSONMode` |
| `String()`, `Jsonify` | `value.description`, `value.jsonify()` |
| `Equal`, `ApproxEqual` | `==` (canonical bytes), `Number.approxEquals` |
| `ParseNumber`, `ParseBoolean`, `ParseString`, `ParseTimestamp` | `Number.parse`, `Value.parseBoolean`, `StringValue.parse`, `Timestamp.parse` |
| `GetBool`/`GetNumber`/… of lists and maps | the same getters, coercing as Go does |
| `ExactInt` … `ExactDecimal` | `Number.exactInt(bits:)` … `exactDecimal()` |
| `Marshal`/`Unmarshal`/`SignBytes`/`SignHash`, `AllowMissing`, `Lossless` | `ValueCodec` over `Codable` |
| `PackStruct`/`UnpackStruct` | `StructCodec` over `Codable` with integer `CodingKey`s |
| package variables (`Base64Prefix` …) | `ValueSettings` (one per process, locked) |
| `MaxParseDepth` … | `Limits`, passed per call |

### Codable in place of struct tags

`ValueCodec` is an `Encoder`/`Decoder` pair. Names are the `CodingKeys`.
Options that tags carry in Go come from an optional protocol:

```swift
struct License: Codable, ValueFields {
    var domain = "license/v1", product: String, seats: Int, sig: [UInt8] = []
    enum CodingKeys: String, CodingKey { case domain = "_dom", product, seats, sig }
    static let fieldOptions: [String: FieldOptions] = [
        "_dom": .sign("license"), "product": .sign("license", "audit"), "seats": .sign("license"),
        "sig": .omitEmpty,
    ]
}
```

Mapping as Go's `Marshal`: integers to LONG (unsigned types above 2^63-1 to
BIGINT), `Float`/`Double` to DOUBLE, `String`, `[UInt8]`/`Data` to binary,
`BigInt`, `BigDecimal`, `Timestamp`/`Date` to their kinds, arrays, `[String:
T]` maps, nested types to maps, `Value` as it is, `nil` to null. Reading:
null or an absent key leaves the zero value; an absent key is an error unless
the field is `omitEmpty` or the codec `allowMissing()`; the default codec
converts numbers as Go does (truncating, wrapping), `lossless()` refuses
loss. Swift's `Codable` code is generated at compile time, so there is no
reflection to cache; field options are read once per type.

## 3. Deliberate differences from Go (as in Java)

- `==` keeps the equality contract (same kind, same canonical bytes) for
  every pair of values. A dense and a sparse list with the same elements are
  not equal, where Go's `Equal` says they are (the subtlety CANONICAL.md
  notes); text and binary over the same bytes are not equal, where Go's
  binary equals the text and not the other way round.
- Collections are values, not shared objects (Go's `AllowFastAppends`
  aliasing does not exist).
- A map read from foreign bytes keeps repeated keys in the order they came in
  (Go's order for more than 12 entries is an accident of its sort).
- A double outside the range of `Int64` converts to the nearest one.
- `Number.bigIntValue` and `decimalValue` are `nil` for an infinite double,
  where Go panics.
- Limits are a value passed to a call, the other package variables are
  process settings.
- A `Date` holds an instant to the microsecond (a `Double` of seconds cannot
  hold every nanosecond of today); `Timestamp` holds Go's nanoseconds.
- `StructCodec` reads a field number that comes twice as its last
  occurrence, checking every occurrence; Go merges the occurrences of a
  struct field. A canonical writer never repeats a number.
- One dialect: the coding keys name the fields for every coder, so Go's
  `JSONValueCodec` and `MsgpackValueCodec` (which read `json` and `msgpack`
  tags) have no counterpart.

## 4. Verification

- `Tests/.../Resources/canonical.json`: the Go repository's vectors,
  unchanged.
- The golden corpus written by Go (`conformance/`, copied from value-java and
  pointed at Go v1.7.1): unpack, json, double, float, timestamp,
  timestamp_parse, number, parse, base64, codec (with Swift twins of the Go
  structs), seal, legacy, settings, and the new isprint and quote files.
  `VALUE_GOLDEN_DIR=/path swift test` runs a larger one.
- Unit tests for the API, the hardening limits, the README examples
  (`ReadmeTests`: every example of README.md and every output it states).
- CI (`.github/workflows/ci.yml`): macOS in both language modes and
  optimized, Linux on the oldest Swift the package declares (5.9) and a
  current one, and the conformance job: the committed corpus and
  `GoPrint.swift` must be what the generator writes, and the tests run
  against a 40× corpus written on the spot.

## 5. Order of work

1. Java: Go's printable table, `isprint.tsv`/`quote.tsv`, tests.
2. Swift core: BigInt, BigDecimal, Number, strings, timestamps, lists, maps.
3. MessagePack packer and unpacker with limits; legacy layouts.
4. Text: shortest doubles, `String()`, `Jsonify`, coercions, lossless JSON.
5. Sealing and SHA-256.
6. `ValueCodec` and `StructCodec`.
7. Conformance and unit tests against the corpus; README, CHANGELOG, CI.
