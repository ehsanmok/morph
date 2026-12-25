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
| 02 | `examples/02_nested_structs.mojo` | `pixi run example-nested` | Nested structs with compact and pretty JSON |
| 03 | `examples/03_optional_and_list.mojo` | `pixi run example-optional` | `Optional[T]` and `List[T]` fields, missing keys |
| 04 | `examples/04_custom_traits.mojo` | `pixi run example-custom` | Custom JSON forms with `Serializable` and `Deserializable` |
| 05 | `examples/05_rename.mojo` | `pixi run example-rename` | Case conversion helpers and `apply_rename` for `camelCase`, `PascalCase`, `snake_case`, `SCREAMING_SNAKE_CASE` |
| 06 | `examples/06_transform.mojo` | `pixi run example-transform` | `fields`, `field_names`, `as_type`, and serde options (`rename`, `skip_private`, `strict`, `add_type`, `as_array`) |
| 07 | `examples/07_validate.mojo` | `pixi run example-validate` | Standalone `check_*` functions, `raise_if_errors`, and JSON Schema |
| 08 | `examples/08_cli.mojo` | `pixi run example-cli` | CLI flags with `parse_args`, error cases, and `usage[T]()` |
| 09 | `examples/09_csv.mojo` | `pixi run example-csv` | CSV headers, rows, RFC 4180 quoting, and `from_csv` |
| 10 | `examples/10_toml.mojo` | `pixi run example-toml` | TOML round-trip with a nested table |
| 11 | `examples/11_yaml.mojo` | `pixi run example-yaml` | YAML round-trip and decoding a hand-written document |
| 12 | `examples/12_ndjson_streaming.mojo` | `pixi run example-ndjson` | NDJSON writing and reading |
| 13 | `examples/13_env_and_layered_config.mojo` | `pixi run example-config` | `.env` parsing and `ConfigLoader[T]` layered configuration |
| 14 | `examples/14_binary_msgpack_cbor.mojo` | `pixi run example-binary` | MessagePack and CBOR map and `as_array` encoding, wire sizes |
| 15 | `examples/15_zero_copy_borrowed.mojo` | `pixi run example-borrowed` | Zero-copy `BorrowedStr[o]` decoding from JSON and MessagePack |
