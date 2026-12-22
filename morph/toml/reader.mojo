"""Direct TOML 1.0 deserializer via flat node arena and `morph.serde.Decoder`.

Eliminates the v0.2.3 TOML -> JSON string -> DOM -> struct double-parse:
parses TOML bytes in a single linear pass into a flat indexed arena (borrowing
clean string spans directly from the input buffer), then decodes directly into
any Mojo struct via `morph.serde.decode_value`.

Supports:
- Bare & quoted keys, dotted keys (`a.b.c = 1`)
- `[table]`, `[a.b.c]`, and `[[array.of.tables]]`
- Inline tables `{ k = v }`, multi-line arrays `[1, 2]`
- Basic `"..."` strings (with escapes), literal `'...'` strings, and multi-line
  `\"\"\"...\"\"\"` / `'''...'''` strings
- Decimal, hex (`0x`), octal (`0o`), binary (`0b`), and underscore-separated ints
- Exact floats including `inf`, `-inf`, `+inf`, `nan`
- Booleans, `#` comments, and zero-copy `BorrowedStr[o]`
"""

from std.collections import List, Optional
from std.memory import bitcast

from morph._internal.reader import (
    _encode_utf8,
    _hex_val,
    _narrow_int,
    _strtod_span,
    validate_utf8_span,
)
from morph.format import read_file_bytes
from morph.reflect import MorphBase
from morph.serde import BorrowedStr, Decoder, decode_value

comptime _TK_TABLE: UInt8 = 0
comptime _TK_ARRAY: UInt8 = 1
comptime _TK_STR: UInt8 = 2
comptime _TK_INT: UInt8 = 3
comptime _TK_UINT: UInt8 = 4
comptime _TK_FLOAT: UInt8 = 5
comptime _TK_BOOL: UInt8 = 6


def _unescape_toml_string(
    data: Span[UInt8, _], start: Int, end: Int, multiline: Bool
) raises -> List[UInt8]:
    """Unescape TOML 1.0 basic string (`\\uXXXX`, `\\UXXXXXXXX`, line-ending backslash)."""
    var out = List[UInt8](capacity=end - start)
    var i = start
    while i < end:
        var c = data[i]
        if c != 0x5C:  # '\'
            out.append(c)
            i += 1
            continue
        i += 1
        if i >= end:
            raise Error("TOML: unterminated escape sequence")
        var esc = data[i]
        if multiline and (
            esc == 0x20 or esc == 0x09 or esc == 0x0A or esc == 0x0D
        ):
            # TOML 1.0 line-ending backslash: must hit a newline, then trim all ws/newlines
            var saw_nl = False
            while i < end:
                var w = data[i]
                if w == 0x20 or w == 0x09:
                    i += 1
                elif w == 0x0A or w == 0x0D:
                    saw_nl = True
                    i += 1
                else:
                    break
            if not saw_nl:
                raise Error("TOML: invalid whitespace after line-ending backslash")
            continue
        i += 1
        if esc == 0x22:  # "
            out.append(0x22)
        elif esc == 0x5C:  # \
            out.append(0x5C)
        elif esc == 0x62:  # b
            out.append(0x08)
        elif esc == 0x66:  # f
            out.append(0x0C)
        elif esc == 0x6E:  # n
            out.append(0x0A)
        elif esc == 0x72:  # r
            out.append(0x0D)
        elif esc == 0x74:  # t
            out.append(0x09)
        elif esc == 0x75:  # uXXXX
            if i + 4 > end:
                raise Error("TOML: incomplete \\uXXXX escape")
            var cp: UInt32 = 0
            for k in range(4):
                var hv = _hex_val(data[i + k])
                if hv < 0:
                    raise Error("TOML: invalid hex digit in \\uXXXX escape")
                cp = (cp << 4) | UInt32(hv)
            i += 4
            if cp >= 0xD800 and cp <= 0xDFFF:
                raise Error("TOML: surrogate code point forbidden in \\uXXXX")
            _encode_utf8(out, cp)
        elif esc == 0x55:  # UXXXXXXXX
            if i + 8 > end:
                raise Error("TOML: incomplete \\UXXXXXXXX escape")
            var cp: UInt32 = 0
            for k in range(8):
                var hv = _hex_val(data[i + k])
                if hv < 0:
                    raise Error("TOML: invalid hex digit in \\UXXXXXXXX escape")
                cp = (cp << 4) | UInt32(hv)
            i += 8
            if cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF):
                raise Error("TOML: invalid Unicode scalar value in \\UXXXXXXXX")
            _encode_utf8(out, cp)
        else:
            raise Error("TOML: invalid escape sequence '\\" + chr(Int(esc)) + "'")
    return out^


def _is_toml_datetime_token(data: Span[UInt8, _], s: Int, e: Int) -> Bool:
    """Detect RFC 3339 TOML date / time / date-time tokens."""
    var n = e - s
    # Local time: HH:MM:SS...
    if (
        n >= 8
        and data[s] >= 0x30 and data[s] <= 0x39
        and data[s + 1] >= 0x30 and data[s + 1] <= 0x39
        and data[s + 2] == 0x3A
        and data[s + 3] >= 0x30 and data[s + 3] <= 0x39
        and data[s + 4] >= 0x30 and data[s + 4] <= 0x39
        and data[s + 5] == 0x3A
        and data[s + 6] >= 0x30 and data[s + 6] <= 0x39
        and data[s + 7] >= 0x30 and data[s + 7] <= 0x39
    ):
        return True
    # Local date / date-time: YYYY-MM-DD...
    if (
        n >= 10
        and data[s] >= 0x30 and data[s] <= 0x39
        and data[s + 1] >= 0x30 and data[s + 1] <= 0x39
        and data[s + 2] >= 0x30 and data[s + 2] <= 0x39
        and data[s + 3] >= 0x30 and data[s + 3] <= 0x39
        and data[s + 4] == 0x2D
        and data[s + 5] >= 0x30 and data[s + 5] <= 0x39
        and data[s + 6] >= 0x30 and data[s + 6] <= 0x39
        and data[s + 7] == 0x2D
        and data[s + 8] >= 0x30 and data[s + 8] <= 0x39
        and data[s + 9] >= 0x30 and data[s + 9] <= 0x39
    ):
        return True
    return False


struct _TomlNode(Copyable, Movable):
    var kind: UInt8
    var str_start: Int
    var str_end: Int
    var str_escaped: Bool
    var str_owned: String
    var int_val: Int64
    var uint_val: UInt64
    var float_val: Float64
    var bool_val: Bool
    var explicit_table: Bool
    var inline_table: Bool
    var keys: List[String]
    var children: List[Int]

    def __init__(out self, kind: UInt8):
        self.kind = kind
        self.str_start = 0
        self.str_end = 0
        self.str_escaped = False
        self.str_owned = String()
        self.int_val = 0
        self.uint_val = 0
        self.float_val = 0.0
        self.bool_val = False
        self.explicit_table = False
        self.inline_table = False
        self.keys = List[String]()
        self.children = List[Int]()


struct _TomlParser[o: ImmOrigin](Movable):
    var data: Span[UInt8, Self.o]
    var pos: Int
    var nodes: List[_TomlNode]

    def __init__(out self, data: Span[UInt8, Self.o]):
        self.data = data
        self.pos = 0
        self.nodes = List[_TomlNode](capacity=32)
        self.nodes.append(_TomlNode(_TK_TABLE))

    @always_inline
    def eof(self) -> Bool:
        return self.pos >= len(self.data)

    @always_inline
    def peek(self) -> UInt8:
        return self.data[self.pos]

    def skip_ws_inline(mut self):
        var n = len(self.data)
        while self.pos < n:
            var c = self.data[self.pos]
            if c == 0x20 or c == 0x09:
                self.pos += 1
            else:
                break

    def skip_ws_and_comments(mut self):
        var n = len(self.data)
        while self.pos < n:
            var c = self.data[self.pos]
            if c == 0x20 or c == 0x09 or c == 0x0A or c == 0x0D:
                self.pos += 1
            elif c == 0x23:  # #
                while self.pos < n and self.data[self.pos] != 0x0A:
                    self.pos += 1
            else:
                break

    def skip_to_eol(mut self) raises:
        self.skip_ws_inline()
        var n = len(self.data)
        if self.pos >= n:
            return
        var c = self.data[self.pos]
        if c == 0x23:  # #
            while self.pos < n and self.data[self.pos] != 0x0A:
                self.pos += 1
        elif c == 0x0D:
            self.pos += 1
            if self.pos < n and self.data[self.pos] == 0x0A:
                self.pos += 1
        elif c == 0x0A:
            self.pos += 1
        else:
            raise Error("TOML: unexpected trailing characters on line")

    def _new_node(mut self, var node: _TomlNode) -> Int:
        var idx = len(self.nodes)
        self.nodes.append(node^)
        return idx

    def _find_or_create_table(
        mut self, parent: Int, key: String, *, explicit: Bool = False
    ) raises -> Int:
        if self.nodes[parent].inline_table:
            raise Error("TOML: cannot add keys to inline table")
        for i in range(len(self.nodes[parent].keys)):
            if self.nodes[parent].keys[i] == key:
                var child = self.nodes[parent].children[i]
                if self.nodes[child].kind == _TK_TABLE:
                    if explicit:
                        if self.nodes[child].explicit_table:
                            raise Error("TOML: duplicate table '[" + key + "]'")
                        if self.nodes[child].inline_table:
                            raise Error(
                                "TOML: cannot reopen inline table '" + key + "'"
                            )
                        self.nodes[child].explicit_table = True
                    return child
                if self.nodes[child].kind == _TK_ARRAY and not explicit:
                    var arr_len = len(self.nodes[child].children)
                    if arr_len > 0:
                        return self.nodes[child].children[arr_len - 1]
                raise Error("TOML: key '" + key + "' redefined as table")
        var node = _TomlNode(_TK_TABLE)
        node.explicit_table = explicit
        var idx = self._new_node(node^)
        self.nodes[parent].keys.append(key)
        self.nodes[parent].children.append(idx)
        return idx

    def _append_array_table(mut self, parent: Int, key: String) raises -> Int:
        var arr_idx = -1
        for i in range(len(self.nodes[parent].keys)):
            if self.nodes[parent].keys[i] == key:
                arr_idx = self.nodes[parent].children[i]
                if self.nodes[arr_idx].kind != _TK_ARRAY:
                    raise Error(
                        "TOML: key '" + key + "' redefined as array of tables"
                    )
                break
        if arr_idx < 0:
            arr_idx = self._new_node(_TomlNode(_TK_ARRAY))
            self.nodes[parent].keys.append(key)
            self.nodes[parent].children.append(arr_idx)
        var elem_idx = self._new_node(_TomlNode(_TK_TABLE))
        self.nodes[arr_idx].children.append(elem_idx)
        return elem_idx

    def _set_key(mut self, table_idx: Int, key: String, val_idx: Int) raises:
        for i in range(len(self.nodes[table_idx].keys)):
            if self.nodes[table_idx].keys[i] == key:
                raise Error("TOML: duplicate key '" + key + "'")
        self.nodes[table_idx].keys.append(key)
        self.nodes[table_idx].children.append(val_idx)

    def parse_key_segment(mut self) raises -> String:
        self.skip_ws_inline()
        if self.eof():
            raise Error("TOML: unexpected EOF expecting key")
        var c = self.peek()
        if c == 0x22:  # "
            var node_idx = self.parse_basic_string()
            var node_ref = self.nodes[node_idx].copy()
            if node_ref.str_escaped:
                return node_ref.str_owned
            return String(
                unsafe_from_utf8=self.data[node_ref.str_start : node_ref.str_end]
            )
        if c == 0x27:  # '
            var node_idx = self.parse_literal_string()
            return String(
                unsafe_from_utf8=self.data[
                    self.nodes[node_idx].str_start : self.nodes[node_idx].str_end
                ]
            )
        var start = self.pos
        var n = len(self.data)
        while self.pos < n:
            var b = self.data[self.pos]
            var ok = (
                (b >= 0x41 and b <= 0x5A)
                or (b >= 0x61 and b <= 0x7A)
                or (b >= 0x30 and b <= 0x39)
                or b == 0x5F
                or b == 0x2D
            )
            if ok:
                self.pos += 1
            else:
                break
        if self.pos == start:
            raise Error("TOML: invalid key character")
        return String(unsafe_from_utf8=self.data[start : self.pos])

    def parse_dotted_key(mut self) raises -> List[String]:
        var parts = List[String]()
        parts.append(self.parse_key_segment())
        while True:
            self.skip_ws_inline()
            if not self.eof() and self.peek() == 0x2E:  # .
                self.pos += 1
                parts.append(self.parse_key_segment())
            else:
                break
        return parts^

    def parse_basic_string(mut self) raises -> Int:
        var n = len(self.data)
        # Check for multiline """
        if (
            self.pos + 2 < n
            and self.data[self.pos + 1] == 0x22
            and self.data[self.pos + 2] == 0x22
        ):
            self.pos += 3
            if self.pos < n and self.data[self.pos] == 0x0D:
                self.pos += 1
            if self.pos < n and self.data[self.pos] == 0x0A:
                self.pos += 1
            var start = self.pos
            var escaped = False
            while self.pos + 2 < n:
                var c = self.data[self.pos]
                if c == 0x5C:
                    escaped = True
                    self.pos += 2
                    continue
                if (
                    c == 0x22
                    and self.data[self.pos + 1] == 0x22
                    and self.data[self.pos + 2] == 0x22
                ):
                    # TOML 1.0 allows up to 2 extra quotes right before closing """
                    var end = self.pos
                    self.pos += 3
                    while self.pos < n and self.data[self.pos] == 0x22 and (end + 2) >= self.pos - 3:
                        end += 1
                        self.pos += 1
                    var node = _TomlNode(_TK_STR)
                    if escaped:
                        node.str_escaped = True
                        var unesc = _unescape_toml_string(
                            self.data, start, end, True
                        )
                        node.str_owned = String(unsafe_from_utf8=unesc)
                    else:
                        validate_utf8_span(self.data, start, end)
                        node.str_start = start
                        node.str_end = end
                    return self._new_node(node^)
                self.pos += 1
            raise Error("TOML: unterminated multiline string")

        self.pos += 1  # skip "
        var start = self.pos
        var escaped = False
        var non_ascii: UInt8 = 0
        while self.pos < n:
            var c = self.data[self.pos]
            if c == 0x5C:
                escaped = True
                self.pos += 2
                continue
            if c == 0x22:
                var end = self.pos
                self.pos += 1
                var node = _TomlNode(_TK_STR)
                if escaped:
                    node.str_escaped = True
                    var unesc = _unescape_toml_string(
                        self.data, start, end, False
                    )
                    node.str_owned = String(unsafe_from_utf8=unesc)
                else:
                    if (non_ascii & 0x80) != 0:
                        validate_utf8_span(self.data, start, end)
                    node.str_start = start
                    node.str_end = end
                return self._new_node(node^)
            if (c < 0x20 and c != 0x09) or c == 0x7F:
                raise Error("TOML: control character in basic string")
            non_ascii |= c
            self.pos += 1
        raise Error("TOML: unterminated basic string")

    def parse_literal_string(mut self) raises -> Int:
        var n = len(self.data)
        if (
            self.pos + 2 < n
            and self.data[self.pos + 1] == 0x27
            and self.data[self.pos + 2] == 0x27
        ):
            self.pos += 3
            if self.pos < n and self.data[self.pos] == 0x0D:
                self.pos += 1
            if self.pos < n and self.data[self.pos] == 0x0A:
                self.pos += 1
            var start = self.pos
            while self.pos + 2 < n:
                if (
                    self.data[self.pos] == 0x27
                    and self.data[self.pos + 1] == 0x27
                    and self.data[self.pos + 2] == 0x27
                ):
                    var end = self.pos
                    self.pos += 3
                    validate_utf8_span(self.data, start, end)
                    var node = _TomlNode(_TK_STR)
                    node.str_start = start
                    node.str_end = end
                    return self._new_node(node^)
                self.pos += 1
            raise Error("TOML: unterminated multiline literal string")

        self.pos += 1  # skip '
        var start = self.pos
        while self.pos < n:
            var c = self.data[self.pos]
            if c == 0x27:
                var end = self.pos
                self.pos += 1
                validate_utf8_span(self.data, start, end)
                var node = _TomlNode(_TK_STR)
                node.str_start = start
                node.str_end = end
                return self._new_node(node^)
            if (c < 0x20 and c != 0x09) or c == 0x7F:
                raise Error("TOML: control character in literal string")
            self.pos += 1
        raise Error("TOML: unterminated literal string")

    def parse_array(mut self) raises -> Int:
        self.pos += 1  # skip [
        var arr_idx = self._new_node(_TomlNode(_TK_ARRAY))
        while True:
            self.skip_ws_and_comments()
            if self.eof():
                raise Error("TOML: unterminated array")
            if self.peek() == 0x5D:  # ]
                self.pos += 1
                return arr_idx
            var elem_idx = self.parse_value()
            self.nodes[arr_idx].children.append(elem_idx)
            self.skip_ws_and_comments()
            if self.eof():
                raise Error("TOML: unterminated array")
            var c = self.peek()
            if c == 0x2C:  # ,
                self.pos += 1
            elif c == 0x5D:  # ]
                self.pos += 1
                return arr_idx
            else:
                raise Error("TOML: expected ',' or ']' in array")

    def parse_inline_table(mut self) raises -> Int:
        self.pos += 1  # skip {
        var tbl_idx = self._new_node(_TomlNode(_TK_TABLE))
        self.skip_ws_inline()
        if not self.eof() and self.peek() == 0x7D:  # }
            self.pos += 1
            self.nodes[tbl_idx].inline_table = True
            return tbl_idx
        while True:
            self.skip_ws_inline()
            var path = self.parse_dotted_key()
            self.skip_ws_inline()
            if self.eof() or self.peek() != 0x3D:  # =
                raise Error("TOML: expected '=' in inline table")
            self.pos += 1
            self.skip_ws_inline()
            var val_idx = self.parse_value()
            var cur = tbl_idx
            for i in range(len(path) - 1):
                cur = self._find_or_create_table(cur, path[i])
            self._set_key(cur, path[len(path) - 1], val_idx)
            self.skip_ws_inline()
            if self.eof():
                raise Error("TOML: unterminated inline table")
            var c = self.peek()
            if c == 0x2C:  # ,
                self.pos += 1
            elif c == 0x7D:  # }
                self.pos += 1
                self.nodes[tbl_idx].inline_table = True
                return tbl_idx
            else:
                raise Error("TOML: expected ',' or '}' in inline table")

    def parse_value(mut self) raises -> Int:
        self.skip_ws_inline()
        if self.eof():
            raise Error("TOML: unexpected EOF expecting value")
        var c = self.peek()
        if c == 0x22:
            return self.parse_basic_string()
        if c == 0x27:
            return self.parse_literal_string()
        if c == 0x5B:
            return self.parse_array()
        if c == 0x7B:
            return self.parse_inline_table()

        # Bare token: bool, int, float, inf, nan
        var start = self.pos
        var n = len(self.data)
        while self.pos < n:
            var b = self.data[self.pos]
            if (
                b == 0x20
                or b == 0x09
                or b == 0x0A
                or b == 0x0D
                or b == 0x2C
                or b == 0x5D
                or b == 0x7D
                or b == 0x23
            ):
                break
            self.pos += 1
        var raw = self.data[start : self.pos]
        var tok = StringSpan(unsafe_from_utf8=raw)
        if tok == "true":
            var node = _TomlNode(_TK_BOOL)
            node.bool_val = True
            return self._new_node(node^)
        if tok == "false":
            var node = _TomlNode(_TK_BOOL)
            node.bool_val = False
            return self._new_node(node^)
        if tok == "inf" or tok == "+inf":
            var node = _TomlNode(_TK_FLOAT)
            node.float_val = bitcast[DType.float64](UInt64(0x7FF0000000000000))
            return self._new_node(node^)
        if tok == "-inf":
            var node = _TomlNode(_TK_FLOAT)
            node.float_val = bitcast[DType.float64](UInt64(0xFFF0000000000000))
            return self._new_node(node^)
        if tok == "nan" or tok == "+nan" or tok == "-nan":
            var node = _TomlNode(_TK_FLOAT)
            node.float_val = bitcast[DType.float64](UInt64(0x7FF8000000000000))
            return self._new_node(node^)
        # RFC 3339 date / time / date-time (including space-separated `YYYY-MM-DD HH:MM:SS`)
        if _is_toml_datetime_token(self.data, start, self.pos):
            if (
                self.pos - start == 10
                and self.pos + 9 <= n
                and self.data[self.pos] == 0x20
                and _is_toml_datetime_token(
                    self.data, self.pos + 1, self.pos + 9
                )
            ):
                self.pos += 1
                while self.pos < n:
                    var b = self.data[self.pos]
                    if (
                        b == 0x20
                        or b == 0x09
                        or b == 0x0A
                        or b == 0x0D
                        or b == 0x2C
                        or b == 0x5D
                        or b == 0x7D
                        or b == 0x23
                    ):
                        break
                    self.pos += 1
            var node = _TomlNode(_TK_STR)
            node.str_start = start
            node.str_end = self.pos
            return self._new_node(node^)
        return self._parse_number_token(raw)

    def _parse_number_token(mut self, raw: Span[UInt8, _]) raises -> Int:
        var m = len(raw)
        if m == 0:
            raise Error("TOML: empty value")

        # Hex / Oct / Bin integers
        if m > 2 and raw[0] == 0x30:
            var base_ch = raw[1]
            if base_ch == 0x78 or base_ch == 0x6F or base_ch == 0x62:
                var base = UInt64(
                    16 if base_ch == 0x78 else (8 if base_ch == 0x6F else 2)
                )
                var acc: UInt64 = 0
                for i in range(2, m):
                    var b = raw[i]
                    if b == 0x5F:
                        continue
                    var d: Int = -1
                    if b >= 0x30 and b <= 0x39:
                        d = Int(b - 0x30)
                    elif b >= 0x61 and b <= 0x66:
                        d = Int(b - 0x61) + 10
                    elif b >= 0x41 and b <= 0x46:
                        d = Int(b - 0x41) + 10
                    if d < 0 or UInt64(d) >= base:
                        raise Error("TOML: invalid digit in base-prefixed int")
                    acc = acc * base + UInt64(d)
                var node = _TomlNode(_TK_UINT)
                node.uint_val = acc
                return self._new_node(node^)

        var is_float = False
        var has_underscore = False
        for i in range(m):
            var b = raw[i]
            if b == 0x2E or b == 0x65 or b == 0x45:
                is_float = True
            elif b == 0x5F:
                has_underscore = True

        if is_float:
            var val: Float64
            if has_underscore:
                var clean = List[UInt8](capacity=m)
                for i in range(m):
                    if raw[i] != 0x5F:
                        clean.append(raw[i])
                val = _strtod_span(clean, 0, len(clean))
            else:
                val = _strtod_span(raw, 0, m)
            var node = _TomlNode(_TK_FLOAT)
            node.float_val = val
            return self._new_node(node^)

        # Decimal integer
        var i = 0
        var neg = False
        if raw[0] == 0x2D:
            neg = True
            i = 1
        elif raw[0] == 0x2B:
            i = 1
        if i >= m:
            raise Error("TOML: invalid number")
        var mag: UInt64 = 0
        var digits = 0
        while i < m:
            var b = raw[i]
            if b == 0x5F:
                i += 1
                continue
            if b < 0x30 or b > 0x39:
                raise Error(
                    "TOML: invalid number '"
                    + String(unsafe_from_utf8=raw)
                    + "'"
                )
            var d = UInt64(b - 0x30)
            if digits >= 19 and mag > (UInt64.max - d) // 10:
                raise Error("TOML: integer overflow")
            mag = mag * 10 + d
            digits += 1
            i += 1
        if digits == 0:
            raise Error("TOML: invalid number")
        if neg:
            var node = _TomlNode(_TK_INT)
            node.int_val = _narrow_int[DType.int64](mag, True)
            return self._new_node(node^)
        if mag <= UInt64(Int64.max):
            var node = _TomlNode(_TK_INT)
            node.int_val = Int64(mag)
            return self._new_node(node^)
        var node = _TomlNode(_TK_UINT)
        node.uint_val = mag
        return self._new_node(node^)

    def parse_document(mut self) raises:
        var cur_table = 0
        while True:
            self.skip_ws_and_comments()
            if self.eof():
                break
            var c = self.peek()
            if c == 0x5B:  # [table] or [[array]]
                self.pos += 1
                var is_array = False
                if not self.eof() and self.peek() == 0x5B:
                    is_array = True
                    self.pos += 1
                var path = self.parse_dotted_key()
                self.skip_ws_inline()
                if self.eof() or self.peek() != 0x5D:
                    raise Error("TOML: expected ']' in table header")
                self.pos += 1
                if is_array:
                    if self.eof() or self.peek() != 0x5D:
                        raise Error("TOML: expected ']]' in array table header")
                    self.pos += 1
                self.skip_to_eol()

                var tbl = 0
                for i in range(len(path) - 1):
                    tbl = self._find_or_create_table(tbl, path[i])
                if is_array:
                    cur_table = self._append_array_table(
                        tbl, path[len(path) - 1]
                    )
                else:
                    cur_table = self._find_or_create_table(
                        tbl, path[len(path) - 1], explicit=True
                    )
            else:
                var path = self.parse_dotted_key()
                self.skip_ws_inline()
                if self.eof() or self.peek() != 0x3D:
                    raise Error("TOML: expected '=' after key")
                self.pos += 1
                var val_idx = self.parse_value()
                self.skip_to_eol()

                var tbl = cur_table
                for i in range(len(path) - 1):
                    tbl = self._find_or_create_table(tbl, path[i])
                self._set_key(tbl, path[len(path) - 1], val_idx)


    def into_nodes(deinit self) -> List[_TomlNode]:
        return self.nodes^


# ===========================================================================
# TomlDecoder (implements format-agnostic `Decoder` over the flat arena)
# ===========================================================================


@fieldwise_init
struct _ArenaFrame(Copyable, Movable):
    var node_idx: Int
    var cursor: Int


struct TomlDecoder[o: ImmOrigin](Decoder, Movable):
    """Streaming `Decoder` reading directly out of a parsed TOML arena."""

    var data: Span[UInt8, Self.o]
    var nodes: List[_TomlNode]
    var cur: Int
    var stack: List[_ArenaFrame]

    def __init__(out self, data: Span[UInt8, Self.o], var nodes: List[_TomlNode]):
        self.data = data
        self.nodes = nodes^
        self.cur = 0
        self.stack = List[_ArenaFrame](capacity=8)

    @always_inline
    def decode_try_null(mut self) raises -> Bool:
        return False

    def decode_bool(mut self) raises -> Bool:
        if self.nodes[self.cur].kind != _TK_BOOL:
            raise Error("TOML: expected bool")
        return self.nodes[self.cur].bool_val

    def decode_int[dtype: DType](mut self) raises -> Scalar[dtype]:
        var k = self.nodes[self.cur].kind
        if k == _TK_INT:
            var v = self.nodes[self.cur].int_val
            if v < 0:
                var mag = UInt64(0) - bitcast[DType.uint64](v)
                return _narrow_int[dtype](mag, True)
            return _narrow_int[dtype](UInt64(v), False)
        if k == _TK_UINT:
            return _narrow_int[dtype](self.nodes[self.cur].uint_val, False)
        raise Error("TOML: expected integer")

    def decode_float[dtype: DType](mut self) raises -> Scalar[dtype]:
        var k = self.nodes[self.cur].kind
        if k == _TK_FLOAT:
            return Scalar[dtype](self.nodes[self.cur].float_val)
        if k == _TK_INT:
            return Scalar[dtype](Float64(self.nodes[self.cur].int_val))
        if k == _TK_UINT:
            return Scalar[dtype](Float64(self.nodes[self.cur].uint_val))
        raise Error("TOML: expected number")

    def decode_str(mut self) raises -> String:
        if self.nodes[self.cur].kind != _TK_STR:
            raise Error("TOML: expected string")
        if self.nodes[self.cur].str_escaped:
            return self.nodes[self.cur].str_owned
        return String(
            unsafe_from_utf8=self.data[
                self.nodes[self.cur].str_start : self.nodes[self.cur].str_end
            ]
        )

    def decode_borrowed_str[bo: ImmOrigin](mut self) raises -> BorrowedStr[bo]:
        if self.nodes[self.cur].kind != _TK_STR:
            raise Error("TOML: expected string")
        if not self.nodes[self.cur].str_escaped:
            comptime if Span[UInt8, Self.o] == Span[UInt8, bo]:
                var s = self.nodes[self.cur].str_start
                var e = self.nodes[self.cur].str_end
                var borrowed = Span[UInt8, bo](
                    unsafe_ptr=self.data.unsafe_ptr()
                    .unsafe_offset(s)
                    .unsafe_origin_cast[bo](),
                    length=e - s,
                )
                return BorrowedStr[bo](borrowed)
        return BorrowedStr[bo](self.decode_str())

    def decode_bytes(mut self) raises -> List[UInt8]:
        var n = self.decode_seq_begin()
        var out = List[UInt8](capacity=n if n > 0 else 0)
        var first = True
        while self.decode_seq_next(first):
            first = False
            out.append(self.decode_int[DType.uint8]())
        return out^

    def decode_seq_begin(mut self) raises -> Int:
        if self.nodes[self.cur].kind != _TK_ARRAY:
            raise Error("TOML: expected array")
        var n = len(self.nodes[self.cur].children)
        self.stack.append(_ArenaFrame(self.cur, 0))
        return n

    def decode_seq_next(mut self, first: Bool) raises -> Bool:
        var top = len(self.stack) - 1
        var node_idx = self.stack[top].node_idx
        var c = self.stack[top].cursor
        if c >= len(self.nodes[node_idx].children):
            _ = self.stack.pop()
            return False
        self.cur = self.nodes[node_idx].children[c]
        self.stack[top].cursor = c + 1
        return True

    def decode_map_begin(mut self) raises -> Int:
        if self.nodes[self.cur].kind != _TK_TABLE:
            raise Error("TOML: expected table")
        var n = len(self.nodes[self.cur].keys)
        self.stack.append(_ArenaFrame(self.cur, 0))
        return n

    def decode_map_next(mut self, first: Bool) raises -> Bool:
        var top = len(self.stack) - 1
        var node_idx = self.stack[top].node_idx
        var c = self.stack[top].cursor
        if c >= len(self.nodes[node_idx].keys):
            _ = self.stack.pop()
            return False
        self.cur = self.nodes[node_idx].children[c]
        self.stack[top].cursor = c + 1
        return True

    def decode_map_key(mut self) raises -> String:
        var top = len(self.stack) - 1
        var node_idx = self.stack[top].node_idx
        var c = self.stack[top].cursor - 1
        return self.nodes[node_idx].keys[c]

    @always_inline
    def decode_skip(mut self) raises:
        pass


# ===========================================================================
# Public TOML deserialization API
# ===========================================================================


def from_toml_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](data: Span[UInt8, o]) raises -> T:
    """Deserialize TOML 1.0 bytes into `T` with zero-copy `BorrowedStr[o]` support."""
    var parser = _TomlParser(data)
    parser.parse_document()
    var dec = TomlDecoder(data, parser^.into_nodes())
    return decode_value[
        T,
        TomlDecoder[o],
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=False,
    ](dec)


def from_toml_bytes[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](data: Span[UInt8, _]) raises -> T:
    """Deserialize UTF-8 TOML 1.0 bytes into `T`."""
    return from_toml_borrowed[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](data)


def from_toml[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](toml_str: String) raises -> T:
    """Deserialize a TOML 1.0 string into struct `T`."""
    return from_toml_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](toml_str.as_bytes())


def try_from_toml[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](toml_str: String) -> Optional[T]:
    """Non-raising variant of `from_toml`; returns `None` on any error."""
    try:
        return from_toml[
            T,
            rename=rename,
            skip_private=skip_private,
            default_if_missing=default_if_missing,
            strict=strict,
        ](toml_str)
    except:
        return None


def from_toml_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](path: String) raises -> T:
    """Read and deserialize a TOML file at `path` into `T`."""
    var bytes = read_file_bytes(path)
    return from_toml_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](bytes)
