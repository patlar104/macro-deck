#!/usr/bin/env python3
"""Zero-dependency validator for Macro Deck v1 protocol schemas and fixtures.

Checks:
  1. Valid JSON syntax for all files under protocol/schema/v1/ and protocol/fixtures/.
  2. Structural validation of protocol/fixtures/*.json against profile.schema.json.
  3. Grid geometry invariants: unique widget IDs, bounds within grid, no overlapping cells.
  4. Cross-repo drift warnings (exit non-zero with --strict):
     - Fixture files missing from MacroDeckCoreTests.swift or widget_test.dart
     - Icon tokens used in fixtures that are not mapped in icon_mapper.dart
     - switchProfile bindings referencing unknown fixture profile IDs
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any


def find_repo_root(start: Path) -> Path:
    for candidate in [start, *start.parents]:
        if (candidate / "protocol" / "schema" / "v1" / "profile.schema.json").is_file():
            return candidate
    raise FileNotFoundError("Could not locate repo root containing protocol/schema/v1/profile.schema.json")


def resolve_ref(root_schema: dict[str, Any], ref: str) -> dict[str, Any]:
    if not ref.startswith("#/"):
        raise ValueError(f"Unsupported external $ref: {ref}")
    node: Any = root_schema
    for part in ref[2:].split("/"):
        node = node[part]
    if not isinstance(node, dict):
        raise ValueError(f"$ref did not resolve to object: {ref}")
    return node


def is_int(val: Any) -> bool:
    return isinstance(val, int) and not isinstance(val, bool)


def is_number(val: Any) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool)


def validate_against_schema(
    value: Any,
    schema: dict[str, Any],
    root_schema: dict[str, Any],
    path: str,
    errors: list[str],
) -> None:
    if "$ref" in schema:
        try:
            schema = resolve_ref(root_schema, schema["$ref"])
        except (KeyError, ValueError, TypeError) as exc:
            errors.append(f"{path}: broken schema $ref {schema['$ref']!r} ({exc})")
            return

    expected_type = schema.get("type")
    if expected_type == "object":
        if not isinstance(value, dict):
            errors.append(f"{path}: expected object, got {type(value).__name__}")
            return
        for req in schema.get("required", []):
            if req not in value:
                errors.append(f"{path}: missing required property '{req}'")
        props = schema.get("properties", {})
        addl = schema.get("additionalProperties", True)
        for key, prop_val in value.items():
            child_path = f"{path}.{key}"
            if key in props:
                validate_against_schema(prop_val, props[key], root_schema, child_path, errors)
            elif addl is False:
                errors.append(f"{child_path}: unexpected property (additionalProperties is false)")
            elif isinstance(addl, dict):
                validate_against_schema(prop_val, addl, root_schema, child_path, errors)
    elif expected_type == "array":
        if not isinstance(value, list):
            errors.append(f"{path}: expected array, got {type(value).__name__}")
            return
        item_schema = schema.get("items")
        if isinstance(item_schema, dict):
            for idx, item in enumerate(value):
                validate_against_schema(item, item_schema, root_schema, f"{path}[{idx}]", errors)
    elif expected_type == "string":
        if not isinstance(value, str):
            errors.append(f"{path}: expected string, got {type(value).__name__}")
            return
        if "minLength" in schema and len(value) < schema["minLength"]:
            errors.append(f"{path}: string length {len(value)} < minLength {schema['minLength']}")
        if "pattern" in schema and re.search(schema["pattern"], value) is None:
            errors.append(f"{path}: '{value}' does not match pattern {schema['pattern']}")
    elif expected_type == "integer":
        if not is_int(value):
            errors.append(f"{path}: expected integer, got {type(value).__name__}")
            return
        if "minimum" in schema and value < schema["minimum"]:
            errors.append(f"{path}: {value} < minimum {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            errors.append(f"{path}: {value} > maximum {schema['maximum']}")
    elif expected_type == "number":
        if not is_number(value):
            errors.append(f"{path}: expected number, got {type(value).__name__}")
            return
        if "minimum" in schema and value < schema["minimum"]:
            errors.append(f"{path}: {value} < minimum {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            errors.append(f"{path}: {value} > maximum {schema['maximum']}")
    elif expected_type == "boolean":
        if not isinstance(value, bool):
            errors.append(f"{path}: expected boolean, got {type(value).__name__}")
            return

    if "const" in schema and value != schema["const"]:
        errors.append(f"{path}: expected const {schema['const']!r}, got {value!r}")
    if "enum" in schema and value not in schema["enum"]:
        errors.append(f"{path}: {value!r} is not in enum {schema['enum']}")


def validate_grid_geometry(profile: dict[str, Any], filename: str, errors: list[str]) -> None:
    grid = profile.get("grid")
    widgets = profile.get("widgets")
    if not isinstance(grid, dict) or not isinstance(widgets, list):
        return

    cols = grid.get("columns")
    rows = grid.get("rows")
    if not is_int(cols) or not is_int(rows):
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

        col = widget.get("col")
        row = widget.get("row")
        col_span = widget.get("colSpan")
        row_span = widget.get("rowSpan")
        if not all(is_int(v) for v in (col, row, col_span, row_span)):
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


def parse_mapped_icons(icon_mapper_path: Path) -> set[str]:
    if not icon_mapper_path.is_file():
        return set()
    text = icon_mapper_path.read_text(encoding="utf-8")
    return set(re.findall(r"case\s+'([^']+)'\s*:", text))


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
        try:
            data = json.loads(schema_path.read_text(encoding="utf-8"))
            if not isinstance(data, dict):
                errors.append(f"{schema_path.relative_to(repo_root)}: top-level JSON must be an object")
            else:
                schemas[schema_path.name] = data
        except json.JSONDecodeError as exc:
            errors.append(f"{schema_path.relative_to(repo_root)}: invalid JSON ({exc})")

    profile_schema = schemas.get("profile.schema.json")
    if profile_schema is None:
        errors.append("protocol/schema/v1/profile.schema.json: missing or unreadable")

    # 2. Validate every fixture against profile.schema.json + grid geometry
    fixture_files = sorted(fixtures_dir.glob("*.json"))
    if not fixture_files:
        errors.append("protocol/fixtures: no fixture JSON files found")

    loaded_profiles: dict[str, dict[str, Any]] = {}
    profile_ids: set[str] = set()

    for fixture_path in fixture_files:
        rel = str(fixture_path.relative_to(repo_root))
        try:
            profile = json.loads(fixture_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"{rel}: invalid JSON ({exc})")
            continue

        if profile_schema is not None:
            validate_against_schema(profile, profile_schema, profile_schema, rel, errors)

        if isinstance(profile, dict):
            validate_grid_geometry(profile, rel, errors)
            loaded_profiles[fixture_path.name] = profile
            pid = profile.get("id")
            if isinstance(pid, str):
                if pid in profile_ids:
                    errors.append(f"{rel}: duplicate profile id '{pid}'")
                profile_ids.add(pid)

    # 3. Cross-repo drift warnings
    mapped_icons = parse_mapped_icons(
        repo_root / "apps" / "mobile" / "lib" / "features" / "deck" / "widgets" / "icon_mapper.dart"
    )
    swift_tests_path = repo_root / "apps" / "macos" / "Tests" / "MacroDeckCoreTests" / "MacroDeckCoreTests.swift"
    dart_tests_path = repo_root / "apps" / "mobile" / "test" / "widget_test.dart"
    swift_tests_text = swift_tests_path.read_text(encoding="utf-8") if swift_tests_path.is_file() else ""
    dart_tests_text = dart_tests_path.read_text(encoding="utf-8") if dart_tests_path.is_file() else ""

    for filename, profile in loaded_profiles.items():
        if swift_tests_text and f'"{filename}"' not in swift_tests_text:
            warnings.append(f"protocol/fixtures/{filename}: not listed in MacroDeckCoreTests.swift")
        if dart_tests_text and f"'{filename}'" not in dart_tests_text and f'"{filename}"' not in dart_tests_text:
            warnings.append(f"protocol/fixtures/{filename}: not listed in apps/mobile/test/widget_test.dart")

        if mapped_icons:
            profile_icon = profile.get("icon")
            if isinstance(profile_icon, str) and profile_icon not in mapped_icons:
                warnings.append(
                    f"protocol/fixtures/{filename}: profile icon '{profile_icon}' is not mapped in icon_mapper.dart"
                )
            for widget in profile.get("widgets", []):
                if not isinstance(widget, dict):
                    continue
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
