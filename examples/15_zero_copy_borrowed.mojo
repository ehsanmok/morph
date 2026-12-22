"""Example 15: Zero-copy BorrowedStr[o] decoding across JSON and MessagePack."""

from morph.json import from_json_borrowed
from morph.msgpack import to_msgpack, from_msgpack_borrowed
from morph.serde import BorrowedStr


@fieldwise_init
struct Record(Copyable, Movable):
    var id: UInt64
    var topic: String
    var payload: String


@fieldwise_init
struct BorrowedRecord[o: ImmOrigin](Copyable, Movable):
    var id: UInt64
    var topic: BorrowedStr[Self.o]
    var payload: BorrowedStr[Self.o]


def main() raises:
    var json_buf = String('{"id":42,"topic":"orders.created","payload":"sku-99"}')
    var jspan = json_buf.as_bytes()
    var jr = from_json_borrowed[BorrowedRecord[origin_of(jspan)]](jspan)
    print(
        "JSON borrowed:",
        jr.topic.to_string(),
        "| zero-copy?",
        jr.topic.is_borrowed(),
    )

    var mp_buf = to_msgpack(Record(42, "orders.created", "sku-99"))
    var mr = from_msgpack_borrowed[BorrowedRecord[origin_of(mp_buf)]](
        Span(mp_buf)
    )
    print(
        "MsgPack borrowed:",
        mr.topic.to_string(),
        "| zero-copy?",
        mr.topic.is_borrowed(),
    )
