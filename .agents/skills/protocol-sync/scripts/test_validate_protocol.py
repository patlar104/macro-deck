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

    def test_bool_int_const_enum_and_unique_items_equality(self) -> None:
        schemas = {"base.json": {}}

        errors: list[str] = []
        vp.validate_against_schema(True, {"const": 1}, schemas, "base.json", "v", errors)
        self.assertEqual(len(errors), 1)
        self.assertIn("expected const 1", errors[0])

        errors = []
        vp.validate_against_schema(False, {"enum": [0, 1]}, schemas, "base.json", "v", errors)
        self.assertEqual(len(errors), 1)
        self.assertIn("not in enum", errors[0])

        errors = []
        vp.validate_against_schema(1.0, {"const": 1}, schemas, "base.json", "v", errors)
        self.assertEqual(errors, [])

        errors = []
        vp.validate_against_schema([1, 1.0], {"uniqueItems": True}, schemas, "base.json", "a", errors)
        self.assertEqual(len(errors), 1)
        self.assertIn("unique", errors[0])

        errors = []
        vp.validate_against_schema([1, True], {"uniqueItems": True}, schemas, "base.json", "a", errors)
        self.assertEqual(errors, [])

    def test_union_type_and_extra_keywords(self) -> None:
        schemas = {"base.json": {}}

        errors: list[str] = []
        vp.validate_against_schema(None, {"type": ["string", "null"]}, schemas, "base.json", "v", errors)
        self.assertEqual(errors, [])

        errors = []
        vp.validate_against_schema(42, {"type": ["string", "null"]}, schemas, "base.json", "v", errors)
        self.assertEqual(len(errors), 1)

        errors = []
        vp.validate_against_schema(0, {"exclusiveMinimum": 0}, schemas, "base.json", "n", errors)
        self.assertEqual(len(errors), 1)

        errors = []
        vp.validate_against_schema(
            {"badKey": 1},
            {"propertyNames": {"enum": ["ok"]}},
            schemas,
            "base.json",
            "obj",
            errors,
        )
        self.assertEqual(len(errors), 1)

        errors = []
        vp.validate_against_schema("x", {"not": {"const": "x"}}, schemas, "base.json", "v", errors)
        self.assertEqual(len(errors), 1)

    def test_static_ref_check_catches_broken_ref_and_ignores_literal_data(self) -> None:
        schemas = {
            "messages.schema.json": {
                "oneOf": [
                    {
                        "properties": {
                            "state": {"$ref": "#/$defs/doesNotExist"},
                            "meta": {
                                "type": "object",
                                "const": {"$ref": "#/$defs/literalNotARef"},
                                "default": {"$ref": "#/$defs/alsoLiteral"},
                                "examples": [{"$ref": "#/$defs/exampleLiteral"}],
                                "enum": [{"$ref": "#/$defs/enumLiteral"}],
                            },
                        }
                    }
                ],
                "$defs": {
                    "unusedDef": {"$ref": "#/$defs/missingInUnusedDef"},
                },
            }
        }
        errors: list[str] = []
        vp.validate_schema_refs(schemas, errors)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(any("doesNotExist" in e for e in errors), errors)
        self.assertTrue(any("missingInUnusedDef" in e for e in errors), errors)
        self.assertFalse(any("Literal" in e for e in errors), errors)

    def test_profile_semantics_binding_keys_actions_slider_and_icu_regex(self) -> None:
        # Valid ICU/NSRegularExpression patterns (including named captures rejected by Python re)
        for valid_icu in (
            r"(?<project>[A-Za-z0-9_-]+)\.xcodeproj",
            r"(?<tag>[A-Za-z]+)-\k<tag>",
            r"(?<=Xcode - )\p{L}+",
            r"\X+\Q[literal]\E",
        ):
            self.assertIsNone(vp.validate_icu_regex(valid_icu), f"Expected valid ICU regex: {valid_icu}")

        # Python-only named capture syntax is invalid in NSRegularExpression
        self.assertIsNotNone(vp.validate_icu_regex(r"(?P<project>[A-Za-z]+)"))

        errors: list[str] = []
        vp.validate_profile_semantics(
            {
                "matchRules": {"windowTitleRegex": "[unclosed"},
                "widgets": [
                    {
                        "id": "w1",
                        "config": {"min": 1.0, "max": 0.5},
                        "bindings": {
                            "onPress": {"type": "hotkey"},
                            "press": {"type": "modifierHold", "modifiers": []},
                            "turnCW": {"type": "systemVolume"},
                        },
                    }
                ],
            },
            "bad.json",
            errors,
        )
        self.assertTrue(any("not a valid ICU regex" in e for e in errors), errors)
        self.assertTrue(any("config.min" in e for e in errors), errors)
        self.assertTrue(any("binding key 'onPress'" in e for e in errors), errors)
        self.assertTrue(any("hotkey action requires non-empty 'key'" in e for e in errors), errors)
        self.assertTrue(any("modifierHold action requires non-empty 'modifiers'" in e for e in errors), errors)
        # systemVolume with omitted volumeMode/volumeStep is valid in ActionExecutor.swift
        self.assertFalse(any("binding 'turnCW'" in e for e in errors), errors)

    def test_compat_fixtures_json_syntax_and_known_wire_messages(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            fixtures_dir = root / "protocol" / "fixtures"
            starting_compat = len(
                [p for p in fixtures_dir.rglob("*.json") if p.parent != fixtures_dir]
            )
            compat_dir = fixtures_dir / "compat"
            compat_dir.mkdir(parents=True, exist_ok=True)
            # Valid compat file with known wire message + intentional future unknown message
            (compat_dir / "ok-handshake.json").write_text(
                json.dumps(
                    {
                        "knownOk": {"v": 1, "type": "auth.ok", "hostId": "h1", "hostName": "Mac"},
                        "futureMsg": {"v": 2, "type": "future.telemetry", "payload": 1},
                    }
                ),
                encoding="utf-8",
            )
            # Future v2.0 profile with unknown fields should NOT fail v1 profile schema
            (compat_dir / "future-profile.json").write_text(
                json.dumps({"schemaVersion": "2.0", "widgets": [], "futureFlag": True}),
                encoding="utf-8",
            )
            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertIn(f"{starting_compat + 2} compat fixture(s)", proc.stdout)

            # Malformed known wire messages (missing hostName AND missing/invalid v) must be caught
            (compat_dir / "bad-wire.json").write_text(
                json.dumps(
                    {
                        "brokenOk": {"v": "1", "type": "auth.ok", "hostId": "h1"},
                        "missingVersion": {"type": "auth.ok", "hostId": "h1", "hostName": "Mac"},
                    }
                ),
                encoding="utf-8",
            )
            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("missing required property 'hostName'", proc.stderr)
            self.assertIn("expected integer, got str", proc.stderr)
            self.assertIn("missing required property 'v'", proc.stderr)

    def test_invalid_compat_fixture_json_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            compat_dir = root / "protocol" / "fixtures" / "compat"
            compat_dir.mkdir(parents=True, exist_ok=True)
            (compat_dir / "broken.json").write_text("{not valid json", encoding="utf-8")

            proc = subprocess.run(
                [sys.executable, str(VALIDATOR_PATH), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1)
            self.assertIn("protocol/fixtures/compat/broken.json", proc.stderr)
            self.assertIn("unreadable or invalid JSON", proc.stderr)

    def test_scoped_dart_fixture_list_and_comment_safe_icon_mapper(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            icon_mapper = root / "icon_mapper.dart"
            icon_mapper.write_text(
                "// case 'commented.out':\n"
                "/* case 'block.commented': */\n"
                "switch (x) {\n"
                "  case 'a.icon' || 'b.icon': return 1;\n"
                "  case \"c.icon\": return 2;\n"
                "}\n",
                encoding="utf-8",
            )
            self.assertEqual(vp.parse_mapped_icons(icon_mapper), {"a.icon", "b.icon", "c.icon"})

            dart_test = (
                "void main() {\n"
                "  // default-desktop.json mentioned in a comment\n"
                "  test('unrelated', () { final s = 'default-desktop.json'; });\n"
                "  test('decodes all shared JSON fixtures from protocol/fixtures', () {\n"
                "    for (final f in ['media-control.json', 'xcode-dev.json']) {}\n"
                "  });\n"
                "}\n"
            )
            block = vp.extract_dart_fixture_list(dart_test)
            self.assertIsNotNone(block)
            assert block is not None
            self.assertNotIn("default-desktop.json", block)
            self.assertIn("media-control.json", block)

    def test_swift_and_dart_enum_sync_tolerates_unknown_sentinel_and_catches_drift(self) -> None:
        swift_src = """
        public enum WidgetType: String, Codable {
            case button
            case toggle
            case rotaryDial = "rotary_dial"
            case slider
            case unknown
            public init(from decoder: Decoder) throws {
                switch "" {
                case "ignored": self = .button
                default: self = .unknown
                }
            }
        }
        """
        self.assertEqual(
            vp.parse_swift_string_enum(swift_src, "WidgetType"),
            {"button", "toggle", "rotary_dial", "slider", "unknown"},
        )

        dart_src = """
        enum WidgetType {
          button('button'),
          // old('removed'),
          toggle('toggle'),
          rotaryDial('rotary_dial'),
          slider('slider'),
          unknown('unknown');

          final String wireValue;
          const WidgetType(this.wireValue);
        }
        enum DeckOrientation { portrait, landscape }
        """
        self.assertEqual(
            vp.parse_dart_enum(dart_src, "WidgetType"),
            {"button", "toggle", "rotary_dial", "slider", "unknown"},
        )
        self.assertEqual(
            vp.parse_dart_enum(dart_src, "DeckOrientation"),
            {"portrait", "landscape"},
        )

        # Drift check: removing a case from Dart WidgetType triggers a warning
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            dart_dest = root / "apps" / "mobile" / "lib" / "core" / "protocol" / "deck_models.dart"
            dart_dest.parent.mkdir(parents=True)
            dart_dest.write_text(
                (REPO_ROOT / "apps" / "mobile" / "lib" / "core" / "protocol" / "deck_models.dart")
                .read_text(encoding="utf-8")
                .replace("slider('slider'),", "")
                .replace("slider('slider');", ";"),
                encoding="utf-8",
            )
            profile_schema = json.loads(
                (root / "protocol" / "schema" / "v1" / "profile.schema.json").read_text(encoding="utf-8")
            )
            messages_schema = json.loads(
                (root / "protocol" / "schema" / "v1" / "messages.schema.json").read_text(encoding="utf-8")
            )
            errors: list[str] = []
            warnings: list[str] = []
            vp.validate_cross_schema_and_enums(root, profile_schema, messages_schema, errors, warnings)
            self.assertEqual(errors, [])
            self.assertTrue(
                any("enum WidgetType drifted from schema" in w and "slider" in w for w in warnings),
                warnings,
            )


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

            for payload in (
                {"toolCall": {"name": "edit_file", "args": {"Path": str(bad)}}},
                {
                    "toolCall": {
                        "name": "mcp_ide-tools_studio_replace_file_content",
                        "args": {"absolutePath": str(bad)},
                    }
                },
                {
                    "toolCall": {
                        "name": "client_edit_file",
                        "args": {"target_file": str(bad)},
                    }
                },
                {"tool_input": {"absolute_path": str(bad)}},
            ):
                proc = subprocess.run(
                    [sys.executable, str(root / ".agents" / "scripts" / "protocol_post_edit_hook.py")],
                    cwd=root / ".agents",
                    input=json.dumps(payload),
                    capture_output=True,
                    text=True,
                    check=True,
                )
                out = json.loads(proc.stdout)
                self.assertIn("overwriteResult", out, f"Failed for payload {payload}")
                self.assertIn("bogusKey", out["overwriteResult"])

    def test_hook_watches_icon_mapper_and_surfaces_strict_drift(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(REPO_ROOT / "protocol", root / "protocol")
            shutil.copytree(REPO_ROOT / ".agents", root / ".agents")
            for rel in (
                "apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift",
                "apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift",
                "apps/mobile/lib/core/protocol/deck_models.dart",
                "apps/mobile/lib/features/deck/widgets/icon_mapper.dart",
                "apps/mobile/test/widget_test.dart",
            ):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(REPO_ROOT / rel, dst)

            icon_mapper = root / "apps" / "mobile" / "lib" / "features" / "deck" / "widgets" / "icon_mapper.dart"
            icon_mapper.write_text(
                icon_mapper.read_text(encoding="utf-8").replace("case 'desktopcomputer':", "// removed"),
                encoding="utf-8",
            )

            proc = subprocess.run(
                [sys.executable, str(root / ".agents" / "scripts" / "protocol_post_edit_hook.py")],
                cwd=root / ".agents",
                input=json.dumps({"toolCall": {"name": "edit_file", "args": {"TargetFile": str(icon_mapper)}}}),
                capture_output=True,
                text=True,
                check=True,
            )
            out = json.loads(proc.stdout)
            self.assertIn("overwriteResult", out)
            self.assertIn("desktopcomputer", out["overwriteResult"])


if __name__ == "__main__":
    unittest.main()
