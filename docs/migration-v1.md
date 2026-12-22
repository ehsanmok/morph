---
title: Migrating from v0.2 to v1.0
section: Reference
order: 2
summary: Upgrade checklist from morph v0.2.3 (Mojo 0.26) to morph v1.0.0 (Mojo 1.3.0+).
---

# Migrating from `v0.2.x` to `v1.0.0`

`morph v1.0.0` targets Mojo 1.3.0+ (`mojo >=1.3.0,<2.0.0`), drops the `emberjson` dependency, replaces the DOM-based pipeline with direct streaming encoders and decoders, and adds five formats (NDJSON, `.env`/ENV, `ConfigLoader`, MessagePack, and CBOR). Existing high-level entry points (`write`, `read`, `to_json`, `from_json`, `to_toml`, `from_toml`, `to_yaml`, `from_yaml`, `from_csv`, `from_args`, `as_type`, `generate_schema`, `Validator`) remain compatible.

## 1. Remove `emberjson` from `pixi.toml`

`morph v1.0.0` has no third-party dependencies. Update `pixi.toml`:

```toml
[workspace]
channels = [
  "https://conda.modular.com/max",
  "https://prefix.dev/mojo-forge",
  "conda-forge",
]

[dependencies]
mojo = ">=1.3.0,<2.0.0"
morph = ">=1.0.0,<2.0.0"
```

## 2. `Defaultable` is now optional

In `v0.2.3`, every deserialized struct had to implement `Defaultable`. In `v1.0.0`, `morph` initializes structs directly inside `MaybeUninit[T]`, so you only need `Defaultable` when using `default_if_missing=True`, `ConfigLoader[T]`, or `as_type` with extra destination fields.

## 3. Update `morph.reflect` calls to type parameters

If your code called string-based reflection helpers such as `is_int_type("Int")`, switch to the compile-time type-parameterized versions:

```mojo
# v0.2.3
# is_int_type("Int")

# v1.0.0
from morph.reflect import is_int_type, is_scalar_type
comptime ok = is_int_type[Int]()
```

## 4. `replace` works for any field type

`replace[T, "field_name"](value, new_val)` now accepts any field type (`Int`, `String`, `Float64`, `Bool`, `Optional[T]`, `List[T]`, or nested structs) via compile-time reflection without a JSON round-trip. The older typed wrappers (`replace_int`, `replace_str`, `replace_float`, `replace_bool`) still exist.

## 5. New APIs to consider

- Zero-copy strings: switch `String` fields to `BorrowedStr[o]` in read-heavy DTOs and call `from_json_borrowed`, `from_csv_borrowed`, `from_msgpack_borrowed`, or `from_cbor_borrowed`.
- Unified imports and file I/O: import `morph.prelude` or use auto-detecting `load_file[T](path)` and `save_file(value, path)`.
- Layered config: replace manual file, environment, and CLI merging with `ConfigLoader[T]`.
- Format-agnostic custom codecs: implement `MorphSerialize` and `MorphDeserialize` instead of string-based `Serializable` and `Deserializable` so custom types work in MessagePack and CBOR as well as text formats.
