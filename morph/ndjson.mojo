"""Streaming NDJSON / JSONL (Newline-Delimited JSON) serialization & deserialization.

Encodes a sequence of structs into one reusable `ByteWriter` buffer (one compact
JSON object per line) and decodes line-by-line with SIMD newline scanning and
optional zero-copy `BorrowedStr[o]` string views.
"""

from std.bit import count_trailing_zeros
from std.collections import List
from std.memory.unsafe import pack_bits
from std.sys import simd_byte_width

from morph.format import read_file_bytes, write_file_bytes
from morph.json.reader import from_json_borrowed
from morph.json.writer import JsonEncoder, to_json_into
from morph.reflect import MorphBase

comptime _BLOCK: Int = simd_byte_width()


@always_inline
def _find_newline(data: Span[UInt8, _], start: Int) -> Int:
    """SIMD scan for the next `'\\n'` starting at `start`; returns `len(data)` if none."""
    var n = len(data)
    var ptr = data.unsafe_ptr()
    var p = start
    var nl = SIMD[DType.uint8, _BLOCK](0x0A)
    while p + _BLOCK <= n:
        var chunk = ptr.unsafe_load[width=_BLOCK](p)
        var mask = Int(pack_bits(chunk.eq(nl)))
        if mask != 0:
            return p + Int(count_trailing_zeros(UInt64(mask)))
        p += _BLOCK
    while p < n:
        if ptr.unsafe_offset(p)[] == 0x0A:
            return p
        p += 1
    return n


def to_ndjson_bytes[
    T: Copyable & MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](items: List[T]) raises -> List[UInt8]:
    """Serialize a `List[T]` to NDJSON bytes using a single pre-sized buffer."""
    var enc = JsonEncoder[False](capacity=len(items) * 64 + 64)
    for i in range(len(items)):
        to_json_into[
            T, False, rename, skip_private, omit_none, add_type, as_array
        ](enc, items[i])
        enc.w.write_byte(0x0A)
    return enc^.finish()


def to_ndjson[
    T: Copyable & MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](items: List[T]) raises -> String:
    """Serialize a `List[T]` to a newline-delimited JSON string."""
    var enc = JsonEncoder[False](capacity=len(items) * 64 + 64)
    for i in range(len(items)):
        to_json_into[
            T, False, rename, skip_private, omit_none, add_type, as_array
        ](enc, items[i])
        enc.w.write_byte(0x0A)
    return enc^.finish_string()


def from_ndjson_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](data: Span[UInt8, o]) raises -> List[T]:
    """Decode NDJSON bytes into `List[T]`, borrowing clean `BorrowedStr[o]` fields zero-copy."""
    var out = List[T]()
    var n = len(data)
    var pos = 0
    var line_no = 0
    while pos < n:
        var end = _find_newline(data, pos)
        var line_end = end
        if line_end > pos and data[line_end - 1] == 0x0D:
            line_end -= 1
        # Skip leading/trailing whitespace to ignore blank lines
        var s = pos
        while s < line_end and (data[s] == 0x20 or data[s] == 0x09):
            s += 1
        line_no += 1
        if s < line_end:
            try:
                var item = from_json_borrowed[
                    T,
                    o,
                    rename=rename,
                    skip_private=skip_private,
                    default_if_missing=default_if_missing,
                    strict=strict,
                    no_optionals=no_optionals,
                ](data[s:line_end])
                out.append(item^)
            except e:
                raise Error("NDJSON line " + String(line_no) + ": " + String(e))
        pos = end + 1 if end < n else n
    return out^


def from_ndjson_bytes[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](data: Span[UInt8, _]) raises -> List[T]:
    """Decode UTF-8 NDJSON bytes into `List[T]`."""
    return from_ndjson_borrowed[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=no_optionals,
    ](data)


def from_ndjson[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](ndjson_str: String) raises -> List[T]:
    """Decode a newline-delimited JSON string into `List[T]`."""
    return from_ndjson_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=no_optionals,
    ](ndjson_str.as_bytes())


def to_ndjson_file[
    T: Copyable & MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](items: List[T], path: String) raises:
    """Write `items` as NDJSON to `path`."""
    var bytes = to_ndjson_bytes[T, rename, skip_private, omit_none](items)
    write_file_bytes(path, bytes)


def from_ndjson_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
](path: String) raises -> List[T]:
    """Read and decode an NDJSON file at `path` into `List[T]`."""
    var bytes = read_file_bytes(path)
    return from_ndjson_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](bytes)
