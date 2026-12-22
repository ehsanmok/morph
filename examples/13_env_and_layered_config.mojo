"""Example 13: .env parsing and layered ConfigLoader (defaults -> TOML -> YAML -> .env -> CLI)."""

from std.collections import List
from morph.config import ConfigLoader
from morph.validate import Validatable, Validator


@fieldwise_init
struct DbConfig(Copyable, Movable, Defaultable, Validatable):
    var host: String
    var port: UInt16

    def __init__(out self):
        self.host = "localhost"
        self.port = 5432

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1, 65535)


@fieldwise_init
struct ServiceConfig(Copyable, Movable, Defaultable, Validatable):
    var app_name: String
    var workers: Int32
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.app_name = "morph-api"
        self.workers = 4
        self.debug = False
        self.db = DbConfig()

    def validate(self, mut v: Validator):
        v.check_non_empty("app_name", self.app_name)
        v.check_min("workers", Int(self.workers), 1)


def main() raises:
    var loader = ConfigLoader[ServiceConfig]()
    loader.with_toml('app_name = "prod-api"\n[db]\nhost = "db.internal"\n')
    loader.with_yaml("workers: 8\n")
    loader.with_dotenv[prefix="APP_"]("APP_DEBUG=true\nAPP_DB__PORT=6432\n")

    var cli_args = List[String]()
    cli_args.append("--workers=16")
    loader.with_cli(cli_args)

    var cfg = loader^.build_validated()
    print("Resolved config:")
    print("  app_name:", cfg.app_name)
    print("  workers: ", cfg.workers)
    print("  debug:   ", cfg.debug)
    print("  db:      ", cfg.db.host, ":", cfg.db.port)
