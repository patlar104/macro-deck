---
name: protocol-sync
description: >-
  Use this skill whenever adding, modifying, or removing Macro Deck v1 protocol
  schemas, wire messages, profile fixtures, widget types, action types, haptic
  profiles, or logical icon tokens across Swift (apps/macos) and Dart (apps/mobile).
---

# Macro Deck Protocol Sync Runbook

`protocol/schema/v1/` is the source of truth shared between the Swift macOS host (`MacroDeckCore`) and the Flutter mobile client (`macro_deck_mobile`). Follow this ordered checklist whenever the wire protocol or profile format changes.

## 1. Update Canonical Schemas

- Profile schema: `protocol/schema/v1/profile.schema.json`
- Wire message schema: `protocol/schema/v1/messages.schema.json`
- Keep `"additionalProperties": false` on every object schema so typos and unversioned fields are caught early.
- Preserve the security boundary: server-side `bindings` exist only on host profiles and are never sent over the wire to mobile clients.

## 2. Update Shared Fixtures

- Update existing profiles or add new ones in `protocol/fixtures/*.json`.
- If you add or rename a fixture file, update the explicit fixture filename lists in **both** test suites:
  - `apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift` (`expectedFiles`)
  - `apps/mobile/test/widget_test.dart` (the `'decodes all shared JSON fixtures from protocol/fixtures'` test)

## 3. Mirror Changes in macOS (`apps/macos`)

- Update Codable/Sendable models in `apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift`.
- Verify `DeckProfile.clientSanitized()` still strips all host-only `bindings` (and any new host-only fields) before sending `profile.activate`.
- Update downstream consumers as needed:
  - New action types/fields → `apps/macos/Sources/MacroDeckCore/Actions/ActionExecutor.swift`
  - New message types/lifecycle events → `apps/macos/Sources/MacroDeckCore/Coordinator/MacroDeckCoordinator.swift`
  - New widget/style/config options → `apps/macos/Sources/MacroDeckApp/Editor/WidgetInspectorView.swift` and `DeckEditorWindow.swift`

## 4. Mirror Changes in Mobile (`apps/mobile`)

- Update models and `fromJson` / `toJson` codecs in `apps/mobile/lib/core/protocol/deck_models.dart`.
- If any new logical SF-Symbol icon token is used in a fixture or editor preset, map it in `apps/mobile/lib/features/deck/widgets/icon_mapper.dart` (otherwise mobile falls back to `Icons.grid_view_rounded`).
- Update downstream consumers as needed:
  - New haptic profiles → `apps/mobile/lib/core/haptics/tactile_engine.dart`
  - New wire messages/state patches → `apps/mobile/lib/features/deck/deck_controller.dart` and `apps/mobile/lib/core/transport/tls_websocket_transport.dart`
  - New widget types/configs → `apps/mobile/lib/features/deck/widgets/`

## 5. Update Protocol Documentation

- Update `docs/protocol.md` if handshake messages, QR pairing URI parameters, Bonjour TXT keys, or safety invariants changed.

## 6. Validate End-to-End

1. Run the fast protocol & fixture validator (checks JSON syntax, `profile.schema.json` rules, grid bounds/overlaps, duplicate widget IDs, fixture test registration, and `icon_mapper.dart` coverage):

   ```bash
   python3 .agents/skills/protocol-sync/scripts/validate_protocol.py
   ```

   Pass `--strict` to treat drift warnings (unmapped icon tokens, unregistered fixtures) as failures.

2. Run both platform test suites via the root `Makefile`:

   ```bash
   make macos-test
   make mobile-test
   ```
