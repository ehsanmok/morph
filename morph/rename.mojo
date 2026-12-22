"""Compile-time and runtime field renaming strategies.

Converts Mojo ``snake_case`` struct field names to any target convention at
compile time (``comptime``) with zero runtime allocation, or at runtime for
dynamic keys.

Supported strategies:
- ``"none"`` / ``"snake_case"``: identity
- ``"camelCase"``: ``first_name`` -> ``firstName``
- ``"PascalCase"``: ``first_name`` -> ``FirstName``
- ``"SCREAMING_SNAKE_CASE"`` / ``"SCREAMING_SNAKE"``: ``first_name`` -> ``FIRST_NAME``
- ``"kebab-case"``: ``first_name`` -> ``first-name``
- ``"SCREAMING-KEBAB-CASE"``: ``first_name`` -> ``FIRST-NAME``
"""

comptime _A: Int = 0x41
comptime _Z: Int = 0x5A
comptime _a: Int = 0x61
comptime _z: Int = 0x7A
comptime _UNDERSCORE: UInt8 = 0x5F
comptime _HYPHEN: UInt8 = 0x2D


@always_inline
def _is_upper(b: UInt8) -> Bool:
    return Int(b) >= _A and Int(b) <= _Z


@always_inline
def _is_lower(b: UInt8) -> Bool:
    return Int(b) >= _a and Int(b) <= _z


@always_inline
def _to_upper_byte(b: UInt8) -> UInt8:
    if _is_lower(b):
        return b - 32
    return b


@always_inline
def _to_lower_byte(b: UInt8) -> UInt8:
    if _is_upper(b):
        return b + 32
    return b


def snake_to_camel(name: String) -> String:
    """Convert ``snake_case`` to ``camelCase`` (usable at ``comptime`` or runtime).

    Args:
        name: A ``snake_case`` identifier.

    Returns:
        The ``camelCase`` equivalent.
    """
    var bytes = name.as_bytes()
    var out = List[UInt8](capacity=len(bytes))
    var cap_next = False
    for i in range(len(bytes)):
        var b = bytes[i]
        if b == _UNDERSCORE:
            cap_next = True
        elif cap_next:
            out.append(_to_upper_byte(b))
            cap_next = False
        else:
            out.append(b)
    return String(unsafe_from_utf8=out)


def camel_to_snake(name: String) -> String:
    """Convert ``camelCase`` or ``PascalCase`` to ``snake_case``.

    Args:
        name: A ``camelCase`` or ``PascalCase`` identifier.

    Returns:
        The ``snake_case`` equivalent.
    """
    var bytes = name.as_bytes()
    var out = List[UInt8](capacity=len(bytes) + 4)
    for i in range(len(bytes)):
        var b = bytes[i]
        if _is_upper(b):
            if len(out) > 0:
                out.append(_UNDERSCORE)
            out.append(_to_lower_byte(b))
        else:
            out.append(b)
    return String(unsafe_from_utf8=out)


def snake_to_pascal(name: String) -> String:
    """Convert ``snake_case`` to ``PascalCase`` (usable at ``comptime`` or runtime).

    Args:
        name: A ``snake_case`` identifier.

    Returns:
        The ``PascalCase`` equivalent.
    """
    var bytes = name.as_bytes()
    var out = List[UInt8](capacity=len(bytes))
    var cap_next = True
    for i in range(len(bytes)):
        var b = bytes[i]
        if b == _UNDERSCORE:
            cap_next = True
        elif cap_next:
            out.append(_to_upper_byte(b))
            cap_next = False
        else:
            out.append(b)
    return String(unsafe_from_utf8=out)


def snake_to_screaming(name: String) -> String:
    """Convert ``snake_case`` to ``SCREAMING_SNAKE_CASE``.

    Args:
        name: A ``snake_case`` identifier.

    Returns:
        The ``SCREAMING_SNAKE_CASE`` equivalent.
    """
    var bytes = name.as_bytes()
    var out = List[UInt8](capacity=len(bytes))
    for i in range(len(bytes)):
        out.append(_to_upper_byte(bytes[i]))
    return String(unsafe_from_utf8=out)


def snake_to_kebab(name: String) -> String:
    """Convert ``snake_case`` to ``kebab-case``.

    Args:
        name: A ``snake_case`` identifier.

    Returns:
        The ``kebab-case`` equivalent.
    """
    var bytes = name.as_bytes()
    var out = List[UInt8](capacity=len(bytes))
    for i in range(len(bytes)):
        var b = bytes[i]
        out.append(_HYPHEN if b == _UNDERSCORE else b)
    return String(unsafe_from_utf8=out)


def snake_to_screaming_kebab(name: String) -> String:
    """Convert ``snake_case`` to ``SCREAMING-KEBAB-CASE``.

    Args:
        name: A ``snake_case`` identifier.

    Returns:
        The ``SCREAMING-KEBAB-CASE`` equivalent.
    """
    var bytes = name.as_bytes()
    var out = List[UInt8](capacity=len(bytes))
    for i in range(len(bytes)):
        var b = bytes[i]
        out.append(_HYPHEN if b == _UNDERSCORE else _to_upper_byte(b))
    return String(unsafe_from_utf8=out)


def apply_rename(name: String, strategy: String) raises -> String:
    """Apply a named renaming strategy to ``name`` at runtime.

    Args:
        name: The original field name.
        strategy: One of ``"none"``, ``"snake_case"``, ``"camelCase"``,
            ``"PascalCase"``, ``"SCREAMING_SNAKE_CASE"``, ``"SCREAMING_SNAKE"``,
            ``"kebab-case"``, or ``"SCREAMING-KEBAB-CASE"``.

    Returns:
        The transformed field name.

    Raises:
        Error: If ``strategy`` is not recognized.
    """
    if strategy == "none" or strategy == "snake_case":
        return name
    if strategy == "camelCase":
        return snake_to_camel(name)
    if strategy == "PascalCase":
        return snake_to_pascal(name)
    if strategy == "SCREAMING_SNAKE_CASE" or strategy == "SCREAMING_SNAKE":
        return snake_to_screaming(name)
    if strategy == "kebab-case":
        return snake_to_kebab(name)
    if strategy == "SCREAMING-KEBAB-CASE":
        return snake_to_screaming_kebab(name)
    raise Error("Unknown rename strategy: " + strategy)


def _rename_comptime_impl[
    name: StaticString, strategy: StaticString
]() -> String:
    comptime if strategy == "none" or strategy == "snake_case":
        return String(name)
    elif strategy == "camelCase":
        return snake_to_camel(String(name))
    elif strategy == "PascalCase":
        return snake_to_pascal(String(name))
    elif strategy == "SCREAMING_SNAKE_CASE" or strategy == "SCREAMING_SNAKE":
        return snake_to_screaming(String(name))
    elif strategy == "kebab-case":
        return snake_to_kebab(String(name))
    elif strategy == "SCREAMING-KEBAB-CASE":
        return snake_to_screaming_kebab(String(name))
    else:
        comptime assert False, (
            "morph: unknown rename strategy '" + strategy + "'"
        )


comptime comptime_rename[
    name: StaticString, strategy: StaticString
] = StaticString(_rename_comptime_impl[name, strategy]())
"""Compile-time renamed key as a `.rodata` `StaticString` (zero runtime cost)."""
