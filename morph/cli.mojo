"""Direct reflection-driven CLI argument parser for Mojo structs.

Parses command-line flags directly into struct fields at compile-time
reflection speed with zero intermediate JSON roundtrip.

Supported syntax:
- Long flags in kebab-case or snake_case: ``--my-flag val``, ``--my-flag=val``
- Short single-letter flags: ``-v``, ``-p 8080``, ``-p=8080``
- Combined short boolean flags: ``-vf`` (equivalent to ``-v -f``)
- Boolean negation: ``--no-verbose`` sets ``verbose = False``
- Arbitrary-depth nested struct flags: ``--server.port 9090``, ``--db.pool.max-size=16``
- Repeated or comma-separated list flags: ``--tags a,b`` or ``--tags a --tags b``
- Positional arguments + ``--`` end-of-flags separator
- Auto-formatted ``usage[T]()`` help output
- ``apply_args[T](mut target, args)`` for layering CLI flags over config files

Usage::

    from morph.cli import parse_args, usage

    @fieldwise_init
    struct Options(Defaultable, Movable):
        var host: String
        var port: UInt16
        var verbose: Bool
        def __init__(out self):
            self.host = "localhost"
            self.port = 8080
            self.verbose = False

    var opts = parse_args[Options](["--host=0.0.0.0", "-p", "9090", "-v"])
"""

from std.collections import List, Optional
from std.memory import MaybeUninit
from std.builtin.rebind import downcast, rebind

from morph._internal.reader import ByteReader
from morph._internal.writer import ByteWriter
from morph.reflect import (
    Morphable,
    MorphBase,
    is_private_name,
    is_struct_type,
    is_bool_type,
    is_list_type,
)
from morph.rename import comptime_rename
from morph.serde import MorphSerialize, Serializable, _MorphEmit


# ===========================================================================
# Direct Value Assignment Helpers (Retroactive via _CliFieldParse)
# ===========================================================================


trait _CliFieldParse:
    @staticmethod
    def _cli_is_bool() -> Bool:
        ...

    @staticmethod
    def _cli_is_list() -> Bool:
        ...

    @staticmethod
    def _cli_type_hint() -> StaticString:
        ...

    def _cli_set_bool(mut self, val: Bool) raises:
        ...

    def _cli_apply_str(mut self, raw: String, append_mode: Bool) raises:
        ...


@always_inline
def _parse_cli_bool(raw: String) raises -> Bool:
    var b = raw.as_bytes()
    var n = len(b)
    if n == 1:
        if (
            b[0] == 0x31
            or b[0] == 0x74
            or b[0] == 0x54
            or b[0] == 0x79
            or b[0] == 0x59
        ):
            return True
        if (
            b[0] == 0x30
            or b[0] == 0x66
            or b[0] == 0x46
            or b[0] == 0x6E
            or b[0] == 0x4E
        ):
            return False
    elif n == 4 and (raw == "true" or raw == "True" or raw == "TRUE"):
        return True
    elif n == 5 and (raw == "false" or raw == "False" or raw == "FALSE"):
        return False
    elif n == 3 and (raw == "yes" or raw == "Yes" or raw == "YES"):
        return True
    elif n == 2 and (
        raw == "no"
        or raw == "No"
        or raw == "NO"
        or raw == "on"
        or raw == "ON"
    ):
        return raw == "on" or raw == "ON"
    elif n == 3 and (raw == "off" or raw == "Off" or raw == "OFF"):
        return False
    raise Error("morph.cli: invalid boolean value '" + raw + "'")


def _parse_cli_int[dtype: DType](raw: String) raises -> Scalar[dtype]:
    var r = ByteReader(raw.as_bytes())
    var v = r.read_json_int[dtype]()
    if r.pos != len(r.data):
        raise Error("morph.cli: invalid integer value '" + raw + "'")
    return v


def _parse_cli_float[dtype: DType](raw: String) raises -> Scalar[dtype]:
    var r = ByteReader(raw.as_bytes())
    var v = r.read_json_float[dtype]()
    if r.pos != len(r.data):
        raise Error("morph.cli: invalid float value '" + raw + "'")
    return v


__extension SIMD(_CliFieldParse):
    @staticmethod
    def _cli_is_bool() -> Bool:
        return Self.length == 1 and Self.dtype == DType.bool

    @staticmethod
    def _cli_is_list() -> Bool:
        return False

    @staticmethod
    def _cli_type_hint() -> StaticString:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                return "(flag)"
            elif (
                Self.dtype == DType.float64
                or Self.dtype == DType.float32
                or Self.dtype == DType.float16
            ):
                return "<float>"
            elif Self.dtype.is_unsigned():
                return "<uint>"
            else:
                return "<int>"
        else:
            return "<v1,v2,...>"

    def _cli_set_bool(mut self, val: Bool) raises:
        comptime if Self.length == 1 and Self.dtype == DType.bool:
            self = rebind[Self](val)
        else:
            raise Error("morph.cli: field is not a boolean flag")

    def _cli_apply_str(mut self, raw: String, append_mode: Bool) raises:
        comptime if Self.length == 1:
            comptime if Self.dtype == DType.bool:
                self = rebind[Self](_parse_cli_bool(raw))
            elif (
                Self.dtype == DType.int64
                or Self.dtype == DType.int32
                or Self.dtype == DType.int16
                or Self.dtype == DType.int8
                or Self.dtype == DType.int
            ):
                self = rebind[Self](_parse_cli_int[Self.dtype](raw))
            elif (
                Self.dtype == DType.uint64
                or Self.dtype == DType.uint32
                or Self.dtype == DType.uint16
                or Self.dtype == DType.uint8
                or Self.dtype == DType.uint
            ):
                self = rebind[Self](_parse_cli_int[Self.dtype](raw))
            elif Self.dtype == DType.float64 or Self.dtype == DType.float32:
                self = rebind[Self](_parse_cli_float[Self.dtype](raw))
            else:
                comptime assert False, "morph.cli: unsupported SIMD dtype"
        else:
            var parts = _split_comma(raw)
            if len(parts) != Int(Self.length):
                raise Error(
                    "morph.cli: expected "
                    + String(Int(Self.length))
                    + " comma-separated values"
                )
            comptime for i in range(Self.length):
                var lane = Scalar[Self.dtype]()
                lane._cli_apply_str(parts[i], False)
                self[i] = lane


__extension Bool(_CliFieldParse):
    @staticmethod
    def _cli_is_bool() -> Bool:
        return True

    @staticmethod
    def _cli_is_list() -> Bool:
        return False

    @staticmethod
    def _cli_type_hint() -> StaticString:
        return "(flag)"

    def _cli_set_bool(mut self, val: Bool) raises:
        self = val

    def _cli_apply_str(mut self, raw: String, append_mode: Bool) raises:
        self = _parse_cli_bool(raw)


__extension String(_CliFieldParse):
    @staticmethod
    def _cli_is_bool() -> Bool:
        return False

    @staticmethod
    def _cli_is_list() -> Bool:
        return False

    @staticmethod
    def _cli_type_hint() -> StaticString:
        return "<string>"

    def _cli_set_bool(mut self, val: Bool) raises:
        raise Error("morph.cli: field is not a boolean flag")

    def _cli_apply_str(mut self, raw: String, append_mode: Bool) raises:
        self = raw


__extension Optional(_CliFieldParse):
    @staticmethod
    def _cli_is_bool() -> Bool:
        return is_bool_type[Self.T]()

    @staticmethod
    def _cli_is_list() -> Bool:
        return is_list_type[Self.T]()

    @staticmethod
    def _cli_type_hint() -> StaticString:
        comptime if conforms_to(Self.T, _CliFieldParse):
            return downcast[Self.T, _CliFieldParse]._cli_type_hint()
        return "<value>"

    def _cli_set_bool(mut self, val: Bool) raises:
        comptime if is_bool_type[Self.T]():
            rebind[Optional[Bool]](self) = Optional[Bool](val)
        else:
            raise Error("morph.cli: Optional field is not Bool")

    def _cli_apply_str(mut self, raw: String, append_mode: Bool) raises:
        comptime assert conforms_to(
            Self.T, _CliFieldParse & Defaultable & MorphBase
        ), "morph.cli: Optional element type not supported"
        comptime Inner = downcast[
            Self.T, _CliFieldParse & Defaultable & MorphBase
        ]
        if raw == "none" or raw == "null":
            rebind[Optional[Inner]](self) = None
            return
        var inner = Inner()
        inner._cli_apply_str(raw, False)
        rebind[Optional[Inner]](self) = Optional[Inner](inner^)


__extension List(_CliFieldParse):
    @staticmethod
    def _cli_is_bool() -> Bool:
        return False

    @staticmethod
    def _cli_is_list() -> Bool:
        return True

    @staticmethod
    def _cli_type_hint() -> StaticString:
        return "<a,b,...>"

    def _cli_set_bool(mut self, val: Bool) raises:
        raise Error("morph.cli: list field cannot be set as a bare bool flag")

    def _cli_apply_str(mut self, raw: String, append_mode: Bool) raises:
        comptime assert conforms_to(
            Self.T, _CliFieldParse & Defaultable & MorphBase
        ), "morph.cli: List element type not supported"
        comptime Elem = downcast[
            Self.T, _CliFieldParse & Defaultable & MorphBase
        ]
        ref typed = rebind[List[Elem]](self)
        if not append_mode:
            typed.clear()
        var parts = _split_comma(raw)
        for i in range(len(parts)):
            var elem = Elem()
            elem._cli_apply_str(parts[i], False)
            typed.append(elem^)


# ===========================================================================
# Recursive Direct Reflection Flag Dispatcher
# ===========================================================================


@always_inline
def _is_nested_cli_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, _CliFieldParse)
        and not conforms_to(T, _MorphEmit)
        and not conforms_to(T, MorphSerialize)
        and not conforms_to(T, Serializable)
        and reflect[T].field_count() > 0
    )


def _split_first_dot(s: String) -> Tuple[String, String, Bool]:
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] == 0x2E:  # '.'
            var head = String(
                unsafe_from_utf8=Span(unsafe_ptr=bytes.unsafe_ptr(), length=i)
            )
            var tail = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=bytes.unsafe_ptr().unsafe_offset(i + 1),
                    length=len(bytes) - i - 1,
                )
            )
            return (head^, tail^, True)
    return (s, String(""), False)


def _split_equals(s: String) -> Tuple[String, String, Bool]:
    var bytes = s.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] == 0x3D:  # '='
            var k = String(
                unsafe_from_utf8=Span(unsafe_ptr=bytes.unsafe_ptr(), length=i)
            )
            var v = String(
                unsafe_from_utf8=Span(
                    unsafe_ptr=bytes.unsafe_ptr().unsafe_offset(i + 1),
                    length=len(bytes) - i - 1,
                )
            )
            return (k^, v^, True)
    return (s, String(""), False)


def _split_comma(s: String) -> List[String]:
    var out = List[String]()
    var bytes = s.as_bytes()
    var n = len(bytes)
    if n == 0:
        return out^
    var start = 0
    for i in range(n + 1):
        if i == n or bytes[i] == 0x2C:  # ','
            out.append(
                String(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=bytes.unsafe_ptr().unsafe_offset(start),
                        length=i - start,
                    )
                )
            )
            start = i + 1
    return out^


def _apply_long_flag[
    T: AnyType
](
    mut target: T,
    flag_path: String,
    has_inline_val: Bool,
    inline_val: String,
    args: List[String],
    mut arg_idx: Int,
    mut seen_lists: List[String],
    negated: Bool,
) raises -> Bool:
    """Recursively match `flag_path` (supporting `a.b.c`) directly against struct `T`."""
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    var parts = _split_first_dot(flag_path)
    ref seg = parts[0]
    ref rest = parts[1]
    var has_dot = parts[2]

    comptime for i in range(count):
        comptime fname = names[i]
        comptime kebab = comptime_rename[fname, "kebab-case"]
        comptime ft = types[i]

        if seg == String(kebab) or seg == String(fname):
            ref field = reflect[T].field_ref[i](target)
            comptime if _is_nested_cli_struct[ft]():
                if not has_dot:
                    raise Error(
                        "morph.cli: '"
                        + seg
                        + "' is a nested struct; use --"
                        + seg
                        + ".<field>"
                    )
                return _apply_long_flag[ft](
                    rebind[ft](field),
                    rest,
                    has_inline_val,
                    inline_val,
                    args,
                    arg_idx,
                    seen_lists,
                    negated,
                )
            else:
                if has_dot:
                    raise Error(
                        "morph.cli: field '"
                        + seg
                        + "' is not a nested struct"
                    )
                comptime if conforms_to(ft, _CliFieldParse):
                    ref parser = rebind[downcast[ft, _CliFieldParse]](field)
                    if parser._cli_is_bool():
                        if has_inline_val:
                            var b = _parse_cli_bool(inline_val)
                            parser._cli_set_bool(not b if negated else b)
                        else:
                            parser._cli_set_bool(not negated)
                        return True
                    if negated:
                        raise Error(
                            "morph.cli: --no-"
                            + flag_path
                            + " is only valid for boolean flags"
                        )
                    var raw_val: String
                    if has_inline_val:
                        raw_val = inline_val
                    else:
                        arg_idx += 1
                        if arg_idx >= len(args):
                            raise Error("Missing value for --" + flag_path)
                        raw_val = args[arg_idx]

                    var append_mode = False
                    if parser._cli_is_list():
                        var already_seen = False
                        for si in range(len(seen_lists)):
                            if seen_lists[si] == flag_path:
                                already_seen = True
                                break
                        if already_seen:
                            append_mode = True
                        else:
                            seen_lists.append(flag_path)
                    parser._cli_apply_str(raw_val, append_mode)
                    return True
                else:
                    raise Error(
                        "morph.cli: unsupported CLI field type for '"
                        + seg
                        + "'"
                    )

    return False


def _apply_short_flag[
    T: AnyType
](
    mut target: T,
    short_byte: UInt8,
    has_inline_val: Bool,
    inline_val: String,
    args: List[String],
    mut arg_idx: Int,
    mut seen_lists: List[String],
    only_bool: Bool,
) raises -> Bool:
    """Match a single-character short flag `-x` against top-level fields of `T`."""
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime ft = types[i]
        comptime if not is_private_name[fname]() and not _is_nested_cli_struct[
            ft
        ]():
            comptime first_byte = fname.as_bytes()[0]
            if short_byte == first_byte:
                comptime if conforms_to(ft, _CliFieldParse):
                    ref field = reflect[T].field_ref[i](target)
                    ref parser = rebind[downcast[ft, _CliFieldParse]](field)
                    if parser._cli_is_bool():
                        if has_inline_val:
                            parser._cli_set_bool(_parse_cli_bool(inline_val))
                        else:
                            parser._cli_set_bool(True)
                        return True
                    if only_bool:
                        raise Error(
                            "morph.cli: combined short flag -"
                            + chr(Int(short_byte))
                            + " must be boolean"
                        )
                    var raw_val: String
                    if has_inline_val:
                        raw_val = inline_val
                    else:
                        arg_idx += 1
                        if arg_idx >= len(args):
                            raise Error(
                                "Missing value for -" + chr(Int(short_byte))
                            )
                        raw_val = args[arg_idx]
                    var key = String(fname)
                    var append_mode = False
                    if parser._cli_is_list():
                        var already = False
                        for si in range(len(seen_lists)):
                            if seen_lists[si] == key:
                                already = True
                                break
                        if already:
                            append_mode = True
                        else:
                            seen_lists.append(key)
                    parser._cli_apply_str(raw_val, append_mode)
                    return True
    return False


def _assign_positional[
    T: AnyType
](mut target: T, pos_idx: Int, value: String) raises -> Bool:
    """Assign positional argument `pos_idx` to the Nth `String` field of `T`."""
    comptime count = reflect[T].field_count()
    comptime types = reflect[T].field_types()
    var seen = 0
    comptime for i in range(count):
        comptime ft = types[i]
        comptime if ft == String:
            if seen == pos_idx:
                ref field = reflect[T].field_ref[i](target)
                rebind[String](field) = value
                return True
            seen += 1
    return False


# ===========================================================================
# Public Parsing API
# ===========================================================================


def apply_args[
    T: AnyType, allow_positional: Bool = False
](mut target: T, args: List[String]) raises:
    """Apply CLI argument overrides directly onto an existing struct instance.

    Useful for layered configuration (e.g. defaults -> config file -> env -> CLI).
    """
    var seen_lists = List[String]()
    var positional_idx = 0
    var only_positionals = False
    var i = 0

    while i < len(args):
        ref arg = args[i]

        if not only_positionals and arg == "--":
            only_positionals = True
            i += 1
            continue

        if only_positionals or not arg.startswith("-") or arg == "-":
            comptime if allow_positional:
                if not _assign_positional(target, positional_idx, arg):
                    raise Error("Too many positional arguments: " + arg)
                positional_idx += 1
                i += 1
                continue
            else:
                raise Error("Expected --flag or -x, got: " + arg)

        if arg.startswith("--"):
            var body = String(arg.removeprefix("--"))
            var kv = _split_equals(body)
            var flag_name = kv[0]
            var inline_val = kv[1]
            var has_inline = kv[2]

            var matched = _apply_long_flag(
                target,
                flag_name,
                has_inline,
                inline_val,
                args,
                i,
                seen_lists,
                False,
            )
            if not matched and flag_name.startswith("no-"):
                var positive_name = String(flag_name.removeprefix("no-"))
                matched = _apply_long_flag(
                    target,
                    positive_name,
                    has_inline,
                    inline_val,
                    args,
                    i,
                    seen_lists,
                    True,
                )
            if not matched:
                raise Error("Unknown flag: --" + flag_name)
            i += 1
            continue

        # Short flag(s): `-x`, `-x=val`, `-x val`, or combined bool `-vf`
        var short_body = String(arg.removeprefix("-"))
        var skv = _split_equals(short_body)
        var sflags = skv[0]
        var sval = skv[1]
        var has_sval = skv[2]
        var sbytes = sflags.as_bytes()

        if len(sbytes) == 1:
            if not _apply_short_flag(
                target, sbytes[0], has_sval, sval, args, i, seen_lists, False
            ):
                raise Error("Unknown flag: -" + sflags)
        else:
            if has_sval:
                raise Error("Cannot use '=' with combined short flags: " + arg)
            for bi in range(len(sbytes)):
                var ch = sbytes[bi]
                if not _apply_short_flag(
                    target, ch, False, String(""), args, i, seen_lists, True
                ):
                    raise Error("Unknown flag: -" + chr(Int(ch)))
        i += 1


def parse_args[T: Morphable](args: List[String]) raises -> T:
    """Parse CLI arguments into a new ``T`` (supports ``--flag val``, ``--flag=val``,
    ``-f``, ``-vf``, ``--no-flag``, and nested ``--parent.child``).
    """
    var result = T()
    apply_args[T, allow_positional=False](result, args)
    return result^


def parse_args_positional[T: Morphable](args: List[String]) raises -> T:
    """Parse CLI arguments with positional argument and ``--`` separator support."""
    var result = T()
    apply_args[T, allow_positional=True](result, args)
    return result^


def parse_args_nested[T: Morphable](args: List[String]) raises -> T:
    """Parse CLI arguments including dot-notation nested struct flags.

    Direct reflection implementation (identical to ``parse_args`` in v1.0.0;
    retained for API familiarity).
    """
    var result = T()
    apply_args[T, allow_positional=False](result, args)
    return result^


# ===========================================================================
# Auto-Generated Help / Usage Formatter
# ===========================================================================


def _collect_usage[T: AnyType](mut w: ByteWriter, prefix: String):
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    comptime for i in range(count):
        comptime fname = names[i]
        comptime if not is_private_name[fname]():
            comptime kebab = comptime_rename[fname, "kebab-case"]
            comptime ft = types[i]
            var full_name = String(kebab) if prefix.byte_length() == 0 else (
                prefix + "." + String(kebab)
            )
            comptime if _is_nested_cli_struct[ft]():
                _collect_usage[ft](w, full_name)
            else:
                w.write_comptime_bytes["  --"]()
                w.write_str(full_name)
                comptime if conforms_to(ft, _CliFieldParse):
                    comptime hint = downcast[ft, _CliFieldParse]._cli_type_hint()
                    w.write_byte(0x20)
                    w.write_str(String(hint))
                else:
                    w.write_comptime_bytes[" <value>"]()
                w.write_byte(0x0A)


def usage[T: AnyType](prog: String = String("")) -> String:
    """Generate formatted CLI usage/help text for struct ``T`` (including nested flags)."""
    var w = ByteWriter(capacity=256)
    if prog.byte_length() > 0:
        w.write_comptime_bytes["Usage: "]()
        w.write_str(prog)
        w.write_comptime_bytes[" [OPTIONS]\n\n"]()
    w.write_comptime_bytes["Options:\n"]()
    _collect_usage[T](w, String(""))
    return w^.finish_string()
