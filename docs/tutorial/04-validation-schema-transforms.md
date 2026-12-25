---
title: "4. Validation, Schema, and Transforms"
section: Tutorial
order: 4
summary: Recursive Validatable checks with dot/bracket paths, JSON Schema Draft 2020-12 generation, direct compile-time struct transforms, and type introspection.
---

# Validation, JSON Schema, and direct transforms

`morph` uses the same compile-time reflection engine to validate nested structs, emit JSON Schema Draft 2020-12 documents, inspect struct metadata, and project, update, merge, or diff structs directly in memory.

## Recursive validation (`morph.validate`)

Implement `Validatable` on your structs and record checks on `Validator`. A `validate` method only lists the checks for its own fields. `validate(value)` walks nested structs, `Optional[T]`, `List[T]`, and `Dict[String, T]` for you and prefixes each error with its dot and bracket path (for example `members[2].email`):

```mojo
from morph.validate import Validatable, Validator, validate, validate_or_raise


@fieldwise_init
struct Contact(Copyable, Movable, Validatable):
    var email: String
    var website: String
    var score: Float64

    def validate(self, mut v: Validator):
        v.check_email("email", self.email)
        v.check_url("website", self.website)
        v.check_min_float("score", self.score, 0.0)
        v.check_max_float("score", self.score, 100.0)


@fieldwise_init
struct Team(Copyable, Movable, Validatable):
    var name: String
    var lead: Optional[Contact]
    var members: List[Contact]

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)


def main() raises:
    var team = Team(
        name="",
        lead=Contact("ada@example.com", "https://example.com", 120.0),
        members=[Contact("not-an-email", "https://example.org", 50.0)],
    )

    # Returns every failure without raising
    var errors = validate(team)
    for i in range(len(errors)):
        print(errors[i].field, ":", errors[i].message)

    # Raises one combined error if anything failed
    try:
        validate_or_raise(team)
    except e:
        print(e)
```

<!-- output -->
```text
name : must not be empty
lead.score : must be <= 100.0, got 120.0
members[0].email : must be a valid email address, got 'not-an-email'
Validation failed (3 errors):
  - name: must not be empty
  - lead.score: must be <= 100.0, got 120.0
  - members[0].email: must be a valid email address, got 'not-an-email'
```

`validate(value)` visits the tree like this:

![How validate walks a struct: run the type's own checks, then visit each field, element or entry with its path pushed, and return the collected errors](../diagrams/validation-walk.excalidraw.svg)

At each value it runs `validate` if the type is `Validatable`, then visits the children: the value inside an `Optional`, each element of a `List`, each entry of a `Dict` with `String` keys, or each field of a struct. Fields whose names start with `_` are skipped. The path is pushed on the way down and popped on the way back, and every failure lands in one list. Calling `team.validate(v)` yourself runs only `Team`'s own checks.

### Built-in `Validator` checks

| Category | Methods |
| :--- | :--- |
| Integers | `check_min`, `check_max`, `check_range` |
| Floats | `check_min_float`, `check_max_float` |
| Strings | `check_non_empty`, `check_min_length`, `check_max_length`, `check_ascii`, `check_starts_with`, `check_ends_with`, `check_contains`, `check_email`, `check_url`, `check_one_of` |
| Custom | `check(field, condition, message)`, `add_error(field, message)` |

`morph.validate` also has standalone `check_*` functions that return `Optional[ValidationError]`, including `check_equal`, `check_not_equal`, `check_exclusive_min`, and `check_exclusive_max`, which `Validator` has no method for.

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


@fieldwise_init
struct Contact(Copyable, Movable):
    var email: String
    var score: Float64


@fieldwise_init
struct Team(Copyable, Movable):
    var team_name: String
    var lead: Optional[Contact]


def main() raises:
    var schema = json_schema[
        Team,
        rename="camelCase",
        title="TeamPayload",
        strict=True,
        include_dialect=True,
        pretty=True,
    ]()
    print(schema)
```

<!-- output -->
```text
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "title": "TeamPayload",
  "type": "object",
  "properties": {
    "teamName": {
      "type": "string"
    },
    "lead": {
      "anyOf": [
        {
          "type": "object",
          "properties": {
            "email": {
              "type": "string"
            },
            "score": {
              "type": "number"
            }
          },
          "required": [
            "email",
            "score"
          ],
          "additionalProperties": false
        },
        {
          "type": "null"
        }
      ]
    }
  },
  "required": [
    "teamName"
  ],
  "additionalProperties": false
}
```

To override the generated schema for a custom type, conform that type to `MorphSchema`, whose static `write_schema` method writes the schema fragment into a `ByteWriter`.

## Direct compile-time transforms (`morph.transform`)

Every function in `morph.transform` operates directly on struct fields using `reflect[T]` with no intermediate JSON serialization:

| Function | Signature / Purpose |
| :--- | :--- |
| `as_type[Dst](src)` | Project matching fields from `Src` into `Dst` (~3 ns for `User` to `UserSummary`) |
| `replace[T, "field"](val, new_v)` | Return a copy of `val` with `"field"` replaced by `new_v` (works for any field type; ~33 ns) |
| `merge(base, overlay)` | Recursively merge two structs of the same type |
| `diff(a, b)` | Return `List[FieldDiff]` listing every changed dot-path in `field`, with the two values as JSON in `left` and `right` |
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
struct User(Copyable, Movable):
    var id: Int64
    var name: String
    var active: Bool


@fieldwise_init
struct UserSummary(Copyable, Movable):
    var id: Int64
    var name: String


@fieldwise_init
struct AppConfig(Copyable, Movable):
    var host: String
    var port: Int


def main() raises:
    var user = User(1, "Ada", True)
    var base_cfg = AppConfig("localhost", 8080)
    var override_cfg = AppConfig("localhost", 9090)

    # Project User to UserSummary with zero JSON round-trip
    var summary = as_type[UserSummary](user)
    print(summary.id, summary.name)

    # Immutable single-field update for any field type
    var renamed = replace[User, "name"](user, String("Grace Hopper"))
    print(renamed.name, user.name)

    # Recursive merge and audit diff
    var merged = merge(base_cfg, override_cfg)
    var changes = diff(base_cfg, merged)
    for i in range(len(changes)):
        print(changes[i].field, ":", changes[i].left, "->", changes[i].right)

    # Structural equality and deep clone
    print(struct_equal(user, clone(user)))
```

<!-- output -->
```text
1 Ada
Grace Hopper Ada
port : 8080 -> 9090
True
```

## Compile-time introspection (`morph.reflect`)

Inspect struct field names, types, and scalar/container categories at compile time or runtime:

```mojo
from morph.reflect import is_int_type, is_optional_type
from morph.transform import fields, field_names


@fieldwise_init
struct User(Copyable, Movable):
    var id: Int64
    var name: String


def main() raises:
    var names = field_names[User]()
    var meta = fields[User]()
    for i in range(len(meta)):
        print(names[i], "->", meta[i].type_name)
    comptime is_int = is_int_type[Int]()
    comptime is_opt = is_optional_type[Optional[String]]()
    print(is_int, is_opt)
```

<!-- output -->
```text
id -> SIMD[DType.int64, 1]
name -> String
True True
```
