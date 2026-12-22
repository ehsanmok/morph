---
title: Architecture
section: Deep Dives
order: 1
summary: Inside morph v1.0 — compile-time reflection, zero-DOM streaming Encoder/Decoder traits, ByteWriter + Schubfach dtoa, ByteReader SIMD/SWAR, and exception-safe MaybeUninit[T] + FieldMask.
---

# Architecture

`morph v1.0` was designed from first principles around **Mojo 1.3.0's compile-time reflection (`reflect[T]`)**, **origin-tracked borrowing (`Span[UInt8, o]`)**, and **retroactive trait conformance (`__extension`)** — with zero C dependencies and zero runtime reflection tables.

![morph v1.0 architecture overview](diagrams/architecture-overview.excalidraw.svg)

## 1. Zero-DOM Streaming Pipeline

Legacy reflection libraries parse input into a heap-allocated DOM tree (`Dict` / `List` / `Value`) and then walk the DOM a second time to construct the target struct. That doubles memory traffic and forces heap allocations for every object and key.

`morph v1.0` eliminates the DOM from every hot path:

![morph v1.0 streaming serde pipeline](diagrams/serde-pipeline.excalidraw.svg)

### Serialization (`ByteWriter` + Comptime Key Framing)

- **Comptime key prefixes**: For struct fields, `morph` computes `comptime_rename[fname, rename]` at compile time and bakes the entire key framing (`{"firstName":`, `,"age":`, `first_name: `) into static byte literals copied via unrolled 64-bit word stores.
- **Exact shortest floats (`dtoa.mojo`)**: A pure-Mojo implementation of the **Schubfach** algorithm formats `Float32` and `Float64` directly into `ByteWriter` without calling `snprintf` or allocating intermediate strings.
- **Two-digit integer lookup**: `write_int` / `write_uint` write 2 digits at a time from a 200-byte lookup table with batched capacity checks (`ensure()`).
- **SIMD escape scanning**: `needs_json_escape` scans 16 bytes per iteration using `SIMD[DType.uint8, 16]` + `pack_bits`, falling back to the slow escaping loop only when a quote, backslash, or control character is actually present.

### Deserialization (`ByteReader[o]` + `MaybeUninit[T]` + `FieldMask[N]`)

- **No `Defaultable` requirement**: `decode_value` allocates an uninitialized `MaybeUninit[T]` slot on the stack and initializes each field in place via `reflect[T].field_ptr[idx](slot)`.
- **Arbitrary struct widths (`FieldMask[N]`)**: Tracks which fields have been initialized using an inline `Array[UInt64, (N + 63) // 64]` bitmask — supporting structs with 100+ fields with zero heap allocations.
- **Exception-safe partial cleanup**: If decoding fails on field 7 of a 12-field struct (type mismatch, unexpected EOF, or strict unknown key), `morph` iterates the `FieldMask`, destroys **only** the already-initialized fields in reverse order, and calls `unsafe_forget()` on the slot — guaranteeing zero leaks and zero uninitialized drops.
- **Origin-bound zero-copy borrowing**: `ByteReader[o]` carries the immutable origin `o` of the input `Span[UInt8, o]`. When decoding a `BorrowedStr[o]` field without escape sequences, `morph` returns a `Span[UInt8, o]` pointing directly into the caller's buffer with zero heap allocations.

## 2. Retroactive Container Conformance (`__extension`)

Using Mojo 1.3.0's `__extension`, `morph.serde` attaches internal `_MorphEmit` and `_MorphParse` traits retroactively to stdlib containers (`List`, `Optional`, `Dict`, `Set`, `SIMD`) and `morph` primitives (`BorrowedStr`, `RawJson`, `Value`). Adding a new format requires implementing only the compact `Encoder` and `Decoder` traits (~150 lines) — every container, rename rule, `strict` check, `as_array` mode, and `BorrowedStr[o]` optimization works automatically.

## 3. Binary & Config Engine Highlights

| Module | Design Strategy |
| :--- | :--- |
| `morph.json` | Comptime fast-path compact encoder (`_ser_compact_fast`), direct streaming `pretty=True`, zero-DOM SIMD/SWAR decoder, lean `Value` DOM for dynamic JSON |
| `morph.csv` | Single-pass SIMD delimiter/quote/newline scanner + one-time header→field index map |
| `morph.toml` / `morph.yaml` | Direct comptime-key `ByteWriter` serializers + spec-complete arena decoders (sections, inline tables, anchors/aliases, block scalars) |
| `morph.msgpack` / `morph.cbor` | Direct big-endian `ByteWriter` encoders + stack-only `Array[Int, 64]` streaming decoders (zero heap allocations in the decoder itself) |
| `morph.transform` | Compile-time `reflect[T]` field-to-field matching and copying — zero serialization roundtrip |
