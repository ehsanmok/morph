"""Zero-dependency, reflection-powered serialization, configuration, and validation for Mojo 1.3.0.

``morph`` automatically maps any Mojo struct to and from **9 wire and config formats**
using compile-time reflection, SIMD scanning, SWAR key matching, Schubfach shortest
float formatting, and ``MaybeUninit[T]`` in-place decoding — with zero boilerplate
and zero third-party dependencies.

## Quick Start

```mojo
from morph import to_json, from_json, to_toml, to_msgpack, from_msgpack

@fieldwise_init
struct Person(Copyable, Movable):
    var name: String
    var age: UInt16
    var active: Bool

def main() raises:
    var p = Person(name="Alice", age=30, active=True)
    var j = to_json(p)                          # {"name":"Alice","age":30,"active":true}
    var q = from_json[Person](j)                # No Defaultable required!
    var raw = to_msgpack[as_array=True](q)      # Compact binary MessagePack
    var r = from_msgpack[Person, as_array=True](Span(raw))
```

## Supported Formats (9)

- **JSON** (`morph.json`): Direct streaming compact/pretty/flat encoder, SIMD/SWAR decoder, zero-copy `BorrowedStr[o]`, lean `Value` DOM.
- **NDJSON / JSONL** (`morph.ndjson`): Line-delimited JSON streaming with SIMD newline scanning.
- **TOML 1.0** (`morph.toml`): Direct serializer (`[table]`, `[[array.of.tables]]`) and single-pass arena decoder.
- **YAML 1.2** (`morph.yaml`): Block & flow mappings/sequences, literal/folded scalars, safe string quoting.
- **CSV / TSV** (`morph.csv`): Single-pass SIMD scanner, precomputed header map, custom delimiters, nested struct flattening.
- **CLI** (`morph.cli`): Direct reflection `--flag=val`, `-vf`, `--no-flag`, arbitrary-depth `--nested.field`, and `usage[T]()`.
- **ENV / `.env`** (`morph.env`): Pure-Mojo `.env` parser + OS env lookup (`APP_SERVER__PORT`) + `to_dotenv`.
- **MessagePack** (`morph.msgpack`): Full binary spec with `as_array=True` and zero-copy `BorrowedStr[o]`.
- **CBOR** (`morph.cbor`): Full RFC 8949 (major types 0..7, float16/32/64, definite & indefinite containers).

Plus layered `ConfigLoader[T]` (`morph.config`), Draft 2020-12 JSON Schema (`morph.schema`),
recursive `Validatable` / `Validator` (`morph.validate`), and zero-roundtrip compile-time
transforms (`morph.transform`).
"""

from .reflect import (
    MorphBase,
    Morphable,
    CopyMorphable,
    MorphOptional,
    is_int_type,
    is_int64_type,
    is_signed_int_type,
    is_unsigned_int_type,
    is_any_int_type,
    is_bool_type,
    is_string_type,
    is_float64_type,
    is_float32_type,
    is_float_type,
    is_scalar_type,
    is_optional_type,
    is_list_type,
    is_dict_type,
    is_set_type,
    is_container_type,
    is_struct_type,
)
from .serde import (
    BorrowedStr,
    RawJson,
    Encoder,
    Decoder,
    MorphSerialize,
    MorphDeserialize,
    Serializable,
    Deserializable,
    encode_value,
    decode_value,
)
from .rename import (
    comptime_rename,
    snake_to_camel,
    camel_to_snake,
    snake_to_pascal,
    snake_to_screaming,
    snake_to_kebab,
    snake_to_screaming_kebab,
    apply_rename,
)
from .format import (
    FormatBackend,
    detect_format,
    read_file_bytes,
    write_file_bytes,
    read_file_text,
    write_file_text,
)
from .json import (
    to_json,
    to_json_bytes,
    to_json_into,
    to_json_file,
    from_json,
    from_json_bytes,
    from_json_borrowed,
    from_json_file,
    try_from_json,
    write,
    read,
    write_flat,
    read_flat,
    Value,
)
from .ndjson import (
    to_ndjson,
    to_ndjson_bytes,
    to_ndjson_file,
    from_ndjson,
    from_ndjson_bytes,
    from_ndjson_borrowed,
    from_ndjson_file,
)
from .toml import (
    to_toml,
    to_toml_bytes,
    to_toml_file,
    from_toml,
    from_toml_bytes,
    from_toml_borrowed,
    try_from_toml,
    from_toml_file,
)
from .yaml import (
    to_yaml,
    to_yaml_bytes,
    to_yaml_file,
    from_yaml,
    from_yaml_bytes,
    from_yaml_borrowed,
    try_from_yaml,
    from_yaml_file,
)
from .csv import (
    csv_header,
    to_csv_row,
    to_csv,
    to_csv_multi,
    to_csv_bytes,
    to_csv_file,
    from_csv_row,
    from_csv,
    from_csv_bytes,
    from_csv_borrowed,
    from_csv_file,
)
from .cli import (
    parse_args,
    parse_args_positional,
    parse_args_nested,
    apply_args,
    usage,
)
from .env import (
    parse_dotenv,
    parse_dotenv_file,
    apply_env,
    apply_env_dict,
    from_env,
    from_env_dict,
    from_dotenv,
    from_dotenv_file,
    to_dotenv,
    to_dotenv_file,
)
from .config import ConfigLoader
from .msgpack import (
    to_msgpack,
    to_msgpack_file,
    from_msgpack,
    from_msgpack_borrowed,
    from_msgpack_file,
)
from .cbor import (
    to_cbor,
    to_cbor_file,
    from_cbor,
    from_cbor_borrowed,
    from_cbor_file,
)
from .schema import json_schema, json_schema_described, MorphSchema
from .validate import (
    ValidationError,
    Validator,
    Validatable,
    validate,
    validate_or_raise,
    check_min,
    check_max,
    check_range,
    check_exclusive_min,
    check_exclusive_max,
    check_min_float,
    check_max_float,
    check_exclusive_min_float,
    check_exclusive_max_float,
    check_non_empty,
    check_min_length,
    check_max_length,
    check_equal,
    check_not_equal,
    check_one_of,
    check_email,
    check_url,
    check_starts_with,
    check_ends_with,
    check_contains,
    check_ascii,
    raise_if_errors,
)
from .transform import (
    FieldInfo,
    FieldDiff,
    field_count,
    fields,
    field_names,
    as_type,
    replace,
    replace_int,
    merge,
    diff,
    struct_equal,
    clone,
)


# ===========================================================================
# Format Auto-Detecting File Helpers
# ===========================================================================


def load_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
](path: String) raises -> T:
    """Load struct ``T`` from disk, auto-detecting format by file extension.

    Supports ``.json``, ``.toml``, ``.yaml``/``.yml``, ``.msgpack``/``.mpk``,
    and ``.cbor``.
    """
    var fmt = detect_format(path)
    if fmt == "json":
        return from_json_file[T, rename, skip_private, default_if_missing, strict](
            path
        )
    if fmt == "toml":
        return from_toml_file[T, rename, skip_private, default_if_missing, strict](
            path
        )
    if fmt == "yaml":
        return from_yaml_file[T, rename, skip_private, default_if_missing, strict](
            path
        )
    if fmt == "msgpack":
        return from_msgpack_file[
            T, rename, skip_private, default_if_missing, strict
        ](path)
    if fmt == "cbor":
        return from_cbor_file[T, rename, skip_private, default_if_missing, strict](
            path
        )
    raise Error(
        "morph.load_file: unsupported extension for '" + path + "' (detected '" + fmt + "')"
    )


def save_file[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
](value: T, path: String) raises:
    """Serialize ``value`` to disk, auto-detecting format by file extension.

    Supports ``.json``, ``.toml``, ``.yaml``/``.yml``, ``.msgpack``/``.mpk``,
    ``.cbor``, and ``.env``.
    """
    var fmt = detect_format(path)
    if fmt == "json":
        to_json_file[T, rename=rename, skip_private=skip_private](value, path)
        return
    if fmt == "toml":
        to_toml_file[T, rename=rename, skip_private=skip_private](value, path)
        return
    if fmt == "yaml":
        to_yaml_file[T, rename=rename, skip_private=skip_private](value, path)
        return
    if fmt == "msgpack":
        to_msgpack_file[T, rename=rename, skip_private=skip_private](value, path)
        return
    if fmt == "cbor":
        to_cbor_file[T, rename=rename, skip_private=skip_private](value, path)
        return
    if fmt == "env":
        to_dotenv_file[T](value, path)
        return
    raise Error(
        "morph.save_file: unsupported extension for '" + path + "' (detected '" + fmt + "')"
    )
