"""Environment variable and ``.env`` file serialization/deserialization via reflection.

Maps struct fields to ``SCREAMING_SNAKE_CASE`` environment keys at compile time
with optional prefix and nested-struct separator (default ``__``).

Example mapping for ``prefix="APP_"``, ``separator="__"``::

    struct Server:
        var host: String   # -> APP_SERVER__HOST
        var port: UInt16   # -> APP_SERVER__PORT

    struct Config:
        var debug: Bool    # -> APP_DEBUG
        var server: Server

Supports:
- Pure-Mojo ``.env`` parser (comments, ``export KEY=VAL``, single/double quotes,
  escape sequences ``\\n``, ``\\r``, ``\\t``, ``\\"``, ``\\\\``, inline comments)
- Direct OS environment lookup via ``std.os.getenv`` (O(fields), zero full-env scan)
- Testable ``Dict[String, String]`` overlays via ``apply_env_dict`` / ``from_env_dict``
- ``to_dotenv`` emitter for generating ``.env`` files from structs

Usage::

    from morph.env import from_env, from_dotenv, parse_dotenv

    var cfg = from_env[AppConfig, prefix="APP_"]()
"""

from std.collections import Dict, List
from std.os import getenv
from std.builtin.rebind import downcast, rebind

from morph._internal.writer import ByteWriter
from morph.reflect import Morphable, is_private_name, is_struct_type
from morph.rename import comptime_rename
from morph.cli import _CliFieldParse, _is_nested_cli_struct
from morph.csv import _CsvCellEmit
from morph.format import read_file_text, write_file_text


# ===========================================================================
# Pure-Mojo .env Parser
# ===========================================================================


@always_inline
def _is_env_ws(b: UInt8) -> Bool:
    return b == 0x20 or b == 0x09


def parse_dotenv(content: String) raises -> Dict[String, String]:
    """Parse ``.env`` file content into a ``Dict[String, String]``.

    Handles:
    - Blank lines and ``#`` comment lines
    - Optional leading ``export `` keyword
    - Unquoted values (with trailing whitespace and inline `` # comment`` stripped)
    - Single-quoted literal values (``'...'``)
    - Double-quoted escaped values (``"..."`` supporting ``\\n``, ``\\r``, ``\\t``, ``\\"``, ``\\\\``)
    """
    var out = Dict[String, String]()
    var data = content.as_bytes()
    var n = len(data)
    var pos = 0

    # Skip optional UTF-8 BOM
    if n >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF:
        pos = 3

    while pos < n:
        # Skip horizontal whitespace and empty lines
        while pos < n and (
            _is_env_ws(data[pos]) or data[pos] == 0x0A or data[pos] == 0x0D
        ):
            pos += 1
        if pos >= n:
            break

        # Comment line
        if data[pos] == 0x23:  # '#'
            while pos < n and data[pos] != 0x0A:
                pos += 1
            continue

        # Optional leading `export `
        if (
            pos + 7 <= n
            and data[pos] == 0x65
            and data[pos + 1] == 0x78
            and data[pos + 2] == 0x70
            and data[pos + 3] == 0x6F
            and data[pos + 4] == 0x72
            and data[pos + 5] == 0x74
            and _is_env_ws(data[pos + 6])
        ):
            pos += 7
            while pos < n and _is_env_ws(data[pos]):
                pos += 1

        # Read key up to '=' or newline
        var kstart = pos
        while pos < n and data[pos] != 0x3D and data[pos] != 0x0A and data[pos] != 0x0D:
            pos += 1
        if pos >= n or data[pos] != 0x3D:
            # Skip malformed or empty line without '='
            while pos < n and data[pos] != 0x0A:
                pos += 1
            continue

        var kend = pos
        while kend > kstart and _is_env_ws(data[kend - 1]):
            kend -= 1
        var key = String(
            unsafe_from_utf8=Span(
                unsafe_ptr=data.unsafe_ptr().unsafe_offset(kstart),
                length=kend - kstart,
            )
        )

        # Skip '=' and horizontal whitespace
        pos += 1
        while pos < n and _is_env_ws(data[pos]):
            pos += 1

        var val: String
        if pos < n and data[pos] == 0x22:  # '"' double-quoted
            pos += 1
            var w = ByteWriter(capacity=64)
            var closed = False
            while pos < n:
                var ch = data[pos]
                if ch == 0x5C and pos + 1 < n:  # '\\'
                    var nxt = data[pos + 1]
                    if nxt == 0x6E:  # \n
                        w.write_byte(0x0A)
                    elif nxt == 0x72:  # \r
                        w.write_byte(0x0D)
                    elif nxt == 0x74:  # \t
                        w.write_byte(0x09)
                    elif nxt == 0x22:  # \"
                        w.write_byte(0x22)
                    elif nxt == 0x5C:  # \\
                        w.write_byte(0x5C)
                    else:
                        w.write_byte(0x5C)
                        w.write_byte(nxt)
                    pos += 2
                elif ch == 0x22:
                    pos += 1
                    closed = True
                    break
                else:
                    w.write_byte(ch)
                    pos += 1
            if not closed:
                raise Error("morph.env: unterminated double-quoted value for " + key)
            val = w^.finish_string()
            # Consume rest of line
            while pos < n and data[pos] != 0x0A:
                pos += 1
        elif pos < n and data[pos] == 0x27:  # "'" single-quoted literal
            pos += 1
            var vstart = pos
            while pos < n and data[pos] != 0x27:
                pos += 1
            if pos >= n:
                raise Error("morph.env: unterminated single-quoted value for " + key)
            val = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=data.unsafe_ptr().unsafe_offset(vstart),
                    length=pos - vstart,
                )
            )
            pos += 1
            while pos < n and data[pos] != 0x0A:
                pos += 1
        else:
            # Unquoted value: up to newline or inline ` #`
            var vstart = pos
            while pos < n and data[pos] != 0x0A and data[pos] != 0x0D:
                if data[pos] == 0x23 and pos > vstart and _is_env_ws(data[pos - 1]):
                    break
                pos += 1
            var vend = pos
            while vend > vstart and _is_env_ws(data[vend - 1]):
                vend -= 1
            val = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=data.unsafe_ptr().unsafe_offset(vstart),
                    length=vend - vstart,
                )
            )
            while pos < n and data[pos] != 0x0A:
                pos += 1

        if key.byte_length() > 0:
            out[key^] = val^

    return out^


def parse_dotenv_file(path: String) raises -> Dict[String, String]:
    """Read and parse a ``.env`` file from disk."""
    return parse_dotenv(read_file_text(path))


# ===========================================================================
# Direct Reflection Overlay from Dict or OS Environment
# ===========================================================================


def _apply_env_dict_impl[
    T: AnyType,
    separator: StaticString,
](mut target: T, vars: Dict[String, String], cur_prefix: String) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime ft = types[i]
            var full_key = cur_prefix + String(env_seg)
            ref field = reflect[T].field_ref[i](target)

            comptime if _is_nested_cli_struct[ft]():
                _apply_env_dict_impl[ft, separator](
                    rebind[ft](field), vars, full_key + String(separator)
                )
            else:
                if full_key in vars:
                    var raw = vars[full_key]
                    comptime if conforms_to(ft, _CliFieldParse):
                        rebind[downcast[ft, _CliFieldParse]](
                            field
                        )._cli_apply_str(raw, False)
                    else:
                        raise Error(
                            "morph.env: unsupported field type for key '"
                            + full_key
                            + "'"
                        )


def _apply_os_env_impl[
    T: AnyType,
    separator: StaticString,
](mut target: T, cur_prefix: String) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime ft = types[i]
            var full_key = cur_prefix + String(env_seg)
            ref field = reflect[T].field_ref[i](target)

            comptime if _is_nested_cli_struct[ft]():
                _apply_os_env_impl[ft, separator](
                    rebind[ft](field), full_key + String(separator)
                )
            else:
                var raw = getenv(full_key)
                if raw.byte_length() > 0:
                    comptime if conforms_to(ft, _CliFieldParse):
                        rebind[downcast[ft, _CliFieldParse]](
                            field
                        )._cli_apply_str(raw, False)
                    else:
                        raise Error(
                            "morph.env: unsupported field type for key '"
                            + full_key
                            + "'"
                        )


def apply_env_dict[
    T: AnyType,
    prefix: StaticString = "",
    separator: StaticString = "__",
](mut target: T, vars: Dict[String, String]) raises:
    """Apply environment key/value pairs from ``vars`` directly onto ``target``."""
    _apply_env_dict_impl[T, separator](target, vars, String(prefix))


def apply_env[
    T: AnyType,
    prefix: StaticString = "",
    separator: StaticString = "__",
](mut target: T) raises:
    """Apply process environment variables directly onto ``target``."""
    _apply_os_env_impl[T, separator](target, String(prefix))


def from_env_dict[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](vars: Dict[String, String]) raises -> T:
    """Construct ``T`` from defaults overlaid with ``vars``."""
    var result = T()
    apply_env_dict[T, prefix, separator](result, vars)
    return result^


def from_env[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
]() raises -> T:
    """Construct ``T`` from defaults overlaid with process environment variables."""
    var result = T()
    apply_env[T, prefix, separator](result)
    return result^


def from_dotenv[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](content: String) raises -> T:
    """Parse ``.env`` text and overlay matching keys onto ``T()``."""
    var vars = parse_dotenv(content)
    return from_env_dict[T, prefix, separator](vars)


def from_dotenv_file[
    T: Morphable,
    prefix: StaticString = "",
    separator: StaticString = "__",
](path: String) raises -> T:
    """Read a ``.env`` file from disk and overlay matching keys onto ``T()``."""
    var vars = parse_dotenv_file(path)
    return from_env_dict[T, prefix, separator](vars)


# ===========================================================================
# .env Emitter (to_dotenv)
# ===========================================================================


def _write_dotenv_val(mut w: ByteWriter, val: String):
    var b = val.as_bytes()
    var needs_quote = False
    for i in range(len(b)):
        var c = b[i]
        if (
            c == 0x20
            or c == 0x09
            or c == 0x0A
            or c == 0x0D
            or c == 0x23
            or c == 0x22
            or c == 0x27
            or c == 0x5C
        ):
            needs_quote = True
            break
    if needs_quote:
        w.write_json_string(b)
    else:
        w.write_bytes(b)


def _write_dotenv_struct[
    T: AnyType, separator: StaticString
](value: T, mut w: ByteWriter, cur_prefix: String) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime env_seg = comptime_rename[fname, "SCREAMING_SNAKE_CASE"]
            comptime ft = types[i]
            var full_key = cur_prefix + String(env_seg)
            ref field = reflect[T].field_ref[i](value)

            comptime if _is_nested_cli_struct[ft]():
                _write_dotenv_struct[ft, separator](
                    rebind[ft](field), w, full_key + String(separator)
                )
            elif conforms_to(ft, _CsvCellEmit):
                var cell = ByteWriter(capacity=64)
                rebind[downcast[ft, _CsvCellEmit]](field)._write_csv_cell(
                    cell, 0x2C
                )
                var val_str = cell^.finish_string()
                w.write_str(full_key)
                w.write_byte(0x3D)
                _write_dotenv_val(w, val_str)
                w.write_byte(0x0A)


def to_dotenv[
    T: AnyType,
    prefix: StaticString = "",
    separator: StaticString = "__",
](value: T) raises -> String:
    """Serialize a struct to ``.env`` ``KEY=VALUE`` lines."""
    var w = ByteWriter(capacity=256)
    _write_dotenv_struct[T, separator](value, w, String(prefix))
    return w^.finish_string()


def to_dotenv_file[
    T: AnyType,
    prefix: StaticString = "",
    separator: StaticString = "__",
](value: T, path: String) raises:
    """Serialize a struct to a ``.env`` file on disk."""
    write_file_text(path, to_dotenv[T, prefix, separator](value))
