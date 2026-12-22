---
title: "2. Config, .env, and CLI"
section: Tutorial
order: 2
summary: Layered ConfigLoader[T], TOML 1.0, YAML 1.2, .env and OS environment variables, and direct CLI argument parsing with auto-generated usage[T]().
---

# Configuration, `.env`, and CLI

`morph` loads application configuration from TOML 1.0, YAML 1.2, JSON, `.env` files, OS environment variables, and CLI arguments into a single typed Mojo struct.

![ConfigLoader layered configuration precedence](../diagrams/layered-config.excalidraw.svg)

## Layered `ConfigLoader[T]`

`ConfigLoader[T]` starts from `T()` (your struct's defaults) and applies partial overlays in the exact order you add them. Each layer overrides only the keys it supplies while leaving nested sibling fields intact:

```mojo
from morph.config import ConfigLoader
from morph.validate import Validatable, Validator


@fieldwise_init
struct DbConfig(Copyable, Movable, Defaultable, Validatable):
    var host: String
    var port: Int
    var pool_size: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.pool_size = 16

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", self.port, 1, 65535)
        v.check_range("pool_size", self.pool_size, 1, 256)


@fieldwise_init
struct AppConfig(Copyable, Movable, Defaultable, Validatable):
    var name: String
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.name = "my-service"
        self.debug = False
        self.db = DbConfig()

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)
        v.validate_nested("db", self.db)


def load_config(argv: List[String]) raises -> AppConfig:
    var loader = ConfigLoader[AppConfig]()
    loader.with_toml_file("config.toml", optional=True)
    loader.with_yaml_file("config.local.yaml", optional=True)
    loader.with_json_file("config.override.json", optional=True)
    loader.with_dotenv_file(".env", optional=True)
    loader.with_env(prefix="APP_")
    loader.with_cli_args(argv)
    return loader^.build_validated()
```

How layers interact:
- Setting `optional=True` skips missing files instead of raising an I/O error; omit it (or pass `optional=False`) for required config files.
- `APP_DB__PORT=5433` updates `cfg.db.port` without replacing `cfg.db.host` or `cfg.db.pool_size`.
- `--db.port=5434 --no-debug` overrides values from files and environment variables.
- Call `loader^.build()` if `T` does not implement `Validatable`, or `loader^.build_validated()` to run recursive `Validatable` checks and report dot-paths like `db.port: must be in range [1, 65535]`.
- For in-memory testing without touching disk, `ConfigLoader` also provides `with_toml(text)`, `with_yaml(text)`, `with_json(text)`, and `with_dotenv(text, prefix=...)`.

## TOML 1.0 (`morph.toml`)

`morph.toml` serializes directly to `ByteWriter` and parses TOML 1.0 features: `[table]` and `[a.b]` headers, `[[array_of_tables]]`, inline tables (`{ a = 1, b = 2 }`), basic and literal strings (single-line and multi-line), hex/octal/binary integers, underscore separators (`1_000_000`), booleans, floats, and arrays.

```mojo
from morph.toml import to_toml, from_toml, to_toml_file, from_toml_file

var toml_text = to_toml(cfg)
var parsed = from_toml[AppConfig](toml_text)

to_toml_file(cfg, "service.toml")
var from_disk = from_toml_file[AppConfig]("service.toml")
```

All standard compile-time options (`rename`, `skip_private`, `omit_none`, `strict`, `default_if_missing`) work on `to_toml` and `from_toml`.

## YAML 1.2 (`morph.yaml`)

`morph.yaml` supports block mappings and sequences, flow `{...}` and `[...]` collections, literal (`|`) and folded (`>`) block scalars, anchors (`&base`) and aliases (`*base`), merge keys (`<<: *base`), quoted escapes, null literals (`null`, `~`), and special floats (`.inf`, `-.inf`, `.nan`):

```mojo
from morph.yaml import to_yaml, from_yaml, to_yaml_file, from_yaml_file

var yaml_text = to_yaml(cfg)
var parsed = from_yaml[AppConfig](yaml_text)

to_yaml_file(cfg, "service.yaml")
var from_disk = from_yaml_file[AppConfig]("service.yaml")
```

## `.env` files and OS environment variables (`morph.env`)

`morph.env` parses `.env` files and reads OS environment variables directly into structs. Supported `.env` syntax includes `export KEY=VALUE`, single- and double-quoted strings, `\n` / `\t` / `\"` escapes, inline `#` comments, and `${VAR}` variable interpolation.

Nested struct fields map through double-underscore (`__`) separators:

```env
# .env
APP_NAME=prod-api
APP_DEBUG=true
APP_DB__HOST=pg.internal
APP_DB__PORT=6432
```

```mojo
from morph.env import from_dotenv, from_dotenv_file, from_env, to_dotenv

var from_text = from_dotenv[AppConfig](dotenv_text, prefix="APP_")
var from_file = from_dotenv_file[AppConfig](".env", prefix="APP_")
var from_os = from_env[AppConfig](prefix="APP_")
var serialized = to_dotenv(from_os, prefix="APP_")
```

## Direct CLI argument parser (`morph.cli`)

`morph.cli` parses command-line argument lists directly into a struct with no intermediate JSON step:

- Long flags with `=` or space: `--host=0.0.0.0`, `--port 8080`
- Boolean flags and negations: `--debug`, `--no-debug`
- Combined short flags: `-vf` (sets single-letter boolean fields `v` and `f`)
- Nested dot paths to arbitrary depth: `--db.host=pg.internal --db.port=5432`
- List fields via repeated flags or comma separation: `--tags=a,b --tags=c`
- Positional arguments and `--` end-of-flags separator
- Auto-generated help output with `usage[T](prog=...)`

```mojo
from morph.cli import from_args, usage


def main() raises:
    var argv: List[String] = ["--name=worker", "--db.port=5433", "--no-debug"]
    print(usage[AppConfig](prog="myapp"))
    var cfg = from_args[AppConfig](argv)
    print(cfg.name, cfg.db.port, cfg.debug)
```

Pass `default_if_missing=True` (the default for `Defaultable` structs in `from_args`) so callers only need to specify flags they want to override, or pass `strict=True` to reject unknown flags.
