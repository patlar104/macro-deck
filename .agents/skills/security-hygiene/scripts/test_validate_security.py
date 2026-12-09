#!/usr/bin/env python3
"""Unit tests for validate_security.py and security_post_edit_hook.py."""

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
VALIDATOR_PATH = SCRIPTS_DIR / "validate_security.py"
REPO_ROOT = SCRIPTS_DIR.parents[3]
HOOK_PATH = REPO_ROOT / ".agents" / "scripts" / "security_post_edit_hook.py"

_SPEC = importlib.util.spec_from_file_location("validate_security", VALIDATOR_PATH)
assert _SPEC is not None and _SPEC.loader is not None
vs = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(vs)


def _copy_security_surface(dst: Path) -> None:
    for rel in (
        "LICENSE",
        "SECURITY.md",
        ".gitleaks.toml",
        ".github/CODEOWNERS",
        ".github/dependabot.yml",
    ):
        src = REPO_ROOT / rel
        target = dst / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, target)
    shutil.copytree(REPO_ROOT / ".github" / "workflows", dst / ".github" / "workflows")
    shutil.copytree(REPO_ROOT / ".github" / "ISSUE_TEMPLATE", dst / ".github" / "ISSUE_TEMPLATE")


class ValidateSecurityTests(unittest.TestCase):
    def test_current_repo_passes(self) -> None:
        errors, _warnings = vs.validate_repo(REPO_ROOT, skip_external=True)
        self.assertEqual(errors, [])

    def test_rejects_unpinned_action_in_security_workflow(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            wf = root / ".github" / "workflows" / "security.yml"
            wf.write_text(
                wf.read_text(encoding="utf-8").replace(
                    "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
                    "actions/checkout@v7",
                    1,
                ),
                encoding="utf-8",
            )
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("must be pinned to a full 40-char commit SHA" in e for e in errors), errors)

    def test_rejects_write_all_permissions(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            wf = root / ".github" / "workflows" / "ci.yml"
            wf.write_text(
                wf.read_text(encoding="utf-8").replace(
                    "permissions:\n  contents: read",
                    "permissions: write-all",
                    1,
                ),
                encoding="utf-8",
            )
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("write-all" in e for e in errors), errors)

    def test_rejects_missing_fork_pr_guard_on_upload_sarif(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            wf = root / ".github" / "workflows" / "security.yml"
            wf.write_text(
                wf.read_text(encoding="utf-8").replace(
                    "head.repo.full_name == github.repository",
                    "true",
                ),
                encoding="utf-8",
            )
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("guard against fork PRs" in e for e in errors), errors)

    def test_rejects_missing_head_log_opts_in_gitleaks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            wf = root / ".github" / "workflows" / "security.yml"
            wf.write_text(
                wf.read_text(encoding="utf-8").replace('--log-opts="HEAD"', ""),
                encoding="utf-8",
            )
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any('--log-opts="HEAD"' in e for e in errors), errors)

    def test_rejects_invalid_gitleaks_toml_and_broad_allowlist(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            gl = root / ".gitleaks.toml"
            gl.write_text("[allowlist\nbroken = true\n", encoding="utf-8")
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("invalid TOML syntax" in e for e in errors), errors)

            gl.write_text('[allowlist]\npaths = [".*"]\n', encoding="utf-8")
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("overly broad allowlist path" in e for e in errors), errors)

    def test_rejects_missing_required_governance_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            (root / "LICENSE").unlink()
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("Missing required security/governance file: LICENSE" in e for e in errors), errors)


class SecurityPostEditHookTests(unittest.TestCase):
    def _run_hook(self, payload: dict) -> dict:
        proc = subprocess.run(
            [sys.executable, str(HOOK_PATH)],
            input=json.dumps(payload),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_noops_on_unrelated_file(self) -> None:
        result = self._run_hook(
            {"toolCall": {"args": {"TargetFile": str(REPO_ROOT / "README.md")}}}
        )
        self.assertEqual(result, {})

    def test_noops_when_underlying_tool_errored(self) -> None:
        result = self._run_hook(
            {
                "error": "edit failed",
                "toolCall": {"args": {"TargetFile": str(REPO_ROOT / ".github/workflows/security.yml")}},
            }
        )
        self.assertEqual(result, {})

    def test_passes_on_valid_security_workflow(self) -> None:
        result = self._run_hook(
            {"toolCall": {"args": {"TargetFile": str(REPO_ROOT / ".github/workflows/security.yml")}}}
        )
        self.assertEqual(result, {})

    def test_surfaces_error_via_overwrite_result_in_isolated_repo(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            shutil.copytree(REPO_ROOT / ".agents" / "skills" / "security-hygiene", root / ".agents" / "skills" / "security-hygiene")
            hook_copy = root / ".agents" / "scripts" / "security_post_edit_hook.py"
            hook_copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(HOOK_PATH, hook_copy)

            wf = root / ".github" / "workflows" / "security.yml"
            wf.write_text(
                wf.read_text(encoding="utf-8").replace(
                    "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
                    "actions/checkout@v7",
                    1,
                ),
                encoding="utf-8",
            )

            proc = subprocess.run(
                [sys.executable, str(hook_copy)],
                input=json.dumps({"toolCall": {"args": {"TargetFile": str(wf)}}}),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            out = json.loads(proc.stdout)
            self.assertIn("overwriteResult", out)
            self.assertIn("must be pinned to a full 40-char commit SHA", out["overwriteResult"])

    def test_setup_env_guardrails_reject_destructive_patterns_and_hook_surfaces_them(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_security_surface(root)
            shutil.copytree(
                REPO_ROOT / ".agents" / "skills" / "security-hygiene",
                root / ".agents" / "skills" / "security-hygiene",
            )
            hook_copy = root / ".agents" / "scripts" / "security_post_edit_hook.py"
            hook_copy.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(HOOK_PATH, hook_copy)

            env_json = root / ".agents" / "environment.json"
            env_json.write_text('{"install": "bash .agents/scripts/setup_env.sh"}\n', encoding="utf-8")
            setup_sh = root / ".agents" / "scripts" / "setup_env.sh"
            setup_sh.write_text(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                "# Safe script with checksum verification\n"
                "curl -fsSL https://example.com/a.tar.gz -o /tmp/a.tar.gz\n"
                "echo 'abc  /tmp/a.tar.gz' | sha256sum -c -\n",
                encoding="utf-8",
            )
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertEqual(errors, [])

            # Destructive patterns must all be caught
            setup_sh.write_text(
                "#!/usr/bin/env bash\n"
                "sed -i '/case \\$- in/,/esac/d' ~/.bashrc\n"
                "python3 -m pip install --user check-jsonschema==0.40.0\n"
                "curl -fsSL https://example.com/install.sh | bash\n"
                "rm -rf \"$HOME\"\n",
                encoding="utf-8",
            )
            errors, _ = vs.validate_repo(root, skip_external=True)
            self.assertTrue(any("sed -i" in e for e in errors), errors)
            self.assertTrue(any("isolated venv" in e for e in errors), errors)
            self.assertTrue(any("piping curl/wget" in e for e in errors), errors)
            self.assertTrue(any("sha256sum or shasum" in e for e in errors), errors)
            self.assertTrue(any("destructive home directory wipe" in e for e in errors), errors)

            # Post-edit hook must fire on .agents/scripts/setup_env.sh and surface the error
            proc = subprocess.run(
                [sys.executable, str(hook_copy)],
                input=json.dumps({"toolCall": {"args": {"TargetFile": str(setup_sh)}}}),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            out = json.loads(proc.stdout)
            self.assertIn("overwriteResult", out)
            self.assertIn("sed -i", out["overwriteResult"])


if __name__ == "__main__":
    unittest.main()
