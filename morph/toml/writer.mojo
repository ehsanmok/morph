"""Direct streaming TOML 1.0 serializer via Mojo 1.3.0 reflection.

Writes directly into a single `ByteWriter` buffer with compile-time renamed keys:
- Scalar, `Optional[Scalar]` (omitted when `None`), `List[Scalar]`, `Set[T]`,
  and inline values emitted before sub-tables (required by TOML 1.0).
- Nested structs emitted as `[section]` / `[a.b]` tables.
- `Optional[Struct]` emitted as `[section]` when present, omitted when `None`.
- `List[Struct]` emitted as `[[section]]` arrays of tables.
- `Dict[String, T]` emitted as inline tables or sub-tables.
- Custom `MorphSerialize` types supported natively via `TomlInlineEncoder`.
"""

from std.builtin.rebind import downcast, rebind
from std.collections import List, Optional

from morph._internal.writer import ByteWriter
from morph.format import write_file_bytes
from morph.reflect import (
    MorphOptional,
    is_container_type,
    is_dict_type,
    is_list_type,
    is_optional_type,
    is_private_name,
    is_scalar_type,
    is_set_type,
    is_struct_type,
)
from morph.rename import comptime_rename
from morph.serde import (
    BorrowedStr,
    Encoder,
    MorphSerialize,
    Serializable,
    _MorphEmit,
    encode_value,
)


def _needs_toml_key_quote(key: Span[UInt8, _]) -> Bool:
    if len(key) == 0:
        return True
    for i in range(len(key)):
        var c = key[i]
        var ok = (
            (c >= 0x41 and c <= 0x5A)  # A-Z
            or (c >= 0x61 and c <= 0x7A)  # a-z
            or (c >= 0x30 and c <= 0x39)  # 0-9
            or c == 0x5F  # _
            or c == 0x2D  # -
        )
        if not ok:
            return True
    return False


@always_inline
def _write_toml_key(mut w: ByteWriter, key: Span[UInt8, _]):
    if _needs_toml_key_quote(key):
        w.write_json_string(key)
    else:
        w.write_bytes(key)


struct TomlInlineEncoder(Encoder, Movable):
    """Inline TOML 1.0 `Encoder` (scalars, arrays `[...]`, inline tables `{...}`)."""

    var w: ByteWriter

    def __init__(out self, *, capacity: Int = 256):
        self.w = ByteWriter(capacity=capacity)

    def __init__(out self, var w: ByteWriter):
        self.w = w^

    @always_inline
    def encode_null(mut self) raises:
        self.w.write_comptime_bytes['""']()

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
        self.w.write_float_toml(v)

    @always_inline
    def encode_float32(mut self, v: Float32) raises:
        self.w.write_float_toml(Float64(v))

    @always_inline
    def encode_str(mut self, data: Span[UInt8, _]) raises:
        self.w.write_json_string(data)

    def encode_bytes(mut self, data: Span[UInt8, _]) raises:
        self.w.write_byte(0x5B)
        for i in range(len(data)):
            if i > 0:
                self.w.write_comptime_bytes[", "]()
            self.w.write_uint(UInt64(data[i]))
        self.w.write_byte(0x5D)

    @always_inline
    def encode_seq_begin(mut self, count: Int) raises:
        self.w.write_byte(0x5B)

    @always_inline
    def encode_seq_elem(mut self, first: Bool) raises:
        if not first:
            self.w.write_comptime_bytes[", "]()

    @always_inline
    def encode_seq_end(mut self, empty: Bool) raises:
        self.w.write_byte(0x5D)

    @always_inline
    def encode_map_begin(mut self, count: Int) raises:
        self.w.write_comptime_bytes["{ "]()

    @always_inline
    def encode_map_key(mut self, key: Span[UInt8, _], first: Bool) raises:
        if not first:
            self.w.write_comptime_bytes[", "]()
        _write_toml_key(self.w, key)
        self.w.write_comptime_bytes[" = "]()

    @always_inline
    def encode_map_end(mut self, empty: Bool) raises:
        if empty:
            # Rewrite "{ " -> "{}"
            self.w.pos -= 1
            self.w.write_byte(0x7D)
        else:
            self.w.write_comptime_bytes[" }"]()

    @always_inline
    def encode_raw(mut self, data: Span[UInt8, _]) raises:
        self.w.write_bytes(data)

    def finish(deinit self) -> List[UInt8]:
        return self.w^.finish()

    def finish_string(deinit self) -> String:
        return self.w^.finish_string()


# Retroactive helper for emitting `List[Struct]` as TOML `[[array.of.tables]]`
# and `Optional[Struct]` as `[table]`.
trait _TomlSectionEmit:
    def _is_toml_section(self) -> Bool: ...
    def _emit_toml_section[
        rename: StaticString, skip_private: Bool
    ](self, mut enc: TomlInlineEncoder, path: String) raises: ...


__extension List(_TomlSectionEmit):
    @always_inline
    def _is_toml_section(self) -> Bool:
        return (
            is_struct_type[Self.T]()
            and not conforms_to(Self.T, MorphSerialize)
            and not conforms_to(Self.T, Serializable)
            and not conforms_to(Self.T, _MorphEmit)
        )

    def _emit_toml_section[
        rename: StaticString, skip_private: Bool
    ](self, mut enc: TomlInlineEncoder, path: String) raises:
        comptime if _is_plain_struct[Self.T]():
            var n = len(self)
            if n == 0:
                return
            for i in range(n):
                if enc.w.pos > 0:
                    enc.w.write_byte(0x0A)
                enc.w.write_comptime_bytes["[["]()
                enc.w.write_str(path)
                enc.w.write_comptime_bytes["]]\n"]()
                _write_toml_struct[Self.T, rename, skip_private](
                    enc, self[i], path
                )


__extension Optional(_TomlSectionEmit):
    @always_inline
    def _is_toml_section(self) -> Bool:
        return _is_plain_struct[Self.T]()

    def _emit_toml_section[
        rename: StaticString, skip_private: Bool
    ](self, mut enc: TomlInlineEncoder, path: String) raises:
        comptime if _is_plain_struct[Self.T]():
            if not self:
                return
            if enc.w.pos > 0:
                enc.w.write_byte(0x0A)
            enc.w.write_byte(0x5B)
            enc.w.write_str(path)
            enc.w.write_comptime_bytes["]\n"]()
            _write_toml_struct[Self.T, rename, skip_private](
                enc, self.value(), path
            )


def _is_plain_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, MorphSerialize)
        and not conforms_to(T, Serializable)
        and not conforms_to(T, _MorphEmit)
    )


def _join_table_path(prefix: String, key: StaticString) -> String:
    var k = String(key)
    if _needs_toml_key_quote(key.as_bytes()):
        var kw = ByteWriter(capacity=key.byte_length() + 4)
        kw.write_json_string(key.as_bytes())
        k = kw^.finish_string()
    if prefix.byte_length() == 0:
        return k^
    return prefix + "." + k


def _write_toml_struct[
    T: AnyType,
    rename: StaticString,
    skip_private: Bool,
](mut enc: TomlInlineEncoder, value: T, prefix: String) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    # Pass 1: scalar, inline array, Dict, Set, and Optional[Scalar] fields
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime ftype = types[idx]
        comptime skip = skip_private and is_private_name[fname]()
        comptime if not skip:
            comptime key = comptime_rename[fname, rename]
            ref field = reflect[T].field_ref[idx](value)
            comptime if _is_plain_struct[ftype]():
                pass
            elif conforms_to(ftype, _TomlSectionEmit):
                ref sec = rebind[downcast[ftype, _TomlSectionEmit]](field)
                if not sec._is_toml_section():
                    comptime if conforms_to(ftype, MorphOptional):
                        if not rebind[downcast[ftype, MorphOptional]](
                            field
                        ).is_absent():
                            _write_toml_key(enc.w, key.as_bytes())
                            enc.w.write_comptime_bytes[" = "]()
                            encode_value[
                                ftype,
                                TomlInlineEncoder,
                                rename,
                                skip_private,
                                True,
                                False,
                                False,
                            ](rebind[ftype](field), enc)
                            enc.w.write_byte(0x0A)
                    else:
                        _write_toml_key(enc.w, key.as_bytes())
                        enc.w.write_comptime_bytes[" = "]()
                        encode_value[
                            ftype,
                            TomlInlineEncoder,
                            rename,
                            skip_private,
                            True,
                            False,
                            False,
                        ](rebind[ftype](field), enc)
                        enc.w.write_byte(0x0A)
            elif conforms_to(ftype, MorphOptional):
                if not rebind[downcast[ftype, MorphOptional]](
                    field
                ).is_absent():
                    _write_toml_key(enc.w, key.as_bytes())
                    enc.w.write_comptime_bytes[" = "]()
                    encode_value[
                        ftype,
                        TomlInlineEncoder,
                        rename,
                        skip_private,
                        True,
                        False,
                        False,
                    ](rebind[ftype](field), enc)
                    enc.w.write_byte(0x0A)
            else:
                _write_toml_key(enc.w, key.as_bytes())
                enc.w.write_comptime_bytes[" = "]()
                encode_value[
                    ftype,
                    TomlInlineEncoder,
                    rename,
                    skip_private,
                    True,
                    False,
                    False,
                ](rebind[ftype](field), enc)
                enc.w.write_byte(0x0A)

    # Pass 2: nested struct `[table]` and `List[Struct]` `[[array]]` sections
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime ftype = types[idx]
        comptime skip = skip_private and is_private_name[fname]()
        comptime if not skip:
            comptime key = comptime_rename[fname, rename]
            ref field = reflect[T].field_ref[idx](value)
            comptime if _is_plain_struct[ftype]():
                var sub_path = _join_table_path(prefix, key)
                if enc.w.pos > 0:
                    enc.w.write_byte(0x0A)
                enc.w.write_byte(0x5B)
                enc.w.write_str(sub_path)
                enc.w.write_comptime_bytes["]\n"]()
                _write_toml_struct[ftype, rename, skip_private](
                    enc, rebind[ftype](field), sub_path
                )
            elif conforms_to(ftype, _TomlSectionEmit):
                ref sec = rebind[downcast[ftype, _TomlSectionEmit]](field)
                if sec._is_toml_section():
                    var sub_path = _join_table_path(prefix, key)
                    sec._emit_toml_section[rename, skip_private](enc, sub_path)


def to_toml_bytes[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
](value: T) raises -> List[UInt8]:
    """Serialize a struct to TOML 1.0 UTF-8 bytes."""
    var enc = TomlInlineEncoder(capacity=256)
    _write_toml_struct[T, rename, skip_private](enc, value, String(""))
    return enc^.finish()


def to_toml[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
](value: T) raises -> String:
    """Serialize a struct to a TOML 1.0 string via compile-time reflection."""
    var enc = TomlInlineEncoder(capacity=256)
    _write_toml_struct[T, rename, skip_private](enc, value, String(""))
    return enc^.finish_string()


def to_toml_file[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
](value: T, path: String) raises:
    """Serialize a struct directly to a TOML file at `path`."""
    var bytes = to_toml_bytes[T, rename, skip_private](value)
    write_file_bytes(path, bytes)
