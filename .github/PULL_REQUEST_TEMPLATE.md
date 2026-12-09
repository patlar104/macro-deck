## Summary

<!-- Describe what this PR changes and why. -->

## Verification

- [ ] `make protocol-check`
- [ ] `make secrets-check`
- [ ] `make mobile-test`
- [ ] `make macos-build` & `make macos-test` (if macOS files changed)

## Security & Protocol Checklist

- [ ] No host action `bindings` are exposed to mobile clients (`DeckProfile.clientSanitized()` invariant preserved)
- [ ] Modifier `keyUp` release safety and TLS pinning invariants are preserved
- [ ] Protocol schemas, fixtures, Swift models, Dart models, and icon tokens remain in sync (if protocol changed)
- [ ] No real secrets, credentials, or private keys were committed
