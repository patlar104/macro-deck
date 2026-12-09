---
name: security-hygiene
description: >-
  Use this skill whenever modifying .github/workflows/, .github/dependabot.yml,
  .gitleaks.toml, SECURITY.md, LICENSE, .github/CODEOWNERS, issue/PR templates,
  or security-critical host/client code (TLS pinning, pairing, clientSanitized
  binding stripping, modifier keyUp safety) to keep CI security gates and public
  repository invariants from breaking.
---

# Macro Deck Security & CI Hygiene Runbook

`patlar104/macro-deck` is a public repository. Follow this checklist whenever modifying CI workflows, secret-scanning rules, dependency automation, governance files, or security-critical macOS/mobile code.

## 1. GitHub Actions Supply-Chain Rules

- **SHA-pin every action in `.github/workflows/security.yml`**: Always pin `uses:` references to a full 40-character commit SHA with a version comment (e.g., `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`), and prefer Node 24+ releases to avoid runner deprecation warnings.
- **Least-privilege permissions**: Keep top-level `permissions: contents: read` in all workflows and grant elevated scopes (such as `security-events: write`) only on the specific job that needs them. Never use `permissions: write-all`.
- **Fork-PR safety**: Guard `github/codeql-action/upload-sarif` with `github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository` so pull requests from forks still run Gitleaks and fail on leaks without crashing on read-only tokens.
- **Verify downloaded binaries**: When installing release binaries in CI (such as `gitleaks`), pin the exact version and verify its `sha256sum -c` checksum before executing it.
- **Scope Gitleaks git history to `HEAD`**: Keep `--log-opts="HEAD"` and `--redact` on `gitleaks git` in `.github/workflows/security.yml` so unrelated unmerged feature branches cannot break scans on `main` or other PRs.

## 2. Secret Scanning & `.gitleaks.toml` Hygiene

- Keep `.gitleaks.toml` valid TOML and narrow every allowlist entry to explicit synthetic test/fixture paths or specific non-secret patterns.
- Never add catch-all path allowlists (e.g. `.*`, `apps/`, or `protocol/`) and never suppress real credentials, certificates, or tokens.
- Test changes locally with `make secrets-check` (and `gitleaks git --config .gitleaks.toml --redact --log-opts="HEAD" .`).

## 3. Repository Governance & Disclosure Files

- Preserve `LICENSE` (MIT), `SECURITY.md`, `.github/CODEOWNERS`, `.github/dependabot.yml`, `.github/PULL_REQUEST_TEMPLATE.md`, and `.github/ISSUE_TEMPLATE/config.yml`.
- Keep `.github/ISSUE_TEMPLATE/config.yml` linking security reports to GitHub Private Vulnerability Reporting (`security/advisories/new`).
- Keep `.github/dependabot.yml` covering all repo ecosystems (`github-actions`, `pub` in `/apps/mobile`, `swift` in `/apps/macos`, and `docker` in `/docker`).

## 4. Non-Destructive Environment Setup (`.agents/environment.json` & `.agents/scripts/setup_env.sh`)

- Keep `.agents/environment.json` as the single source of truth for cloud/local setup instead of leaving temporary out-of-band scripts behind.
- **Never destructively edit user shell dotfiles**: do not run `sed -i` deletions on `~/.bashrc`, `~/.zshrc`, or `~/.profile`. Prepend required `PATH` exports safely via a `trap`-cleaned atomic temp file so existing `case $- in` guards and user settings stay intact.
- **Never mutate externally managed Python environments**: install Python CLI tools (like `check-jsonschema`) into an isolated venv (e.g., `~/.local/share/macro-deck/venvs/...`) symlinked into `~/.local/bin`, never `pip install --user` or `--break-system-packages`.
- **Verify every downloaded binary**: never pipe `curl`/`wget` directly into `sh`/`bash`; pin release versions and verify SHA-256 checksums (`sha256sum` / `shasum -a 256`) before extracting.

## 5. Non-Negotiable Macro Deck Security Invariants

Whenever touching host or mobile security/protocol code, verify all three invariants still hold:

1. **Server-Side Action Resolution**: `DeckProfile.clientSanitized()` in `apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift` must strip all host `bindings` before any `profile.activate` message is sent.
2. **Modifier Key Safety**: Client disconnect, heartbeat timeout, and `profile.activate` must release all held modifier keys (`keyUp`).
3. **TLS Pinning & Pairing**: Host identities use locally generated self-signed ECDSA P-256 certificates (`TLSIdentityManager`) with full 64-character lowercase SHA-256 DER fingerprint pinning (`fp`) and single-use 120s pairing codes.

## 6. Validate Locally Before Pushing

Run the automated security validator and its unit tests:

```bash
PYTHONDONTWRITEBYTECODE=1 python3 .agents/skills/security-hygiene/scripts/test_validate_security.py
python3 .agents/skills/security-hygiene/scripts/validate_security.py --strict
make protocol-check
make secrets-check
```

## 7. High-Risk PR Review (Optional Read-Only Subagent)

Before opening or merging a PR that modifies `.github/workflows/`, `.gitleaks.toml`, `TLSIdentityManager`, `tls_websocket_transport.dart`, or `DeckProfile.clientSanitized()`, delegate a fresh-context audit to a read-only reviewer subagent (e.g. `research` via `invoke_subagent`) with instructions to review `git diff` for:

- Unpinned GitHub Actions, broadened workflow `permissions`, or missing fork-PR guards
- Overly broad `.gitleaks.toml` allowlists or accidental secrets/keys
- Regressions to `clientSanitized()`, modifier `keyUp` release, or TLS fingerprint pinning
