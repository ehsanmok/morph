"""Format-agnostic Mojo 1.3.0 serialization and deserialization core.

Provides:
- `BorrowedStr[o]`: zero-copy borrowed string view pointing directly into the
  input buffer when unescaped, falling back transparently to an owned `String`.
- `RawJson[o]`: pre-encoded JSON byte slice emitted verbatim in JSON writers.
- `Encoder` / `Decoder`: compile-time monomorphized format traits (zero vtables).
- `MorphSerialize` / `MorphDeserialize`: custom serde traits that work across
  every format (JSON, NDJSON, TOML, YAML, MessagePack, CBOR, ...).
- `Serializable` / `Deserializable`: legacy string-returning custom serde traits.
- Retroactive `__extension` conformances on `SIMD`, `String`, `StaticString`,
  `Bool`, `List`, `Optional`, `Dict`, `Set`, `BorrowedStr`, and `RawJson`.
- Generic `encode_value` and `decode_value` / `decode_value_into` powered by
  `MaybeUninit[T]`, `FieldMask`, and compile-time key renaming.
"""

from std.builtin.rebind import downcast, rebind
from std.collections import Dict, List, Optional, Set
from std.memory import MaybeUninit

from morph._internal.bitmask import FieldMask, destroy_written
from morph.reflect import MorphBase, MorphOptional, is_private_name
from morph.rename import comptime_rename


# ===========================================================================
# Zero-copy view types
# ===========================================================================


struct BorrowedStr[o: ImmOrigin](
    Copyable,
    Defaultable,
    Equatable,
    Movable,
    Writable,
):
    """Zero-copy string view for reflection deserialization.

    When decoded from an unescaped string in JSON, NDJSON, CSV, MessagePack,
    or CBOR via `from_*_borrowed`, this borrows a `Span[UInt8, o]` directly
    from the input buffer with zero heap allocations. If escapes must be
    expanded (or when decoded through an owning API), it transparently holds
    an owned `String`.
    """

    var _span: Span[UInt8, Self.o]
    var _owned: String
    var _is_owned: Bool

    @always_inline
    def __init__(out self):
        self._span = Span[UInt8, Self.o]()
        self._owned = String()
        self._is_owned = True

    @always_inline
    def __init__(out self, span: Span[UInt8, Self.o]):
        self._span = span
        self._owned = String()
        self._is_owned = False

    @always_inline
    def __init__(out self, var owned: String):
        self._span = Span[UInt8, Self.o]()
        self._owned = owned^
        self._is_owned = True

    @always_inline
    def is_borrowed(self) -> Bool:
        """Return True if backed zero-copy by the input buffer."""
        return not self._is_owned

    @always_inline
    def byte_length(self) -> Int:
        if self._is_owned:
            return self._owned.byte_length()
        return len(self._span)

    @always_inline
    def as_bytes(self) -> Span[UInt8, origin_of(self)]:
        if self._is_owned:
            return rebind[Span[UInt8, origin_of(self)]](self._owned.as_bytes())
        return Span[UInt8, origin_of(self)](
            unsafe_ptr=self._span.unsafe_ptr().unsafe_origin_cast[
                origin_of(self)
            ](),
            length=len(self._span),
        )

    @always_inline
    def as_span(self) -> StringSpan[origin_of(self)]:
        return StringSpan[origin_of(self)](unsafe_from_utf8=self.as_bytes())

    def to_string(self) -> String:
        """Materialize an owned `String`."""
        if self._is_owned:
            return self._owned
        return String(unsafe_from_utf8=self._span)

    def __eq__(self, other: Self) -> Bool:
        var a = self.as_bytes()
        var b = other.as_bytes()
        if len(a) != len(b):
            return False
        for i in range(len(a)):
            if a[i] != b[i]:
                return False
        return True

    def __eq__(self, other: String) -> Bool:
        var a = self.as_bytes()
        var b = other.as_bytes()
        if len(a) != len(b):
            return False
        for i in range(len(a)):
            if a[i] != b[i]:
                return False
        return True

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.as_span())


struct RawJson[o: ImmOrigin](Copyable, Defaultable, Movable):
    """Pre-formatted raw JSON bytes emitted verbatim by JSON encoders."""

    var bytes: Span[UInt8, Self.o]

    @always_inline
    def __init__(out self):
        self.bytes = Span[UInt8, Self.o]()

    @always_inline
    def __init__(out self, bytes: Span[UInt8, Self.o]):
        self.bytes = bytes

    @always_inline
    def __init__(out self, s: StringSpan[Self.o]):
        self.bytes = s.as_bytes()


# ===========================================================================
# Format-agnostic Encoder / Decoder traits
# ===========================================================================


trait Encoder:
    """Compile-time monomorphized serialization target implemented by each format."""

    def encode_null(mut self) raises: ...
    def encode_bool(mut self, v: Bool) raises: ...
    def encode_int(mut self, v: Int64) raises: ...
    def encode_uint(mut self, v: UInt64) raises: ...
    def encode_float(mut self, v: Float64) raises: ...
    def encode_float32(mut self, v: Float32) raises: ...
    def encode_str(mut self, data: Span[UInt8, _]) raises: ...
    def encode_bytes(mut self, data: Span[UInt8, _]) raises: ...

    def encode_seq_begin(mut self, count: Int) raises: ...
    def encode_seq_elem(mut self, first: Bool) raises: ...
    def encode_seq_end(mut self, empty: Bool) raises: ...

    def encode_map_begin(mut self, count: Int) raises: ...
    def encode_map_key(mut self, key: Span[UInt8, _], first: Bool) raises: ...
    def encode_map_end(mut self, empty: Bool) raises: ...

    def encode_raw(mut self, data: Span[UInt8, _]) raises: ...


trait Decoder:
    """Compile-time monomorphized deserialization source implemented by each format."""

    def decode_try_null(mut self) raises -> Bool: ...
    def decode_bool(mut self) raises -> Bool: ...
    def decode_int[dtype: DType](mut self) raises -> Scalar[dtype]: ...
    def decode_float[dtype: DType](mut self) raises -> Scalar[dtype]: ...
    def decode_str(mut self) raises -> String: ...
    def decode_borrowed_str[bo: ImmOrigin](mut self) raises -> BorrowedStr[bo]: ...
    def decode_bytes(mut self) raises -> List[UInt8]: ...

    def decode_seq_begin(mut self) raises -> Int: ...
    def decode_seq_next(mut self, first: Bool) raises -> Bool: ...

    def decode_map_begin(mut self) raises -> Int: ...
    def decode_map_next(mut self, first: Bool) raises -> Bool: ...
    def decode_map_key(mut self) raises -> String: ...
    def decode_skip(mut self) raises: ...


# ===========================================================================
# Custom user serde traits
# ===========================================================================


trait MorphSerialize:
    """Format-agnostic custom serialization trait.

    Implement this on a struct to control how it serializes across every
    morph format (JSON, NDJSON, TOML, YAML, MessagePack, CBOR) with zero
    intermediate string allocations.
    """

    def morph_serialize[E: Encoder](self, mut enc: E) raises: ...


trait MorphDeserialize:
    """Format-agnostic custom deserialization trait.

    Implement this on a struct to control how it deserializes across every
    morph format without intermediate allocations.
    """

    @staticmethod
    def morph_deserialize[D: Decoder](mut dec: D) raises -> Self: ...


trait Serializable:
    """String-based custom serialization override (JSON / text formats)."""

    def serialize(self) raises -> String: ...


trait Deserializable:
    """String-based custom deserialization override (JSON / text formats)."""

    @staticmethod
    def deserialize(data: String) raises -> Self: ...


# ===========================================================================
# Internal retroactive container traits (`__extension`)
# ===========================================================================


trait _MorphEmit:
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises: ...


trait _MorphParse:
    @staticmethod
    def _morph_parse_into[
        D: Decoder,
        po: MutOrigin,
        rename: StaticString = "none",
        skip_private: Bool = False,
        default_if_missing: Bool = False,
        strict: Bool = False,
        no_optionals: Bool = False,
    ](mut dec: D, ptr: Pointer[Self, po]) raises: ...


# --- Extensions on stdlib and morph view types -----------------------------


__extension String(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        enc.encode_str(self.as_bytes())


__extension Bool(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        enc.encode_bool(self)


__extension SIMD(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.float32:
                enc.encode_float32(Float32(self[0]))
            elif Self.dtype.is_floating_point():
                enc.encode_float(Float64(self[0]))
            elif Self.dtype.is_signed():
                enc.encode_int(Int64(self[0]))
            else:
                enc.encode_uint(UInt64(self[0]))
        else:
            enc.encode_seq_begin(Self.length)
            comptime for lane in range(Self.length):
                enc.encode_seq_elem(lane == 0)
                comptime if Self.dtype == DType.float32:
                    enc.encode_float32(Float32(self[lane]))
                elif Self.dtype.is_floating_point():
                    enc.encode_float(Float64(self[lane]))
                elif Self.dtype.is_signed():
                    enc.encode_int(Int64(self[lane]))
                else:
                    enc.encode_uint(UInt64(self[lane]))
            enc.encode_seq_end(False)


__extension SIMD(_MorphParse):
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
        comptime if Self.length == 1:
            comptime if Self.dtype.is_floating_point():
                var v = dec.decode_float[Self.dtype]()
                ptr.unsafe_bitcast[Scalar[Self.dtype]]().unsafe_write(v)
            else:
                var v = dec.decode_int[Self.dtype]()
                ptr.unsafe_bitcast[Scalar[Self.dtype]]().unsafe_write(v)
        else:
            _ = dec.decode_seq_begin()
            var vec = SIMD[Self.dtype, Self.length](0)
            var idx = 0
            var first = True
            while dec.decode_seq_next(first):
                first = False
                if idx >= Self.length:
                    raise Error(
                        "SIMD sequence has too many elements (expected "
                        + String(Int(Self.length))
                        + ")"
                    )
                comptime if Self.dtype.is_floating_point():
                    vec[idx] = dec.decode_float[Self.dtype]()
                else:
                    vec[idx] = dec.decode_int[Self.dtype]()
                idx += 1
            if idx != Self.length:
                raise Error(
                    "SIMD sequence length mismatch: expected "
                    + String(Int(Self.length))
                    + ", got "
                    + String(idx)
                )
            ptr.unsafe_bitcast[SIMD[Self.dtype, Self.length]]().unsafe_write(
                vec
            )


__extension BorrowedStr(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        enc.encode_str(self.as_bytes())


__extension BorrowedStr(_MorphParse):
    @always_inline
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
        ptr.unsafe_write(dec.decode_borrowed_str[Self.o]())


__extension RawJson(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        enc.encode_raw(self.bytes)


__extension List(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        var n = len(self)
        enc.encode_seq_begin(n)
        for i in range(n):
            enc.encode_seq_elem(i == 0)
            encode_value[
                Self.T, E, rename, skip_private, omit_none, add_type, as_array
            ](self[i], enc)
        enc.encode_seq_end(n == 0)


__extension List(_MorphParse):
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
        comptime E = downcast[Self.T, MorphBase]
        var hint = dec.decode_seq_begin()
        var out = List[E]()
        if hint > 0:
            out.reserve(hint)
        var first = True
        var idx = 0
        while dec.decode_seq_next(first):
            if first and hint < 0:
                out.reserve(8)
            first = False
            var slot = MaybeUninit[E]()
            try:
                decode_value_into[
                    E,
                    D,
                    rename=rename,
                    skip_private=skip_private,
                    default_if_missing=default_if_missing,
                    strict=strict,
                    no_optionals=no_optionals,
                ](dec, Pointer(to=slot.unsafe_assume_init()))
            except e:
                slot^.unsafe_forget()
                raise Error("element " + String(idx) + ": " + String(e))
            out.append(slot^.unsafe_assume_init())
            idx += 1
        ptr.unsafe_bitcast[List[E]]().unsafe_write(out^)


__extension Optional(_MorphEmit):
    @always_inline
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        if self:
            encode_value[
                Self.T, E, rename, skip_private, omit_none, add_type, as_array
            ](self.value(), enc)
        else:
            enc.encode_null()


__extension Optional(_MorphParse):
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
        comptime E = downcast[Self.T, MorphBase]
        if dec.decode_try_null():
            comptime if no_optionals:
                raise Error("null not allowed when no_optionals=True")
            ptr.unsafe_bitcast[Optional[E]]().unsafe_write(Optional[E](None))
            return
        var slot = MaybeUninit[E]()
        try:
            decode_value_into[
                E,
                D,
                rename=rename,
                skip_private=skip_private,
                default_if_missing=default_if_missing,
                strict=strict,
                no_optionals=no_optionals,
            ](dec, Pointer(to=slot.unsafe_assume_init()))
        except e:
            slot^.unsafe_forget()
            raise e^
        var elem = slot^.unsafe_assume_init()
        ptr.unsafe_bitcast[Optional[E]]().unsafe_write(Optional[E](elem^))


__extension Dict(_MorphEmit):
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        comptime assert (
            Self.K == String
        ), "morph: Dict serialization requires String keys"
        var n = len(self)
        enc.encode_map_begin(n)
        var first = True
        for entry in self.items():
            enc.encode_map_key(rebind[String](entry.key).as_bytes(), first)
            first = False
            encode_value[
                Self.V, E, rename, skip_private, omit_none, add_type, as_array
            ](entry.value, enc)
        enc.encode_map_end(n == 0)


__extension Dict(_MorphParse):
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
        comptime assert (
            Self.K == String
        ), "morph: Dict deserialization requires String keys"
        comptime V = downcast[Self.V, MorphBase]
        _ = dec.decode_map_begin()
        var out = Dict[String, V]()
        var first = True
        while dec.decode_map_next(first):
            first = False
            var key = dec.decode_map_key()
            var slot = MaybeUninit[V]()
            try:
                decode_value_into[
                    V,
                    D,
                    rename=rename,
                    skip_private=skip_private,
                    default_if_missing=default_if_missing,
                    strict=strict,
                    no_optionals=no_optionals,
                ](dec, Pointer(to=slot.unsafe_assume_init()))
            except e:
                slot^.unsafe_forget()
                raise Error("key '" + key + "': " + String(e))
            out[key] = slot^.unsafe_assume_init()
        ptr.unsafe_bitcast[Dict[String, V]]().unsafe_write(out^)


__extension Set(_MorphEmit):
    def _morph_emit[
        E: Encoder,
        rename: StaticString = "none",
        skip_private: Bool = False,
        omit_none: Bool = False,
        add_type: Bool = False,
        as_array: Bool = False,
    ](self, mut enc: E) raises:
        var n = len(self)
        enc.encode_seq_begin(n)
        var first = True
        for item in self:
            enc.encode_seq_elem(first)
            first = False
            encode_value[
                Self.T, E, rename, skip_private, omit_none, add_type, as_array
            ](item, enc)
        enc.encode_seq_end(n == 0)


__extension Set(_MorphParse):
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
        comptime assert conforms_to(Self.T, KeyElement & Deinitable)
        comptime E = downcast[Self.T, KeyElement & Deinitable]
        _ = dec.decode_seq_begin()
        var out = Set[E]()
        var first = True
        var idx = 0
        while dec.decode_seq_next(first):
            first = False
            var slot = MaybeUninit[E]()
            try:
                decode_value_into[
                    E,
                    D,
                    rename=rename,
                    skip_private=skip_private,
                    default_if_missing=default_if_missing,
                    strict=strict,
                    no_optionals=no_optionals,
                ](dec, Pointer(to=slot.unsafe_assume_init()))
            except e:
                slot^.unsafe_forget()
                raise Error("set element " + String(idx) + ": " + String(e))
            out.add(slot^.unsafe_assume_init())
            idx += 1
        ptr.unsafe_bitcast[Set[E]]().unsafe_write(out^)


# ===========================================================================
# Unified generic encode / decode dispatch
# ===========================================================================


@always_inline
def encode_value[
    T: AnyType,
    E: Encoder,
    rename: StaticString = "none",
    skip_private: Bool = False,
    omit_none: Bool = False,
    add_type: Bool = False,
    as_array: Bool = False,
](value: T, mut enc: E) raises:
    """Encode any reflected value `T` into any format `Encoder`."""
    comptime if T == String:
        enc.encode_str(rebind[String](value).as_bytes())
    elif T == StaticString:
        enc.encode_str(rebind[StaticString](value).as_bytes())
    elif T == Int:
        enc.encode_int(Int64(rebind[Int](value)))
    elif T == Bool:
        enc.encode_bool(rebind[Bool](value))
    elif T == Float64:
        enc.encode_float(rebind[Float64](value))
    elif T == Float32:
        enc.encode_float32(rebind[Float32](value))
    elif T == Float16:
        enc.encode_float(Float64(rebind[Float16](value)))
    elif T == Int64:
        enc.encode_int(rebind[Int64](value))
    elif T == Int32:
        enc.encode_int(Int64(rebind[Int32](value)))
    elif T == Int16:
        enc.encode_int(Int64(rebind[Int16](value)))
    elif T == Int8:
        enc.encode_int(Int64(rebind[Int8](value)))
    elif T == UInt64:
        enc.encode_uint(rebind[UInt64](value))
    elif T == UInt:
        enc.encode_uint(UInt64(rebind[UInt](value)))
    elif T == UInt32:
        enc.encode_uint(UInt64(rebind[UInt32](value)))
    elif T == UInt16:
        enc.encode_uint(UInt64(rebind[UInt16](value)))
    elif T == UInt8:
        enc.encode_uint(UInt64(rebind[UInt8](value)))
    elif conforms_to(T, MorphSerialize):
        rebind[downcast[T, MorphSerialize]](value).morph_serialize(enc)
    elif conforms_to(T, Serializable):
        var raw = rebind[downcast[T, Serializable]](value).serialize()
        enc.encode_raw(raw.as_bytes())
    elif conforms_to(T, _MorphEmit):
        rebind[downcast[T, _MorphEmit]](value)._morph_emit[
            E, rename, skip_private, omit_none, add_type, as_array
        ](enc)
    elif reflect[T].is_struct():
        _encode_struct[
            T, E, rename, skip_private, omit_none, add_type, as_array
        ](value, enc)
    else:
        comptime assert False, (
            "morph: unsupported type for serialization: " + reflect[T].name()
        )


def _count_emitted_fields[
    T: AnyType,
    skip_private: Bool,
    omit_none: Bool,
    add_type: Bool,
](value: T) -> Int:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()
    var n = 1 if add_type else 0
    comptime for idx in range(count):
        comptime skip = skip_private and is_private_name[names[idx]]()
        comptime if not skip:
            comptime if omit_none and conforms_to(types[idx], MorphOptional):
                ref f = reflect[T].field_ref[idx](value)
                if not rebind[downcast[types[idx], MorphOptional]](f).is_absent():
                    n += 1
            else:
                n += 1
    return n


def _encode_struct[
    T: AnyType,
    E: Encoder,
    rename: StaticString,
    skip_private: Bool,
    omit_none: Bool,
    add_type: Bool,
    as_array: Bool,
](value: T, mut enc: E) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime if as_array:
        var total = _count_emitted_fields[T, skip_private, omit_none, False](
            value
        )
        enc.encode_seq_begin(total)
        var first = True
        comptime for idx in range(count):
            comptime fname = names[idx]
            comptime ftype = types[idx]
            comptime skip = skip_private and is_private_name[fname]()
            comptime if not skip:
                ref field = reflect[T].field_ref[idx](value)
                comptime if omit_none and conforms_to(ftype, MorphOptional):
                    if not rebind[downcast[ftype, MorphOptional]](
                        field
                    ).is_absent():
                        enc.encode_seq_elem(first)
                        first = False
                        encode_value[
                            ftype,
                            E,
                            rename,
                            skip_private,
                            omit_none,
                            False,
                            as_array,
                        ](rebind[ftype](field), enc)
                else:
                    enc.encode_seq_elem(first)
                    first = False
                    encode_value[
                        ftype,
                        E,
                        rename,
                        skip_private,
                        omit_none,
                        False,
                        as_array,
                    ](rebind[ftype](field), enc)
        enc.encode_seq_end(first)
    else:
        var total = _count_emitted_fields[
            T, skip_private, omit_none, add_type
        ](value)
        enc.encode_map_begin(total)
        var first = True
        comptime if add_type:
            comptime tkey: StaticString = "type"
            comptime tname = reflect[T].base_name()
            enc.encode_map_key(tkey.as_bytes(), first)
            first = False
            enc.encode_str(tname.as_bytes())
        comptime for idx in range(count):
            comptime fname = names[idx]
            comptime ftype = types[idx]
            comptime skip = skip_private and is_private_name[fname]()
            comptime if not skip:
                comptime key = comptime_rename[fname, rename]
                ref field = reflect[T].field_ref[idx](value)
                comptime if omit_none and conforms_to(ftype, MorphOptional):
                    if not rebind[downcast[ftype, MorphOptional]](
                        field
                    ).is_absent():
                        enc.encode_map_key(key.as_bytes(), first)
                        first = False
                        encode_value[
                            ftype,
                            E,
                            rename,
                            skip_private,
                            omit_none,
                            False,
                            as_array,
                        ](rebind[ftype](field), enc)
                else:
                    enc.encode_map_key(key.as_bytes(), first)
                    first = False
                    encode_value[
                        ftype,
                        E,
                        rename,
                        skip_private,
                        omit_none,
                        False,
                        as_array,
                    ](rebind[ftype](field), enc)
        enc.encode_map_end(first)


@always_inline
def _span_matches[target: StaticString](data: Span[UInt8, _]) -> Bool:
    """Comptime SWAR byte comparison between a decoded key span and `target`."""
    comptime n = target.byte_length()
    if len(data) != n:
        return False
    comptime if n == 0:
        return True
    var a = data.unsafe_ptr()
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


@always_inline
def decode_value[
    T: MorphBase,
    D: Decoder,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
    as_array: Bool = False,
](mut dec: D) raises -> T:
    """Decode a value of type `T` directly from any `Decoder` without requiring `Defaultable`."""
    var slot = MaybeUninit[T]()
    try:
        decode_value_into[
            T,
            D,
            rename=rename,
            skip_private=skip_private,
            default_if_missing=default_if_missing,
            strict=strict,
            no_optionals=no_optionals,
            as_array=as_array,
        ](dec, Pointer(to=slot.unsafe_assume_init()))
    except e:
        slot^.unsafe_forget()
        raise e^
    return slot^.unsafe_assume_init()


@always_inline
def decode_value_into[
    T: AnyType,
    D: Decoder,
    po: MutOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = False,
    strict: Bool = False,
    no_optionals: Bool = False,
    as_array: Bool = False,
](mut dec: D, ptr: Pointer[T, po]) raises:
    """Decode one value of type `T` into uninitialized memory at `ptr`."""
    comptime if T == String:
        ptr.unsafe_bitcast[String]().unsafe_write(dec.decode_str())
    elif T == Int:
        ptr.unsafe_bitcast[Int]().unsafe_write(Int(dec.decode_int[DType.int64]()))
    elif T == Bool:
        ptr.unsafe_bitcast[Bool]().unsafe_write(dec.decode_bool())
    elif T == Float64:
        ptr.unsafe_bitcast[Float64]().unsafe_write(
            dec.decode_float[DType.float64]()
        )
    elif T == Float32:
        ptr.unsafe_bitcast[Float32]().unsafe_write(
            dec.decode_float[DType.float32]()
        )
    elif T == Float16:
        ptr.unsafe_bitcast[Float16]().unsafe_write(
            dec.decode_float[DType.float16]()
        )
    elif T == Int64:
        ptr.unsafe_bitcast[Int64]().unsafe_write(dec.decode_int[DType.int64]())
    elif T == Int32:
        ptr.unsafe_bitcast[Int32]().unsafe_write(dec.decode_int[DType.int32]())
    elif T == Int16:
        ptr.unsafe_bitcast[Int16]().unsafe_write(dec.decode_int[DType.int16]())
    elif T == Int8:
        ptr.unsafe_bitcast[Int8]().unsafe_write(dec.decode_int[DType.int8]())
    elif T == UInt64:
        ptr.unsafe_bitcast[UInt64]().unsafe_write(
            dec.decode_int[DType.uint64]()
        )
    elif T == UInt:
        ptr.unsafe_bitcast[UInt]().unsafe_write(
            UInt(dec.decode_int[DType.uint64]())
        )
    elif T == UInt32:
        ptr.unsafe_bitcast[UInt32]().unsafe_write(
            dec.decode_int[DType.uint32]()
        )
    elif T == UInt16:
        ptr.unsafe_bitcast[UInt16]().unsafe_write(
            dec.decode_int[DType.uint16]()
        )
    elif T == UInt8:
        ptr.unsafe_bitcast[UInt8]().unsafe_write(dec.decode_int[DType.uint8]())
    elif conforms_to(T, MorphDeserialize):
        comptime C = downcast[T, MorphDeserialize & MorphBase]
        ptr.unsafe_bitcast[C]().unsafe_write(C.morph_deserialize(dec))
    elif conforms_to(T, Deserializable):
        comptime C = downcast[T, Deserializable & MorphBase]
        var s = dec.decode_str()
        ptr.unsafe_bitcast[C]().unsafe_write(C.deserialize(s))
    elif conforms_to(T, _MorphParse):
        comptime P = downcast[T, _MorphParse]
        P._morph_parse_into[
            D,
            po,
            rename,
            skip_private,
            default_if_missing,
            strict,
            no_optionals,
        ](dec, ptr.unsafe_bitcast[P]())
    elif reflect[T].is_struct():
        _decode_struct_into[
            T,
            D,
            po,
            rename,
            skip_private,
            default_if_missing,
            strict,
            no_optionals,
            as_array,
        ](dec, ptr)
    else:
        comptime assert False, (
            "morph: unsupported type for deserialization: " + reflect[T].name()
        )


def _decode_struct_into[
    T: AnyType,
    D: Decoder,
    po: MutOrigin,
    rename: StaticString,
    skip_private: Bool,
    default_if_missing: Bool,
    strict: Bool,
    no_optionals: Bool,
    as_array: Bool = False,
](mut dec: D, ptr: Pointer[T, po]) raises:
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    # If default_if_missing=True and T is Defaultable, initialize defaults first
    # so any absent field preserves its default value cleanly.
    comptime use_defaults = default_if_missing and conforms_to(T, Defaultable)
    comptime if use_defaults:
        comptime DT = downcast[T, Defaultable & MorphBase]
        ptr.unsafe_bitcast[DT]().unsafe_write(DT())

    ref target = ptr[]
    var mask = FieldMask[count]()

    try:
        comptime if as_array:
            _ = dec.decode_seq_begin()
            var first = True
            comptime for idx in range(count):
                comptime fname = names[idx]
                comptime ftype = types[idx]
                comptime if skip_private and is_private_name[fname]():
                    comptime if not use_defaults:
                        comptime if conforms_to(ftype, Defaultable):
                            comptime DF = downcast[
                                ftype, Defaultable & MorphBase
                            ]
                            ref field = reflect[T].field_ref[idx](target)
                            Pointer(to=field).unsafe_bitcast[DF]().unsafe_write(
                                DF()
                            )
                            mask.set(idx)
                        else:
                            raise Error(
                                "cannot skip non-Defaultable private field '"
                                + String(fname)
                                + "'"
                            )
                else:
                    if not dec.decode_seq_next(first):
                        raise Error(
                            "array-encoded struct missing positional field '"
                            + String(fname)
                            + "'"
                        )
                    first = False
                    ref field = reflect[T].field_ref[idx](target)
                    var fptr = Pointer(to=field)
                    comptime if use_defaults:
                        fptr.unsafe_bitcast[
                            downcast[ftype, MorphBase]
                        ]().unsafe_deinit_pointee()
                    decode_value_into[
                        ftype,
                        D,
                        rename=rename,
                        skip_private=skip_private,
                        default_if_missing=default_if_missing,
                        strict=strict,
                        no_optionals=no_optionals,
                        as_array=as_array,
                    ](dec, fptr)
                    mask.set(idx)
            while dec.decode_seq_next(first):
                first = False
                if strict:
                    raise Error("extra element in array-encoded struct")
                dec.decode_skip()
            return

        _ = dec.decode_map_begin()
        var first = True
        while dec.decode_map_next(first):
            first = False
            var key = dec.decode_map_key()
            var kb = key.as_bytes()
            var matched = False
            comptime for idx in range(count):
                comptime fname = names[idx]
                comptime ftype = types[idx]
                comptime skip = skip_private and is_private_name[fname]()
                comptime if not skip:
                    comptime expected = comptime_rename[fname, rename]
                    if not matched and _span_matches[expected](kb):
                        matched = True
                        if mask.is_set(idx):
                            dec.decode_skip()
                        else:
                            ref field = reflect[T].field_ref[idx](target)
                            comptime if use_defaults:
                                Pointer(to=field).unsafe_bitcast[
                                    downcast[ftype, MorphBase]
                                ]().unsafe_deinit_pointee()
                            try:
                                decode_value_into[
                                    ftype,
                                    D,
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
                        + key
                        + "' for "
                        + reflect[T].name()
                    )
                else:
                    dec.decode_skip()

        comptime if not use_defaults:
            if not mask.all_set():
                comptime for idx in range(count):
                    comptime fname = names[idx]
                    comptime ftype = types[idx]
                    if not mask.is_set(idx):
                        comptime if skip_private and is_private_name[fname]():
                            comptime if conforms_to(ftype, Defaultable):
                                comptime DF = downcast[
                                    ftype, Defaultable & MorphBase
                                ]
                                ref field = reflect[T].field_ref[idx](target)
                                Pointer(to=field).unsafe_bitcast[
                                    DF
                                ]().unsafe_write(DF())
                                mask.set(idx)
                            elif conforms_to(ftype, MorphOptional):
                                comptime O = downcast[ftype, MorphOptional]
                                ref field = reflect[T].field_ref[idx](target)
                                O.write_absent(
                                    Pointer(to=field).unsafe_bitcast[O]()
                                )
                                mask.set(idx)
                            else:
                                raise Error(
                                    "skipped private field '"
                                    + String(fname)
                                    + "' is not Defaultable or Optional"
                                )
                        elif conforms_to(ftype, MorphOptional):
                            comptime if no_optionals:
                                raise Error(
                                    "missing required field '"
                                    + String(fname)
                                    + "' (no_optionals=True)"
                                )
                            comptime O = downcast[ftype, MorphOptional]
                            ref field = reflect[T].field_ref[idx](target)
                            O.write_absent(
                                Pointer(to=field).unsafe_bitcast[O]()
                            )
                            mask.set(idx)
                        elif default_if_missing and conforms_to(
                            ftype, Defaultable
                        ):
                            comptime DF = downcast[
                                ftype, Defaultable & MorphBase
                            ]
                            ref field = reflect[T].field_ref[idx](target)
                            Pointer(to=field).unsafe_bitcast[DF]().unsafe_write(
                                DF()
                            )
                            mask.set(idx)
                        else:
                            raise Error(
                                "missing required field '"
                                + String(fname)
                                + "' for "
                                + reflect[T].name()
                            )
    except e:
        comptime if use_defaults:
            # All fields are initialized (either default or overwritten);
            # destroy the whole struct cleanly.
            ptr.unsafe_bitcast[
                downcast[T, MorphBase]
            ]().unsafe_deinit_pointee()
        else:
            destroy_written[T](target, mask)
        raise e^
