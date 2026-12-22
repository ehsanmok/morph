---
title: "4. Validation, Schema, and Transforms"
section: Tutorial
order: 4
summary: Recursive Validatable checks with dot/bracket paths, JSON Schema Draft 2020-12 generation, direct compile-time struct transforms, and type introspection.
---

# Validation, JSON Schema, and direct transforms

`morph` uses the same compile-time reflection engine to validate nested structs, emit JSON Schema Draft 2020-12 documents, inspect struct metadata, and project, update, merge, or diff structs directly in memory.

## Recursive validation (`morph.validate`)

Implement `Validatable` on your structs and record checks on `Validator`. Nested structs, `Optional[T]`, `List[T]`, and `Dict[String, T]` prepend dot and bracket path segments automatically (for example `members[2].email`):

```mojo
from morph.validate import Validatable, Validator, validate_value


@fieldwise_init
struct Contact(Copyable, Movable, Validatable):
    var email: String
    var website: String
    var score: Float64

    def validate(self, mut v: Validator):
        v.check_email("email", self.email)
        v.check_url("website", self.website)
        v.check_range_float("score", self.score, 0.0, 100.0)


@fieldwise_init
struct Team(Copyable, Movable, Validatable):
    var name: String
    var lead: Optional[Contact]
    var members: List[Contact]

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)
        v.validate_optional("lead", self.lead)
        v.validate_list("members", self.members)


def check_team(team: Team) raises:
    # Raises a combined error listing every failing path if invalid
    validate_value(team)
```

You can also inspect errors without raising by creating a `Validator()` directly:

```mojo
var v = Validator()
team.validate(v)
if not v.is_valid():
    for i in range(len(v.errors)):
        print(v.errors[i].field, ":", v.errors[i].message)
```

### Built-in `Validator` checks

| Category | Methods |
| :--- | :--- |
| Integers | `check_min`, `check_max`, `check_range` |
| Floats | `check_min_float`, `check_max_float`, `check_range_float` |
| Strings | `check_non_empty`, `check_min_length`, `check_max_length`, `check_ascii`, `check_starts_with`, `check_ends_with`, `check_contains`, `check_email`, `check_url`, `check_one_of` |
| Collections and equality | `check_list_non_empty`, `check_list_length`, `check_equal`, `check_not_equal`, `add_error` |
| Recursive composition | `validate_nested`, `validate_optional`, `validate_list`, `validate_dict` |

## JSON Schema Draft 2020-12 (`morph.schema`)

`json_schema[T]` produces a [JSON Schema Draft 2020-12](https://json-schema.org/draft/2020-12/schema) document at compile time from any Mojo struct:

- Fixed-width integer bounds (`Int8` emits `-128` to `127`, `UInt16` emits `0` to `65535`, and so on)
- `Optional[T]` emits nullable schemas and removes the field from `required`
- `Set[T]` sets `"uniqueItems": true`
- `Dict[String, T]` emits `"additionalProperties"` matching `T`
- `strict=True` adds `"additionalProperties": false`
- `include_dialect=True` adds `"$schema": "https://json-schema.org/draft/2020-12/schema"`
- `rename`, `skip_private`, `title`, and `pretty=True` match serialization options

```mojo
from morph.schema import json_schema

var schema = json_schema[
    Team,
    rename="camelCase",
    title="TeamPayload",
    strict=True,
    include_dialect=True,
    pretty=True,
]()
```

To override the generated schema for a custom type, conform that type to `MorphSchema` (`json_schema() -> String`).

## Direct compile-time transforms (`morph.transform`)

Every function in `morph.transform` operates directly on struct fields using `reflect[T]` with no intermediate JSON serialization:

| Function | Signature / Purpose |
| :--- | :--- |
| `as_type[Dst](src)` | Project matching fields from `Src` into `Dst` (~3 ns for `User` to `UserSummary`) |
| `replace[T, "field"](val, new_v)` | Return a copy of `val` with `"field"` replaced by `new_v` (works for any field type; ~33 ns) |
| `merge(base, overlay)` | Recursively merge two structs of the same type |
| `diff(a, b)` | Return `List[FieldDiff]` listing every changed dot-path with `old_value` and `new_value` |
| `struct_equal(a, b)` | Deep field-wise equality without implementing `Equatable` manually |
| `clone(val)` | Deep field-wise copy |

```mojo
from morph.transform import (
    as_type,
    replace,
    merge,
    diff,
    struct_equal,
    clone,
)


@fieldwise_init
struct UserSummary(Copyable, Movable):
    var id: Int64
    var name: String


def transform_demo(user: User, base_cfg: AppConfig, override_cfg: AppConfig):
    # Project User to UserSummary with zero JSON round-trip
    var summary = as_type[UserSummary](user)

    # Immutable single-field update for any field type
    var renamed = replace[User, "name"](user, String("Grace Hopper"))

    # Recursive merge and audit diff
    var merged = merge(base_cfg, override_cfg)
    var changes = diff(base_cfg, merged)
    for i in range(len(changes)):
        print(changes[i].path, ":", changes[i].old_value, "->", changes[i].new_value)

    # Structural equality and deep clone
    var identical = struct_equal(user, clone(user))
```

## Compile-time introspection (`morph.reflect`)

Inspect struct field names, types, and scalar/container categories at compile time or runtime:

```mojo
from morph.reflect import fields, field_names, is_int_type, is_optional_type

var names = field_names[User]()
var meta = fields[User]()
comptime is_int = is_int_type[Int64]()
comptime is_opt = is_optional_type[Optional[String]]()
```
