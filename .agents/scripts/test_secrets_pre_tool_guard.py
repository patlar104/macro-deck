#!/usr/bin/env python3
"""Unit tests for .agents/scripts/secrets_pre_tool_guard.py."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "secrets_pre_tool_guard.py"


def run_guard(payload: dict) -> dict:
    proc = subprocess.run(
        [sys.executable, str(SCRIPT)],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"Hook must always exit 0, got {proc.returncode}: {proc.stderr}"
    return json.loads(proc.stdout)


class SecretsPreToolGuardTests(unittest.TestCase):
    def test_denies_shell_startup_file_reads(self) -> None:
        for path in (
            "/Users/patrick/.zshrc",
            "/Users/patrick/.zprofile",
            "/Users/patrick/.zshenv",
            "/Users/patrick/.bashrc",
            "/Users/patrick/.bash_profile",
            "~/.secrets.zsh",
        ):
            res = run_guard({"toolCall": {"name": "read_file", "args": {"absolutePath": path}}})
            self.assertEqual(res["decision"], "deny", f"Expected deny for {path}")
            self.assertIn("flutter doctor", res["reason"])

    def test_denies_env_and_keystore_file_reads(self) -> None:
        for path in (
            "/repo/.env",
            "/repo/.env.local",
            "/repo/apps/mobile/android/key.properties",
            "/repo/release.keystore",
            "/repo/upload.jks",
        ):
            res = run_guard({"toolCall": {"name": "read_file", "args": {"path": path}}})
            self.assertEqual(res["decision"], "deny", f"Expected deny for {path}")

    def test_allows_normal_project_files_and_env_templates(self) -> None:
        for path in (
            "/repo/.env.example",
            "/repo/README.md",
            "/repo/apps/mobile/android/app/build.gradle.kts",
            "/repo/apps/mobile/test/transport_test.dart",
        ):
            res = run_guard({"toolCall": {"name": "read_file", "args": {"absolutePath": path}}})
            self.assertEqual(res["decision"], "allow", f"Expected allow for {path}")

    def test_denies_shell_commands_reading_dotfiles_or_dumping_env(self) -> None:
        for cmd in (
            "cat ~/.zshrc",
            "sed -n '1,20p' ~/.zprofile",
            "grep ANDROID_HOME ~/.zshrc",
            "env",
            "env | grep ANDROID",
            "printenv",
            "export -p",
            "zsh -l -c 'env'",
            "zsh -l -c 'printenv | sort'",
            "cat .env",
            "cat apps/mobile/android/key.properties",
        ):
            res = run_guard({"toolCall": {"name": "run_command", "args": {"command": cmd}}})
            self.assertEqual(res["decision"], "deny", f"Expected deny for command: {cmd}")

    def test_allows_targeted_toolchain_and_var_queries(self) -> None:
        for cmd in (
            "flutter doctor -v",
            "flutter config --list",
            "printenv ANDROID_HOME JAVA_HOME",
            "zsh -l -c 'printenv ANDROID_HOME JAVA_HOME; which -a flutter adb java'",
            "env bash scripts/install-android-app.sh prod --build-only",
            "make mobile-android",
            "cat .env.example",
        ):
            res = run_guard({"toolCall": {"name": "run_command", "args": {"command": cmd}}})
            self.assertEqual(res["decision"], "allow", f"Expected allow for command: {cmd}")


if __name__ == "__main__":
    unittest.main()
