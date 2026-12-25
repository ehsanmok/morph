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


def load_config(argv: List[String]) raises -> AppConfig:
    var loader = ConfigLoader[AppConfig]()
    loader.with_file("config.toml", required=False)
    loader.with_file("config.local.yaml", required=False)
    loader.with_file("config.override.json", required=False)
    loader.with_dotenv_file[prefix="APP_"](".env")
    loader.with_env[prefix="APP_"]()
    loader.with_cli(argv)
    return loader^.build_validated()


def main() raises:
    # The same layering with in-memory text, so it runs without any files
    var loader = ConfigLoader[AppConfig]()
    loader.with_toml('name = "prod-api"\n[db]\nhost = "pg.internal"\n')
    loader.with_yaml("db:\n  pool_size: 32\n")
    loader.with_dotenv[prefix="APP_"]("APP_DB__PORT=5433\n")
    loader.with_cli(["--db.port=5434", "--debug"])
    var cfg = loader^.build_validated()
    print(cfg.name, cfg.debug)
    print(cfg.db.host, cfg.db.port, cfg.db.pool_size)

    var bad = ConfigLoader[AppConfig]()
    bad.with_cli(["--db.port=70000"])
    try:
        _ = bad^.build_validated()
    except e:
        print(e)
```

<!-- output -->
```text
prod-api True
pg.internal 5434 32
Validation failed (1 error):
  - db.port: must be in [1, 65535], got 70000
```

How layers interact:
- `with_file` picks the parser from the extension (`.toml`, `.yaml`/`.yml`, `.json`, `.env`). It raises on a missing file unless you pass `required=False`. `with_dotenv_file` is optional by default.
- `APP_DB__PORT=5433` updates `cfg.db.port` without replacing `cfg.db.host` or `cfg.db.pool_size`.
- `--db.port=5434 --no-debug` overrides values from files and environment variables.
- Call `loader^.build()` if `T` does not implement `Validatable`, or `loader^.build_validated()` to run recursive `Validatable` checks and report dot-paths like `db.port`. The checks recurse into nested structs on their own.
- For in-memory testing without touching disk, `ConfigLoader` also provides `with_toml(text)`, `with_yaml(text)`, `with_json(text)`, `with_dotenv[prefix=...](text)`, and `with_env_dict[prefix=...](vars)`.

## TOML 1.0 (`morph.toml`)

`morph.toml` serializes directly to `ByteWriter` and parses TOML 1.0 features: `[table]` and `[a.b]` headers, `[[array_of_tables]]`, inline tables (`{ a = 1, b = 2 }`), basic and literal strings (single-line and multi-line), hex/octal/binary integers, underscore separators (`1_000_000`), booleans, floats, and arrays.

```mojo
from morph.toml import to_toml, from_toml, to_toml_file, from_toml_file


@fieldwise_init
struct DbConfig(Copyable, Movable, Defaultable):
    var host: String
    var port: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432


@fieldwise_init
struct AppConfig(Copyable, Movable, Defaultable):
    var name: String
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.name = "my-service"
        self.debug = False
        self.db = DbConfig()


def main() raises:
    var cfg = AppConfig()
    var toml_text = to_toml(cfg)
    print(toml_text)
    var parsed = from_toml[AppConfig](toml_text)

    to_toml_file(cfg, "service.toml")
    var from_disk = from_toml_file[AppConfig]("service.toml")
    print(parsed.db.port, from_disk.name)
```

<!-- output -->
```text
name = "my-service"
debug = false

[db]
host = "127.0.0.1"
port = 5432

5432 my-service
```

All standard compile-time options (`rename`, `skip_private`, `omit_none`, `strict`, `default_if_missing`) work on `to_toml` and `from_toml`.

## YAML 1.2 (`morph.yaml`)

`morph.yaml` supports block mappings and sequences, flow `{...}` and `[...]` collections, literal (`|`) and folded (`>`) block scalars, anchors (`&base`) and aliases (`*base`), merge keys (`<<: *base`), quoted escapes, null literals (`null`, `~`), and special floats (`.inf`, `-.inf`, `.nan`):

```mojo
from morph.yaml import to_yaml, from_yaml, to_yaml_file, from_yaml_file


@fieldwise_init
struct DbConfig(Copyable, Movable, Defaultable):
    var host: String
    var port: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432


@fieldwise_init
struct AppConfig(Copyable, Movable, Defaultable):
    var name: String
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.name = "my-service"
        self.debug = False
        self.db = DbConfig()


def main() raises:
    var cfg = AppConfig()
    var yaml_text = to_yaml(cfg)
    print(yaml_text)
    var parsed = from_yaml[AppConfig](yaml_text)

    to_yaml_file(cfg, "service.yaml")
    var from_disk = from_yaml_file[AppConfig]("service.yaml")
    print(parsed.db.port, from_disk.name)
```

<!-- output -->
```text
name: my-service
debug: false
db:
  host: "127.0.0.1"
  port: 5432

5432 my-service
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


@fieldwise_init
struct DbConfig(Copyable, Movable, Defaultable):
    var host: String
    var port: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432


@fieldwise_init
struct AppConfig(Copyable, Movable, Defaultable):
    var name: String
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.name = "my-service"
        self.debug = False
        self.db = DbConfig()


def main() raises:
    var dotenv_text = String(
        "APP_NAME=prod-api\nAPP_DEBUG=true\n"
        "APP_DB__HOST=pg.internal\nAPP_DB__PORT=6432\n"
    )
    var from_text = from_dotenv[AppConfig, prefix="APP_"](dotenv_text)
    print(to_dotenv[prefix="APP_"](from_text))

    with open("tutorial.env", "w") as f:
        f.write(dotenv_text)
    var from_file = from_dotenv_file[AppConfig, prefix="APP_"]("tutorial.env")
    print(from_file.db.host, from_file.db.port)

    # from_env reads the process environment, so its result depends on the shell
    var from_os = from_env[AppConfig, prefix="APP_"]()
```

<!-- output -->
```text
APP_NAME=prod-api
APP_DEBUG=true
APP_DB__HOST=pg.internal
APP_DB__PORT=6432

pg.internal 6432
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
from morph.cli import parse_args, usage


@fieldwise_init
struct DbConfig(Copyable, Movable, Defaultable):
    var host: String
    var port: Int

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432


@fieldwise_init
struct AppConfig(Copyable, Movable, Defaultable):
    var name: String
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.name = "my-service"
        self.debug = False
        self.db = DbConfig()


def main() raises:
    var argv: List[String] = ["--name=worker", "--db.port=5433", "--no-debug"]
    print(usage[AppConfig](prog="myapp"))
    var cfg = parse_args[AppConfig](argv)
    print(cfg.name, cfg.db.port, cfg.debug)

    try:
        _ = parse_args[AppConfig](["--colour=red"])
    except e:
        print(e)
```

<!-- output -->
```text
Usage: myapp [OPTIONS]

Options:
  --name <string>
  --debug (flag)
  --db.host <string>
  --db.port <int>

worker 5433 False
Unknown flag: --colour
```

`parse_args[T]` starts from `T()`, so callers only pass the flags they want to override. An unknown flag raises an error. Use `parse_args_positional[T]` to accept positional arguments, and `apply_args(target, argv)` to overlay flags onto a value you already have.

Next: [3. Streaming and binary formats](03-streaming-and-binary.md).
