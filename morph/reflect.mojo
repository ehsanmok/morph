"""Mojo 1.3.0 compile-time reflection utilities and trait predicates.

Uses type-equality checks (`T == Int`, `T == Float64`, ...) and retroactive
trait conformance (`__extension Optional(MorphOptional)`) instead of fragile
type-name string ladders.
"""

from std.builtin.rebind import downcast
from std.collections import Dict, List, Optional, Set

# ---------------------------------------------------------------------------
# Trait bound aliases
# ---------------------------------------------------------------------------

comptime MorphBase = Deinitable & Movable
"""Minimum bound for deserialization (no `Defaultable` required)."""

comptime Morphable = Defaultable & Movable & Deinitable
"""Bound for structs that provide default values (used with `default_if_missing`)."""

comptime CopyMorphable = Copyable & Movable & Deinitable
"""Bound for copyable structs (e.g., multi-row CSV or transforms)."""

# Transitional aliases kept only while remaining v0.2.3 format modules migrate.
comptime _Base = MorphBase
comptime INT_NAME = reflect[Int].name()
comptime INT64_NAME = reflect[Int64].name()
comptime BOOL_NAME = reflect[Bool].name()
comptime STRING_NAME = reflect[String].name()
comptime FLOAT64_NAME = reflect[Float64].name()
comptime FLOAT32_NAME = reflect[Float32].name()
comptime OPT_INT_NAME = reflect[Optional[Int]].name()
comptime OPT_STRING_NAME = reflect[Optional[String]].name()
comptime OPT_FLOAT64_NAME = reflect[Optional[Float64]].name()
comptime OPT_BOOL_NAME = reflect[Optional[Bool]].name()
comptime LIST_INT_NAME = reflect[List[Int]].name()
comptime LIST_STRING_NAME = reflect[List[String]].name()
comptime LIST_FLOAT64_NAME = reflect[List[Float64]].name()
comptime LIST_BOOL_NAME = reflect[List[Bool]].name()
comptime _FLOAT64_SIMD_PREFIX = "SIMD[DType.float64"
comptime _FLOAT32_SIMD_PREFIX = "SIMD[DType.float32"


# ---------------------------------------------------------------------------
# Retroactive Optional detection & in-place None construction
# ---------------------------------------------------------------------------


trait MorphOptional:
    """Marker trait attached retroactively to `Optional[T]` for every `T`.

    Allows reflection code to test whether a field type is `Optional[E]` for
    an arbitrary unknown `E`, check whether it is `None` (for `omit_none=True`),
    and construct `Optional[E](None)` in place when a key is absent.
    """

    def is_absent(self) -> Bool:
        """Return True if this optional currently holds `None`."""
        ...

    @staticmethod
    def write_absent[po: MutOrigin](ptr: Pointer[Self, po]):
        """Initialize `ptr` in place to `None`."""
        ...


__extension Optional(MorphOptional):
    @always_inline
    def is_absent(self) -> Bool:
        return not Bool(self)

    @always_inline
    @staticmethod
    def write_absent[po: MutOrigin](ptr: Pointer[Self, po]):
        comptime E = downcast[Self.T, MorphBase]
        ptr.unsafe_bitcast[Optional[E]]().unsafe_write(Optional[E](None))


# ---------------------------------------------------------------------------
# Compile-time type classification
# ---------------------------------------------------------------------------


@always_inline
def is_signed_int_type[T: AnyType]() -> Bool:
    """True if `T` is a signed integer scalar (`Int`, `Int8`, `Int16`, `Int32`, `Int64`)."""
    return (
        T == Int
        or T == Int64
        or T == Int32
        or T == Int16
        or T == Int8
    )


@always_inline
def is_unsigned_int_type[T: AnyType]() -> Bool:
    """True if `T` is an unsigned integer scalar (`UInt`, `UInt8`, `UInt16`, `UInt32`, `UInt64`)."""
    return (
        T == UInt
        or T == UInt64
        or T == UInt32
        or T == UInt16
        or T == UInt8
    )


@always_inline
def is_int_type[T: AnyType]() -> Bool:
    """True if `T` is `Int`."""
    return T == Int


@always_inline
def is_int64_type[T: AnyType]() -> Bool:
    """True if `T` is `Int64`."""
    return T == Int64


@always_inline
def is_any_int_type[T: AnyType]() -> Bool:
    """True if `T` is any signed or unsigned integer scalar."""
    return is_signed_int_type[T]() or is_unsigned_int_type[T]()


@always_inline
def is_bool_type[T: AnyType]() -> Bool:
    """True if `T` is `Bool`."""
    return T == Bool


@always_inline
def is_string_type[T: AnyType]() -> Bool:
    """True if `T` is `String` or `StaticString`."""
    return T == String or T == StaticString


@always_inline
def is_float64_type[T: AnyType]() -> Bool:
    """True if `T` is `Float64`."""
    return T == Float64


@always_inline
def is_float32_type[T: AnyType]() -> Bool:
    """True if `T` is `Float32`."""
    return T == Float32


@always_inline
def is_float_type[T: AnyType]() -> Bool:
    """True if `T` is `Float64`, `Float32`, or `Float16`."""
    return T == Float64 or T == Float32 or T == Float16


@always_inline
def is_scalar_type[T: AnyType]() -> Bool:
    """True if `T` is a primitive scalar (int/uint, float, bool, string)."""
    return (
        is_any_int_type[T]()
        or is_float_type[T]()
        or is_bool_type[T]()
        or is_string_type[T]()
    )


@always_inline
def is_optional_type[T: AnyType]() -> Bool:
    """True if `T` is `Optional[E]` for any element type `E`."""
    return conforms_to(T, MorphOptional)


@always_inline
def is_list_type[T: AnyType]() -> Bool:
    """True if `T` is `List[E]` for any element type `E`."""
    return reflect[T].base_name() == "List"


@always_inline
def is_dict_type[T: AnyType]() -> Bool:
    """True if `T` is `Dict[K, V]`."""
    return reflect[T].base_name() == "Dict"


@always_inline
def is_set_type[T: AnyType]() -> Bool:
    """True if `T` is `Set[E]`."""
    return reflect[T].base_name() == "Set"


@always_inline
def is_container_type[T: AnyType]() -> Bool:
    """True if `T` is `Optional`, `List`, `Dict`, or `Set`."""
    return (
        is_optional_type[T]()
        or is_list_type[T]()
        or is_dict_type[T]()
        or is_set_type[T]()
    )


@always_inline
def is_struct_type[T: AnyType]() -> Bool:
    """True if `T` is a user struct (not a primitive scalar or stdlib container)."""
    return (
        not is_scalar_type[T]()
        and not is_container_type[T]()
        and reflect[T].is_struct()
    )


@always_inline
def is_private_name[name: StaticString]() -> Bool:
    """True if a field name starts with `_` (evaluated at compile time)."""
    comptime n = name.byte_length()
    comptime if n == 0:
        return False
    return name.as_bytes()[0] == 0x5F


@always_inline
def scalar_max_bytes[T: AnyType]() -> Int:
    """Maximum ASCII encoded byte width for fixed-size scalars, or 0 otherwise."""
    comptime if T == Bool:
        return 5
    elif T == Int8 or T == UInt8:
        return 4
    elif T == Int16 or T == UInt16:
        return 6
    elif T == Int32 or T == UInt32:
        return 11
    elif T == Int or T == Int64 or T == UInt or T == UInt64:
        return 21
    elif T == Float16 or T == Float32 or T == Float64:
        return 40
    else:
        return 0
