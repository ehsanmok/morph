"""Example 14: Compact binary MessagePack and RFC 8949 CBOR serialization."""

from std.collections import List
from morph.json import to_json
from morph.msgpack import to_msgpack, from_msgpack
from morph.cbor import to_cbor, from_cbor


@fieldwise_init
struct Metric(Copyable, Movable):
    var host: String
    var cpu_pct: Float64
    var mem_mb: UInt32
    var healthy: Bool


def main() raises:
    var m = Metric("gpu-node-01", 87.25, 65536, True)

    var j = to_json(m)
    var mp_map = to_msgpack(m)
    var mp_arr = to_msgpack[as_array=True](m)
    var cb_map = to_cbor(m)
    var cb_arr = to_cbor[as_array=True](m)

    print("Wire sizes for Metric:")
    print("  JSON:            ", j.byte_length(), "bytes")
    print("  MessagePack map: ", len(mp_map), "bytes")
    print("  MessagePack arr: ", len(mp_arr), "bytes")
    print("  CBOR map:        ", len(cb_map), "bytes")
    print("  CBOR arr:        ", len(cb_arr), "bytes")

    var r1 = from_msgpack[Metric, as_array=True](Span(mp_arr))
    var r2 = from_cbor[Metric, as_array=True](Span(cb_arr))
    print("Decoded:", r1.host, r1.cpu_pct, "/", r2.host, r2.mem_mb)
