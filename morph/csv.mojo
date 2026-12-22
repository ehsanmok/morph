"""High-performance RFC 4180 CSV serialization and deserialization via reflection.

Uses a single-pass SIMD delimiter/quote/newline scanner over UTF-8 bytes,
a precomputed header-to-field index map (computed once per CSV document),
and direct ``ByteWriter`` output without intermediate per-cell allocations.

Supports:
- All scalar types (``Int``, ``Int8..64``, ``UInt``, ``UInt8..64``,
  ``Float32``, ``Float64``, ``Bool``, ``String``)
- Zero-copy ``BorrowedStr[o]`` (for unquoted cells without ``""`` escapes)
- ``Optional[T]`` (empty cell -> ``None``)
- ``List[T]`` (pipe-delimited ``a|b|c`` inside a cell)
- Flattened nested structs using dot-separated column headers (``address.city``)
- Custom delimiters (default comma ``,``, or tab ``\\t`` for TSV, ``;``, etc.)
- Non-``Defaultable`` structs via ``MaybeUninit[T]`` + ``FieldMask``

Usage::

    from morph.csv import to_csv, to_csv_multi, from_csv

    @fieldwise_init
    struct Record(Copyable, Movable):
        var name: String
        var age: Int32

    var rows = from_csv[Record]("name,age\\nAlice,30\\nBob,25\\n")
"""

from std.collections import List, Optional
from std.builtin.rebind import downcast, rebind
from std.bit import count_trailing_zeros
from std.memory import MaybeUninit, pack_bits

from morph._internal.writer import ByteWriter
from morph._internal.reader import ByteReader
from morph._internal.bitmask import FieldMask, destroy_written
from morph.reflect import (
    MorphBase,
    MorphOptional,
    is_private_name,
    is_struct_type,
    is_optional_type,
)
from morph.rename import comptime_rename
from morph.serde import (
    BorrowedStr,
    MorphSerialize,
    Serializable,
    _MorphEmit,
)
from morph.format import read_file_bytes, write_file_bytes


# ===========================================================================
# Flat column schema helpers (supports nested struct flattening)
# ===========================================================================


@always_inline
def _is_flat_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, _MorphEmit)
        and not conforms_to(T, MorphSerialize)
        and not conforms_to(T, Serializable)
        and reflect[T].field_count() > 0
    )


def _collect_headers[
    T: AnyType, rename: StaticString, skip_private: Bool
](mut out: List[String], prefix: String):
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()
    comptime for i in range(count):
        comptime if not (skip_private and is_private_name[names[i]]()):
            comptime wire = comptime_rename[names[i], rename]
            var col = String(wire) if prefix.byte_length() == 0 else (
                prefix + "." + String(wire)
            )
            comptime ft = types[i]
            comptime if _is_flat_struct[ft]():
                _collect_headers[ft, rename, skip_private](out, col)
            else:
                out.append(col^)


# ===========================================================================
# Cell Serializer (Retroactive via _CsvCellEmit)
# ===========================================================================


trait _CsvCellEmit:
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        ...


__extension SIMD(_CsvCellEmit):
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                w.write_bool(Bool(self))
            elif Self.dtype == DType.int64:
                w.write_int(rebind[Int64](self))
            elif Self.dtype == DType.int32:
                w.write_int(Int64(rebind[Int32](self)))
            elif Self.dtype == DType.int16:
                w.write_int(Int64(rebind[Int16](self)))
            elif Self.dtype == DType.int8:
                w.write_int(Int64(rebind[Int8](self)))
            elif Self.dtype == DType.uint64:
                w.write_uint(rebind[UInt64](self))
            elif Self.dtype == DType.uint32:
                w.write_uint(UInt64(rebind[UInt32](self)))
            elif Self.dtype == DType.uint16:
                w.write_uint(UInt64(rebind[UInt16](self)))
            elif Self.dtype == DType.uint8:
                w.write_uint(UInt64(rebind[UInt8](self)))
            elif Self.dtype == DType.float64:
                w.write_float(rebind[Float64](self))
            elif Self.dtype == DType.float32:
                w.write_float(Float64(rebind[Float32](self)))
            elif Self.dtype == DType.int:
                w.write_int(Int64(rebind[Int](self)))
            elif Self.dtype == DType.uint:
                w.write_uint(UInt64(rebind[UInt](self)))
            else:
                w.write_csv_string(String(self).as_bytes(), delim)
        else:
            var tmp = ByteWriter(capacity=64)
            comptime for i in range(Self.length):
                comptime if i > 0:
                    tmp.write_byte(0x7C)  # '|'
                var lane = self[i]
                lane._write_csv_cell(tmp, 0x7C)
            var bytes = tmp^.finish()
            w.write_csv_string(Span(bytes), delim)


__extension Bool(_CsvCellEmit):
    @always_inline
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        w.write_bool(self)


__extension String(_CsvCellEmit):
    @always_inline
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        w.write_csv_string(self.as_bytes(), delim)


__extension BorrowedStr(_CsvCellEmit):
    @always_inline
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        w.write_csv_string(self.as_bytes(), delim)


__extension Optional(_CsvCellEmit):
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        if not self:
            return
        comptime assert conforms_to(
            Self.T, _CsvCellEmit
        ), "morph.csv: Optional element type not supported in CSV"
        rebind[downcast[Self.T, _CsvCellEmit]](self.value())._write_csv_cell(
            w, delim
        )


__extension List(_CsvCellEmit):
    def _write_csv_cell(self, mut w: ByteWriter, delim: UInt8) raises:
        comptime assert conforms_to(
            Self.T, _CsvCellEmit
        ), "morph.csv: List element type not supported in CSV"
        var n = len(self)
        if n == 0:
            return
        var tmp = ByteWriter(capacity=64)
        for i in range(n):
            if i > 0:
                tmp.write_byte(0x7C)  # '|'
            rebind[downcast[Self.T, _CsvCellEmit]](self[i])._write_csv_cell(
                tmp, 0x7C
            )
        var bytes = tmp^.finish()
        w.write_csv_string(Span(bytes), delim)


def _write_csv_struct_cells[
    T: AnyType, skip_private: Bool
](value: T, mut w: ByteWriter, delim: UInt8, mut first: Bool) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime if not (skip_private and is_private_name[names[i]]()):
            comptime ft = types[i]
            ref field = reflect[T].field_ref[i](value)
            comptime if _is_flat_struct[ft]():
                _write_csv_struct_cells[ft, skip_private](
                    rebind[ft](field), w, delim, first
                )
            else:
                if not first:
                    w.write_byte(delim)
                first = False
                comptime if conforms_to(ft, _CsvCellEmit):
                    rebind[downcast[ft, _CsvCellEmit]](field)._write_csv_cell(
                        w, delim
                    )
                else:
                    comptime assert False, (
                        "morph.csv: unsupported field type for CSV serialization: "
                        + reflect[ft].name()
                    )


# ===========================================================================
# Cell Deserializer (Retroactive via _CsvCellParse)
# ===========================================================================


trait _CsvCellParse:
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        ...


@always_inline
def _trim_cell[co: ImmOrigin](span: Span[UInt8, co]) -> Span[UInt8, co]:
    var s = 0
    var e = len(span)
    while s < e and (span[s] == 0x20 or span[s] == 0x09 or span[s] == 0x0D):
        s += 1
    while e > s and (
        span[e - 1] == 0x20 or span[e - 1] == 0x09 or span[e - 1] == 0x0D
    ):
        e -= 1
    return Span[UInt8, co](
        unsafe_ptr=span.unsafe_ptr().unsafe_offset(s), length=e - s
    )


def _unescape_csv_cell(span: Span[UInt8, _]) -> String:
    var n = len(span)
    var w = ByteWriter(capacity=n)
    var i = 0
    while i < n:
        var b = span[i]
        if b == 0x22 and i + 1 < n and span[i + 1] == 0x22:
            w.write_byte(0x22)
            i += 2
        else:
            w.write_byte(b)
            i += 1
    return w^.finish_string()


def _parse_csv_int[dtype: DType](span: Span[UInt8, _]) raises -> Scalar[dtype]:
    var t = _trim_cell(span)
    var r = ByteReader(t)
    var v = r.read_json_int[dtype]()
    if r.pos != len(r.data):
        raise Error("morph.csv: trailing characters in integer cell")
    return v


def _parse_csv_float[dtype: DType](span: Span[UInt8, _]) raises -> Scalar[dtype]:
    var t = _trim_cell(span)
    var r = ByteReader(t)
    var v = r.read_json_float[dtype]()
    if r.pos != len(r.data):
        raise Error("morph.csv: trailing characters in float cell")
    return v


def _parse_csv_bool(span: Span[UInt8, _]) raises -> Bool:
    var t = _trim_cell(span)
    var n = len(t)
    if n == 1:
        var b = t[0]
        if b == 0x31 or b == 0x74 or b == 0x54 or b == 0x79 or b == 0x59:
            return True
        if b == 0x30 or b == 0x66 or b == 0x46 or b == 0x6E or b == 0x4E:
            return False
    elif n == 4:
        if (
            (t[0] == 0x74 or t[0] == 0x54)
            and (t[1] == 0x72 or t[1] == 0x52)
            and (t[2] == 0x75 or t[2] == 0x55)
            and (t[3] == 0x65 or t[3] == 0x45)
        ):
            return True
    elif n == 5:
        if (
            (t[0] == 0x66 or t[0] == 0x46)
            and (t[1] == 0x61 or t[1] == 0x41)
            and (t[2] == 0x6C or t[2] == 0x4C)
            and (t[3] == 0x73 or t[3] == 0x53)
            and (t[4] == 0x65 or t[4] == 0x45)
        ):
            return False
    raise Error("morph.csv: invalid boolean cell")


__extension SIMD(_CsvCellParse):
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                return rebind[Self](_parse_csv_bool(span))
            elif (
                Self.dtype == DType.int64
                or Self.dtype == DType.int32
                or Self.dtype == DType.int16
                or Self.dtype == DType.int8
                or Self.dtype == DType.int
            ):
                return rebind[Self](_parse_csv_int[Self.dtype](span))
            elif (
                Self.dtype == DType.uint64
                or Self.dtype == DType.uint32
                or Self.dtype == DType.uint16
                or Self.dtype == DType.uint8
                or Self.dtype == DType.uint
            ):
                return rebind[Self](_parse_csv_int[Self.dtype](span))
            elif Self.dtype == DType.float64 or Self.dtype == DType.float32:
                return rebind[Self](_parse_csv_float[Self.dtype](span))
            else:
                comptime assert False, "morph.csv: unsupported SIMD dtype"
        else:
            var res = Self()
            var n = len(span)
            var start = 0
            var lane = 0
            for i in range(n + 1):
                if i == n or span[i] == 0x7C:
                    if lane >= Int(Self.length):
                        raise Error("morph.csv: too many lanes in SIMD cell")
                    var part = Span[UInt8, co](
                        unsafe_ptr=span.unsafe_ptr().unsafe_offset(start),
                        length=i - start,
                    )
                    res[lane] = Scalar[Self.dtype]._parse_csv_cell(part, False)
                    lane += 1
                    start = i + 1
            if lane != Int(Self.length):
                raise Error("morph.csv: wrong lane count in SIMD cell")
            return res


__extension Bool(_CsvCellParse):
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        return _parse_csv_bool(span)


__extension String(_CsvCellParse):
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        if is_quoted:
            return _unescape_csv_cell(span)
        return String(unsafe_from_utf8=span)


__extension BorrowedStr(_CsvCellParse):
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        comptime if Span[UInt8, co] == Span[UInt8, Self.o]:
            if is_quoted:
                var has_escaped = False
                for i in range(len(span)):
                    if span[i] == 0x22:
                        has_escaped = True
                        break
                if has_escaped:
                    return Self(owned=_unescape_csv_cell(span))
            return Self(rebind[Span[UInt8, Self.o]](span))
        else:
            if is_quoted:
                return Self(owned=_unescape_csv_cell(span))
            return Self(owned=String(unsafe_from_utf8=span))


__extension Optional(_CsvCellParse):
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        if len(span) == 0 and not is_quoted:
            return None
        comptime assert conforms_to(
            Self.T, _CsvCellParse & MorphBase
        ), "morph.csv: Optional element type not supported"
        comptime Inner = downcast[Self.T, _CsvCellParse & MorphBase]
        var val = Inner._parse_csv_cell(span, is_quoted)
        var out = MaybeUninit[Self]()
        var ptr = out.unsafe_ptr().unsafe_bitcast[Optional[Inner]]()
        ptr.unsafe_write(Optional[Inner](val^))
        return out^.unsafe_assume_init()


__extension List(_CsvCellParse):
    @staticmethod
    def _parse_csv_cell[
        co: ImmOrigin
    ](span: Span[UInt8, co], is_quoted: Bool) raises -> Self:
        comptime assert conforms_to(
            Self.T, _CsvCellParse & MorphBase
        ), "morph.csv: List element type not supported"
        comptime Elem = downcast[Self.T, _CsvCellParse & MorphBase]
        var typed = List[Elem]()
        if len(span) > 0:
            if is_quoted:
                var owned_buf = _unescape_csv_cell(span)
                var bytes = owned_buf.as_bytes()
                var n = len(bytes)
                var start = 0
                for i in range(n + 1):
                    if i == n or bytes[i] == 0x7C:
                        var part = Span(
                            unsafe_ptr=bytes.unsafe_ptr().unsafe_offset(start),
                            length=i - start,
                        )
                        typed.append(Elem._parse_csv_cell(part, False))
                        start = i + 1
            else:
                var n = len(span)
                var start = 0
                for i in range(n + 1):
                    if i == n or span[i] == 0x7C:
                        var part = Span[UInt8, co](
                            unsafe_ptr=span.unsafe_ptr().unsafe_offset(start),
                            length=i - start,
                        )
                        typed.append(Elem._parse_csv_cell(part, False))
                        start = i + 1
        var out = MaybeUninit[Self]()
        var ptr = out.unsafe_ptr().unsafe_bitcast[List[Elem]]()
        ptr.unsafe_write(typed^)
        return out^.unsafe_assume_init()


# ===========================================================================
# Single-Pass SIMD CSV Row Scanner
# ===========================================================================


struct _CellSpan(Copyable, Movable):
    var start: Int
    var end: Int
    var quoted: Bool

    def __init__(out self, start: Int, end: Int, quoted: Bool):
        self.start = start
        self.end = end
        self.quoted = quoted


@always_inline
def _scan_unquoted_end(
    ptr: Pointer[UInt8, _], pos: Int, length: Int, delim: UInt8
) -> Int:
    """SIMD scan for next delimiter, '\\n', or '\\r'."""
    comptime width = 16
    var i = pos
    var v_delim = SIMD[DType.uint8, width](delim)
    var v_nl = SIMD[DType.uint8, width](0x0A)
    var v_cr = SIMD[DType.uint8, width](0x0D)
    while i + width <= length:
        var chunk = ptr.unsafe_load[width=width, alignment=1](i)
        var hit = chunk.eq(v_delim) | chunk.eq(v_nl) | chunk.eq(v_cr)
        var bits = Int(pack_bits(hit))
        if bits != 0:
            return i + count_trailing_zeros(bits)
        i += width
    while i < length:
        var b = ptr.unsafe_offset(i)[]
        if b == delim or b == 0x0A or b == 0x0D:
            return i
        i += 1
    return i


def _scan_csv_row(
    ptr: Pointer[UInt8, _],
    mut pos: Int,
    length: Int,
    delim: UInt8,
    mut out_cells: List[_CellSpan],
) raises -> Bool:
    """Scan one RFC 4180 CSV row into `out_cells`. Returns False at EOF."""
    out_cells.clear()
    while pos < length and (
        ptr.unsafe_offset(pos)[] == 0x0A or ptr.unsafe_offset(pos)[] == 0x0D
    ):
        pos += 1
    if pos >= length:
        return False

    while True:
        if pos < length and ptr.unsafe_offset(pos)[] == 0x22:  # '"'
            pos += 1
            var start = pos
            var closed = False
            while pos < length:
                if ptr.unsafe_offset(pos)[] == 0x22:
                    if (
                        pos + 1 < length
                        and ptr.unsafe_offset(pos + 1)[] == 0x22
                    ):
                        pos += 2
                        continue
                    out_cells.append(_CellSpan(start, pos, True))
                    pos += 1
                    closed = True
                    break
                pos += 1
            if not closed:
                raise Error("morph.csv: unterminated quoted field")
            while pos < length and (
                ptr.unsafe_offset(pos)[] == 0x20
                or ptr.unsafe_offset(pos)[] == 0x09
            ):
                pos += 1
            if pos >= length:
                return True
            var next_b = ptr.unsafe_offset(pos)[]
            if next_b == delim:
                pos += 1
                continue
            if next_b == 0x0D:
                pos += 1
                if pos < length and ptr.unsafe_offset(pos)[] == 0x0A:
                    pos += 1
                return True
            if next_b == 0x0A:
                pos += 1
                return True
            raise Error("morph.csv: unexpected character after closing quote")
        else:
            var start = pos
            pos = _scan_unquoted_end(ptr, pos, length, delim)
            out_cells.append(_CellSpan(start, pos, False))
            if pos >= length:
                return True
            var next_b = ptr.unsafe_offset(pos)[]
            if next_b == delim:
                pos += 1
                continue
            if next_b == 0x0D:
                pos += 1
                if pos < length and ptr.unsafe_offset(pos)[] == 0x0A:
                    pos += 1
                return True
            if next_b == 0x0A:
                pos += 1
                return True
            return True


# ===========================================================================
# Flat Struct Decoder Using Precomputed Column Mapping
# ===========================================================================


def _decode_csv_struct_at[
    T: MorphBase,
    o: ImmOrigin,
    skip_private: Bool,
    default_if_missing: Bool,
](
    data: Span[UInt8, o],
    cells: List[_CellSpan],
    field_to_col: List[Int],
    mut flat_cursor: Int,
) raises -> T:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    var slot = MaybeUninit[T]()
    var mask = FieldMask[count]()

    try:
        comptime for i in range(count):
            comptime fname = names[i]
            comptime ft = types[i]
            ref field = reflect[T].field_ref[i](slot.unsafe_ptr()[])
            var fptr = Pointer(to=field)

            comptime if skip_private and is_private_name[fname]():
                comptime if conforms_to(ft, Defaultable & MorphBase):
                    comptime DefT = downcast[ft, Defaultable & MorphBase]
                    fptr.unsafe_bitcast[DefT]().unsafe_write(DefT())
                    mask.set(i)
                else:
                    raise Error(
                        "morph.csv: skipped private field '"
                        + String(fname)
                        + "' is not Defaultable"
                    )
            elif _is_flat_struct[ft]():
                comptime SubT = downcast[ft, MorphBase]
                var sub = _decode_csv_struct_at[
                    SubT, o, skip_private, default_if_missing
                ](data, cells, field_to_col, flat_cursor)
                fptr.unsafe_bitcast[SubT]().unsafe_write(sub^)
                mask.set(i)
            else:
                var col_idx = field_to_col[flat_cursor]
                flat_cursor += 1
                if col_idx >= 0 and col_idx < len(cells):
                    ref cell = cells[col_idx]
                    var cspan = Span[UInt8, o](
                        unsafe_ptr=data.unsafe_ptr().unsafe_offset(cell.start),
                        length=cell.end - cell.start,
                    )
                    comptime assert conforms_to(
                        ft, _CsvCellParse & MorphBase
                    ), "morph.csv: unsupported field type: " + reflect[
                        ft
                    ].name()
                    comptime CellT = downcast[ft, _CsvCellParse & MorphBase]
                    var val = CellT._parse_csv_cell(cspan, cell.quoted)
                    fptr.unsafe_bitcast[CellT]().unsafe_write(val^)
                    mask.set(i)
                else:
                    comptime if is_optional_type[ft]():
                        comptime OptT = downcast[ft, Defaultable & MorphBase]
                        fptr.unsafe_bitcast[OptT]().unsafe_write(OptT())
                        mask.set(i)
                    elif default_if_missing:
                        comptime if conforms_to(ft, Defaultable & MorphBase):
                            comptime DefT = downcast[ft, Defaultable & MorphBase]
                            fptr.unsafe_bitcast[DefT]().unsafe_write(
                                DefT()
                            )
                            mask.set(i)
                        else:
                            raise Error(
                                "morph.csv: missing column '"
                                + String(fname)
                                + "' and field is not Defaultable"
                            )
                    else:
                        raise Error(
                            "morph.csv: missing required column '"
                            + String(fname)
                            + "'"
                        )
    except e:
        destroy_written[T](slot.unsafe_ptr()[], mask)
        slot^.unsafe_forget()
        raise e^

    return slot^.unsafe_assume_init()


def _build_field_to_col[
    T: AnyType, rename: StaticString, skip_private: Bool
](header_cols: List[String]) -> List[Int]:
    var expected = List[String]()
    _collect_headers[T, rename, skip_private](expected, String(""))
    var mapping = List[Int](capacity=len(expected))
    for i in range(len(expected)):
        var found = -1
        for j in range(len(header_cols)):
            if header_cols[j] == expected[i]:
                found = j
                break
        mapping.append(found)
    return mapping^


# ===========================================================================
# Public Serialization API
# ===========================================================================


def csv_header[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    delimiter: UInt8 = 0x2C,
]() -> String:
    """Return the CSV header line for struct ``T`` (flattening nested structs)."""
    var cols = List[String]()
    _collect_headers[T, rename, skip_private](cols, String(""))
    var w = ByteWriter(capacity=128)
    for i in range(len(cols)):
        if i > 0:
            w.write_byte(delimiter)
        w.write_csv_string(cols[i].as_bytes(), delimiter)
    return w^.finish_string()


def to_csv_row[
    T: AnyType,
    skip_private: Bool = False,
    delimiter: UInt8 = 0x2C,
](value: T) raises -> String:
    """Serialize one struct instance as a single CSV data row (no header)."""
    var w = ByteWriter(capacity=128)
    var first = True
    _write_csv_struct_cells[T, skip_private](value, w, delimiter, first)
    return w^.finish_string()


def to_csv[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    delimiter: UInt8 = 0x2C,
](value: T) raises -> String:
    """Serialize a single struct as CSV with header + one data row."""
    var w = ByteWriter(capacity=256)
    var cols = List[String]()
    _collect_headers[T, rename, skip_private](cols, String(""))
    for i in range(len(cols)):
        if i > 0:
            w.write_byte(delimiter)
        w.write_csv_string(cols[i].as_bytes(), delimiter)
    w.write_byte(0x0A)
    var first = True
    _write_csv_struct_cells[T, skip_private](value, w, delimiter, first)
    return w^.finish_string()


def to_csv_multi[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    delimiter: UInt8 = 0x2C,
](values: List[T]) raises -> String:
    """Serialize a ``List[T]`` as a full CSV document (header + N rows)."""
    var w = ByteWriter(capacity=max(256, len(values) * 64))
    var cols = List[String]()
    _collect_headers[T, rename, skip_private](cols, String(""))
    for i in range(len(cols)):
        if i > 0:
            w.write_byte(delimiter)
        w.write_csv_string(cols[i].as_bytes(), delimiter)
    w.write_byte(0x0A)
    for r in range(len(values)):
        var first = True
        _write_csv_struct_cells[T, skip_private](values[r], w, delimiter, first)
        w.write_byte(0x0A)
    return w^.finish_string()


def to_csv_bytes[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    delimiter: UInt8 = 0x2C,
](values: List[T]) raises -> List[UInt8]:
    """Serialize a ``List[T]`` as UTF-8 CSV bytes."""
    var w = ByteWriter(capacity=max(256, len(values) * 64))
    var cols = List[String]()
    _collect_headers[T, rename, skip_private](cols, String(""))
    for i in range(len(cols)):
        if i > 0:
            w.write_byte(delimiter)
        w.write_csv_string(cols[i].as_bytes(), delimiter)
    w.write_byte(0x0A)
    for r in range(len(values)):
        var first = True
        _write_csv_struct_cells[T, skip_private](values[r], w, delimiter, first)
        w.write_byte(0x0A)
    return w^.finish()


def to_csv_file[
    T: AnyType,
    rename: StaticString = "none",
    skip_private: Bool = False,
    delimiter: UInt8 = 0x2C,
](values: List[T], path: String) raises:
    """Serialize a ``List[T]`` and write it directly to a CSV file."""
    var bytes = to_csv_bytes[T, rename, skip_private, delimiter](values)
    write_file_bytes(path, Span(bytes))


# ===========================================================================
# Public Deserialization API
# ===========================================================================


def from_csv_row[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    delimiter: UInt8 = 0x2C,
](header: List[String], row: String) raises -> T:
    """Deserialize a single CSV row string into struct ``T``."""
    var data = row.as_bytes()
    var mapping = _build_field_to_col[T, rename, skip_private](header)
    var cells = List[_CellSpan](capacity=len(header))
    var pos = 0
    if not _scan_csv_row(data.unsafe_ptr(), pos, len(data), delimiter, cells):
        raise Error("morph.csv: empty CSV row")
    if len(cells) != len(header):
        raise Error(
            "morph.csv: column count mismatch: header has "
            + String(len(header))
            + " columns, row has "
            + String(len(cells))
        )
    var flat_cursor = 0
    return _decode_csv_struct_at[
        T, data.origin, skip_private, default_if_missing
    ](data, cells, mapping, flat_cursor)


def from_csv_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    delimiter: UInt8 = 0x2C,
](data: Span[UInt8, o]) raises -> List[T]:
    """Deserialize CSV bytes into ``List[T]`` with zero-copy ``BorrowedStr[o]`` support."""
    var ptr = data.unsafe_ptr()
    var length = len(data)
    var pos = 0

    if (
        length >= 3
        and ptr.unsafe_offset(0)[] == 0xEF
        and ptr.unsafe_offset(1)[] == 0xBB
        and ptr.unsafe_offset(2)[] == 0xBF
    ):
        pos = 3

    var header_cells = List[_CellSpan](capacity=16)
    if not _scan_csv_row(ptr, pos, length, delimiter, header_cells):
        raise Error("morph.csv: input must have at least a header line")

    var header = List[String](capacity=len(header_cells))
    for hi in range(len(header_cells)):
        ref hc = header_cells[hi]
        var hspan = Span[UInt8, o](
            unsafe_ptr=ptr.unsafe_offset(hc.start), length=hc.end - hc.start
        )
        if hc.quoted:
            header.append(_unescape_csv_cell(hspan))
        else:
            header.append(String(unsafe_from_utf8=hspan))

    var mapping = _build_field_to_col[T, rename, skip_private](header)
    var expected_cols = len(header)

    var results = List[T]()
    var cells = List[_CellSpan](capacity=expected_cols)

    while _scan_csv_row(ptr, pos, length, delimiter, cells):
        if len(cells) != expected_cols:
            raise Error(
                "morph.csv: column count mismatch: header has "
                + String(expected_cols)
                + " columns, row has "
                + String(len(cells))
            )
        var flat_cursor = 0
        var row_val = _decode_csv_struct_at[
            T, o, skip_private, default_if_missing
        ](data, cells, mapping, flat_cursor)
        results.append(row_val^)

    return results^


def from_csv_bytes[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    delimiter: UInt8 = 0x2C,
](data: Span[UInt8, _]) raises -> List[T]:
    """Deserialize a full UTF-8 CSV byte buffer into ``List[T]``."""
    return from_csv_borrowed[
        T,
        data.origin,
        rename,
        skip_private,
        default_if_missing,
        delimiter,
    ](data)


def from_csv[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    delimiter: UInt8 = 0x2C,
](csv_str: String) raises -> List[T]:
    """Deserialize a full CSV string (header + rows) into ``List[T]``."""
    return from_csv_bytes[
        T, rename, skip_private, default_if_missing, delimiter
    ](csv_str.as_bytes())


def from_csv_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    delimiter: UInt8 = 0x2C,
](path: String) raises -> List[T]:
    """Read a CSV file from disk and deserialize rows into ``List[T]``."""
    var data = read_file_bytes(path)
    return from_csv_bytes[
        T, rename, skip_private, default_if_missing, delimiter
    ](Span(data))
