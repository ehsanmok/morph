---
title: "3. Streaming and Binary"
section: Tutorial
order: 3
summary: SIMD CSV and TSV, line-delimited NDJSON, MessagePack, RFC 8949 CBOR, compact as_array encoding, auto-detected file I/O, and cross-format conversion.
---

# Streaming and binary formats

Alongside JSON, TOML, YAML, `.env`, and CLI, `morph` includes four throughput-oriented formats that share the same reflection core and zero-copy `BorrowedStr[o]` support.

![morph 9-format ecosystem](../diagrams/format-ecosystem.excalidraw.svg)

## CSV and TSV (`morph.csv`)

`morph.csv` uses a single-pass SIMD scanner for delimiters, quotes, and newlines, and resolves header column names to struct field indices once per file rather than once per row.

Supported features:
- RFC 4180 quoting (`""` doubled quotes, embedded delimiters, and embedded newlines)
- Custom delimiters via the compile-time `delimiter` byte parameter (`delimiter=0x2C` for CSV, `delimiter=0x09` for TSV, `delimiter=0x3B` for semicolon-separated files)
- `Optional[T]` (empty cell decodes as `None`), `List[T]`, and flattened nested structs (`address.city`)
- Zero-copy borrowed rows via `from_csv_borrowed[BorrowedMetric[o]]` (753 MB/s on 1,000 rows)

```mojo
from morph.csv import to_csv_multi, from_csv, from_csv_borrowed
from morph.serde import BorrowedStr


@fieldwise_init
struct Metric(Copyable, Movable):
    var id: Int
    var host: String
    var latency_ms: Float64


@fieldwise_init
struct BorrowedMetric[o: ImmOrigin](Copyable, Movable):
    var id: Int
    var host: BorrowedStr[Self.o]
    var latency_ms: Float64


def main() raises:
    var rows: List[Metric] = [Metric(1, "web-1", 12.5), Metric(2, "web-2", 9.0)]
    var csv_text = to_csv_multi(rows)
    print(csv_text)

    var b = csv_text.as_bytes()
    var borrowed = from_csv_borrowed[BorrowedMetric[b.origin]](b)
    print("Parsed rows:", len(borrowed), "first host:", borrowed[0].host)

    var tsv_text = to_csv_multi[delimiter=0x09](rows)
    var parsed = from_csv[Metric, delimiter=0x09](tsv_text)
    print(parsed[1].host, parsed[1].latency_ms)
```

<!-- output -->
```text
id,host,latency_ms
1,web-1,12.5
2,web-2,9.0

Parsed rows: 2 first host: web-1
web-2 9.0
```

## NDJSON / JSONL (`morph.ndjson`)

NDJSON writes one compact JSON object per line and skips empty lines on read, making it suited for structured logs, event streams, and dataset manifests (1,468 MB/s decode on 1,000 rows):

```mojo
from morph.ndjson import to_ndjson, from_ndjson, from_ndjson_borrowed
from morph.serde import BorrowedStr


@fieldwise_init
struct Metric(Copyable, Movable):
    var id: Int
    var host: String
    var latency_ms: Float64


@fieldwise_init
struct BorrowedMetric[o: ImmOrigin](Copyable, Movable):
    var id: Int
    var host: BorrowedStr[Self.o]
    var latency_ms: Float64


def main() raises:
    var rows: List[Metric] = [Metric(1, "web-1", 12.5), Metric(2, "web-2", 9.0)]
    var text = to_ndjson(rows)
    print(text)
    var owned = from_ndjson[Metric](text)

    var b = text.as_bytes()
    var borrowed = from_ndjson_borrowed[BorrowedMetric[b.origin]](b)
    print(len(owned), len(borrowed), borrowed[0].host.is_borrowed())
```

<!-- output -->
```text
{"id":1,"host":"web-1","latency_ms":12.5}
{"id":2,"host":"web-2","latency_ms":9.0}

2 2 True
```

## MessagePack (`morph.msgpack`)

`morph.msgpack` is a pure-Mojo MessagePack encoder and decoder supporting fixint, `int8` to `int64`, `uint8` to `uint64`, `float32`, `float64`, fixstr and `str8`/`str16`/`str32`, `bin8`/`bin16`/`bin32`, fixarray and `array16`/`array32`, fixmap and `map16`/`map32`, nil, and bool.

Choose between two wire layouts at compile time:
- Named map mode (default): encodes field names as map keys, supports schema evolution, `rename`, `skip_private`, `omit_none`, `strict`, and `default_if_missing` (2,078 MB/s encode).
- Positional array mode (`as_array=True`): omits field names, shrinks payloads by roughly 45% relative to JSON (174 bytes vs 314 bytes on the benchmark struct), and reaches 1,957 MB/s encode and 1,698 MB/s zero-copy decode.

```mojo
from morph.msgpack import to_msgpack, from_msgpack, from_msgpack_borrowed
from morph.serde import BorrowedStr


@fieldwise_init
struct User(Copyable, Movable):
    var id: Int64
    var name: String
    var tags: List[String]


@fieldwise_init
struct BorrowedUser[o: ImmOrigin](Copyable, Movable):
    var id: Int64
    var name: BorrowedStr[Self.o]
    var tags: List[String]


def main() raises:
    var user = User(7, "Ada", ["admin"])

    # Named map wire format
    var map_bytes = to_msgpack(user)
    var map_user = from_msgpack[User](map_bytes)

    # Compact positional wire format with zero-copy borrowed read
    var arr_bytes = to_msgpack[as_array=True](user)
    var span = Span(arr_bytes)
    var borrowed = from_msgpack_borrowed[
        BorrowedUser[span.origin], as_array=True
    ](span)
    print(len(map_bytes), len(arr_bytes))
    print(map_user.name, borrowed.name, borrowed.name.is_borrowed())
```

<!-- output -->
```text
26 13
Ada Ada True
```

## RFC 8949 CBOR (`morph.cbor`)

`morph.cbor` implements RFC 8949 major types 0 through 7, IEEE 754 half-precision `float16` decoding, semantic tag skipping (major type 6), indefinite-length byte/text/array/map streams terminated by `0xFF`, and both map and `as_array=True` layouts (2,242 MB/s encode, 1,077 MB/s zero-copy decode):

```mojo
from morph.cbor import to_cbor, from_cbor, from_cbor_borrowed
from morph.serde import BorrowedStr


@fieldwise_init
struct User(Copyable, Movable):
    var id: Int64
    var name: String
    var tags: List[String]


@fieldwise_init
struct BorrowedUser[o: ImmOrigin](Copyable, Movable):
    var id: Int64
    var name: BorrowedStr[Self.o]
    var tags: List[String]


def main() raises:
    var user = User(7, "Ada", ["admin"])
    var wire = to_cbor[as_array=True](user)
    var decoded = from_cbor[User, as_array=True](wire)

    var span = Span(wire)
    var borrowed = from_cbor_borrowed[
        BorrowedUser[span.origin], as_array=True
    ](span)
    print(len(wire), decoded.name, borrowed.name, borrowed.name.is_borrowed())
```

<!-- output -->
```text
13 Ada Ada True
```

## Auto-detected file I/O and cross-format conversion

`load_file[T]` reads JSON, TOML, YAML, MessagePack, and CBOR by file extension, and `save_file` writes those five plus `.env`. NDJSON and CSV/TSV use their own modules. To convert a payload between formats, decode it into a struct and encode it again:

```mojo
from morph import load_file, save_file
from morph.json import to_json_bytes, from_json_bytes
from morph.msgpack import to_msgpack


@fieldwise_init
struct User(Copyable, Movable):
    var id: Int64
    var name: String
    var tags: List[String]


def main() raises:
    var user = User(7, "Ada", ["admin"])

    # The extension selects the format
    save_file(user, "user.cbor")
    var loaded = load_file[User]("user.cbor")

    # Convert JSON bytes to MessagePack bytes through the User struct
    var json_bytes = to_json_bytes(loaded)
    var mp_bytes = to_msgpack(from_json_bytes[User](json_bytes))
    print(loaded.name, len(json_bytes), len(mp_bytes))
```

<!-- output -->
```text
Ada 38 26
```

Next: [4. Validation, schema, and transforms](04-validation-schema-transforms.md).
