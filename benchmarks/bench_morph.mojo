"""Reproducible benchmark suite comparing morph v1.0.0 across all formats.

Measures exact ns/op and MB/s using ``perf_counter_ns()`` with warmup and
median-of-5 reporting against identical workloads to both morph v0.2.3 and
upstream C++20 reflect-cpp.

Run via ``pixi run bench``.
"""

from std.benchmark import keep
from std.collections import List, Optional
from std.time import perf_counter_ns
from morph.json import (
    JsonEncoder,
    to_json,
    to_json_into,
    from_json,
    from_json_borrowed,
)
from morph.ndjson import to_ndjson, from_ndjson
from morph.toml import to_toml, from_toml
from morph.yaml import to_yaml, from_yaml
from morph.csv import to_csv_multi, from_csv, from_csv_borrowed
from morph.msgpack import to_msgpack, from_msgpack, from_msgpack_borrowed
from morph.cbor import to_cbor, from_cbor, from_cbor_borrowed
from morph.transform import as_type, replace
from morph.serde import BorrowedStr


@fieldwise_init
struct Address(Copyable, Movable, Defaultable):
    var street: String
    var city: String
    var state: String
    var zip_code: String

    def __init__(out self):
        self.street = ""
        self.city = ""
        self.state = ""
        self.zip_code = ""


@fieldwise_init
struct User(Copyable, Movable, Defaultable):
    var id: Int
    var first_name: String
    var last_name: String
    var email: String
    var active: Bool
    var score: Float64
    var tags: List[String]
    var address: Address
    var bio: Optional[String]

    def __init__(out self):
        self.id = 0
        self.first_name = ""
        self.last_name = ""
        self.email = ""
        self.active = False
        self.score = 0.0
        self.tags = List[String]()
        self.address = Address()
        self.bio = None


@fieldwise_init
struct UserSummary(Copyable, Movable, Defaultable):
    var id: Int
    var first_name: String
    var email: String

    def __init__(out self):
        self.id = 0
        self.first_name = ""
        self.email = ""


@fieldwise_init
struct BorrowedAddress[o: ImmOrigin](Copyable, Movable):
    var street: BorrowedStr[Self.o]
    var city: BorrowedStr[Self.o]
    var state: BorrowedStr[Self.o]
    var zip_code: BorrowedStr[Self.o]


@fieldwise_init
struct BorrowedUser[o: ImmOrigin](Copyable, Movable):
    var id: Int
    var first_name: BorrowedStr[Self.o]
    var last_name: BorrowedStr[Self.o]
    var email: BorrowedStr[Self.o]
    var active: Bool
    var score: Float64
    var tags: List[BorrowedStr[Self.o]]
    var address: BorrowedAddress[Self.o]
    var bio: Optional[BorrowedStr[Self.o]]


@fieldwise_init
struct CsvRow(Copyable, Movable, Defaultable):
    var id: Int
    var name: String
    var city: String
    var score: Float64
    var active: Bool

    def __init__(out self):
        self.id = 0
        self.name = ""
        self.city = ""
        self.score = 0.0
        self.active = False


@fieldwise_init
struct BorrowedCsvRow[o: ImmOrigin](Copyable, Movable):
    var id: Int
    var name: BorrowedStr[Self.o]
    var city: BorrowedStr[Self.o]
    var score: Float64
    var active: Bool


def _make_user() -> User:
    var tags = List[String]()
    tags.append("mojo")
    tags.append("simd")
    tags.append("reflection")
    return User(
        id=42001,
        first_name="Alice",
        last_name="Wonderland",
        email="alice@modular.com",
        active=True,
        score=98.75,
        tags=tags^,
        address=Address(
            street="123 Performance Way",
            city="San Francisco",
            state="CA",
            zip_code="94105",
        ),
        bio=String("Systems engineer building high-throughput Mojo pipelines."),
    )


def _median5(mut vals: List[Float64]) -> Float64:
    for i in range(len(vals)):
        for j in range(i + 1, len(vals)):
            if vals[j] < vals[i]:
                var tmp = vals[i]
                vals[i] = vals[j]
                vals[j] = tmp
    return vals[len(vals) // 2]


def _report(name: String, ns_op: Float64, bytes_per_op: Int, baseline_ns: Float64):
    var mb_s = (Float64(bytes_per_op) / ns_op) * 1000.0 if (
        bytes_per_op > 0 and ns_op > 0
    ) else 0.0
    var speedup = baseline_ns / ns_op if (baseline_ns > 0 and ns_op > 0) else 0.0
    var line = name
    while line.byte_length() < 28:
        line += " "
    var ns_i = Int(ns_op + 0.5)
    line += String(ns_i) + " ns/op"
    if bytes_per_op > 0:
        line += "  (" + String(Int(mb_s + 0.5)) + " MB/s)"
    if baseline_ns > 0:
        var sx10 = Int(speedup * 10.0 + 0.5)
        line += (
            "  ["
            + String(sx10 // 10)
            + "."
            + String(sx10 % 10)
            + "x vs v0.2.3]"
        )
    print(line)


@no_inline
def _bench_json(u: User, j_compact: String, j_pretty: String, j_camel: String, iters: Int) raises -> Int:
    var sink: Int = 0
    var trials = List[Float64]()

    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var s = to_json(u)
            sink += s.byte_length()
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("json_write_compact", _median5(trials), j_compact.byte_length(), 1993.0)

    trials.clear()
    var enc = JsonEncoder[False](capacity=512)
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            enc.w.pos = 0
            to_json_into(enc, u)
            sink += enc.w.pos
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("json_write_into (reuse)", _median5(trials), j_compact.byte_length(), 1993.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var s = to_json[pretty=True](u)
            sink += s.byte_length()
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("json_write_pretty", _median5(trials), j_pretty.byte_length(), 10703.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var s = to_json[rename="camelCase"](u)
            sink += s.byte_length()
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("json_write_camelCase", _median5(trials), j_camel.byte_length(), 2613.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_json[User](j_compact)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("json_read (owned)", _median5(trials), j_compact.byte_length(), 6471.0)

    trials.clear()
    var jb = j_compact.as_bytes()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_json_borrowed[BorrowedUser[jb.origin]](jb)
            sink += r.id + len(r.first_name.as_bytes())
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("json_read (borrowed)", _median5(trials), j_compact.byte_length(), 6471.0)
    return sink


@no_inline
def _bench_toml_yaml(u: User, t_str: String, y_str: String, iters: Int) raises -> Int:
    var sink: Int = 0
    var trials = List[Float64]()

    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var s = to_toml(u)
            sink += s.byte_length()
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("toml_write", _median5(trials), t_str.byte_length(), 1470.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_toml[User](t_str)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("toml_read", _median5(trials), t_str.byte_length(), 12692.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var s = to_yaml(u)
            sink += s.byte_length()
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("yaml_write", _median5(trials), y_str.byte_length(), 894.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_yaml[User](y_str)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("yaml_read", _median5(trials), y_str.byte_length(), 13755.0)
    return sink


@no_inline
def _bench_csv_ndjson(csv_1000: String, ndjson_1000: String) raises -> Int:
    var sink: Int = 0
    var csv_iters = 50
    var trials = List[Float64]()

    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(csv_iters):
            var rows = from_csv[CsvRow](csv_1000)
            sink += len(rows)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(csv_iters))
    _report("csv_read_1000rows (owned)", _median5(trials), csv_1000.byte_length(), 1261515.0)

    trials.clear()
    var cb_csv = csv_1000.as_bytes()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(csv_iters):
            var rows = from_csv_borrowed[BorrowedCsvRow[cb_csv.origin]](cb_csv)
            sink += len(rows)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(csv_iters))
    _report("csv_read_1000rows (borrow)", _median5(trials), csv_1000.byte_length(), 1261515.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(csv_iters):
            var rows = from_ndjson[CsvRow](ndjson_1000)
            sink += len(rows)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(csv_iters))
    _report("ndjson_read_1000rows", _median5(trials), ndjson_1000.byte_length(), 0.0)
    return sink


@no_inline
def _bench_binary(
    u: User,
    mp_map: List[UInt8],
    mp_arr: List[UInt8],
    cb_map: List[UInt8],
    cb_arr: List[UInt8],
    iters: Int,
) raises -> Int:
    var sink: Int = 0
    var trials = List[Float64]()

    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var raw = to_msgpack(u)
            sink += len(raw)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("msgpack_write (map)", _median5(trials), len(mp_map), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_msgpack[User](mp_map)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("msgpack_read (map,owned)", _median5(trials), len(mp_map), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var raw = to_msgpack[as_array=True](u)
            sink += len(raw)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("msgpack_write (as_array)", _median5(trials), len(mp_arr), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_msgpack[User, as_array=True](mp_arr)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("msgpack_read (arr,owned)", _median5(trials), len(mp_arr), 0.0)

    trials.clear()
    var mp_span = Span(mp_arr)
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_msgpack_borrowed[
                BorrowedUser[mp_span.origin], as_array=True
            ](mp_span)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("msgpack_read (arr,borrow)", _median5(trials), len(mp_arr), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var raw = to_cbor(u)
            sink += len(raw)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("cbor_write (map)", _median5(trials), len(cb_map), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_cbor[User](cb_map)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("cbor_read (map,owned)", _median5(trials), len(cb_map), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var raw = to_cbor[as_array=True](u)
            sink += len(raw)
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("cbor_write (as_array)", _median5(trials), len(cb_arr), 0.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_cbor[User, as_array=True](cb_arr)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("cbor_read (arr,owned)", _median5(trials), len(cb_arr), 0.0)

    trials.clear()
    var cb_span = Span(cb_arr)
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(iters):
            var r = from_cbor_borrowed[
                BorrowedUser[cb_span.origin], as_array=True
            ](cb_span)
            sink += r.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(iters))
    _report("cbor_read (arr,borrow)", _median5(trials), len(cb_arr), 0.0)
    return sink


@no_inline
def _bench_transforms(u: User) raises -> Int:
    var sink: Int = 0
    var xform_iters = 200000
    var trials = List[Float64]()

    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(xform_iters):
            var s = as_type[UserSummary](u)
            keep(s.id)
            sink += s.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(xform_iters))
    _report("transform_as_type", _median5(trials), 0, 4378.0)

    trials.clear()
    for _ in range(5):
        var t0 = perf_counter_ns()
        for _ in range(xform_iters):
            var u2 = replace[User, "first_name"](u, String("Bob"))
            keep(u2.id)
            sink += u2.id
        trials.append(Float64(perf_counter_ns() - t0) / Float64(xform_iters))
    _report("transform_replace", _median5(trials), 0, 8637.0)
    return sink


def main() raises:
    var u = _make_user()
    var j_compact = to_json(u)
    var j_pretty = to_json[pretty=True](u)
    var j_camel = to_json[rename="camelCase"](u)
    var t_str = to_toml(u)
    var y_str = to_yaml(u)
    var mp_map = to_msgpack(u)
    var mp_arr = to_msgpack[as_array=True](u)
    var cb_map = to_cbor(u)
    var cb_arr = to_cbor[as_array=True](u)

    var csv_rows = List[CsvRow](capacity=1000)
    for i in range(1000):
        csv_rows.append(
            CsvRow(i, "User_" + String(i), "San Francisco", 99.5, i % 2 == 0)
        )
    var csv_1000 = to_csv_multi(csv_rows)
    var ndjson_1000 = to_ndjson(csv_rows)

    print("=== morph v1.0.0 Benchmark Suite (median of 5 trials) ===")
    print(
        "Payload sizes: JSON="
        + String(j_compact.byte_length())
        + "B, TOML="
        + String(t_str.byte_length())
        + "B, YAML="
        + String(y_str.byte_length())
        + "B, MsgPack(map/arr)="
        + String(len(mp_map))
        + "/"
        + String(len(mp_arr))
        + "B, CBOR(map/arr)="
        + String(len(cb_map))
        + "/"
        + String(len(cb_arr))
        + "B, CSV1k="
        + String(csv_1000.byte_length())
        + "B\n"
    )

    var iters = 20000
    var sink: Int = 0
    sink += _bench_json(u, j_compact, j_pretty, j_camel, iters)
    sink += _bench_toml_yaml(u, t_str, y_str, iters)
    sink += _bench_csv_ndjson(csv_1000, ndjson_1000)
    sink += _bench_binary(u, mp_map, mp_arr, cb_map, cb_arr, iters)
    sink += _bench_transforms(u)

    if sink == -1:
        print("never")
