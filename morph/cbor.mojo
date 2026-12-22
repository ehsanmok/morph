"""Full RFC 8949 CBOR binary serialization and deserialization for Mojo structs.

Implements all 8 CBOR major types (0..7) directly over ``ByteWriter`` and
``ByteReader[o]`` with compile-time reflection, IEEE 754 float16/32/64 support,
definite and indefinite-length container decoding, semantic tag unwrapping,
compact ``as_array=True`` mode, and zero-copy ``BorrowedStr[o]`` views.

Usage::

    from morph.cbor import to_cbor, from_cbor, from_cbor_borrowed

    @fieldwise_init
    struct Reading(Copyable, Movable):
        var sensor: String
        var value: Float64

    var raw = to_cbor(Reading("temp-1", 23.5))
    var r = from_cbor[Reading](Span(raw))
"""

from std.collections import List
from std.builtin.rebind import rebind
from std.memory import bitcast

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
# IEEE 754 binary16 (CBOR float16, additional info 25) -> Float64
# ===========================================================================


def _f16_bits_to_f64(bits: UInt16) -> Float64:
    var sign = UInt64((bits >> 15) & 1)
    var exp = Int((bits >> 10) & 0x1F)
    var mant = UInt64(bits & 0x3FF)

    var out_bits: UInt64
    if exp == 0:
        if mant == 0:
            out_bits = sign << 63
        else:
            # Subnormal float16 -> normalized float64
            var shift = 0
            while (mant & 0x400) == 0:
                mant <<= 1
                shift += 1
            mant &= 0x3FF
            var e64 = UInt64(1023 - 14 - shift)
            out_bits = (sign << 63) | (e64 << 52) | (mant << 42)
    elif exp == 31:
        # Inf or NaN
        out_bits = (sign << 63) | (UInt64(0x7FF) << 52) | (mant << 42)
    else:
        var e64 = UInt64(exp - 15 + 1023)
        out_bits = (sign << 63) | (e64 << 52) | (mant << 42)

    return bitcast[DType.float64](out_bits)


# ===========================================================================
# CborEncoder
# ===========================================================================


struct CborEncoder(Encoder, Movable):
    """Streaming RFC 8949 CBOR encoder writing directly into a single ``ByteWriter``."""

    var w: ByteWriter

    def __init__(out self, *, capacity: Int = 256):
        self.w = ByteWriter(capacity=capacity)

    @always_inline
    def _write_head(mut self, major: UInt8, val: UInt64):
        var prefix = major << 5
        if val <= 23:
            self.w.write_byte(prefix | UInt8(val))
        elif val <= 0xFF:
            self.w.ensure(2)
            self.w.write_byte(prefix | 24)
            self.w.write_byte(UInt8(val))
        elif val <= 0xFFFF:
            self.w.ensure(3)
            self.w.write_byte(prefix | 25)
            self.w.write_be16(UInt16(val))
        elif val <= 0xFFFFFFFF:
            self.w.ensure(5)
            self.w.write_byte(prefix | 26)
            self.w.write_be32(UInt32(val))
        else:
            self.w.ensure(9)
            self.w.write_byte(prefix | 27)
            self.w.write_be64(val)

    @always_inline
    def encode_null(mut self) raises:
        self.w.write_byte(0xF6)

    @always_inline
    def encode_bool(mut self, v: Bool) raises:
        self.w.write_byte(UInt8(0xF5) if v else UInt8(0xF4))

    @always_inline
    def encode_int(mut self, v: Int64) raises:
        if v >= 0:
            self._write_head(0, UInt64(v))
        else:
            # Major 1 stores (-1 - v) as unsigned
            var mag = UInt64(-1 - v) if v > Int64.min else UInt64(0x7FFFFFFFFFFFFFFF)
            self._write_head(1, mag)

    @always_inline
    def encode_uint(mut self, v: UInt64) raises:
        self._write_head(0, v)

    @always_inline
    def encode_float(mut self, v: Float64) raises:
        self.w.ensure(9)
        self.w.write_byte(0xFB)
        self.w.write_be_f64(v)

    @always_inline
    def encode_float32(mut self, v: Float32) raises:
        self.w.ensure(5)
        self.w.write_byte(0xFA)
        self.w.write_be_f32(v)

    @always_inline
    def encode_str(mut self, data: Span[UInt8, _]) raises:
        self._write_head(3, UInt64(len(data)))
        self.w.write_bytes(data)

    @always_inline
    def encode_bytes(mut self, data: Span[UInt8, _]) raises:
        self._write_head(2, UInt64(len(data)))
        self.w.write_bytes(data)

    @always_inline
    def encode_seq_begin(mut self, count: Int) raises:
        self._write_head(4, UInt64(count))

    @always_inline
    def encode_seq_elem(mut self, first: Bool) raises:
        pass

    @always_inline
    def encode_seq_end(mut self, empty: Bool) raises:
        pass

    @always_inline
    def encode_map_begin(mut self, count: Int) raises:
        self._write_head(5, UInt64(count))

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
# CborDecoder
# ===========================================================================


comptime _CBOR_MAX_DEPTH: Int = 64


struct CborDecoder[o: ImmOrigin](Decoder, Movable):
    """Streaming RFC 8949 CBOR decoder with indefinite-length & ``BorrowedStr[o]`` support."""

    var r: ByteReader[Self.o]
    # Negative sentinel (-1) denotes indefinite-length container terminated by 0xFF
    var seq_rem: Array[Int, _CBOR_MAX_DEPTH]
    var seq_depth: Int
    var map_rem: Array[Int, _CBOR_MAX_DEPTH]
    var map_depth: Int

    def __init__(out self, data: Span[UInt8, Self.o]):
        self.r = ByteReader(data)
        self.seq_rem = Array[Int, _CBOR_MAX_DEPTH](fill=0)
        self.seq_depth = 0
        self.map_rem = Array[Int, _CBOR_MAX_DEPTH](fill=0)
        self.map_depth = 0

    def _read_arg(mut self, ai: UInt8) raises -> UInt64:
        if ai <= 23:
            return UInt64(ai)
        if ai == 24:
            return UInt64(self.r.read_u8())
        if ai == 25:
            return UInt64(self.r.read_be16())
        if ai == 26:
            return UInt64(self.r.read_be32())
        if ai == 27:
            return self.r.read_be64()
        raise Error("morph.cbor: invalid additional info " + String(Int(ai)))

    def _skip_tags(mut self) raises:
        """Skip any leading CBOR semantic tags (major type 6)."""
        while self.r.pos < len(self.r.data):
            var b = self.r.peek()
            if (b >> 5) != 6:
                break
            self.r.pos += 1
            _ = self._read_arg(b & 0x1F)

    def decode_try_null(mut self) raises -> Bool:
        self._skip_tags()
        if self.r.pos < len(self.r.data):
            var b = self.r.peek()
            if b == 0xF6 or b == 0xF7:
                self.r.pos += 1
                return True
        return False

    def decode_bool(mut self) raises -> Bool:
        self._skip_tags()
        var b = self.r.read_u8()
        if b == 0xF5:
            return True
        if b == 0xF4:
            return False
        raise Error("morph.cbor: expected bool, got byte " + String(Int(b)))

    def decode_int[dtype: DType](mut self) raises -> Scalar[dtype]:
        self._skip_tags()
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major == 0:
            var mag = self._read_arg(ai)
            return _narrow_int[dtype](mag, False)
        if major == 1:
            var n = self._read_arg(ai)
            if n == UInt64.max:
                raise Error("morph.cbor: negative integer underflow")
            return _narrow_int[dtype](n + 1, True)
        raise Error(
            "morph.cbor: expected integer, got major type " + String(Int(major))
        )

    def decode_float[dtype: DType](mut self) raises -> Scalar[dtype]:
        self._skip_tags()
        var b = self.r.read_u8()
        if b == 0xFB:
            return Scalar[dtype](self.r.read_be_f64())
        if b == 0xFA:
            return Scalar[dtype](self.r.read_be_f32())
        if b == 0xF9:
            return Scalar[dtype](_f16_bits_to_f64(self.r.read_be16()))
        # Widen integer to float
        self.r.pos -= 1
        var iv = self.decode_int[DType.int64]()
        return Scalar[dtype](iv)

    def decode_str(mut self) raises -> String:
        self._skip_tags()
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major != 3:
            raise Error(
                "morph.cbor: expected text string (major 3), got major "
                + String(Int(major))
            )
        if ai == 31:
            # Indefinite-length text string: concatenate definite chunks until 0xFF
            var w = ByteWriter(capacity=64)
            while True:
                var cb = self.r.read_u8()
                if cb == 0xFF:
                    break
                if (cb >> 5) != 3 or (cb & 0x1F) == 31:
                    raise Error("morph.cbor: invalid chunk in indefinite text string")
                var clen = Int(self._read_arg(cb & 0x1F))
                w.write_bytes(self.r.read_bytes(clen))
            return w^.finish_string()
        var n = Int(self._read_arg(ai))
        var span = self.r.read_bytes(n)
        return String(unsafe_from_utf8=span)

    def decode_borrowed_str[bo: ImmOrigin](mut self) raises -> BorrowedStr[bo]:
        self._skip_tags()
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major != 3:
            raise Error(
                "morph.cbor: expected text string (major 3), got major "
                + String(Int(major))
            )
        if ai == 31:
            self.r.pos -= 1
            return BorrowedStr[bo](owned=self.decode_str())
        var n = Int(self._read_arg(ai))
        var span = self.r.read_bytes(n)
        comptime if Span[UInt8, Self.o] == Span[UInt8, bo]:
            return BorrowedStr[bo](rebind[Span[UInt8, bo]](span))
        else:
            return BorrowedStr[bo](owned=String(unsafe_from_utf8=span))

    def decode_bytes(mut self) raises -> List[UInt8]:
        self._skip_tags()
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major != 2 and major != 3:
            raise Error(
                "morph.cbor: expected byte/text string, got major "
                + String(Int(major))
            )
        if ai == 31:
            var w = ByteWriter(capacity=64)
            while True:
                var cb = self.r.read_u8()
                if cb == 0xFF:
                    break
                if (cb >> 5) != major or (cb & 0x1F) == 31:
                    raise Error("morph.cbor: invalid chunk in indefinite byte string")
                var clen = Int(self._read_arg(cb & 0x1F))
                w.write_bytes(self.r.read_bytes(clen))
            return w^.finish()
        var n = Int(self._read_arg(ai))
        var span = self.r.read_bytes(n)
        var out = List[UInt8](capacity=n)
        for i in range(n):
            out.append(span[i])
        return out^

    @always_inline
    def decode_seq_begin(mut self) raises -> Int:
        self._skip_tags()
        if self.seq_depth >= _CBOR_MAX_DEPTH:
            raise Error("morph.cbor: maximum array nesting depth exceeded")
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major != 4:
            raise Error(
                "morph.cbor: expected array (major 4), got major "
                + String(Int(major))
            )
        if ai == 31:
            self.seq_rem[self.seq_depth] = -1
            self.seq_depth += 1
            return -1
        var count = Int(self._read_arg(ai))
        self.seq_rem[self.seq_depth] = count
        self.seq_depth += 1
        return count

    @always_inline
    def decode_seq_next(mut self, first: Bool) raises -> Bool:
        var top = self.seq_depth - 1
        var rem = self.seq_rem[top]
        if rem < 0:
            if self.r.eof():
                raise Error("morph.cbor: unexpected EOF in indefinite array")
            if self.r.peek() == 0xFF:
                self.r.pos += 1
                self.seq_depth = top
                return False
            return True
        if rem == 0:
            self.seq_depth = top
            return False
        self.seq_rem[top] = rem - 1
        return True

    @always_inline
    def decode_map_begin(mut self) raises -> Int:
        self._skip_tags()
        if self.map_depth >= _CBOR_MAX_DEPTH:
            raise Error("morph.cbor: maximum map nesting depth exceeded")
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major != 5:
            raise Error(
                "morph.cbor: expected map (major 5), got major "
                + String(Int(major))
            )
        if ai == 31:
            self.map_rem[self.map_depth] = -1
            self.map_depth += 1
            return -1
        var count = Int(self._read_arg(ai))
        self.map_rem[self.map_depth] = count
        self.map_depth += 1
        return count

    @always_inline
    def decode_map_next(mut self, first: Bool) raises -> Bool:
        var top = self.map_depth - 1
        var rem = self.map_rem[top]
        if rem < 0:
            if self.r.eof():
                raise Error("morph.cbor: unexpected EOF in indefinite map")
            if self.r.peek() == 0xFF:
                self.r.pos += 1
                self.map_depth = top
                return False
            return True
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
        if depth >= _CBOR_MAX_DEPTH:
            raise Error("morph.cbor: maximum nesting depth exceeded")
        self._skip_tags()
        var b = self.r.read_u8()
        var major = b >> 5
        var ai = b & 0x1F
        if major == 0 or major == 1:
            _ = self._read_arg(ai)
        elif major == 2 or major == 3:
            if ai == 31:
                while True:
                    var cb = self.r.read_u8()
                    if cb == 0xFF:
                        break
                    if (cb >> 5) != major or (cb & 0x1F) == 31:
                        raise Error(
                            "morph.cbor: invalid chunk in indefinite string"
                        )
                    var clen = Int(self._read_arg(cb & 0x1F))
                    _ = self.r.read_bytes(clen)
            else:
                var n = Int(self._read_arg(ai))
                _ = self.r.read_bytes(n)
        elif major == 4:
            if ai == 31:
                while True:
                    if self.r.eof():
                        raise Error(
                            "morph.cbor: unexpected EOF in indefinite array"
                        )
                    if self.r.peek() == 0xFF:
                        self.r.pos += 1
                        break
                    self._decode_skip_depth(depth + 1)
            else:
                var count = Int(self._read_arg(ai))
                for _ in range(count):
                    self._decode_skip_depth(depth + 1)
        elif major == 5:
            if ai == 31:
                while True:
                    if self.r.eof():
                        raise Error(
                            "morph.cbor: unexpected EOF in indefinite map"
                        )
                    if self.r.peek() == 0xFF:
                        self.r.pos += 1
                        break
                    self._decode_skip_depth(depth + 1)
                    self._decode_skip_depth(depth + 1)
            else:
                var count = Int(self._read_arg(ai))
                for _ in range(count * 2):
                    self._decode_skip_depth(depth + 1)
        elif major == 6:
            _ = self._read_arg(ai)
            self._decode_skip_depth(depth + 1)
        else:
            # Major 7: simple values & floats
            if ai <= 23:
                pass
            elif ai == 24:
                _ = self.r.read_u8()
            elif ai == 25:
                _ = self.r.read_bytes(2)
            elif ai == 26:
                _ = self.r.read_bytes(4)
            elif ai == 27:
                _ = self.r.read_bytes(8)
            else:
                raise Error(
                    "morph.cbor: invalid simple/float additional info "
                    + String(Int(ai))
                )


# ===========================================================================
# Public API
# ===========================================================================


def to_cbor[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    as_array: Bool = False,
](value: T) raises -> List[UInt8]:
    """Serialize any Mojo struct or container into RFC 8949 CBOR bytes.

    Set ``as_array=True`` to serialize structs as compact positional arrays.
    """
    var enc = CborEncoder(capacity=256)
    encode_value[
        T, CborEncoder, rename, skip_private, omit_none, False, as_array
    ](value, enc)
    return enc^.finish()


def to_cbor_file[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    as_array: Bool = False,
](value: T, path: String) raises:
    """Serialize ``value`` to CBOR and write directly to ``path``."""
    var bytes = to_cbor[T, rename, skip_private, omit_none, as_array](value)
    write_file_bytes(path, Span(bytes))


def from_cbor_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    as_array: Bool = False,
](data: Span[UInt8, o]) raises -> T:
    """Deserialize CBOR bytes into ``T`` with zero-copy ``BorrowedStr[o]``."""
    var dec = CborDecoder(data)
    var res = decode_value[
        T,
        CborDecoder[o],
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        as_array=as_array,
    ](dec)
    if not dec.r.eof():
        raise Error("morph.cbor: unexpected trailing bytes")
    return res^


def from_cbor[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    as_array: Bool = False,
](data: Span[UInt8, _]) raises -> T:
    """Deserialize CBOR bytes into ``T``."""
    return from_cbor_borrowed[
        T,
        data.origin,
        rename,
        skip_private,
        default_if_missing,
        strict,
        as_array,
    ](data)


def from_cbor_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    as_array: Bool = False,
](path: String) raises -> T:
    """Read a CBOR binary file from disk and deserialize into ``T``."""
    var data = read_file_bytes(path)
    return from_cbor[
        T, rename, skip_private, default_if_missing, strict, as_array
    ](Span(data))
