"""Comprehensive v1.0.0 tests for all Mojo 1.3.0 types, >64 fields, BorrowedStr, and custom traits."""

from std.collections import Dict, List, Optional, Set
from std.testing import assert_equal, assert_true
from morph.json import (
    to_json,
    from_json,
    from_json_borrowed,
    to_json_bytes,
    from_json_bytes,
)
from morph.serde import (
    BorrowedStr,
    RawJson,
    Encoder,
    Decoder,
    MorphSerialize,
    MorphDeserialize,
)
from morph.msgpack import to_msgpack, from_msgpack
from morph.cbor import to_cbor, from_cbor


@fieldwise_init
struct AllWidths(Copyable, Movable):
    var i8: Int8
    var i16: Int16
    var i32: Int32
    var i64: Int64
    var u8: UInt8
    var u16: UInt16
    var u32: UInt32
    var u64: UInt64
    var f32: Float32
    var f64: Float64
    var vec: SIMD[DType.float32, 4]


@fieldwise_init
struct NonDefaultable(Copyable, Movable):
    """Intentionally NOT Defaultable — decoded directly into MaybeUninit[T]."""

    var id: Int64
    var label: String
    var tags: Set[String]
    var weights: Dict[String, Float64]
    var matrix: List[List[Int]]


@fieldwise_init
struct BorrowedEvent[o: ImmOrigin](Copyable, Movable):
    var kind: BorrowedStr[Self.o]
    var payload: BorrowedStr[Self.o]
    var seq: UInt64


@fieldwise_init
struct WithRaw[o: ImmOrigin](Copyable, Movable):
    var id: Int
    var raw: RawJson[Self.o]


@fieldwise_init
struct CustomPoint(Copyable, Movable, MorphSerialize, MorphDeserialize):
    """Format-agnostic custom serde: encodes as [x, y] in JSON, MsgPack, CBOR."""

    var x: Int
    var y: Int

    def morph_serialize[E: Encoder](self, mut enc: E) raises:
        enc.encode_seq_begin(2)
        enc.encode_seq_elem(True)
        enc.encode_int(Int64(self.x))
        enc.encode_seq_elem(False)
        enc.encode_int(Int64(self.y))
        enc.encode_seq_end(False)

    @staticmethod
    def morph_deserialize[D: Decoder](mut dec: D) raises -> Self:
        _ = dec.decode_seq_begin()
        _ = dec.decode_seq_next(True)
        var x = Int(dec.decode_int[DType.int64]())
        _ = dec.decode_seq_next(False)
        var y = Int(dec.decode_int[DType.int64]())
        _ = dec.decode_seq_next(False)
        return CustomPoint(x, y)


@fieldwise_init
struct Wide70(Copyable, Movable):
    """70 fields to exercise multi-word FieldMask[70]."""

    var f00: Int
    var f01: Int
    var f02: Int
    var f03: Int
    var f04: Int
    var f05: Int
    var f06: Int
    var f07: Int
    var f08: Int
    var f09: Int
    var f10: Int
    var f11: Int
    var f12: Int
    var f13: Int
    var f14: Int
    var f15: Int
    var f16: Int
    var f17: Int
    var f18: Int
    var f19: Int
    var f20: Int
    var f21: Int
    var f22: Int
    var f23: Int
    var f24: Int
    var f25: Int
    var f26: Int
    var f27: Int
    var f28: Int
    var f29: Int
    var f30: Int
    var f31: Int
    var f32: Int
    var f33: Int
    var f34: Int
    var f35: Int
    var f36: Int
    var f37: Int
    var f38: Int
    var f39: Int
    var f40: Int
    var f41: Int
    var f42: Int
    var f43: Int
    var f44: Int
    var f45: Int
    var f46: Int
    var f47: Int
    var f48: Int
    var f49: Int
    var f50: Int
    var f51: Int
    var f52: Int
    var f53: Int
    var f54: Int
    var f55: Int
    var f56: Int
    var f57: Int
    var f58: Int
    var f59: Int
    var f60: Int
    var f61: Int
    var f62: Int
    var f63: Int
    var f64: Int
    var f65: Int
    var f66: Int
    var f67: Int
    var f68: Int
    var f69: Int


def test_all_widths_and_simd() raises:
    var w = AllWidths(
        i8=-128,
        i16=-32768,
        i32=-100000,
        i64=-9000000000000,
        u8=255,
        u16=65535,
        u32=4000000000,
        u64=18000000000000000000,
        f32=1.5,
        f64=3.141592653589793,
        vec=SIMD[DType.float32, 4](1.0, 2.5, -3.0, 4.25),
    )
    var j = to_json(w)
    var r = from_json[AllWidths](j)
    assert_equal(r.i8, -128)
    assert_equal(r.i16, -32768)
    assert_equal(r.i32, -100000)
    assert_equal(r.i64, -9000000000000)
    assert_equal(r.u8, 255)
    assert_equal(r.u16, 65535)
    assert_equal(r.u32, 4000000000)
    assert_equal(r.u64, 18000000000000000000)
    assert_equal(r.f32, 1.5)
    assert_equal(r.f64, 3.141592653589793)
    assert_equal(r.vec[0], 1.0)
    assert_equal(r.vec[2], -3.0)
    assert_equal(r.vec[3], 4.25)

    # Overflow check: 256 does not fit in UInt8
    var bad = j.replace('"u8":255', '"u8":256')
    var raised = False
    try:
        _ = from_json[AllWidths](bad)
    except:
        raised = True
    assert_true(raised)


def test_non_defaultable_and_containers() raises:
    var tags = Set[String]()
    tags.add("alpha")
    tags.add("beta")
    var weights = Dict[String, Float64]()
    weights["x"] = 0.25
    weights["y"] = 0.75
    var matrix = List[List[Int]]()
    var r0 = List[Int]()
    r0.append(1)
    r0.append(2)
    var r1 = List[Int]()
    r1.append(3)
    r1.append(4)
    matrix.append(r0^)
    matrix.append(r1^)

    var nd = NonDefaultable(42, "mojo", tags^, weights^, matrix^)
    var j = to_json(nd)
    var back = from_json[NonDefaultable](j)
    assert_equal(back.id, 42)
    assert_equal(back.label, "mojo")
    assert_true("alpha" in back.tags)
    assert_true("beta" in back.tags)
    assert_equal(back.weights["x"], 0.25)
    assert_equal(back.matrix[1][1], 4)

    # Partial-init failure cleans up already-written fields without leaking/crashing
    var broken = String('{"id":1,"label":"ok","tags":["a"],"weights":{"k":1.0},"matrix":"bad"}')
    var raised = False
    try:
        _ = from_json[NonDefaultable](broken)
    except:
        raised = True
    assert_true(raised)


def test_zero_copy_borrowed_and_raw() raises:
    var buf = String('{"kind":"click","payload":"btn\\n1","seq":99}')
    var span = buf.as_bytes()
    var ev = from_json_borrowed[BorrowedEvent[origin_of(span)]](span)
    assert_equal(ev.kind.to_string(), "click")
    assert_true(ev.kind.is_borrowed())
    assert_equal(ev.payload.to_string(), "btn\n1")
    assert_true(not ev.payload.is_borrowed())  # escaped -> transparent owned fallback
    assert_equal(ev.seq, 99)

    var raw_src = String('[1, 2, {"a": true}]')
    var rspan = raw_src.as_bytes()
    var wr = WithRaw(7, RawJson(rspan))
    var out = to_json(wr)
    assert_equal(out, '{"id":7,"raw":[1, 2, {"a": true}]}')


def test_format_agnostic_custom_traits() raises:
    var pt = CustomPoint(11, -22)
    var j = to_json(pt)
    assert_equal(j, "[11,-22]")
    var pt_j = from_json[CustomPoint](j)
    assert_equal(pt_j.x, 11)
    assert_equal(pt_j.y, -22)

    var mp = to_msgpack(pt)
    var pt_mp = from_msgpack[CustomPoint](Span(mp))
    assert_equal(pt_mp.x, 11)
    assert_equal(pt_mp.y, -22)

    var cb = to_cbor(pt)
    var pt_cb = from_cbor[CustomPoint](Span(cb))
    assert_equal(pt_cb.x, 11)
    assert_equal(pt_cb.y, -22)


def test_wide_70_fields() raises:
    var w = Wide70(
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9,
        10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
        20, 21, 22, 23, 24, 25, 26, 27, 28, 29,
        30, 31, 32, 33, 34, 35, 36, 37, 38, 39,
        40, 41, 42, 43, 44, 45, 46, 47, 48, 49,
        50, 51, 52, 53, 54, 55, 56, 57, 58, 59,
        60, 61, 62, 63, 64, 65, 66, 67, 68, 69,
    )
    var j = to_json(w)
    var r = from_json[Wide70](j)
    assert_equal(r.f00, 0)
    assert_equal(r.f63, 63)
    assert_equal(r.f64, 64)
    assert_equal(r.f69, 69)


def main() raises:
    print("=== v1.0.0 types, BorrowedStr, >64 fields, custom traits ===")
    test_all_widths_and_simd()
    print("  PASS: test_all_widths_and_simd")
    test_non_defaultable_and_containers()
    print("  PASS: test_non_defaultable_and_containers")
    test_zero_copy_borrowed_and_raw()
    print("  PASS: test_zero_copy_borrowed_and_raw")
    test_format_agnostic_custom_traits()
    print("  PASS: test_format_agnostic_custom_traits")
    test_wide_70_fields()
    print("  PASS: test_wide_70_fields")
    print("=== All 5 v1.0.0 core tests passed ===")
