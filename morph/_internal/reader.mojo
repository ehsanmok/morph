"""High-performance streaming byte reader shared across morph format decoders.

Provides:
- Zero-copy `Span[UInt8, o]` forward cursor
- SIMD whitespace and string-delimiter scanning
- Comptime SWAR key matching (zero `String` allocations per object key)
- Checked signed/unsigned integer narrowing across all widths (`Int8..UInt64`)
- Exact float parsing (Clinger fast path + `strtod` correctly-rounded fallback)
- RFC 8259 JSON string unescaping (including UTF-16 surrogate pairs) & skipping
- Big-endian binary readers for MessagePack and CBOR
"""

from std.bit import count_trailing_zeros
from std.collections import List
from std.collections.string._parsing_numbers.parsing_floats import (
    can_use_clinger_fast_path,
    clinger_fast_path,
)
from std.ffi import external_call
from std.memory import bitcast, unsafe_memcpy
from std.memory.unsafe import pack_bits
from std.sys import simd_byte_width
from std.utils.numerics import isinf

comptime DEFAULT_MAX_DEPTH: Int = 1024

comptime _QUOTE: UInt8 = 0x22
comptime _BACKSLASH: UInt8 = 0x5C
comptime _SPACE: UInt8 = 0x20
comptime _BLOCK: Int = simd_byte_width()


@fieldwise_init
struct KeySpan(ImplicitlyCopyable, Movable):
    """Borrowed byte range of a parsed key inside `ByteReader.data`."""

    var start: Int
    var end: Int
    var escaped: Bool


@always_inline
def _is_digit(c: UInt8) -> Bool:
    return c >= 0x30 and c <= 0x39


@always_inline
def _hex_val(c: UInt8) -> Int:
    if c >= 0x30 and c <= 0x39:
        return Int(c - 0x30)
    if c >= 0x61 and c <= 0x66:
        return Int(c - 0x61) + 10
    if c >= 0x41 and c <= 0x46:
        return Int(c - 0x41) + 10
    return -1


@always_inline
def _narrow_int[
    dtype: DType
](magnitude: UInt64, negative: Bool) raises -> Scalar[dtype]:
    comptime if dtype.is_signed():
        if negative:
            var limit = UInt64(Scalar[dtype].max_finite) + 1
            if magnitude > limit:
                raise Error("integer out of range for " + String(dtype))
            if magnitude == limit:
                return Scalar[dtype].min_finite
            return -Scalar[dtype](magnitude)
        if magnitude > UInt64(Scalar[dtype].max_finite):
            raise Error("integer out of range for " + String(dtype))
        return Scalar[dtype](magnitude)
    else:
        if negative:
            raise Error("negative integer for unsigned type " + String(dtype))
        if magnitude > UInt64(Scalar[dtype].max_finite):
            raise Error("integer out of range for " + String(dtype))
        return Scalar[dtype](magnitude)


def _strtod_span(data: Span[UInt8, _], start: Int, end: Int) -> Float64:
    var n = end - start
    if n < 64:
        var buf = Array[UInt8, 64](uninitialized=True)
        unsafe_memcpy(
            dest=buf.unsafe_ptr(),
            src=data.unsafe_ptr().unsafe_offset(start),
            count=n,
        )
        buf[n] = 0
        return external_call["strtod", Float64](buf.unsafe_ptr(), Int(0))
    var heap = List[UInt8](unsafe_uninit_length=n + 1)
    unsafe_memcpy(
        dest=heap.unsafe_ptr(),
        src=data.unsafe_ptr().unsafe_offset(start),
        count=n,
    )
    heap[n] = 0
    return external_call["strtod", Float64](heap.unsafe_ptr(), Int(0))


@no_inline
def validate_utf8_span(data: Span[UInt8, _], start: Int, end: Int) raises:
    """Validate RFC 3629 UTF-8 byte sequences in `data[start:end]`."""
    var i = start
    var ptr = data.unsafe_ptr()
    while i < end:
        var b0 = ptr.unsafe_offset(i)[]
        if b0 < 0x80:
            i += 1
            continue
        if b0 >= 0xC2 and b0 <= 0xDF:
            if i + 1 >= end:
                raise Error("truncated 2-byte UTF-8 sequence")
            var b1 = ptr.unsafe_offset(i + 1)[]
            if (b1 & 0xC0) != 0x80:
                raise Error("invalid UTF-8 continuation byte")
            i += 2
        elif b0 >= 0xE0 and b0 <= 0xEF:
            if i + 2 >= end:
                raise Error("truncated 3-byte UTF-8 sequence")
            var b1 = ptr.unsafe_offset(i + 1)[]
            var b2 = ptr.unsafe_offset(i + 2)[]
            if (b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80:
                raise Error("invalid UTF-8 continuation byte")
            if b0 == 0xE0 and b1 < 0xA0:
                raise Error("overlong 3-byte UTF-8 sequence")
            if b0 == 0xED and b1 >= 0xA0:
                raise Error("UTF-16 surrogate code point in UTF-8")
            i += 3
        elif b0 >= 0xF0 and b0 <= 0xF4:
            if i + 3 >= end:
                raise Error("truncated 4-byte UTF-8 sequence")
            var b1 = ptr.unsafe_offset(i + 1)[]
            var b2 = ptr.unsafe_offset(i + 2)[]
            var b3 = ptr.unsafe_offset(i + 3)[]
            if (
                (b1 & 0xC0) != 0x80
                or (b2 & 0xC0) != 0x80
                or (b3 & 0xC0) != 0x80
            ):
                raise Error("invalid UTF-8 continuation byte")
            if b0 == 0xF0 and b1 < 0x90:
                raise Error("overlong 4-byte UTF-8 sequence")
            if b0 == 0xF4 and b1 > 0x8F:
                raise Error("UTF-8 code point above U+10FFFF")
            i += 4
        else:
            raise Error("invalid UTF-8 leading byte")


def _encode_utf8(mut out: List[UInt8], cp: UInt32):
    if cp <= 0x7F:
        out.append(UInt8(cp))
    elif cp <= 0x7FF:
        out.append(UInt8(0xC0 | (cp >> 6)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    elif cp <= 0xFFFF:
        out.append(UInt8(0xE0 | (cp >> 12)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))
    else:
        out.append(UInt8(0xF0 | (cp >> 18)))
        out.append(UInt8(0x80 | ((cp >> 12) & 0x3F)))
        out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
        out.append(UInt8(0x80 | (cp & 0x3F)))


def unescape_json_span(
    data: Span[UInt8, _], start: Int, end: Int
) raises -> List[UInt8]:
    """Unescape RFC 8259 JSON string bytes `data[start:end]` into UTF-8."""
    var out = List[UInt8](capacity=end - start)
    var i = start
    while i < end:
        var c = data[i]
        if c != _BACKSLASH:
            out.append(c)
            i += 1
            continue
        i += 1
        if i >= end:
            raise Error("unterminated escape sequence in string")
        var esc = data[i]
        i += 1
        if esc == _QUOTE:
            out.append(_QUOTE)
        elif esc == _BACKSLASH:
            out.append(_BACKSLASH)
        elif esc == 0x2F:  # /
            out.append(0x2F)
        elif esc == 0x62:  # b
            out.append(0x08)
        elif esc == 0x66:  # f
            out.append(0x0C)
        elif esc == 0x6E:  # n
            out.append(0x0A)
        elif esc == 0x72:  # r
            out.append(0x0D)
        elif esc == 0x74:  # t
            out.append(0x09)
        elif esc == 0x75:  # uXXXX
            if i + 4 > end:
                raise Error("incomplete \\uXXXX escape in string")
            var h0 = _hex_val(data[i])
            var h1 = _hex_val(data[i + 1])
            var h2 = _hex_val(data[i + 2])
            var h3 = _hex_val(data[i + 3])
            if (h0 | h1 | h2 | h3) < 0:
                raise Error("invalid hex digit in \\uXXXX escape")
            var cp = UInt32((h0 << 12) | (h1 << 8) | (h2 << 4) | h3)
            i += 4
            if cp >= 0xD800 and cp <= 0xDBFF:
                if (
                    i + 6 > end
                    or data[i] != _BACKSLASH
                    or data[i + 1] != 0x75
                ):
                    raise Error("unpaired high UTF-16 surrogate in string")
                var l0 = _hex_val(data[i + 2])
                var l1 = _hex_val(data[i + 3])
                var l2 = _hex_val(data[i + 4])
                var l3 = _hex_val(data[i + 5])
                if (l0 | l1 | l2 | l3) < 0:
                    raise Error("invalid hex digit in low surrogate escape")
                var lo = UInt32((l0 << 12) | (l1 << 8) | (l2 << 4) | l3)
                if lo < 0xDC00 or lo > 0xDFFF:
                    raise Error("invalid low UTF-16 surrogate in string")
                cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
                i += 6
            elif cp >= 0xDC00 and cp <= 0xDFFF:
                raise Error("unpaired low UTF-16 surrogate in string")
            _encode_utf8(out, cp)
        else:
            raise Error("invalid escape sequence '\\" + chr(Int(esc)) + "'")
    return out^


struct ByteReader[o: ImmOrigin](Movable):
    """Forward byte cursor with SIMD/SWAR helpers for text and binary formats."""

    var data: Span[UInt8, Self.o]
    var pos: Int
    var depth: Int
    var max_depth: Int

    @always_inline
    def __init__(
        out self,
        data: Span[UInt8, Self.o],
        *,
        max_depth: Int = DEFAULT_MAX_DEPTH,
    ):
        self.data = data
        self.pos = 0
        self.depth = 0
        self.max_depth = max_depth

    @always_inline
    def eof(self) -> Bool:
        return self.pos >= len(self.data)

    @always_inline
    def remaining(self) -> Int:
        return len(self.data) - self.pos

    @always_inline
    def peek(self) -> UInt8:
        return self.data.unsafe_ptr().unsafe_offset(self.pos)[]

    @no_inline
    def error(self, msg: String) -> Error:
        var line = 1
        var col = 1
        var limit = self.pos if self.pos <= len(self.data) else len(self.data)
        for i in range(limit):
            if self.data[i] == 0x0A:
                line += 1
                col = 1
            else:
                col += 1
        return Error(
            msg
            + " (at line "
            + String(line)
            + ", col "
            + String(col)
            + ", byte "
            + String(self.pos)
            + ")"
        )

    # --- Whitespace & structural JSON scanning -----------------------

    @always_inline
    def skip_ws(mut self):
        """Skip RFC 8259 whitespace (`' '`, `'\\t'`, `'\\n'`, `'\\r'`)."""
        var n = len(self.data)
        var ptr = self.data.unsafe_ptr()
        var p = self.pos
        # Fast scalar check for the common 0-1 byte whitespace case
        if p < n:
            var b = ptr.unsafe_offset(p)[]
            if b > 0x20:
                return
            if b == 0x20 or b == 0x0A or b == 0x0D or b == 0x09:
                p += 1
            else:
                return
        # SIMD loop for indented / pretty-printed runs
        while p + _BLOCK <= n:
            var chunk = ptr.unsafe_load[width=_BLOCK](p)
            var is_ws = (
                chunk.eq(0x20)
                | chunk.eq(0x0A)
                | chunk.eq(0x0D)
                | chunk.eq(0x09)
            )
            var non_ws = Int(pack_bits(~is_ws))
            if non_ws != 0:
                self.pos = p + Int(count_trailing_zeros(UInt64(non_ws)))
                return
            p += _BLOCK
        while p < n:
            var b = ptr.unsafe_offset(p)[]
            if b == 0x20 or b == 0x0A or b == 0x0D or b == 0x09:
                p += 1
            else:
                break
        self.pos = p

    @always_inline
    def expect_object_begin(mut self) raises:
        self.skip_ws()
        if self.pos >= len(self.data) or self.peek() != 0x7B:
            raise self.error("expected '{'")
        self.pos += 1
        self.depth += 1
        if self.depth > self.max_depth:
            raise self.error("maximum nesting depth exceeded")

    @always_inline
    def expect_array_begin(mut self) raises:
        self.skip_ws()
        if self.pos >= len(self.data) or self.peek() != 0x5B:
            raise self.error("expected '['")
        self.pos += 1
        self.depth += 1
        if self.depth > self.max_depth:
            raise self.error("maximum nesting depth exceeded")

    @always_inline
    def next_member(mut self, first: Bool) raises -> Bool:
        self.skip_ws()
        if self.pos >= len(self.data):
            raise self.error("unexpected end of JSON object")
        var c = self.peek()
        if c == 0x7D:  # }
            self.pos += 1
            self.depth -= 1
            return False
        if not first:
            if c != 0x2C:  # ,
                raise self.error("expected ',' or '}' in JSON object")
            self.pos += 1
            self.skip_ws()
            if self.pos >= len(self.data):
                raise self.error("unexpected end of JSON object after ','")
        return True

    @always_inline
    def next_element(mut self, first: Bool) raises -> Bool:
        self.skip_ws()
        if self.pos >= len(self.data):
            raise self.error("unexpected end of JSON array")
        var c = self.peek()
        if c == 0x5D:  # ]
            self.pos += 1
            self.depth -= 1
            return False
        if not first:
            if c != 0x2C:  # ,
                raise self.error("expected ',' or ']' in JSON array")
            self.pos += 1
            self.skip_ws()
            if self.pos >= len(self.data):
                raise self.error("unexpected end of JSON array after ','")
        return True

    @no_inline
    def _read_json_string_slow(
        mut self, start: Int, var p: Int
    ) raises -> KeySpan:
        var n = len(self.data)
        var ptr = self.data.unsafe_ptr()
        var escaped = False
        var has_non_ascii = False
        var q = SIMD[DType.uint8, 16](_QUOTE)
        var bs = SIMD[DType.uint8, 16](_BACKSLASH)
        var sp = SIMD[DType.int8, 16](0x20)

        while True:
            while p + 16 <= n:
                var chunk = ptr.unsafe_load[width=16](p)
                var hit = (
                    chunk.eq(q)
                    | chunk.eq(bs)
                    | bitcast[DType.int8](chunk).lt(sp)
                )
                var mask = Int(pack_bits(hit))
                if mask != 0:
                    p += Int(count_trailing_zeros(UInt64(mask)))
                    break
                p += 16
            if p >= n:
                raise self.error("unterminated JSON string")
            var c = ptr.unsafe_offset(p)[]
            if c == _QUOTE:
                if has_non_ascii:
                    validate_utf8_span(self.data, start, p)
                self.pos = p + 1
                return KeySpan(start, p, escaped)
            if c == _BACKSLASH:
                escaped = True
                p += 2
                if p > n:
                    raise self.error("unterminated escape in JSON string")
                continue
            if c < _SPACE:
                raise self.error("unescaped control character in JSON string")
            if c >= 0x80:
                has_non_ascii = True
                p += 1
                while p < n and ptr.unsafe_offset(p)[] >= 0x80:
                    p += 1
                continue
            p += 1

    @always_inline
    def read_json_string_bounds(mut self) raises -> KeySpan:
        """Scan a quoted JSON string starting at current position."""
        self.skip_ws()
        var n = len(self.data)
        if self.pos >= n or self.peek() != _QUOTE:
            raise self.error("expected JSON string")
        self.pos += 1
        var start = self.pos
        var ptr = self.data.unsafe_ptr()
        if start + 16 <= n:
            var chunk = ptr.unsafe_load[width=16](start)
            var hit = (
                chunk.eq(SIMD[DType.uint8, 16](_QUOTE))
                | chunk.eq(SIMD[DType.uint8, 16](_BACKSLASH))
                | bitcast[DType.int8](chunk).lt(SIMD[DType.int8, 16](0x20))
            )
            var mask = Int(pack_bits(hit))
            if mask != 0:
                var end = start + Int(count_trailing_zeros(UInt64(mask)))
                if ptr.unsafe_offset(end)[] == _QUOTE:
                    self.pos = end + 1
                    return KeySpan(start, end, False)
                return self._read_json_string_slow(start, end)
            return self._read_json_string_slow(start, start + 16)
        return self._read_json_string_slow(start, start)

    @always_inline
    def read_json_key(mut self) raises -> KeySpan:
        var key = self.read_json_string_bounds()
        self.skip_ws()
        if self.pos >= len(self.data) or self.peek() != 0x3A:  # :
            raise self.error("expected ':' after object key")
        self.pos += 1
        return key

    @always_inline
    def key_matches[target: StaticString](self, key: KeySpan) -> Bool:
        """Comptime SWAR byte comparison for unescaped keys (zero allocations)."""
        comptime n = target.byte_length()
        if key.end - key.start != n:
            return False
        comptime if n == 0:
            return True
        var a = self.data.unsafe_ptr().unsafe_offset(key.start)
        var b = target.unsafe_ptr()
        comptime full8 = n // 8
        comptime for i in range(full8):
            comptime off = i * 8
            if a.unsafe_load[width=8, alignment=1](off) != b.unsafe_load[
                width=8, alignment=1
            ](off):
                return False
        comptime rem8 = n - full8 * 8
        comptime off8 = full8 * 8
        comptime if rem8 >= 4:
            if a.unsafe_load[width=4, alignment=1](off8) != b.unsafe_load[
                width=4, alignment=1
            ](off8):
                return False
        comptime rem4 = rem8 - (4 if rem8 >= 4 else 0)
        comptime off4 = off8 + (4 if rem8 >= 4 else 0)
        comptime if rem4 >= 2:
            if a.unsafe_load[width=2, alignment=1](off4) != b.unsafe_load[
                width=2, alignment=1
            ](off4):
                return False
        comptime rem2 = rem4 - (2 if rem4 >= 2 else 0)
        comptime off2 = off4 + (2 if rem4 >= 2 else 0)
        comptime if rem2 == 1:
            if a.unsafe_offset(off2)[] != b.unsafe_offset(off2)[]:
                return False
        return True

    def key_equals(self, key: KeySpan, target: StaticString) raises -> Bool:
        if not key.escaped:
            var n = target.byte_length()
            if key.end - key.start != n:
                return False
            var a = self.data.unsafe_ptr().unsafe_offset(key.start)
            var b = target.unsafe_ptr()
            for i in range(n):
                if a.unsafe_offset(i)[] != b.unsafe_offset(i)[]:
                    return False
            return True
        var unesc = unescape_json_span(self.data, key.start, key.end)
        var n = target.byte_length()
        if len(unesc) != n:
            return False
        var b = target.unsafe_ptr()
        for i in range(n):
            if unesc[i] != b.unsafe_offset(i)[]:
                return False
        return True

    def key_text(self, key: KeySpan) raises -> String:
        if not key.escaped:
            return String(unsafe_from_utf8=self.data[key.start : key.end])
        var unesc = unescape_json_span(self.data, key.start, key.end)
        return String(unsafe_from_utf8=unesc)

    @always_inline
    def try_match_framed_key[target: StaticString, first: Bool](mut self) -> Bool:
        """Single-shot comptime SWAR match for compact JSON `"key":` or `,"key":`."""
        comptime pat: StaticString = ('"' + target + '":') if first else (
            ',"' + target + '":'
        )
        comptime n = pat.byte_length()
        if self.pos + n > len(self.data):
            return False
        var a = self.data.unsafe_ptr().unsafe_offset(self.pos)
        var b = pat.unsafe_ptr()
        comptime full8 = n // 8
        comptime for i in range(full8):
            comptime off = i * 8
            if a.unsafe_load[width=8, alignment=1](off) != b.unsafe_load[
                width=8, alignment=1
            ](off):
                return False
        comptime rem8 = n - full8 * 8
        comptime off8 = full8 * 8
        comptime if rem8 >= 4:
            if a.unsafe_load[width=4, alignment=1](off8) != b.unsafe_load[
                width=4, alignment=1
            ](off8):
                return False
        comptime rem4 = rem8 - (4 if rem8 >= 4 else 0)
        comptime off4 = off8 + (4 if rem8 >= 4 else 0)
        comptime if rem4 >= 2:
            if a.unsafe_load[width=2, alignment=1](off4) != b.unsafe_load[
                width=2, alignment=1
            ](off4):
                return False
        comptime rem2 = rem4 - (2 if rem4 >= 2 else 0)
        comptime off2 = off4 + (2 if rem4 >= 2 else 0)
        comptime if rem2 == 1:
            if a.unsafe_offset(off2)[] != b.unsafe_offset(off2)[]:
                return False
        self.pos += n
        return True

    @always_inline
    def read_json_string(mut self) raises -> String:
        var span = self.read_json_string_bounds()
        if not span.escaped:
            return String(unsafe_from_utf8=self.data[span.start : span.end])
        var unesc = unescape_json_span(self.data, span.start, span.end)
        return String(unsafe_from_utf8=unesc)

    @always_inline
    def try_null(mut self) -> Bool:
        self.skip_ws()
        if self.pos + 4 <= len(self.data):
            var p = self.data.unsafe_ptr().unsafe_offset(self.pos)
            if p.unsafe_load[width=4, alignment=1](0) == SIMD[DType.uint8, 4](
                0x6E, 0x75, 0x6C, 0x6C
            ):
                self.pos += 4
                return True
        return False

    @always_inline
    def read_json_bool(mut self) raises -> Bool:
        self.skip_ws()
        var n = len(self.data)
        if self.pos + 4 <= n:
            var p = self.data.unsafe_ptr().unsafe_offset(self.pos)
            if p.unsafe_load[width=4, alignment=1](0) == SIMD[DType.uint8, 4](
                0x74, 0x72, 0x75, 0x65
            ):
                self.pos += 4
                return True
        if self.pos + 5 <= n:
            var p = self.data.unsafe_ptr().unsafe_offset(self.pos)
            if (
                p.unsafe_load[width=4, alignment=1](0)
                == SIMD[DType.uint8, 4](0x66, 0x61, 0x6C, 0x73)
                and p.unsafe_offset(4)[] == 0x65
            ):
                self.pos += 5
                return False
        raise self.error("expected JSON boolean")

    @always_inline
    def read_json_int[dtype: DType](mut self) raises -> Scalar[dtype]:
        self.skip_ws()
        var n = len(self.data)
        var p = self.pos
        if p >= n:
            raise self.error("expected integer")
        var ptr = self.data.unsafe_ptr()
        var neg = False
        if ptr.unsafe_offset(p)[] == 0x2D:  # -
            neg = True
            p += 1
            if p >= n:
                raise self.error("expected digits after '-'")
        var first = ptr.unsafe_offset(p)[]
        if not _is_digit(first):
            raise self.error("expected integer")
        var mag: UInt64 = 0
        if first == 0x30:
            p += 1
            if p < n and _is_digit(ptr.unsafe_offset(p)[]):
                raise self.error("leading zero in JSON number")
        else:
            var digit_start = p
            while p < n and _is_digit(ptr.unsafe_offset(p)[]):
                var d = UInt64(ptr.unsafe_offset(p)[] - 0x30)
                if p - digit_start >= 19:
                    if mag > (UInt64.max - d) // 10:
                        raise self.error("integer overflow")
                mag = mag * 10 + d
                p += 1
        if p < n:
            var c = ptr.unsafe_offset(p)[]
            if c == 0x2E or c == 0x65 or c == 0x45:
                raise self.error("expected integer, got floating-point number")
        self.pos = p
        return _narrow_int[dtype](mag, neg)

    @always_inline
    def read_json_float[dtype: DType](mut self) raises -> Scalar[dtype]:
        self.skip_ws()
        var n = len(self.data)
        var start = self.pos
        var p = start
        if p >= n:
            raise self.error("expected number")
        var ptr = self.data.unsafe_ptr()
        var neg = False
        if ptr.unsafe_offset(p)[] == 0x2D:
            neg = True
            p += 1
            if p >= n:
                raise self.error("expected digits after '-'")
        var first = ptr.unsafe_offset(p)[]
        if not _is_digit(first):
            raise self.error("expected number")

        var sig: UInt64 = 0
        var sig_digits = 0
        var frac_digits = 0
        var too_many_digits = False

        if first == 0x30:
            p += 1
            if p < n and _is_digit(ptr.unsafe_offset(p)[]):
                raise self.error("leading zero in JSON number")
        else:
            while p < n and _is_digit(ptr.unsafe_offset(p)[]):
                var d = UInt64(ptr.unsafe_offset(p)[] - 0x30)
                if sig_digits < 19:
                    sig = sig * 10 + d
                    sig_digits += 1
                else:
                    too_many_digits = True
                p += 1

        if p < n and ptr.unsafe_offset(p)[] == 0x2E:  # .
            p += 1
            if p >= n or not _is_digit(ptr.unsafe_offset(p)[]):
                raise self.error("expected digit after '.'")
            while p < n and _is_digit(ptr.unsafe_offset(p)[]):
                var d = UInt64(ptr.unsafe_offset(p)[] - 0x30)
                if sig_digits < 19:
                    if sig != 0 or d != 0:
                        sig = sig * 10 + d
                        sig_digits += 1
                    frac_digits += 1
                else:
                    too_many_digits = True
                p += 1

        var exp_val = 0
        if p < n and (
            ptr.unsafe_offset(p)[] == 0x65 or ptr.unsafe_offset(p)[] == 0x45
        ):
            p += 1
            var exp_neg = False
            if p < n and (
                ptr.unsafe_offset(p)[] == 0x2D
                or ptr.unsafe_offset(p)[] == 0x2B
            ):
                exp_neg = ptr.unsafe_offset(p)[] == 0x2D
                p += 1
            if p >= n or not _is_digit(ptr.unsafe_offset(p)[]):
                raise self.error("expected exponent digits")
            while p < n and _is_digit(ptr.unsafe_offset(p)[]):
                if exp_val < 1_000_000:
                    exp_val = exp_val * 10 + Int(ptr.unsafe_offset(p)[] - 0x30)
                p += 1
            if exp_neg:
                exp_val = -exp_val

        var total_exp = exp_val - frac_digits
        self.pos = p

        var val: Float64
        if not too_many_digits and can_use_clinger_fast_path(
            sig, Int64(total_exp)
        ):
            val = clinger_fast_path(sig, Int64(total_exp))
            if neg:
                val = -val
        else:
            val = _strtod_span(self.data, start, p)
            if isinf(val):
                raise self.error("float overflow in JSON number")
        return Scalar[dtype](val)

    def skip_json_value(mut self) raises -> Tuple[Int, Int]:
        """Validate and skip one JSON value, returning its `(start, end)` byte range."""
        self.skip_ws()
        var start = self.pos
        if self.pos >= len(self.data):
            raise self.error("expected JSON value")
        var c = self.peek()
        if c == _QUOTE:
            var span = self.read_json_string_bounds()
            if span.escaped:
                _ = unescape_json_span(self.data, span.start, span.end)
            return (start, self.pos)
        if c == 0x7B:  # {
            self.expect_object_begin()
            var first = True
            while self.next_member(first):
                first = False
                var k = self.read_json_key()
                if k.escaped:
                    _ = unescape_json_span(self.data, k.start, k.end)
                _ = self.skip_json_value()
            return (start, self.pos)
        if c == 0x5B:  # [
            self.expect_array_begin()
            var first = True
            while self.next_element(first):
                first = False
                _ = self.skip_json_value()
            return (start, self.pos)
        if c == 0x74 or c == 0x66:  # t / f
            _ = self.read_json_bool()
            return (start, self.pos)
        if c == 0x6E:  # n
            if not self.try_null():
                raise self.error("invalid literal")
            return (start, self.pos)
        if c == 0x2D or _is_digit(c):
            _ = self.read_json_float[DType.float64]()
            return (start, self.pos)
        raise self.error("unexpected character in JSON")

    def expect_eof(mut self) raises:
        self.skip_ws()
        if self.pos != len(self.data):
            raise self.error("unexpected trailing data")

    # --- Big-endian binary readers (MessagePack / CBOR) --------------

    @always_inline
    def read_u8(mut self) raises -> UInt8:
        if self.pos >= len(self.data):
            raise Error("unexpected EOF reading byte")
        var v = self.data.unsafe_ptr().unsafe_offset(self.pos)[]
        self.pos += 1
        return v

    @always_inline
    def read_be16(mut self) raises -> UInt16:
        if self.pos + 2 > len(self.data):
            raise Error("unexpected EOF reading u16")
        var p = self.data.unsafe_ptr().unsafe_offset(self.pos)
        self.pos += 2
        return (UInt16(p.unsafe_offset(0)[]) << 8) | UInt16(
            p.unsafe_offset(1)[]
        )

    @always_inline
    def read_be32(mut self) raises -> UInt32:
        if self.pos + 4 > len(self.data):
            raise Error("unexpected EOF reading u32")
        var p = self.data.unsafe_ptr().unsafe_offset(self.pos)
        self.pos += 4
        return (
            (UInt32(p.unsafe_offset(0)[]) << 24)
            | (UInt32(p.unsafe_offset(1)[]) << 16)
            | (UInt32(p.unsafe_offset(2)[]) << 8)
            | UInt32(p.unsafe_offset(3)[])
        )

    @always_inline
    def read_be64(mut self) raises -> UInt64:
        if self.pos + 8 > len(self.data):
            raise Error("unexpected EOF reading u64")
        var p = self.data.unsafe_ptr().unsafe_offset(self.pos)
        self.pos += 8
        return (
            (UInt64(p.unsafe_offset(0)[]) << 56)
            | (UInt64(p.unsafe_offset(1)[]) << 48)
            | (UInt64(p.unsafe_offset(2)[]) << 40)
            | (UInt64(p.unsafe_offset(3)[]) << 32)
            | (UInt64(p.unsafe_offset(4)[]) << 24)
            | (UInt64(p.unsafe_offset(5)[]) << 16)
            | (UInt64(p.unsafe_offset(6)[]) << 8)
            | UInt64(p.unsafe_offset(7)[])
        )

    @always_inline
    def read_be_f32(mut self) raises -> Float32:
        return bitcast[DType.float32](self.read_be32())

    @always_inline
    def read_be_f64(mut self) raises -> Float64:
        return bitcast[DType.float64](self.read_be64())

    @always_inline
    def read_bytes(mut self, count: Int) raises -> Span[UInt8, Self.o]:
        if count < 0 or self.pos + count > len(self.data):
            raise Error("unexpected EOF reading byte slice")
        var start = self.pos
        self.pos += count
        return self.data[start : start + count]
