---
title: "1. Core Serde and Zero-Copy"
section: Tutorial
order: 1
summary: Supported Mojo 1.3 types, compile-time renaming and decoding options, flattened JSON, Value DOM, BorrowedStr[o], RawJson[o], buffer reuse, and custom codecs.
---

# Core serde and zero-copy

`morph.serde` and `morph.json` form the reflection core shared across all nine formats. Field layout, key renaming, type dispatch, and container traversal are resolved at compile time through Mojo 1.3's `reflect[T]`.

## Supported Mojo 1.3 types

| Category | Types |
| :--- | :--- |
| Integers | `Int`, `UInt`, `Int8`, `Int16`, `Int32`, `Int64`, `UInt8`, `UInt16`, `UInt32`, `UInt64` |
| Floats | `Float32`, `Float64` (exact shortest round-trip via Schubfach `dtoa`) |
| Strings and booleans | `Bool`, `String`, `BorrowedStr[o]`, `RawJson[o]` |
| Containers | `Optional[T]`, `List[T]`, `Dict[String, T]`, `Set[T]` |
| SIMD | `SIMD[dtype, N]` (encoded as fixed-length arrays) |
| Structs | Nested structs, empty structs, structs with more than 64 fields (`FieldMask[N]`), and structs that do not implement `Defaultable` |
| Untyped JSON | `morph.json.Value` for dynamic or schema-less payloads |

## Basic serialization and deserialization

Any `@fieldwise_init` struct that is `Copyable` and `Movable` works without extra traits or registration:

```mojo
from morph.json import to_json, from_json, to_json_bytes


@fieldwise_init
struct Address(Copyable, Movable):
    var city: String
    var zip_code: String


@fieldwise_init
struct User(Copyable, Movable):
    var id: Int64
    var name: String
    var active: Bool
    var scores: List[Float64]
    var address: Address
    var nickname: Optional[String]


def main() raises:
    var user = User(
        id=42,
        name="Ada Lovelace",
        active=True,
        scores=[98.5, 99.0],
        address=Address("London", "SW1A"),
        nickname=None,
    )

    var compact = to_json(user)
    var pretty = to_json[pretty=True](user)
    var raw_bytes = to_json_bytes(user)

    var decoded = from_json[User](compact)
    print(decoded.name, decoded.address.city)
```

<!-- output -->
```text
Ada Lovelace London
```

`morph.json` also exports `write` and `read` as aliases for `to_json` and `from_json`.

## Compile-time parameters and key renaming

All serialization and deserialization options are compile-time parameters, so disabled options generate no runtime branches:

| Parameter | Direction | Default | Behavior |
| :--- | :--- | :--- | :--- |
| `pretty` | Write | `False` | Emit 2-space indented JSON |
| `rename` | Both | `"none"` | Transform field names at compile time (`"camelCase"`, `"PascalCase"`, `"snake_case"`, `"SCREAMING_SNAKE_CASE"`, `"kebab-case"`) |
| `skip_private` | Both | `False` | Ignore fields whose names start with `_` |
| `omit_none` | Write | `False` | Omit `Optional[T]` fields whose value is `None` |
| `add_type_name` | Write | `False` | Include `"$type": "<TypeName>"` in emitted objects |
| `as_array` | Both | `False` | Encode and decode struct fields positionally as a JSON array instead of an object |
| `strict` | Read | `False` | Raise an error if the input contains keys not present on the struct |
| `default_if_missing` | Read | `False` | Populate missing fields from `T()` (requires `T: Defaultable`) |

```mojo
from morph.json import to_json, from_json


@fieldwise_init
struct ApiUser(Copyable, Movable, Defaultable):
    var user_id: Int64
    var display_name: String
    var _internal_token: String
    var nickname: Optional[String]

    def __init__(out self):
        self.user_id = 0
        self.display_name = ""
        self._internal_token = ""
        self.nickname = None


def main() raises:
    var u = ApiUser(42, "Ada", "secret", None)

    # camelCase keys, omit `_internal_token`, omit `nickname` when None
    var out = to_json[
        rename="camelCase",
        skip_private=True,
        omit_none=True,
    ](u)
    print(out)

    # Reject unknown keys while filling skipped/omitted fields from defaults
    var back = from_json[
        ApiUser,
        rename="camelCase",
        skip_private=True,
        default_if_missing=True,
        strict=True,
    ](out)
    print(back.user_id, back.display_name, Bool(back.nickname))
```

<!-- output -->
```text
{"userId":42,"displayName":"Ada"}
42 Ada False
```

## Flattened JSON and dynamic `Value`

When an API expects nested struct fields flattened into the parent object with dot-separated keys, use `write_flat`:

```mojo
from morph.json import write_flat


@fieldwise_init
struct Address(Copyable, Movable):
    var city: String
    var zip_code: String


@fieldwise_init
struct User(Copyable, Movable):
    var id: Int64
    var name: String
    var address: Address


def main() raises:
    var user = User(42, "Ada Lovelace", Address("London", "SW1A"))
    print(write_flat(user))
```

<!-- output -->
```text
{"id":42,"name":"Ada Lovelace","city":"London","zip_code":"SW1A"}
```

For payloads with unknown or mixed shapes, parse into `morph.json.Value` with `loads`, then read members with `get_value` and `array_items`:

```mojo
from morph.json.value import loads


def main() raises:
    var doc = loads('{"status":"ok","items":[1,2,3]}')
    print(doc.is_object(), doc.get_value("status").as_string())
    var items = doc.get_value("items").array_items()
    print(len(items), items[0].as_int())
```

<!-- output -->
```text
True ok
3 1
```

## Zero-copy decoding with `BorrowedStr[o]`

Allocating a heap `String` for every field dominates parsing time on string-heavy payloads. `BorrowedStr[o]` borrows an unescaped byte slice directly from the input buffer while Mojo's origin checker enforces that the struct cannot outlive the buffer. If a JSON string contains escape sequences such as `\n` or `\uXXXX`, `BorrowedStr[o]` unescapes into an owned `String` transparently:

```mojo
from morph.serde import BorrowedStr
from morph.json import from_json_borrowed


@fieldwise_init
struct Event[o: ImmOrigin](Copyable, Movable):
    var id: Int64
    var kind: BorrowedStr[Self.o]
    var payload: BorrowedStr[Self.o]


def main() raises:
    var raw = String('{"id":7,"kind":"created","payload":"line one\\nline two"}')
    var bytes = raw.as_bytes()
    var ev = from_json_borrowed[Event[bytes.origin]](bytes)

    print("kind borrowed:", ev.kind.is_borrowed(), "value:", ev.kind.as_span())
    print("payload borrowed:", ev.payload.is_borrowed())
    var owned_copy: String = ev.kind.to_string()
    print(owned_copy)
```

<!-- output -->
```text
kind borrowed: True value: created
payload borrowed: False
created
```

![BorrowedStr borrows from the input buffer unless the string has escapes, in which case it owns a String](../diagrams/borrowed-str.excalidraw.svg)

The choice is made for each string. Without escapes, the field is a view into your buffer. With escapes, the decoded bytes differ from the input, so the field has to own them.

On the benchmark `User` struct, switching from `String` to `BorrowedStr[o]` increases JSON decode throughput from 951 MB/s to 2,222 MB/s.

## Pre-encoded subtrees with `RawJson[o]`

`RawJson[o]` wraps bytes that are already JSON, and the encoder writes them out unchanged. Use it to splice a cached or forwarded fragment into a response. It works for encoding only: a struct with a `RawJson` field does not compile with `from_json` or `from_json_borrowed`.

```mojo
from morph.serde import RawJson
from morph.json import to_json


@fieldwise_init
struct Envelope[o: ImmOrigin](Copyable, Movable):
    var topic: String
    var body: RawJson[Self.o]


def main() raises:
    var cached = String('{"sku":"A-1","qty":[1,2]}')
    var bytes = cached.as_bytes()
    var env = Envelope[bytes.origin]("orders", RawJson(bytes))
    print(to_json(env))
```

<!-- output -->
```text
{"topic":"orders","body":{"sku":"A-1","qty":[1,2]}}
```

## Output buffer reuse with `to_json_into`

In request loops or batch exporters, reuse a `JsonEncoder` across messages to avoid allocating a fresh buffer on each call (1,842 MB/s on the benchmark struct):

```mojo
from morph.json import JsonEncoder, to_json_into


@fieldwise_init
struct Item(Copyable, Movable):
    var id: Int
    var name: String


def main() raises:
    var items: List[Item] = [Item(1, "bolt"), Item(2, "nut")]
    var enc = JsonEncoder[False](capacity=512)
    for i in range(len(items)):
        enc.w.pos = 0  # rewind, keeping the allocation
        to_json_into(enc, items[i])
        var span = Span(enc.w.buf)[: enc.w.pos]
        # write `span` to a socket or file
        print(String(unsafe_from_utf8=span))
```

<!-- output -->
```text
{"id":1,"name":"bolt"}
{"id":2,"name":"nut"}
```

## Custom codecs

Implement `MorphSerialize` and `MorphDeserialize` once to customize encoding across every format (JSON, NDJSON, TOML, YAML, MessagePack, and CBOR):

```mojo
from morph.serde import Encoder, Decoder, MorphSerialize, MorphDeserialize
from morph.json import to_json, from_json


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


def main() raises:
    var text = to_json(Color(255, 128, 0))
    print(text)
    var back = from_json[Color](text)
    print(back.r, back.g, back.b)
```

<!-- output -->
```text
[255,128,0]
255 128 0
```

For JSON-only custom string formats, you can also implement `Serializable` (`serialize(self) raises -> String`, returning raw JSON that is written as is) and `Deserializable` (`deserialize(data: String) raises -> Self`, receiving the contents of a JSON string).

## Error handling and partial cleanup

All decoders raise descriptive `Error` values naming the failing field, expected type, or unexpected key (under `strict=True`). If decoding fails partway through a struct, `morph` tracks initialized fields in `FieldMask[N]` and destroys only the fields already written before propagating the error, so partially decoded structs never leak memory or drop uninitialized slots.

Next: [2. Config, .env, and CLI](02-config-and-cli.md).
