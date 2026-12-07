#!/usr/bin/env python3
"""Unit tests for validate_protocol.py and protocol_post_edit_hook.py."""

from __future__ import annotations

import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
VALIDATOR_PATH = SCRIPTS_DIR / "validate_protocol.py"
REPO_ROOT = SCRIPTS_DIR.parents[3]
HOOK_PATH = REPO_ROOT / ".agents" / "scripts" / "protocol_post_edit_hook.py"

_SPEC = importlib.util.spec_from_file_location("validate_protocol", VALIDATOR_PATH)
assert _SPEC is not None and _SPEC.loader is not None
vp = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(vp)


def _first_fixture(fixtures_dir: Path) -> Path:
    fixtures = sorted(fixtures_dir.glob("*.json"))
    assert fixtures, f"No fixture JSON files found in {fixtures_dir}"
    return fixtures[0]


class ValidateProtocolTests(unittest.TestCase):
    def test_switch_profile_runs_when_icon_mapper_missing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            fixture = _first_fixture(root / "protocol" / "fixtures")
            data = json.loads(fixture.read_text(encoding="utf-8"))
            data["widgets"][0]["bindings"] = {
                "press": {"type": "switchProfile", "profileId": "ghost-profile"}
            }
            fixture.write_text(json.dumps(data), encoding="utf-8")

            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn("icon_mapper.dart: missing or unreadable", proc.stdout)
            self.assertIn("targets unknown profileId 'ghost-profile'", proc.stdout)

    def test_sibling_ref_pointer_escaping_and_cycle_detection(self) -> None:
        schemas = {
            "a.json": {
                "$defs": {
                    "a/b~c": {"type": "string", "minLength": 2},
                    "cycle": {"$ref": "#/$defs/cycle"},
                }
            },
            "b.json": {
                "type": "object",
                "required": ["x"],
                "properties": {"x": {"$ref": "a.json#/$defs/a~1b~0c"}},
            },
        }
        errors: list[str] = []
        vp.validate_against_schema({"x": "ok"}, {"$ref": "b.json"}, schemas, "a.json", "root", errors)
        self.assertEqual(errors, [])

        errors = []
        vp.validate_against_schema({"x": "a"}, {"$ref": "b.json"}, schemas, "a.json", "root", errors)
        self.assertEqual(len(errors), 1)
        self.assertIn("minLength", errors[0])

        errors = []
        vp.validate_against_schema("x", {"$ref": "#/$defs/cycle"}, schemas, "a.json", "root", errors)
        self.assertEqual(len(errors), 1)
        self.assertIn("cyclic schema $ref", errors[0])

    def test_non_positive_widget_spans_rejected(self) -> None:
        errors: list[str] = []
        vp.validate_grid_geometry(
            {
                "grid": {"columns": 4, "rows": 6},
                "widgets": [
                    {"id": "zero-span", "col": 0, "row": 0, "colSpan": 0, "rowSpan": -1}
                ],
            },
            "fixture.json",
            errors,
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("non-positive span", errors[0])

    def test_oversized_grid_skips_cell_expansion(self) -> None:
        errors: list[str] = []
        vp.validate_grid_geometry(
            {
                "grid": {"columns": 1_000_000, "rows": 1_000_000},
                "widgets": [
                    {
                        "id": "huge",
                        "col": 0,
                        "row": 0,
                        "colSpan": 1_000_000,
                        "rowSpan": 1_000_000,
                    }
                ],
            },
            "fixture.json",
            errors,
        )
        self.assertEqual(errors, [])

    def test_ref_sibling_keywords_and_schema_composition(self) -> None:
        schemas = {"base.json": {"$defs": {"s": {"type": "string", "minLength": 2}}}}
        errors: list[str] = []
        vp.validate_against_schema(
            "abc", {"$ref": "#/$defs/s", "const": "xyz"}, schemas, "base.json", "p", errors
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("expected const", errors[0])

        errors = []
        vp.validate_against_schema(
            ["a", "a"],
            {
                "type": "array",
                "minItems": 3,
                "uniqueItems": True,
                "oneOf": [{"type": "array"}, {"minItems": 1}],
            },
            schemas,
            "base.json",
            "arr",
            errors,
        )
        self.assertTrue(any("minItems" in e for e in errors), errors)
        self.assertTrue(any("unique" in e for e in errors), errors)
        self.assertTrue(any("oneOf" in e for e in errors), errors)

    def test_untyped_constrained_subschemas_enforced(self) -> None:
        schemas = {"base.json": {"$defs": {"s": {"type": "string"}}}}

        errors: list[str] = []
        vp.validate_against_schema(
            ["a", "b"],
            {"oneOf": [{"minItems": 3}, {"maxItems": 1}]},
            schemas,
            "base.json",
            "arr",
            errors,
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("matched 0 branches in oneOf", errors[0])

        errors = []
        vp.validate_against_schema(
            "ab",
            {"$ref": "#/$defs/s", "minLength": 4, "pattern": "^[A-Z]+$"},
            schemas,
            "base.json",
            "str",
            errors,
        )
        self.assertTrue(any("minLength" in e for e in errors), errors)
        self.assertTrue(any("pattern" in e for e in errors), errors)

        errors = []
        vp.validate_against_schema(5, {"minimum": 10}, schemas, "base.json", "num", errors)
        self.assertEqual(len(errors), 1)
        self.assertIn("minimum", errors[0])

    def test_integral_json_floats_accepted_and_normalized(self) -> None:
        schemas = {"base.json": {}}
        errors: list[str] = []
        vp.validate_against_schema(4.0, {"type": "integer", "minimum": 2, "maximum": 8}, schemas, "base.json", "n", errors)
        self.assertEqual(errors, [])

        for invalid in (4.5, True, False):
            errors = []
            vp.validate_against_schema(invalid, {"type": "integer"}, schemas, "base.json", "n", errors)
            self.assertEqual(len(errors), 1, f"Expected error for {invalid!r}")

        self.assertTrue(vp.is_number(10**400))
        self.assertTrue(vp.is_number(3.14))
        self.assertFalse(vp.is_number(True))
        self.assertFalse(vp.is_number("1"))
        self.assertFalse(vp.is_number(float("inf")))
        self.assertFalse(vp.is_number(float("nan")))

        errors = []
        vp.validate_grid_geometry(
            {
                "grid": {"columns": 4.0, "rows": 6.0},
                "widgets": [
                    {"id": "a", "col": 0.0, "row": 0.0, "colSpan": 2.0, "rowSpan": 1.0},
                    {"id": "b", "col": 1.0, "row": 0.0, "colSpan": 1.0, "rowSpan": 1.0},
                ],
            },
            "float-grid.json",
            errors,
        )
        self.assertEqual(len(errors), 1)
        self.assertIn("overlaps 'a' at cell (col=1, row=0)", errors[0])

    def test_icon_quotes_and_exact_fixture_literal_matching(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            icon_mapper = root / "icon_mapper.dart"
            icon_mapper.write_text(
                'switch (x) { case "double.icon": case \'single.icon\': return 1; }',
                encoding="utf-8",
            )
            self.assertEqual(vp.parse_mapped_icons(icon_mapper), {"double.icon", "single.icon"})

            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            fixtures = sorted((root / "protocol" / "fixtures").glob("*.json"))
            self.assertTrue(fixtures)
            target = fixtures[0]
            listed = [f"my_{target.name}"] + [p.name for p in fixtures[1:]]
            swift_tests = (
                root / "apps" / "macos" / "Tests" / "MacroDeckCoreTests" / "MacroDeckCoreTests.swift"
            )
            swift_tests.parent.mkdir(parents=True)
            swift_tests.write_text(
                f"let expectedFiles = {json.dumps(listed)}\n"
                f'let unrelated = tempDir.appendingPathComponent("{target.name}")\n',
                encoding="utf-8",
            )
            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertIn(
                f"protocol/fixtures/{target.name}: not listed in MacroDeckCoreTests.swift expectedFiles",
                proc.stdout,
            )

    def test_corrupt_utf8_reported_without_traceback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            (root / "protocol" / "fixtures" / "corrupt.json").write_bytes(b"\xff\xfe\x00invalid")

            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("unreadable or invalid JSON", proc.stderr)
            self.assertNotIn("Traceback", proc.stderr)

    def test_non_standard_json_constants_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for token in ("NaN", "Infinity", "-Infinity"):
                bad = root / f"bad_{token}.json"
                bad.write_text(f'{{"value": {token}}}', encoding="utf-8")
                errors: list[str] = []
                result = vp.load_json_object(bad, bad.name, errors)
                self.assertIsNone(result)
                self.assertEqual(len(errors), 1)
                self.assertIn("non-standard JSON constant", errors[0])

    def test_non_list_widgets_reported_without_traceback(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            fixture = _first_fixture(root / "protocol" / "fixtures")
            data = json.loads(fixture.read_text(encoding="utf-8"))
            data["widgets"] = None
            fixture.write_text(json.dumps(data), encoding="utf-8")

            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("expected array, got NoneType", proc.stderr)
            self.assertNotIn("Traceback", proc.stderr)


class ProtocolPostEditHookTests(unittest.TestCase):
    def _run_hook(self, payload: dict, cwd: Path | None = None) -> dict:
        proc = subprocess.run(
            [sys.executable, str(HOOK_PATH)],
            cwd=cwd or (REPO_ROOT / ".agents"),
            input=json.dumps(payload),
            capture_output=True,
            text=True,
            check=True,
        )
        return json.loads(proc.stdout)

    def test_non_protocol_edit_is_noop(self) -> None:
        out = self._run_hook(
            {"toolCall": {"name": "edit_file", "args": {"Path": str(REPO_ROOT / "README.md")}}}
        )
        self.assertEqual(out, {})

    def test_valid_protocol_edit_is_noop(self) -> None:
        sample = _first_fixture(REPO_ROOT / "protocol" / "fixtures")
        out = self._run_hook(
            {
                "toolCall": {
                    "name": "edit_file",
                    "args": {"Path": str(sample)},
                }
            }
        )
        self.assertEqual(out, {})

    def test_errored_tool_call_is_noop(self) -> None:
        sample = _first_fixture(REPO_ROOT / "protocol" / "fixtures")
        out = self._run_hook(
            {
                "error": "edit failed",
                "toolCall": {
                    "name": "edit_file",
                    "args": {"Path": str(sample)},
                },
            }
        )
        self.assertEqual(out, {})

    def test_invalid_protocol_edit_returns_overwrite_result(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            shutil.copytree(REPO_ROOT / ".agents", root / ".agents")
            bad = _first_fixture(root / "protocol" / "fixtures")
            data = json.loads(bad.read_text(encoding="utf-8"))
            data["bogusKey"] = True
            bad.write_text(json.dumps(data), encoding="utf-8")

            proc = subprocess.run(
                [sys.executable, str(root / ".agents" / "scripts" / "protocol_post_edit_hook.py")],
                cwd=root / ".agents",
                input=json.dumps({"toolCall": {"name": "edit_file", "args": {"Path": str(bad)}}}),
                capture_output=True,
                text=True,
                check=True,
            )
            out = json.loads(proc.stdout)
            self.assertIn("overwriteResult", out)
            self.assertIn("bogusKey", out["overwriteResult"])


if __name__ == "__main__":
    unittest.main()
