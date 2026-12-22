"""RFC and specification conformance test suite for morph v1.0.

Tests positive spec vectors and negative rejection cases across:
- RFC 8259 (JSON) & RFC 3629 (UTF-8)
- RFC 8949 (CBOR)
- MessagePack specification
- RFC 4180 (CSV)
- NDJSON 1.0
- TOML v1.0.0
- YAML 1.2 Core Schema (plus anchors, aliases, merge keys)
- JSON Schema Draft 2020-12
"""

from std.collections import List, Optional, Set
from std.testing import assert_equal, assert_false, assert_true
from std.utils.numerics import isinf, isnan

from morph.json import to_json, from_json, from_json_borrowed
from morph.cbor import to_cbor, from_cbor, from_cbor_borrowed
from morph.msgpack import to_msgpack, from_msgpack
from morph.csv import to_csv_multi, from_csv
from morph.ndjson import to_ndjson, from_ndjson
from morph.toml import from_toml, from_toml_borrowed
from morph.yaml import from_yaml
from morph.schema import json_schema
from morph.serde import BorrowedStr


@fieldwise_init
struct StrBox(Copyable, Movable):
    var s: String


@fieldwise_init
struct IntBox(Copyable, Movable):
    var v: Int64


@fieldwise_init
struct FloatBox(Copyable, Movable):
    var v: Float64


@fieldwise_init
struct OptFloatBox(Copyable, Movable):
    var v: Optional[Float64]


@fieldwise_init
struct OptIntBox(Copyable, Movable):
    var v: Optional[Int64]


@fieldwise_init
struct Pair(Copyable, Movable):
    var a: Int
    var b: String


@fieldwise_init
struct TomlDates(Copyable, Movable):
    var date: String
    var time: String
    var dt_z: String
    var dt_space: String


@fieldwise_init
struct YamlPlace(Copyable, Movable):
    var country: String
    var mode: String
    var active: Bool
    var perms: Int


@fieldwise_init
struct YamlService(Copyable, Movable):
    var host: String
    var port: Int
    var tls: Bool


@fieldwise_init
struct YamlAnchorDoc(Copyable, Movable):
    var defaults: YamlService
    var api: YamlService


@fieldwise_init
struct SchemaSample(Copyable, Movable):
    var tiny: Int8
    var port: UInt16
    var tags: Set[String]
    var note: Optional[String]


def _expect_json_err[T: AnyType](raw: String, label: String) raises:
    pass


def _assert_json_str_fails(raw: Span[UInt8, _], label: String) raises:
    var failed = False
    try:
        _ = from_json_borrowed[StrBox](raw)
    except:
        failed = True
    assert_true(failed, "RFC 8259 JSON should reject: " + label)


def _assert_json_int_fails(raw: String, label: String) raises:
    var failed = False
    try:
        _ = from_json[IntBox](raw)
    except:
        failed = True
    assert_true(failed, "RFC 8259 JSON should reject: " + label)


def _assert_json_float_fails(raw: String, label: String) raises:
    var failed = False
    try:
        _ = from_json[FloatBox](raw)
    except:
        failed = True
    assert_true(failed, "RFC 8259 JSON should reject: " + label)


# ===========================================================================
# 1. RFC 8259 (JSON) & RFC 3629 (UTF-8)
# ===========================================================================


def test_rfc8259_json_valid() raises:
    # Surrogate pair \uD83D\uDE00 -> U+1F600 (4-byte UTF-8: F0 9F 98 80)
    var emoji = from_json[StrBox]('{"s":"\\uD83D\\uDE00"}')
    var eb = emoji.s.as_bytes()
    assert_equal(len(eb), 4)
    assert_equal(Int(eb[0]), 0xF0)
    assert_equal(Int(eb[1]), 0x9F)
    assert_equal(Int(eb[2]), 0x98)
    assert_equal(Int(eb[3]), 0x80)

    # All standard escapes
    var esc = from_json[StrBox]('{"s":"\\"\\\\\\/\\b\\f\\n\\r\\t"}')
    assert_equal(len(esc.s.as_bytes()), 8)

    # Valid raw multi-byte UTF-8 (2-, 3-, 4-byte)
    var utf8 = from_json[StrBox]('{"s":"café 日本語 🚀"}')
    assert_equal(utf8.s, "café 日本語 🚀")

    # -0 and exponents
    var z = from_json[IntBox]('{"v":-0}')
    assert_equal(z.v, 0)
    var f = from_json[FloatBox]('{"v":1.5E+2}')
    assert_equal(f.v, 150.0)

    # NaN / Inf serialize to JSON null (RFC 8259 forbids bare NaN/Infinity)
    var nan_val = Float64(0.0) / Float64(0.0)
    var inf_val = Float64(1.0) / Float64(0.0)
    assert_equal(to_json(FloatBox(nan_val)), '{"v":null}')
    assert_equal(to_json(FloatBox(inf_val)), '{"v":null}')
    print("  PASS: test_rfc8259_json_valid")


def test_rfc8259_json_invalid() raises:
    # Malformed numbers
    _assert_json_int_fails('{"v":01}', "leading zero int")
    _assert_json_int_fails('{"v":-01}', "negative leading zero int")
    _assert_json_float_fails('{"v":01.5}', "leading zero float")
    _assert_json_float_fails('{"v":1.}', "trailing dot without digits")
    _assert_json_float_fails('{"v":1e+}', "exponent without digits")
    _assert_json_float_fails('{"v":+1}', "leading plus")

    # Trailing commas & trailing garbage
    _assert_json_int_fails('{"v":1,}', "trailing comma in object")
    _assert_json_int_fails('{"v":1} trailing', "trailing garbage after object")
    var list_bad = False
    try:
        _ = from_json[List[Int]]("[1,2,]")
    except:
        list_bad = True
    assert_true(list_bad, "trailing comma in array")

    # Unescaped control characters (< 0x20)
    var ctrl: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0x0A, 0x22, 0x7D]
    _assert_json_str_fails(Span(ctrl), "unescaped newline")
    var nul: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0x00, 0x22, 0x7D]
    _assert_json_str_fails(Span(nul), "unescaped NUL")

    # Unpaired UTF-16 surrogates & invalid escapes
    var s1 = '{"s":"\\uD800"}'
    _assert_json_str_fails(s1.as_bytes(), "unpaired high surrogate")
    var s2 = '{"s":"\\uDC00"}'
    _assert_json_str_fails(s2.as_bytes(), "unpaired low surrogate")
    var s3 = '{"s":"\\u123G"}'
    _assert_json_str_fails(s3.as_bytes(), "invalid hex escape")
    var s4 = '{"s":"\\x20"}'
    _assert_json_str_fails(s4.as_bytes(), "invalid \\x escape")

    # RFC 3629 invalid UTF-8 sequences in raw JSON strings
    var overlong: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0xC0, 0xAF, 0x22, 0x7D]
    _assert_json_str_fails(Span(overlong), "overlong 2-byte UTF-8")
    var lone_cont: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0x80, 0x22, 0x7D]
    _assert_json_str_fails(Span(lone_cont), "lone continuation byte")
    var utf8_surr: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0xED, 0xA0, 0x80, 0x22, 0x7D]
    _assert_json_str_fails(Span(utf8_surr), "UTF-8 encoded surrogate")
    var above_max: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0xF4, 0x90, 0x80, 0x80, 0x22, 0x7D]
    _assert_json_str_fails(Span(above_max), "code point above U+10FFFF")
    var trunc_utf8: List[UInt8] = [0x7B, 0x22, 0x73, 0x22, 0x3A, 0x22, 0xE2, 0x82, 0x22, 0x7D]
    _assert_json_str_fails(Span(trunc_utf8), "truncated 3-byte UTF-8")
    print("  PASS: test_rfc8259_json_invalid")


# ===========================================================================
# 2. RFC 8949 (CBOR)
# ===========================================================================


def test_rfc8949_cbor_vectors_and_safety() raises:
    # RFC 8949 Appendix A float16 vectors inside single-field array [v]
    # 1.5 -> 0xF9 0x3E 0x00
    var f16_15: List[UInt8] = [0x81, 0xF9, 0x3E, 0x00]
    assert_equal(from_cbor[FloatBox, as_array=True](Span(f16_15)).v, 1.5)
    # 65504.0 -> 0xF9 0x7B 0xFF
    var f16_max: List[UInt8] = [0x81, 0xF9, 0x7B, 0xFF]
    assert_equal(from_cbor[FloatBox, as_array=True](Span(f16_max)).v, 65504.0)
    # Subnormal min 2^-24 (5.960464477539063e-8) -> 0xF9 0x00 0x01
    var f16_sub: List[UInt8] = [0x81, 0xF9, 0x00, 0x01]
    var sub = from_cbor[FloatBox, as_array=True](Span(f16_sub)).v
    assert_true(sub > 5.96e-8 and sub < 5.97e-8, "float16 subnormal")
    # +Inf -> 0xF9 0x7C 0x00, NaN -> 0xF9 0x7E 0x00
    var f16_inf: List[UInt8] = [0x81, 0xF9, 0x7C, 0x00]
    assert_true(isinf(from_cbor[FloatBox, as_array=True](Span(f16_inf)).v))
    var f16_nan: List[UInt8] = [0x81, 0xF9, 0x7E, 0x00]
    assert_true(isnan(from_cbor[FloatBox, as_array=True](Span(f16_nan)).v))

    # Semantic tag (major 6, tag 1) + undefined (0xF7) as None
    var tagged_undef: List[UInt8] = [0xC1, 0x81, 0xF7]
    assert_false(Bool(from_cbor[OptIntBox, as_array=True](Span(tagged_undef)).v))

    # Indefinite-length map + indefinite-length text string: {_ "s": (_ "he", "llo") }
    var indef_map: List[UInt8] = [
        0xBF,
        0x61, 0x73,  # "s"
        0x7F, 0x62, 0x68, 0x65, 0x63, 0x6C, 0x6C, 0x6F, 0xFF,  # "hello"
        0xFF,
    ]
    assert_equal(from_cbor[StrBox](Span(indef_map)).s, "hello")

    # Negative: trailing bytes rejected
    var trailing = to_cbor(IntBox(7))
    trailing.append(0x00)
    var failed_trail = False
    try:
        _ = from_cbor[IntBox](Span(trailing))
    except:
        failed_trail = True
    assert_true(failed_trail, "CBOR must reject trailing bytes")

    # Negative: truncated indefinite array inside decode_skip
    var trunc_indef: List[UInt8] = [
        0xA2,
        0x61, 0x78,  # unknown key "x"
        0x9F, 0x01,  # indefinite array missing 0xFF!
    ]
    var failed_trunc = False
    try:
        _ = from_cbor[IntBox](Span(trunc_indef))
    except:
        failed_trunc = True
    assert_true(failed_trunc, "CBOR must reject truncated indefinite container")

    # Negative: nesting depth > 64 inside decode_skip
    var deep = List[UInt8]()
    deep.append(0xA2)
    deep.append(0x61)
    deep.append(0x78)  # "x"
    for _ in range(70):
        deep.append(0x81)  # 70 nested 1-elem arrays
    deep.append(0x00)
    deep.append(0x61)
    deep.append(0x76)  # "v"
    deep.append(0x01)
    var failed_depth = False
    try:
        _ = from_cbor[IntBox](Span(deep))
    except:
        failed_depth = True
    assert_true(failed_depth, "CBOR must cap nesting depth at 64")
    print("  PASS: test_rfc8949_cbor_vectors_and_safety")


# ===========================================================================
# 3. MessagePack Specification
# ===========================================================================


def test_msgpack_spec_and_safety() raises:
    # Unknown fixext1 field skipped cleanly
    # {"x": fixext1(type=1, data=0x42), "v": 99}
    var with_ext: List[UInt8] = [
        0x82,
        0xA1, 0x78,  # "x"
        0xD4, 0x01, 0x42,  # fixext1
        0xA1, 0x76,  # "v"
        0x63,  # 99
    ]
    assert_equal(from_msgpack[IntBox](Span(with_ext)).v, 99)

    # Negative: forbidden 0xC1 ("never used") rejected
    var bad_c1: List[UInt8] = [0x81, 0xA1, 0x76, 0xC1]
    var failed_c1 = False
    try:
        _ = from_msgpack[IntBox](Span(bad_c1))
    except:
        failed_c1 = True
    assert_true(failed_c1, "MsgPack must reject 0xC1 never-used tag")

    # Negative: trailing bytes rejected
    var trailing = to_msgpack(IntBox(42))
    trailing.append(0x01)
    var failed_trail = False
    try:
        _ = from_msgpack[IntBox](Span(trailing))
    except:
        failed_trail = True
    assert_true(failed_trail, "MsgPack must reject trailing bytes")

    # Negative: nesting depth > 64 rejected
    var deep = List[UInt8]()
    deep.append(0x82)
    deep.append(0xA1)
    deep.append(0x78)
    for _ in range(70):
        deep.append(0x91)  # 70 nested fixarrays
    deep.append(0x00)
    deep.append(0xA1)
    deep.append(0x76)
    deep.append(0x01)
    var failed_depth = False
    try:
        _ = from_msgpack[IntBox](Span(deep))
    except:
        failed_depth = True
    assert_true(failed_depth, "MsgPack must cap nesting depth at 64")
    print("  PASS: test_msgpack_spec_and_safety")


# ===========================================================================
# 4. RFC 4180 (CSV) & NDJSON 1.0
# ===========================================================================


def test_rfc4180_csv_and_ndjson() raises:
    # CRLF, embedded comma, embedded CRLF, doubled quotes ""
    var csv = 'a,b\r\n1,"hello, ""world""\r\nline2"\r\n2,"plain"\r\n'
    var rows = from_csv[Pair](csv)
    assert_equal(len(rows), 2)
    assert_equal(rows[0].a, 1)
    assert_equal(rows[0].b, 'hello, "world"\r\nline2')
    assert_equal(rows[1].b, "plain")

    # Negative: unterminated quoted field
    var bad_quote = False
    try:
        _ = from_csv[Pair]('a,b\n1,"unterminated\n')
    except:
        bad_quote = True
    assert_true(bad_quote, "RFC 4180 CSV must reject unterminated quote")

    # Negative: trailing chars after closing quote
    var bad_after = False
    try:
        _ = from_csv[Pair]('a,b\n1,"ok"junk\n')
    except:
        bad_after = True
    assert_true(bad_after, "RFC 4180 CSV must reject trailing chars after quote")

    # NDJSON CRLF + blank lines
    var nd = '{"a":1,"b":"x"}\r\n\r\n{"a":2,"b":"y"}\r\n'
    var nd_rows = from_ndjson[Pair](nd)
    assert_equal(len(nd_rows), 2)
    assert_equal(nd_rows[1].b, "y")
    print("  PASS: test_rfc4180_csv_and_ndjson")


# ===========================================================================
# 5. TOML v1.0.0
# ===========================================================================


def test_toml_v1_conformance() raises:
    # \UXXXXXXXX 8-hex escape + line-ending backslash in """..."""
    var doc = (
        's = """\\\n'
        '   hello \\U0001F600\\\n'
        '   !"""\n'
    )
    var r = from_toml[StrBox](doc)
    assert_equal(r.s, "hello 😀!")

    # RFC 3339 date, local time, offset date-time, space-separated date-time
    var dates_doc = (
        "date = 2026-12-22\n"
        "time = 09:30:00\n"
        "dt_z = 2026-12-22T09:30:00Z\n"
        "dt_space = 2026-12-22 09:30:00+02:00\n"
    )
    var d = from_toml[TomlDates](dates_doc)
    assert_equal(d.date, "2026-12-22")
    assert_equal(d.time, "09:30:00")
    assert_equal(d.dt_z, "2026-12-22T09:30:00Z")
    assert_equal(d.dt_space, "2026-12-22 09:30:00+02:00")

    # Negative: duplicate key rejected
    var dup_key = False
    try:
        _ = from_toml[IntBox]("v = 1\nv = 2\n")
    except:
        dup_key = True
    assert_true(dup_key, "TOML 1.0 must reject duplicate keys")

    # Negative: duplicate explicit table header rejected
    var dup_tbl = False
    try:
        _ = from_toml[YamlAnchorDoc](
            '[defaults]\nhost = "a"\nport = 1\ntls = false\n'
            '[defaults]\nhost = "b"\n'
        )
    except:
        dup_tbl = True
    assert_true(dup_tbl, "TOML 1.0 must reject duplicate [table] headers")

    # Negative: surrogate in \uD800 rejected
    var bad_surr = False
    try:
        _ = from_toml[StrBox]('s = "\\uD800"\n')
    except:
        bad_surr = True
    assert_true(bad_surr, "TOML 1.0 must reject surrogate in \\uXXXX")

    # Negative: control char in single-line basic string rejected
    var ctrl_toml: List[UInt8] = [0x73, 0x20, 0x3D, 0x20, 0x22, 0x07, 0x22, 0x0A]
    var bad_ctrl = False
    try:
        _ = from_toml_borrowed[StrBox](Span(ctrl_toml))
    except:
        bad_ctrl = True
    assert_true(bad_ctrl, "TOML 1.0 must reject control char in basic string")
    print("  PASS: test_toml_v1_conformance")


# ===========================================================================
# 6. YAML 1.2 Core Schema + Anchors, Aliases, Merge Keys
# ===========================================================================


def test_yaml_1_2_conformance() raises:
    # Norway problem: NO / off decode as String per YAML 1.2 Core Schema,
    # while yes still decodes into Bool, and 0o755 decodes as octal 493.
    var y = (
        "---\n"
        "country: NO\n"
        "mode: off\n"
        "active: yes\n"
        "perms: 0o755\n"
        "...\n"
    )
    var p = from_yaml[YamlPlace](y)
    assert_equal(p.country, "NO")
    assert_equal(p.mode, "off")
    assert_true(p.active)
    assert_equal(p.perms, 493)

    # Anchors (&base), aliases (*base), and merge key (<<: *base) with override
    var anchored = (
        "defaults: &base\n"
        "  host: 127.0.0.1\n"
        "  port: 5432\n"
        "  tls: true\n"
        "api:\n"
        "  <<: *base\n"
        "  port: 8443\n"
    )
    var doc = from_yaml[YamlAnchorDoc](anchored)
    assert_equal(doc.defaults.host, "127.0.0.1")
    assert_equal(doc.defaults.port, 5432)
    assert_equal(doc.api.host, "127.0.0.1")
    assert_equal(doc.api.port, 8443)
    assert_true(doc.api.tls)

    # Negative: undefined alias rejected
    var bad_alias = False
    try:
        _ = from_yaml[StrBox]("s: *missing\n")
    except:
        bad_alias = True
    assert_true(bad_alias, "YAML must reject undefined alias")
    print("  PASS: test_yaml_1_2_conformance")


# ===========================================================================
# 7. JSON Schema Draft 2020-12
# ===========================================================================


def test_json_schema_2020_12() raises:
    var s = json_schema[SchemaSample, strict=True, include_dialect=True]()
    assert_true(
        "https://json-schema.org/draft/2020-12/schema" in s,
        "Draft 2020-12 $schema URI",
    )
    assert_true('"minimum":-128' in s and '"maximum":127' in s, "Int8 bounds")
    assert_true('"minimum":0' in s and '"maximum":65535' in s, "UInt16 bounds")
    assert_true('"uniqueItems":true' in s, "Set uniqueItems")
    assert_true('"additionalProperties":false' in s, "strict additionalProperties")
    print("  PASS: test_json_schema_2020_12")


def main() raises:
    print("=== morph RFC & Specification Conformance Tests ===")
    test_rfc8259_json_valid()
    test_rfc8259_json_invalid()
    test_rfc8949_cbor_vectors_and_safety()
    test_msgpack_spec_and_safety()
    test_rfc4180_csv_and_ndjson()
    test_toml_v1_conformance()
    test_yaml_1_2_conformance()
    test_json_schema_2020_12()
    print("=== All 8 RFC conformance test groups passed ===")
