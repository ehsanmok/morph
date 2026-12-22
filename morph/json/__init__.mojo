"""High-performance direct streaming JSON serialization and deserialization.

Supports:
- Direct struct-to-bytes and bytes-to-struct reflection (no intermediate DOM)
- Zero-boilerplate structs (no `Defaultable` required unless `default_if_missing=True`)
- Zero-copy `BorrowedStr[o]` decoding via `from_json_borrowed`
- Direct streaming `pretty=True` indentation, `rename`, `skip_private`,
  `omit_none`, `add_type`, `as_array`, `strict`, `no_optionals`, `write_flat`/`read_flat`
- Dynamic `Value` DOM (`loads` / `dumps`) for raw JSON passthrough
"""

from .writer import (
    JsonEncoder,
    to_json,
    to_json_bytes,
    to_json_into,
    to_json_file,
    write,
    write_flat,
)
from .reader import (
    JsonDecoder,
    from_json,
    from_json_bytes,
    from_json_borrowed,
    from_json_file,
    try_from_json,
    read,
    read_flat,
)
from .value import (
    Value,
    loads,
    loads_bytes,
    dumps,
    escape_string,
    get_string,
    get_int,
    get_bool,
    get_float,
)
