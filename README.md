<p align="center">
  <img src="docs/logo.svg" alt="morph logo" width="240" />
</p>

<p align="center">
  <strong>Zero-dependency compile-time serialization, configuration, validation, JSON Schema, and struct transforms for Mojo 1.3+.</strong>
</p>

<p align="center">
  <a href="https://github.com/ehsanmok/morph/actions/workflows/ci.yml"><img src="https://github.com/ehsanmok/morph/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://ehsanmok.github.io/morph/"><img src="https://github.com/ehsanmok/morph/actions/workflows/docs.yaml/badge.svg" alt="Docs" /></a>
  <a href="https://prefix.dev/channels/mojo-forge/packages/morph"><img src="https://img.shields.io/badge/mojo--forge-morph-8b5cf6" alt="mojo-forge" /></a>
  <a href="https://docs.modular.com/mojo/"><img src="https://img.shields.io/badge/Mojo-1.3%2B-orange" alt="Mojo 1.3+" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
</p>

---

`morph` uses Mojo 1.3's compile-time reflection (`reflect[T]`) to generate direct streaming encoders, SIMD/SWAR decoders, layered config loaders, recursive validators, Draft 2020-12 JSON Schemas, and zero-roundtrip struct transforms across **9 built-in formats** — in **100% pure Mojo** with **zero external dependencies**.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-overview.dark.excalidraw.svg" />
    <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/architecture-overview.excalidraw.svg" />
    <img src="docs/diagrams/architecture-overview.excalidraw.svg" alt="morph v1.0 architecture overview" width="100%" />
  </picture>
</p>

## Quick Look

Any `@fieldwise_init` Mojo struct works out of the box — no derive macros, no `Defaultable` boilerplate, no codegen:

```mojo
from morph.prelude import *


@fieldwise_init
struct ServiceConfig(Copyable, Movable):
    var host: String
    var port: UInt16
    var tls: Bool
    var tags: List[String]


def main() raises:
    var cfg = ServiceConfig(host="0.0.0.0", port=8443, tls=True, tags=["api", "v1"])

    # JSON (compact, pretty, or zero-overhead compile-time renamed)
    var json_str = to_json[pretty=True, rename="camelCase"](cfg)
    var from_j = from_json[ServiceConfig, rename="camelCase"](json_str)

    # Human config formats (TOML 1.0 & YAML 1.2)
    var toml_str = to_toml(cfg)
    var yaml_str = to_yaml(cfg)

    # Compact binary wire formats (MessagePack & RFC 8949 CBOR — >2 GB/s)
    var mp = to_msgpack[as_array=True](cfg)
    var back = from_msgpack[ServiceConfig, as_array=True](mp)

    # Auto-detect file I/O & cross-format transcoding
    save_file(cfg, "service.toml")
    var loaded = load_file[ServiceConfig]("service.toml")
```

## Installation

Add `morph` from [mojo-forge](https://prefix.dev/channels/mojo-forge/packages/morph) to your `pixi.toml`:

```toml
[workspace]
channels = [
  "https://prefix.dev/mojo-forge",
  "https://conda.modular.com/max",
  "conda-forge",
]
platforms = ["linux-64", "osx-arm64"]

[dependencies]
mojo = ">=1.3.0,<2.0.0"
morph = ">=1.0.0,<2.0.0"
```

```bash
pixi install
```

## 9 Built-In Formats

| Format | Module | Key Capabilities |
| :--- | :--- | :--- |
| **JSON** | `morph.json` | Direct streaming compact/pretty/flat encoders, SIMD/SWAR zero-DOM decoder, `BorrowedStr[o]`, `RawJson[o]`, `to_json_into`, lean `Value` DOM |
| **NDJSON** | `morph.ndjson` | Streaming line-delimited JSON (`.ndjson` / `.jsonl`) with zero-copy `from_ndjson_borrowed` |
| **TOML 1.0** | `morph.toml` | `[table]` / `[a.b]` sections, `[[array_of_tables]]`, inline tables, multi-line strings, file I/O |
| **YAML 1.2** | `morph.yaml` | Direct comptime-key block serializer, block/flow mappings & sequences, literal `\|` / folded `>` scalars, `&anchor` / `*alias` / `<<` merge |
| **CSV / TSV** | `morph.csv` | Single-pass SIMD scanner, precomputed header→field map, RFC 4180 quoting, custom delimiters, nested flattening, `from_csv_borrowed` |
| **`.env` / ENV** | `morph.env` | Pure-Mojo `.env` parser (`export`, quotes, `${VAR}` interpolation), OS env loading with `PREFIX_NESTED__KEY` |
| **CLI Args** | `morph.cli` | Direct reflection parser (`--flag=val`, `-vf`, `--no-flag`, `--db.port=5432`, repeated/comma lists, `--` positionals) & auto-generated `usage[T]()` |
| **MessagePack** | `morph.msgpack` | Full MessagePack spec, named map + compact `as_array=True`, zero-copy `from_msgpack_borrowed` |
| **CBOR** | `morph.cbor` | Full RFC 8949 CBOR (major types 0–7, float16, tags, indefinite streams), `as_array=True`, `from_cbor_borrowed` |

Plus unified tooling powered by the same reflection engine:

- **Layered Config (`morph.config`)**: `ConfigLoader[T]` overlays defaults → TOML/YAML/JSON → `.env` → OS env → CLI flags → recursive validation (`build_validated()`).
- **Recursive Validation (`morph.validate`)**: Fluent `Validator` + `Validatable` across nested structs, `Optional`, `List`, and `Dict` with exact dot/bracket error paths (`users[2].email`).
- **JSON Schema (`morph.schema`)**: Draft 2020-12 `generate_schema[T]` with integer width bounds, `Set` `uniqueItems`, `Dict` `additionalProperties`, `rename`, `strict`, and `pretty`.
- **Direct Transforms (`morph.transform`)**: Zero-roundtrip `as_type`, generic `replace[T, "field"]`, recursive `merge`, `diff`, `struct_equal`, and `clone`.
- **Full Type Coverage**: Every integer width (`Int8`–`Int64`, `UInt8`–`UInt64`, `Int`, `UInt`), `Float32`/`Float64` (Schubfach `dtoa`), `Bool`, `String`, `BorrowedStr[o]`, `RawJson[o]`, `Optional[T]`, `List[T]`, `Dict[String, T]`, `Set[T]`, `SIMD[dtype, N]`, non-`Defaultable` structs, and >64-field structs (`FieldMask[N]`).

## Performance: Pure Mojo `morph v1.0.0` vs C++20 `reflect-cpp` & `v0.2.3`

Measured with `pixi run bench` (`Mojo 1.3.0`, `mojo build -O3`) and [`benchmarks/bench_reflect_cpp.cpp`](benchmarks/bench_reflect_cpp.cpp) (`Ubuntu clang++ 18.1.8 -std=c++20 -O3 -march=native`) on an Intel Xeon Platinum 8488C (`x86_64`, 16 cores / 32 threads, 32 MiB L2, 105 MiB L3, 128 GiB RAM, Linux 6.12.113), single-threaded median of 5 trials on the same nested `User` struct and 1,000-row CSV. Pure Mojo `morph` beats C++20 `reflect-cpp` (`yyjson`, `toml++`, `yaml-cpp`, `msgpack-c`, `jsoncons`) on **18 out of 18** owned-string benchmarks with **zero C/C++ dependencies**:

| Benchmark | `reflect-cpp` (C++20 `-O3`) | `morph v1.0.0` (owned) | `morph` (borrowed / reuse) | vs `reflect-cpp` | vs `v0.2.3` |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `json_write_compact` | 413 ns (759 MB/s) | **288 ns** (1,090 MB/s) | **170 ns** (1,842 MB/s) | **1.43x** (**2.43x**) | **6.9x** |
| `json_write_pretty` | 434 ns (1,027 MB/s) | **301 ns** (1,316 MB/s) | — | **1.44x** | **35.6x** |
| `json_write_camelCase` | 404 ns (770 MB/s) | **290 ns** (1,072 MB/s) | — | **1.39x** | **9.0x** |
| `json_read` | 484 ns (649 MB/s) | **330 ns** (951 MB/s) | **141 ns** (2,222 MB/s) | **1.47x** (**3.43x**) | **19.6x** (**45.8x**) |
| `toml_write` / `read` | 2,724 / 3,439 ns | **363 / 2,454 ns** | — | **7.50x / 1.40x** | **4.1x / 5.2x** |
| `yaml_write` / `read` | 32,547 / 48,611 ns | **502 / 3,446 ns** | — | **64.8x / 14.1x** | **1.8x / 4.0x** |
| `csv_read_1000rows` | — | **61,866 ns** (603 MB/s) | **49,521 ns** (753 MB/s) | — | **20.4x** (**25.5x**) |
| `ndjson_read_1000rows` | — | **53,989 ns** (1,468 MB/s) | — | — | New in v1.0 |
| `msgpack_write` / `read` (`map`) | 369 / 558 ns | **126 / 469 ns** | — | **2.93x / 1.19x** | New in v1.0 |
| `msgpack_write` / `read` (`arr`) | 218 / 491 ns | **85 / 281 ns** | **102 ns** (1,698 MB/s) | **2.56x / 1.75x** (**4.81x**) | New in v1.0 |
| `cbor_write` / `read` (`map`) | 1,073 / 3,771 ns | **116 / 550 ns** | — | **9.25x / 6.86x** | New in v1.0 |
| `cbor_write` / `read` (`arr`) | 784 / 2,327 ns | **78 / 341 ns** | **162 ns** (1,077 MB/s) | **10.1x / 6.82x** (**14.4x**) | New in v1.0 |
| `transform_as_type` | 305 ns | **~3 ns** | — | **~100x** | **>1,000x** |
| `transform_replace` | 341 ns | **34 ns** | — | **10.0x** | **254x** |

## Documentation & Development

- **[Full Documentation](https://ehsanmok.github.io/morph/)** — Getting started, 4 step-by-step tutorials, architecture deep dive, verified benchmarks, and v0.2 → v1.0 migration guide.
- **15 Runnable Examples**: `pixi run examples` (see [`docs/examples.md`](docs/examples.md)).

```bash
pixi run tests          # Run all 16 test suites + 15 runnable examples
pixi run bench          # Build (-O3) and run the full benchmark suite
pixi run -e dev docs    # Preview mojodoc v0.3 documentation locally
```

## License

MIT — see [LICENSE](LICENSE).
