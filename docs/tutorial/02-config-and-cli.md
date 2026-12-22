---
title: "2. Config, .env & CLI"
section: Tutorials
order: 2
summary: TOML 1.0, YAML 1.2, .env/OS environment variables, direct reflection CLI parsing with usage[T](), and layered ConfigLoader[T].
---

# Configuration, `.env`, and CLI

`morph` unifies application configuration across **TOML 1.0**, **YAML 1.2**, **JSON**, **`.env` files**, **OS environment variables**, and **CLI flags** into a single strongly typed Mojo struct.

![ConfigLoader layered configuration precedence](../diagrams/layered-config.excalidraw.svg)

## Layered `ConfigLoader[T]`

`ConfigLoader[T]` starts from your struct's defaults and applies **deep partial overlays** — overriding only the keys present in each layer while preserving every other nested field untouched:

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
    loader.with_dotenv_file(".env", optional=True)
    loader.with_env(prefix="APP_")
    loader.with_cli_args(argv)
    return loader^.build_validated()
```

In this pipeline:
- `APP_DB__PORT=5433` overrides `cfg.db.port` without clobbering `cfg.db.host` or `cfg.db.pool_size`.
- `--db.port=5434 --no-debug` overrides both the config file and environment variables.
- `build_validated()` runs recursive `Validatable` checks and reports exact dot-paths like `db.port: must be in range [1, 65535]`.

## TOML 1.0 & YAML 1.2

Both `morph.toml` and `morph.yaml` serialize directly to `ByteWriter` and parse full spec features:

- **TOML 1.0**: `[table]` and `[a.b]` sections, `[[array_of_tables]]`, inline tables `{ a = 1 }`, multi-line strings, hex/octal/binary integers, underscore separators, and full string escapes.
- **YAML 1.2**: Block mappings & sequences, flow `{...}` / `[...]`, literal `|` and folded `>` block scalars, anchors `&a` / aliases `*a`, merge keys `<<: *a`, and `.inf` / `.nan`.

```mojo
from morph.toml import to_toml, from_toml, from_toml_file
from morph.yaml import to_yaml, from_yaml, from_yaml_file

var toml_text = to_toml(cfg)
var yaml_text = to_yaml(cfg)
```

## Pure-Mojo `.env` & OS environment

`morph.env` parses `.env` files (supporting `export KEY=VAL`, single/double quotes, escape sequences, inline `#` comments, and `${VAR}` interpolation) and maps nested struct fields via double-underscore separators (`PREFIX_PARENT__CHILD`):

```mojo
from morph.env import from_dotenv, from_env, to_dotenv

var cfg = from_dotenv[AppConfig](dotenv_text, prefix="APP_")
var from_os = from_env[AppConfig](prefix="APP_")
```

## Direct Reflection CLI Parser

`morph.cli` parses CLI arguments straight into any struct with zero intermediate JSON:

- `--flag=value` and `--flag value`
- Negated booleans `--no-debug`
- Combined short flags `-vf`
- Arbitrary-depth nested dot flags `--db.host=pg.internal --db.port=5432`
- Repeated or comma-separated lists `--tags=a,b --tags=c`
- Positional arguments and `--` separator
- Auto-generated help text via `usage[T](prog="myapp")`

```mojo
from morph.cli import from_args, usage

print(usage[AppConfig](prog="myapp"))
var cfg = from_args[AppConfig](argv)
```
