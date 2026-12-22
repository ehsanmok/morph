"""Ergonomic one-line prelude re-exporting the most common ``morph`` APIs.

Usage::

    from morph.prelude import (
        to_json, from_json,
        to_toml, from_toml,
        to_yaml, from_yaml,
        to_msgpack, from_msgpack,
        to_cbor, from_cbor,
        ConfigLoader, BorrowedStr, Validatable, Validator,
    )
"""

from .reflect import MorphBase, Morphable, CopyMorphable
from .serde import (
    BorrowedStr,
    RawJson,
    Encoder,
    Decoder,
    MorphSerialize,
    MorphDeserialize,
    Serializable,
    Deserializable,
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
    from_toml_file,
)
from .yaml import (
    to_yaml,
    to_yaml_bytes,
    to_yaml_file,
    from_yaml,
    from_yaml_bytes,
    from_yaml_borrowed,
    from_yaml_file,
)
from .csv import (
    csv_header,
    to_csv,
    to_csv_row,
    to_csv_multi,
    to_csv_file,
    from_csv,
    from_csv_row,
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
    from_dotenv,
    from_dotenv_file,
    from_env,
    from_env_dict,
    to_dotenv,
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
from .schema import json_schema, json_schema_described
from .validate import (
    ValidationError,
    Validator,
    Validatable,
    validate,
    validate_or_raise,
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
