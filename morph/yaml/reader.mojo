"""Direct YAML 1.2 deserializer via flat node arena and `morph.serde.Decoder`.

Eliminates the v0.2.3 YAML -> JSON string -> DOM -> struct double-parse:
scans lines as zero-copy byte ranges over `Span[UInt8, o]` into a flat node
arena, then decodes directly into any Mojo struct via `morph.serde.decode_value`.

Supports:
- Block mappings and nested indented mappings
- Block sequences (`- scalar`, `- key: val` inline struct items, nested lists)
- Flow mappings (`{a: 1, b: 2}`) and flow sequences (`[1, 2, 3]`)
- Double-quoted (with escapes), single-quoted (`''`), and plain scalars
- Literal (`|`, `|-`) and folded (`>`, `>-`) multiline block scalars
- `#` comments, `---` / `...` document markers
- `null` / `~` / empty as null, `true`/`false`/`yes`/`no`/`on`/`off` as bool
- `.inf`, `-.inf`, `.nan`, hex `0x`, octal `0o`, and zero-copy `BorrowedStr[o]`
"""

from std.collections import List, Optional
from std.memory import bitcast

from morph._internal.reader import _narrow_int, _strtod_span, unescape_json_span
from morph.format import read_file_bytes
from morph.reflect import MorphBase
from morph.serde import BorrowedStr, Decoder, decode_value

comptime _YK_NULL: UInt8 = 0
comptime _YK_BOOL: UInt8 = 1
comptime _YK_INT: UInt8 = 2
comptime _YK_UINT: UInt8 = 3
comptime _YK_FLOAT: UInt8 = 4
comptime _YK_STR: UInt8 = 5
comptime _YK_SEQ: UInt8 = 6
comptime _YK_MAP: UInt8 = 7


@fieldwise_init
struct _YamlLine(Copyable, Movable):
    var indent: Int
    var start: Int
    var end: Int


struct _YamlNode(Copyable, Movable):
    var kind: UInt8
    var str_start: Int
    var str_end: Int
    var str_owned_flag: Bool
    var str_owned: String
    var int_val: Int64
    var uint_val: UInt64
    var float_val: Float64
    var bool_val: Bool
    var keys: List[String]
    var children: List[Int]

    def __init__(out self, kind: UInt8):
        self.kind = kind
        self.str_start = 0
        self.str_end = 0
        self.str_owned_flag = False
        self.str_owned = String()
        self.int_val = 0
        self.uint_val = 0
        self.float_val = 0.0
        self.bool_val = False
        self.keys = List[String]()
        self.children = List[Int]()


def _strip_comment(data: Span[UInt8, _], start: Int, end: Int) -> Int:
    """Return end index stripped of trailing unquoted `# comment` and spaces."""
    var in_sq = False
    var in_dq = False
    var i = start
    var cut = end
    while i < end:
        var c = data[i]
        if in_dq:
            if c == 0x5C:
                i += 2
                continue
            if c == 0x22:
                in_dq = False
        elif in_sq:
            if c == 0x27:
                if i + 1 < end and data[i + 1] == 0x27:
                    i += 2
                    continue
                in_sq = False
        else:
            if c == 0x22:
                in_dq = True
            elif c == 0x27:
                in_sq = True
            elif c == 0x23 and (i == start or data[i - 1] == 0x20 or data[i - 1] == 0x09):
                cut = i
                break
        i += 1
    while cut > start and (data[cut - 1] == 0x20 or data[cut - 1] == 0x09):
        cut -= 1
    return cut


def _find_mapping_colon(data: Span[UInt8, _], start: Int, end: Int) -> Int:
    """Find unquoted `:` followed by space, tab, or EOL; returns -1 if none."""
    var in_sq = False
    var in_dq = False
    var depth = 0
    var i = start
    while i < end:
        var c = data[i]
        if in_dq:
            if c == 0x5C:
                i += 2
                continue
            if c == 0x22:
                in_dq = False
        elif in_sq:
            if c == 0x27:
                if i + 1 < end and data[i + 1] == 0x27:
                    i += 2
                    continue
                in_sq = False
        else:
            if c == 0x22:
                in_dq = True
            elif c == 0x27:
                in_sq = True
            elif c == 0x5B or c == 0x7B:
                depth += 1
            elif (c == 0x5D or c == 0x7D) and depth > 0:
                depth -= 1
            elif c == 0x3A and depth == 0:
                if i + 1 == end or data[i + 1] == 0x20 or data[i + 1] == 0x09:
                    return i
        i += 1
    return -1


def _trim_bounds(data: Span[UInt8, _], var start: Int, var end: Int) -> Tuple[Int, Int]:
    while start < end and (data[start] == 0x20 or data[start] == 0x09):
        start += 1
    while end > start and (data[end - 1] == 0x20 or data[end - 1] == 0x09):
        end -= 1
    return (start, end)


struct _YamlParser[o: ImmOrigin](Movable):
    var data: Span[UInt8, Self.o]
    var lines: List[_YamlLine]
    var raw_lines: List[Tuple[Int, Int]]
    var nodes: List[_YamlNode]
    var anchor_names: List[String]
    var anchor_nodes: List[Int]

    def __init__(out self, data: Span[UInt8, Self.o]):
        self.data = data
        self.lines = List[_YamlLine](capacity=32)
        self.raw_lines = List[Tuple[Int, Int]](capacity=32)
        self.nodes = List[_YamlNode](capacity=32)
        self.anchor_names = List[String]()
        self.anchor_nodes = List[Int]()
        self._tokenize_lines()

    def _set_anchor(mut self, var name: String, node_idx: Int):
        for i in range(len(self.anchor_names)):
            if self.anchor_names[i] == name:
                self.anchor_nodes[i] = node_idx
                return
        self.anchor_names.append(name^)
        self.anchor_nodes.append(node_idx)

    def _get_anchor(self, name: String) raises -> Int:
        for i in range(len(self.anchor_names)):
            if self.anchor_names[i] == name:
                return self.anchor_nodes[i]
        raise Error("YAML: undefined alias '*" + name + "'")

    def _new_node(mut self, var node: _YamlNode) -> Int:
        var idx = len(self.nodes)
        self.nodes.append(node^)
        return idx

    def _tokenize_lines(mut self):
        var n = len(self.data)
        var pos = 0
        while pos < n:
            var line_start = pos
            while pos < n and self.data[pos] != 0x0A:
                pos += 1
            var line_end = pos
            if pos < n:
                pos += 1
            if line_end > line_start and self.data[line_end - 1] == 0x0D:
                line_end -= 1
            self.raw_lines.append((line_start, line_end))

            var p = line_start
            while p < line_end and (self.data[p] == 0x20 or self.data[p] == 0x09):
                p += 1
            if p >= line_end or self.data[p] == 0x23:
                continue
            var end = _strip_comment(self.data, p, line_end)
            if end <= p:
                continue
            var span = StringSpan(unsafe_from_utf8=self.data[p:end])
            if span == "---" or span == "...":
                continue
            self.lines.append(_YamlLine(p - line_start, p, end))

    def _unquote_key(self, start: Int, end: Int) raises -> String:
        var b = _trim_bounds(self.data, start, end)
        var s = b[0]
        var e = b[1]
        if e - s >= 2 and self.data[s] == 0x22 and self.data[e - 1] == 0x22:
            var unesc = unescape_json_span(self.data, s + 1, e - 1)
            return String(unsafe_from_utf8=unesc)
        if e - s >= 2 and self.data[s] == 0x27 and self.data[e - 1] == 0x27:
            return _unescape_single_quoted(self.data, s + 1, e - 1)
        return String(unsafe_from_utf8=self.data[s:e])

    def _parse_scalar(mut self, start: Int, end: Int) raises -> Int:
        var b = _trim_bounds(self.data, start, end)
        var s = b[0]
        var e = b[1]
        if s >= e:
            return self._new_node(_YamlNode(_YK_NULL))

        var first = self.data[s]
        # Anchor (&name value)
        if first == 0x26:  # '&'
            var ae = s + 1
            while ae < e and self.data[ae] != 0x20 and self.data[ae] != 0x09:
                ae += 1
            var aname = String(unsafe_from_utf8=self.data[s + 1 : ae])
            var rest = _trim_bounds(self.data, ae, e)
            var idx = self._parse_scalar(rest[0], rest[1])
            self._set_anchor(aname^, idx)
            return idx

        # Alias (*name)
        if first == 0x2A:  # '*'
            var aname = String(unsafe_from_utf8=self.data[s + 1 : e])
            return self._get_anchor(aname)

        if first == 0x22 and e - s >= 2 and self.data[e - 1] == 0x22:
            var has_esc = False
            for i in range(s + 1, e - 1):
                if self.data[i] == 0x5C:
                    has_esc = True
                    break
            var node = _YamlNode(_YK_STR)
            if has_esc:
                node.str_owned_flag = True
                var unesc = unescape_json_span(self.data, s + 1, e - 1)
                node.str_owned = String(unsafe_from_utf8=unesc)
            else:
                node.str_start = s + 1
                node.str_end = e - 1
            return self._new_node(node^)

        if first == 0x27 and e - s >= 2 and self.data[e - 1] == 0x27:
            var has_sq = False
            for i in range(s + 1, e - 1):
                if self.data[i] == 0x27:
                    has_sq = True
                    break
            var node = _YamlNode(_YK_STR)
            if has_sq:
                node.str_owned_flag = True
                node.str_owned = _unescape_single_quoted(self.data, s + 1, e - 1)
            else:
                node.str_start = s + 1
                node.str_end = e - 1
            return self._new_node(node^)

        if first == 0x5B:  # flow sequence [...]
            return self._parse_flow_seq(s, e)
        if first == 0x7B:  # flow mapping {...}
            return self._parse_flow_map(s, e)

        var raw = self.data[s:e]
        var tok = StringSpan(unsafe_from_utf8=raw)
        if tok == "null" or tok == "Null" or tok == "NULL" or tok == "~":
            return self._new_node(_YamlNode(_YK_NULL))
        if tok == "true" or tok == "True" or tok == "TRUE":
            var node = _YamlNode(_YK_BOOL)
            node.bool_val = True
            return self._new_node(node^)
        if tok == "false" or tok == "False" or tok == "FALSE":
            var node = _YamlNode(_YK_BOOL)
            node.bool_val = False
            return self._new_node(node^)
        if tok == ".inf" or tok == "+.inf" or tok == ".Inf" or tok == ".INF":
            var node = _YamlNode(_YK_FLOAT)
            node.float_val = bitcast[DType.float64](UInt64(0x7FF0000000000000))
            return self._new_node(node^)
        if tok == "-.inf" or tok == "-.Inf" or tok == "-.INF":
            var node = _YamlNode(_YK_FLOAT)
            node.float_val = bitcast[DType.float64](UInt64(0xFFF0000000000000))
            return self._new_node(node^)
        if tok == ".nan" or tok == ".NaN" or tok == ".NAN":
            var node = _YamlNode(_YK_FLOAT)
            node.float_val = bitcast[DType.float64](UInt64(0x7FF8000000000000))
            return self._new_node(node^)

        # Try integer / float
        var num_idx = self._try_parse_number(s, e)
        if num_idx >= 0:
            return num_idx

        var node = _YamlNode(_YK_STR)
        node.str_start = s
        node.str_end = e
        return self._new_node(node^)

    def _try_parse_number(mut self, s: Int, e: Int) -> Int:
        var m = e - s
        if m == 0:
            return -1
        var first = self.data[s]
        var idx = s
        var neg = False
        if first == 0x2D:
            neg = True
            idx += 1
        elif first == 0x2B:
            idx += 1
        if idx >= e:
            return -1
        var c0 = self.data[idx]
        if c0 < 0x30 or c0 > 0x39:
            return -1

        # Hex 0x... and Octal 0o...
        if not neg and idx + 2 < e and c0 == 0x30 and self.data[idx + 1] == 0x78:
            var acc: UInt64 = 0
            for i in range(idx + 2, e):
                var b = self.data[i]
                var d = -1
                if b >= 0x30 and b <= 0x39:
                    d = Int(b - 0x30)
                elif b >= 0x61 and b <= 0x66:
                    d = Int(b - 0x61) + 10
                elif b >= 0x41 and b <= 0x46:
                    d = Int(b - 0x41) + 10
                if d < 0:
                    return -1
                acc = acc * 16 + UInt64(d)
            var node = _YamlNode(_YK_UINT)
            node.uint_val = acc
            return self._new_node(node^)

        if not neg and idx + 2 < e and c0 == 0x30 and self.data[idx + 1] == 0x6F:
            var acc: UInt64 = 0
            for i in range(idx + 2, e):
                var b = self.data[i]
                if b < 0x30 or b > 0x37:
                    return -1
                acc = acc * 8 + UInt64(b - 0x30)
            var node = _YamlNode(_YK_UINT)
            node.uint_val = acc
            return self._new_node(node^)

        var has_dot = False
        var has_exp = False
        var exp_digits = 0
        var overflow = False
        var p = idx
        var mag: UInt64 = 0
        var digits = 0
        while p < e:
            var b = self.data[p]
            if b >= 0x30 and b <= 0x39:
                if has_exp:
                    exp_digits += 1
                if not has_dot and not has_exp and not overflow:
                    var d = UInt64(b - 0x30)
                    if digits >= 19 and mag > (UInt64.max - d) // 10:
                        overflow = True
                    else:
                        mag = mag * 10 + d
                        digits += 1
                else:
                    digits += 1
                p += 1
            elif b == 0x2E:
                if has_dot or has_exp:
                    return -1
                has_dot = True
                p += 1
            elif b == 0x65 or b == 0x45:
                if has_exp or digits == 0:
                    return -1
                has_exp = True
                p += 1
                if p < e and (self.data[p] == 0x2D or self.data[p] == 0x2B):
                    p += 1
            else:
                return -1

        if digits == 0 or (has_exp and exp_digits == 0):
            return -1

        if has_dot or has_exp or overflow:
            var node = _YamlNode(_YK_FLOAT)
            node.float_val = _strtod_span(self.data, s, e)
            return self._new_node(node^)

        if neg:
            try:
                var node = _YamlNode(_YK_INT)
                node.int_val = _narrow_int[DType.int64](mag, True)
                return self._new_node(node^)
            except:
                return -1
        if mag <= UInt64(Int64.max):
            var node = _YamlNode(_YK_INT)
            node.int_val = Int64(mag)
            return self._new_node(node^)
        var node = _YamlNode(_YK_UINT)
        node.uint_val = mag
        return self._new_node(node^)

    def _split_flow_items(
        self, start: Int, end: Int
    ) -> List[Tuple[Int, Int]]:
        var items = List[Tuple[Int, Int]]()
        var in_sq = False
        var in_dq = False
        var depth = 0
        var seg = start
        var i = start
        while i < end:
            var c = self.data[i]
            if in_dq:
                if c == 0x5C:
                    i += 2
                    continue
                if c == 0x22:
                    in_dq = False
            elif in_sq:
                if c == 0x27:
                    if i + 1 < end and self.data[i + 1] == 0x27:
                        i += 2
                        continue
                    in_sq = False
            else:
                if c == 0x22:
                    in_dq = True
                elif c == 0x27:
                    in_sq = True
                elif c == 0x5B or c == 0x7B:
                    depth += 1
                elif (c == 0x5D or c == 0x7D) and depth > 0:
                    depth -= 1
                elif c == 0x2C and depth == 0:
                    items.append((seg, i))
                    seg = i + 1
            i += 1
        var tail = _trim_bounds(self.data, seg, end)
        if tail[0] < tail[1]:
            items.append(tail)
        return items^

    def _parse_flow_seq(mut self, s: Int, e: Int) raises -> Int:
        if self.data[e - 1] != 0x5D:
            raise Error("YAML: unterminated flow sequence")
        var seq_idx = self._new_node(_YamlNode(_YK_SEQ))
        var parts = self._split_flow_items(s + 1, e - 1)
        for i in range(len(parts)):
            var child = self._parse_scalar(parts[i][0], parts[i][1])
            self.nodes[seq_idx].children.append(child)
        return seq_idx

    def _put_map_entry(
        mut self, map_idx: Int, var key: String, val_idx: Int, overwrite: Bool
    ):
        for i in range(len(self.nodes[map_idx].keys)):
            if self.nodes[map_idx].keys[i] == key:
                if overwrite:
                    self.nodes[map_idx].children[i] = val_idx
                return
        self.nodes[map_idx].keys.append(key^)
        self.nodes[map_idx].children.append(val_idx)

    def _apply_merge_key(mut self, map_idx: Int, val_idx: Int) raises:
        var kind = self.nodes[val_idx].kind
        if kind == _YK_MAP:
            var n = len(self.nodes[val_idx].keys)
            for i in range(n):
                var mk = self.nodes[val_idx].keys[i]
                var mv = self.nodes[val_idx].children[i]
                self._put_map_entry(map_idx, mk^, mv, overwrite=False)
        elif kind == _YK_SEQ:
            var n = len(self.nodes[val_idx].children)
            for i in range(n):
                var src = self.nodes[val_idx].children[i]
                if self.nodes[src].kind != _YK_MAP:
                    raise Error("YAML: merge key sequence element must be a mapping")
                var m = len(self.nodes[src].keys)
                for j in range(m):
                    var mk = self.nodes[src].keys[j]
                    var mv = self.nodes[src].children[j]
                    self._put_map_entry(map_idx, mk^, mv, overwrite=False)
        else:
            raise Error("YAML: merge key '<<' expects a mapping or sequence of mappings")

    def _parse_flow_map(mut self, s: Int, e: Int) raises -> Int:
        if self.data[e - 1] != 0x7D:
            raise Error("YAML: unterminated flow mapping")
        var map_idx = self._new_node(_YamlNode(_YK_MAP))
        var parts = self._split_flow_items(s + 1, e - 1)
        for i in range(len(parts)):
            var p0 = parts[i][0]
            var p1 = parts[i][1]
            var colon = _find_mapping_colon(self.data, p0, p1)
            if colon < 0:
                raise Error("YAML: expected ':' in flow mapping")
            var key = self._unquote_key(p0, colon)
            var child = self._parse_scalar(colon + 1, p1)
            if key == "<<":
                self._apply_merge_key(map_idx, child)
            else:
                self._put_map_entry(map_idx, key^, child, overwrite=True)
        return map_idx

    def _parse_block_scalar(
        mut self, mut li: Int, parent_indent: Int, folded: Bool, strip_nl: Bool
    ) -> Int:
        var out = String()
        var block_indent = -1
        var first = True
        while li < len(self.lines):
            var ln = self.lines[li].copy()
            if ln.indent <= parent_indent:
                break
            if block_indent < 0:
                block_indent = ln.indent
            if not first:
                out += " " if folded else "\n"
            first = False
            var extra = ln.indent - block_indent
            if extra > 0 and not folded:
                for _ in range(extra):
                    out += " "
            out += String(unsafe_from_utf8=self.data[ln.start : ln.end])
            li += 1
        if not strip_nl and not first:
            out += "\n"
        var node = _YamlNode(_YK_STR)
        node.str_owned_flag = True
        node.str_owned = out^
        return self._new_node(node^)

    def parse_block(mut self, mut li: Int, min_indent: Int) raises -> Int:
        if li >= len(self.lines):
            return self._new_node(_YamlNode(_YK_MAP))
        var first_ln = self.lines[li].copy()
        var base_indent = first_ln.indent
        if base_indent < min_indent:
            return self._new_node(_YamlNode(_YK_NULL))

        # Block sequence?
        var is_seq = self.data[first_ln.start] == 0x2D and (
            first_ln.start + 1 == first_ln.end
            or self.data[first_ln.start + 1] == 0x20
            or self.data[first_ln.start + 1] == 0x09
        )
        if is_seq:
            return self._parse_block_seq(li, base_indent)

        # Block mapping?
        var colon = _find_mapping_colon(self.data, first_ln.start, first_ln.end)
        if colon >= 0:
            return self._parse_block_map(li, base_indent)

        li += 1
        return self._parse_scalar(first_ln.start, first_ln.end)

    def _parse_block_seq(mut self, mut li: Int, base_indent: Int) raises -> Int:
        var seq_idx = self._new_node(_YamlNode(_YK_SEQ))
        while li < len(self.lines):
            var ln = self.lines[li].copy()
            if ln.indent < base_indent:
                break
            if ln.indent != base_indent:
                break
            if not (
                self.data[ln.start] == 0x2D
                and (
                    ln.start + 1 == ln.end
                    or self.data[ln.start + 1] == 0x20
                    or self.data[ln.start + 1] == 0x09
                )
            ):
                break

            var after = _trim_bounds(self.data, ln.start + 1, ln.end)
            li += 1
            if after[0] >= after[1]:
                # Nested block on following lines
                if li < len(self.lines) and self.lines[li].indent > base_indent:
                    var child = self.parse_block(li, base_indent + 1)
                    self.nodes[seq_idx].children.append(child)
                else:
                    var null_idx = self._new_node(_YamlNode(_YK_NULL))
                    self.nodes[seq_idx].children.append(null_idx)
            else:
                var colon = _find_mapping_colon(self.data, after[0], after[1])
                if colon >= 0:
                    # Inline mapping item `- key: val` possibly continued on indented lines
                    var map_idx = self._new_node(_YamlNode(_YK_MAP))
                    var item_indent = after[0] - (ln.start - ln.indent)
                    var k = self._unquote_key(after[0], colon)
                    var val_b = _trim_bounds(self.data, colon + 1, after[1])
                    var v_idx: Int
                    if val_b[0] >= val_b[1]:
                        if (
                            li < len(self.lines)
                            and self.lines[li].indent > item_indent
                        ):
                            v_idx = self.parse_block(li, item_indent + 1)
                        else:
                            v_idx = self._new_node(_YamlNode(_YK_NULL))
                    else:
                        v_idx = self._parse_scalar(val_b[0], val_b[1])
                    self.nodes[map_idx].keys.append(k^)
                    self.nodes[map_idx].children.append(v_idx)
                    # Consume subsequent sibling keys at item_indent
                    while li < len(self.lines):
                        var next_ln = self.lines[li].copy()
                        if next_ln.indent < item_indent:
                            break
                        if next_ln.indent != item_indent:
                            break
                        var nc = _find_mapping_colon(
                            self.data, next_ln.start, next_ln.end
                        )
                        if nc < 0:
                            break
                        var nk = self._unquote_key(next_ln.start, nc)
                        var nvb = _trim_bounds(self.data, nc + 1, next_ln.end)
                        li += 1
                        var nv_idx = self._parse_map_value(
                            li, item_indent, nvb[0], nvb[1]
                        )
                        self.nodes[map_idx].keys.append(nk^)
                        self.nodes[map_idx].children.append(nv_idx)
                    self.nodes[seq_idx].children.append(map_idx)
                else:
                    var child = self._parse_scalar(after[0], after[1])
                    self.nodes[seq_idx].children.append(child)
        return seq_idx

    def _parse_map_value(
        mut self, mut li: Int, key_indent: Int, vs: Int, ve: Int
    ) raises -> Int:
        if vs < ve:
            # Handle block anchor on its own line (`defaults: &base`)
            if self.data[vs] == 0x26:  # '&'
                var ae = vs + 1
                while ae < ve and self.data[ae] != 0x20 and self.data[ae] != 0x09:
                    ae += 1
                var aname = String(unsafe_from_utf8=self.data[vs + 1 : ae])
                var rest = _trim_bounds(self.data, ae, ve)
                var idx = self._parse_map_value(li, key_indent, rest[0], rest[1])
                self._set_anchor(aname^, idx)
                return idx
            var tok = StringSpan(unsafe_from_utf8=self.data[vs:ve])
            if tok == "|" or tok == "|-" or tok == "|+":
                return self._parse_block_scalar(
                    li, key_indent, False, tok == "|-"
                )
            if tok == ">" or tok == ">-" or tok == ">+":
                return self._parse_block_scalar(
                    li, key_indent, True, tok == ">-"
                )
            return self._parse_scalar(vs, ve)

        if li < len(self.lines):
            var nxt = self.lines[li].copy()
            # YAML allows sequence dashes at the same indent as the parent key
            var nxt_is_seq = self.data[nxt.start] == 0x2D and (
                nxt.start + 1 == nxt.end
                or self.data[nxt.start + 1] == 0x20
                or self.data[nxt.start + 1] == 0x09
            )
            if nxt.indent > key_indent or (
                nxt.indent == key_indent and nxt_is_seq
            ):
                return self.parse_block(li, nxt.indent)
        return self._new_node(_YamlNode(_YK_NULL))

    def _parse_block_map(mut self, mut li: Int, base_indent: Int) raises -> Int:
        var map_idx = self._new_node(_YamlNode(_YK_MAP))
        var has_merge = False
        while li < len(self.lines):
            var ln = self.lines[li].copy()
            if ln.indent < base_indent:
                break
            if ln.indent != base_indent:
                break
            var colon = _find_mapping_colon(self.data, ln.start, ln.end)
            if colon < 0:
                break
            var key = self._unquote_key(ln.start, colon)
            var vb = _trim_bounds(self.data, colon + 1, ln.end)
            li += 1
            var val_idx = self._parse_map_value(li, base_indent, vb[0], vb[1])
            if key == "<<":
                has_merge = True
                self._apply_merge_key(map_idx, val_idx)
            elif has_merge:
                self._put_map_entry(map_idx, key^, val_idx, overwrite=True)
            else:
                self.nodes[map_idx].keys.append(key^)
                self.nodes[map_idx].children.append(val_idx)
        return map_idx

    def into_nodes(deinit self) -> List[_YamlNode]:
        return self.nodes^


def _unescape_single_quoted(
    data: Span[UInt8, _], start: Int, end: Int
) -> String:
    var out = List[UInt8](capacity=end - start)
    var i = start
    while i < end:
        var c = data[i]
        if c == 0x27 and i + 1 < end and data[i + 1] == 0x27:
            out.append(0x27)
            i += 2
        else:
            out.append(c)
            i += 1
    return String(unsafe_from_utf8=out)


# ===========================================================================
# YamlDecoder (implements format-agnostic `Decoder` over the flat arena)
# ===========================================================================


@fieldwise_init
struct _YamlFrame(Copyable, Movable):
    var node_idx: Int
    var cursor: Int


struct YamlDecoder[o: ImmOrigin](Decoder, Movable):
    """Streaming `Decoder` reading directly out of a parsed YAML arena."""

    var data: Span[UInt8, Self.o]
    var nodes: List[_YamlNode]
    var cur: Int
    var stack: List[_YamlFrame]

    def __init__(
        out self,
        data: Span[UInt8, Self.o],
        var nodes: List[_YamlNode],
        root: Int,
    ):
        self.data = data
        self.nodes = nodes^
        self.cur = root
        self.stack = List[_YamlFrame](capacity=8)

    @always_inline
    def decode_try_null(mut self) raises -> Bool:
        return self.nodes[self.cur].kind == _YK_NULL

    def decode_bool(mut self) raises -> Bool:
        if self.nodes[self.cur].kind == _YK_BOOL:
            return self.nodes[self.cur].bool_val
        # YAML 1.1 compatibility when target field is explicitly Bool (while keeping String fields YAML 1.2 Core Schema)
        if self.nodes[self.cur].kind == _YK_STR and not self.nodes[self.cur].str_owned_flag:
            var tok = StringSpan(
                unsafe_from_utf8=self.data[
                    self.nodes[self.cur].str_start : self.nodes[self.cur].str_end
                ]
            )
            if (
                tok == "yes"
                or tok == "Yes"
                or tok == "YES"
                or tok == "on"
                or tok == "On"
                or tok == "ON"
            ):
                return True
            if (
                tok == "no"
                or tok == "No"
                or tok == "NO"
                or tok == "off"
                or tok == "Off"
                or tok == "OFF"
            ):
                return False
        raise Error("YAML: expected bool")

    def decode_int[dtype: DType](mut self) raises -> Scalar[dtype]:
        var k = self.nodes[self.cur].kind
        if k == _YK_INT:
            var v = self.nodes[self.cur].int_val
            if v < 0:
                var mag = UInt64(0) - bitcast[DType.uint64](v)
                return _narrow_int[dtype](mag, True)
            return _narrow_int[dtype](UInt64(v), False)
        if k == _YK_UINT:
            return _narrow_int[dtype](self.nodes[self.cur].uint_val, False)
        raise Error("YAML: expected integer")

    def decode_float[dtype: DType](mut self) raises -> Scalar[dtype]:
        var k = self.nodes[self.cur].kind
        if k == _YK_FLOAT:
            return Scalar[dtype](self.nodes[self.cur].float_val)
        if k == _YK_INT:
            return Scalar[dtype](Float64(self.nodes[self.cur].int_val))
        if k == _YK_UINT:
            return Scalar[dtype](Float64(self.nodes[self.cur].uint_val))
        raise Error("YAML: expected number")

    def decode_str(mut self) raises -> String:
        var k = self.nodes[self.cur].kind
        if k != _YK_STR:
            raise Error("YAML: expected string")
        if self.nodes[self.cur].str_owned_flag:
            return self.nodes[self.cur].str_owned
        return String(
            unsafe_from_utf8=self.data[
                self.nodes[self.cur].str_start : self.nodes[self.cur].str_end
            ]
        )

    def decode_borrowed_str[bo: ImmOrigin](mut self) raises -> BorrowedStr[bo]:
        if self.nodes[self.cur].kind != _YK_STR:
            raise Error("YAML: expected string")
        if not self.nodes[self.cur].str_owned_flag:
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
        if self.nodes[self.cur].kind != _YK_SEQ:
            raise Error("YAML: expected sequence")
        var n = len(self.nodes[self.cur].children)
        self.stack.append(_YamlFrame(self.cur, 0))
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
        if self.nodes[self.cur].kind != _YK_MAP:
            raise Error("YAML: expected mapping")
        var n = len(self.nodes[self.cur].keys)
        self.stack.append(_YamlFrame(self.cur, 0))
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
# Public YAML deserialization API
# ===========================================================================


def from_yaml_borrowed[
    T: MorphBase,
    o: ImmOrigin,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](data: Span[UInt8, o]) raises -> T:
    """Deserialize YAML bytes into `T` with zero-copy `BorrowedStr[o]` support."""
    var parser = _YamlParser(data)
    var li = 0
    var root = parser.parse_block(li, 0)
    var dec = YamlDecoder(data, parser^.into_nodes(), root)
    return decode_value[
        T,
        YamlDecoder[o],
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
        no_optionals=False,
    ](dec)


def from_yaml_bytes[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](data: Span[UInt8, _]) raises -> T:
    """Deserialize UTF-8 YAML bytes into `T`."""
    return from_yaml_borrowed[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](data)


def from_yaml[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](yaml_str: String) raises -> T:
    """Deserialize a YAML 1.2 string into struct `T`."""
    return from_yaml_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](yaml_str.as_bytes())


def try_from_yaml[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](yaml_str: String) -> Optional[T]:
    """Non-raising variant of `from_yaml`; returns `None` on any error."""
    try:
        return from_yaml[
            T,
            rename=rename,
            skip_private=skip_private,
            default_if_missing=default_if_missing,
            strict=strict,
        ](yaml_str)
    except:
        return None


def from_yaml_file[
    T: MorphBase,
    rename: StaticString = "none",
    skip_private: Bool = False,
    default_if_missing: Bool = True,
    strict: Bool = False,
](path: String) raises -> T:
    """Read and deserialize a YAML file at `path` into `T`."""
    var bytes = read_file_bytes(path)
    return from_yaml_bytes[
        T,
        rename=rename,
        skip_private=skip_private,
        default_if_missing=default_if_missing,
        strict=strict,
    ](bytes)
