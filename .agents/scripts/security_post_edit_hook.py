#!/usr/bin/env python3
"""Antigravity PostToolUse hook: validates Macro Deck CI, security, and governance files after edits.

No-ops immediately ({}) unless the edited/written file is a security/CI/governance file
and the underlying file tool succeeded. On validation failure, surfaces errors via
PostToolUse overwriteResult; on success, returns {} to leave normal tool output intact.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

WATCHED_EXACT = {
    "LICENSE",
    "SECURITY.md",
    ".gitleaks.toml",
    ".github/CODEOWNERS",
    ".github/dependabot.yml",
    ".agents/environment.json",
    ".agents/scripts/setup_env.sh",
}
WATCHED_PREFIXES = (
    ".github/workflows/",
    ".github/ISSUE_TEMPLATE/",
)


def _is_watched(rel_posix: str) -> bool:
    if rel_posix in WATCHED_EXACT:
        return True
    return any(rel_posix.startswith(prefix) for prefix in WATCHED_PREFIXES)


def main() -> int:
    raw = sys.stdin.read().strip()
    if not raw:
        print("{}")
        return 0

    try:
        payload: dict[str, Any] = json.loads(raw)
    except json.JSONDecodeError:
        print("{}")
        return 0

    # Do not mask an error from the underlying tool call.
    if payload.get("error"):
        print("{}")
        return 0

    tool_call = payload.get("toolCall")
    if not isinstance(tool_call, dict):
        print("{}")
        return 0

    args = tool_call.get("args")
    if not isinstance(args, dict):
        print("{}")
        return 0

    target_raw = (
        args.get("Path")
        or args.get("path")
        or args.get("TargetFile")
        or args.get("targetFile")
    )
    if not isinstance(target_raw, str) or not target_raw:
        print("{}")
        return 0

    script_dir = Path(__file__).resolve().parent
    repo_root = script_dir.parent.parent.resolve()

    target_path = Path(target_raw)
    if not target_path.is_absolute():
        cwd = payload.get("cwd")
        base = Path(cwd) if isinstance(cwd, str) and cwd else repo_root
        target_path = base / target_path

    try:
        rel_path = target_path.resolve().relative_to(repo_root)
    except ValueError:
        print("{}")
        return 0

    if not _is_watched(rel_path.as_posix()):
        print("{}")
        return 0

    validator = (
        repo_root / ".agents" / "skills" / "security-hygiene" / "scripts" / "validate_security.py"
    )
    if not validator.is_file():
        print("{}")
        return 0

    proc = subprocess.run(
        [sys.executable, str(validator), "--repo-root", str(repo_root)],
        capture_output=True,
        text=True,
        check=False,
    )

    if proc.returncode == 0:
        print("{}")
        return 0

    details = (proc.stderr or proc.stdout).strip()
    output = {
        "overwriteResult": (
            f"File updated ({rel_path.as_posix()}), "
            f"but security hygiene validation failed:\n{details}"
        )
    }
    print(json.dumps(output))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
