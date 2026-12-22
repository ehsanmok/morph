"""High-performance direct streaming JSON deserializer.

Reads UTF-8 JSON bytes directly into uninitialized struct slots (`MaybeUninit[T]`)
with zero intermediate DOM allocations:
- No `Defaultable` boilerplate required on user structs unless `default_if_missing=True`.
- Optimistic in-order SWAR key matching compares 8 bytes at a time against
  compile-time renamed keys without allocating a `String` per key.
- Cold `@no_inline` fallback handles out-of-order, escaped, duplicate, and extra keys.
- Exception-safe `FieldMask` + `destroy_written` prevents leaks on partial failure.
- Zero-copy `BorrowedStr[o]` decoding via `from_json_borrowed[T](bytes)`.
- Direct streaming `read_flat[T]` without DOM roundtrips.
"""

from std.builtin.rebind import downcast, rebind
from std.collections import Dict, List, Optional, Set
from std.memory import MaybeUninit

from morph._internal.bitmask import FieldMask, destroy_written
from morph._internal.reader import (
    ByteReader,
    DEFAULT_MAX_DEPTH,
    KeySpan,
    unescape_json_span,
)
from morph.format import read_file_bytes
from morph.reflect import (
    MorphBase,
    MorphOptional,
    is_container_type,
    is_private_name,
    is_scalar_type,
)
from morph.rename import comptime_rename
from morph.serde import (
    BorrowedStr,
    Decoder,
    Deserializable,
    MorphDeserialize,
    _MorphParse,
)
from morph.json.value import Value, loads_bytes


# ===========================================================================
# JsonDecoder (implements format-agnostic `Decoder` over `ByteReader[o]`)
# ===========================================================================


struct JsonDecoder[o: ImmOrigin](Decoder, Movable):
    """Streaming JSON `Decoder` wrapping `ByteReader[o]`."""

    var r: ByteReader[Self.o]

    @always_inline
    def __init__(
        out self,
        data: Span[UInt8, Self.o],
        *,
        max_depth: Int = DEFAULT_MAX_DEPTH,
    ):
        self.r = ByteReader(data, max_depth=max_depth)

    @always_inline
    def decode_try_null(mut self) raises -> Bool:
        return self.r.try_null()

    @always_inline
    def decode_bool(mut self) raises -> Bool:
        return self.r.read_json_bool()

    @always_inline
    def decode_int[dtype: DType](mut self) raises -> Scalar[dtype]:
        return self.r.read_json_int[dtype]()

    @always_inline
    def decode_float[dtype: DType](mut self) raises -> Scalar[dtype]:
        return self.r.read_json_float[dtype]()

    @always_inline
    def decode_str(mut self) raises -> String:
        return self.r.read_json_string()

    @always_inline
    def decode_borrowed_str[bo: ImmOrigin](mut self) raises -> BorrowedStr[bo]:
        var span = self.r.read_json_string_bounds()
        if not span.escaped:
            comptime if Span[UInt8, Self.o] == Span[UInt8, bo]:
                var borrowed = Span[UInt8, bo](
                    unsafe_ptr=self.r.data.unsafe_ptr()
                    .unsafe_offset(span.start)
                    .unsafe_origin_cast[bo](),
                    length=span.end - span.start,
                )
                return BorrowedStr[bo](borrowed)
            return BorrowedStr[bo](
                String(unsafe_from_utf8=self.r.data[span.start : span.end])
            )
        var unesc = unescape_json_span(self.r.data, span.start, span.end)
        return BorrowedStr[bo](String(unsafe_from_utf8=unesc))

    def decode_bytes(mut self) raises -> List[UInt8]:
        self.r.expect_array_begin()
        var out = List[UInt8]()
        var first = True
        while self.r.next_element(first):
            first = False
            out.append(self.r.read_json_int[DType.uint8]())
        return out^

    @always_inline
    def decode_seq_begin(mut self) raises -> Int:
        self.r.expect_array_begin()
        return -1

    @always_inline
    def decode_seq_next(mut self, first: Bool) raises -> Bool:
        return self.r.next_element(first)

    @always_inline
    def decode_map_begin(mut self) raises -> Int:
        self.r.expect_object_begin()
        return -1

    @always_inline
    def decode_map_next(mut self, first: Bool) raises -> Bool:
        return self.r.next_member(first)

    @always_inline
    def decode_map_key(mut self) raises -> String:
        var k = self.r.read_json_key()
        return self.r.key_text(k)

    @always_inline
    def decode_skip(mut self) raises:
        _ = self.r.skip_json_value()


# ===========================================================================
# Ultra-hot JSON typed reader (SWAR in-order fast path + cold fallback)
# ===========================================================================


@always_inline
def _read_json_into[
    T: AnyType,
    o: ImmOrigin,
    po: MutOrigin,
    rename: StaticString,
    skip_private: Bool,
    default_if_missing: Bool,
    strict: Bool,
    no_optionals: Bool,
](mut dec: JsonDecoder[o], ptr: Pointer[T, po]) raises:
    comptime if T == String:
        ptr.unsafe_bitcast[String]().unsafe_write(dec.r.read_json_string())
    elif T == Int:
        ptr.unsafe_bitcast[Int]().unsafe_write(
            Int(dec.r.read_json_int[DType.int64]())
        )
    elif T == Bool:
        ptr.unsafe_bitcast[Bool]().unsafe_write(dec.r.read_json_bool())
    elif T == Float64:
        ptr.unsafe_bitcast[Float64]().unsafe_write(
            dec.r.read_json_float[DType.float64]()
        )
    elif T == Float32:
        ptr.unsafe_bitcast[Float32]().unsafe_write(
            dec.r.read_json_float[DType.float32]()
        )
    elif T == Float16:
        ptr.unsafe_bitcast[Float16]().unsafe_write(
            dec.r.read_json_float[DType.float16]()
        )
    elif T == Int64:
        ptr.unsafe_bitcast[Int64]().unsafe_write(
            dec.r.read_json_int[DType.int64]()
        )
    elif T == Int32:
        ptr.unsafe_bitcast[Int32]().unsafe_write(
            dec.r.read_json_int[DType.int32]()
        )
    elif T == Int16:
        ptr.unsafe_bitcast[Int16]().unsafe_write(
            dec.r.read_json_int[DType.int16]()
        )
    elif T == Int8:
        ptr.unsafe_bitcast[Int8]().unsafe_write(
            dec.r.read_json_int[DType.int8]()
        )
    elif T == UInt64:
        ptr.unsafe_bitcast[UInt64]().unsafe_write(
            dec.r.read_json_int[DType.uint64]()
        )
    elif T == UInt:
        ptr.unsafe_bitcast[UInt]().unsafe_write(
            UInt(dec.r.read_json_int[DType.uint64]())
        )
    elif T == UInt32:
        ptr.unsafe_bitcast[UInt32]().unsafe_write(
            dec.r.read_json_int[DType.uint32]()
        )
    elif T == UInt16:
        ptr.unsafe_bitcast[UInt16]().unsafe_write(
            dec.r.read_json_int[DType.uint16]()
        )
    elif T == UInt8:
        ptr.unsafe_bitcast[UInt8]().unsafe_write(
            dec.r.read_json_int[DType.uint8]()
        )
    elif T == Value:
        var span = dec.r.skip_json_value()
        ptr.unsafe_bitcast[Value]().unsafe_write(
            loads_bytes(dec.r.data[span[0] : span[1]])
        )
    elif conforms_to(T, MorphDeserialize):
        comptime C = downcast[T, MorphDeserialize & MorphBase]
        ptr.unsafe_bitcast[C]().unsafe_write(C.morph_deserialize(dec))
    elif conforms_to(T, Deserializable):
        comptime C = downcast[T, Deserializable & MorphBase]
        var span = dec.r.skip_json_value()
        var raw = String(unsafe_from_utf8=dec.r.data[span[0] : span[1]])
        ptr.unsafe_bitcast[C]().unsafe_write(C.deserialize(raw))
    elif conforms_to(T, _MorphParse):
        comptime P = downcast[T, _MorphParse]
        P._morph_parse_into[
            JsonDecoder[o],
            po,
            rename,
            skip_private,
            default_if_missing,
            strict,
            no_optionals,
        ](dec, ptr.unsafe_bitcast[P]())
    elif reflect[T].is_struct():
        _read_json_struct_into[
            T,
            o,
            po,
            rename,
            skip_private,
            default_if_missing,
            strict,
            no_optionals,
        ](dec, ptr)
    else:
        comptime assert False, (
            "morph.json: unsupported type for deserialization: "
            + reflect[T].name()
        )


def _finish_json_missing[
    T: AnyType,
    N: Int,
    skip_private: Bool,
    default_if_missing: Bool,
    no_optionals: Bool,
](mut target: T, mut mask: FieldMask[N]) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()
    if mask.all_set():
        return
    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime ftype = types[idx]
        if not mask.is_set(idx):
            comptime if skip_private and is_private_name[fname]():
                comptime if conforms_to(ftype, Defaultable):
                    comptime DF = downcast[ftype, Defaultable & MorphBase]
                    ref field = reflect[T].field_ref[idx](target)
                    Pointer(to=field).unsafe_bitcast[DF]().unsafe_write(DF())
                    mask.set(idx)
                elif conforms_to(ftype, MorphOptional):
                    comptime O = downcast[ftype, MorphOptional]
                    ref field = reflect[T].field_ref[idx](target)
                    O.write_absent(Pointer(to=field).unsafe_bitcast[O]())
                    mask.set(idx)
                else:
                    destroy_written[T](target, mask)
                    raise Error(
                        "skipped private field '"
                        + String(fname)
                        + "' is not Defaultable or Optional"
                    )
            elif conforms_to(ftype, MorphOptional):
                comptime if no_optionals:
                    destroy_written[T](target, mask)
                    raise Error(
                        "missing required field '"
                        + String(fname)
                        + "' (no_optionals=True)"
                    )
                comptime O = downcast[ftype, MorphOptional]
                ref field = reflect[T].field_ref[idx](target)
                O.write_absent(Pointer(to=field).unsafe_bitcast[O]())
                mask.set(idx)
            elif default_if_missing and conforms_to(ftype, Defaultable):
                comptime DF = downcast[ftype, Defaultable & MorphBase]
                ref field = reflect[T].field_ref[idx](target)
                Pointer(to=field).unsafe_bitcast[DF]().unsafe_write(DF())
                mask.set(idx)
            else:
                destroy_written[T](target, mask)
                raise Error(
                    "missing required field '"
                    + String(fname)
                    + "' for "
                    + reflect[T].name()
                )


def _read_json_struct_into[
    T: AnyType,
    o: ImmOrigin,
    po: MutOrigin,
    rename: StaticString,
    skip_private: Bool,
    default_if_missing: Bool,
    strict: Bool,
    no_optionals: Bool,
](mut dec: JsonDecoder[o], ptr: Pointer[T, po]) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()
    comptime use_defaults = default_if_missing and conforms_to(T, Defaultable)

    comptime if use_defaults:
        comptime DT = downcast[T, Defaultable & MorphBase]
        ptr.unsafe_bitcast[DT]().unsafe_write(DT())

    ref target = ptr[]
    var mask = FieldMask[count]()

    try:
        dec.r.expect_object_begin()
    except e:
        comptime if use_defaults:
            ptr.unsafe_bitcast[
                downcast[T, MorphBase]
            ]().unsafe_deinit_pointee()
        raise e^

    # Optimistic in-order SWAR fast path (when no private fields are skipped
    # and we're filling fresh uninitialized memory).
    comptime if not skip_private and not use_defaults:
        comptime for idx in range(count):
            comptime fname = names[idx]
            comptime ftype = types[idx]
            comptime expected = comptime_rename[fname, rename]
            var matched_fast = dec.r.try_match_framed_key[expected, idx == 0]()
            if not matched_fast:
                var has_member: Bool
                try:
                    has_member = dec.r.next_member(idx == 0)
                except e:
                    destroy_written[T](target, mask)
                    raise e^
                if not has_member:
                    _finish_json_missing[
                        T, count, skip_private, default_if_missing, no_optionals
                    ](target, mask)
                    return
                var key: KeySpan
                try:
                    key = dec.r.read_json_key()
                except e:
                    destroy_written[T](target, mask)
                    raise e^
                if key.escaped or not dec.r.key_matches[expected](key):
                    _read_json_struct_fallback[
                        T,
                        o,
                        po,
                        rename,
                        skip_private,
                        default_if_missing,
                        strict,
                        no_optionals,
                        False,
                    ](dec, ptr, mask^, key, True)
                    return
            ref field = reflect[T].field_ref[idx](target)
            try:
                _read_json_into[
                    ftype,
                    o,
                    rename=rename,
                    skip_private=skip_private,
                    default_if_missing=default_if_missing,
                    strict=strict,
                    no_optionals=no_optionals,
                ](dec, Pointer(to=field).unsafe_bitcast[ftype]())
            except e:
                destroy_written[T](target, mask)
                raise Error("field '" + String(fname) + "': " + String(e))
            mask.set(idx)

        # Fast-path closing brace `}` for compact JSON
        if dec.r.pos < len(dec.r.data) and dec.r.peek() == 0x7D:
            dec.r.pos += 1
            return

        var has_more: Bool
        try:
            has_more = dec.r.next_member(count == 0)
        except e:
            destroy_written[T](target, mask)
            raise e^
        if not has_more:
            return
        var extra_key: KeySpan
        try:
            extra_key = dec.r.read_json_key()
        except e:
            destroy_written[T](target, mask)
            raise e^
        _read_json_struct_fallback[
            T,
            o,
            po,
            rename,
            skip_private,
            default_if_missing,
            strict,
            no_optionals,
            False,
        ](dec, ptr, mask^, extra_key, True)
    else:
        _read_json_struct_fallback[
            T,
            o,
            po,
            rename,
            skip_private,
            default_if_missing,
            strict,
            no_optionals,
            use_defaults,
        ](dec, ptr, mask^, KeySpan(0, 0, False), False)


@no_inline
def _read_json_struct_fallback[
    T: AnyType,
    o: ImmOrigin,
    po: MutOrigin,
    rename: StaticString,
    skip_private: Bool,
    default_if_missing: Bool,
    strict: Bool,
    no_optionals: Bool,
    use_defaults: Bool,
](
    mut dec: JsonDecoder[o],
    ptr: Pointer[T, po],
    var mask: FieldMask[reflect[T].field_count()],
    var pending_key: KeySpan,
    var has_pending: Bool,
) raises:
    """Out-of-order, escaped, duplicate, private-skip, or default-merge loop."""
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()
    ref target = ptr[]
    var first_iter = not has_pending

    try:
        while True:
            var key: KeySpan
            if has_pending:
                key = pending_key
                has_pending = False
            else:
                var has_member = dec.r.next_member(first_iter)
                first_iter = False
                if not has_member:
                    break
                key = dec.r.read_json_key()

            var matched = False
            comptime for idx in range(count):
                comptime fname = names[idx]
                comptime ftype = types[idx]
                comptime skip = skip_private and is_private_name[fname]()
                comptime if not skip:
                    comptime expected = comptime_rename[fname, rename]
                    if not matched and (
                        dec.r.key_matches[expected](
                            key
                        ) if not key.escaped else dec.r.key_equals(
                            key, expected
                        )
                    ):
                        matched = True
                        if mask.is_set(idx):
                            _ = dec.r.skip_json_value()
                        else:
                            ref field = reflect[T].field_ref[idx](target)
                            comptime if use_defaults:
                                Pointer(to=field).unsafe_bitcast[
                                    downcast[ftype, MorphBase]
                                ]().unsafe_deinit_pointee()
                            try:
                                _read_json_into[
                                    ftype,
                                    o,
                                    rename=rename,
                                    skip_private=skip_private,
                                    default_if_missing=default_if_missing,
                                    strict=strict,
                                    no_optionals=no_optionals,
                                ](
                                    dec,
                                    Pointer(to=field).unsafe_bitcast[ftype](),
                                )
                            except fe:
                                raise Error(
                                    "field '"
                                    + String(fname)
                                    + "': "
                                    + String(fe)
                                )
                            mask.set(idx)

            if not matched:
                comptime if strict:
                    raise Error(
                        "unknown field '"
                        + dec.r.key_text(key)
                        + "' for "
                        + reflect[T].name()
                    )
                else:
                    _ = dec.r.skip_json_value()

        comptime if not use_defaults:
            _finish_json_missing[
                T, count, skip_private, default_if_missing, no_optionals
            ](target, mask)
    except e:
        comptime if use_defaults:
            ptr.unsafe_bitcast[
                downcast[T, MorphBase]
            ]().unsafe_deinit_pointee()
        else:
            destroy_written[T](target, mask)
        raise e^


# ===========================================================================
# Direct streaming read_flat (embedded nested structs at parent JSON level)
# ===========================================================================


def _match_flat_key[
    T: AnyType,
    o: ImmOrigin,
    rename: StaticString,
    skip_private: Bool,
](
    mut target: T,
    mut dec: JsonDecoder[o],
    key: KeySpan,
) raises -> Bool:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for idx in range(count):
        comptime fname = names[idx]
        comptime ftype = types[idx]
        comptime skip = skip_private and is_private_name[fname]()
        comptime if not skip:
            ref field = reflect[T].field_ref[idx](target)
            comptime is_nested_struct = (
                not is_scalar_type[ftype]()
                and not is_container_type[ftype]()
                and not conforms_to(ftype, MorphDeserialize)
                and not conforms_to(ftype, Deserializable)
                and not conforms_to(ftype, _MorphParse)
                and reflect[ftype].is_struct()
            )
            comptime if is_nested_struct:
                if _match_flat_key[ftype, o, rename, skip_private](
                    rebind[ftype](field), dec, key
                ):
                    return True
            else:
                comptime expected = comptime_rename[fname, rename]
                if (
                    dec.r.key_matches[expected](
                        key
                    ) if not key.escaped else dec.r.key_equals(key, expected)
                ):
                    Pointer(to=field).unsafe_bitcast[
                        downcast[ftype, MorphBase]
                    ]().unsafe_deinit_pointee()
                    _read_json_into[
                        ftype,
                        o,
                        rename=rename,
                        skip_private=skip_private,
                        default_if_missing=True,
                        strict=False,
                        no_optionals=False,
                    ](dec, Pointer(to=field).unsafe_bitcast[ftype]())
                    return True
    return False


# ===========================================================================
# Public JSON deserialization API
# ===========================================================================


def from_json_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](data: Span[UInt8, o]) raises -> T:
    """Deserialize JSON bytes into `T` with zero-copy `BorrowedStr[o]` support.

    Clean unescaped strings in `BorrowedStr[o]` fields borrow directly from
    `data` with zero heap allocations. `T` does not need `Defaultable` unless
    `default_if_missing=True`.
    """
    var dec = JsonDecoder(data)
    var slot = MaybeUninit[T]()
    try:
        _read_json_into[
            T,
            o,
            rename=rename,
            skip_private=skip_private,
            default_if_missing=default_if_missing,
            strict=strict,
            no_optionals=no_optionals,
        ](dec, Pointer(to=slot.unsafe_assume_init()))
        dec.r.expect_eof()
    except e:
        slot^.unsafe_forget()
        raise e^
    return slot^.unsafe_assume_init()


def from_json_bytes[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](data: Span[UInt8, _]) raises -> T:
    """Deserialize UTF-8 JSON bytes into `T`."""
    return from_json_borrowed[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=no_optionals,
    ](data)


def from_json[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](json_str: String) raises -> T:
    """Deserialize a JSON `String` into `T` via compile-time reflection."""
    return from_json_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=no_optionals,
    ](json_str.as_bytes())


def read[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](json_str: String) raises -> T:
    """Alias for `from_json`."""
    return from_json[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=no_optionals,
    ](json_str)


def try_from_json[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](json_str: String) -> Optional[T]:
    """Non-raising variant of `from_json`; returns `None` on any error."""
    try:
        return from_json[
            T,
            rename=rename,
            skip_private=skip_private,
            default_if_missing=default_if_missing,
            strict=strict,
            no_optionals=no_optionals,
        ](json_str)
    except:
        return None


def read_flat[
    T: Defaultable & MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    strict: Bool = False,
](json_str: String) raises -> T:
    """Deserialize a flattened JSON object directly into nested struct fields."""
    var result = T()
    var dec = JsonDecoder(json_str.as_bytes())
    dec.r.expect_object_begin()
    var first = True
    while dec.r.next_member(first):
        first = False
        var key = dec.r.read_json_key()
        var matched = _match_flat_key[T, rename=rename, skip_private=skip_private](
            result, dec, key
        )
        if not matched:
            comptime if strict:
                raise Error(
                    "unknown field '"
                    + dec.r.key_text(key)
                    + "' for "
                    + reflect[T].name()
                )
            else:
                _ = dec.r.skip_json_value()
    dec.r.expect_eof()
    return result^


def from_json_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
](path: String) raises -> T:
    """Read and deserialize a JSON file at `path` into `T`."""
    var bytes = read_file_bytes(path)
    return from_json_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=no_optionals,
    ](bytes)
