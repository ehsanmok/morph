---
title: Migrating from v0.2 to v1.0
section: Reference
order: 2
summary: Upgrade checklist from morph v0.2.3 (Mojo 0.26) to morph v1.0.0 (Mojo 1.3.0+).
---

# Migrating from `v0.2.x` to `v1.0.0`

`morph v1.0.0` upgrades to **Mojo 1.3.0+** (`mojo >=1.3.0,<2.0.0`) with **zero external dependencies** (dropping `emberjson`), a completely rewritten zero-DOM streaming engine, and 5 new formats. Most high-level call sites (`write`, `read`, `to_json`, `from_json`, `to_toml`, `from_toml`, `to_yaml`, `from_yaml`, `from_csv`, `from_args`, `as_type`, `generate_schema`, `Validator`) continue to work cleanly.

## 1. Remove `emberjson` from `pixi.toml`

`morph v1.0.0` is 100% pure Mojo with zero third-party dependencies. Update `pixi.toml`:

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

In `v0.2.3`, every deserialized struct had to implement `Defaultable`. In `v1.0.0`, `morph` initializes structs directly into `MaybeUninit[T]`, so you only need `Defaultable` if you opt into `default_if_missing=True`, `ConfigLoader[T]`, or `as_type` with extra destination fields.

## 3. `morph.reflect` uses Mojo 1.3.0 `reflect[T]`

If you previously called internal string-based helpers like `is_int_type("Int")`, migrate to the compile-time type-parameterized helpers:

```mojo
# v0.2.3
# is_int_type("Int")

# v1.0.0
from morph.reflect import is_int_type, is_scalar_type
comptime ok = is_int_type[Int]()
```

## 4. `replace` is now fully generic

`replace[T, "field_name"](value, new_val)` now works for **any** field type (`Int`, `String`, `Float64`, `Bool`, `Optional[T]`, `List[T]`, nested structs) directly at compile time — no JSON roundtrip, and `replace_int` / `replace_str` / `replace_float` / `replace_bool` remain available as thin wrappers.

## 5. New APIs to take advantage of

- **Zero-copy strings**: Replace `String` with `BorrowedStr[o]` in read-heavy DTOs and call `from_json_borrowed` / `from_csv_borrowed` / `from_msgpack_borrowed` / `from_cbor_borrowed`.
- **Unified imports**: Use `from morph.prelude import *` or auto-detecting `load_file[T](path)` / `save_file(value, path)`.
- **Layered config**: Replace manual file + env + CLI glue with `ConfigLoader[T]`.
- **Format-agnostic custom codecs**: Prefer `MorphSerialize` / `MorphDeserialize` over string-based `Serializable` / `Deserializable` so your custom types work in MessagePack and CBOR too.
