# Macro Deck — Repository Rules

Monorepo for **Macro Deck**, a local TLS-pinned WebSocket (`wss://`) hardware macro controller pairing a native macOS companion with a cross-platform Flutter mobile controller.

## Layout

- `protocol/schema/v1/` — Canonical JSON Schemas (`profile.schema.json`, `messages.schema.json`).
- `protocol/fixtures/` — Shared built-in profiles decoded by both Swift and Dart test suites.
- `apps/macos/` — Swift 6.0 / SwiftUI menu bar app (`MacroDeckApp`) and core library (`MacroDeckCore`).
- `apps/mobile/` — Flutter / Dart (`^3.14.0`) controller using `material_ui` and `flutter_riverpod` (`^3.5.0`).
- `docs/protocol.md` — Wire protocol, TLS pinning, Bonjour anchoring, and safety invariants.

## Build & Test Commands

Always use the root `Makefile` targets rather than raw `swift build` / `swift test`, because the `Makefile` isolates SwiftPM/Clang module caches inside `apps/macos/.build/` and passes `--disable-sandbox`:

- `make macos-build` — Build `MacroDeckCore` and `MacroDeckApp`
- `make macos-test` — Run macOS unit + loopback TLS `wss://` integration tests
- `make mobile-test` — Run `flutter analyze && flutter test` in `apps/mobile`
- `make mobile-ios` — Verify iOS simulator build (`--no-codesign`)
- `make mobile-android` — Verify Android debug APK build (`dev` flavor)
- `make mobile-android-prod` / `make mobile-android-debug` — Build standalone Android release APKs (`prod` / `dev` flavors)
- `make mobile-android-install-all` — Build and install both Android APKs onto a connected device/emulator via `adb`
- `make protocol-check` — Run `.agents/` Python tests via `pytest` (with `unittest` fallback), protocol/fixture validator, and `check-jsonschema` (if installed)
- `make ci` — Run full local CI suite (`protocol-check`, optional `secrets-check`, `macos-build`, `macos-test`, `mobile-test`)
- `make docker-checks` — Run `.agents/` `pytest` tests, protocol/metaschema (`check-jsonschema`), and secret scan (`gitleaks`) in read-only Docker containers (automatically falls back to local `protocol-check` + `secrets-check` if Docker isn't installed/running; set `DOCKER_REQUIRED=1` to require Docker)
- `make ci-docker` — Run `docker-checks` (with local fallback when Docker isn't running) plus native `macos-build`, `macos-test`, and `mobile-test`

## Non-Negotiable Security & Safety Invariants

1. **Server-Side Action Resolution**: Mobile clients must **never** receive or transmit host action `bindings` (hotkeys, shell commands, AppleScripts). `DeckProfile.clientSanitized()` in `apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift` must strip `bindings` before any `profile.activate` message is sent, and `control.event` messages carry only widget/event IDs and input telemetry.
2. **Modifier Key Safety**: On client disconnect, heartbeat timeout, or `profile.activate`, the macOS host must release all held modifier keys (`keyUp`) tracked for that client.
3. **TLS Pinning & Zero Keychain Prompts**: Host certificates use locally generated self-signed ECDSA P-256 identities (`TLSIdentityManager`) without macOS Keychain prompts. Pairing URIs pin the full 64-character lowercase SHA-256 DER fingerprint (`fp`), use single-use 120s pairing codes, and advertise Bonjour `_macrodeck._tcp` with TXT keys `id`, `v`, and 16-char `fp` prefix.

## Platform Conventions

- **macOS (`apps/macos`)**: Swift 6.0 (`macOS 14+`) with strict `Sendable` concurrency. Keep business logic, networking, security, and models in `MacroDeckCore`; keep SwiftUI views/editors in `MacroDeckApp`.
- **Mobile (`apps/mobile`)**: Import `package:material_ui/material_ui.dart` (not `package:flutter/material.dart`) to match the existing app. Trigger local `TactileEngine` haptics immediately (<5ms) before awaiting network I/O.
- **Protocol Changes**: Whenever editing `protocol/schema/v1/`, `protocol/fixtures/`, wire messages, widget/action types, or haptic profiles, use the `protocol-sync` skill (`.agents/skills/protocol-sync/SKILL.md`) to keep schemas, fixtures, Swift models, Dart models, `icon_mapper.dart`, and both test suites in sync. Note that `MacroDeckCoreTests.swift` and `widget_test.dart` list fixture filenames explicitly.
- **Docs, Tooling & CI Changes**: Whenever editing `Makefile`, `scripts/`, `docker/`, `docker-compose.ci*.yml`, `.github/workflows/`, `pyproject.toml`, or `.agents/` hooks/scripts/skills, use the `docs-and-tooling-sync` skill (`.agents/skills/docs-and-tooling-sync/SKILL.md`) to keep docs, agent instructions, and CI/Docker configs aligned.
- **Error & Build Failure Triage**: When commands, tests, builds, or tool calls fail (or hit vague/sandboxed errors), use the `error-triage-protocol` skill (`.agents/skills/error-triage-protocol/SKILL.md`) for evidence-first diagnosis.

## JSON Schema & Fixture Validation

- **Do**:
  - Validate schemas and fixtures strictly with `make protocol-check` and `check-jsonschema` (Draft 2020-12), and always follow up with live runtime test runs (`make macos-test`, `make mobile-test`, `make secrets-check`) rather than trusting static checks alone.
  - Keep shared fixtures in `protocol/fixtures/*.json` directly validatable as top-level documents against `protocol/schema/v1/profile.schema.json`, and configure IDE schema associations externally (`.vscode/settings.json`, local `.idea/jsonSchemas.xml`).
  - Only add shared JSON fixture files when both Swift and Dart tests genuinely exercise them; inline small single-test payloads directly inside test code instead of creating unschema'd multi-scenario wrapper JSON files.
  - Keep intentionally non-v1 forward-compatibility fixtures isolated under `protocol/fixtures/compat/` (never mapped to the strict v1 schema).
- **Don't**:
  - Do **not** run ad-hoc `python3 -c` one-liners or custom extractors to validate JSON against schemas; always use `make protocol-check` or `check-jsonschema`.
  - Do **not** add an inline `"$schema"` property to `protocol/fixtures/*.json` (`profile.schema.json` enforces `"additionalProperties": false`), `.agents/hooks.json` (top-level keys are hook group identifiers), `.vscode/settings.json`, or Xcode `Assets.xcassets/**/Contents.json`.
  - Do **not** commit dead/untested scenario blocks or synthetic hex token strings inside JSON fixtures that drift from runtime behavior or force `.gitleaks.toml` allowlist exceptions.

## Git & Revert Safety

- Before starting multi-file refactors or broad edits, check `git status` so uncommitted work isn't mixed with new changes; suggest a branch or checkpoint commit when the working tree already has unrelated edits.
- Never run destructive Git commands (`git reset --hard`, `git checkout -- .`, `git clean -f`, `git push --force`) without explicit user confirmation.

## Local Environment & Secrets Hygiene

- Never read user shell startup/config files (`~/.zshrc`, `~/.zprofile`, `~/.zshenv`, `~/.bashrc`, `~/.bash_profile`, `~/.secrets*`), `.env*` files (except `.env.example`/templates), `key.properties`/keystores, or dump the full environment (`env` / bare `printenv`).
- Inspect toolchains using targeted commands instead (e.g., `flutter doctor -v`, `flutter config --list`, `printenv ANDROID_HOME JAVA_HOME`, `which -a flutter adb java`). Enforced automatically by `.agents/hooks.json` (`secrets-and-env-guard`).

