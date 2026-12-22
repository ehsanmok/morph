"""Example 12: NDJSON (JSON Lines) streaming serialization & parsing."""

from std.collections import List
from morph.ndjson import to_ndjson, from_ndjson


@fieldwise_init
struct Event(Copyable, Movable):
    var ts: Int64
    var kind: String
    var latency_ms: Float64


def main() raises:
    var events = List[Event]()
    events.append(Event(1700000001, "request", 1.25))
    events.append(Event(1700000002, "cache_hit", 0.15))
    events.append(Event(1700000003, "response", 2.40))

    var stream = to_ndjson(events)
    print("=== NDJSON Stream ===\n")
    print(stream)

    var decoded = from_ndjson[Event](stream)
    print("Decoded", len(decoded), "events; last kind =", decoded[2].kind)
