# Copilot instructions

## Build, test, and lint

Run Swift commands through the root `Makefile`; its targets isolate SwiftPM and Clang caches under `apps/macos/.build/` and pass `--disable-sandbox`.

```bash
make macos-build
make macos-test
make mobile-test       # flutter analyze && flutter test
make mobile-ios        # iOS simulator build, no code signing
make protocol-check
make ci
```

For one Swift test, run through `scripts/macos-swift.sh` (which keeps the isolated cache and sandbox flags) with a SwiftPM test filter:

```bash
./scripts/macos-swift.sh test --filter "MacroDeckCoreTests/testContextMatcherPrecedenceRules"
```

Replace the filter with `MacroDeckCoreTests/<testName>` to run another test in `apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift`.

Run one Flutter test by file and name:

```bash
cd apps/mobile && flutter test test/widget_test.dart --plain-name 'normalizes angle deltas cleanly across -pi/+pi branch cut'
```

Run `cd apps/mobile && flutter analyze` for analysis without tests. `make protocol-check` runs `.agents/` Python tests via `pytest` (with `unittest` fallback), `validate_protocol.py`, and, when installed, `check-jsonschema`. `make docker-checks` runs those checks and `gitleaks` in read-only Docker containers (falling back to local `protocol-check` + `secrets-check` when Docker isn't installed or running; set `DOCKER_REQUIRED=1` to require Docker), and `make ci-docker` adds native builds and tests.

## Architecture

- `protocol/schema/v1/` defines the shared profile and message formats; `protocol/fixtures/` supplies profiles consumed by both platform test suites. See `docs/protocol.md` for the pairing, transport, and safety contract.
- The macOS app is split between SwiftUI in `MacroDeckApp` and services/business logic in `MacroDeckCore`. `MacroDeckCoordinator` connects profile storage and context matching to the TLS WebSocket server, pairing manager, and action router. The host resolves widget events against local profile bindings and pushes profile activations and state patches.
- The mobile app uses Riverpod: `DeckController` coordinates paired-host storage, Bonjour discovery, the TLS WebSocket transport, app state, and haptics; the deck screen renders the active profile and sends widget events. The transport resolves hosts by stable Bonjour identity and verifies the pinned certificate fingerprint before exchanging messages.
- Pairing uses a short-lived, single-use code to establish a persisted device token. Returning connections authenticate with that token; both paths use TLS certificate pinning. Mobile clients receive sanitized profiles and send event telemetry, never host action bindings.

## Repository-specific conventions

- Treat protocol changes as cross-platform changes. Before editing schemas, fixtures, wire messages, widget/action types, haptic profiles, or logical icon tokens, follow `.agents/skills/protocol-sync/SKILL.md`. Keep the schemas, fixtures, Swift and Dart models, icon mapping, docs, and both test suites aligned; fixture filenames are listed explicitly in the macOS and Flutter tests.
- When editing `Makefile`, `scripts/`, `docker/`, `.github/workflows/`, `pyproject.toml`, or `.agents/` hooks/scripts/skills, follow `.agents/skills/docs-and-tooling-sync/SKILL.md` so docs, agent instructions, and CI/Docker configs stay aligned.
- When diagnosing failed commands, tests, builds, or tool calls, follow `.agents/skills/error-triage-protocol/SKILL.md` for evidence-first triage.
- Preserve the host-only action boundary: `DeckProfile.clientSanitized()` must strip bindings before profile messages are sent. Control events identify widgets and input telemetry only. Release held modifier keys on disconnect, heartbeat timeout, and profile activation.
- Keep Swift business logic, networking, security, and models in `MacroDeckCore`; keep SwiftUI in `MacroDeckApp`. Maintain Swift 6 `Sendable` correctness.
- In Flutter UI, import `package:material_ui/material_ui.dart`, not `package:flutter/material.dart`. Trigger local `TactileEngine` feedback immediately before awaiting network work.
- Keep protocol and TLS behavior consistent with `docs/protocol.md`: pairing URIs pin the full lowercase SHA-256 DER fingerprint, and Bonjour advertises `_macrodeck._tcp` with `id`, `v`, and the fingerprint prefix.
- Validate JSON schemas and fixtures strictly with `make protocol-check` and `check-jsonschema` (never ad-hoc `python3 -c` snippets), and always verify changes with live `make macos-test` and `make mobile-test` runs. Never add inline `"$schema"` to strict `protocol/fixtures/*.json` files, `.agents/hooks.json`, `.vscode/settings.json`, or Xcode `Contents.json`, and do not create unschema'd multi-scenario wrapper JSON fixtures when inline test payloads suffice.
