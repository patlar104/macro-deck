#!/usr/bin/env python3
"""Antigravity PostToolUse hook: validates Macro Deck protocol files after edits.

No-ops immediately ({}) unless the edited/written file is inside <repo>/protocol/
and the underlying file tool succeeded. On validation failure, surfaces errors via
PostToolUse overwriteResult; on success, returns {} to leave normal tool output intact.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any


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
    repo_root = script_dir.parent.parent
    protocol_dir = (repo_root / "protocol").resolve()

    target_path = Path(target_raw)
    if not target_path.is_absolute():
        cwd = payload.get("cwd")
        base = Path(cwd) if isinstance(cwd, str) and cwd else repo_root
        target_path = base / target_path
    try:
        resolved_target = target_path.resolve()
        resolved_target.relative_to(protocol_dir)
    except ValueError:
        print("{}")
        return 0

    validator = repo_root / ".agents" / "skills" / "protocol-sync" / "scripts" / "validate_protocol.py"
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
            f"File updated ({resolved_target.relative_to(repo_root)}), "
            f"but protocol validation failed:\n{details}"
        )
    }
    print(json.dumps(output))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
