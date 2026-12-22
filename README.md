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

## Performance (`v1.0.0` vs `v0.2.3`)

Measured with `pixi run bench` (`mojo build -O3`, median of 5 trials, identical nested `User` struct & 1,000-row CSV workload):

| Benchmark | `v0.2.3` | `v1.0.0` (`-O3`) | Throughput | Speedup |
| :--- | ---: | ---: | ---: | ---: |
| `json_write_compact` | 1,993 ns/op | **323 ns/op** | **972 MB/s** | **6.2x** |
| `json_write_into` (buffer reuse) | 1,993 ns/op | **183 ns/op** | **1,711 MB/s** | **10.9x** |
| `json_write_pretty` | 10,703 ns/op | **419 ns/op** | **945 MB/s** | **25.5x** |
| `json_write_camelCase` | 2,613 ns/op | **308 ns/op** | **1,011 MB/s** | **8.5x** |
| `json_read` (owned `String`) | 6,471 ns/op | **473 ns/op** | **664 MB/s** | **13.7x** |
| `json_read` (`BorrowedStr[o]`) | 6,471 ns/op | **308 ns/op** | **1,020 MB/s** | **21.0x** |
| `toml_write` / `toml_read` | 1,470 / 12,692 ns | **393 / 2,443 ns** | **800 / 129 MB/s** | **3.7x / 5.2x** |
| `yaml_write` / `yaml_read` | 894 / 13,755 ns | **497 / 3,406 ns** | **599 / 88 MB/s** | **1.8x / 4.0x** |
| `csv_read_1000rows` (`BorrowedStr[o]`) | 1,261,515 ns/op | **49,428 ns/op** | **755 MB/s** | **25.5x** |
| `msgpack_write` / `read` (`as_array`) | — | **79 / 108 ns/op** | **2,214 / 1,610 MB/s** | New in v1.0 |
| `cbor_write` / `read` (`as_array`) | — | **73 / 164 ns/op** | **2,399 / 1,059 MB/s** | New in v1.0 |
| `transform_as_type` | 4,378 ns/op | **3 ns/op** | — | **1,254.9x** |
| `transform_replace` | 8,637 ns/op | **38 ns/op** | — | **225.0x** |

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
