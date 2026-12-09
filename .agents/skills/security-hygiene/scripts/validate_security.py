#!/usr/bin/env python3
"""Validate Macro Deck security CI workflows, Dependabot config, Gitleaks config, and governance files.

Pure Python 3.12 stdlib validator with optional check-jsonschema integration when available on PATH.
"""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

REQUIRED_NON_EMPTY_FILES = (
    "LICENSE",
    "SECURITY.md",
    ".github/CODEOWNERS",
    ".github/dependabot.yml",
    ".github/workflows/security.yml",
    ".gitleaks.toml",
)

USES_RE = re.compile(r"^\s*(?:-\s*)?uses:\s*['\"]?([^'\"#\s]+)['\"]?")
SHA_PINNED_RE = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")
WRITE_ALL_RE = re.compile(r"^\s*permissions:\s*write-all\b", re.MULTILINE)
TOP_LEVEL_PERMS_RE = re.compile(r"^permissions:\s*(?:\n[ \t]+contents:\s*read\b|read-all\b)", re.MULTILINE)
BROAD_PATH_ALLOWLIST_PATTERNS = {
    ".*",
    "^.*$",
    ".+",
    "^.*$",
    "apps/",
    "^apps/",
    "protocol/",
    "^protocol/",
}


def validate_required_files(repo_root: Path, errors: list[str]) -> None:
    for rel in REQUIRED_NON_EMPTY_FILES:
        path = repo_root / rel
        if not path.is_file():
            errors.append(f"Missing required security/governance file: {rel}")
        elif not path.read_text(encoding="utf-8").strip():
            errors.append(f"Required security/governance file is empty: {rel}")


def validate_gitleaks_config(repo_root: Path, errors: list[str]) -> None:
    path = repo_root / ".gitleaks.toml"
    if not path.is_file():
        return
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except tomllib.TOMLDecodeError as exc:
        errors.append(f".gitleaks.toml: invalid TOML syntax: {exc}")
        return

    allowlist = data.get("allowlist")
    allowlists: list[dict] = []
    if isinstance(allowlist, dict):
        allowlists.append(allowlist)
    elif isinstance(allowlist, list):
        allowlists.extend(item for item in allowlist if isinstance(item, dict))

    rules = data.get("rules")
    if isinstance(rules, list):
        for rule in rules:
            if isinstance(rule, dict):
                rule_al = rule.get("allowlist")
                if isinstance(rule_al, dict):
                    allowlists.append(rule_al)
                elif isinstance(rule_al, list):
                    allowlists.extend(item for item in rule_al if isinstance(item, dict))

    for idx, entry in enumerate(allowlists):
        paths = entry.get("paths")
        if isinstance(paths, list):
            for pat in paths:
                if isinstance(pat, str) and pat.strip() in BROAD_PATH_ALLOWLIST_PATTERNS:
                    errors.append(
                        f".gitleaks.toml: overly broad allowlist path pattern {pat!r} (allowlist #{idx + 1})"
                    )


def validate_workflows(repo_root: Path, errors: list[str], warnings: list[str]) -> None:
    workflows_dir = repo_root / ".github" / "workflows"
    if not workflows_dir.is_dir():
        errors.append("Missing .github/workflows directory")
        return

    workflow_files = sorted(
        p for p in workflows_dir.iterdir() if p.is_file() and p.suffix in {".yml", ".yaml"}
    )
    if not workflow_files:
        errors.append("No workflow YAML files found in .github/workflows/")
        return

    for wf in workflow_files:
        rel = wf.relative_to(repo_root)
        text = wf.read_text(encoding="utf-8")

        if WRITE_ALL_RE.search(text):
            errors.append(f"{rel}: 'permissions: write-all' is forbidden; use least-privilege permissions")

        if wf.name == "security.yml":
            _validate_security_workflow(rel, text, errors)
        else:
            if not TOP_LEVEL_PERMS_RE.search(text):
                warnings.append(f"{rel}: consider adding top-level 'permissions: contents: read'")


def _validate_security_workflow(rel: Path, text: str, errors: list[str]) -> None:
    if not TOP_LEVEL_PERMS_RE.search(text):
        errors.append(f"{rel}: must declare top-level 'permissions:' with 'contents: read'")

    for lineno, line in enumerate(text.splitlines(), start=1):
        match = USES_RE.match(line)
        if not match:
            continue
        ref = match.group(1)
        if ref.startswith("./") or ref.startswith("docker://"):
            continue
        if not SHA_PINNED_RE.match(ref):
            errors.append(
                f"{rel}:{lineno}: action {ref!r} must be pinned to a full 40-char commit SHA"
            )

    if "upload-sarif" in text and "head.repo.full_name == github.repository" not in text:
        errors.append(
            f"{rel}: upload-sarif step must guard against fork PRs "
            "(github.event.pull_request.head.repo.full_name == github.repository)"
        )

    if "gitleaks" in text:
        if '--log-opts="HEAD"' not in text and "--log-opts=HEAD" not in text:
            errors.append(
                f"{rel}: gitleaks git scan must include --log-opts=\"HEAD\" so unmerged branches do not break scans"
            )
        if "--redact" not in text:
            errors.append(f"{rel}: gitleaks scan must pass --redact")
        if "sha256sum -c" not in text:
            errors.append(f"{rel}: downloaded gitleaks release tarball must be verified with 'sha256sum -c'")


def validate_issue_config(repo_root: Path, errors: list[str]) -> None:
    config_path = repo_root / ".github" / "ISSUE_TEMPLATE" / "config.yml"
    if not config_path.is_file():
        errors.append("Missing .github/ISSUE_TEMPLATE/config.yml")
        return
    text = config_path.read_text(encoding="utf-8")
    if "security/advisories/new" not in text:
        errors.append(
            ".github/ISSUE_TEMPLATE/config.yml: must link security reports to security/advisories/new"
        )


def validate_external_schemas(
    repo_root: Path,
    errors: list[str],
    warnings: list[str],
    *,
    skip_external: bool,
    require_jsonschema: bool,
) -> None:
    if skip_external:
        return

    tool = shutil.which("check-jsonschema")
    if not tool:
        msg = "check-jsonschema not on PATH; skipping GitHub Workflows & Dependabot schema checks"
        if require_jsonschema:
            errors.append(msg)
        else:
            warnings.append(msg)
        return

    workflows_dir = repo_root / ".github" / "workflows"
    if workflows_dir.is_dir():
        wf_files = sorted(
            str(p) for p in workflows_dir.iterdir() if p.is_file() and p.suffix in {".yml", ".yaml"}
        )
        if wf_files:
            proc = subprocess.run(
                [tool, "--builtin-schema", "vendor.github-workflows", *wf_files],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout).strip()
                errors.append(f"check-jsonschema (vendor.github-workflows) failed:\n{detail}")

    dependabot = repo_root / ".github" / "dependabot.yml"
    if dependabot.is_file():
        proc = subprocess.run(
            [tool, "--builtin-schema", "vendor.dependabot", str(dependabot)],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            errors.append(f"check-jsonschema (vendor.dependabot) failed:\n{detail}")


def validate_repo(
    repo_root: Path,
    *,
    skip_external: bool = False,
    require_jsonschema: bool = False,
) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    validate_required_files(repo_root, errors)
    validate_gitleaks_config(repo_root, errors)
    validate_workflows(repo_root, errors, warnings)
    validate_issue_config(repo_root, errors)
    validate_external_schemas(
        repo_root,
        errors,
        warnings,
        skip_external=skip_external,
        require_jsonschema=require_jsonschema,
    )
    return errors, warnings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate Macro Deck security and CI hygiene.")
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path(__file__).resolve().parents[4],
        help="Path to repository root",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Treat warnings as errors",
    )
    parser.add_argument(
        "--skip-external",
        action="store_true",
        help="Skip external check-jsonschema schema validation",
    )
    parser.add_argument(
        "--require-jsonschema",
        action="store_true",
        help="Fail if check-jsonschema is not installed on PATH",
    )
    args = parser.parse_args(argv)

    repo_root = args.repo_root.resolve()
    errors, warnings = validate_repo(
        repo_root,
        skip_external=args.skip_external,
        require_jsonschema=args.require_jsonschema,
    )

    for warning in warnings:
        print(f"WARNING: {warning}", file=sys.stderr)
    for error in errors:
        print(f"ERROR: {error}", file=sys.stderr)

    if errors or (args.strict and warnings):
        return 1

    print(f"Security hygiene validation OK ({len(warnings)} warning(s)).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
