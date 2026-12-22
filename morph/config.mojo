"""Layered configuration loader combining defaults, files, ``.env``, env, and CLI.

``ConfigLoader[T]`` applies configuration sources in deterministic precedence
order, performing **deep partial overlays** so each layer only overwrites the
keys it specifies (preserving nested struct defaults from earlier layers):

1. Struct defaults (``T()``)
2. Config file(s) — TOML, YAML, JSON, or ``.env`` (auto-detected by extension)
3. ``.env`` file or in-memory ``.env`` string
4. Process environment variables (``APP_SERVER__PORT=9090``)
5. CLI arguments (``--server.port=9090 -v``)

Usage::

    from morph.config import ConfigLoader

    var loader = ConfigLoader[AppConfig]()
    loader.with_file("config.toml", required=False)
    loader.with_dotenv_file(".env", required=False, prefix="APP_")
    loader.with_env[prefix="APP_"]()
    loader.with_cli(args)
    var cfg = loader^.build()
"""

from std.collections import Dict, List
from std.builtin.rebind import downcast, rebind

from morph.reflect import Morphable, MorphBase, is_private_name, is_struct_type
from morph.rename import comptime_rename
from morph.serde import (
    Decoder,
    decode_value,
    MorphDeserialize,
    Deserializable,
    _MorphParse,
)
from morph.format import detect_format, read_file_bytes, read_file_text
from morph.json.reader import JsonDecoder
from morph.toml.reader import _TomlParser, TomlDecoder
from morph.yaml.reader import _YamlParser, YamlDecoder
from morph.env import (
    parse_dotenv,
    apply_env,
    apply_env_dict,
)
from morph.cli import apply_args
from morph.validate import validate_or_raise


# ===========================================================================
# Deep Partial Overlay Decoder (only overwrites keys present in source)
# ===========================================================================


@always_inline
def _is_overlay_struct[T: AnyType]() -> Bool:
    return (
        is_struct_type[T]()
        and not conforms_to(T, _MorphParse)
        and not conforms_to(T, MorphDeserialize)
        and not conforms_to(T, Deserializable)
        and reflect[T].field_count() > 0
    )


def _overlay_decode[
    T: AnyType,
    D: Decoder,
    rename: StaticString = "none",
    skip_private: Bool = False,
](mut target: T, mut dec: D) raises:
    """Decode a map from `dec` and recursively overlay ONLY present keys onto `target`."""
    comptime count = reflect[T].field_count()
    comptime names = reflect[T].field_names()
    comptime types = reflect[T].field_types()

    var _n = dec.decode_map_begin()
    var first = True
    while dec.decode_map_next(first):
        first = False
        var key = dec.decode_map_key()
        var matched = False

        comptime for i in range(count):
            comptime fname = names[i]
            comptime if not (skip_private and is_private_name[fname]()):
                comptime wire = comptime_rename[fname, rename]
                if not matched and key == String(wire):
                    matched = True
                    comptime ft = types[i]
                    ref field = reflect[T].field_ref[i](target)
                    comptime if _is_overlay_struct[ft]():
                        _overlay_decode[ft, D, rename, skip_private](
                            rebind[ft](field), dec
                        )
                    else:
                        comptime assert conforms_to(
                            ft, MorphBase
                        ), "morph.config: field must be MorphBase"
                        comptime FT = downcast[ft, MorphBase]
                        rebind[FT](field) = decode_value[
                            FT, D, rename, skip_private, True, False
                        ](dec)

        if not matched:
            dec.decode_skip()


# ===========================================================================
# ConfigLoader[T]
# ===========================================================================


struct ConfigLoader[
    T: Morphable,
    rename: StaticString = "none",
    skip_private: Bool = False,
](Movable):
    """Layered configuration builder with deep partial overrides."""

    var value: Self.T

    def __init__(out self):
        """Initialize the loader with ``T()`` defaults."""
        self.value = Self.T()

    def __init__(out self, var initial: Self.T):
        """Initialize the loader with a custom base struct instance."""
        self.value = initial^

    def with_json(mut self, json_str: String) raises:
        """Overlay fields from a JSON string."""
        var bytes = json_str.as_bytes()
        var dec = JsonDecoder(bytes)
        _overlay_decode[Self.T, JsonDecoder[bytes.origin], Self.rename, Self.skip_private](
            self.value, dec
        )

    def with_toml(mut self, toml_str: String) raises:
        """Overlay fields from a TOML string."""
        var bytes = toml_str.as_bytes()
        var parser = _TomlParser(bytes)
        parser.parse_document()
        var dec = TomlDecoder(bytes, parser^.into_nodes())
        _overlay_decode[Self.T, TomlDecoder[bytes.origin], Self.rename, Self.skip_private](
            self.value, dec
        )

    def with_yaml(mut self, yaml_str: String) raises:
        """Overlay fields from a YAML string."""
        var bytes = yaml_str.as_bytes()
        var parser = _YamlParser(bytes)
        var li = 0
        var root = parser.parse_block(li, 0)
        var dec = YamlDecoder(bytes, parser^.into_nodes(), root)
        _overlay_decode[Self.T, YamlDecoder[bytes.origin], Self.rename, Self.skip_private](
            self.value, dec
        )

    def with_dotenv[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](mut self, content: String) raises:
        """Overlay fields from ``.env`` text."""
        var vars = parse_dotenv(content)
        apply_env_dict[Self.T, prefix, separator](self.value, vars)

    def with_dotenv_file[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](mut self, path: String, required: Bool = False) raises:
        """Overlay fields from a ``.env`` file on disk."""
        var content: String
        try:
            content = read_file_text(path)
        except e:
            if required:
                raise e^
            return
        self.with_dotenv[prefix, separator](content)

    def with_file[
        env_prefix: StaticString = "",
        env_separator: StaticString = "__",
    ](mut self, path: String, required: Bool = True) raises:
        """Overlay fields from a config file (auto-detected by extension:
        ``.toml``, ``.yaml``/``.yml``, ``.json``, ``.env``).
        """
        var text: String
        try:
            text = read_file_text(path)
        except e:
            if required:
                raise e^
            return

        var fmt = detect_format(path)
        if fmt == "toml":
            self.with_toml(text)
        elif fmt == "yaml":
            self.with_yaml(text)
        elif fmt == "json":
            self.with_json(text)
        elif fmt == "env":
            self.with_dotenv[env_prefix, env_separator](text)
        else:
            raise Error(
                "morph.config: unsupported config file format '"
                + fmt
                + "' for path: "
                + path
            )

    def with_env[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](mut self) raises:
        """Overlay fields from process environment variables."""
        apply_env[Self.T, prefix, separator](self.value)

    def with_env_dict[
        prefix: StaticString = "",
        separator: StaticString = "__",
    ](mut self, vars: Dict[String, String]) raises:
        """Overlay fields from an explicit environment dictionary."""
        apply_env_dict[Self.T, prefix, separator](self.value, vars)

    def with_cli(mut self, args: List[String]) raises:
        """Overlay fields from CLI arguments (supports ``--flag``, ``-x``, ``--nested.field``)."""
        apply_args[Self.T](self.value, args)

    def build(deinit self) -> Self.T:
        """Consume the loader and return the resolved configuration struct."""
        return self.value^

    def build_validated(deinit self) raises -> Self.T:
        """Validate the resolved configuration recursively before returning it."""
        validate_or_raise[Self.T](self.value)
        return self.value^
