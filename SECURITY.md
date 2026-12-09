# Security Policy

## Supported Versions

Security fixes are applied to the latest commit on the `main` branch.

| Branch / Version | Supported |
| --- | --- |
| `main` (latest) | Yes |
| Older commits / forks | No |

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues, pull requests, or discussions.**

Instead, use **GitHub Private Vulnerability Reporting**:

1. Open the repository's **Security** tab: `https://github.com/patlar104/macro-deck/security/advisories/new`
2. Provide a clear description of the issue, affected component(s) (`protocol/`, `apps/macos/`, `apps/mobile/`), reproduction steps, and potential impact.

You can expect an initial acknowledgment within 72 hours and regular updates until a fix is released and coordinated disclosure is agreed upon.

## Security Architecture & Invariants

Macro Deck enforces the following core invariants across the macOS companion and mobile controller:

1. **Server-Side Action Resolution**: Mobile clients never receive or transmit host action `bindings` (hotkeys, shell commands, AppleScripts). `DeckProfile.clientSanitized()` strips all `bindings` before `profile.activate` is sent, and `control.event` messages carry only widget/event IDs and input telemetry.
2. **TLS Pinning & Zero Keychain Prompts**: Host identities use locally generated self-signed ECDSA P-256 certificates (`TLSIdentityManager`). Pairing URIs (`macrodeck://pair?...`) pin the full 64-character lowercase SHA-256 DER fingerprint (`fp`) and use single-use 120-second pairing codes.
3. **Modifier Key Safety**: On client disconnect, heartbeat timeout, or `profile.activate`, the macOS host releases all held modifier keys (`keyUp`) tracked for that client.
4. **Automated CI Verification**: Pull requests and `main` run secret scanning (Gitleaks SARIF), CycloneDX SBOM generation, dependency review, and cross-language protocol schema checks.
