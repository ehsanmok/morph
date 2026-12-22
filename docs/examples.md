---
title: Examples
section: Reference
order: 1
summary: Catalog of all 15 runnable Mojo examples included with morph v1.0.
---

# Runnable examples

All 15 files in `examples/` compile and run as part of `pixi run tests`. Run the full set with `pixi run examples`, or run an individual example using its Pixi task.

| # | File | Pixi task | Topics covered |
| :-: | :--- | :--- | :--- |
| 01 | `examples/01_basic_serde.mojo` | `pixi run example-basic` | Basic JSON serialization, deserialization, and pretty printing |
| 02 | `examples/02_nested_structs.mojo` | `pixi run example-nested` | Nested structs and flattened JSON (`write_flat`) |
| 03 | `examples/03_optional_and_list.mojo` | `pixi run example-optional` | `Optional[T]`, `List[T]`, `Dict[String, T]`, `Set[T]`, and `omit_none` |
| 04 | `examples/04_custom_traits.mojo` | `pixi run example-custom` | Format-agnostic `MorphSerialize` / `MorphDeserialize` and `Serializable` |
| 05 | `examples/05_rename.mojo` | `pixi run example-rename` | Compile-time `camelCase`, `PascalCase`, `kebab-case`, `SCREAMING_SNAKE_CASE` |
| 06 | `examples/06_transform.mojo` | `pixi run example-transform` | Direct `as_type`, `replace`, `merge`, `diff`, `struct_equal`, `clone` |
| 07 | `examples/07_validate.mojo` | `pixi run example-validate` | `Validator`, recursive `Validatable`, and Draft 2020-12 JSON Schema |
| 08 | `examples/08_cli.mojo` | `pixi run example-cli` | CLI flags (`--flag=val`, `-vf`, `--no-flag`, `--db.port`) and `usage[T]()` |
| 09 | `examples/09_csv.mojo` | `pixi run example-csv` | CSV/TSV reading and writing, RFC 4180 quoting, nested flattening |
| 10 | `examples/10_toml.mojo` | `pixi run example-toml` | TOML 1.0 tables, arrays of tables, inline tables, and file I/O |
| 11 | `examples/11_yaml.mojo` | `pixi run example-yaml` | YAML 1.2 block/flow styles, anchors/aliases, and round-trips |
| 12 | `examples/12_ndjson_streaming.mojo` | `pixi run example-ndjson` | NDJSON / JSONL streaming serialization and borrowed reads |
| 13 | `examples/13_env_and_layered_config.mojo` | `pixi run example-config` | `.env` parsing and `ConfigLoader[T]` layered configuration |
| 14 | `examples/14_binary_msgpack_cbor.mojo` | `pixi run example-binary` | MessagePack and CBOR map + `as_array` encoding and `transcode` |
| 15 | `examples/15_zero_copy_borrowed.mojo` | `pixi run example-borrowed` | `BorrowedStr[o]`, `RawJson[o]`, buffer reuse (`to_json_into`), and `load_file` |
