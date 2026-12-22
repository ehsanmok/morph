---
title: Overview
section: Start Here
order: 1
summary: Zero-dependency compile-time serialization, configuration, validation, JSON Schema, and struct transforms across 9 formats in pure Mojo 1.3+.
---

# morph v1.0

**Zero-dependency compile-time serialization, configuration, validation, JSON Schema, and direct struct transforms for Mojo 1.3+.**

Define an ordinary Mojo struct — no derive macros, no code generation, no external libraries — and `morph` monomorphizes direct streaming encoders, SIMD/SWAR decoders, layered config loaders, recursive validators, Draft 2020-12 JSON Schemas, and zero-roundtrip struct transforms at compile time.

![morph v1.0 architecture overview](diagrams/architecture-overview.excalidraw.svg)

## Why morph?

| Capability | What you get in pure Mojo 1.3+ |
| :--- | :--- |
| **Zero boilerplate** | Works on any `@fieldwise_init` struct via `reflect[T]`; `Defaultable` is no longer required. |
| **9 built-in formats** | JSON, NDJSON, TOML 1.0, YAML 1.2, CSV/TSV, `.env`/ENV, CLI args, MessagePack, and RFC 8949 CBOR. |
| **Zero-copy borrowing** | `BorrowedStr[o]` slices directly into the input buffer across JSON, NDJSON, CSV, MessagePack, and CBOR (**>1 GB/s**). |
| **Streaming speed** | Direct `ByteWriter` + Schubfach `dtoa` + SIMD scanners reach **1.7–2.4 GB/s** encode and **1.1–1.6 GB/s** decode. |
| **Layered configuration** | `ConfigLoader[T]` overlays defaults → TOML/YAML/JSON → `.env` → OS env → CLI flags → recursive validation. |
| **Direct transforms** | `as_type`, `replace`, `merge`, `diff`, `struct_equal`, and `clone` run via comptime reflection with zero JSON roundtrip (**3 ns** for `as_type`). |
| **Format-agnostic custom codecs** | Implement `MorphSerialize` / `MorphDeserialize` once to work identically across every text and binary format. |

## Where to go next

- **[Getting Started](getting-started.md)** — Install from `mojo-forge`, run your first serde round-trip, and auto-detect files with `load_file` / `save_file`.
- **[Tutorial 1: Core Serde & Zero-Copy](tutorial/01-core-serde.md)** — Types, renaming, strict mode, `BorrowedStr[o]`, `RawJson[o]`, and custom traits.
- **[Tutorial 2: Config, .env & CLI](tutorial/02-config-and-cli.md)** — TOML, YAML, `.env`, CLI parsing, auto-generated `usage[T]()`, and `ConfigLoader[T]`.
- **[Tutorial 3: Streaming & Binary](tutorial/03-streaming-and-binary.md)** — High-throughput CSV, NDJSON, MessagePack, CBOR, and cross-format `transcode`.
- **[Tutorial 4: Validation, Schema & Transforms](tutorial/04-validation-schema-transforms.md)** — Recursive `Validatable`, Draft 2020-12 `generate_schema`, and direct transforms.
- **[Architecture](architecture.md)** — How `ByteWriter`, `ByteReader[o]`, `MaybeUninit[T]`, and `FieldMask` achieve exception-safe zero-DOM performance.
- **[Benchmarks & Performance](performance.md)** — Reproducible `-O3` numbers comparing `v1.0.0` against `v0.2.3`.
