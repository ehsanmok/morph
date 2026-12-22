---
title: "3. Streaming & Binary"
section: Tutorials
order: 3
summary: High-throughput SIMD CSV/TSV, line-delimited NDJSON, MessagePack, RFC 8949 CBOR, compact as_array encoding, and cross-format transcoding.
---

# Streaming & Compact Binary Formats

When throughput, memory footprint, or wire bandwidth matters, `morph` ships four high-speed formats alongside JSON/TOML/YAML — all sharing the same reflection core and zero-copy `BorrowedStr[o]` support.

![morph 9-format ecosystem](../diagrams/format-ecosystem.excalidraw.svg)

## SIMD CSV & TSV (`morph.csv`)

`morph.csv` uses a single-pass SIMD delimiter/newline scanner with a precomputed header-to-field index map (resolving column names once per file rather than once per row):

- Full RFC 4180 quoting (`""` escapes, embedded commas and newlines)
- Custom delimiters (`delim=0x09` for TSV, `delim=0x3B` for `;`-separated data)
- `Optional[T]`, `List[T]`, and flattened nested structs (`address.city`)
- Zero-copy `from_csv_borrowed[BorrowedRow[o]]` (**755 MB/s** on 1,000 rows — **25.5x faster than v0.2.3**)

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


def parse_csv(csv_text: String) raises:
    var b = csv_text.as_bytes()
    var rows = from_csv_borrowed[BorrowedMetric[b.origin]](b)
    print("Parsed rows:", len(rows))
```

## Line-Delimited NDJSON (`morph.ndjson`)

NDJSON (`.ndjson` / `.jsonl`) streams one JSON object per line for log pipelines, event streams, and ML dataset manifests (**755 MB/s** decode):

```mojo
from morph.ndjson import to_ndjson, from_ndjson, from_ndjson_borrowed

var text = to_ndjson(rows)
var back = from_ndjson[Metric](text)
```

## MessagePack (`morph.msgpack`)

A complete pure-Mojo MessagePack encoder and decoder supporting fixint/int8–64/uint8–64, float32/float64, fixstr/str8–32, bin8–32, fixarray/array16–32, fixmap/map16–32, nil, and bool:

- **Named map mode** (default): self-describing keys, schema evolution friendly, supports `rename`, `skip_private`, `omit_none`, `strict`, and `default_if_missing`.
- **Compact array mode (`as_array=True`)**: omits field names entirely — shrinking payload size by ~45% vs JSON while hitting **2.2 GB/s encode** and **1.6 GB/s zero-copy decode**:

```mojo
from morph.msgpack import to_msgpack, from_msgpack, from_msgpack_borrowed

# Compact positional wire format (174 bytes vs 314 bytes JSON)
var raw = to_msgpack[as_array=True](user)
var span = Span(raw)
var borrowed = from_msgpack_borrowed[
    BorrowedUser[span.origin], as_array=True
](span)
```

## RFC 8949 CBOR (`morph.cbor`)

Complete RFC 8949 CBOR implementation including major types 0–7, half-precision IEEE 754 `float16` decoding, semantic tag skipping (major type 6), indefinite-length byte/text/array/map streams terminated by `0xFF`, and `as_array=True` compact encoding (**2.4 GB/s encode**, **1.1 GB/s zero-copy decode**):

```mojo
from morph.cbor import to_cbor, from_cbor, from_cbor_borrowed

var wire = to_cbor[as_array=True](user)
var decoded = from_cbor[User, as_array=True](wire)
```
