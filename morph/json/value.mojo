"""Dynamic JSON `Value` DOM backed by `ByteReader` and `ByteWriter`.

Use `Value` when you need dynamic/untyped JSON inspection or a raw JSON
passthrough field inside a typed struct (enabled automatically via
`__extension Value(_MorphEmit, _MorphParse)`). For typed structs, prefer
`from_json[T]` / `to_json` which stream directly without building a `Value`.
"""

from std.collections import List
from morph._internal.reader import ByteReader, unescape_json_span
from morph._internal.writer import ByteWriter
from morph.serde import Decoder, Encoder, _MorphEmit, _MorphParse

comptime VALUE_NULL: UInt8 = 0
comptime VALUE_BOOL: UInt8 = 1
comptime VALUE_INT: UInt8 = 2
comptime VALUE_FLOAT: UInt8 = 3
comptime VALUE_STRING: UInt8 = 4
comptime VALUE_ARRAY: UInt8 = 5
comptime VALUE_OBJECT: UInt8 = 6


struct Value(Copyable, Defaultable, Equatable, Movable, Writable):
    """A lightweight dynamic JSON value storing its validated raw JSON bytes."""

    var _kind: UInt8
    var _raw: String

    def __init__(out self):
        self._kind = VALUE_NULL
        self._raw = "null"

    def __init__(out self, kind: UInt8, var raw: String):
        self._kind = kind
        self._raw = raw^

    @staticmethod
    def null() -> Value:
        return Value(VALUE_NULL, "null")

    @staticmethod
    def from_bool(v: Bool) -> Value:
        return Value(VALUE_BOOL, "true" if v else "false")

    @staticmethod
    def from_int(v: Int64) -> Value:
        var w = ByteWriter(capacity=24)
        w.write_int(v)
        return Value(VALUE_INT, w^.finish_string())

    @staticmethod
    def from_float(v: Float64) -> Value:
        var w = ByteWriter(capacity=40)
        w.write_float(v)
        return Value(VALUE_FLOAT, w^.finish_string())

    @staticmethod
    def from_string(s: String) -> Value:
        var w = ByteWriter(capacity=s.byte_length() + 4)
        w.write_json_str(s)
        return Value(VALUE_STRING, w^.finish_string())

    @always_inline
    def is_null(self) -> Bool:
        return self._kind == VALUE_NULL

    @always_inline
    def is_bool(self) -> Bool:
        return self._kind == VALUE_BOOL

    @always_inline
    def is_int(self) -> Bool:
        return self._kind == VALUE_INT

    @always_inline
    def is_float(self) -> Bool:
        return self._kind == VALUE_FLOAT

    @always_inline
    def is_number(self) -> Bool:
        return self._kind == VALUE_INT or self._kind == VALUE_FLOAT

    @always_inline
    def is_string(self) -> Bool:
        return self._kind == VALUE_STRING

    @always_inline
    def is_array(self) -> Bool:
        return self._kind == VALUE_ARRAY

    @always_inline
    def is_object(self) -> Bool:
        return self._kind == VALUE_OBJECT

    @always_inline
    def raw_json(self) -> String:
        """Return the raw RFC 8259 JSON text of this value."""
        return self._raw

    def as_bool(self) raises -> Bool:
        if self._kind != VALUE_BOOL:
            raise Error("Value is not a bool")
        return self._raw == "true"

    def bool_value(self) raises -> Bool:
        return self.as_bool()

    def as_int(self) raises -> Int:
        if self._kind != VALUE_INT:
            raise Error("Value is not an int")
        var r = ByteReader(self._raw.as_bytes())
        return Int(r.read_json_int[DType.int64]())

    def int_value(self) raises -> Int:
        return self.as_int()

    def float_value(self) raises -> Float64:
        return self.as_float()

    def string_value(self) raises -> String:
        return self.as_string()

    def as_int64(self) raises -> Int64:
        if self._kind != VALUE_INT:
            raise Error("Value is not an int")
        var r = ByteReader(self._raw.as_bytes())
        return r.read_json_int[DType.int64]()

    def as_float(self) raises -> Float64:
        if not self.is_number():
            raise Error("Value is not a number")
        var r = ByteReader(self._raw.as_bytes())
        return r.read_json_float[DType.float64]()

    def as_string(self) raises -> String:
        if self._kind != VALUE_STRING:
            raise Error("Value is not a string")
        var r = ByteReader(self._raw.as_bytes())
        return r.read_json_string()

    def object_keys(self) raises -> List[String]:
        """Return all keys of a JSON object in document order."""
        if self._kind != VALUE_OBJECT:
            raise Error("Value is not an object")
        var keys = List[String]()
        var r = ByteReader(self._raw.as_bytes())
        r.expect_object_begin()
        var first = True
        while r.next_member(first):
            first = False
            var k = r.read_json_key()
            keys.append(r.key_text(k))
            _ = r.skip_json_value()
        return keys^

    def has_key(self, target: String) raises -> Bool:
        if self._kind != VALUE_OBJECT:
            return False
        var r = ByteReader(self._raw.as_bytes())
        r.expect_object_begin()
        var first = True
        while r.next_member(first):
            first = False
            var k = r.read_json_key()
            if r.key_text(k) == target:
                return True
            _ = r.skip_json_value()
        return False

    def get(self, target: String) raises -> String:
        """Return raw JSON string for object key `target`."""
        if self._kind != VALUE_OBJECT:
            raise Error("Value is not an object")
        var r = ByteReader(self._raw.as_bytes())
        r.expect_object_begin()
        var first = True
        while r.next_member(first):
            first = False
            var k = r.read_json_key()
            var span = r.skip_json_value()
            if r.key_text(k) == target:
                return String(
                    unsafe_from_utf8=self._raw.as_bytes()[span[0] : span[1]]
                )
        raise Error("key not found: '" + target + "'")

    def get_value(self, target: String) raises -> Value:
        """Return parsed child `Value` for object key `target`."""
        return loads(self.get(target))

    def array_items(self) raises -> List[Value]:
        """Return all elements of a JSON array in a single linear pass."""
        if self._kind != VALUE_ARRAY:
            raise Error("Value is not an array")
        var items = List[Value]()
        var r = ByteReader(self._raw.as_bytes())
        r.expect_array_begin()
        var first = True
        while r.next_element(first):
            first = False
            var span = r.skip_json_value()
            var raw = String(
                unsafe_from_utf8=self._raw.as_bytes()[span[0] : span[1]]
            )
            var kind = _classify_raw(raw.as_bytes())
            items.append(Value(kind, raw^))
        return items^

    def __eq__(self, other: Value) -> Bool:
        return self._kind == other._kind and self._raw == other._raw

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self._raw)


def _classify_raw(data: Span[UInt8, _]) -> UInt8:
    if len(data) == 0:
        return VALUE_NULL
    var c = data[0]
    if c == 0x7B:
        return VALUE_OBJECT
    if c == 0x5B:
        return VALUE_ARRAY
    if c == 0x22:
        return VALUE_STRING
    if c == 0x74 or c == 0x66:
        return VALUE_BOOL
    if c == 0x6E:
        return VALUE_NULL
    for i in range(len(data)):
        if data[i] == 0x2E or data[i] == 0x65 or data[i] == 0x45:
            return VALUE_FLOAT
    return VALUE_INT


def escape_string(s: String) -> String:
    """Return `s` encoded as an RFC 8259 quoted JSON string literal."""
    var w = ByteWriter(capacity=s.byte_length() + 4)
    w.write_json_str(s)
    return w^.finish_string()


def loads(data: String) raises -> Value:
    """Parse and validate a JSON string into a dynamic `Value`."""
    return loads_bytes(data.as_bytes())


def loads_bytes(data: Span[UInt8, _]) raises -> Value:
    """Parse and validate JSON bytes into a dynamic `Value`."""
    var r = ByteReader(data)
    var span = r.skip_json_value()
    r.expect_eof()
    var sliced = data[span[0] : span[1]]
    var kind = _classify_raw(sliced)
    return Value(kind, String(unsafe_from_utf8=sliced))


def _pretty_value(mut w: ByteWriter, mut r: ByteReader[_], indent: String, depth: Int) raises:
    r.skip_ws()
    if r.eof():
        return
    var c = r.peek()
    if c == 0x7B:  # {
        r.expect_object_begin()
        w.write_byte(0x7B)
        var first = True
        while r.next_member(first):
            if not first:
                w.write_byte(0x2C)
            first = False
            w.write_byte(0x0A)
            for _ in range(depth + 1):
                w.write_str(indent)
            var k = r.read_json_key()
            w.write_byte(0x22)
            w.write_bytes(r.data[k.start : k.end])
            w.write_comptime_bytes['": ']()
            _pretty_value(w, r, indent, depth + 1)
        if not first:
            w.write_byte(0x0A)
            for _ in range(depth):
                w.write_str(indent)
        w.write_byte(0x7D)
    elif c == 0x5B:  # [
        r.expect_array_begin()
        w.write_byte(0x5B)
        var first = True
        while r.next_element(first):
            if not first:
                w.write_byte(0x2C)
            first = False
            w.write_byte(0x0A)
            for _ in range(depth + 1):
                w.write_str(indent)
            _pretty_value(w, r, indent, depth + 1)
        if not first:
            w.write_byte(0x0A)
            for _ in range(depth):
                w.write_str(indent)
        w.write_byte(0x5D)
    else:
        var span = r.skip_json_value()
        w.write_bytes(r.data[span[0] : span[1]])


def dumps(val: Value, indent: String = "") raises -> String:
    """Serialize a `Value` to compact or pretty-printed JSON."""
    if indent.byte_length() == 0:
        return val.raw_json()
    var w = ByteWriter(capacity=val._raw.byte_length() * 2 + 16)
    var r = ByteReader(val._raw.as_bytes())
    _pretty_value(w, r, indent, 0)
    return w^.finish_string()


def get_string(v: Value) raises -> String:
    return v.as_string()


def get_int(v: Value) raises -> Int:
    return v.as_int()


def get_bool(v: Value) raises -> Bool:
    return v.as_bool()


def get_float(v: Value) raises -> Float64:
    return v.as_float()


# Retroactive conformance so `Value` works as a field inside any reflected struct
__extension Value(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        enc.encode_raw(self._raw.as_bytes())


__extension Value(_MorphParse):
    @staticmethod
    def _morph_parse_into[
        D: Decoder,
        po: MutOrigin,
        rename: StaticString = "none",
        skip_private: Bool = False,
        default_if_missing: Bool = False,
        strict: Bool = False,
        no_optionals: Bool = False,
    ](mut dec: D, ptr: Pointer[Self, po]) raises:
        # Fallback for generic decoders; JSON reader handles Value via raw skip
        if dec.decode_try_null():
            ptr.unsafe_write(Value.null())
            return
        var s = dec.decode_str()
        ptr.unsafe_write(Value.from_string(s))
