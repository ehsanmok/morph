"""Single-buffer byte serialization sink shared by all morph format encoders.

Combines:
- Pre-sized `List[UInt8]` with `unsafe_uninit_length` and raw `pos` cursor
- Cold `ensure()` growth path and unchecked comptime word stores
- O(1) branchless integer digit count + 2-digit `.rodata` pair table
- Exact shortest round-trip Schubfach `Float64` / `Float32` formatting
- SIMD string-escape scan with bulk `unsafe_memcpy` fast path
- Big-endian binary helpers for MessagePack and CBOR
- Zero-copy `finish()` / `finish_string()` buffer moves
"""

from std.bit import count_leading_zeros
from std.builtin.globals import global_constant
from std.builtin.rebind import rebind, rebind_var
from std.collections import List
from std.memory import bitcast, unsafe_memcpy
from std.memory.unsafe import pack_bits
from std.sys.info import simd_width_of
from std.utils.numerics import isfinite, isinf, isnan

from .dtoa import to_decimal

comptime _SCAN_W = simd_width_of[DType.uint8]()

comptime _DIGIT_PAIRS: StaticString = (
    "00010203040506070809"
    "10111213141516171819"
    "20212223242526272829"
    "30313233343536373839"
    "40414243444546474849"
    "50515253545556575859"
    "60616263646566676869"
    "70717273747576777879"
    "80818283848586878889"
    "90919293949596979899"
)

comptime _HEX: StaticString = "0123456789abcdef"

comptime _QUOTE: UInt8 = 0x22
comptime _BACKSLASH: UInt8 = 0x5C
comptime _SPACE: UInt8 = 0x20


@always_inline
def _digit_pair(value: Int) -> SIMD[DType.uint8, 2]:
    return _DIGIT_PAIRS.unsafe_ptr().unsafe_load[width=2, alignment=1](
        value * 2
    )


comptime _POW10_THRESHOLDS = _make_pow10_thresholds()


def _make_pow10_thresholds(out t: Array[UInt64, 21]):
    t = Array[UInt64, 21](uninitialized=True)
    t[0] = 0
    var p: UInt64 = 10
    for i in range(1, 20):
        t[i] = p
        p *= 10
    t[20] = UInt64.max


@always_inline
def _int_digits(v: UInt64) -> Int:
    """Branchless O(1) decimal digit count via `clz` + `.rodata` table."""
    var approx = ((64 - Int(count_leading_zeros(v | 1))) * 1233) >> 12
    ref tbl = global_constant[_POW10_THRESHOLDS]()
    return approx + 1 - Int(v < tbl[approx])


@always_inline
def _write_4_digits[o: MutOrigin](dst: Pointer[UInt8, o], v: UInt32):
    var hi = Int(v // 100)
    var lo = Int(v - UInt32(hi) * 100)
    dst.unsafe_store[width=2, alignment=1](0, _digit_pair(hi))
    dst.unsafe_store[width=2, alignment=1](2, _digit_pair(lo))


@always_inline
def _write_8_digits[o: MutOrigin](dst: Pointer[UInt8, o], v: UInt32):
    var hi4 = v // 10_000
    var lo4 = v - hi4 * 10_000
    _write_4_digits(dst, hi4)
    _write_4_digits(dst.unsafe_offset(4), lo4)


@always_inline
def _write_u32_tail[
    o: MutOrigin
](dst: Pointer[UInt8, o], var v: UInt32, var write: Int):
    while write >= 2:
        var q = v // 100
        var r = Int(v - q * 100)
        v = q
        write -= 2
        dst.unsafe_store[width=2, alignment=1](write, _digit_pair(r))
    if write == 1:
        dst[] = UInt8(0x30 + Int(v))


@always_inline
def _write_uint_at[
    o: MutOrigin
](dst: Pointer[UInt8, o], var x: UInt64, count: Int):
    if count <= 8:
        _write_u32_tail(dst, UInt32(x), count)
        return
    if count <= 16:
        var hi = x // 100_000_000
        _write_8_digits(
            dst.unsafe_offset(count - 8), UInt32(x - hi * 100_000_000)
        )
        _write_u32_tail(dst, UInt32(hi), count - 8)
        return
    var hi9 = x // 100_000_000
    _write_8_digits(dst.unsafe_offset(count - 8), UInt32(x - hi9 * 100_000_000))
    var hi1 = hi9 // 100_000_000
    _write_8_digits(
        dst.unsafe_offset(count - 16), UInt32(hi9 - hi1 * 100_000_000)
    )
    _write_u32_tail(dst, UInt32(hi1), count - 16)


def _format_finite_float[
    o: MutOrigin
](base: Pointer[UInt8, o], v: Float64) -> Int:
    """Format finite `v` into `base[0..39]`, returning bytes written."""
    var bits = bitcast[DType.uint64](v)
    var off = 0
    if (bits >> 63) != 0:
        base[] = UInt8(0x2D)
        off = 1
    var magnitude = bitcast[DType.float64](bits & (UInt64.max >> 1))
    var dst = base.unsafe_offset(off)

    if magnitude == 0.0:
        dst[] = UInt8(0x30)
        dst.unsafe_offset(1)[] = UInt8(0x2E)
        dst.unsafe_offset(2)[] = UInt8(0x30)
        return off + 3

    var dec = to_decimal(magnitude)
    var sig = dec[0]
    var exponent = dec[1]
    var count = _int_digits(sig)
    var leading = exponent + count - 1

    if leading < -4 or leading > 15:
        _write_uint_at(dst, sig, count)
        var p: Int
        if count > 1:
            var tail = dst.unsafe_load[width=16, alignment=1](1)
            dst.unsafe_store[width=16, alignment=1](2, tail)
            dst.unsafe_offset(1)[] = UInt8(0x2E)
            p = count + 1
        else:
            p = 1
        var edst = dst.unsafe_offset(p)
        edst[] = UInt8(0x65)
        var eabs = leading
        if eabs < 0:
            edst.unsafe_offset(1)[] = UInt8(0x2D)
            eabs = -eabs
        else:
            edst.unsafe_offset(1)[] = UInt8(0x2B)
        if eabs < 100:
            edst.unsafe_store[width=2, alignment=1](2, _digit_pair(eabs))
            return off + p + 4
        var hundreds = eabs // 100
        edst.unsafe_offset(2)[] = UInt8(0x30 + hundreds)
        edst.unsafe_store[width=2, alignment=1](
            3, _digit_pair(eabs - hundreds * 100)
        )
        return off + p + 5

    if exponent >= 0:
        _write_uint_at(dst, sig, count)
        if exponent > 0:
            dst.unsafe_store[width=16, alignment=1](
                count, SIMD[DType.uint8, 16](0x30)
            )
        var p = count + exponent
        dst.unsafe_offset(p)[] = UInt8(0x2E)
        dst.unsafe_offset(p + 1)[] = UInt8(0x30)
        return off + p + 2

    var integer_digits = count + exponent
    if integer_digits <= 0:
        dst[] = UInt8(0x30)
        dst.unsafe_offset(1)[] = UInt8(0x2E)
        var zeros = -integer_digits
        if zeros > 0:
            dst.unsafe_store[width=4, alignment=1](
                2, SIMD[DType.uint8, 4](0x30)
            )
        var p = 2 + zeros
        _write_uint_at(dst.unsafe_offset(p), sig, count)
        return off + p + count

    _write_uint_at(dst, sig, count)
    var tail = dst.unsafe_load[width=16, alignment=1](integer_digits)
    dst.unsafe_store[width=16, alignment=1](integer_digits + 1, tail)
    dst.unsafe_offset(integer_digits)[] = UInt8(0x2E)
    return off + count + 1


@always_inline
def needs_json_escape(b: Span[UInt8, _]) -> Bool:
    """SIMD scan returning True if any byte requires JSON string escaping."""
    var n = len(b)
    var ptr = b.unsafe_ptr()
    var i = 0
    var q = SIMD[DType.uint8, _SCAN_W](_QUOTE)
    var bs = SIMD[DType.uint8, _SCAN_W](_BACKSLASH)
    var sp = SIMD[DType.uint8, _SCAN_W](_SPACE)
    while i + _SCAN_W <= n:
        var chunk = ptr.unsafe_load[width=_SCAN_W](i)
        var hit = chunk.eq(q) | chunk.eq(bs) | chunk.lt(sp)
        if Int(pack_bits(hit)) != 0:
            return True
        i += _SCAN_W
    while i < n:
        var c = b[i]
        if c == _QUOTE or c == _BACKSLASH or c < _SPACE:
            return True
        i += 1
    return False


struct _ByteWriter[as_str: Bool = False](Movable):
    """High-performance append-only byte buffer shared across all formats.

    When `as_str=True`, writes directly into a `String` buffer so
    `finish_string()` is a zero-copy move (single allocation).
    """

    comptime Storage = String if Self.as_str else List[UInt8]
    var buf: Self.Storage
    var pos: Int

    def __init__(out self, *, capacity: Int = 256):
        comptime if Self.as_str:
            if capacity > 0:
                self.buf = rebind_var[Self.Storage](
                    String(unsafe_uninit_length=capacity)
                )
            else:
                self.buf = rebind_var[Self.Storage](String())
        else:
            if capacity > 0:
                self.buf = rebind_var[Self.Storage](
                    List[UInt8](unsafe_uninit_length=capacity)
                )
            else:
                self.buf = rebind_var[Self.Storage](List[UInt8]())
        self.pos = 0

    def __init__(out self, var buf: List[UInt8]):
        comptime assert (
            not Self.as_str
        ), "List[UInt8] constructor requires ByteWriter (as_str=False)"
        self.buf = rebind_var[Self.Storage](buf^)
        self.pos = 0

    @always_inline
    def _cap(self) -> Int:
        comptime if Self.as_str:
            return Pointer(to=self.buf).unsafe_bitcast[String]()[].byte_length()
        else:
            return len(Pointer(to=self.buf).unsafe_bitcast[List[UInt8]]()[])

    @always_inline
    def _base_ptr(mut self) -> Pointer[UInt8, origin_of(self.buf)]:
        comptime if Self.as_str:
            return (
                Pointer(to=self.buf)
                .unsafe_bitcast[String]()[]
                .unsafe_ptr_mut()
                .unsafe_origin_cast[origin_of(self.buf)]()
            )
        else:
            return (
                Pointer(to=self.buf)
                .unsafe_bitcast[List[UInt8]]()[]
                .unsafe_ptr()
                .unsafe_origin_cast[origin_of(self.buf)]()
            )

    @always_inline
    def ensure(mut self, n: Int):
        var need = self.pos + n
        if need > self._cap():
            self._grow(need)

    @no_inline
    def _grow(mut self, need: Int):
        var grown = need * 2
        if grown < 256:
            grown = 256
        comptime if Self.as_str:
            Pointer(to=self.buf).unsafe_bitcast[String]()[].resize(
                unsafe_uninit_length=grown
            )
        else:
            Pointer(to=self.buf).unsafe_bitcast[List[UInt8]]()[].resize(
                unsafe_uninit_length=grown
            )

    @always_inline
    def reset(mut self):
        """Rewind cursor to zero while keeping the allocated capacity."""
        self.pos = 0

    @always_inline
    def _put(mut self, c: UInt8):
        self._base_ptr().unsafe_offset(self.pos)[] = c
        self.pos += 1

    @always_inline
    def _write_bytes_unchecked(mut self, src: Pointer[UInt8, _], count: Int):
        if count == 0:
            return
        unsafe_memcpy(
            dest=self._base_ptr().unsafe_offset(self.pos),
            src=src,
            count=count,
        )
        self.pos += count

    @always_inline
    def _write_comptime_bytes_unchecked[s: StaticString](mut self):
        comptime n = s.byte_length()
        comptime if n == 0:
            return
        var dst = self._base_ptr().unsafe_offset(self.pos)
        var src = s.unsafe_ptr()
        comptime if n <= 32:
            comptime full8 = n // 8
            comptime for i in range(full8):
                comptime off = i * 8
                dst.unsafe_store[width=8, alignment=1](
                    off, src.unsafe_load[width=8, alignment=1](off)
                )
            comptime rem8 = n - full8 * 8
            comptime off8 = full8 * 8
            comptime if rem8 >= 4:
                dst.unsafe_store[width=4, alignment=1](
                    off8, src.unsafe_load[width=4, alignment=1](off8)
                )
            comptime rem4 = rem8 - (4 if rem8 >= 4 else 0)
            comptime off4 = off8 + (4 if rem8 >= 4 else 0)
            comptime if rem4 >= 2:
                dst.unsafe_store[width=2, alignment=1](
                    off4, src.unsafe_load[width=2, alignment=1](off4)
                )
            comptime rem2 = rem4 - (2 if rem4 >= 2 else 0)
            comptime off2 = off4 + (2 if rem4 >= 2 else 0)
            comptime if rem2 == 1:
                dst.unsafe_offset(off2)[] = src.unsafe_offset(off2)[]
        else:
            unsafe_memcpy(dest=dst, src=src, count=n)
        self.pos += n

    @always_inline
    def write_byte(mut self, c: UInt8):
        self.ensure(1)
        self._put(c)

    @always_inline
    def write_bytes(mut self, data: Span[UInt8, _]):
        var n = len(data)
        if n == 0:
            return
        self.ensure(n)
        unsafe_memcpy(
            dest=self._base_ptr().unsafe_offset(self.pos),
            src=data.unsafe_ptr(),
            count=n,
        )
        self.pos += n

    @always_inline
    def write_str(mut self, s: String):
        self.write_bytes(s.as_bytes())

    @always_inline
    def write_comptime_bytes[s: StaticString](mut self):
        comptime n = s.byte_length()
        comptime if n == 0:
            return
        self.ensure(n)
        self._write_comptime_bytes_unchecked[s]()

    @always_inline
    def write_spaces(mut self, count: Int):
        if count <= 0:
            return
        self.ensure(count)
        var dst = self._base_ptr().unsafe_offset(self.pos)
        var i = 0
        while i + 8 <= count:
            dst.unsafe_store[width=8, alignment=1](i, SIMD[DType.uint8, 8](0x20))
            i += 8
        while i < count:
            dst.unsafe_offset(i)[] = 0x20
            i += 1
        self.pos += count

    # --- Scalars (unchecked and checked) -----------------------------

    @always_inline
    def _write_null_unchecked(mut self):
        self._write_comptime_bytes_unchecked["null"]()

    @always_inline
    def write_null(mut self):
        self.write_comptime_bytes["null"]()

    @always_inline
    def _write_bool_unchecked(mut self, v: Bool):
        if v:
            self._write_comptime_bytes_unchecked["true"]()
        else:
            self._write_comptime_bytes_unchecked["false"]()

    @always_inline
    def write_bool(mut self, v: Bool):
        self.ensure(5)
        self._write_bool_unchecked(v)

    @always_inline
    def _write_uint_unchecked(mut self, v: UInt64):
        var count = _int_digits(v)
        _write_uint_at(self._base_ptr().unsafe_offset(self.pos), v, count)
        self.pos += count

    @always_inline
    def write_uint(mut self, v: UInt64):
        self.ensure(20)
        self._write_uint_unchecked(v)

    @always_inline
    def _write_int_unchecked(mut self, v: Int64):
        var mag: UInt64
        if v < 0:
            self._put(0x2D)
            mag = UInt64(0) - bitcast[DType.uint64](v)
        else:
            mag = UInt64(v)
        var count = _int_digits(mag)
        _write_uint_at(
            self._base_ptr().unsafe_offset(self.pos), mag, count
        )
        self.pos += count

    @always_inline
    def write_int(mut self, v: Int64):
        self.ensure(21)
        self._write_int_unchecked(v)

    @always_inline
    def _write_float_unchecked(mut self, v: Float64):
        if not isfinite(v):
            self._write_null_unchecked()
            return
        self.pos += _format_finite_float(
            self._base_ptr().unsafe_offset(self.pos), v
        )

    @always_inline
    def write_float(mut self, v: Float64):
        self.ensure(40)
        self._write_float_unchecked(v)

    @always_inline
    def write_float_toml(mut self, v: Float64):
        """TOML 1.0 float: supports `inf`, `-inf`, `nan`."""
        if isnan(v):
            self.write_comptime_bytes["nan"]()
            return
        if isinf(v):
            if v < 0:
                self.write_comptime_bytes["-inf"]()
            else:
                self.write_comptime_bytes["inf"]()
            return
        self.write_float(v)

    @always_inline
    def write_float_yaml(mut self, v: Float64):
        """YAML 1.2 float: supports `.inf`, `-.inf`, `.nan`."""
        if isnan(v):
            self.write_comptime_bytes[".nan"]()
            return
        if isinf(v):
            if v < 0:
                self.write_comptime_bytes["-.inf"]()
            else:
                self.write_comptime_bytes[".inf"]()
            return
        self.write_float(v)

    # --- JSON / TOML / YAML / CSV strings ----------------------------

    @always_inline
    def write_json_string(mut self, data: Span[UInt8, _]):
        var n = len(data)
        if not needs_json_escape(data):
            self.ensure(n + 2)
            self._put(_QUOTE)
            self._write_bytes_unchecked(data.unsafe_ptr(), n)
            self._put(_QUOTE)
            return
        self._write_json_string_escaped(data)

    @no_inline
    def _write_json_string_escaped(mut self, data: Span[UInt8, _]):
        var n = len(data)
        self.ensure(n * 6 + 2)
        self._put(_QUOTE)
        var hex = _HEX.as_bytes()
        for i in range(n):
            var c = data[i]
            if c == _QUOTE:
                self._put(_BACKSLASH)
                self._put(_QUOTE)
            elif c == _BACKSLASH:
                self._put(_BACKSLASH)
                self._put(_BACKSLASH)
            elif c == 0x08:
                self._put(_BACKSLASH)
                self._put(0x62)
            elif c == 0x0C:
                self._put(_BACKSLASH)
                self._put(0x66)
            elif c == 0x0A:
                self._put(_BACKSLASH)
                self._put(0x6E)
            elif c == 0x0D:
                self._put(_BACKSLASH)
                self._put(0x72)
            elif c == 0x09:
                self._put(_BACKSLASH)
                self._put(0x74)
            elif c < 0x20:
                self._put(_BACKSLASH)
                self._put(0x75)
                self._put(0x30)
                self._put(0x30)
                self._put(hex[Int(c >> 4)])
                self._put(hex[Int(c & 0x0F)])
            else:
                self._put(c)
        self._put(_QUOTE)

    @always_inline
    def write_json_str(mut self, s: String):
        self.write_json_string(s.as_bytes())

    def write_csv_string(mut self, data: Span[UInt8, _], delim: UInt8 = 0x2C):
        """Write an RFC 4180 CSV field, quoting only when needed."""
        var n = len(data)
        var quote_needed = False
        for i in range(n):
            var c = data[i]
            if c == delim or c == _QUOTE or c == 0x0A or c == 0x0D:
                quote_needed = True
                break
        if not quote_needed:
            self.write_bytes(data)
            return
        self.ensure(n * 2 + 2)
        self._put(_QUOTE)
        for i in range(n):
            var c = data[i]
            if c == _QUOTE:
                self._put(_QUOTE)
                self._put(_QUOTE)
            else:
                self._put(c)
        self._put(_QUOTE)

    def write_yaml_string(mut self, data: Span[UInt8, _]):
        """Write a YAML scalar string, quoting whenever unquoted form is ambiguous."""
        var n = len(data)
        if n == 0:
            self.write_comptime_bytes['""']()
            return
        var need_quote = False
        var first = data[0]
        var last = data[n - 1]
        var first_safe = (
            (first >= 0x41 and first <= 0x5A)
            or (first >= 0x61 and first <= 0x7A)
            or first == 0x5F
        )
        if not first_safe or last == 0x20 or last == 0x09:
            need_quote = True
        elif n >= 2 and n <= 5:
            var s = StringSpan(unsafe_from_utf8=data)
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
                need_quote = True
        if not need_quote:
            for i in range(n):
                var c = data[i]
                if (
                    c < 0x20
                    or c == 0x7F
                    or c == _QUOTE
                    or c == _BACKSLASH
                    or c == 0x23  # #
                    or c == 0x3A  # :
                    or c == 0x2C  # ,
                    or c == 0x5B  # [
                    or c == 0x5D  # ]
                    or c == 0x7B  # {
                    or c == 0x7D  # }
                ):
                    need_quote = True
                    break
        if need_quote:
            self.write_json_string(data)
        else:
            self.write_bytes(data)

    # --- Big-endian binary writers (MessagePack / CBOR) --------------

    @always_inline
    def write_be16(mut self, v: UInt16):
        self.ensure(2)
        self._put(UInt8((v >> 8) & 0xFF))
        self._put(UInt8(v & 0xFF))

    @always_inline
    def write_be32(mut self, v: UInt32):
        self.ensure(4)
        self._put(UInt8((v >> 24) & 0xFF))
        self._put(UInt8((v >> 16) & 0xFF))
        self._put(UInt8((v >> 8) & 0xFF))
        self._put(UInt8(v & 0xFF))

    @always_inline
    def write_be64(mut self, v: UInt64):
        self.ensure(8)
        self._put(UInt8((v >> 56) & 0xFF))
        self._put(UInt8((v >> 48) & 0xFF))
        self._put(UInt8((v >> 40) & 0xFF))
        self._put(UInt8((v >> 32) & 0xFF))
        self._put(UInt8((v >> 24) & 0xFF))
        self._put(UInt8((v >> 16) & 0xFF))
        self._put(UInt8((v >> 8) & 0xFF))
        self._put(UInt8(v & 0xFF))

    @always_inline
    def write_be_f32(mut self, v: Float32):
        self.write_be32(bitcast[DType.uint32](v))

    @always_inline
    def write_be_f64(mut self, v: Float64):
        self.write_be64(bitcast[DType.uint64](v))

    # --- Finishing (zero-copy moves) ---------------------------------

    def finish(deinit self) -> List[UInt8]:
        """Move out the written byte buffer with zero copy."""
        comptime if Self.as_str:
            var s = rebind_var[String](self.buf^)
            s.resize(unsafe_uninit_length=self.pos)
            var sp = s.as_bytes()
            var out = List[UInt8](unsafe_uninit_length=len(sp))
            if len(sp) > 0:
                unsafe_memcpy(
                    dest=out.unsafe_ptr(), src=sp.unsafe_ptr(), count=len(sp)
                )
            return out^
        else:
            var b = rebind_var[List[UInt8]](self.buf^)
            if self.pos < len(b):
                b.resize(unsafe_uninit_length=self.pos)
            return b^

    def finish_string(deinit self) -> String:
        """Move out the written bytes as a `String` (zero-copy when `as_str=True`)."""
        comptime if Self.as_str:
            var s = rebind_var[String](self.buf^)
            if self.pos < s.byte_length():
                s.resize(unsafe_uninit_length=self.pos)
            return s^
        else:
            var b = rebind_var[List[UInt8]](self.buf^)
            if self.pos < len(b):
                b.resize(unsafe_uninit_length=self.pos)
            return String(unsafe_from_utf8=b)


comptime ByteWriter = _ByteWriter[False]
comptime StrWriter = _ByteWriter[True]
