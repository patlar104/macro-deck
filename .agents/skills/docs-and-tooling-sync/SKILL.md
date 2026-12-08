---
name: docs-and-tooling-sync
description: >-
  Use this skill whenever adding, modifying, or removing Makefile targets,
  build/install scripts (scripts/), CI workflows (.github/workflows/), Docker CI
  configs (docker/, docker-compose.ci*.yml), Python test config (pyproject.toml),
  or agent hooks/scripts/skills (.agents/) to keep documentation, agent
  instructions, and CI environments aligned.
---

# Macro Deck Docs & Tooling Sync Runbook

When build targets, test runners, Docker/CI pipelines, or `.agents/` automation change, update all dependent instructions and configs in the same change so docs and agents never drift behind reality.

## 1. Sync Map by Change Type

| Changed Area | Must Also Review & Sync |
|---|---|
| `Makefile` targets or flags (e.g., `protocol-check`, `docker-checks`, `macos-*`, `mobile-*`) | `AGENTS.md`, `README.md` ("Running Tests & CI"), `.github/copilot-instructions.md`, and any referencing `SKILL.md` |
| `scripts/` (e.g., `macos-swift.sh`, `install-*.sh`, `package-macos-app.sh`) | `Makefile`, `AGENTS.md`, `.github/copilot-instructions.md` (especially single-test command examples) |
| Python test/schema dependencies (`pytest`, `check-jsonschema`, `pyproject.toml`) | `Makefile`, `docker/ci.Dockerfile`, `.github/workflows/ci.yml`, `.gitignore`, `README.md` |
| `.agents/hooks.json` or `.agents/scripts/*.py` | Include CLI, client (`client_*`), and Android Studio MCP (`studio_*` / `mcp_ide-tools_studio_*`) tool matchers + arg names (`Path`, `path`, `TargetFile`, `targetFile`, `target_file`, `absolutePath`, `absolute_path`, `tool_input`); add/update unit tests discovered by `pytest` |
| `.agents/skills/*` | Reference the new or renamed skill in `AGENTS.md` (and `.github/copilot-instructions.md` if applicable) |
| `docker/ci.Dockerfile` or `docker-compose.ci*.yml` | Keep tool versions pinned identically between `docker/ci.Dockerfile` and `.github/workflows/ci.yml`; ensure commands work under `read_only: true`, `network_mode: "none"`, and `.:/repo:ro` (e.g. `pytest -p no:cacheprovider`) |

## 2. Anti-Drift Rules

- **Single source of truth:** Keep `AGENTS.md` as the canonical rule set; keep `.github/copilot-instructions.md` concise and strictly consistent with `AGENTS.md` and `Makefile`.
- **Never document unverified commands:** Every command example in `README.md`, `AGENTS.md`, `.github/copilot-instructions.md`, or a `SKILL.md` must match actual `Makefile` targets and `scripts/` flags (for example, single Swift tests use `./scripts/macos-swift.sh test --filter ...`, not removed `SWIFT_FLAGS`).
- **Keep `docker-checks` resilient:** Preserve automatic fallback to local `protocol-check` + `secrets-check` when Docker is not installed or the daemon is stopped, with `DOCKER_REQUIRED=1` available for strict failure.
- **No inline `"$schema"` in forbidden JSON files:** Never add `"$schema"` to `.agents/hooks.json`, `.vscode/settings.json`, `protocol/fixtures/*.json`, or Xcode `Contents.json`.
- **Discover all `.agents/` Python tests via `pytest`:** Keep `pyproject.toml` configured (`testpaths = [".agents"]`, `norecursedirs = ["__pycache__", ".git"]`, `-p no:cacheprovider`, `--import-mode=importlib`) so every `test_*.py` under `.agents/` runs automatically in local `make protocol-check`, Docker, and GitHub Actions.

## 3. Verify Changes Live

1. Run local Python/protocol tests and schema checks:

   ```bash
   make protocol-check
   ```

2. Verify Docker checks (and local fallback when Docker is stopped):

   ```bash
   make docker-checks
   DOCKER_HOST=unix:///nonexistent.sock make docker-checks
   ```

3. If `scripts/` or build targets changed, run the affected `Makefile` target directly (`make macos-build`, `make macos-test`, `make mobile-test`, etc.).
