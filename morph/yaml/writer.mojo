"""Direct streaming YAML 1.2 serializer via Mojo 1.3.0 reflection.

Writes directly into a single `ByteWriter` buffer using clean block mappings
and block sequences, with safe quoting for ambiguous scalars (numbers, bools,
nulls, special YAML indicator characters) so round-trips never corrupt strings.
"""

from std.collections import List
from morph._internal.writer import ByteWriter
from morph.format import write_file_bytes
from morph.serde import Encoder, encode_value

comptime _CTX_ROOT: UInt8 = 0
comptime _CTX_MAP: UInt8 = 1
comptime _CTX_SEQ: UInt8 = 2


struct YamlEncoder(Encoder, Movable):
    """Streaming block-style YAML `Encoder` backed by `ByteWriter`."""

    var w: ByteWriter
    var indent: Int
    var ctx_stack: List[UInt8]
    var after_key: Bool
    var after_dash: Bool

    def __init__(out self, *, capacity: Int = 256):
        self.w = ByteWriter(capacity=capacity)
        self.indent = 0
        self.ctx_stack = List[UInt8](capacity=8)
        self.after_key = False
        self.after_dash = False

    @always_inline
    def _write_pad(mut self, spaces: Int):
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

    def encode_seq_begin(mut self, count: Int) raises:
        if count == 0:
            self._begin_scalar()
            self.w.write_comptime_bytes["[]\n"]()
            self.ctx_stack.append(_CTX_SEQ)
            return
        if self.after_key:
            self.w.write_byte(0x0A)
            self.after_key = False
            self.indent += 2
        elif self.after_dash:
            self.w.write_byte(0x0A)
            self.after_dash = False
            self.indent += 2
        self.ctx_stack.append(_CTX_SEQ)

    def encode_seq_elem(mut self, first: Bool) raises:
        self._write_pad(self.indent)
        self.w.write_byte(0x2D)  # -
        self.after_dash = True

    def encode_seq_end(mut self, empty: Bool) raises:
        _ = self.ctx_stack.pop()
        if not empty and len(self.ctx_stack) > 0:
            self.indent -= 2

    def encode_map_begin(mut self, count: Int) raises:
        if count == 0:
            self._begin_scalar()
            self.w.write_comptime_bytes["{}\n"]()
            self.ctx_stack.append(_CTX_MAP)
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
        self.ctx_stack.append(_CTX_MAP)

    def encode_map_key(mut self, key: Span[UInt8, _], first: Bool) raises:
        if first and self.after_dash:
            self.after_dash = False
        else:
            self._write_pad(self.indent)
        self.w.write_yaml_string(key)
        self.w.write_byte(0x3A)  # :
        self.after_key = True

    def encode_map_end(mut self, empty: Bool) raises:
        _ = self.ctx_stack.pop()
        if not empty and len(self.ctx_stack) > 0:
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


def to_yaml_bytes[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](value: T) raises -> List[UInt8]:
    """Serialize any Mojo value or struct to UTF-8 YAML bytes."""
    var enc = YamlEncoder(capacity=256)
    encode_value[T, YamlEncoder, rename, skip_private, omit_none, False, False](
        value, enc
    )
    return enc^.finish()


def to_yaml[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
](value: T) raises -> String:
    """Serialize any Mojo value or struct to a YAML 1.2 string."""
    var enc = YamlEncoder(capacity=256)
    encode_value[T, YamlEncoder, rename, skip_private, omit_none, False, False](
        value, enc
    )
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
