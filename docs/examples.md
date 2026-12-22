---
title: Examples
section: Reference
order: 1
summary: Complete catalog of all 15 runnable Mojo examples included with morph v1.0.
---

# Runnable Examples

Every example in `examples/` is compiled and executed as part of `pixi run tests`. Run all 15 with `pixi run examples`, or invoke any single example by task name.

| # | File | Pixi Task | What it demonstrates |
| :-: | :--- | :--- | :--- |
| 01 | `examples/01_basic_serde.mojo` | `pixi run example-basic` | Basic JSON serialization, deserialization, and pretty printing |
| 02 | `examples/02_nested_structs.mojo` | `pixi run example-nested` | Arbitrarily nested structs and flattened JSON (`write_flat`) |
| 03 | `examples/03_optional_and_list.mojo` | `pixi run example-optional` | `Optional[T]`, `List[T]`, `Dict[String, T]`, `Set[T]`, and `omit_none` |
| 04 | `examples/04_custom_traits.mojo` | `pixi run example-custom` | Format-agnostic `MorphSerialize` / `MorphDeserialize` & `Serializable` |
| 05 | `examples/05_rename.mojo` | `pixi run example-rename` | Compile-time `camelCase`, `PascalCase`, `kebab-case`, `SCREAMING_SNAKE_CASE` |
| 06 | `examples/06_transform.mojo` | `pixi run example-transform` | Direct `as_type`, `replace`, `merge`, `diff`, `struct_equal`, `clone` |
| 07 | `examples/07_validate.mojo` | `pixi run example-validate` | Fluent `Validator`, recursive `Validatable`, and Draft 2020-12 JSON Schema |
| 08 | `examples/08_cli.mojo` | `pixi run example-cli` | Direct CLI flags (`--flag=val`, `-vf`, `--no-flag`, `--db.port`) & `usage[T]()` |
| 09 | `examples/09_csv.mojo` | `pixi run example-csv` | SIMD CSV/TSV reading & writing, RFC 4180 quoting, nested flattening |
| 10 | `examples/10_toml.mojo` | `pixi run example-toml` | TOML 1.0 tables, arrays of tables, inline tables, and file I/O |
| 11 | `examples/11_yaml.mojo` | `pixi run example-yaml` | YAML 1.2 block/flow styles, anchors/aliases, and round-trips |
| 12 | `examples/12_ndjson_streaming.mojo` | `pixi run example-ndjson` | NDJSON / JSONL streaming serialization and zero-copy borrowed reads |
| 13 | `examples/13_env_and_layered_config.mojo` | `pixi run example-config` | `.env` parsing and full `ConfigLoader[T]` layered configuration |
| 14 | `examples/14_binary_msgpack_cbor.mojo` | `pixi run example-binary` | MessagePack & CBOR map + compact `as_array` encoding and `transcode` |
| 15 | `examples/15_zero_copy_borrowed.mojo` | `pixi run example-borrowed` | `BorrowedStr[o]`, `RawJson[o]`, buffer reuse (`to_json_into`), and `load_file` |
