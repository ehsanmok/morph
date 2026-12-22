---
title: "4. Validation, Schema & Transforms"
section: Tutorials
order: 4
summary: Recursive Validatable with dot/bracket paths, JSON Schema Draft 2020-12 generation, and direct zero-roundtrip comptime struct transforms.
---

# Validation, JSON Schema & Direct Transforms

Beyond wire formats, `morph` uses the same compile-time reflection engine to validate nested structs, generate JSON Schema Draft 2020-12 documents, and project/update/merge/diff structs directly in memory.

## Recursive Validation (`morph.validate`)

Implement `Validatable` on your structs and compose checks fluently on `Validator`. Nested structs, `Optional[T]`, `List[T]`, and `Dict[String, T]` automatically prepend dot and bracket path segments (`users[2].address.zip_code`):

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
    var members: List[Contact]

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)
        v.validate_list("members", self.members)
```

Built-in checks include:
- Numeric: `check_min`, `check_max`, `check_range`, `check_min_float`, `check_max_float`, `check_range_float`
- String: `check_non_empty`, `check_min_length`, `check_max_length`, `check_ascii`, `check_starts_with`, `check_ends_with`, `check_contains`, `check_email`, `check_url`, `check_one_of`
- Equality & custom: `check_equal`, `check_not_equal`, `check_list_non_empty`, `check_list_length`, `add_error`
- Recursive: `validate_nested`, `validate_optional`, `validate_list`, `validate_dict`

## JSON Schema Draft 2020-12 (`morph.schema`)

Generate standard [JSON Schema Draft 2020-12](https://json-schema.org/draft/2020-12/schema) documents directly from any Mojo struct type at compile time — including integer width bounds (`int8` → `-128..127`, `uint16` → `0..65535`), `Optional[T]` nullability, `Set[T]` (`uniqueItems: true`), `Dict[String, T]` (`additionalProperties`), `strict=True` (`additionalProperties: false`), `rename`, and `pretty=True`:

```mojo
from morph.schema import generate_schema

var schema = generate_schema[
    Team,
    rename="camelCase",
    strict=True,
    pretty=True,
](title="TeamPayload", description="Validated team roster")
```

## Direct Compile-Time Transforms (`morph.transform`)

In `v0.2.3`, struct transformations serialized to JSON and parsed back. In `v1.0.0`, every function in `morph.transform` operates **directly on struct fields via compile-time reflection** — zero allocation overhead for projections and **225x–1,250x faster**:

```mojo
from morph.transform import (
    as_type,
    replace,
    merge,
    diff,
    struct_equal,
    clone,
)

# Project User -> UserSummary (3 ns — 1,255x faster than v0.2.3)
var summary = as_type[UserSummary](user)

# Immutable single-field update for ANY field type (38 ns — 225x faster)
var renamed = replace[User, "first_name"](user, String("Bob"))

# Deep recursive merge of two structs of the same type
var merged = merge(base_cfg, override_cfg)

# Structural diff returning List[FieldDiff] with dot paths
var changes = diff(old_cfg, new_cfg)
for d in changes:
    print(d.path, d.old_value, "->", d.new_value)

# Field-wise equality and deep clone
var same = struct_equal(user, clone(user))
```
