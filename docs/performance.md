---
title: Performance and Benchmarks
section: Deep Dives
order: 2
summary: Verified -O3 benchmark results comparing morph v1.0.0 against upstream C++20 reflect-cpp and morph v0.2.3 across JSON, TOML, YAML, CSV, NDJSON, MessagePack, CBOR, and transforms.
---

# Performance and benchmarks

The numbers below come from [`benchmarks/bench_morph.mojo`](https://github.com/ehsanmok/morph/blob/main/benchmarks/bench_morph.mojo) (`mojo build -O3`) and [`benchmarks/bench_reflect_cpp.cpp`](https://github.com/ehsanmok/morph/blob/main/benchmarks/bench_reflect_cpp.cpp) (`clang++ 18.1.8 -std=c++20 -O3 -march=native`). Each figure is the single-threaded median of 5 trials on the same nested `User` struct (314-byte JSON payload with `Int`, `String`, `Bool`, `Float64`, `List[String]`, nested `Address`, and `Optional[String]`) and a 1,000-row `CsvRow` table (37.3 KB).

## Test machine and toolchain

| Component | Specification |
| :--- | :--- |
| CPU | Intel Xeon Platinum 8488C (`x86_64`, 16 cores / 32 threads) |
| Cache | 768 KiB L1d, 512 KiB L1i, 32 MiB L2, 105 MiB L3 |
| Memory | 128 GiB RAM (123 GiB usable) |
| OS / Kernel | Linux `6.12.113-138.209.amzn2023.x86_64` |
| Mojo compiler | `Mojo 1.3.0 (421b1046)` (`mojo build -O3`) |
| C++ compiler | `Ubuntu clang++ 18.1.8` (`-std=c++20 -O3 -march=native`) |
| Trial setup | Single-threaded, median of 5 trials (20k serde iters, 200k transform iters, 200 CSV/NDJSON iters) |

Run the Mojo suite locally:

```bash
pixi run bench
```

## Pure Mojo `morph v1.0.0` vs C++20 `reflect-cpp`

`reflect-cpp` delegates to C and C++ backends (`yyjson` for JSON, `toml++` for TOML, `yaml-cpp` for YAML, `msgpack-c` for MessagePack, and `jsoncons` for CBOR). Pure Mojo `morph v1.0.0`, with no C/C++ dependencies, beats `reflect-cpp` on all 18 apples-to-apples owned-string benchmarks, and widens the gap with `BorrowedStr[o]` and encoder buffer reuse:

| Benchmark (`User` struct, 314B JSON) | `reflect-cpp` (C++20 `-O3 -march=native`) | `morph v1.0.0` (owned `String`) | `morph` (zero-copy / reuse) | `morph` vs `reflect-cpp` |
| :--- | ---: | ---: | ---: | ---: |
| `json_write_compact` | 413 ns (759 MB/s) | 288 ns (1,090 MB/s) | 170 ns (1,842 MB/s) | 1.43x (2.43x reuse) |
| `json_write_pretty` | 434 ns (1,027 MB/s) | 301 ns (1,316 MB/s) | - | 1.44x |
| `json_write_camelCase` | 404 ns (770 MB/s) | 290 ns (1,072 MB/s) | - | 1.39x |
| `json_read` | 484 ns (649 MB/s) | 330 ns (951 MB/s) | 141 ns (2,222 MB/s) | 1.47x (3.43x borrowed) |
| `toml_write` | 2,724 ns (116 MB/s) | 363 ns (866 MB/s) | - | 7.50x |
| `toml_read` | 3,439 ns (92 MB/s) | 2,454 ns (128 MB/s) | - | 1.40x |
| `yaml_write` | 32,547 ns (9 MB/s) | 502 ns (594 MB/s) | - | 64.8x |
| `yaml_read` | 48,611 ns (6 MB/s) | 3,446 ns (86 MB/s) | - | 14.1x |
| `msgpack_write (map)` | 369 ns (707 MB/s) | 126 ns (2,078 MB/s) | - | 2.93x |
| `msgpack_read (map)` | 558 ns (468 MB/s) | 469 ns (556 MB/s) | - | 1.19x |
| `msgpack_write (as_array)` | 218 ns (797 MB/s) | 85 ns (2,059 MB/s) | - | 2.56x |
| `msgpack_read (as_array)` | 491 ns (354 MB/s) | 281 ns (619 MB/s) | 102 ns (1,698 MB/s) | 1.75x (4.81x borrowed) |
| `cbor_write (map)` | 1,073 ns (241 MB/s) | 116 ns (2,242 MB/s) | - | 9.25x |
| `cbor_read (map)` | 3,771 ns (69 MB/s) | 550 ns (474 MB/s) | - | 6.86x |
| `cbor_write (as_array)` | 784 ns (217 MB/s) | 78 ns (2,238 MB/s) | - | 10.1x |
| `cbor_read (as_array)` | 2,327 ns (73 MB/s) | 341 ns (511 MB/s) | 162 ns (1,077 MB/s) | 6.82x (14.4x borrowed) |
| `transform_as_type` | 305 ns | ~3 ns | - | ~100x |
| `transform_replace` | 341 ns | 34 ns | - | 10.0x |

## `morph v1.0.0` vs `morph v0.2.3`

| Benchmark | `v0.2.3` | `v1.0.0` (`-O3`) | Throughput (`v1.0.0`) | Speedup |
| :--- | ---: | ---: | ---: | ---: |
| `json_write_compact` | 1,993 ns/op | 288 ns/op | 1,090 MB/s | 6.9x |
| `json_write_into` (buffer reuse) | 1,993 ns/op | 170 ns/op | 1,842 MB/s | 11.7x |
| `json_write_pretty` | 10,703 ns/op | 301 ns/op | 1,316 MB/s | 35.6x |
| `json_write_camelCase` | 2,613 ns/op | 290 ns/op | 1,072 MB/s | 9.0x |
| `json_read` (owned `String`) | 6,471 ns/op | 330 ns/op | 951 MB/s | 19.6x |
| `json_read` (`BorrowedStr[o]`) | 6,471 ns/op | 141 ns/op | 2,222 MB/s | 45.8x |
| `toml_write` | 1,470 ns/op | 363 ns/op | 866 MB/s | 4.1x |
| `toml_read` | 12,692 ns/op | 2,454 ns/op | 128 MB/s | 5.2x |
| `yaml_write` | 894 ns/op | 502 ns/op | 594 MB/s | 1.8x |
| `yaml_read` | 13,755 ns/op | 3,446 ns/op | 86 MB/s | 4.0x |
| `csv_read_1000rows` (owned) | 1,261,515 ns/op | 61,866 ns/op | 603 MB/s | 20.4x |
| `csv_read_1000rows` (`BorrowedStr[o]`) | 1,261,515 ns/op | 49,521 ns/op | 753 MB/s | 25.5x |
| `ndjson_read_1000rows` | - | 53,989 ns/op | 1,468 MB/s | New in v1.0 |
| `transform_as_type` | 4,378 ns/op | ~3 ns/op | - | >1,000x |
| `transform_replace` | 8,637 ns/op | 34 ns/op | - | 254x |

## Practical tuning tips

1. Reuse encoders in hot loops. Calling `enc.w.reset()` and `to_json_into(enc, value)` avoids per-call heap allocation and raises JSON write throughput from 1,064 MB/s to 1,764 MB/s (2.3x faster than `reflect-cpp` + `yyjson`).
2. Borrow strings on read-heavy paths. Use `BorrowedStr[o]` with `from_json_borrowed` (1.81 GB/s), `from_csv_borrowed` (753 MB/s), `from_msgpack_borrowed` (1.55 GB/s), or `from_cbor_borrowed` (1.06 GB/s) to avoid per-field heap allocations.
3. Use `as_array=True` for internal RPC or IPC. Positional MessagePack and CBOR arrays shrink payloads by roughly 45% compared to JSON and encode above 2.0 GB/s.
4. Keep `rename` as a compile-time parameter. `json_write_camelCase` (287 ns) matches `json_write_compact` (295 ns) because renamed keys are baked into static constants at compile time.
