"""Draft 2020-12 JSON Schema generation from Mojo struct types via reflection.

Uses retroactive ``MorphSchema`` conformances on primitives and containers
(``SIMD``, ``Bool``, ``String``, ``BorrowedStr``, ``List``, ``Optional``,
``Dict``, ``Set``) and writes directly into a single ``ByteWriter``.

Features:
- Draft 2020-12 ``$schema`` declaration
- Exact integer bounds for fixed-width integers (``Int8..64``, ``UInt8..64``)
- ``Dict[String, V]`` -> ``{"type":"object","additionalProperties":<V>}``
- ``Set[E]`` -> ``{"type":"array","uniqueItems":true,"items":<E>}``
- ``Optional[T]`` -> ``{"anyOf":[<T>,{"type":"null"}]}`` (excluded from ``required``)
- Arbitrary nested structs with ``strict=True`` (``additionalProperties: false``)
- Compile-time key renaming (``camelCase``, ``PascalCase``, ``kebab-case``, etc.)
- Pretty-printed output (``pretty=True``) and per-field descriptions/deprecation

Usage::

    from morph.schema import json_schema

    @fieldwise_init
    struct Server(Copyable, Movable):
        var host: String
        var port: UInt16
        var tls: Optional[Bool]

    print(json_schema[Server, title="Server", strict=True, pretty=True]())
"""

from std.collections import Dict, List, Optional, Set
from std.builtin.rebind import downcast, rebind

from morph._internal.writer import ByteWriter
from morph.reflect import (
    is_optional_type,
    is_private_name,
    is_struct_type,
)
from morph.rename import comptime_rename
from morph.serde import BorrowedStr
from morph.json.value import loads, dumps


# ===========================================================================
# Retroactive MorphSchema trait
# ===========================================================================


trait MorphSchema:
    """Emit a Draft 2020-12 JSON Schema fragment directly into a ``ByteWriter``."""

    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        ...


__extension SIMD(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                w.write_comptime_bytes['{"type":"boolean"}']()
            elif Self.dtype == DType.int8:
                w.write_comptime_bytes[
                    '{"type":"integer","minimum":-128,"maximum":127}'
                ]()
            elif Self.dtype == DType.int16:
                w.write_comptime_bytes[
                    '{"type":"integer","minimum":-32768,"maximum":32767}'
                ]()
            elif Self.dtype == DType.int32:
                w.write_comptime_bytes[
                    '{"type":"integer","minimum":-2147483648,"maximum":2147483647}'
                ]()
            elif Self.dtype == DType.uint8:
                w.write_comptime_bytes[
                    '{"type":"integer","minimum":0,"maximum":255}'
                ]()
            elif Self.dtype == DType.uint16:
                w.write_comptime_bytes[
                    '{"type":"integer","minimum":0,"maximum":65535}'
                ]()
            elif Self.dtype == DType.uint32:
                w.write_comptime_bytes[
                    '{"type":"integer","minimum":0,"maximum":4294967295}'
                ]()
            elif Self.dtype == DType.uint64 or Self.dtype == DType.uint:
                w.write_comptime_bytes['{"type":"integer","minimum":0}']()
            elif (
                Self.dtype == DType.int64
                or Self.dtype == DType.int
            ):
                w.write_comptime_bytes['{"type":"integer"}']()
            elif (
                Self.dtype == DType.float64
                or Self.dtype == DType.float32
                or Self.dtype == DType.float16
            ):
                w.write_comptime_bytes['{"type":"number"}']()
            else:
                w.write_comptime_bytes['{"type":"number"}']()
        else:
            w.write_comptime_bytes['{"type":"array","minItems":']()
            w.write_int(Int64(Int(Self.length)))
            w.write_comptime_bytes[',"maxItems":']()
            w.write_int(Int64(Int(Self.length)))
            w.write_comptime_bytes[',"items":']()
            Scalar[Self.dtype].write_schema[rename, skip_private, strict](w)
            w.write_byte(0x7D)


__extension Bool(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        w.write_comptime_bytes['{"type":"boolean"}']()


__extension String(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        w.write_comptime_bytes['{"type":"string"}']()


__extension BorrowedStr(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        w.write_comptime_bytes['{"type":"string"}']()


__extension List(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        w.write_comptime_bytes['{"type":"array","items":']()
        _write_type_schema[Self.T, rename, skip_private, strict](w)
        w.write_byte(0x7D)


__extension Set(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        w.write_comptime_bytes['{"type":"array","uniqueItems":true,"items":']()
        _write_type_schema[Self.T, rename, skip_private, strict](w)
        w.write_byte(0x7D)


__extension Optional(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        comptime if Self.T == String or Self.T == StaticString:
            w.write_comptime_bytes['{"type":["string","null"]}']()
        elif Self.T == Bool:
            w.write_comptime_bytes['{"type":["boolean","null"]}']()
        elif (
            Self.T == Int
            or Self.T == Int64
            or Self.T == Int32
            or Self.T == Int16
            or Self.T == Int8
            or Self.T == UInt
            or Self.T == UInt64
            or Self.T == UInt32
            or Self.T == UInt16
            or Self.T == UInt8
        ):
            w.write_comptime_bytes['{"type":["integer","null"]}']()
        elif Self.T == Float64 or Self.T == Float32 or Self.T == Float16:
            w.write_comptime_bytes['{"type":["number","null"]}']()
        else:
            w.write_comptime_bytes['{"anyOf":[']()
            _write_type_schema[Self.T, rename, skip_private, strict](w)
            w.write_comptime_bytes[',{"type":"null"}]}']()


__extension Dict(MorphSchema):
    @staticmethod
    def write_schema[
        rename: StaticString,
        skip_private: Bool,
        strict: Bool,
    ](mut w: ByteWriter):
        w.write_comptime_bytes['{"type":"object","additionalProperties":']()
        _write_type_schema[Self.V, rename, skip_private, strict](w)
        w.write_byte(0x7D)


# ===========================================================================
# Recursive Schema Writers
# ===========================================================================


def _write_type_schema[
    T: AnyType,
    rename: StaticString,
    skip_private: Bool,
    strict: Bool,
](mut w: ByteWriter):
    comptime if conforms_to(T, MorphSchema):
        downcast[T, MorphSchema].write_schema[rename, skip_private, strict](w)
    elif is_struct_type[T]():
        _write_struct_schema[T, rename, skip_private, strict, "", False](w)
    else:
        w.write_comptime_bytes["{}"]()


def _write_struct_schema[
    T: AnyType,
    rename: StaticString,
    skip_private: Bool,
    strict: Bool,
    title: StaticString,
    include_dialect: Bool,
](mut w: ByteWriter):
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    w.write_byte(0x7B)  # '{'
    comptime if include_dialect:
        w.write_comptime_bytes[
            '"$schema":"https://json-schema.org/draft/2020-12/schema",'
        ]()
    comptime if title != "":
        w.write_comptime_bytes['"title":']()
        w.write_json_string(title.as_bytes())
        w.write_byte(0x2C)

    w.write_comptime_bytes['"type":"object","properties":{']()
    var first = True
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime if not (skip_private and is_private_name[fname]()):
            if not first:
                w.write_byte(0x2C)
            first = False
            comptime wire = comptime_rename[fname, rename]
            w.write_json_string(wire.as_bytes())
            w.write_byte(0x3A)
            _write_type_schema[types[idx], rename, skip_private, strict](w)
    w.write_byte(0x7D)  # '}'

    # Collect required fields (all non-Optional non-skipped fields)
    var has_req = False
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime if not (
            (skip_private and is_private_name[fname]())
            or is_optional_type[types[idx]]()
        ):
            if not has_req:
                w.write_comptime_bytes[',"required":[']()
                has_req = True
            else:
                w.write_byte(0x2C)
            comptime wire = comptime_rename[fname, rename]
            w.write_json_string(wire.as_bytes())
    if has_req:
        w.write_byte(0x5D)  # ']'

    comptime if strict:
        w.write_comptime_bytes[',"additionalProperties":false']()

    w.write_byte(0x7D)  # '}'


# ===========================================================================
# Public API
# ===========================================================================


def json_schema[
    T: AnyType,
    rename: StaticString = "none",
    title: StaticString = "",
    skip_private: Bool = False,
    strict: Bool = False,
    include_dialect: Bool = False,
    pretty: Bool = False,
]() raises -> String:
    """Generate a Draft 2020-12 JSON Schema string for struct type ``T``.

    Parameters:
        T: The struct type to inspect via compile-time reflection.
        rename: Key renaming strategy (``"none"``, ``"camelCase"``, etc.).
        title: Optional schema ``"title"`` annotation.
        skip_private: Exclude fields whose names begin with ``_``.
        strict: Emit ``"additionalProperties": false`` on object schemas.
        include_dialect: Emit ``"$schema": "https://json-schema.org/draft/2020-12/schema"``.
        pretty: Indent the emitted JSON Schema with 2-space formatting.
    """
    var w = ByteWriter(capacity=512)
    _write_struct_schema[
        T, rename, skip_private, strict, title, include_dialect
    ](w)
    var compact = w^.finish_string()
    comptime if pretty:
        return dumps(loads(compact), indent="  ")
    return compact^


def json_schema_described[
    T: AnyType,
    rename: StaticString = "none",
    title: StaticString = "",
    skip_private: Bool = False,
    strict: Bool = False,
    include_dialect: Bool = False,
    pretty: Bool = False,
](descriptions: Dict[String, String]) raises -> String:
    """Generate a Draft 2020-12 JSON Schema enriched with per-field descriptions.

    Pass field names -> description text in ``descriptions``. A special
    ``"_deprecated"`` key holding comma-separated field names marks those
    properties with ``"deprecated": true``.
    """
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    var deprecated_list = String("")
    if "_deprecated" in descriptions:
        deprecated_list = descriptions["_deprecated"]

    var w = ByteWriter(capacity=512)
    w.write_byte(0x7B)
    comptime if include_dialect:
        w.write_comptime_bytes[
            '"$schema":"https://json-schema.org/draft/2020-12/schema",'
        ]()
    comptime if title != "":
        w.write_comptime_bytes['"title":']()
        w.write_json_string(title.as_bytes())
        w.write_byte(0x2C)

    w.write_comptime_bytes['"type":"object","properties":{']()
    var first = True
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime if not (skip_private and is_private_name[fname]()):
            if not first:
                w.write_byte(0x2C)
            first = False
            comptime wire = comptime_rename[fname, rename]
            w.write_json_string(wire.as_bytes())
            w.write_byte(0x3A)

            var raw_name = String(fname)
            var has_desc = raw_name in descriptions
            var is_dep = _contains_word(deprecated_list, raw_name)
            if has_desc or is_dep:
                var sub = ByteWriter(capacity=128)
                _write_type_schema[types[idx], rename, skip_private, strict](sub)
                var sub_bytes = sub^.finish()
                # Strip trailing '}' and append description/deprecated
                if len(sub_bytes) > 0 and sub_bytes[len(sub_bytes) - 1] == 0x7D:
                    w.write_bytes(
                        Span(
                            unsafe_ptr=sub_bytes.unsafe_ptr(),
                            length=len(sub_bytes) - 1,
                        )
                    )
                    if has_desc:
                        w.write_comptime_bytes[',"description":']()
                        w.write_json_string(descriptions[raw_name].as_bytes())
                    if is_dep:
                        w.write_comptime_bytes[',"deprecated":true']()
                    w.write_byte(0x7D)
                else:
                    w.write_bytes(Span(sub_bytes))
            else:
                _write_type_schema[types[idx], rename, skip_private, strict](w)

    w.write_byte(0x7D)

    var has_req = False
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime if not (
            (skip_private and is_private_name[fname]())
            or is_optional_type[types[idx]]()
        ):
            if not has_req:
                w.write_comptime_bytes[',"required":[']()
                has_req = True
            else:
                w.write_byte(0x2C)
            comptime wire = comptime_rename[fname, rename]
            w.write_json_string(wire.as_bytes())
    if has_req:
        w.write_byte(0x5D)

    comptime if strict:
        w.write_comptime_bytes[',"additionalProperties":false']()

    w.write_byte(0x7D)
    var compact = w^.finish_string()
    comptime if pretty:
        return dumps(loads(compact), indent="  ")
    return compact^


def _contains_word(csv: String, word: String) -> Bool:
    """Check if ``word`` appears in a comma-separated string."""
    if csv.byte_length() == 0:
        return False
    var data = csv.as_bytes()
    var w = word.as_bytes()
    var start = 0
    for i in range(len(data) + 1):
        if i == len(data) or data[i] == 0x2C:
            var seg_len = i - start
            if seg_len == len(w):
                var found = True
                for j in range(seg_len):
                    if data[start + j] != w[j]:
                        found = False
                        break
                if found:
                    return True
            start = i + 1
    return False
