---
title: Standards and Compliance
section: Deep Dives
order: 3
summary: Per-format RFC and specification compliance matrix, safety limits, intentional scope boundaries, and automated conformance tests in morph v1.0.
---

# Standards and compliance

`morph` implements all nine formats in pure Mojo with no external C/C++ parser libraries. Automated positive and negative conformance tests live in `tests/test_rfc_conformance.mojo` (`pixi run test-rfc`) alongside the 16 feature and edge-case suites in `pixi run tests`.

## Specification matrix

| Format | Specification | Compliance summary | Known scope boundaries |
| :--- | :--- | :--- | :--- |
| JSON | [RFC 8259](https://datatracker.ietf.org/doc/html/rfc8259), [RFC 3629](https://datatracker.ietf.org/doc/html/rfc3629) | Full compliance for objects, arrays, strings, numbers, booleans, and `null`. Validates RFC 3629 UTF-8 byte sequences (rejecting overlong encodings, lone continuations, surrogates, and code points above `U+10FFFF`), decodes UTF-16 surrogate pairs (`\uD83D\uDE00`) and rejects unpaired surrogates, rejects unescaped control bytes `< 0x20`, rejects leading-zero numbers, trailing commas, and trailing data (`expect_eof`), caps nesting at `max_depth=1024`, serializes `NaN`/`Inf` to `null`, and uses exact shortest Schubfach `dtoa` plus Clinger/`strtod` parsing. | Duplicate object keys use last-write-wins semantics (allowed by RFC 8259 §4). |
| NDJSON | [NDJSON 1.0](https://github.com/ndjson/ndjson-spec) | One RFC 8259 JSON value per line, `\n` and `\r\n` delimiters, blank-line skipping, and `BorrowedStr[o]` zero-copy decoding. | Inherits RFC 8259 JSON rules per line. |
| CBOR | [RFC 8949](https://datatracker.ietf.org/doc/html/rfc8949) | Implements all 8 major types (`0..7`), minimal-length head encoding (§4.2), IEEE 754 `float16` (including subnormals, `±Inf`, and `NaN`), `float32`, `float64`, semantic tag unwrapping (major type 6), definite and indefinite-length byte/text/array/map streams terminated by `0xFF`, `null`/`undefined`, trailing-byte rejection, EOF checks on indefinite containers, and a 64-level nesting cap. | Encodes `Float64` as 64-bit `0xFB` rather than shrinking finite floats to `float16`/`float32` preferred serialization; skips semantic tag numbers rather than exposing typed tag wrappers. |
| MessagePack | [MessagePack Spec](https://github.com/msgpack/msgpack/blob/master/spec.md) | Implements positive/negative fixint, `int8` to `int64`, `uint8` to `uint64`, `float32`, `float64`, `nil`, `bool`, fixstr/`str8`/`16`/`32`, `bin8`/`16`/`32`, fixarray/`array16`/`32`, fixmap/`map16`/`32`, rejects forbidden `0xC1` ("never used"), skips unknown `ext`/`fixext` values, rejects trailing bytes, and enforces a 64-level nesting cap. | Custom `ext` types are skipped rather than decoded into user structs; use `MorphSerialize` / `MorphDeserialize` for custom binary layouts. |
| CSV / TSV | [RFC 4180](https://datatracker.ietf.org/doc/html/rfc4180) | Handles `CRLF` and `LF` line endings, quoted fields with embedded delimiters and embedded `CRLF`, doubled-quote (`""`) escaping, rejects unterminated quotes and trailing characters after closing quotes, supports custom `delimiter` bytes (`0x09` TSV, `0x3B` semicolon), `Optional[T]`, `List[T]`, and flattened nested structs. | Uses a header row to map columns to struct fields. |
| TOML | [TOML v1.0.0](https://toml.io/en/v1.0.0) | Supports bare/quoted/dotted keys, `[table]`, `[a.b]`, `[[array_of_tables]]`, inline tables, multi-line arrays, basic/literal/multi-line strings (`"""` and `'''`) with `\uXXXX`, `\UXXXXXXXX`, and line-ending backslash trimming, control-character rejection, hex/octal/binary/underscore integers, `inf`/`-inf`/`nan`, duplicate key and duplicate `[table]` rejection, inline-table immutability, and unquoted RFC 3339 date/time/date-time tokens (decoded into `String` or `BorrowedStr[o]`). | Mojo's stdlib does not define a native calendar `DateTime` type, so unquoted RFC 3339 date/time values are preserved verbatim as strings. |
| YAML | [YAML 1.2 Core Schema](https://yaml.org/spec/1.2.2/) | Supports block mappings and sequences, flow `{}`/`[]`, double/single-quoted and plain scalars, `|`/`|-`/`|+` and `>`/`>-`/`>+` block scalars, anchors (`&name`), aliases (`*name`), merge keys (`<<: *name` and `<<: [*a, *b]`), `---`/`...` markers, `null`/`~`, `.inf`/`-.inf`/`.nan`, hex `0x`, and octal `0o`. Plain `NO`/`yes`/`on`/`off` remain strings for `String` fields (preventing the YAML 1.1 Norway problem) while still decoding cleanly when the target Mojo field is explicitly typed `Bool`. | Single-document input per call; explicit YAML tags (`!!str`, `!!int`) and complex multi-line mapping keys (`? key`) are not parsed. |
| JSON Schema | [Draft 2020-12](https://json-schema.org/draft/2020-12/schema) | Emits the Draft 2020-12 `$schema` URI (`include_dialect=True`), `type`, `properties`, `required`, fixed-width integer `minimum`/`maximum` bounds, nullable `Optional[T]` types, `uniqueItems: true` for `Set[T]`, `additionalProperties` for `Dict[String, T]` and `strict=True`, field descriptions, and custom `MorphSchema` hooks. | Nested struct schemas are emitted inline rather than factored into `$defs` / `$ref`. |
| `.env` and CLI | De facto POSIX / GNU conventions | `.env` supports `export KEY=VAL`, single/double quotes, escapes, inline `#` comments, `${VAR}` interpolation, and `PREFIX_PARENT__CHILD` nesting. CLI supports `--flag=val`, `--flag val`, `--no-flag`, `-vf`, `--db.port`, list flags, `--` separator, and `usage[T]()`. | Not governed by an IETF RFC. |

## Running the conformance suite

```bash
pixi run test-rfc
```

To run all 17 test suites and all 15 runnable examples together:

```bash
pixi run tests
```
