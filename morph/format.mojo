"""Pluggable format backend trait and file I/O helpers.

Defines `FormatBackend` for custom serialization formats plus extension-based
format detection (`detect_format`) and binary/text file helpers.
"""

from std.collections import List
from morph.reflect import MorphBase


trait FormatBackend:
    """Trait for pluggable serialization format backends."""

    def encode_bytes[T: AnyType](self, value: T) raises -> List[UInt8]:
        """Encode a value of type `T` to raw format bytes."""
        ...

    def decode_bytes[T: MorphBase](self, data: Span[UInt8, _]) raises -> T:
        """Decode raw format bytes into a value of type `T`."""
        ...

    def file_extension(self) -> String:
        """Return the canonical lowercase extension without dot (e.g., `'json'`)."""
        ...

    def mime_type(self) -> String:
        """Return the MIME media type (e.g., `'application/json'`)."""
        ...


def detect_format(path: String) raises -> String:
    """Infer a canonical morph format name from a file path extension.

    Recognizes `.json`, `.ndjson` / `.jsonl`, `.toml`, `.yaml` / `.yml`,
    `.csv`, `.tsv`, `.msgpack` / `.mpk`, `.cbor`, and `.env`.

    Args:
        path: File path or filename.

    Returns:
        Canonical format identifier (`"json"`, `"ndjson"`, `"toml"`,
        `"yaml"`, `"csv"`, `"tsv"`, `"msgpack"`, `"cbor"`, or `"env"`).

    Raises:
        Error: If the extension is missing or unsupported.
    """
    var b = path.as_bytes()
    var n = len(b)
    var dot = -1
    var i = n - 1
    while i >= 0:
        if b[i] == 0x2E:  # .
            dot = i
            break
        if b[i] == 0x2F or b[i] == 0x5C:  # / or \
            break
        i -= 1

    if dot < 0:
        raise Error("cannot detect format from path without extension: " + path)

    var ext_bytes = List[UInt8](capacity=n - dot - 1)
    for j in range(dot + 1, n):
        var c = b[j]
        if c >= 0x41 and c <= 0x5A:
            c += 32
        ext_bytes.append(c)
    var ext = String(unsafe_from_utf8=ext_bytes)

    if ext == "json":
        return "json"
    if ext == "ndjson" or ext == "jsonl":
        return "ndjson"
    if ext == "toml":
        return "toml"
    if ext == "yaml" or ext == "yml":
        return "yaml"
    if ext == "csv":
        return "csv"
    if ext == "tsv":
        return "tsv"
    if ext == "msgpack" or ext == "mpk":
        return "msgpack"
    if ext == "cbor":
        return "cbor"
    if ext == "env":
        return "env"
    raise Error("unsupported format extension '." + ext + "' in path: " + path)


def read_file_bytes(path: String) raises -> List[UInt8]:
    """Read an entire file into a `List[UInt8]`."""
    with open(path, "r") as f:
        return f.read_bytes()


def write_file_bytes(path: String, data: Span[UInt8, _]) raises:
    """Write raw bytes to a file, replacing any existing content."""
    with open(path, "w") as f:
        f.write_bytes(data)


def read_file_text(path: String) raises -> String:
    """Read an entire UTF-8 text file into a `String`."""
    with open(path, "r") as f:
        return f.read()


def write_file_text(path: String, text: String) raises:
    """Write a UTF-8 `String` to a file, replacing any existing content."""
    with open(path, "w") as f:
        f.write(text)
