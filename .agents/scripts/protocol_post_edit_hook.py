#!/usr/bin/env python3
"""Antigravity PostToolUse hook: validates Macro Deck protocol schemas, fixtures, and Swift/Dart sync.

No-ops immediately ({}) unless the edited/written file is inside <repo>/protocol/ or one of the
cross-language protocol mirror/test files, and the underlying file tool succeeded. Runs
validate_protocol.py with --strict so drift warnings are surfaced immediately via overwriteResult;
on success, returns {} to leave normal tool output intact.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

WATCHED_CROSS_REPO_FILES = frozenset(
    {
        "apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift",
        "apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift",
        "apps/mobile/lib/core/protocol/deck_models.dart",
        "apps/mobile/lib/features/deck/widgets/icon_mapper.dart",
        "apps/mobile/test/widget_test.dart",
    }
)


def _is_watched(rel_posix: str) -> bool:
    return rel_posix.startswith("protocol/") or rel_posix in WATCHED_CROSS_REPO_FILES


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
    if isinstance(tool_call, dict):
        args = tool_call.get("args")
    else:
        args = payload.get("tool_input")

    if not isinstance(args, dict):
        print("{}")
        return 0

    target_raw = next(
        (
            val.strip()
            for key in (
                "absolutePath",
                "absolute_path",
                "Path",
                "path",
                "TargetFile",
                "targetFile",
                "target_file",
            )
            if isinstance((val := args.get(key)), str) and val.strip()
        ),
        None,
    )
    if not target_raw:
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

    validator = repo_root / ".agents" / "skills" / "protocol-sync" / "scripts" / "validate_protocol.py"
    if not validator.is_file():
        print("{}")
        return 0

    proc = subprocess.run(
        [sys.executable, str(validator), "--repo-root", str(repo_root), "--strict"],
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
            f"but protocol validation failed:\n{details}"
        )
    }
    print(json.dumps(output))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
