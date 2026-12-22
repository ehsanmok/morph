"""Field-presence bitmask and exception-safe partial teardown for MaybeUninit[T].

Uses a single `UInt64` register for structs with `<= 64` fields (zero extra
overhead) and an `InlineArray[UInt64, words]` for larger structs, so `morph`
never imposes a hard 64-field ceiling.
"""

from std.builtin.rebind import downcast

comptime _Base = Deinitable & Movable


struct FieldMask[N: Int](Copyable, Movable):
    """Bitmask tracking which struct fields have been initialized in-place."""

    comptime _WORDS: Int = (Self.N + 63) // 64 if Self.N > 0 else 1

    var _lo: UInt64
    var _extra: Array[UInt64, Self._WORDS]

    @always_inline
    def __init__(out self):
        self._lo = 0
        self._extra = Array[UInt64, Self._WORDS](fill=0)

    @always_inline
    def set(mut self, idx: Int):
        comptime if Self.N <= 64:
            self._lo |= UInt64(1) << UInt64(idx)
        else:
            var w = idx >> 6
            var b = idx & 63
            self._extra[w] |= UInt64(1) << UInt64(b)

    @always_inline
    def is_set(self, idx: Int) -> Bool:
        comptime if Self.N <= 64:
            return ((self._lo >> UInt64(idx)) & 1) != 0
        else:
            var w = idx >> 6
            var b = idx & 63
            return ((self._extra[w] >> UInt64(b)) & 1) != 0

    @always_inline
    def all_set(self) -> Bool:
        comptime if Self.N == 0:
            return True
        elif Self.N <= 64:
            comptime full = (
                UInt64.max if Self.N == 64 else (UInt64(1) << UInt64(Self.N)) - 1
            )
            return self._lo == full
        else:
            comptime full_words = Self.N // 64
            comptime rem = Self.N - full_words * 64
            for w in range(full_words):
                if self._extra[w] != UInt64.max:
                    return False
            comptime if rem > 0:
                comptime tail_mask = (UInt64(1) << UInt64(rem)) - 1
                if self._extra[full_words] != tail_mask:
                    return False
            return True


@no_inline
def destroy_written[T: AnyType, N: Int](mut target: T, mask: FieldMask[N]):
    """Destroy only the fields already written into `target` after a parse error.

    Prevents memory leaks when decoding fails midway through a `MaybeUninit[T]`.
    """
    comptime field_types = reflect[T].field_types()
    comptime for idx in range(reflect[T].field_count()):
        comptime field_type = field_types[idx]
        if mask.is_set(idx):
            ref field = reflect[T].field_ref[idx](target)
            Pointer(to=field).unsafe_bitcast[
                downcast[field_type, _Base]
            ]().unsafe_deinit_pointee()
