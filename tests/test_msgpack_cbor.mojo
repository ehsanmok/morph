"""Comprehensive tests for MessagePack, RFC 8949 CBOR, and cross-format transcoding."""

from std.collections import Dict, List, Optional
from std.testing import assert_equal, assert_true
from morph.msgpack import (
    to_msgpack,
    from_msgpack,
    from_msgpack_borrowed,
    to_msgpack_file,
    from_msgpack_file,
)
from morph.cbor import (
    to_cbor,
    from_cbor,
    from_cbor_borrowed,
    to_cbor_file,
    from_cbor_file,
)
from morph.json import to_json, from_json
from morph.toml import to_toml, from_toml
from morph.yaml import to_yaml, from_yaml
from morph.serde import BorrowedStr


@fieldwise_init
struct NodeInfo(Copyable, Movable):
    var host: String
    var port: UInt16


@fieldwise_init
struct Telemetry(Copyable, Movable):
    var service: String
    var seq: UInt64
    var delta: Int64
    var neg_small: Int8
    var score: Float64
    var ok: Bool
    var tags: List[String]
    var node: NodeInfo
    var extra: Dict[String, Int]
    var note: Optional[String]


@fieldwise_init
struct BorrowedTelemetry[o: ImmOrigin](Copyable, Movable):
    var service: BorrowedStr[Self.o]
    var seq: UInt64


def _sample() -> Telemetry:
    var tags = List[String]()
    tags.append("edge")
    tags.append("v1")
    var extra = Dict[String, Int]()
    extra["retries"] = 3
    extra["pool"] = 16
    return Telemetry(
        service="inference-gw",
        seq=9876543210,
        delta=-500000,
        neg_small=-25,
        score=99.875,
        ok=True,
        tags=tags^,
        node=NodeInfo("10.1.2.3", 8443),
        extra=extra^,
        note=String("healthy"),
    )


def test_msgpack_full_and_compact() raises:
    var orig = _sample()
    var raw = to_msgpack(orig)
    var back = from_msgpack[Telemetry](Span(raw))
    assert_equal(back.service, "inference-gw")
    assert_equal(back.seq, 9876543210)
    assert_equal(back.delta, -500000)
    assert_equal(back.neg_small, -25)
    assert_equal(back.score, 99.875)
    assert_true(back.ok)
    assert_equal(back.node.port, 8443)
    assert_equal(back.extra["pool"], 16)
    assert_equal(back.note.value(), "healthy")

    # Compact positional array mode is strictly smaller than map mode
    var compact = to_msgpack[as_array=True](orig)
    assert_true(len(compact) < len(raw))
    var back_arr = from_msgpack[Telemetry, as_array=True](Span(compact))
    assert_equal(back_arr.service, "inference-gw")
    assert_equal(back_arr.node.host, "10.1.2.3")

    # Zero-copy BorrowedStr
    var b = from_msgpack_borrowed[BorrowedTelemetry[origin_of(raw)]](Span(raw))
    assert_equal(b.service.to_string(), "inference-gw")
    assert_true(b.service.is_borrowed())

    # File roundtrip
    var path = String("/tmp/morph_test_tel.msgpack")
    to_msgpack_file(orig, path)
    var disk = from_msgpack_file[Telemetry](path)
    assert_equal(disk.seq, 9876543210)


def test_cbor_full_compact_and_rfc8949() raises:
    var orig = _sample()
    var raw = to_cbor(orig)
    var back = from_cbor[Telemetry](Span(raw))
    assert_equal(back.service, "inference-gw")
    assert_equal(back.seq, 9876543210)
    assert_equal(back.delta, -500000)
    assert_equal(back.neg_small, -25)
    assert_equal(back.score, 99.875)
    assert_true(back.ok)
    assert_equal(back.node.port, 8443)

    # Compact positional array mode
    var compact = to_cbor[as_array=True](orig)
    assert_true(len(compact) < len(raw))
    var back_arr = from_cbor[Telemetry, as_array=True](Span(compact))
    assert_equal(back_arr.service, "inference-gw")

    # Zero-copy BorrowedStr
    var b = from_cbor_borrowed[BorrowedTelemetry[origin_of(raw)]](Span(raw))
    assert_equal(b.service.to_string(), "inference-gw")
    assert_true(b.service.is_borrowed())

    # RFC 8949 float16: 0xF9 0x3E 0x00 = 1.5, 0xF9 0xC4 0x00 = -4.0
    var f16_a = List[UInt8]()
    f16_a.append(0xF9)
    f16_a.append(0x3E)
    f16_a.append(0x00)
    assert_equal(from_cbor[Float64](Span(f16_a)), 1.5)

    var f16_b = List[UInt8]()
    f16_b.append(0xF9)
    f16_b.append(0xC4)
    f16_b.append(0x00)
    assert_equal(from_cbor[Float64](Span(f16_b)), -4.0)

    # RFC 8949 indefinite-length array [1, 2, 3]: 0x9F 0x01 0x02 0x03 0xFF
    var indef_arr = List[UInt8]()
    indef_arr.append(0x9F)
    indef_arr.append(0x01)
    indef_arr.append(0x02)
    indef_arr.append(0x03)
    indef_arr.append(0xFF)
    var nums = from_cbor[List[Int]](Span(indef_arr))
    assert_equal(len(nums), 3)
    assert_equal(nums[2], 3)

    # RFC 8949 semantic tag unwrapping: tag(0) "ok" -> 0xC0 0x62 'o' 'k'
    var tagged = List[UInt8]()
    tagged.append(0xC0)
    tagged.append(0x62)
    tagged.append(0x6F)
    tagged.append(0x6B)
    assert_equal(from_cbor[String](Span(tagged)), "ok")

    # File roundtrip
    var path = String("/tmp/morph_test_tel.cbor")
    to_cbor_file(orig, path)
    var disk = from_cbor_file[Telemetry](path)
    assert_equal(disk.delta, -500000)


def test_cross_format_transcoding() raises:
    """Lossless chain: Struct -> JSON -> TOML -> YAML -> MsgPack -> CBOR -> Struct."""
    var s0 = _sample()
    var s1 = from_json[Telemetry](to_json(s0))
    var s2 = from_toml[Telemetry](to_toml(s1))
    var s3 = from_yaml[Telemetry](to_yaml(s2))
    var mp = to_msgpack(s3)
    var s4 = from_msgpack[Telemetry](Span(mp))
    var cb = to_cbor(s4)
    var s5 = from_cbor[Telemetry](Span(cb))

    assert_equal(s5.service, s0.service)
    assert_equal(s5.seq, s0.seq)
    assert_equal(s5.delta, s0.delta)
    assert_equal(s5.node.host, s0.node.host)
    assert_equal(s5.node.port, s0.node.port)
    assert_equal(s5.note.value(), s0.note.value())


def main() raises:
    print("=== MessagePack, CBOR, and Cross-Format Transcoding tests ===")
    test_msgpack_full_and_compact()
    print("  PASS: test_msgpack_full_and_compact")
    test_cbor_full_compact_and_rfc8949()
    print("  PASS: test_cbor_full_compact_and_rfc8949")
    test_cross_format_transcoding()
    print("  PASS: test_cross_format_transcoding")
    print("=== All 3 binary & transcoding tests passed ===")
