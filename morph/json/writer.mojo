"""High-performance direct streaming JSON serializer.

Streams reflected Mojo structs straight into a single `ByteWriter` buffer:
- Comptime-baked key framing prefixes (`{"firstName":`, `,"age":`) with
  unrolled 64-bit word stores and zero runtime rename allocations.
- Comptime-batched `ensure()` budgets over contiguous runs of prefixes and
  fixed-width scalars so the hot loop does almost zero bounds checks.
- Direct streaming `pretty=True` indentation (no DOM re-parse).
- Direct streaming `write_flat` for embedded nested structs.
- Full support for every scalar width, SIMD vectors, `List[T]`, `Optional[T]`,
  `Dict[String, T]`, `Set[T]`, `BorrowedStr[o]`, `RawJson[o]`, `Value`,
  and custom `MorphSerialize` / `Serializable` types.
"""

from std.builtin.rebind import downcast, rebind
from std.collections import List

from morph._internal.writer import ByteWriter
from morph.format import write_file_bytes, write_file_text
from morph.reflect import (
    MorphOptional,
    is_container_type,
    is_private_name,
    is_scalar_type,
    scalar_max_bytes,
)
from morph.rename import comptime_rename
from morph.serde import (
    Encoder,
    MorphSerialize,
    RawJson,
    Serializable,
    _MorphEmit,
    encode_value,
)
from morph.json.value import Value


# ===========================================================================
# JsonEncoder (implements format-agnostic `Encoder` over `ByteWriter`)
# ===========================================================================


struct JsonEncoder[pretty: Bool = False, indent_size: Int = 2](
    Encoder, Movable
):
    """Streaming JSON `Encoder` writing directly into an owned `ByteWriter`."""

    var w: ByteWriter
    var depth: Int

    def __init__(out self, *, capacity: Int = 256):
        self.w = ByteWriter(capacity=capacity)
        self.depth = 0

    def __init__(out self, var buf: List[UInt8]):
        self.w = ByteWriter(buf^)
        self.depth = 0

    @always_inline
    def _newline_indent(mut self):
        comptime if Self.pretty:
            self.w.write_byte(0x0A)
            self.w.write_spaces(self.depth * Self.indent_size)

    @always_inline
    def encode_null(mut self) raises:
        self.w.write_null()

    @always_inline
    def encode_bool(mut self, v: Bool) raises:
        self.w.write_bool(v)

    @always_inline
    def encode_int(mut self, v: Int64) raises:
        self.w.write_int(v)

    @always_inline
    def encode_uint(mut self, v: UInt64) raises:
        self.w.write_uint(v)

    @always_inline
    def encode_float(mut self, v: Float64) raises:
        self.w.write_float(v)

    @always_inline
    def encode_float32(mut self, v: Float32) raises:
        self.w.write_float(Float64(v))

    @always_inline
    def encode_str(mut self, data: Span[UInt8, _]) raises:
        self.w.write_json_string(data)

    @always_inline
    def encode_bytes(mut self, data: Span[UInt8, _]) raises:
        self.w.write_byte(0x5B)
        for i in range(len(data)):
            if i > 0:
                self.w.write_byte(0x2C)
            self.w.write_uint(UInt64(data[i]))
        self.w.write_byte(0x5D)

    @always_inline
    def encode_seq_begin(mut self, count: Int) raises:
        self.w.write_byte(0x5B)
        comptime if Self.pretty:
            self.depth += 1

    @always_inline
    def encode_seq_elem(mut self, first: Bool) raises:
        if not first:
            self.w.write_byte(0x2C)
        comptime if Self.pretty:
            self._newline_indent()

    @always_inline
    def encode_seq_end(mut self, empty: Bool) raises:
        comptime if Self.pretty:
            self.depth -= 1
            if not empty:
                self._newline_indent()
        self.w.write_byte(0x5D)

    @always_inline
    def encode_map_begin(mut self, count: Int) raises:
        self.w.write_byte(0x7B)
        comptime if Self.pretty:
            self.depth += 1

    @always_inline
    def encode_map_key(mut self, key: Span[UInt8, _], first: Bool) raises:
        if not first:
            self.w.write_byte(0x2C)
        comptime if Self.pretty:
            self._newline_indent()
        self.w.write_json_string(key)
        comptime if Self.pretty:
            self.w.write_comptime_bytes[": "]()
        else:
            self.w.write_byte(0x3A)

    @always_inline
    def encode_map_end(mut self, empty: Bool) raises:
        comptime if Self.pretty:
            self.depth -= 1
            if not empty:
                self._newline_indent()
        self.w.write_byte(0x7D)

    @always_inline
    def encode_raw(mut self, data: Span[UInt8, _]) raises:
        self.w.write_bytes(data)

    def finish(deinit self) -> List[UInt8]:
        return self.w^.finish()

    def finish_string(deinit self) -> String:
        return self.w^.finish_string()


# ===========================================================================
# Ultra-hot compact struct emitter (comptime-baked prefixes + batched ensure)
# ===========================================================================


@always_inline
def _write_scalar_unchecked[T: AnyType](mut w: ByteWriter, value: T):
    comptime if T == Bool:
        w._write_bool_unchecked(rebind[Bool](value))
    elif T == Int:
        w._write_int_unchecked(Int64(rebind[Int](value)))
    elif T == Int64:
        w._write_int_unchecked(rebind[Int64](value))
    elif T == Int32:
        w._write_int_unchecked(Int64(rebind[Int32](value)))
    elif T == Int16:
        w._write_int_unchecked(Int64(rebind[Int16](value)))
    elif T == Int8:
        w._write_int_unchecked(Int64(rebind[Int8](value)))
    elif T == UInt64:
        w._write_uint_unchecked(rebind[UInt64](value))
    elif T == UInt:
        w._write_uint_unchecked(UInt64(rebind[UInt](value)))
    elif T == UInt32:
        w._write_uint_unchecked(UInt64(rebind[UInt32](value)))
    elif T == UInt16:
        w._write_uint_unchecked(UInt64(rebind[UInt16](value)))
    elif T == UInt8:
        w._write_uint_unchecked(UInt64(rebind[UInt8](value)))
    elif T == Float64:
        w._write_float_unchecked(rebind[Float64](value))
    elif T == Float32:
        w._write_float_unchecked(Float64(rebind[Float32](value)))
    elif T == Float16:
        w._write_float_unchecked(Float64(rebind[Float16](value)))


def _run_budget[
    T: AnyType, start: Int, rename: StaticString
]() -> Int:
    """Comptime headroom budget for a contiguous run of prefixes + fixed scalars."""
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()
    var total = 0
    comptime for idx in range(start, count):
        comptime key = comptime_rename[names[idx], rename]
        # `{"` / `,"` (2) + key + `":` (2)
        total += key.byte_length() + 4
        comptime sb = scalar_max_bytes[types[idx]]()
        comptime if sb > 0:
            total += sb
            comptime if idx == count - 1:
                total += 1  # closing `}`
        else:
            return total
    return total


@always_inline
def _ser_compact_fast[
    T: AnyType,
    rename: StaticString,
](mut enc: JsonEncoder[False], value: T) raises:
    """Fast compact JSON path with comptime framing and batched ensure."""
    comptime if T == String:
        enc.w.write_json_string(rebind[String](value).as_bytes())
    elif T == StaticString:
        enc.w.write_json_string(rebind[StaticString](value).as_bytes())
    elif scalar_max_bytes[T]() > 0:
        enc.w.ensure(scalar_max_bytes[T]())
        _write_scalar_unchecked[T](enc.w, value)
    elif conforms_to(T, MorphSerialize):
        rebind[downcast[T, MorphSerialize]](value).morph_serialize(enc)
    elif conforms_to(T, Serializable):
        var raw = rebind[downcast[T, Serializable]](value).serialize()
        enc.w.write_bytes(raw.as_bytes())
    elif conforms_to(T, _MorphEmit):
        rebind[downcast[T, _MorphEmit]](value)._morph_emit[
            JsonEncoder[False], rename, False, False, False, False
        ](enc)
    elif reflect[T].is_struct():
        _ser_struct_compact_fast[T, rename](enc, value)
    else:
        comptime assert False, (
            "morph.json: unsupported type for serialization: "
            + reflect[T].name()
        )


@always_inline
def _ser_struct_compact_fast[
    T: AnyType,
    rename: StaticString,
](mut enc: JsonEncoder[False], value: T) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime if count == 0:
        enc.w.write_comptime_bytes["{}"]()
    else:
        comptime for idx in range(count):
            comptime starts_run = (
                True if idx == 0 else scalar_max_bytes[types[idx - 1]]() == 0
            )
            comptime if starts_run:
                comptime budget = _run_budget[T, idx, rename]()
                enc.w.ensure(budget)
            comptime key = comptime_rename[names[idx], rename]
            comptime prefix = StaticString(
                ('{"' if idx == 0 else ',"') + String(key) + '":'
            )
            enc.w._write_comptime_bytes_unchecked[prefix]()
            ref field = reflect[T].field_ref[idx](value)
            comptime ftype = types[idx]
            comptime if scalar_max_bytes[ftype]() > 0:
                _write_scalar_unchecked[ftype](enc.w, rebind[ftype](field))
            else:
                _ser_compact_fast[ftype, rename](enc, rebind[ftype](field))
        comptime last_scalar = scalar_max_bytes[types[count - 1]]() > 0
        comptime if last_scalar:
            enc.w._put(0x7D)
        else:
            enc.w.write_byte(0x7D)


def _ser_pretty_fast[
    T: AnyType,
    rename: StaticString,
](mut enc: JsonEncoder[True], value: T) raises:
    """Fast pretty JSON path with comptime key framing and direct indentation."""
    comptime if T == String:
        enc.w.write_json_string(rebind[String](value).as_bytes())
    elif T == StaticString:
        enc.w.write_json_string(rebind[StaticString](value).as_bytes())
    elif scalar_max_bytes[T]() > 0:
        enc.w.ensure(scalar_max_bytes[T]())
        _write_scalar_unchecked[T](enc.w, value)
    elif conforms_to(T, MorphSerialize):
        rebind[downcast[T, MorphSerialize]](value).morph_serialize(enc)
    elif conforms_to(T, Serializable):
        var raw = rebind[downcast[T, Serializable]](value).serialize()
        enc.w.write_bytes(raw.as_bytes())
    elif conforms_to(T, _MorphEmit):
        rebind[downcast[T, _MorphEmit]](value)._morph_emit[
            JsonEncoder[True], rename, False, False, False, False
        ](enc)
    elif reflect[T].is_struct():
        _ser_struct_pretty_fast[T, rename](enc, value)
    else:
        comptime assert False, (
            "morph.json: unsupported type for serialization: "
            + reflect[T].name()
        )


def _ser_struct_pretty_fast[
    T: AnyType,
    rename: StaticString,
](mut enc: JsonEncoder[True], value: T) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime if count == 0:
        enc.w.write_comptime_bytes["{}"]()
    else:
        enc.w.write_comptime_bytes["{\n"]()
        enc.depth += 1
        var pad = enc.depth * 2
        comptime for idx in range(count):
            comptime key = comptime_rename[names[idx], rename]
            comptime prefix = StaticString('"' + String(key) + '": ')
            comptime if idx > 0:
                enc.w.write_comptime_bytes[",\n"]()
            enc.w.write_spaces(pad)
            enc.w.write_comptime_bytes[prefix]()
            ref field = reflect[T].field_ref[idx](value)
            comptime ftype = types[idx]
            comptime if scalar_max_bytes[ftype]() > 0:
                enc.w.ensure(scalar_max_bytes[ftype]())
                _write_scalar_unchecked[ftype](enc.w, rebind[ftype](field))
            else:
                _ser_pretty_fast[ftype, rename](enc, rebind[ftype](field))
        enc.depth -= 1
        enc.w.write_byte(0x0A)
        enc.w.write_spaces(enc.depth * 2)
        enc.w.write_byte(0x7D)


# ===========================================================================
# Direct streaming flatten
# ===========================================================================


def _emit_flat_fields[
    T: AnyType,
    E: Encoder,
    rename: StaticString,
    skip_private: Bool,
    omit_none: Bool,
](value: T, mut enc: E, mut first: Bool) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime ftype = types[idx]
        comptime skip = skip_private and is_private_name[fname]()
        comptime if not skip:
            ref field = reflect[T].field_ref[idx](value)
            comptime is_nested_struct = (
                not is_scalar_type[ftype]()
                and not is_container_type[ftype]()
                and not conforms_to(ftype, MorphSerialize)
                and not conforms_to(ftype, Serializable)
                and not conforms_to(ftype, _MorphEmit)
                and reflect[ftype].is_struct()
            )
            comptime if is_nested_struct:
                _emit_flat_fields[ftype, E, rename, skip_private, omit_none](
                    rebind[ftype](field), enc, first
                )
            else:
                comptime key = comptime_rename[fname, rename]
                comptime if omit_none and conforms_to(ftype, MorphOptional):
                    if not rebind[downcast[ftype, MorphOptional]](
                        field
                    ).is_absent():
                        enc.encode_map_key(key.as_bytes(), first)
                        first = False
                        encode_value[
                            ftype, E, rename, skip_private, omit_none, False, False
                        ](rebind[ftype](field), enc)
                else:
                    enc.encode_map_key(key.as_bytes(), first)
                    first = False
                    encode_value[
                        ftype, E, rename, skip_private, omit_none, False, False
                    ](rebind[ftype](field), enc)


# ===========================================================================
# Public JSON serialization API
# ===========================================================================


def to_json_into[
    T: AnyType,
    pretty: Bool = False,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](mut enc: JsonEncoder[pretty], value: T) raises:
    """Serialize `value` directly into an existing `JsonEncoder` buffer."""
    comptime fast_compact = (
        not pretty
        and not skip_private
        and not omit_none
        and not add_type
        and not as_array
    )
    comptime fast_pretty = (
        pretty
        and not skip_private
        and not omit_none
        and not add_type
        and not as_array
    )
    comptime if fast_compact:
        _ser_compact_fast[T, rename](
            rebind[JsonEncoder[False]](enc), value
        )
    elif fast_pretty:
        _ser_pretty_fast[T, rename](
            rebind[JsonEncoder[True]](enc), value
        )
    else:
        encode_value[
            T,
            JsonEncoder[pretty],
            rename,
            skip_private,
            omit_none,
            add_type,
            as_array,
        ](value, enc)


def to_json_bytes[
    T: AnyType,
    pretty: Bool = False,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](value: T) raises -> List[UInt8]:
    """Serialize any Mojo value or struct to UTF-8 JSON bytes."""
    var enc = JsonEncoder[pretty](capacity=512)
    to_json_into[
        T, pretty, rename, skip_private, omit_none, add_type, as_array
    ](enc, value)
    return enc^.finish()


def to_json[
    T: AnyType,
    pretty: Bool = False,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](value: T) raises -> String:
    """Serialize any Mojo value or struct to a JSON `String`.

    Parameters:
        T: Value or struct type (inferred).
        pretty: Emit indented multi-line JSON directly without DOM re-parsing.
        rename: Compile-time key naming strategy (`"none"`, `"camelCase"`,
            `"PascalCase"`, `"SCREAMING_SNAKE_CASE"`, `"kebab-case"`,
            `"SCREAMING-KEBAB-CASE"`).
        skip_private: Omit fields starting with `_`.
        omit_none: Omit `Optional[T]` fields whose value is `None`.
        add_type: Inject `"type":"<StructName>"` as the first object member.
        as_array: Emit struct fields as a positional JSON array.

    Args:
        value: The value to serialize.

    Returns:
        RFC 8259 JSON string.
    """
    var enc = JsonEncoder[pretty](capacity=512)
    to_json_into[
        T, pretty, rename, skip_private, omit_none, add_type, as_array
    ](enc, value)
    return enc^.finish_string()


def write[
    T: AnyType,
    pretty: Bool = False,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](value: T) raises -> String:
    """Alias for `to_json`."""
    return to_json[
        T, pretty, rename, skip_private, omit_none, add_type, as_array
    ](value)


def write_flat[
    T: AnyType,
    pretty: Bool = False,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](value: T) raises -> String:
    """Serialize a struct with nested struct fields flattened to the parent object."""
    var enc = JsonEncoder[pretty](capacity=256)
    enc.encode_map_begin(0)
    var first = True
    _emit_flat_fields[T, JsonEncoder[pretty], rename, skip_private, omit_none](
        value, enc, first
    )
    enc.encode_map_end(first)
    return enc^.finish_string()


def to_json_file[
    T: AnyType,
    pretty: Bool = False,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](value: T, path: String) raises:
    """Serialize `value` directly to a JSON file at `path`."""
    var bytes = to_json_bytes[
        T, pretty, rename, skip_private, omit_none, add_type, as_array
    ](value)
    write_file_bytes(path, bytes)
