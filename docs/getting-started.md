---
title: Getting Started
section: Getting Started
order: 2
summary: Install morph v1.0 from mojo-forge via Pixi and run your first multi-format serialization, file I/O, and format conversion.
---

# Getting started

## 1. Install `morph` from `mojo-forge`

Add `https://prefix.dev/mojo-forge` to `pixi.toml` and depend on `morph`:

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

Run `pixi install`:

```bash
pixi install
```

From a local clone of the repository, run the test suite or benchmarks directly:

```bash
pixi run tests
pixi run bench
```

## 2. Run a multi-format round-trip

Import `morph.prelude` to bring the main entry points into scope. Any `@fieldwise_init` struct works immediately without `Defaultable` or registration:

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

    # TOML and YAML
    var toml_str = to_toml(cfg)
    var yaml_str = to_yaml(cfg)

    # Compact binary (MessagePack and RFC 8949 CBOR)
    var mp = to_msgpack[as_array=True](cfg)
    var back = from_msgpack[ServiceConfig, as_array=True](mp)

    print("Round-tripped:", back.host, back.port)
```

## 3. Auto-detected file I/O

`load_file[T]` and `save_file` pick the format from the file extension: `.json`, `.toml`, `.yaml`/`.yml`, `.msgpack`/`.mpk`, and `.cbor`. `save_file` also writes `.env`. NDJSON and CSV/TSV have their own functions in `morph.ndjson` and `morph.csv`.

```mojo
from morph import load_file, save_file

save_file(cfg, "service.toml")
var loaded = load_file[ServiceConfig]("service.toml")
```

## 4. Convert between formats

To convert a payload from one format to another, decode it into a typed struct and encode it again:

```mojo
from morph import from_json, to_yaml

var yaml_text = to_yaml(from_json[ServiceConfig, rename="camelCase"](json_str))
```

Next, read [Tutorial 1: Core serde and zero-copy](tutorial/01-core-serde.md) for type support, compile-time renaming, strict decoding, `BorrowedStr[o]`, and custom codecs.
