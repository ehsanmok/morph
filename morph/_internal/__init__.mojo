"""Internal high-performance byte-level I/O and reflection primitives.

This package is private to `morph` and hidden from public API docs.
"""

from .writer import ByteWriter, needs_json_escape
from .reader import ByteReader, KeySpan, DEFAULT_MAX_DEPTH, unescape_json_span
from .bitmask import FieldMask, destroy_written
