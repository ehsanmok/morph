---
title: Overview
section: Getting Started
order: 1
summary: Zero-dependency compile-time serialization, configuration, validation, JSON Schema, and struct transforms across 9 formats in pure Mojo 1.3+.
---

# morph v1.0

`morph` is a pure-Mojo 1.3+ library for serialization, deserialization, layered configuration, validation, JSON Schema generation, and struct transforms.

You define an ordinary Mojo struct with `@fieldwise_init`, and `morph` generates direct encoders, SIMD/SWAR decoders, config overlays, validators, Draft 2020-12 JSON Schemas, and field-level transforms at compile time using Mojo's built-in `reflect[T]`. There are no C dependencies, derive macros, or code generators.

## Capabilities

| Area | What `morph` provides |
| :--- | :--- |
| Struct reflection | Works on any `@fieldwise_init` struct through `reflect[T]`; `Defaultable` is optional. |
| Nine formats | JSON, NDJSON, TOML 1.0, YAML 1.2, CSV/TSV, `.env`/OS env, CLI flags, MessagePack, and RFC 8949 CBOR. |
| Zero-copy strings | `BorrowedStr[o]` slices directly into the input buffer across JSON, NDJSON, CSV, MessagePack, and CBOR (1.1 to 2.2 GB/s). |
| Streaming I/O | Direct `ByteWriter`, Schubfach `dtoa`, and SIMD scanners reach 1.8 to 2.2 GB/s encode and 1.1 to 2.2 GB/s decode. |
| Layered config | `ConfigLoader[T]` applies defaults, TOML/YAML/JSON files, `.env`, OS environment variables, CLI flags, and recursive validation in order. |
| Direct transforms | `as_type`, `replace`, `merge`, `diff`, `struct_equal`, and `clone` run via compile-time reflection with no JSON round-trip (about 3 ns for `as_type`). |
| Custom codecs | Implement `MorphSerialize` and `MorphDeserialize` once to customize encoding across every text and binary format. |

## Reading order

- [Getting Started](getting-started.md): install from `mojo-forge`, run a multi-format round-trip, and auto-detect files with `load_file` and `save_file`.
- [Tutorial 1: Core serde and zero-copy](tutorial/01-core-serde.md): supported types, compile-time renaming, strict mode, `BorrowedStr[o]`, `RawJson[o]`, buffer reuse, and custom codecs.
- [Tutorial 2: Config, .env, and CLI](tutorial/02-config-and-cli.md): TOML, YAML, `.env`, OS environment variables, CLI flags, `usage[T]()`, and `ConfigLoader[T]`.
- [Tutorial 3: Streaming and binary formats](tutorial/03-streaming-and-binary.md): CSV/TSV, NDJSON, MessagePack, CBOR, file I/O, and cross-format `transcode`.
- [Tutorial 4: Validation, schema, and transforms](tutorial/04-validation-schema-transforms.md): recursive `Validatable`, Draft 2020-12 `json_schema`, struct transforms, and compile-time introspection.
- [Architecture](architecture.md): how `ByteWriter`, `ByteReader[o]`, `MaybeUninit[T]`, and `FieldMask` avoid intermediate DOM allocations.
- [Performance and benchmarks](performance.md): `-O3` results comparing `morph v1.0.0` against upstream C++20 `reflect-cpp` and `morph v0.2.3`.
- [Standards and compliance](standards-and-compliance.md): RFC compliance matrix, safety bounds, and conformance test coverage.
