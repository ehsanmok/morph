<p align="center">
  <img src="docs/favicon.svg" alt="morph logo" width="104" height="104">
</p>

<h1 align="center">morph</h1>

<p align="center">
  <a href="https://prefix.dev/channels/mojo-forge/packages/morph"><img src="https://img.shields.io/badge/mojo--forge-v1.0.0-8b5cf6?style=flat-square" alt="mojo-forge v1.0.0"></a>
  <a href="https://github.com/ehsanmok/morph/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ehsanmok/morph/ci.yml?branch=main&label=CI&style=flat-square" alt="CI"></a>
  <a href="https://ehsanmok.github.io/morph/"><img src="https://img.shields.io/github/actions/workflow/status/ehsanmok/morph/docs.yaml?branch=main&label=docs&style=flat-square" alt="Docs"></a>
  <a href="docs/standards-and-compliance.md"><img src="https://img.shields.io/badge/RFC-8259%20%C2%B7%208949%20%C2%B7%204180%20%C2%B7%20TOML%201.0%20%C2%B7%20YAML%201.2-14b8a6?style=flat-square" alt="RFC 8259, 8949, 4180, TOML 1.0, YAML 1.2"></a>
  <a href="https://docs.modular.com/mojo/"><img src="https://img.shields.io/badge/Mojo-1.3%2B-6366f1?style=flat-square" alt="Mojo 1.3+"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-eab308?style=flat-square" alt="License: MIT"></a>
</p>

<p align="center">
  Zero-dependency compile-time serialization, configuration, validation, JSON Schema, and struct transforms for Mojo 1.3+.<br>
  Direct streaming encoders, SIMD and SWAR decoders, zero-copy borrowed slices, and layered config across 9 formats.<br>
  Guides and API reference at <a href="https://ehsanmok.github.io/morph/">ehsanmok.github.io/morph</a>.
</p>

```mojo
from morph.prelude import *
from morph import load_file, save_file


@fieldwise_init
struct ServiceConfig(Copyable, Movable):
    var host: String
    var port: UInt16
    var tls: Bool
    var tags: List[String]


def main() raises:
    var cfg = ServiceConfig(host="0.0.0.0", port=8443, tls=True, tags=["api", "v1"])

    # JSON (compact, pretty, or compile-time renamed)
    var json_str = to_json[pretty=True, rename="camelCase"](cfg)
    var from_j = from_json[ServiceConfig, rename="camelCase"](json_str)

    # Human config formats (TOML 1.0 and YAML 1.2)
    var toml_str = to_toml(cfg)
    var yaml_str = to_yaml(cfg)

    # Compact binary wire formats (MessagePack and RFC 8949 CBOR)
    var mp = to_msgpack[as_array=True](cfg)
    var back = from_msgpack[ServiceConfig, as_array=True](mp)

    # File I/O with the format picked from the extension
    save_file(cfg, "service.toml")
    var loaded = load_file[ServiceConfig]("service.toml")
```

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-overview.dark.excalidraw.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/architecture-overview.excalidraw.svg">
    <img src="docs/diagrams/architecture-overview.excalidraw.svg" alt="morph v1.0.0 architecture overview" width="100%">
  </picture>
</p>

## What morph provides

`morph` is written in pure Mojo 1.3+ with no external C, C++, or Mojo dependencies. Compile-time struct introspection runs through Mojo's built-in `reflect[T]`, so any `@fieldwise_init` struct works out of the box without `Defaultable` boilerplate or code generation. Packages build on `linux-64` and `osx-arm64`.

- `morph.serde`, `morph.json`, `morph.ndjson`, `morph.toml`, `morph.yaml`, `morph.csv`, `morph.msgpack`, and `morph.cbor` stream directly between bytes and struct fields via `ByteWriter`, Schubfach `dtoa`, and SIMD/SWAR readers, avoiding intermediate DOM trees. Structs initialize in place inside `MaybeUninit[T]` with `FieldMask[N]` tracking (supporting >64 fields) and exception-safe partial cleanup.
- `BorrowedStr[o]` binds zero-copy string slices to the input buffer's origin across `from_json_borrowed`, `from_ndjson_borrowed`, `from_csv_borrowed`, `from_msgpack_borrowed`, and `from_cbor_borrowed` (reaching 1.1 to 2.2 GB/s). `RawJson[o]` splices pre-encoded JSON into the output (encoding only). `to_json_into` reuses a caller-owned `JsonEncoder` across requests.
- `morph.env`, `morph.cli`, and `morph.config` provide `.env` parsing (`export`, quotes, `${VAR}` interpolation), direct CLI flag parsing (`--flag=val`, `-vf`, `--no-flag`, `--db.port=5432`, auto-generated `usage[T]()`), and `ConfigLoader[T]` to overlay defaults, TOML/YAML/JSON files, `.env`, OS environment variables, CLI flags, and recursive validation in order.
- `morph.validate`, `morph.schema`, and `morph.transform` add fluent recursive validation with exact dot/bracket paths (`users[2].email`), Draft 2020-12 JSON Schema emission (`json_schema[T]`), and direct reflection transforms (`as_type`, `replace`, `merge`, `diff`, `struct_equal`, `clone`) with no JSON round-trip (~3 ns for `as_type`).
- Type coverage includes all integer widths (`Int8` to `Int64`, `UInt8` to `UInt64`, `Int`, `UInt`), `Float32`/`Float64`, `Bool`, `String`, `BorrowedStr[o]`, `RawJson[o]`, `Optional[T]`, `List[T]`, `Dict[String, T]`, `Set[T]`, `SIMD[dtype, N]`, nested structs, and custom `MorphSerialize` / `MorphDeserialize` codecs.

## Install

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

Requires [pixi](https://pixi.sh). To track `main` directly from git, add `preview = ["pixi-build"]` under `[workspace]` and use:

```toml
[dependencies]
morph = { git = "https://github.com/ehsanmok/morph.git", branch = "main" }
```

## 9 built-in formats

| Format | Module | Capabilities |
| :--- | :--- | :--- |
| JSON | `morph.json` | Direct streaming compact, pretty, and flat encoders, SIMD/SWAR decoder, `BorrowedStr[o]`, `RawJson[o]`, `to_json_into`, lean `Value` DOM |
| NDJSON | `morph.ndjson` | Streaming line-delimited JSON (`.ndjson` / `.jsonl`) with zero-copy `from_ndjson_borrowed` |
| TOML 1.0 | `morph.toml` | `[table]` / `[a.b]` sections, `[[array_of_tables]]`, inline tables, multi-line strings, RFC 3339 date/time tokens, file I/O |
| YAML 1.2 | `morph.yaml` | Direct comptime-key block serializer, block and flow collections, `\|` / `>` scalars, `&anchor` / `*alias` / `<<` merge keys |
| CSV / TSV | `morph.csv` | Single-pass SIMD scanner, precomputed header-to-field map, RFC 4180 quoting, custom delimiters, nested flattening, `from_csv_borrowed` |
| `.env` / ENV | `morph.env` | Pure-Mojo `.env` parser (`export`, quotes, `${VAR}` interpolation), OS env loading with `PREFIX_NESTED__KEY` |
| CLI args | `morph.cli` | Direct reflection parser (`--flag=val`, `-vf`, `--no-flag`, `--db.port=5432`, repeated/comma lists, `--` positionals) and `usage[T]()` |
| MessagePack | `morph.msgpack` | Full MessagePack spec, named map and compact `as_array=True`, zero-copy `from_msgpack_borrowed` |
| CBOR | `morph.cbor` | Full RFC 8949 CBOR (major types 0 to 7, float16, tags, indefinite streams), `as_array=True`, `from_cbor_borrowed` |

## Standards and RFC compliance

`tests/test_rfc_conformance.mojo` (`pixi run test-rfc`) runs positive and negative specification checks across all formats alongside the 16 feature and edge-case test suites.

| Standard | What is verified |
| :--- | :--- |
| JSON (RFC 8259 / RFC 3629) | 16-byte SIMD UTF-8 validation, UTF-16 surrogate pairs, control-byte rejection, leading-zero and trailing-data rejection, `max_depth=1024`, Schubfach `dtoa` |
| CBOR (RFC 8949) | All 8 major types, minimal-length head encoding, IEEE 754 `float16` (subnormals, `±Inf`, `NaN`), semantic tags, indefinite streams, trailing-byte rejection, 64-level nesting cap |
| MessagePack | Fixint/`int8..64`/`uint8..64`, `float32`/`float64`, `str`/`bin`/`array`/`map`, forbidden `0xC1` rejection, `ext` skipping, trailing-byte rejection, 64-level nesting cap |
| CSV / TSV (RFC 4180) | `CRLF` and `LF` endings, quoted embedded delimiters and newlines, `""` escaping, unterminated-quote rejection, custom delimiters |
| TOML v1.0.0 | `\uXXXX`/`\UXXXXXXXX`, `"""` line-ending backslash trimming, control-char rejection, duplicate key and table rejection, inline-table immutability, RFC 3339 date/time tokens |
| YAML 1.2 Core Schema | `&anchor`/`*alias`/`<<` merge keys, `\|+`/`>+` chomping, `0o` octal, Core Schema `NO`/`yes`/`on`/`off` string preservation |
| JSON Schema Draft 2020-12 | `$schema` dialect URI, fixed-width integer bounds, nullable `Optional[T]`, `Set[T]` `uniqueItems`, `Dict` and strict `additionalProperties` |

See [Standards and compliance](docs/standards-and-compliance.md) for the full compliance matrix and scope boundaries.

## Benchmarks

Measured with `pixi run bench` (`Mojo 1.3.0`, `mojo build -O3`) and [`benchmarks/bench_reflect_cpp.cpp`](benchmarks/bench_reflect_cpp.cpp) (`Ubuntu clang++ 18.1.8 -std=c++20 -O3 -march=native`), single-threaded median of 5 trials on the same nested `User` struct (314B JSON) and 1,000-row CSV. Pure Mojo `morph v1.0.0` beats C++20 `reflect-cpp` (`yyjson`, `toml++`, `yaml-cpp`, `msgpack-c`, `jsoncons`) on all 18 apples-to-apples owned-string benchmarks with zero C/C++ dependencies:

| Benchmark | `reflect-cpp` (C++20 `-O3`) | `morph v1.0.0` (owned) | `morph` (borrowed / reuse) | vs `reflect-cpp` | vs `v0.2.3` |
| :--- | ---: | ---: | ---: | ---: | ---: |
| `json_write_compact` | 413 ns (759 MB/s) | **288 ns** (1,090 MB/s) | **170 ns** (1,842 MB/s) | **1.43x** (**2.43x**) | **6.9x** |
| `json_write_pretty` | 434 ns (1,027 MB/s) | **336 ns** (1,179 MB/s) | n/a | **1.29x** | **31.9x** |
| `json_write_camelCase` | 404 ns (770 MB/s) | **290 ns** (1,072 MB/s) | n/a | **1.39x** | **9.0x** |
| `json_read` | 484 ns (649 MB/s) | **330 ns** (951 MB/s) | **141 ns** (2,222 MB/s) | **1.47x** (**3.43x**) | **19.6x** (**45.8x**) |
| `toml_write` / `read` | 2,724 / 3,439 ns | **370 / 2,541 ns** | n/a | **7.36x / 1.35x** | **4.0x / 5.0x** |
| `yaml_write` / `read` | 32,547 / 48,611 ns | **626 / 3,551 ns** | n/a | **52.0x / 13.7x** | **1.4x / 3.9x** |
| `csv_read_1000rows` | n/a | **62,689 ns** (595 MB/s) | **49,521 ns** (753 MB/s) | n/a | **20.1x** (**25.5x**) |
| `ndjson_read_1000rows` | n/a | **53,989 ns** (1,468 MB/s) | n/a | n/a | New in v1.0 |
| `msgpack_write` / `read` (`map`) | 369 / 558 ns | **126 / 469 ns** | n/a | **2.93x / 1.19x** | New in v1.0 |
| `msgpack_write` / `read` (`arr`) | 218 / 491 ns | **89 / 281 ns** | **102 ns** (1,698 MB/s) | **2.45x / 1.75x** (**4.81x**) | New in v1.0 |
| `cbor_write` / `read` (`map`) | 1,073 / 3,771 ns | **116 / 550 ns** | n/a | **9.25x / 6.86x** | New in v1.0 |
| `cbor_write` / `read` (`arr`) | 784 / 2,327 ns | **78 / 341 ns** | **162 ns** (1,077 MB/s) | **10.1x / 6.82x** (**14.4x**) | New in v1.0 |
| `transform_as_type` | 305 ns | **~3 ns** | n/a | **~100x** | **>1,000x** |
| `transform_replace` | 341 ns | **34 ns** | n/a | **10.0x** | **254x** |

Test machine: Intel Xeon Platinum 8488C (`x86_64`, 16 cores / 32 threads, 32 MiB L2, 105 MiB L3, 128 GiB RAM), Linux 6.12.113 (`amzn2023`), Mojo `1.3.0 (421b1046)`, Ubuntu `clang++ 18.1.8`. See [Performance](docs/performance.md) for methodology, full tables, and reproduction steps.

## Documentation

| Guide | Topics |
| :--- | :--- |
| [Overview](docs/index.md) | Package layout and capability summary |
| [Getting started](docs/getting-started.md) | Installation from `mojo-forge`, multi-format tour, file I/O, and transcoding |
| [1. Core serde and zero-copy](docs/tutorial/01-core-serde.md) | Supported types, compile-time renaming, strict decoding, `BorrowedStr[o]`, `RawJson[o]`, custom codecs |
| [2. Config, .env, and CLI](docs/tutorial/02-config-and-cli.md) | TOML 1.0, YAML 1.2, `.env`, OS environment variables, CLI flags, `usage[T]()`, `ConfigLoader[T]` |
| [3. Streaming and binary formats](docs/tutorial/03-streaming-and-binary.md) | CSV/TSV, NDJSON, MessagePack, CBOR, `as_array`, `load_file`/`save_file` |
| [4. Validation, schema, and transforms](docs/tutorial/04-validation-schema-transforms.md) | Recursive `Validatable`, Draft 2020-12 `json_schema`, `as_type`, `replace`, `merge`, `diff`, introspection |
| [Architecture](docs/architecture.md) | `ByteWriter`, `ByteReader[o]`, `MaybeUninit[T]`, `FieldMask`, and streaming pipelines |
| [Performance](docs/performance.md) | Verified `-O3` results against C++20 `reflect-cpp` and `v0.2.3`, plus optimization guide |
| [Standards and compliance](docs/standards-and-compliance.md) | Per-format RFC compliance matrix, safety bounds, and conformance test suite |
| [Migrating from v0.2 to v1.0](docs/migration-v1.md) | Upgrade checklist from `v0.2.3` (Mojo 0.26) to `v1.0.0` (Mojo 1.3+) |

## Examples

Run all 15 examples with `pixi run examples`, or individual tasks (`pixi run example-basic` through `pixi run example-borrowed`). See [`docs/examples.md`](docs/examples.md) for the full catalog covering JSON, nested structs, `Optional`/`List`/`Dict`/`Set`, custom traits, compile-time rename, transforms, validation and JSON Schema, CLI flags, CSV, TOML, YAML, NDJSON, `.env` and `ConfigLoader`, MessagePack/CBOR, and zero-copy `BorrowedStr[o]`.

## Development

```bash
pixi run tests          # all 17 test suites + all 15 runnable examples
pixi run test-rfc       # RFC and specification conformance suite across all formats
pixi run examples       # run all 15 examples
pixi run bench          # build (-O3) and run the full benchmark suite
pixi run -e dev format  # format with mojo format
pixi run -e dev docs    # preview mojodoc documentation locally
```

## License

[MIT](LICENSE)
