"""Full MessagePack binary serialization and deserialization for Mojo structs.

Implements the complete MessagePack wire specification directly over
``ByteWriter`` and ``ByteReader[o]`` with compile-time reflection, zero
intermediate DOM allocations, compact ``as_array=True`` tuple mode, and
zero-copy ``BorrowedStr[o]`` string decoding.

Usage::

    from morph.msgpack import to_msgpack, from_msgpack, from_msgpack_borrowed

    @fieldwise_init
    struct Point(Copyable, Movable):
        var x: Float64
        var y: Float64

    var raw = to_msgpack(Point(1.5, 2.5))
    var pt = from_msgpack[Point](Span(raw))
    var compact = to_msgpack[as_array=True](Point(1.5, 2.5))
"""

from std.collections import List
from std.builtin.rebind import rebind

from morph._internal.writer import ByteWriter
from morph._internal.reader import ByteReader, _narrow_int
from morph.reflect import MorphBase
from morph.serde import (
    BorrowedStr,
    Encoder,
    Decoder,
    encode_value,
    decode_value,
)
from morph.format import read_file_bytes, write_file_bytes


# ===========================================================================
# MsgPackEncoder
# ===========================================================================


struct MsgPackEncoder(Encoder, Movable):
    """Streaming MessagePack encoder writing directly into a single ``ByteWriter``."""

    var w: ByteWriter

    def __init__(out self, *, capacity: Int = 256):
        self.w = ByteWriter(capacity=capacity)

    @always_inline
    def encode_null(mut self) raises:
        self.w.write_byte(0xC0)

    @always_inline
    def encode_bool(mut self, v: Bool) raises:
        self.w.write_byte(UInt8(0xC3) if v else UInt8(0xC2))

    @always_inline
    def encode_int(mut self, v: Int64) raises:
        if v >= 0:
            self.encode_uint(UInt64(v))
        elif v >= -32:
            self.w.write_byte(UInt8(v))
        elif v >= -128:
            self.w.ensure(2)
            self.w.write_byte(0xD0)
            self.w.write_byte(UInt8(v))
        elif v >= -32768:
            self.w.ensure(3)
            self.w.write_byte(0xD1)
            self.w.write_be16(UInt16(Int16(v)))
        elif v >= -2147483648:
            self.w.ensure(5)
            self.w.write_byte(0xD2)
            self.w.write_be32(UInt32(Int32(v)))
        else:
            self.w.ensure(9)
            self.w.write_byte(0xD3)
            self.w.write_be64(UInt64(v))

    @always_inline
    def encode_uint(mut self, v: UInt64) raises:
        if v <= 0x7F:
            self.w.write_byte(UInt8(v))
        elif v <= 0xFF:
            self.w.ensure(2)
            self.w.write_byte(0xCC)
            self.w.write_byte(UInt8(v))
        elif v <= 0xFFFF:
            self.w.ensure(3)
            self.w.write_byte(0xCD)
            self.w.write_be16(UInt16(v))
        elif v <= 0xFFFFFFFF:
            self.w.ensure(5)
            self.w.write_byte(0xCE)
            self.w.write_be32(UInt32(v))
        else:
            self.w.ensure(9)
            self.w.write_byte(0xCF)
            self.w.write_be64(v)

    @always_inline
    def encode_float(mut self, v: Float64) raises:
        self.w.ensure(9)
        self.w.write_byte(0xCB)
        self.w.write_be_f64(v)

    @always_inline
    def encode_float32(mut self, v: Float32) raises:
        self.w.ensure(5)
        self.w.write_byte(0xCA)
        self.w.write_be_f32(v)

    @always_inline
    def encode_str(mut self, data: Span[UInt8, _]) raises:
        var n = len(data)
        if n <= 31:
            self.w.ensure(1 + n)
            self.w.write_byte(UInt8(0xA0 | n))
        elif n <= 0xFF:
            self.w.ensure(2 + n)
            self.w.write_byte(0xD9)
            self.w.write_byte(UInt8(n))
        elif n <= 0xFFFF:
            self.w.ensure(3 + n)
            self.w.write_byte(0xDA)
            self.w.write_be16(UInt16(n))
        else:
            self.w.ensure(5 + n)
            self.w.write_byte(0xDB)
            self.w.write_be32(UInt32(n))
        self.w.write_bytes(data)

    @always_inline
    def encode_bytes(mut self, data: Span[UInt8, _]) raises:
        var n = len(data)
        if n <= 0xFF:
            self.w.ensure(2 + n)
            self.w.write_byte(0xC4)
            self.w.write_byte(UInt8(n))
        elif n <= 0xFFFF:
            self.w.ensure(3 + n)
            self.w.write_byte(0xC5)
            self.w.write_be16(UInt16(n))
        else:
            self.w.ensure(5 + n)
            self.w.write_byte(0xC6)
            self.w.write_be32(UInt32(n))
        self.w.write_bytes(data)

    @always_inline
    def encode_seq_begin(mut self, count: Int) raises:
        if count <= 15:
            self.w.write_byte(UInt8(0x90 | count))
        elif count <= 0xFFFF:
            self.w.ensure(3)
            self.w.write_byte(0xDC)
            self.w.write_be16(UInt16(count))
        else:
            self.w.ensure(5)
            self.w.write_byte(0xDD)
            self.w.write_be32(UInt32(count))

    @always_inline
    def encode_seq_elem(mut self, first: Bool) raises:
        pass

    @always_inline
    def encode_seq_end(mut self, empty: Bool) raises:
        pass

    @always_inline
    def encode_map_begin(mut self, count: Int) raises:
        if count <= 15:
            self.w.write_byte(UInt8(0x80 | count))
        elif count <= 0xFFFF:
            self.w.ensure(3)
            self.w.write_byte(0xDE)
            self.w.write_be16(UInt16(count))
        else:
            self.w.ensure(5)
            self.w.write_byte(0xDF)
            self.w.write_be32(UInt32(count))

    @always_inline
    def encode_map_key(mut self, key: Span[UInt8, _], first: Bool) raises:
        self.encode_str(key)

    @always_inline
    def encode_map_end(mut self, empty: Bool) raises:
        pass

    @always_inline
    def encode_raw(mut self, data: Span[UInt8, _]) raises:
        self.encode_bytes(data)

    def finish(deinit self) -> List[UInt8]:
        return self.w^.finish()


# ===========================================================================
# MsgPackDecoder
# ===========================================================================


comptime _MSGPACK_MAX_DEPTH: Int = 64


struct MsgPackDecoder[o: ImmOrigin](Decoder, Movable):
    """Streaming MessagePack decoder with zero-copy ``BorrowedStr[o]`` support."""

    var r: ByteReader[Self.o]
    var seq_rem: Array[Int, _MSGPACK_MAX_DEPTH]
    var seq_depth: Int
    var map_rem: Array[Int, _MSGPACK_MAX_DEPTH]
    var map_depth: Int

    def __init__(out self, data: Span[UInt8, Self.o]):
        self.r = ByteReader(data)
        self.seq_rem = Array[Int, _MSGPACK_MAX_DEPTH](fill=0)
        self.seq_depth = 0
        self.map_rem = Array[Int, _MSGPACK_MAX_DEPTH](fill=0)
        self.map_depth = 0

    @always_inline
    def decode_try_null(mut self) raises -> Bool:
        if self.r.pos < len(self.r.data) and self.r.peek() == 0xC0:
            self.r.pos += 1
            return True
        return False

    @always_inline
    def decode_bool(mut self) raises -> Bool:
        var tag = self.r.read_u8()
        if tag == 0xC3:
            return True
        if tag == 0xC2:
            return False
        raise Error(
            "morph.msgpack: expected bool (0xC2/0xC3), got tag " + String(Int(tag))
        )

    def decode_int[dtype: DType](mut self) raises -> Scalar[dtype]:
        var tag = self.r.read_u8()
        var neg = False
        var mag: UInt64
        if tag <= 0x7F:
            mag = UInt64(tag)
        elif tag >= 0xE0:
            neg = True
            var sv = Int64(Int8(tag))
            mag = UInt64(-sv)
        elif tag == 0xCC:
            mag = UInt64(self.r.read_u8())
        elif tag == 0xCD:
            mag = UInt64(self.r.read_be16())
        elif tag == 0xCE:
            mag = UInt64(self.r.read_be32())
        elif tag == 0xCF:
            mag = self.r.read_be64()
        elif tag == 0xD0:
            var sv = Int64(Int8(self.r.read_u8()))
            if sv < 0:
                neg = True
                mag = UInt64(-sv)
            else:
                mag = UInt64(sv)
        elif tag == 0xD1:
            var sv = Int64(Int16(self.r.read_be16()))
            if sv < 0:
                neg = True
                mag = UInt64(-sv)
            else:
                mag = UInt64(sv)
        elif tag == 0xD2:
            var sv = Int64(Int32(self.r.read_be32()))
            if sv < 0:
                neg = True
                mag = UInt64(-sv)
            else:
                mag = UInt64(sv)
        elif tag == 0xD3:
            var sv = Int64(self.r.read_be64())
            if sv < 0:
                neg = True
                mag = UInt64(0) - UInt64(sv)
            else:
                mag = UInt64(sv)
        else:
            raise Error(
                "morph.msgpack: expected integer, got tag " + String(Int(tag))
            )
        return _narrow_int[dtype](mag, neg)

    def decode_float[dtype: DType](mut self) raises -> Scalar[dtype]:
        var tag = self.r.read_u8()
        if tag == 0xCB:
            var v = self.r.read_be_f64()
            return Scalar[dtype](v)
        if tag == 0xCA:
            var v = self.r.read_be_f32()
            return Scalar[dtype](v)
        # Allow integer widening to float
        self.r.pos -= 1
        var iv = self.decode_int[DType.int64]()
        return Scalar[dtype](iv)

    def _read_str_span(mut self) raises -> Span[UInt8, Self.o]:
        var tag = self.r.read_u8()
        var n: Int
        if (tag & 0xE0) == 0xA0:
            n = Int(tag & 0x1F)
        elif tag == 0xD9:
            n = Int(self.r.read_u8())
        elif tag == 0xDA:
            n = Int(self.r.read_be16())
        elif tag == 0xDB:
            n = Int(self.r.read_be32())
        else:
            raise Error(
                "morph.msgpack: expected string, got tag " + String(Int(tag))
            )
        return self.r.read_bytes(n)

    def decode_str(mut self) raises -> String:
        var span = self._read_str_span()
        return String(unsafe_from_utf8=span)

    def decode_borrowed_str[bo: ImmOrigin](mut self) raises -> BorrowedStr[bo]:
        var span = self._read_str_span()
        comptime if Span[UInt8, Self.o] == Span[UInt8, bo]:
            return BorrowedStr[bo](rebind[Span[UInt8, bo]](span))
        else:
            return BorrowedStr[bo](owned=String(unsafe_from_utf8=span))

    def decode_bytes(mut self) raises -> List[UInt8]:
        var tag = self.r.read_u8()
        var n: Int
        if tag == 0xC4:
            n = Int(self.r.read_u8())
        elif tag == 0xC5:
            n = Int(self.r.read_be16())
        elif tag == 0xC6:
            n = Int(self.r.read_be32())
        elif (tag & 0xE0) == 0xA0:
            n = Int(tag & 0x1F)
        elif tag == 0xD9:
            n = Int(self.r.read_u8())
        elif tag == 0xDA:
            n = Int(self.r.read_be16())
        elif tag == 0xDB:
            n = Int(self.r.read_be32())
        else:
            raise Error(
                "morph.msgpack: expected bin/str, got tag " + String(Int(tag))
            )
        var span = self.r.read_bytes(n)
        var out = List[UInt8](capacity=n)
        for i in range(n):
            out.append(span[i])
        return out^

    @always_inline
    def decode_seq_begin(mut self) raises -> Int:
        if self.seq_depth >= _MSGPACK_MAX_DEPTH:
            raise Error("morph.msgpack: maximum array nesting depth exceeded")
        var tag = self.r.read_u8()
        var count: Int
        if (tag & 0xF0) == 0x90:
            count = Int(tag & 0x0F)
        elif tag == 0xDC:
            count = Int(self.r.read_be16())
        elif tag == 0xDD:
            count = Int(self.r.read_be32())
        else:
            raise Error(
                "morph.msgpack: expected array, got tag " + String(Int(tag))
            )
        self.seq_rem[self.seq_depth] = count
        self.seq_depth += 1
        return count

    @always_inline
    def decode_seq_next(mut self, first: Bool) raises -> Bool:
        var top = self.seq_depth - 1
        var rem = self.seq_rem[top]
        if rem == 0:
            self.seq_depth = top
            return False
        self.seq_rem[top] = rem - 1
        return True

    @always_inline
    def decode_map_begin(mut self) raises -> Int:
        if self.map_depth >= _MSGPACK_MAX_DEPTH:
            raise Error("morph.msgpack: maximum map nesting depth exceeded")
        var tag = self.r.read_u8()
        var count: Int
        if (tag & 0xF0) == 0x80:
            count = Int(tag & 0x0F)
        elif tag == 0xDE:
            count = Int(self.r.read_be16())
        elif tag == 0xDF:
            count = Int(self.r.read_be32())
        else:
            raise Error(
                "morph.msgpack: expected map, got tag " + String(Int(tag))
            )
        self.map_rem[self.map_depth] = count
        self.map_depth += 1
        return count

    @always_inline
    def decode_map_next(mut self, first: Bool) raises -> Bool:
        var top = self.map_depth - 1
        var rem = self.map_rem[top]
        if rem == 0:
            self.map_depth = top
            return False
        self.map_rem[top] = rem - 1
        return True

    def decode_map_key(mut self) raises -> String:
        return self.decode_str()

    def decode_skip(mut self) raises:
        self._decode_skip_depth(0)

    def _decode_skip_depth(mut self, depth: Int) raises:
        if depth >= _MSGPACK_MAX_DEPTH:
            raise Error("morph.msgpack: maximum nesting depth exceeded")
        var tag = self.r.read_u8()
        if tag <= 0x7F or tag >= 0xE0 or tag == 0xC0 or tag == 0xC2 or tag == 0xC3:
            return
        elif (tag & 0xF0) == 0x80:
            var count = Int(tag & 0x0F)
            for _ in range(count * 2):
                self._decode_skip_depth(depth + 1)
        elif (tag & 0xF0) == 0x90:
            var count = Int(tag & 0x0F)
            for _ in range(count):
                self._decode_skip_depth(depth + 1)
        elif (tag & 0xE0) == 0xA0:
            _ = self.r.read_bytes(Int(tag & 0x1F))
        elif tag == 0xC4 or tag == 0xD9:
            var n = Int(self.r.read_u8())
            _ = self.r.read_bytes(n)
        elif tag == 0xC5 or tag == 0xDA:
            var n = Int(self.r.read_be16())
            _ = self.r.read_bytes(n)
        elif tag == 0xC6 or tag == 0xDB:
            var n = Int(self.r.read_be32())
            _ = self.r.read_bytes(n)
        elif tag == 0xC7:
            var n = Int(self.r.read_u8())
            _ = self.r.read_u8()  # ext type
            _ = self.r.read_bytes(n)
        elif tag == 0xC8:
            var n = Int(self.r.read_be16())
            _ = self.r.read_u8()
            _ = self.r.read_bytes(n)
        elif tag == 0xC9:
            var n = Int(self.r.read_be32())
            _ = self.r.read_u8()
            _ = self.r.read_bytes(n)
        elif tag == 0xCA or tag == 0xCE or tag == 0xD2:
            _ = self.r.read_bytes(4)
        elif tag == 0xCB or tag == 0xCF or tag == 0xD3:
            _ = self.r.read_bytes(8)
        elif tag == 0xCC or tag == 0xD0:
            _ = self.r.read_bytes(1)
        elif tag == 0xCD or tag == 0xD1:
            _ = self.r.read_bytes(2)
        elif tag == 0xD4:
            _ = self.r.read_bytes(2)
        elif tag == 0xD5:
            _ = self.r.read_bytes(3)
        elif tag == 0xD6:
            _ = self.r.read_bytes(5)
        elif tag == 0xD7:
            _ = self.r.read_bytes(9)
        elif tag == 0xD8:
            _ = self.r.read_bytes(17)
        elif tag == 0xDC:
            var count = Int(self.r.read_be16())
            for _ in range(count):
                self._decode_skip_depth(depth + 1)
        elif tag == 0xDD:
            var count = Int(self.r.read_be32())
            for _ in range(count):
                self._decode_skip_depth(depth + 1)
        elif tag == 0xDE:
            var count = Int(self.r.read_be16())
            for _ in range(count * 2):
                self._decode_skip_depth(depth + 1)
        elif tag == 0xDF:
            var count = Int(self.r.read_be32())
            for _ in range(count * 2):
                self._decode_skip_depth(depth + 1)
        else:
            raise Error(
                "morph.msgpack: invalid tag byte " + String(Int(tag))
            )


# ===========================================================================
# Public API
# ===========================================================================


def to_msgpack[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    as_array: Bool = False,
](value: T) raises -> List[UInt8]:
    """Serialize any Mojo struct or container into MessagePack binary bytes.

    Set ``as_array=True`` to serialize structs as compact positional arrays
    (omitting field name strings for maximum density and speed).
    """
    var enc = MsgPackEncoder(capacity=256)
    encode_value[
        T, MsgPackEncoder, rename, skip_private, omit_none, False, as_array
    ](value, enc)
    return enc^.finish()


def to_msgpack_file[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    as_array: Bool = False,
](value: T, path: String) raises:
    """Serialize ``value`` to MessagePack and write directly to ``path``."""
    var bytes = to_msgpack[T, rename, skip_private, omit_none, as_array](value)
    write_file_bytes(path, Span(bytes))


def from_msgpack_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    as_array: Bool = False,
](data: Span[UInt8, o]) raises -> T:
    """Deserialize MessagePack bytes into ``T`` with zero-copy ``BorrowedStr[o]``."""
    var dec = MsgPackDecoder(data)
    var res = decode_value[
        T,
        MsgPackDecoder[o],
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        as_array=as_array,
    ](dec)
    if not dec.r.eof():
        raise Error("morph.msgpack: unexpected trailing bytes")
    return res^


def from_msgpack[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    as_array: Bool = False,
](data: Span[UInt8, _]) raises -> T:
    """Deserialize MessagePack bytes into ``T``."""
    return from_msgpack_borrowed[
        T,
        data.origin,
        rename,
        skip_private,
        default_if_missing,
        strict,
        as_array,
    ](data)


def from_msgpack_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    as_array: Bool = False,
](path: String) raises -> T:
    """Read a MessagePack binary file from disk and deserialize into ``T``."""
    var data = read_file_bytes(path)
    return from_msgpack[
        T, rename, skip_private, default_if_missing, strict, as_array
    ](Span(data))
