"""Tests for v1.0.0 Draft 2020-12 schema, recursive Validatable, and direct transforms."""

from std.collections import Dict, List, Optional, Set
from std.testing import assert_equal, assert_true
from morph.schema import json_schema, json_schema_described
from morph.validate import (
    Validatable,
    Validator,
    validate,
    validate_or_raise,
    check_email,
    check_url,
    check_ascii,
    check_starts_with,
    check_ends_with,
    check_contains,
)
from morph.transform import (
    field_count,
    fields,
    field_names,
    as_type,
    replace,
    merge,
    diff,
    struct_equal,
    clone,
)


@fieldwise_init
struct Route(Copyable, Movable, Validatable):
    var path: String
    var upstream: String

    def validate(self, mut v: Validator):
        v.check_starts_with("path", self.path, "/")
        v.check_url("upstream", self.upstream)


@fieldwise_init
struct Gateway(Copyable, Movable, Validatable):
    var admin_email: String
    var port: UInt16
    var routes: List[Route]
    var labels: Set[String]
    var limits: Dict[String, Int]

    def validate(self, mut v: Validator):
        v.check_email("admin_email", self.admin_email)
        v.check_range("port", Int(self.port), 1, 65535)


@fieldwise_init
struct UserFull(Copyable, Movable):
    var id: Int32
    var name: String
    var role: String
    var bio: Optional[String]


@fieldwise_init
struct UserPublic(Copyable, Movable):
    var id: Int64  # safe widening from Int32
    var name: String
    var bio: Optional[String]


def test_draft_2020_12_schema() raises:
    var s = json_schema[
        Gateway,
        rename="camelCase",
        title="Gateway",
        strict=True,
        include_dialect=True,
        pretty=True,
    ]()
    assert_true('"$schema": "https://json-schema.org/draft/2020-12/schema"' in s)
    assert_true('"title": "Gateway"' in s)
    assert_true('"adminEmail"' in s)
    assert_true('"maximum": 65535' in s)
    assert_true('"uniqueItems": true' in s)
    assert_true('"additionalProperties": false' in s)

    var descs = Dict[String, String]()
    descs["port"] = "TCP port"
    var sd = json_schema_described[Gateway](descs)
    assert_true('"description":"TCP port"' in sd)


def test_recursive_validation_paths() raises:
    var routes = List[Route]()
    routes.append(Route("/api", "https://backend.local"))
    routes.append(Route("no-slash", "ftp://bad"))
    var gw = Gateway("not-an-email", 0, routes^, Set[String](), Dict[String, Int]())

    var errs = validate(gw)
    assert_equal(len(errs), 4)
    assert_equal(errs[0].field, "admin_email")
    assert_equal(errs[1].field, "port")
    assert_equal(errs[2].field, "routes[1].path")
    assert_equal(errs[3].field, "routes[1].upstream")

    assert_true(not check_email("dev@modular.com", "e"))
    assert_true(Bool(check_email("bad", "e")))
    assert_true(not check_url("https://modular.com", "u"))
    assert_true(Bool(check_url("ftp://x", "u")))
    assert_true(not check_ascii("hello-123", "a"))
    assert_true(not check_starts_with("morph_v1", "morph", "s"))
    assert_true(not check_ends_with("morph_v1", "v1", "s"))
    assert_true(not check_contains("morph_v1", "_v", "s"))


def test_direct_transforms() raises:
    assert_equal(field_count[UserFull](), 4)
    var u = UserFull(42, "Alice", "admin", String("mojo dev"))
    var pub = as_type[UserPublic](u)
    assert_equal(pub.id, 42)
    assert_equal(pub.name, "Alice")
    assert_equal(pub.bio.value(), "mojo dev")

    var u2 = replace[UserFull, "role"](u, String("owner"))
    var u3 = replace[UserFull, "id"](u2, Int32(99))
    assert_equal(u3.id, 99)
    assert_equal(u3.role, "owner")
    assert_true(struct_equal(u, clone(u)))
    assert_true(not struct_equal(u, u3))

    var d = diff(u, u3)
    assert_equal(len(d), 2)
    assert_equal(d[0].field, "id")
    assert_equal(d[1].field, "role")

    var base = UserPublic(1, "Alice", String("kept"))
    var overlay = UserPublic(2, "Alice", None)
    var merged = merge(base, overlay)
    assert_equal(merged.id, 2)
    assert_equal(merged.bio.value(), "kept")


def main() raises:
    print("=== v1.0.0 Schema, Validate, Transform tests ===")
    test_draft_2020_12_schema()
    print("  PASS: test_draft_2020_12_schema")
    test_recursive_validation_paths()
    print("  PASS: test_recursive_validation_paths")
    test_direct_transforms()
    print("  PASS: test_direct_transforms")
    print("=== All 3 v1.0.0 schema/validate/transform tests passed ===")
