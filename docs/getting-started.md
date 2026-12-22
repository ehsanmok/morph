---
title: Getting Started
section: Start Here
order: 2
summary: Install morph v1.0 from mojo-forge via Pixi and run your first multi-format serialization, file I/O, and validation pipeline.
---

# Getting Started

This guide takes you from a fresh Pixi workspace to typed multi-format serialization, auto-detected file I/O, and recursive validation in under five minutes.

## 1. Install morph from `mojo-forge`

Add `https://prefix.dev/mojo-forge` to your `pixi.toml` channels and depend on `morph`:

```toml
[workspace]
channels = [
  "https://conda.modular.com/max",
  "https://prefix.dev/mojo-forge",
  "conda-forge",
]
platforms = ["linux-64", "osx-arm64"]

[dependencies]
mojo = ">=1.3.0,<2.0.0"
morph = ">=1.0.0,<2.0.0"
```

Then install:

```bash
pixi install
```

If you cloned the repository directly, run any example or test with `-I .`:

```bash
pixi run tests
pixi run bench
```

## 2. Your first multi-format round-trip

Import `morph.prelude` to bring the core API into scope. Any `@fieldwise_init` struct works immediately — no `Defaultable` requirement, no macros, no registration:

```mojo
from morph.prelude import *


@fieldwise_init
struct ServiceConfig(Copyable, Movable):
    var host: String
    var port: UInt16
    var tls: Bool
    var tags: List[String]


def main() raises:
    var cfg = ServiceConfig(
        host="0.0.0.0",
        port=8443,
        tls=True,
        tags=["api", "v1"],
    )

    # JSON (compact, pretty, or compile-time renamed)
    var json_str = to_json[pretty=True, rename="camelCase"](cfg)
    var from_j = from_json[ServiceConfig, rename="camelCase"](json_str)

    # TOML & YAML
    var toml_str = to_toml(cfg)
    var yaml_str = to_yaml(cfg)

    # Compact binary (MessagePack & RFC 8949 CBOR)
    var mp = to_msgpack[as_array=True](cfg)
    var back = from_msgpack[ServiceConfig, as_array=True](mp)

    print("Round-tripped:", back.host, back.port)
```

## 3. Auto-detected file I/O

`load_file[T]` and `save_file` inspect the file extension (`.json`, `.toml`, `.yaml`, `.yml`, `.env`, `.msgpack`, `.cbor`, `.ndjson`, `.jsonl`, `.csv`, `.tsv`) and dispatch to the matching format automatically:

```mojo
from morph import load_file, save_file

save_file(cfg, "service.toml")
var loaded = load_file[ServiceConfig]("service.toml")
```

## 4. Transcode across any two formats

Convert any supported payload directly from one format to another through a typed struct:

```mojo
from morph import transcode, Format

var yaml_bytes = transcode[ServiceConfig](
    json_str.as_bytes(),
    Format.JSON,
    Format.YAML,
)
```

## Next steps

Continue with **[Tutorial 1: Core Serde & Zero-Copy](tutorial/01-core-serde.md)** to explore zero-copy `BorrowedStr[o]`, compile-time renaming, strict decoding, and custom format-agnostic codecs.
