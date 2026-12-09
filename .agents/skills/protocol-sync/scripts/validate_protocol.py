#!/usr/bin/env python3
"""Zero-dependency validator for Macro Deck v1 protocol schemas, fixtures, and Swift/Dart sync.

Checks:
  1. Valid JSON syntax for all files under protocol/schema/v1/ and protocol/fixtures/ (including compat/).
  2. Static $ref integrity across all schema files (including messages.schema.json and unused $defs)
     plus cross-schema enum consistency (e.g. haptic.preview.profile vs widget.haptic.profile).
  3. Structural validation of protocol/fixtures/*.json against profile.schema.json, plus validation
     of known wire-message objects embedded in protocol/fixtures/compat/*.json against messages.schema.json.
  4. Grid geometry invariants: unique widget IDs, positive spans, bounds within grid, no overlapping cells.
  5. Host-verified semantic checks on profile fixtures:
     - Binding keys match ActionExecutor.swift dispatch keys
     - Action required fields match ActionExecutor.swift runtime expectations
     - Slider config min < max
     - matchRules.windowTitleRegex compiles as valid regex
  6. Cross-repo drift warnings (exit non-zero with --strict):
     - Fixture files missing from MacroDeckCoreTests.swift expectedFiles or widget_test.dart fixture test
     - Icon tokens used in fixtures that are not mapped in icon_mapper.dart (comment-safe)
     - switchProfile bindings referencing unknown fixture profile IDs
     - Enum wire-value drift between schemas, DeckModels.swift, and deck_models.dart
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from pathlib import Path
from typing import Any

# Exact binding keys dispatched by apps/macos/Sources/MacroDeckCore/Actions/ActionExecutor.swift
VALID_BINDING_KEYS = frozenset(
    {
        "press",
        "release",
        "longPress",
        "centerPress",
        "centerRelease",
        "valueChange",
        "turnCW",
        "turnCCW",
    }
)

# Forward-compatibility sentinel allowed in Swift/Dart enums (e.g. PR #3 tolerant decoding)
ALLOWED_COMPAT_ENUM_SENTINELS = frozenset({"unknown"})

_BLOCK_COMMENT_RE = re.compile(r"/\*.*?\*/", re.DOTALL)
_LINE_COMMENT_RE = re.compile(r"//[^\n]*")


def strip_c_comments(text: str) -> str:
    """Strip // and /* ... */ comments while preserving string literals."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch in ('"', "'"):
            quote = ch
            out.append(ch)
            i += 1
            while i < n:
                c = text[i]
                out.append(c)
                if c == "\\" and i + 1 < n:
                    out.append(text[i + 1])
                    i += 2
                    continue
                i += 1
                if c == quote:
                    break
        elif ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i = min(i + 2, n)
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def find_repo_root(start: Path) -> Path:
    for candidate in [start, *start.parents]:
        if (candidate / "protocol" / "schema" / "v1" / "profile.schema.json").is_file():
            return candidate
    raise FileNotFoundError("Could not locate repo root containing protocol/schema/v1/profile.schema.json")


def _reject_json_constant(token: str) -> Any:
    raise ValueError(f"non-standard JSON constant {token!r}")


def load_json_object(path: Path, rel: str, errors: list[str]) -> dict[str, Any] | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"), parse_constant=_reject_json_constant)
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        errors.append(f"{rel}: unreadable or invalid JSON ({exc})")
        return None
    if not isinstance(data, dict):
        errors.append(f"{rel}: top-level JSON must be an object")
        return None
    return data


def read_text_safe(path: Path) -> str | None:
    if not path.is_file():
        return None
    try:
        return path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def resolve_ref(
    schemas: dict[str, dict[str, Any]],
    current_schema_name: str,
    ref: str,
) -> tuple[dict[str, Any], str]:
    file_part, sep, pointer = ref.partition("#")
    if sep:
        target_name = file_part if file_part else current_schema_name
    elif ref in schemas:
        target_name = ref
        pointer = ""
    else:
        raise ValueError(f"Unsupported external $ref: {ref}")

    if target_name not in schemas:
        raise ValueError(f"Unknown schema file in $ref: {target_name}")

    node: Any = schemas[target_name]
    if pointer:
        if not pointer.startswith("/"):
            raise ValueError(f"Unsupported JSON pointer: {ref}")
        for raw_part in pointer[1:].split("/"):
            part = raw_part.replace("~1", "/").replace("~0", "~")
            node = node[part]

    if not isinstance(node, dict):
        raise ValueError(f"$ref did not resolve to object: {ref}")
    return node, target_name


def is_number(val: Any) -> bool:
    if isinstance(val, bool):
        return False
    if isinstance(val, int):
        return True
    if isinstance(val, float):
        return math.isfinite(val)
    return False


def as_int(val: Any) -> int | None:
    if isinstance(val, bool):
        return None
    if isinstance(val, int):
        return val
    if isinstance(val, float) and math.isfinite(val) and val.is_integer():
        return int(val)
    return None


def is_int(val: Any) -> bool:
    return as_int(val) is not None


def json_equal(a: Any, b: Any) -> bool:
    """JSON Schema equality: bools are distinct from ints; integral floats equal ints."""
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    if is_number(a) and is_number(b):
        return a == b
    if type(a) is not type(b):
        return False
    if isinstance(a, list):
        return len(a) == len(b) and all(json_equal(x, y) for x, y in zip(a, b))
    if isinstance(a, dict):
        return a.keys() == b.keys() and all(json_equal(a[k], b[k]) for k in a)
    return a == b


def _normalize_for_uniqueness(val: Any) -> Any:
    if isinstance(val, bool):
        return ("bool", val)
    if is_int(val):
        return ("num", as_int(val))
    if isinstance(val, float):
        return ("num", val)
    if isinstance(val, list):
        return ("list", [_normalize_for_uniqueness(x) for x in val])
    if isinstance(val, dict):
        return ("dict", {k: _normalize_for_uniqueness(v) for k, v in sorted(val.items())})
    return (type(val).__name__, val)


def _matches_type(value: Any, expected_type: str) -> bool:
    if expected_type == "object":
        return isinstance(value, dict)
    if expected_type == "array":
        return isinstance(value, list)
    if expected_type == "string":
        return isinstance(value, str)
    if expected_type == "integer":
        return is_int(value)
    if expected_type == "number":
        return is_number(value)
    if expected_type == "boolean":
        return isinstance(value, bool)
    if expected_type == "null":
        return value is None
    return True


_SINGLE_SUBSCHEMA_KEYWORDS = frozenset(
    {
        "additionalProperties",
        "items",
        "additionalItems",
        "contains",
        "propertyNames",
        "not",
        "if",
        "then",
        "else",
        "unevaluatedItems",
        "unevaluatedProperties",
        "contentSchema",
    }
)
_LIST_SUBSCHEMA_KEYWORDS = frozenset({"allOf", "anyOf", "oneOf", "prefixItems"})
_MAP_SUBSCHEMA_KEYWORDS = frozenset(
    {"$defs", "definitions", "properties", "patternProperties", "dependentSchemas"}
)


def validate_schema_refs(schemas: dict[str, dict[str, Any]], errors: list[str]) -> None:
    """Walk schema-valued keywords across all schema documents and verify every $ref resolves."""

    def _walk_schema(node: Any, schema_name: str, loc: str) -> None:
        if not isinstance(node, dict):
            return
        if "$ref" in node:
            ref = node["$ref"]
            if not isinstance(ref, str):
                errors.append(f"{schema_name}{loc}: invalid non-string $ref {ref!r}")
            else:
                try:
                    resolve_ref(schemas, schema_name, ref)
                except (KeyError, ValueError, TypeError) as exc:
                    errors.append(f"{schema_name}{loc}: broken $ref {ref!r} ({exc})")

        for key, val in node.items():
            if key in _SINGLE_SUBSCHEMA_KEYWORDS:
                if isinstance(val, dict):
                    _walk_schema(val, schema_name, f"{loc}.{key}")
            elif key in _LIST_SUBSCHEMA_KEYWORDS:
                if isinstance(val, list):
                    for idx, item in enumerate(val):
                        if isinstance(item, dict):
                            _walk_schema(item, schema_name, f"{loc}.{key}[{idx}]")
            elif key in _MAP_SUBSCHEMA_KEYWORDS:
                if isinstance(val, dict):
                    for sub_key, sub_val in val.items():
                        if isinstance(sub_val, dict):
                            _walk_schema(sub_val, schema_name, f"{loc}.{key}.{sub_key}")

    for name, doc in sorted(schemas.items()):
        _walk_schema(doc, name, "")


def validate_against_schema(
    value: Any,
    schema: dict[str, Any],
    schemas: dict[str, dict[str, Any]],
    current_schema_name: str,
    path: str,
    errors: list[str],
    seen_refs: frozenset[str] = frozenset(),
) -> None:
    if "$ref" in schema:
        ref = schema["$ref"]
        if not isinstance(ref, str):
            errors.append(f"{path}: invalid non-string $ref {ref!r}")
            return
        ref_key = f"{current_schema_name}:{ref}"
        if ref_key in seen_refs:
            errors.append(f"{path}: cyclic schema $ref {ref!r}")
            return
        try:
            resolved, target_name = resolve_ref(schemas, current_schema_name, ref)
        except (KeyError, ValueError, TypeError) as exc:
            errors.append(f"{path}: broken schema $ref {ref!r} ({exc})")
            return
        validate_against_schema(
            value, resolved, schemas, target_name, path, errors, seen_refs | {ref_key}
        )
        siblings = {k: v for k, v in schema.items() if k != "$ref"}
        if siblings:
            validate_against_schema(
                value, siblings, schemas, current_schema_name, path, errors, seen_refs | {ref_key}
            )
        return

    for subschema in schema.get("allOf", []):
        if isinstance(subschema, dict):
            validate_against_schema(value, subschema, schemas, current_schema_name, path, errors, seen_refs)

    for kw in ("anyOf", "oneOf"):
        branches = schema.get(kw)
        if isinstance(branches, list):
            matches = 0
            for branch in branches:
                if not isinstance(branch, dict):
                    continue
                branch_errors: list[str] = []
                validate_against_schema(value, branch, schemas, current_schema_name, path, branch_errors, seen_refs)
                if not branch_errors:
                    matches += 1
            if kw == "anyOf" and matches == 0:
                errors.append(f"{path}: value does not match any branch in anyOf")
            elif kw == "oneOf" and matches != 1:
                errors.append(f"{path}: value matched {matches} branches in oneOf (expected exactly 1)")

    not_schema = schema.get("not")
    if isinstance(not_schema, dict):
        not_errors: list[str] = []
        validate_against_schema(value, not_schema, schemas, current_schema_name, path, not_errors, seen_refs)
        if not not_errors:
            errors.append(f"{path}: value must not match 'not' subschema")

    expected_type = schema.get("type")
    if isinstance(expected_type, str):
        if not _matches_type(value, expected_type):
            errors.append(f"{path}: expected {expected_type}, got {type(value).__name__}")
            return
    elif isinstance(expected_type, list):
        type_names = [t for t in expected_type if isinstance(t, str)]
        if type_names and not any(_matches_type(value, t) for t in type_names):
            errors.append(f"{path}: expected one of {type_names}, got {type(value).__name__}")
            return

    if isinstance(value, dict):
        if "minProperties" in schema and len(value) < schema["minProperties"]:
            errors.append(f"{path}: object properties {len(value)} < minProperties {schema['minProperties']}")
        if "maxProperties" in schema and len(value) > schema["maxProperties"]:
            errors.append(f"{path}: object properties {len(value)} > maxProperties {schema['maxProperties']}")
        prop_names_schema = schema.get("propertyNames")
        if isinstance(prop_names_schema, dict):
            for key in value:
                validate_against_schema(
                    key, prop_names_schema, schemas, current_schema_name, f"{path}.<key:{key}>", errors, frozenset()
                )
        for req in schema.get("required", []):
            if req not in value:
                errors.append(f"{path}: missing required property '{req}'")
        props = schema.get("properties", {})
        addl = schema.get("additionalProperties", True)
        for key, prop_val in value.items():
            child_path = f"{path}.{key}"
            if key in props:
                validate_against_schema(
                    prop_val, props[key], schemas, current_schema_name, child_path, errors, frozenset()
                )
            elif addl is False:
                errors.append(f"{child_path}: unexpected property (additionalProperties is false)")
            elif isinstance(addl, dict):
                validate_against_schema(
                    prop_val, addl, schemas, current_schema_name, child_path, errors, frozenset()
                )
    elif isinstance(value, list):
        if "minItems" in schema and len(value) < schema["minItems"]:
            errors.append(f"{path}: array length {len(value)} < minItems {schema['minItems']}")
        if "maxItems" in schema and len(value) > schema["maxItems"]:
            errors.append(f"{path}: array length {len(value)} > maxItems {schema['maxItems']}")
        if schema.get("uniqueItems"):
            serialized = [json.dumps(_normalize_for_uniqueness(item), sort_keys=True) for item in value]
            if len(serialized) != len(set(serialized)):
                errors.append(f"{path}: array items must be unique")
        item_schema = schema.get("items")
        if isinstance(item_schema, dict):
            for idx, item in enumerate(value):
                validate_against_schema(
                    item, item_schema, schemas, current_schema_name, f"{path}[{idx}]", errors, frozenset()
                )
    elif isinstance(value, str):
        if "minLength" in schema and len(value) < schema["minLength"]:
            errors.append(f"{path}: string length {len(value)} < minLength {schema['minLength']}")
        if "maxLength" in schema and len(value) > schema["maxLength"]:
            errors.append(f"{path}: string length {len(value)} > maxLength {schema['maxLength']}")
        if "pattern" in schema and re.search(schema["pattern"], value) is None:
            errors.append(f"{path}: '{value}' does not match pattern {schema['pattern']}")
    elif is_number(value):
        if "minimum" in schema and value < schema["minimum"]:
            errors.append(f"{path}: {value} < minimum {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            errors.append(f"{path}: {value} > maximum {schema['maximum']}")
        if "exclusiveMinimum" in schema and value <= schema["exclusiveMinimum"]:
            errors.append(f"{path}: {value} <= exclusiveMinimum {schema['exclusiveMinimum']}")
        if "exclusiveMaximum" in schema and value >= schema["exclusiveMaximum"]:
            errors.append(f"{path}: {value} >= exclusiveMaximum {schema['exclusiveMaximum']}")

    if "const" in schema and not json_equal(value, schema["const"]):
        errors.append(f"{path}: expected const {schema['const']!r}, got {value!r}")
    if "enum" in schema and not any(json_equal(value, candidate) for candidate in schema["enum"]):
        errors.append(f"{path}: {value!r} is not in enum {schema['enum']}")


def validate_grid_geometry(
    profile: dict[str, Any],
    filename: str,
    errors: list[str],
    *,
    max_columns: int = 8,
    max_rows: int = 10,
) -> None:
    grid = profile.get("grid")
    widgets = profile.get("widgets")
    if not isinstance(grid, dict) or not isinstance(widgets, list):
        return

    cols = as_int(grid.get("columns"))
    rows = as_int(grid.get("rows"))
    if (
        cols is None
        or rows is None
        or cols <= 0
        or rows <= 0
        or cols > max_columns
        or rows > max_rows
    ):
        return

    seen_ids: set[str] = set()
    occupied: dict[tuple[int, int], str] = {}

    for idx, widget in enumerate(widgets):
        if not isinstance(widget, dict):
            continue
        wid = widget.get("id", f"<widget[{idx}]>")
        if isinstance(wid, str):
            if wid in seen_ids:
                errors.append(f"{filename}: duplicate widget id '{wid}'")
            seen_ids.add(wid)

        col = as_int(widget.get("col"))
        row = as_int(widget.get("row"))
        col_span = as_int(widget.get("colSpan"))
        row_span = as_int(widget.get("rowSpan"))
        if col is None or row is None or col_span is None or row_span is None:
            continue

        if col_span <= 0 or row_span <= 0:
            errors.append(
                f"{filename}: widget '{wid}' has non-positive span (colSpan={col_span}, rowSpan={row_span})"
            )
            continue

        if col < 0 or row < 0 or col + col_span > cols or row + row_span > rows:
            errors.append(
                f"{filename}: widget '{wid}' bounds (col={col}+{col_span}, row={row}+{row_span}) "
                f"exceed grid {cols}x{rows}"
            )
            continue

        for c in range(col, col + col_span):
            for r in range(row, row + row_span):
                if (c, r) in occupied:
                    errors.append(
                        f"{filename}: widget '{wid}' overlaps '{occupied[(c, r)]}' at cell (col={c}, row={r})"
                    )
                else:
                    occupied[(c, r)] = str(wid)


def validate_icu_regex(pattern: str) -> str | None:
    """Validate a regex pattern against the ICU dialect used by NSRegularExpression.

    Translates ICU-specific constructs not natively accepted by Python's `re`
    (`(?<name>...)`, `\\k<name>`, `\\p{...}`, `\\P{...}`, `\\X`) while rejecting
    Python-only syntax (`(?P<name>...)`, `(?P=name)`) that NSRegularExpression rejects.
    Returns an error description string if invalid, or None if valid.
    """
    out: list[str] = []
    i = 0
    n = len(pattern)
    in_char_class = False

    while i < n:
        ch = pattern[i]
        if ch == "\\":
            if i + 1 >= n:
                return "trailing backslash"
            nxt = pattern[i + 1]
            if nxt == "Q":
                # ICU literal quote \Q...\E
                end_q = pattern.find("\\E", i + 2)
                literal = pattern[i + 2 :] if end_q == -1 else pattern[i + 2 : end_q]
                out.append(re.escape(literal))
                i = n if end_q == -1 else end_q + 2
                continue
            if nxt in ("p", "P"):
                if i + 2 >= n or pattern[i + 2] != "{":
                    return f"expected '{{' after \\{nxt} at position {i}"
                close = pattern.find("}", i + 3)
                if close == -1:
                    return f"unterminated \\{nxt}{{...}} property escape at position {i}"
                prop_name = pattern[i + 3 : close].strip()
                if not prop_name or not re.fullmatch(r"[A-Za-z0-9_=:\-^ ]+", prop_name):
                    return f"invalid Unicode property name {prop_name!r} at position {i}"
                out.append("a" if in_char_class else ".")
                i = close + 1
                continue
            if not in_char_class and nxt == "X":
                out.append("(?:.|\\n)")
                i += 2
                continue
            if not in_char_class and nxt == "k":
                if i + 2 >= n or pattern[i + 2] != "<":
                    return f"expected '<name>' after \\k at position {i}"
                close = pattern.find(">", i + 3)
                if close == -1:
                    return f"unterminated \\k<...> backreference at position {i}"
                name = pattern[i + 3 : close]
                if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", name):
                    return f"invalid ICU capture group name {name!r} at position {i}"
                out.append(f"(?P={name})")
                i = close + 1
                continue
            out.append(ch)
            out.append(nxt)
            i += 2
            continue

        if not in_char_class:
            if ch == "[":
                in_char_class = True
                out.append(ch)
                i += 1
                # A leading ']' or '^]' inside a character class is literal
                if i < n and pattern[i] == "^":
                    out.append("^")
                    i += 1
                if i < n and pattern[i] == "]":
                    out.append("\\]")
                    i += 1
                continue
            if ch == "(" and i + 2 < n and pattern[i + 1] == "?":
                if pattern[i + 2] == "P":
                    return f"Python-style '(?P...)' syntax at position {i} is not valid in ICU/NSRegularExpression; use '(?<name>...)'"
                if pattern[i + 2] == "<" and (i + 3 >= n or pattern[i + 3] not in ("=", "!")):
                    close = pattern.find(">", i + 3)
                    if close == -1:
                        return f"unterminated ICU named capture group at position {i}"
                    name = pattern[i + 3 : close]
                    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", name):
                        return f"invalid ICU capture group name {name!r} at position {i}"
                    out.append(f"(?P<{name}>")
                    i = close + 1
                    continue
        else:
            if ch == "]":
                in_char_class = False

        out.append(ch)
        i += 1

    if in_char_class:
        return "unterminated character set"

    translated = "".join(out)
    try:
        re.compile(translated)
    except re.error as exc:
        return str(exc)
    return None


def validate_profile_semantics(
    profile: dict[str, Any],
    rel: str,
    errors: list[str],
) -> None:
    """Validate host-verified semantic invariants beyond flat JSON Schema."""
    match_rules = profile.get("matchRules")
    if isinstance(match_rules, dict):
        regex = match_rules.get("windowTitleRegex")
        if isinstance(regex, str):
            regex_err = validate_icu_regex(regex)
            if regex_err is not None:
                errors.append(f"{rel}: matchRules.windowTitleRegex is not a valid ICU regex ({regex_err})")

    widgets = profile.get("widgets")
    if not isinstance(widgets, list):
        return

    for idx, widget in enumerate(widgets):
        if not isinstance(widget, dict):
            continue
        wid = widget.get("id", f"<widget[{idx}]>")

        config = widget.get("config")
        if isinstance(config, dict):
            min_val = config.get("min")
            max_val = config.get("max")
            if is_number(min_val) and is_number(max_val) and min_val >= max_val:
                errors.append(
                    f"{rel}: widget '{wid}' config.min ({min_val}) must be less than config.max ({max_val})"
                )

        bindings = widget.get("bindings")
        if not isinstance(bindings, dict):
            continue
        for event_key, action in bindings.items():
            if event_key not in VALID_BINDING_KEYS:
                errors.append(
                    f"{rel}: widget '{wid}' binding key '{event_key}' is not dispatched by ActionExecutor "
                    f"(expected one of {sorted(VALID_BINDING_KEYS)})"
                )
            if not isinstance(action, dict):
                continue
            atype = action.get("type")
            if atype == "hotkey":
                key = action.get("key")
                if not isinstance(key, str) or not key.strip():
                    errors.append(f"{rel}: widget '{wid}' binding '{event_key}' hotkey action requires non-empty 'key'")
            elif atype == "modifierHold":
                mods = action.get("modifiers")
                if not isinstance(mods, list) or not mods:
                    errors.append(
                        f"{rel}: widget '{wid}' binding '{event_key}' modifierHold action requires non-empty 'modifiers'"
                    )
            elif atype == "mediaKey":
                mk = action.get("mediaKey")
                if not isinstance(mk, str) or not mk.strip():
                    errors.append(f"{rel}: widget '{wid}' binding '{event_key}' mediaKey action requires 'mediaKey'")
            elif atype == "launchApp":
                bid = action.get("bundleId")
                if not isinstance(bid, str) or not bid.strip():
                    errors.append(
                        f"{rel}: widget '{wid}' binding '{event_key}' launchApp action requires non-empty 'bundleId'"
                    )
            elif atype == "switchProfile":
                pid = action.get("profileId")
                if not isinstance(pid, str) or not pid.strip():
                    errors.append(
                        f"{rel}: widget '{wid}' binding '{event_key}' switchProfile action requires non-empty 'profileId'"
                    )
            elif atype == "shellCommand":
                cmd = action.get("command")
                if not isinstance(cmd, str) or not cmd.strip():
                    errors.append(
                        f"{rel}: widget '{wid}' binding '{event_key}' shellCommand action requires non-empty 'command'"
                    )


def _known_message_branches(messages_schema: dict[str, Any]) -> dict[str, dict[str, Any]]:
    branches: dict[str, dict[str, Any]] = {}
    for branch in messages_schema.get("oneOf", []):
        if not isinstance(branch, dict):
            continue
        props = branch.get("properties")
        if not isinstance(props, dict):
            continue
        type_spec = props.get("type")
        if isinstance(type_spec, dict):
            if isinstance(type_spec.get("const"), str):
                branches[type_spec["const"]] = branch
            if isinstance(type_spec.get("enum"), list):
                for t in type_spec["enum"]:
                    if isinstance(t, str):
                        branches[t] = branch
    return branches


def validate_compat_wire_messages(
    data: dict[str, Any],
    rel: str,
    messages_schema: dict[str, Any],
    schemas: dict[str, dict[str, Any]],
    errors: list[str],
) -> None:
    """Validate known wire-message objects embedded inside compat handshake fixtures."""
    # Skip profile-shaped compat fixtures (e.g. future-unknown-widget-profile.json)
    if "schemaVersion" in data and "widgets" in data:
        return

    known_branches = _known_message_branches(messages_schema)

    def _walk(node: Any, path: str) -> None:
        if isinstance(node, dict):
            msg_type = node.get("type")
            if isinstance(msg_type, str):
                branch = known_branches.get(msg_type)
                if branch is not None:
                    validate_against_schema(
                        node, branch, schemas, "messages.schema.json", path, errors
                    )
                    return
                if "v" in node:
                    # Intentional unknown/future wire message type
                    return
            for key, val in node.items():
                _walk(val, f"{path}.{key}")
        elif isinstance(node, list):
            for idx, item in enumerate(node):
                _walk(item, f"{path}[{idx}]")

    _walk(data, rel)


def parse_mapped_icons(icon_mapper_path: Path) -> set[str] | None:
    text = read_text_safe(icon_mapper_path)
    if text is None:
        return None
    cleaned = strip_c_comments(text)
    icons: set[str] = set()
    # Supports `case 'a':`, `case "a":`, and Dart 3 `case 'a' || 'b':`
    for match in re.finditer(r"\bcase\s+([^:]+):", cleaned):
        expr = match.group(1)
        icons.update(re.findall(r"""['"]([^'"]+)['"]""", expr))
    return icons


def extract_swift_expected_files(swift_tests_text: str) -> str | None:
    cleaned = strip_c_comments(swift_tests_text)
    match = re.search(r"\blet\s+expectedFiles\b[^=]*=\s*\[([^\]]*)\]", cleaned, re.DOTALL)
    return match.group(1) if match else None


def extract_dart_fixture_list(dart_tests_text: str) -> str | None:
    cleaned = strip_c_comments(dart_tests_text)
    # Locate the shared fixture decoding test and extract its filename list literal
    test_match = re.search(
        r"""test\s*\(\s*['"][^'"]*protocol/fixtures[^'"]*['"]""",
        cleaned,
    )
    if not test_match:
        return None
    tail = cleaned[test_match.end() :]
    list_match = re.search(r"\[([^\]]*\.json[^\]]*)\]", tail, re.DOTALL)
    return list_match.group(1) if list_match else None


def _extract_brace_block(text: str, open_brace_index: int) -> str | None:
    depth = 0
    for idx in range(open_brace_index, len(text)):
        ch = text[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[open_brace_index + 1 : idx]
    return None


def parse_swift_string_enum(swift_text: str, enum_name: str) -> set[str] | None:
    cleaned = strip_c_comments(swift_text)
    match = re.search(rf"\benum\s+{re.escape(enum_name)}\s*:\s*String\b[^{{]*\{{", cleaned)
    if not match:
        return None
    body = _extract_brace_block(cleaned, match.end() - 1)
    if body is None:
        return None
    values: set[str] = set()
    # Only scan top-level statements in the enum body (skip init/computed property bodies)
    depth = 0
    for line in body.splitlines():
        if depth == 0:
            m = re.match(r"^\s*case\s+(.+)$", line)
            if m:
                clause = m.group(1).strip()
                if "=" in clause:
                    for item in clause.split(","):
                        part = item.strip()
                        raw_m = re.match(r"""^[A-Za-z_]\w*\s*=\s*"([^"]+)"$""", part)
                        if raw_m:
                            values.add(raw_m.group(1))
                        else:
                            ident_m = re.match(r"^([A-Za-z_]\w*)$", part)
                            if ident_m:
                                values.add(ident_m.group(1))
                else:
                    for item in clause.split(","):
                        ident_m = re.match(r"^\s*([A-Za-z_]\w*)\s*$", item)
                        if ident_m:
                            values.add(ident_m.group(1))
        depth += line.count("{") - line.count("}")
    return values


def parse_dart_enum(dart_text: str, enum_name: str) -> set[str] | None:
    cleaned = strip_c_comments(dart_text)
    match = re.search(rf"\benum\s+{re.escape(enum_name)}\s*\{{", cleaned)
    if not match:
        return None
    body = _extract_brace_block(cleaned, match.end() - 1)
    if body is None:
        return None
    # Enum constants appear before the first ';' (or entire body for simple enums)
    constants_section = body.split(";", 1)[0]
    values: set[str] = set()
    for raw_entry in constants_section.split(","):
        entry = raw_entry.strip()
        if not entry:
            continue
        wire_m = re.match(r"""^[A-Za-z_]\w*\s*\(\s*['"]([^'"]+)['"]\s*\)$""", entry)
        if wire_m:
            values.add(wire_m.group(1))
        else:
            ident_m = re.match(r"^([A-Za-z_]\w*)$", entry)
            if ident_m:
                values.add(ident_m.group(1))
    return values


def _schema_enum_set(schema: dict[str, Any], pointer: str) -> set[str] | None:
    node: Any = schema
    for raw_part in pointer.strip("/").split("/"):
        if isinstance(node, list):
            node = node[int(raw_part)]
        elif isinstance(node, dict):
            node = node.get(raw_part)
        else:
            return None
    if isinstance(node, list) and all(isinstance(x, str) for x in node):
        return set(node)
    return None


def _message_branch_enum(messages_schema: dict[str, Any], msg_type: str, prop: str) -> set[str] | None:
    for branch in messages_schema.get("oneOf", []):
        if not isinstance(branch, dict):
            continue
        props = branch.get("properties")
        if not isinstance(props, dict):
            continue
        type_spec = props.get("type")
        if isinstance(type_spec, dict) and type_spec.get("const") == msg_type:
            prop_spec = props.get(prop)
            if isinstance(prop_spec, dict) and isinstance(prop_spec.get("enum"), list):
                return {v for v in prop_spec["enum"] if isinstance(v, str)}
    return None


def validate_cross_schema_and_enums(
    repo_root: Path,
    profile_schema: dict[str, Any] | None,
    messages_schema: dict[str, Any] | None,
    errors: list[str],
    warnings: list[str],
) -> None:
    # Cross-schema consistency: messages haptic.preview.profile == profile widget.haptic.profile
    if profile_schema is not None and messages_schema is not None:
        prof_haptics = _schema_enum_set(profile_schema, "$defs/widget/properties/haptic/properties/profile/enum")
        msg_haptics = _message_branch_enum(messages_schema, "haptic.preview", "profile")
        if prof_haptics is not None and msg_haptics is not None and prof_haptics != msg_haptics:
            errors.append(
                f"Cross-schema drift: profile.schema.json haptic.profile {sorted(prof_haptics)} "
                f"!= messages.schema.json haptic.preview.profile {sorted(msg_haptics)}"
            )

    swift_rel = "apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift"
    dart_rel = "apps/mobile/lib/core/protocol/deck_models.dart"
    swift_text = read_text_safe(repo_root / swift_rel)
    dart_text = read_text_safe(repo_root / dart_rel)

    schema_enums: dict[str, set[str]] = {}
    if profile_schema is not None:
        for name, ptr in (
            ("DeckOrientation", "properties/grid/properties/orientation/enum"),
            ("WidgetType", "$defs/widget/properties/type/enum"),
            ("WidgetMaterial", "$defs/widget/properties/style/properties/material/enum"),
            ("HapticProfile", "$defs/widget/properties/haptic/properties/profile/enum"),
            ("SliderOrientation", "$defs/widget/properties/config/properties/orientation/enum"),
            ("ActionType", "$defs/action/properties/type/enum"),
            ("KeyModifier", "$defs/action/properties/modifiers/items/enum"),
            ("MediaKeyType", "$defs/action/properties/mediaKey/enum"),
            ("VolumeMode", "$defs/action/properties/volumeMode/enum"),
        ):
            vals = _schema_enum_set(profile_schema, ptr)
            if vals is not None:
                schema_enums[name] = vals

    if messages_schema is not None:
        for name, msg_type, prop in (
            ("ControlEventKind", "control.event", "event"),
            ("ProfileActivateReason", "profile.activate", "reason"),
            ("AuthErrorCode", "auth.error", "code"),
            ("ClientPlatform", "auth.pair", "platform"),
        ):
            vals = _message_branch_enum(messages_schema, msg_type, prop)
            if vals is not None:
                schema_enums[name] = vals

    # Check Swift enums against schema
    if swift_text is not None:
        for enum_name, expected in schema_enums.items():
            actual = parse_swift_string_enum(swift_text, enum_name)
            if actual is None:
                warnings.append(f"{swift_rel}: could not locate enum {enum_name}")
                continue
            actual_no_sentinel = actual - ALLOWED_COMPAT_ENUM_SENTINELS
            missing = sorted(expected - actual_no_sentinel)
            extra = sorted(actual_no_sentinel - expected)
            if missing or extra:
                warnings.append(
                    f"{swift_rel}: enum {enum_name} drifted from schema "
                    f"(missing={missing}, extra={extra})"
                )

    # Check Dart enums (client-side subset; host-only action enums intentionally excluded)
    dart_shared_enums = (
        "DeckOrientation",
        "WidgetType",
        "WidgetMaterial",
        "HapticProfile",
        "SliderOrientation",
        "ControlEventKind",
    )
    if dart_text is not None:
        for enum_name in dart_shared_enums:
            expected = schema_enums.get(enum_name)
            if expected is None:
                continue
            actual = parse_dart_enum(dart_text, enum_name)
            if actual is None:
                warnings.append(f"{dart_rel}: could not locate enum {enum_name}")
                continue
            actual_no_sentinel = actual - ALLOWED_COMPAT_ENUM_SENTINELS
            missing = sorted(expected - actual_no_sentinel)
            extra = sorted(actual_no_sentinel - expected)
            if missing or extra:
                warnings.append(
                    f"{dart_rel}: enum {enum_name} drifted from schema "
                    f"(missing={missing}, extra={extra})"
                )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate Macro Deck protocol schemas and fixtures.")
    parser.add_argument("--repo-root", type=Path, default=None, help="Path to repository root.")
    parser.add_argument("--strict", action="store_true", help="Treat drift warnings as errors.")
    args = parser.parse_args(argv)

    try:
        repo_root = args.repo_root.resolve() if args.repo_root else find_repo_root(Path(__file__).resolve())
    except FileNotFoundError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    errors: list[str] = []
    warnings: list[str] = []

    schema_dir = repo_root / "protocol" / "schema" / "v1"
    fixtures_dir = repo_root / "protocol" / "fixtures"

    # 1. Validate JSON syntax & static $refs of all schema files
    schemas: dict[str, dict[str, Any]] = {}
    for schema_path in sorted(schema_dir.glob("*.json")):
        rel = str(schema_path.relative_to(repo_root))
        data = load_json_object(schema_path, rel, errors)
        if data is not None:
            schemas[schema_path.name] = data

    validate_schema_refs(schemas, errors)

    profile_schema = schemas.get("profile.schema.json")
    messages_schema = schemas.get("messages.schema.json")
    max_columns, max_rows = 8, 10
    if profile_schema is None:
        errors.append("protocol/schema/v1/profile.schema.json: missing or unreadable")
    else:
        props = profile_schema.get("properties")
        grid_schema = props.get("grid") if isinstance(props, dict) else None
        grid_props = grid_schema.get("properties") if isinstance(grid_schema, dict) else None
        if isinstance(grid_props, dict):
            col_schema = grid_props.get("columns")
            row_schema = grid_props.get("rows")
            schema_max_cols = as_int(col_schema.get("maximum")) if isinstance(col_schema, dict) else None
            schema_max_rows = as_int(row_schema.get("maximum")) if isinstance(row_schema, dict) else None
            if schema_max_cols is not None and schema_max_cols > 0:
                max_columns = schema_max_cols
            if schema_max_rows is not None and schema_max_rows > 0:
                max_rows = schema_max_rows

    # 2. Validate every top-level v1 fixture against profile.schema.json + grid geometry + semantics
    fixture_files = sorted(fixtures_dir.glob("*.json"))
    if not fixture_files:
        errors.append("protocol/fixtures: no fixture JSON files found")

    loaded_profiles: dict[str, dict[str, Any]] = {}
    profile_ids: set[str] = set()

    for fixture_path in fixture_files:
        rel = str(fixture_path.relative_to(repo_root))
        profile = load_json_object(fixture_path, rel, errors)
        if profile is None:
            continue

        if profile_schema is not None:
            validate_against_schema(profile, profile_schema, schemas, "profile.schema.json", rel, errors)

        validate_grid_geometry(
            profile, rel, errors, max_columns=max_columns, max_rows=max_rows
        )
        validate_profile_semantics(profile, rel, errors)
        loaded_profiles[fixture_path.name] = profile
        pid = profile.get("id")
        if isinstance(pid, str):
            if pid in profile_ids:
                errors.append(f"{rel}: duplicate profile id '{pid}'")
            profile_ids.add(pid)

    # 2b. Validate nested compat/ fixtures for valid JSON syntax + known wire messages
    compat_count = 0
    for nested_path in sorted(fixtures_dir.rglob("*.json")):
        if nested_path.parent == fixtures_dir:
            continue
        compat_count += 1
        rel = str(nested_path.relative_to(repo_root))
        nested_data = load_json_object(nested_path, rel, errors)
        if nested_data is not None and messages_schema is not None:
            validate_compat_wire_messages(nested_data, rel, messages_schema, schemas, errors)

    # 3. Cross-schema consistency & Swift/Dart enum sync
    validate_cross_schema_and_enums(repo_root, profile_schema, messages_schema, errors, warnings)

    # 4. Cross-repo drift warnings
    icon_mapper_rel = "apps/mobile/lib/features/deck/widgets/icon_mapper.dart"
    mapped_icons = parse_mapped_icons(repo_root / icon_mapper_rel)
    if mapped_icons is None:
        warnings.append(f"{icon_mapper_rel}: missing or unreadable")

    swift_tests_rel = "apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift"
    dart_tests_rel = "apps/mobile/test/widget_test.dart"
    swift_tests_text = read_text_safe(repo_root / swift_tests_rel)
    dart_tests_text = read_text_safe(repo_root / dart_tests_rel)
    swift_expected_files_block: str | None = None
    dart_fixture_list_block: str | None = None
    if swift_tests_text is None:
        warnings.append(f"{swift_tests_rel}: missing or unreadable")
    else:
        swift_expected_files_block = extract_swift_expected_files(swift_tests_text)
        if swift_expected_files_block is None:
            warnings.append(f"{swift_tests_rel}: could not locate 'let expectedFiles = [...]' list")
    if dart_tests_text is None:
        warnings.append(f"{dart_tests_rel}: missing or unreadable")
    else:
        dart_fixture_list_block = extract_dart_fixture_list(dart_tests_text)
        if dart_fixture_list_block is None:
            warnings.append(f"{dart_tests_rel}: could not locate shared protocol/fixtures test list")

    for filename, profile in loaded_profiles.items():
        exact_literal = re.compile(rf"""['"]{re.escape(filename)}['"]""")
        if swift_expected_files_block is not None and not exact_literal.search(swift_expected_files_block):
            warnings.append(f"protocol/fixtures/{filename}: not listed in MacroDeckCoreTests.swift expectedFiles")
        if dart_fixture_list_block is not None and not exact_literal.search(dart_fixture_list_block):
            warnings.append(f"protocol/fixtures/{filename}: not listed in apps/mobile/test/widget_test.dart")

        if mapped_icons is not None:
            profile_icon = profile.get("icon")
            if isinstance(profile_icon, str) and profile_icon not in mapped_icons:
                warnings.append(
                    f"protocol/fixtures/{filename}: profile icon '{profile_icon}' is not mapped in icon_mapper.dart"
                )

        widgets = profile.get("widgets")
        if not isinstance(widgets, list):
            continue
        for widget in widgets:
            if not isinstance(widget, dict):
                continue
            if mapped_icons is not None:
                style = widget.get("style")
                if isinstance(style, dict):
                    w_icon = style.get("icon")
                    if isinstance(w_icon, str) and w_icon not in mapped_icons:
                        warnings.append(
                            f"protocol/fixtures/{filename}: widget '{widget.get('id')}' icon '{w_icon}' "
                            "is not mapped in icon_mapper.dart"
                        )
            bindings = widget.get("bindings")
            if isinstance(bindings, dict):
                for event_name, action in bindings.items():
                    if isinstance(action, dict) and action.get("type") == "switchProfile":
                        target_id = action.get("profileId")
                        if isinstance(target_id, str) and target_id not in profile_ids:
                            warnings.append(
                                f"protocol/fixtures/{filename}: widget '{widget.get('id')}' "
                                f"binding '{event_name}' targets unknown profileId '{target_id}'"
                            )

    if errors:
        print("Protocol validation FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  ERROR: {err}", file=sys.stderr)
    if warnings:
        stream = sys.stderr if args.strict else sys.stdout
        for warn in warnings:
            print(f"  WARN: {warn}", file=stream)

    if errors or (args.strict and warnings):
        return 1

    compat_suffix = f", {compat_count} compat fixture(s)" if compat_count else ""
    print(
        f"Protocol validation OK ({len(schemas)} schemas, {len(loaded_profiles)} fixtures"
        f"{compat_suffix}, {len(warnings)} warning(s))."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
