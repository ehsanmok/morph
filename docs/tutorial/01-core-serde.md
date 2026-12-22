---
title: "1. Core Serde & Zero-Copy"
section: Tutorials
order: 1
summary: Full Mojo 1.3 type support, compile-time renaming, strict/default decoding, BorrowedStr[o] zero-copy parsing, RawJson[o], and custom traits.
---

# Core Serde & Zero-Copy

`morph.serde` and `morph.json` form the reflection core shared across all nine formats. Every decision about field layout, key renaming, type dispatch, and container traversal happens at **compile time**.

## Supported Mojo 1.3 Types

Out of the box, `morph` supports:

- **All integer widths**: `Int`, `UInt`, `Int8`, `Int16`, `Int32`, `Int64`, `UInt8`, `UInt16`, `UInt32`, `UInt64`
- **Floating point**: `Float32`, `Float64` (exact shortest round-trip via Schubfach `dtoa`)
- **Strings & booleans**: `Bool`, `String`, `BorrowedStr[o]`, `RawJson[o]`
- **Containers**: `Optional[T]`, `List[T]`, `Dict[String, T]`, `Set[T]`
- **SIMD vectors**: `SIMD[dtype, N]` (serialized as fixed-length arrays)
- **Arbitrary structs**: Nested structs, empty structs, structs with **>64 fields** (backed by `FieldMask[N]`), and **non-`Defaultable`** structs
- **Dynamic DOM**: `morph.json.Value` for untyped or schema-less JSON islands

## Compile-time key renaming & options

All serialization and deserialization knobs are compile-time parameters — zero runtime string conversions, zero branches in the hot loop:

```mojo
from morph.json import to_json, from_json


@fieldwise_init
struct ApiUser(Copyable, Movable):
    var user_id: Int64
    var display_name: String
    var _internal_token: String
    var nickname: Optional[String]


def demo() raises:
    var u = ApiUser(42, "Ada", "secret", None)

    # camelCase keys, drop `_internal_token`, drop `nickname` when None
    var out = to_json[
        rename="camelCase",
        skip_private=True,
        omit_none=True,
    ](u)
    # {"userId":42,"displayName":"Ada"}

    # Strict decoding rejects unknown keys
    var back = from_json[
        ApiUser,
        rename="camelCase",
        skip_private=True,
        default_if_missing=True,
        strict=True,
    ](out)
```

Supported `rename` strategies: `"none"`, `"camelCase"`, `"PascalCase"`, `"snake_case"`, `"SCREAMING_SNAKE_CASE"`, `"kebab-case"`.

## Zero-copy decoding with `BorrowedStr[o]`

When parsing large JSON, NDJSON, CSV, MessagePack, or CBOR payloads, allocating a heap `String` per field dominates runtime. `BorrowedStr[o]` borrows an unescaped slice directly from the input buffer with Mojo lifetime tracking — and transparently falls back to an owned `String` only when escape sequences (like `\n` or `\uXXXX`) require decoding:

```mojo
from morph.serde import BorrowedStr
from morph.json import from_json_borrowed


@fieldwise_init
struct Event[o: ImmOrigin](Copyable, Movable):
    var id: Int64
    var kind: BorrowedStr[Self.o]
    var payload: BorrowedStr[Self.o]


def parse_event(raw: String) raises:
    var bytes = raw.as_bytes()
    var ev = from_json_borrowed[Event[bytes.origin]](bytes)
    print(ev.kind.is_borrowed(), ev.kind.as_str())
```

On the benchmark `User` struct, switching from owned `String` to `BorrowedStr[o]` boosts JSON parsing from **664 MB/s** to **1,020 MB/s** (**21x faster than v0.2.3**).

## Preserving opaque subtrees with `RawJson[o]`

Use `RawJson[o]` to capture an arbitrary JSON subtree without parsing or re-formatting its contents, then splice it straight back into outbound JSON:

```mojo
from morph.serde import RawJson

@fieldwise_init
struct Envelope[o: ImmOrigin](Copyable, Movable):
    var topic: BorrowedStr[Self.o]
    var body: RawJson[Self.o]
```

## Buffer reuse with `to_json_into`

For tight request/response loops, reuse a `JsonEncoder` across calls to avoid allocating a fresh output buffer per message (**1.7 GB/s** sustained):

```mojo
from morph.json import JsonEncoder, to_json_into

var enc = JsonEncoder[False](capacity=512)
for item in items:
    enc.w.reset()
    to_json_into(enc, item)
    send(enc.w.as_span())
```

## Custom format-agnostic codecs

Implement `MorphSerialize` and `MorphDeserialize` once to customize encoding across **every** format (JSON, NDJSON, TOML, YAML, MessagePack, CBOR):

```mojo
from morph.serde import Encoder, Decoder, MorphSerialize, MorphDeserialize


@fieldwise_init
struct Color(Copyable, Movable, MorphSerialize, MorphDeserialize):
    var r: UInt8
    var g: UInt8
    var b: UInt8

    def morph_serialize[E: Encoder](self, mut enc: E) raises:
        enc.encode_seq_begin(3)
        enc.encode_seq_elem(True)
        enc.encode_uint(UInt64(self.r))
        enc.encode_seq_elem(False)
        enc.encode_uint(UInt64(self.g))
        enc.encode_seq_elem(False)
        enc.encode_uint(UInt64(self.b))
        enc.encode_seq_end(False)

    @staticmethod
    def morph_deserialize[D: Decoder](mut dec: D) raises -> Self:
        _ = dec.decode_seq_begin()
        _ = dec.decode_seq_next(True)
        var r = dec.decode_int[DType.uint8]()
        _ = dec.decode_seq_next(False)
        var g = dec.decode_int[DType.uint8]()
        _ = dec.decode_seq_next(False)
        var b = dec.decode_int[DType.uint8]()
        _ = dec.decode_seq_next(False)
        return Color(r, g, b)
```
