"""Comprehensive tests for NDJSON, ENV/.env, ConfigLoader, and auto-detecting file I/O."""

from std.collections import Dict, List
from std.testing import assert_equal, assert_true
from morph import load_file, save_file
from morph.ndjson import (
    to_ndjson,
    from_ndjson,
    from_ndjson_borrowed,
    to_ndjson_file,
    from_ndjson_file,
)
from morph.env import parse_dotenv, from_dotenv, to_dotenv, from_env_dict
from morph.config import ConfigLoader
from morph.serde import BorrowedStr
from morph.validate import Validatable, Validator


@fieldwise_init
struct LogLine(Copyable, Movable):
    var level: String
    var msg: String
    var ts: Int64


@fieldwise_init
struct BorrowedLog[o: ImmOrigin](Copyable, Movable):
    var level: BorrowedStr[Self.o]
    var ts: Int64


@fieldwise_init
struct ServerCfg(Copyable, Movable, Defaultable, Validatable):
    var host: String
    var port: UInt16

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 8080

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1, 65535)


@fieldwise_init
struct AppCfg(Copyable, Movable, Defaultable, Validatable):
    var name: String
    var debug: Bool
    var workers: Int32
    var server: ServerCfg

    def __init__(out self):
        self.name = "app"
        self.debug = False
        self.workers = 2
        self.server = ServerCfg()

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)
        v.check_min("workers", Int(self.workers), 1)


def test_ndjson_roundtrip_and_borrowed() raises:
    var items = List[LogLine]()
    items.append(LogLine("INFO", "started", 1000))
    items.append(LogLine("WARN", "slow query", 1005))
    items.append(LogLine("ERROR", "timeout", 1010))

    var text = to_ndjson(items)
    var parsed = from_ndjson[LogLine](text)
    assert_equal(len(parsed), 3)
    assert_equal(parsed[0].level, "INFO")
    assert_equal(parsed[2].msg, "timeout")

    # Borrowed NDJSON
    var bytes = text.as_bytes()
    var b_items = from_ndjson_borrowed[BorrowedLog[origin_of(bytes)]](bytes)
    assert_equal(len(b_items), 3)
    assert_equal(b_items[1].level.to_string(), "WARN")
    assert_true(b_items[1].level.is_borrowed())

    # File I/O
    var path = String("/tmp/morph_test_logs.ndjson")
    to_ndjson_file(items, path)
    var from_disk = from_ndjson_file[LogLine](path)
    assert_equal(len(from_disk), 3)
    assert_equal(from_disk[2].ts, 1010)


def test_dotenv_and_env() raises:
    var raw = """
    # app environment
    export SVC_NAME="edge-gateway"
    SVC_DEBUG=true # inline comment
    SVC_WORKERS=6
    SVC_SERVER__HOST='0.0.0.0'
    SVC_SERVER__PORT=9443
    """
    var d = parse_dotenv(raw)
    assert_equal(d["SVC_NAME"], "edge-gateway")
    assert_equal(d["SVC_SERVER__HOST"], "0.0.0.0")

    var cfg = from_dotenv[AppCfg, prefix="SVC_"](raw)
    assert_equal(cfg.name, "edge-gateway")
    assert_true(cfg.debug)
    assert_equal(cfg.workers, 6)
    assert_equal(cfg.server.host, "0.0.0.0")
    assert_equal(cfg.server.port, 9443)

    var emitted = to_dotenv[AppCfg, prefix="SVC_"](cfg)
    var back = from_dotenv[AppCfg, prefix="SVC_"](emitted)
    assert_equal(back.name, "edge-gateway")
    assert_equal(back.server.port, 9443)


def test_layered_config_loader() raises:
    var loader = ConfigLoader[AppCfg]()
    loader.with_toml('name = "layered"\n[server]\nhost = "10.0.0.5"\nport = 8000\n')
    loader.with_yaml("workers: 4\n")
    loader.with_dotenv[prefix="APP_"]("APP_DEBUG=true\n")
    var env = Dict[String, String]()
    env["APP_SERVER__PORT"] = "9000"
    loader.with_env_dict[prefix="APP_"](env)
    var cli = List[String]()
    cli.append("--workers=16")
    loader.with_cli(cli)

    var cfg = loader^.build_validated()
    assert_equal(cfg.name, "layered")
    assert_true(cfg.debug)
    assert_equal(cfg.workers, 16)
    assert_equal(cfg.server.host, "10.0.0.5")
    assert_equal(cfg.server.port, 9000)

    # Validation failure caught on build_validated
    var bad_loader = ConfigLoader[AppCfg]()
    bad_loader.with_toml('name = ""\nworkers = 0\n')
    var raised = False
    try:
        _ = bad_loader^.build_validated()
    except e:
        raised = True
        assert_true("workers" in String(e))
    assert_true(raised)


def test_auto_detect_load_save_file() raises:
    var cfg = AppCfg("disk-test", True, 8, ServerCfg("0.0.0.0", 443))
    var exts = List[String]()
    exts.append(".json")
    exts.append(".toml")
    exts.append(".yaml")
    exts.append(".msgpack")
    exts.append(".cbor")
    for i in range(len(exts)):
        var p = "/tmp/morph_test_cfg" + exts[i]
        save_file(cfg, p)
        var loaded = load_file[AppCfg](p)
        assert_equal(loaded.name, "disk-test")
        assert_true(loaded.debug)
        assert_equal(loaded.workers, 8)
        assert_equal(loaded.server.port, 443)


def main() raises:
    print("=== NDJSON, ENV, ConfigLoader, and File I/O tests ===")
    test_ndjson_roundtrip_and_borrowed()
    print("  PASS: test_ndjson_roundtrip_and_borrowed")
    test_dotenv_and_env()
    print("  PASS: test_dotenv_and_env")
    test_layered_config_loader()
    print("  PASS: test_layered_config_loader")
    test_auto_detect_load_save_file()
    print("  PASS: test_auto_detect_load_save_file")
    print("=== All 4 NDJSON/ENV/Config tests passed ===")
