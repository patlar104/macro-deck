#!/usr/bin/env python3
"""Zero-dependency validator for Macro Deck v1 protocol schemas and fixtures.

Checks:
  1. Valid JSON syntax for all files under protocol/schema/v1/ and protocol/fixtures/.
  2. Structural validation of protocol/fixtures/*.json against profile.schema.json.
  3. Grid geometry invariants: unique widget IDs, positive spans, bounds within grid, no overlapping cells.
  4. Cross-repo drift warnings (exit non-zero with --strict):
     - Fixture files missing from MacroDeckCoreTests.swift or widget_test.dart
     - Icon tokens used in fixtures that are not mapped in icon_mapper.dart
     - switchProfile bindings referencing unknown fixture profile IDs
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from pathlib import Path
from typing import Any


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

    expected_type = schema.get("type")
    if expected_type == "object":
        if not isinstance(value, dict):
            errors.append(f"{path}: expected object, got {type(value).__name__}")
            return
    elif expected_type == "array":
        if not isinstance(value, list):
            errors.append(f"{path}: expected array, got {type(value).__name__}")
            return
    elif expected_type == "string":
        if not isinstance(value, str):
            errors.append(f"{path}: expected string, got {type(value).__name__}")
            return
    elif expected_type == "integer":
        if not is_int(value):
            errors.append(f"{path}: expected integer, got {type(value).__name__}")
            return
    elif expected_type == "number":
        if not is_number(value):
            errors.append(f"{path}: expected number, got {type(value).__name__}")
            return
    elif expected_type == "boolean":
        if not isinstance(value, bool):
            errors.append(f"{path}: expected boolean, got {type(value).__name__}")
            return
    elif expected_type == "null":
        if value is not None:
            errors.append(f"{path}: expected null, got {type(value).__name__}")
            return

    if isinstance(value, dict):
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
            serialized = [json.dumps(item, sort_keys=True) for item in value]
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

    if "const" in schema and value != schema["const"]:
        errors.append(f"{path}: expected const {schema['const']!r}, got {value!r}")
    if "enum" in schema and value not in schema["enum"]:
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


def parse_mapped_icons(icon_mapper_path: Path) -> set[str] | None:
    text = read_text_safe(icon_mapper_path)
    if text is None:
        return None
    return set(re.findall(r"""case\s+['"]([^'"]+)['"]""", text))


def extract_swift_expected_files(swift_tests_text: str) -> str | None:
    match = re.search(r"\blet\s+expectedFiles\b[^=]*=\s*\[([^\]]*)\]", swift_tests_text, re.DOTALL)
    return match.group(1) if match else None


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

    # 1. Validate JSON syntax of all schema files
    schemas: dict[str, dict[str, Any]] = {}
    for schema_path in sorted(schema_dir.glob("*.json")):
        rel = str(schema_path.relative_to(repo_root))
        data = load_json_object(schema_path, rel, errors)
        if data is not None:
            schemas[schema_path.name] = data

    profile_schema = schemas.get("profile.schema.json")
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

    # 2. Validate every fixture against profile.schema.json + grid geometry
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
        loaded_profiles[fixture_path.name] = profile
        pid = profile.get("id")
        if isinstance(pid, str):
            if pid in profile_ids:
                errors.append(f"{rel}: duplicate profile id '{pid}'")
            profile_ids.add(pid)

    # 3. Cross-repo drift warnings
    icon_mapper_rel = "apps/mobile/lib/features/deck/widgets/icon_mapper.dart"
    mapped_icons = parse_mapped_icons(repo_root / icon_mapper_rel)
    if mapped_icons is None:
        warnings.append(f"{icon_mapper_rel}: missing or unreadable")

    swift_tests_rel = "apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift"
    dart_tests_rel = "apps/mobile/test/widget_test.dart"
    swift_tests_text = read_text_safe(repo_root / swift_tests_rel)
    dart_tests_text = read_text_safe(repo_root / dart_tests_rel)
    swift_expected_files_block: str | None = None
    if swift_tests_text is None:
        warnings.append(f"{swift_tests_rel}: missing or unreadable")
    else:
        swift_expected_files_block = extract_swift_expected_files(swift_tests_text)
        if swift_expected_files_block is None:
            warnings.append(f"{swift_tests_rel}: could not locate 'let expectedFiles = [...]' list")
    if dart_tests_text is None:
        warnings.append(f"{dart_tests_rel}: missing or unreadable")

    for filename, profile in loaded_profiles.items():
        exact_literal = re.compile(rf"""['"]{re.escape(filename)}['"]""")
        if swift_expected_files_block is not None and not exact_literal.search(swift_expected_files_block):
            warnings.append(f"protocol/fixtures/{filename}: not listed in MacroDeckCoreTests.swift expectedFiles")
        if dart_tests_text is not None and not exact_literal.search(dart_tests_text):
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

    print(
        f"Protocol validation OK ({len(schemas)} schemas, {len(loaded_profiles)} fixtures, "
        f"{len(warnings)} warning(s))."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
