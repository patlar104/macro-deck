# Contributing to Macro Deck

Thank you for your interest in contributing to **Macro Deck**!

## Development Setup

Macro Deck is a monorepo with three main areas:

- `protocol/` — Canonical v1 JSON Schemas (`protocol/schema/v1/`) and shared cross-language fixtures (`protocol/fixtures/`)
- `apps/macos/` — Native Swift 6.0 / SwiftUI menu bar companion (`macOS 14+`)
- `apps/mobile/` — Cross-platform Flutter / Dart (`^3.14.0`) controller

Always use the root `Makefile` targets rather than raw `swift build` / `swift test`:

```bash
make protocol-check   # Protocol validator unit tests, fixture/icon sync, and Draft 2020-12 schema checks
make secrets-check    # Local Gitleaks scan using .gitleaks.toml
make macos-build      # Build MacroDeckCore and MacroDeckApp (macOS)
make macos-test       # Run Swift unit and loopback wss:// integration tests (macOS)
make mobile-test      # Run flutter analyze && flutter test in apps/mobile
make ci               # Run the full local verification suite
```

## Protocol & Cross-Language Changes

Whenever modifying `protocol/schema/v1/`, `protocol/fixtures/`, wire messages, widget/action types, haptic profiles, or icon tokens, keep all of the following in sync and run `make protocol-check`:

- `protocol/schema/v1/` and `protocol/fixtures/`
- `apps/macos/Sources/MacroDeckCore/Protocol/` and `apps/macos/Tests/MacroDeckCoreTests/`
- `apps/mobile/lib/core/protocol/` and `apps/mobile/test/`

See `AGENTS.md` and `docs/protocol.md` for architecture conventions and wire protocol details.

## Non-Negotiable Security & Safety Rules

1. Never expose host action `bindings` to mobile clients (`DeckProfile.clientSanitized()` must strip them).
2. Always release held modifier keys (`keyUp`) on disconnect, heartbeat timeout, or profile switches.
3. Preserve ECDSA P-256 TLS pinning and single-use pairing code invariants.
4. Never commit real credentials, certificates, private keys, or secrets (all PRs are scanned by Gitleaks).

## Pull Requests

- Keep pull requests focused and include tests for new behavior or bug fixes.
- Run the relevant `make` checks before opening a PR.
- For security vulnerabilities, follow [`SECURITY.md`](SECURITY.md) instead of opening a public issue or PR.
