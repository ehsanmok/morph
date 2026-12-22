---
title: Performance & Benchmarks
section: Deep Dives
order: 2
summary: Verified -O3 benchmark results comparing morph v1.0.0 against v0.2.3 across JSON, TOML, YAML, CSV, NDJSON, MessagePack, CBOR, and transforms.
---

# Performance & Benchmarks

Every number below is measured from the reproducible benchmark suite in [`benchmarks/bench_morph.mojo`](https://github.com/ehsanmok/morph/blob/main/benchmarks/bench_morph.mojo) compiled with `mojo build -O3`, taking the **median of 5 trials** on the identical nested `User` struct (314-byte JSON payload with `Int`, `String`, `Bool`, `Float64`, `List[String]`, nested `Address` struct, and `Optional[String]`) and 1,000-row `CsvRow` table (37.3 KB).

Run it locally anytime:

```bash
pixi run bench
```

## `v1.0.0` vs `v0.2.3` Comparison

| Benchmark | `v0.2.3` | `v1.0.0` (`-O3`) | Throughput (`v1.0.0`) | Speedup |
| :--- | ---: | ---: | ---: | ---: |
| `json_write_compact` | 1,993 ns/op | **323 ns/op** | **972 MB/s** | **6.2x** |
| `json_write_into` (buffer reuse) | 1,993 ns/op | **183 ns/op** | **1,711 MB/s** | **10.9x** |
| `json_write_pretty` | 10,703 ns/op | **419 ns/op** | **945 MB/s** | **25.5x** |
| `json_write_camelCase` | 2,613 ns/op | **308 ns/op** | **1,011 MB/s** | **8.5x** |
| `json_read` (owned `String`) | 6,471 ns/op | **473 ns/op** | **664 MB/s** | **13.7x** |
| `json_read` (`BorrowedStr[o]`) | 6,471 ns/op | **308 ns/op** | **1,020 MB/s** | **21.0x** |
| `toml_write` | 1,470 ns/op | **393 ns/op** | **800 MB/s** | **3.7x** |
| `toml_read` | 12,692 ns/op | **2,443 ns/op** | **129 MB/s** | **5.2x** |
| `yaml_write` | 894 ns/op | **497 ns/op** | **599 MB/s** | **1.8x** |
| `yaml_read` | 13,755 ns/op | **3,406 ns/op** | **88 MB/s** | **4.0x** |
| `csv_read_1000rows` (owned) | 1,261,515 ns/op | **62,318 ns/op** | **599 MB/s** | **20.2x** |
| `csv_read_1000rows` (`BorrowedStr[o]`) | 1,261,515 ns/op | **49,428 ns/op** | **755 MB/s** | **25.5x** |
| `transform_as_type` | 4,378 ns/op | **3 ns/op** | — | **1,254.9x** |
| `transform_replace` | 8,637 ns/op | **38 ns/op** | — | **225.0x** |

## New `v1.0.0` Formats (Streaming & Compact Binary)

| Benchmark | Latency (`-O3`) | Throughput | Payload Size |
| :--- | ---: | ---: | ---: |
| `ndjson_read_1000rows` | **104,986 ns/op** | **755 MB/s** | 79.3 KB |
| `msgpack_write` (`as_array=True`) | **79 ns/op** | **2,214 MB/s** | 174 B (45% smaller than JSON) |
| `msgpack_read` (`as_array`, borrowed) | **108 ns/op** | **1,610 MB/s** | 174 B |
| `cbor_write` (`as_array=True`) | **73 ns/op** | **2,399 MB/s** | 174 B (45% smaller than JSON) |
| `cbor_read` (`as_array`, borrowed) | **164 ns/op** | **1,059 MB/s** | 174 B |

## Key Optimization Tips

1. **Reuse encoders on hot loops**: Calling `enc.w.reset()` + `to_json_into(enc, value)` avoids per-call heap allocation and nearly doubles JSON write throughput (**972 → 1,711 MB/s**).
2. **Borrow strings on read-heavy workloads**: Use `BorrowedStr[o]` with `from_json_borrowed`, `from_csv_borrowed`, `from_msgpack_borrowed`, or `from_cbor_borrowed` to eliminate per-field `String` heap allocations (**>1.0–1.6 GB/s**).
3. **Use `as_array=True` for internal RPC / IPC**: MessagePack and CBOR positional arrays cut payload size nearly in half and hit **2.2–2.4 GB/s** encoding.
4. **Keep `rename` at compile time**: Notice `json_write_camelCase` (**308 ns**) runs at the exact same speed as `json_write_compact` (**323 ns**) because key renaming is folded into compile-time constants.
