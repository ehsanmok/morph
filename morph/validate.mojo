"""Recursive structural validation with fluent ``Validator`` and dot/bracket paths.

Provides both:
1. A composable ``Validatable`` trait + ``Validator`` context that automatically
   walks nested structs, ``Optional[T]``, ``List[T]``, and ``Dict[String, V]``
   while maintaining accurate field paths (e.g. ``server.endpoints[1].port``).
2. Standalone ``check_*`` functions for quick ad-hoc field validation.

Usage::

    from morph.validate import Validatable, Validator, validate_or_raise

    @fieldwise_init
    struct ServerConfig(Copyable, Movable, Validatable):
        var host: String
        var port: Int

        def validate(self, mut v: Validator):
            v.check_non_empty("host", self.host)
            v.check_range("port", self.port, 1, 65535)

    validate_or_raise(cfg)
"""

from std.collections import Dict, List, Optional
from std.builtin.rebind import downcast, rebind

from morph.reflect import (
    is_private_name,
    is_struct_type,
)


# ===========================================================================
# ValidationError
# ===========================================================================


@fieldwise_init
struct ValidationError(Copyable, Movable, Writable):
    """One validation failure for a named field path."""

    var field: String
    var message: String

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.field, ": ", self.message)


# ===========================================================================
# Fluent Validator Context
# ===========================================================================


struct Validator(Movable):
    """Accumulates ``ValidationError`` items with automatic nested field pathing."""

    var errors: List[ValidationError]
    var path_stack: List[String]

    def __init__(out self):
        self.errors = List[ValidationError]()
        self.path_stack = List[String]()

    def push_field(mut self, name: String):
        """Push a struct field or dict key onto the active path."""
        self.path_stack.append(name)

    def push_index(mut self, index: Int):
        """Push a sequence index ``[i]`` onto the active path."""
        self.path_stack.append("[" + String(index) + "]")

    def pop_path(mut self):
        """Pop the most recent path segment."""
        if len(self.path_stack) > 0:
            _ = self.path_stack.pop()

    def _qualify(self, field: String) -> String:
        var full = String("")
        for i in range(len(self.path_stack)):
            ref seg = self.path_stack[i]
            if i > 0 and not seg.startswith("["):
                full += "."
            full += seg
        if field.byte_length() > 0:
            if full.byte_length() > 0 and not field.startswith("["):
                full += "."
            full += field
        return full^

    def add_error(mut self, field: String, message: String):
        """Record an error on ``field`` (prefixed with active nested path)."""
        self.errors.append(
            ValidationError(field=self._qualify(field), message=message)
        )

    def check(mut self, field: String, condition: Bool, message: String):
        """Record an error when ``condition`` is ``False``."""
        if not condition:
            self.add_error(field, message)

    def check_min(mut self, field: String, value: Int, minimum: Int):
        if value < minimum:
            self.add_error(
                field,
                "must be >= " + String(minimum) + ", got " + String(value),
            )

    def check_max(mut self, field: String, value: Int, maximum: Int):
        if value > maximum:
            self.add_error(
                field,
                "must be <= " + String(maximum) + ", got " + String(value),
            )

    def check_range(
        mut self, field: String, value: Int, minimum: Int, maximum: Int
    ):
        if value < minimum or value > maximum:
            self.add_error(
                field,
                "must be in ["
                + String(minimum)
                + ", "
                + String(maximum)
                + "], got "
                + String(value),
            )

    def check_min_float(
        mut self, field: String, value: Float64, minimum: Float64
    ):
        if value < minimum:
            self.add_error(
                field,
                "must be >= " + String(minimum) + ", got " + String(value),
            )

    def check_max_float(
        mut self, field: String, value: Float64, maximum: Float64
    ):
        if value > maximum:
            self.add_error(
                field,
                "must be <= " + String(maximum) + ", got " + String(value),
            )

    def check_non_empty(mut self, field: String, value: String):
        if value.byte_length() == 0:
            self.add_error(field, "must not be empty")

    def check_min_length(mut self, field: String, value: String, min_len: Int):
        if value.byte_length() < min_len:
            self.add_error(
                field,
                "length must be >= "
                + String(min_len)
                + ", got "
                + String(value.byte_length()),
            )

    def check_max_length(mut self, field: String, value: String, max_len: Int):
        if value.byte_length() > max_len:
            self.add_error(
                field,
                "length must be <= "
                + String(max_len)
                + ", got "
                + String(value.byte_length()),
            )

    def check_starts_with(
        mut self, field: String, value: String, prefix: String
    ):
        if not value.startswith(prefix):
            self.add_error(field, "must start with '" + prefix + "'")

    def check_ends_with(
        mut self, field: String, value: String, suffix: String
    ):
        if not value.endswith(suffix):
            self.add_error(field, "must end with '" + suffix + "'")

    def check_contains(
        mut self, field: String, value: String, substring: String
    ):
        if substring not in value:
            self.add_error(field, "must contain '" + substring + "'")

    def check_ascii(mut self, field: String, value: String):
        var b = value.as_bytes()
        for i in range(len(b)):
            if b[i] >= 0x80:
                self.add_error(field, "must contain only ASCII characters")
                return

    def check_email(mut self, field: String, value: String):
        if not _is_valid_email(value):
            self.add_error(field, "must be a valid email address, got '" + value + "'")

    def check_url(mut self, field: String, value: String):
        if not _is_valid_url(value):
            self.add_error(field, "must be a valid http(s) URL, got '" + value + "'")

    def check_one_of(
        mut self, field: String, value: String, allowed: List[String]
    ):
        var err = check_one_of(value, allowed, field)
        if err:
            self.add_error(field, err.value().message)

    def is_ok(self) -> Bool:
        return len(self.errors) == 0

    def raise_if_errors(self) raises:
        raise_if_errors(self.errors)

    def into_errors(deinit self) -> List[ValidationError]:
        return self.errors^


# ===========================================================================
# Validatable Trait & Recursive Structural Walker
# ===========================================================================


trait Validatable:
    """Implement on structs to participate in recursive ``validate[T](val)``."""

    def validate(self, mut v: Validator):
        ...


trait _ValidateWalk:
    def _walk_validate(self, mut v: Validator):
        ...


__extension Optional(_ValidateWalk):
    def _walk_validate(self, mut v: Validator):
        if self:
            _validate_recursive[Self.T](self.value(), v)


__extension List(_ValidateWalk):
    def _walk_validate(self, mut v: Validator):
        for i in range(len(self)):
            v.push_index(i)
            _validate_recursive[Self.T](self[i], v)
            v.pop_path()


__extension Dict(_ValidateWalk):
    def _walk_validate(self, mut v: Validator):
        comptime if Self.K == String:
            for entry in self.items():
                v.push_field(rebind[String](entry.key))
                _validate_recursive[Self.V](entry.value, v)
                v.pop_path()


def _validate_recursive[T: AnyType](value: T, mut v: Validator):
    comptime if conforms_to(T, Validatable):
        rebind[downcast[T, Validatable]](value).validate(v)

    comptime if conforms_to(T, _ValidateWalk):
        rebind[downcast[T, _ValidateWalk]](value)._walk_validate(v)
    elif is_struct_type[T]():
        comptime count = reflect[T].field_count()
        comptime names = reflect[T].field_names()
        comptime types = reflect[T].field_types()
        comptime for i in range(count):
            comptime fname = names[i]
            comptime ft = types[i]
            comptime if not is_private_name[fname]():
                comptime if conforms_to(ft, Validatable) or conforms_to(
                    ft, _ValidateWalk
                ) or is_struct_type[ft]():
                    v.push_field(String(fname))
                    ref field = reflect[T].field_ref[i](value)
                    _validate_recursive[ft](rebind[ft](field), v)
                    v.pop_path()


def validate[T: AnyType](value: T) -> List[ValidationError]:
    """Recursively validate ``value`` and all nested structs/containers.

    Returns a list of ``ValidationError`` items with full dot/bracket field paths.
    """
    var v = Validator()
    _validate_recursive[T](value, v)
    return v^.into_errors()


def validate_or_raise[T: AnyType](value: T) raises:
    """Recursively validate ``value`` and raise an ``Error`` listing all failures."""
    var errs = validate[T](value)
    raise_if_errors(errs)


# ===========================================================================
# Format predicates
# ===========================================================================


def _is_valid_email(s: String) -> Bool:
    var b = s.as_bytes()
    var n = len(b)
    if n < 3:
        return False
    var at = -1
    for i in range(n):
        var c = b[i]
        if c <= 0x20 or c >= 0x7F:
            return False
        if c == 0x40:  # '@'
            if at >= 0:
                return False
            at = i
    if at <= 0 or at >= n - 2:
        return False
    var dot = -1
    for i in range(at + 1, n):
        if b[i] == 0x2E:  # '.'
            dot = i
    return dot > at + 1 and dot < n - 1


def _is_valid_url(s: String) -> Bool:
    if s.startswith("https://"):
        return s.byte_length() > 8 and " " not in s
    if s.startswith("http://"):
        return s.byte_length() > 7 and " " not in s
    return False


# ===========================================================================
# Standalone validator functions
# ===========================================================================


def check_min(
    value: Int, minimum: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``value >= minimum``."""
    if value < minimum:
        return ValidationError(
            field=field_name,
            message="must be >= " + String(minimum) + ", got " + String(value),
        )
    return None


def check_max(
    value: Int, maximum: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``value <= maximum``."""
    if value > maximum:
        return ValidationError(
            field=field_name,
            message="must be <= " + String(maximum) + ", got " + String(value),
        )
    return None


def check_range(
    value: Int, minimum: Int, maximum: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``minimum <= value <= maximum``."""
    if value < minimum or value > maximum:
        return ValidationError(
            field=field_name,
            message="must be in ["
            + String(minimum)
            + ", "
            + String(maximum)
            + "], got "
            + String(value),
        )
    return None


def check_min_float(
    value: Float64, minimum: Float64, field_name: String
) -> Optional[ValidationError]:
    """Check float ``value >= minimum``."""
    if value < minimum:
        return ValidationError(
            field=field_name,
            message="must be >= " + String(minimum) + ", got " + String(value),
        )
    return None


def check_max_float(
    value: Float64, maximum: Float64, field_name: String
) -> Optional[ValidationError]:
    """Check float ``value <= maximum``."""
    if value > maximum:
        return ValidationError(
            field=field_name,
            message="must be <= " + String(maximum) + ", got " + String(value),
        )
    return None


def check_exclusive_min(
    value: Int, minimum: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``value > minimum`` (exclusive)."""
    if value <= minimum:
        return ValidationError(
            field=field_name,
            message="must be > " + String(minimum) + ", got " + String(value),
        )
    return None


def check_exclusive_max(
    value: Int, maximum: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``value < maximum`` (exclusive)."""
    if value >= maximum:
        return ValidationError(
            field=field_name,
            message="must be < " + String(maximum) + ", got " + String(value),
        )
    return None


def check_exclusive_min_float(
    value: Float64, minimum: Float64, field_name: String
) -> Optional[ValidationError]:
    """Check float ``value > minimum`` (exclusive)."""
    if value <= minimum:
        return ValidationError(
            field=field_name,
            message="must be > " + String(minimum) + ", got " + String(value),
        )
    return None


def check_exclusive_max_float(
    value: Float64, maximum: Float64, field_name: String
) -> Optional[ValidationError]:
    """Check float ``value < maximum`` (exclusive)."""
    if value >= maximum:
        return ValidationError(
            field=field_name,
            message="must be < " + String(maximum) + ", got " + String(value),
        )
    return None


def check_non_empty(
    value: String, field_name: String
) -> Optional[ValidationError]:
    """Check string is non-empty."""
    if value.byte_length() == 0:
        return ValidationError(
            field=field_name,
            message="must not be empty",
        )
    return None


def check_min_length(
    value: String, min_len: Int, field_name: String
) -> Optional[ValidationError]:
    """Check string byte length ``>= min_len``."""
    if value.byte_length() < min_len:
        return ValidationError(
            field=field_name,
            message="length must be >= "
            + String(min_len)
            + ", got "
            + String(value.byte_length()),
        )
    return None


def check_max_length(
    value: String, max_len: Int, field_name: String
) -> Optional[ValidationError]:
    """Check string byte length ``<= max_len``."""
    if value.byte_length() > max_len:
        return ValidationError(
            field=field_name,
            message="length must be <= "
            + String(max_len)
            + ", got "
            + String(value.byte_length()),
        )
    return None


def check_equal(
    value: Int, expected: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``value == expected``."""
    if value != expected:
        return ValidationError(
            field=field_name,
            message="must equal " + String(expected) + ", got " + String(value),
        )
    return None


def check_not_equal(
    value: Int, forbidden: Int, field_name: String
) -> Optional[ValidationError]:
    """Check ``value != forbidden``."""
    if value == forbidden:
        return ValidationError(
            field=field_name,
            message="must not equal " + String(forbidden),
        )
    return None


def check_one_of(
    value: String, allowed: List[String], field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` is one of the allowed strings."""
    for i in range(len(allowed)):
        if value == allowed[i]:
            return None
    var msg = String("must be one of [")
    for i in range(len(allowed)):
        if i > 0:
            msg += ", "
        msg += "'" + allowed[i] + "'"
    msg += "], got '" + value + "'"
    return ValidationError(field=field_name, message=msg)


def check_email(
    value: String, field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` looks like a valid email address."""
    if not _is_valid_email(value):
        return ValidationError(
            field=field_name,
            message="must be a valid email address, got '" + value + "'",
        )
    return None


def check_url(
    value: String, field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` is a valid ``http://`` or ``https://`` URL."""
    if not _is_valid_url(value):
        return ValidationError(
            field=field_name,
            message="must be a valid http(s) URL, got '" + value + "'",
        )
    return None


def check_starts_with(
    value: String, prefix: String, field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` starts with ``prefix``."""
    if not value.startswith(prefix):
        return ValidationError(
            field=field_name,
            message="must start with '" + prefix + "'",
        )
    return None


def check_ends_with(
    value: String, suffix: String, field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` ends with ``suffix``."""
    if not value.endswith(suffix):
        return ValidationError(
            field=field_name,
            message="must end with '" + suffix + "'",
        )
    return None


def check_contains(
    value: String, substring: String, field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` contains ``substring``."""
    if substring not in value:
        return ValidationError(
            field=field_name,
            message="must contain '" + substring + "'",
        )
    return None


def check_ascii(
    value: String, field_name: String
) -> Optional[ValidationError]:
    """Check ``value`` contains only 7-bit ASCII bytes."""
    var b = value.as_bytes()
    for i in range(len(b)):
        if b[i] >= 0x80:
            return ValidationError(
                field=field_name,
                message="must contain only ASCII characters",
            )
    return None


# ===========================================================================
# Validation result helpers
# ===========================================================================


def raise_if_errors(errors: List[ValidationError]) raises:
    """Raise an ``Error`` with all formatted validation messages if any exist."""
    if len(errors) == 0:
        return

    var msg = String("Validation failed (")
    msg += String(len(errors)) + " error"
    if len(errors) > 1:
        msg += "s"
    msg += "):\n"
    for i in range(len(errors)):
        msg += "  - " + errors[i].field + ": " + errors[i].message
        if i < len(errors) - 1:
            msg += "\n"
    raise Error(msg)
