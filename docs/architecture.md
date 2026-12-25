---
title: Architecture
section: Deep Dives
order: 1
summary: Inside morph v1.0: compile-time reflection, zero-DOM streaming Encoder/Decoder traits, ByteWriter + Schubfach dtoa, ByteReader SIMD/SWAR, and exception-safe MaybeUninit[T] + FieldMask.
---

# Architecture

`morph v1.0` builds on Mojo 1.3.0's compile-time reflection (`reflect[T]`), origin-tracked borrowing (`Span[UInt8, o]`), and retroactive trait conformance (`__extension`). It has no C dependencies and no runtime reflection tables.

![morph v1.0 architecture overview](diagrams/architecture-overview.excalidraw.svg)

## 1. Zero-DOM streaming pipeline

Many reflection libraries parse input into a heap-allocated DOM tree (`Dict`, `List`, or `Value`) and then walk that tree a second time to populate the target struct. That doubles memory traffic and allocates on the heap for every object and key.

`morph v1.0` streams directly between bytes and struct fields on every hot path:

![morph v1.0 streaming serde pipeline](diagrams/serde-pipeline.excalidraw.svg)

### Serialization (`ByteWriter` and compile-time key framing)

- Compile-time key prefixes: for struct fields, `morph` evaluates `comptime_rename[fname, rename]` at compile time and bakes the key framing (`{"firstName":`, `,"age":`, `first_name: `) into static byte literals copied with unrolled 64-bit stores.
- Exact shortest floats (`dtoa.mojo`): a pure-Mojo implementation of the Schubfach algorithm formats `Float32` and `Float64` straight into `ByteWriter` without `snprintf` or intermediate strings.
- Two-digit integer lookup: `write_int` and `write_uint` emit two digits at a time from a 200-byte lookup table with batched capacity checks (`ensure()`).
- SIMD escape scanning: `needs_json_escape` checks 16 bytes per step using `SIMD[DType.uint8, 16]` and `pack_bits`, falling back to byte-by-byte escaping only when a quote, backslash, or control byte appears.

### Deserialization (`ByteReader[o]`, `MaybeUninit[T]`, and `FieldMask[N]`)

- No `Defaultable` requirement: `decode_value` allocates an uninitialized `MaybeUninit[T]` slot on the stack and writes each field in place through `reflect[T].field_ptr[idx](slot)`.
- Arbitrary struct widths (`FieldMask[N]`): an inline `Array[UInt64, (N + 63) // 64]` bitmask tracks initialized fields, supporting structs with more than 64 fields with no heap allocation.
- Exception-safe partial cleanup: if decoding fails mid-struct (type mismatch, unexpected EOF, or strict unknown key), `morph` walks the `FieldMask`, destroys only the fields already initialized in reverse order, and calls `unsafe_forget()` on the slot. That prevents both leaks and uninitialized drops.
- SWAR framed key matching: `ByteReader.try_match_framed_key` checks compact JSON keys (`"key":` and `,"key":`) in single 8/4/2/1-byte unrolled loads when incoming fields arrive in declaration order, falling back to general key parsing otherwise.
- Origin-bound zero-copy borrowing: `ByteReader[o]` carries the immutable origin `o` of the input `Span[UInt8, o]`. When a `BorrowedStr[o]` field contains no escape sequences, `morph` returns a `Span[UInt8, o]` pointing straight into the caller's buffer.

## 2. Retroactive container conformance (`__extension`)

Using Mojo 1.3.0's `__extension`, `morph.serde` attaches internal `_MorphEmit` and `_MorphParse` traits to stdlib containers (`List`, `Optional`, `Dict`, `Set`, `SIMD`) and `morph` primitives (`BorrowedStr`, `Value`, and `RawJson`, which is emit-only). Adding a format requires implementing only the `Encoder` and `Decoder` traits (around 150 lines), and every container, rename rule, `strict` check, `as_array` mode, and `BorrowedStr[o]` path works automatically.

## 3. Per-module design

| Module | Design strategy |
| :--- | :--- |
| `morph.json` | Compile-time compact fast path (`_ser_compact_fast`), direct streaming `pretty=True` (`_ser_pretty_fast`), SWAR/SIMD zero-DOM decoder, and a lean `Value` DOM for untyped JSON |
| `morph.csv` | Single-pass SIMD delimiter, quote, and newline scanner with a one-time header-to-field index map |
| `morph.toml` and `morph.yaml` | Direct `ByteWriter` serializers with compile-time keys and spec-complete arena decoders (sections, inline tables, anchors/aliases, block scalars) |
| `morph.msgpack` and `morph.cbor` | Direct big-endian `ByteWriter` encoders and stack-only `Array[Int, 64]` streaming decoders with zero decoder heap allocations |
| `morph.transform` | Compile-time `reflect[T]` field matching and copying with no intermediate serialization |
