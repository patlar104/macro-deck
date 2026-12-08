#!/usr/bin/env python3
"""Antigravity PreToolUse hook: blocks reading shell configs, secret files, or dumping full env.

Follows the Antigravity PreToolUse contract:
- Always exits 0 (non-zero exits fail open in Antigravity CLI v1.5.25+).
- Outputs {"decision": "deny", "reason": "..."} to block.
- Outputs {"decision": "allow"} to permit execution.
"""

from __future__ import annotations

import json
import os
import re
import shlex
import sys
from pathlib import Path
from typing import Any

SAFE_ENV_TEMPLATES = {
    ".env.example",
    ".env.sample",
    ".env.template",
    ".env.dist",
}

SENSITIVE_BASENAMES = {
    ".zshrc",
    ".zprofile",
    ".zshenv",
    ".zlogin",
    ".zlogout",
    ".bashrc",
    ".bash_profile",
    ".bash_login",
    ".profile",
    ".netrc",
    ".npmrc",
    ".pypirc",
    ".git-credentials",
    "key.properties",
}

SENSITIVE_HOME_DIRS = (
    ".ssh",
    ".aws",
    ".gnupg",
    ".kube",
)

SENSITIVE_EXTENSIONS = (
    ".keystore",
    ".jks",
    ".p12",
    ".pfx",
)

SENSITIVE_FILE_REF_RE = re.compile(
    r"""(?<![\w.-])(?:~|\$HOME|\$\{HOME\}|/Users/[^/\s'"]+|/home/[^/\s'"]+)/(?:"""
    r"""\.z(?:shrc|shenv|profile|login|logout)|"""
    r"""\.bash(?:rc|_profile|_login)|"""
    r"""\.profile|"""
    r"""\.secrets[^\s'"]*|"""
    r"""\.netrc|\.npmrc|\.pypirc|\.git-credentials|"""
    r"""\.(?:ssh|aws|gnupg|kube)(?:/[^\s'"]*)?"""
    r""")(?![\w.-])""",
    re.IGNORECASE,
)

ENV_FILE_REF_RE = re.compile(
    r"""(?:^|[\s'"=/])(\.env(?:\.[A-Za-z0-9._-]+)?)(?:$|[\s'"])""",
)

KEYSTORE_REF_RE = re.compile(
    r"""(?:^|[\s'"=/])(?:key\.properties|[^\s'"/]+\.(?:keystore|jks|p12|pfx))(?:$|[\s'"])""",
    re.IGNORECASE,
)

# Common command-chaining separators in shell snippets.
SHELL_SPLIT_RE = re.compile(r"\s*(?:&&|\|\||;|\||\n)\s*")

GUIDANCE = (
    "Use targeted toolchain checks instead (for example: 'flutter doctor -v', "
    "'flutter config --list', 'printenv ANDROID_HOME JAVA_HOME', or 'which -a flutter adb java')."
)


def allow() -> int:
    print(json.dumps({"decision": "allow"}))
    return 0


def deny(reason: str) -> int:
    print(json.dumps({"decision": "deny", "reason": f"{reason} {GUIDANCE}"}))
    return 0


def _is_sensitive_path(raw_path: str) -> str | None:
    expanded = os.path.expanduser(raw_path.strip())
    if not expanded:
        return None

    path = Path(expanded)
    name = path.name
    lower_name = name.lower()

    if lower_name in SENSITIVE_BASENAMES:
        return f"Blocked access to sensitive config file '{name}'."

    if lower_name.startswith(".secrets"):
        return f"Blocked access to secrets file '{name}'."

    if lower_name == ".env" or (
        lower_name.startswith(".env.") and lower_name not in SAFE_ENV_TEMPLATES
    ):
        return f"Blocked access to environment secrets file '{name}'."

    if any(lower_name.endswith(ext) for ext in SENSITIVE_EXTENSIONS):
        return f"Blocked access to signing/keystore file '{name}'."

    home = Path.home().resolve()
    try:
        resolved = path.resolve() if path.is_absolute() else None
    except OSError:
        resolved = None

    for candidate in (path, resolved):
        if candidate is None:
            continue
        parts = candidate.parts
        for sensitive_dir in SENSITIVE_HOME_DIRS:
            if sensitive_dir in parts:
                try:
                    if candidate.is_absolute():
                        candidate.relative_to(home / sensitive_dir)
                        return f"Blocked access to sensitive directory '~/{sensitive_dir}'."
                except ValueError:
                    pass

    return None


def _split_shell_segments(command: str) -> list[list[str]]:
    """Split a shell command into token lists per pipeline/chained segment, respecting quotes."""
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|\n")
        lexer.whitespace = " \t\r"
        raw_tokens = list(lexer)
    except ValueError:
        return [seg.split() for seg in SHELL_SPLIT_RE.split(command) if seg.strip()]

    segments: list[list[str]] = []
    current: list[str] = []
    for tok in raw_tokens:
        if tok and all(ch in ";&|\n" for ch in tok):
            if current:
                segments.append(current)
                current = []
        else:
            current.append(tok)
    if current:
        segments.append(current)
    return segments


def _is_bare_env_dump_tokens(tokens: list[str]) -> str | None:
    """Detect bare `env`, `printenv` (with no var args), or `export -p` dumps."""
    if not tokens:
        return None

    # Skip leading KEY=VAL inline assignments.
    idx = 0
    while idx < len(tokens) and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tokens[idx]):
        idx += 1
    if idx >= len(tokens):
        return None

    cmd = Path(tokens[idx]).name
    rest = tokens[idx + 1 :]

    if cmd == "env":
        # Allow `env bash ...`, `env -u FOO cmd ...`, `env KEY=VAL cmd ...`.
        # Deny bare `env` or `env` with only flags/assignments and no command.
        arg_idx = 0
        while arg_idx < len(rest):
            tok = rest[arg_idx]
            if tok == "--":
                arg_idx += 1
                break
            if tok in ("-u", "--unset", "-C", "--chdir", "-S", "--split-string"):
                arg_idx += 2
                continue
            if tok.startswith("-") or "=" in tok:
                arg_idx += 1
                continue
            break
        if arg_idx >= len(rest):
            return "Blocked full environment dump ('env')."
        return None

    if cmd == "printenv":
        # Allow `printenv ANDROID_HOME` / `printenv ANDROID_HOME JAVA_HOME`.
        # Deny bare `printenv` (no variable names).
        var_args = [t for t in rest if not t.startswith("-")]
        if not var_args:
            return "Blocked full environment dump ('printenv' without explicit variable names)."
        return None

    if cmd == "export":
        if not rest or all(t == "-p" for t in rest):
            return "Blocked full environment dump ('export -p')."
        return None

    if cmd == "declare" and any(t in ("-x", "-xp", "-px") for t in rest):
        non_flags = [t for t in rest if not t.startswith("-")]
        if not non_flags:
            return "Blocked full environment dump ('declare -x')."

    return None


def _check_shell_command(command: str) -> str | None:
    if SENSITIVE_FILE_REF_RE.search(command):
        return "Blocked shell command referencing a user shell startup or secret file."

    for match in ENV_FILE_REF_RE.finditer(command):
        env_name = match.group(1).lower()
        if env_name not in SAFE_ENV_TEMPLATES:
            return f"Blocked shell command referencing environment file '{match.group(1)}'."

    if KEYSTORE_REF_RE.search(command):
        return "Blocked shell command referencing Android signing/keystore credentials."

    for tokens in _split_shell_segments(command):
        # Also inspect inner command passed to `zsh -c '...'` / `bash -c '...'`.
        env_err = _is_bare_env_dump_tokens(tokens)
        if env_err:
            return env_err
        if len(tokens) >= 3 and Path(tokens[0]).name in ("sh", "bash", "zsh"):
            for i, tok in enumerate(tokens[:-1]):
                if tok in ("-c", "-lc", "-ic", "-lic") or (
                    tok.startswith("-") and "c" in tok[1:] and tok[1:].isalpha()
                ):
                    inner = tokens[i + 1]
                    for inner_tokens in _split_shell_segments(inner):
                        inner_err = _is_bare_env_dump_tokens(inner_tokens)
                        if inner_err:
                            return inner_err

    return None


def evaluate(payload: dict[str, Any]) -> tuple[str, str | None]:
    tool_call = payload.get("toolCall")
    if isinstance(tool_call, dict):
        args = tool_call.get("args")
    else:
        args = payload.get("tool_input")

    if not isinstance(args, dict):
        return ("allow", None)

    for key in (
        "absolutePath",
        "absolute_path",
        "Path",
        "path",
        "TargetFile",
        "targetFile",
        "target_file",
        "SearchPath",
        "directory",
    ):
        val = args.get(key)
        if isinstance(val, str) and val.strip():
            reason = _is_sensitive_path(val)
            if reason:
                return ("deny", reason)

    for key in ("command", "CommandLine", "commandLine"):
        val = args.get(key)
        if isinstance(val, str) and val.strip():
            reason = _check_shell_command(val)
            if reason:
                return ("deny", reason)

    return ("allow", None)


def main() -> int:
    raw = sys.stdin.read().strip()
    if not raw:
        return allow()

    try:
        payload: dict[str, Any] = json.loads(raw)
    except json.JSONDecodeError:
        return allow()

    decision, reason = evaluate(payload)
    if decision == "deny" and reason:
        return deny(reason)
    return allow()


if __name__ == "__main__":
    raise SystemExit(main())
