"""Direct streaming YAML 1.2 serializer via Mojo 1.3.0 reflection.

Writes directly into a single `ByteWriter` buffer using clean block mappings
and block sequences, with safe quoting for ambiguous scalars (numbers, bools,
nulls, special YAML indicator characters) so round-trips never corrupt strings.
"""

from std.builtin.rebind import downcast, rebind
from std.collections import List

from morph._internal.writer import ByteWriter, _ByteWriter
from morph.format import write_file_bytes
from morph.reflect import (
    MorphOptional,
    is_container_type,
    is_private_name,
    is_scalar_type,
    is_struct_type,
)
from morph.rename import comptime_rename
from morph.serde import (
    BorrowedStr,
    Encoder,
    MorphSerialize,
    RawJson,
    Serializable,
    _MorphEmit,
    encode_value,
)


def _comptime_yaml_key_safe[s: StaticString]() -> Bool:
    """Compile-time check whether a struct field name can be emitted unquoted."""
    var b = s.as_bytes()
    var n = len(b)
    if n == 0:
        return False
    var first = b[0]
    var first_safe = (
        (first >= 0x41 and first <= 0x5A)
        or (first >= 0x61 and first <= 0x7A)
        or first == 0x5F
    )
    if not first_safe:
        return False
    if n >= 2 and n <= 5:
        if (
            s == "true"
            or s == "false"
            or s == "True"
            or s == "False"
            or s == "TRUE"
            or s == "FALSE"
            or s == "null"
            or s == "Null"
            or s == "NULL"
            or s == "yes"
            or s == "no"
            or s == "Yes"
            or s == "No"
            or s == "YES"
            or s == "NO"
            or s == "on"
            or s == "off"
            or s == "On"
            or s == "Off"
            or s == "ON"
            or s == "OFF"
        ):
            return False
    for i in range(n):
        var c = b[i]
        if (
            c < 0x20
            or c == 0x7F
            or c == 0x22
            or c == 0x5C
            or c == 0x23
            or c == 0x3A
            or c == 0x2C
            or c == 0x5B
            or c == 0x5D
            or c == 0x7B
            or c == 0x7D
        ):
            return False
    return True


struct YamlEncoder[as_str: Bool = False](Encoder, Movable):
    """Streaming block-style YAML `Encoder` backed by `ByteWriter`."""

    var w: _ByteWriter[Self.as_str]
    var indent: Int
    var depth: Int
    var after_key: Bool
    var after_dash: Bool

    def __init__(out self, *, capacity: Int = 512):
        self.w = _ByteWriter[Self.as_str](capacity=capacity)
        self.indent = 0
        self.depth = 0
        self.after_key = False
        self.after_dash = False

    @always_inline
    def _write_pad(mut self, spaces: Int):
        if spaces > 0:
            self.w.write_spaces(spaces)

    @always_inline
    def _begin_scalar(mut self):
        if self.after_key:
            self.w.write_byte(0x20)
            self.after_key = False
        elif self.after_dash:
            self.w.write_byte(0x20)
            self.after_dash = False

    @always_inline
    def _end_scalar(mut self):
        self.w.write_byte(0x0A)

    @always_inline
    def encode_null(mut self) raises:
        self._begin_scalar()
        self.w.write_null()
        self._end_scalar()

    @always_inline
    def encode_bool(mut self, v: Bool) raises:
        self._begin_scalar()
        self.w.write_bool(v)
        self._end_scalar()

    @always_inline
    def encode_int(mut self, v: Int64) raises:
        self._begin_scalar()
        self.w.write_int(v)
        self._end_scalar()

    @always_inline
    def encode_uint(mut self, v: UInt64) raises:
        self._begin_scalar()
        self.w.write_uint(v)
        self._end_scalar()

    @always_inline
    def encode_float(mut self, v: Float64) raises:
        self._begin_scalar()
        self.w.write_float_yaml(v)
        self._end_scalar()

    @always_inline
    def encode_float32(mut self, v: Float32) raises:
        self._begin_scalar()
        self.w.write_float_yaml(Float64(v))
        self._end_scalar()

    @always_inline
    def encode_str(mut self, data: Span[UInt8, _]) raises:
        self._begin_scalar()
        self.w.write_yaml_string(data)
        self._end_scalar()

    def encode_bytes(mut self, data: Span[UInt8, _]) raises:
        self._begin_scalar()
        self.w.write_byte(0x5B)
        for i in range(len(data)):
            if i > 0:
                self.w.write_comptime_bytes[", "]()
            self.w.write_uint(UInt64(data[i]))
        self.w.write_comptime_bytes["]\n"]()

    @always_inline
    def encode_seq_begin(mut self, count: Int) raises:
        if count == 0:
            self._begin_scalar()
            self.w.write_comptime_bytes["[]\n"]()
            self.depth += 1
            return
        if self.after_key:
            self.w.write_byte(0x0A)
            self.after_key = False
            self.indent += 2
        elif self.after_dash:
            self.w.write_byte(0x0A)
            self.after_dash = False
            self.indent += 2
        self.depth += 1

    @always_inline
    def encode_seq_elem(mut self, first: Bool) raises:
        self._write_pad(self.indent)
        self.w.write_byte(0x2D)  # -
        self.after_dash = True

    @always_inline
    def encode_seq_end(mut self, empty: Bool) raises:
        self.depth -= 1
        if not empty and self.depth > 0:
            self.indent -= 2

    @always_inline
    def encode_map_begin(mut self, count: Int) raises:
        if count == 0:
            self._begin_scalar()
            self.w.write_comptime_bytes["{}\n"]()
            self.depth += 1
            return
        if self.after_key:
            self.w.write_byte(0x0A)
            self.after_key = False
            self.indent += 2
        elif self.after_dash:
            # First key of a struct inside a block sequence goes on the same line:
            # `- key: val`
            # `  key2: val2`
            self.w.write_byte(0x20)
            self.indent += 2
        self.depth += 1

    @always_inline
    def encode_map_key(mut self, key: Span[UInt8, _], first: Bool) raises:
        if first and self.after_dash:
            self.after_dash = False
        else:
            self._write_pad(self.indent)
        self.w.write_yaml_string(key)
        self.w.write_byte(0x3A)  # :
        self.after_key = True

    @always_inline
    def encode_map_end(mut self, empty: Bool) raises:
        self.depth -= 1
        if not empty and self.depth > 0:
            self.indent -= 2

    @always_inline
    def encode_raw(mut self, data: Span[UInt8, _]) raises:
        self._begin_scalar()
        self.w.write_bytes(data)
        self._end_scalar()

    def finish(deinit self) -> List[UInt8]:
        return self.w^.finish()

    def finish_string(deinit self) -> String:
        return self.w^.finish_string()


@always_inline
def _yaml_write_scalar[T: AnyType, as_str: Bool](mut w: _ByteWriter[as_str], value: T):
    comptime if T == Bool:
        w.write_bool(rebind[Bool](value))
    elif T == Int:
        w.write_int(Int64(rebind[Int](value)))
    elif T == UInt:
        w.write_uint(UInt64(rebind[UInt](value)))
    elif T == Int8:
        w.write_int(Int64(rebind[Int8](value)))
    elif T == Int16:
        w.write_int(Int64(rebind[Int16](value)))
    elif T == Int32:
        w.write_int(Int64(rebind[Int32](value)))
    elif T == Int64:
        w.write_int(rebind[Int64](value))
    elif T == UInt8:
        w.write_uint(UInt64(rebind[UInt8](value)))
    elif T == UInt16:
        w.write_uint(UInt64(rebind[UInt16](value)))
    elif T == UInt32:
        w.write_uint(UInt64(rebind[UInt32](value)))
    elif T == UInt64:
        w.write_uint(rebind[UInt64](value))
    elif T == Float32:
        w.write_float_yaml(Float64(rebind[Float32](value)))
    elif T == Float64:
        w.write_float_yaml(rebind[Float64](value))
    elif T == String:
        w.write_yaml_string(rebind[String](value).as_bytes())


def _yaml_ser_fast[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    as_str: Bool = False,
](mut enc: YamlEncoder[as_str], value: T) raises:
    """Direct comptime-key YAML serializer avoiding runtime key checks."""
    comptime if is_scalar_type[T]():
        enc._begin_scalar()
        _yaml_write_scalar[T, as_str](enc.w, value)
        enc._end_scalar()
        return
    elif conforms_to(T, MorphSerialize) or conforms_to(T, Serializable) or conforms_to(T, _MorphEmit):
        encode_value[T, YamlEncoder[as_str], rename, skip_private, omit_none, False, False](
            value, enc
        )
        return
    elif is_struct_type[T]():
        comptime names = reflect[T].field_names()
        comptime types = reflect[T].field_types()
        comptime count = len(names)
        comptime if count == 0:
            enc.encode_map_begin(0)
            enc.encode_map_end(True)
            return
        # Count emitted fields if omit_none is active; otherwise known > 0
        var total = 0
        comptime if omit_none:
            comptime for idx in range(count):
                comptime fname = names[idx]
                comptime ftype = types[idx]
                comptime skip = skip_private and is_private_name[fname]()
                comptime if not skip:
                    comptime if conforms_to(ftype, MorphOptional):
                        ref fld = reflect[T].field_ref[idx](value)
                        if not rebind[downcast[ftype, MorphOptional]](
                            fld
                        ).is_absent():
                            total += 1
                    else:
                        total += 1
        else:
            comptime for idx in range(count):
                comptime fname = names[idx]
                comptime skip = skip_private and is_private_name[fname]()
                comptime if not skip:
                    total += 1
        enc.encode_map_begin(total)
        if total == 0:
            enc.encode_map_end(True)
            return
        var first = True
        comptime for idx in range(count):
            comptime fname = names[idx]
            comptime ftype = types[idx]
            comptime skip = skip_private and is_private_name[fname]()
            comptime if not skip:
                comptime key = comptime_rename[fname, rename]
                comptime safe_key = _comptime_yaml_key_safe[key]()
                ref field = reflect[T].field_ref[idx](value)
                var emit = True
                comptime if omit_none and conforms_to(ftype, MorphOptional):
                    if rebind[downcast[ftype, MorphOptional]](field).is_absent():
                        emit = False
                if emit:
                    if first and enc.after_dash:
                        enc.after_dash = False
                    else:
                        enc._write_pad(enc.indent)
                    first = False
                    comptime if safe_key:
                        comptime if is_scalar_type[ftype]():
                            enc.w.write_comptime_bytes[key + ": "]()
                            _yaml_write_scalar[ftype, as_str](
                                enc.w, rebind[ftype](field)
                            )
                            enc.w.write_byte(0x0A)
                        else:
                            enc.w.write_comptime_bytes[key + ":"]()
                            enc.after_key = True
                            _yaml_ser_fast[
                                ftype, rename, skip_private, omit_none, as_str
                            ](enc, rebind[ftype](field))
                    else:
                        enc.w.write_yaml_string(key.as_bytes())
                        enc.w.write_byte(0x3A)
                        enc.after_key = True
                        _yaml_ser_fast[
                            ftype, rename, skip_private, omit_none, as_str
                        ](enc, rebind[ftype](field))
        enc.encode_map_end(False)
        return
    else:
        encode_value[T, YamlEncoder[as_str], rename, skip_private, omit_none, False, False](
            value, enc
        )


def to_yaml_bytes[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](value: T) raises -> List[UInt8]:
    """Serialize any Mojo value or struct to UTF-8 YAML bytes."""
    var enc = YamlEncoder[False](capacity=512)
    _yaml_ser_fast[T, rename, skip_private, omit_none, False](enc, value)
    return enc^.finish()


def to_yaml[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](value: T) raises -> String:
    """Serialize any Mojo value or struct to a YAML 1.2 string."""
    var enc = YamlEncoder[True](capacity=512)
    _yaml_ser_fast[T, rename, skip_private, omit_none, True](enc, value)
    return enc^.finish_string()


def to_yaml_file[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](value: T, path: String) raises:
    """Serialize `value` directly to a YAML file at `path`."""
    var bytes = to_yaml_bytes[T, rename, skip_private, omit_none](value)
    write_file_bytes(path, bytes)
