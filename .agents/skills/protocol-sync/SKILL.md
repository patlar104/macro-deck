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
- Keep `"additionalProperties": false` on strict v1 object schemas so typos and unversioned fields are caught by schema validation; when introducing forward-compatible decoders or negotiated extensions, keep runtime decoders tolerant of unknown fields/values while updating the canonical v1 schemas intentionally.
- Keep shared enums consistent across schemas (e.g. `haptic.preview.profile` in `messages.schema.json` must match `widget.haptic.profile` in `profile.schema.json`).
- Preserve the security boundary: server-side `bindings` exist only on host profiles and are never sent over the wire to mobile clients.
- Remember the distinction between **wire event kinds** (`ControlEventKind`: `press`, `release`, `long_press`, `dial_step`, `center_press`, `center_release`, `slider_change`) and **host profile binding keys** dispatched by `ActionExecutor.swift` (`press`, `release`, `longPress`, `centerPress`, `centerRelease`, `valueChange`, `turnCW`, `turnCCW`).

## 2. Update Shared Fixtures

- Update existing profiles or add new v1 profiles in `protocol/fixtures/*.json`.
- **Do** keep every file in `protocol/fixtures/*.json` a standalone top-level document directly validatable by `check-jsonschema --schemafile protocol/schema/v1/profile.schema.json` (and map it in `.vscode/settings.json` / local `.idea/jsonSchemas.xml` instead of adding inline `"$schema"`).
- **Do** isolate intentionally non-v1 forward-compatibility fixtures under `protocol/fixtures/compat/` (excluded from strict v1 profile schema matching).
- **Don't** add unschema'd multi-scenario wrapper JSON files, dead/untested fixture sections, or synthetic hex tokens that require `.gitleaks.toml` allowlists—inline small handshake/unit-test payloads directly in the Swift and Dart tests instead.
- If you add or rename a top-level v1 fixture file in `protocol/fixtures/*.json`, update the explicit fixture filename lists in **both** test suites:
  - `apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift` (`expectedFiles`)
  - `apps/mobile/test/widget_test.dart` (the `'decodes all shared JSON fixtures from protocol/fixtures'` test)
- Compatibility / forward-compat / handshake scenario fixtures live under `protocol/fixtures/compat/*.json`. `validate_protocol.py` checks them for valid JSON syntax and validates embedded known wire-message envelopes against `messages.schema.json` without rejecting intentional future/unknown fields or widgets.

## 3. Mirror Changes in macOS (`apps/macos`)

- Update Codable/Sendable models and enums in `apps/macos/Sources/MacroDeckCore/Protocol/DeckModels.swift` (an optional `case unknown` sentinel is allowed for tolerant forward-compat decoding).
- Verify `DeckProfile.clientSanitized()` still strips all host-only `bindings` (and any new host-only fields) before sending `profile.activate`.
- Update downstream consumers as needed:
  - New action types/fields or binding keys → `apps/macos/Sources/MacroDeckCore/Actions/ActionExecutor.swift` (and update `VALID_BINDING_KEYS` / `validate_profile_semantics` in `validate_protocol.py` if adding a new binding key or action requirement)
  - New message types/lifecycle events → `apps/macos/Sources/MacroDeckCore/Coordinator/MacroDeckCoordinator.swift`
  - New widget/style/config options → `apps/macos/Sources/MacroDeckApp/Editor/WidgetInspectorView.swift` and `DeckEditorWindow.swift`

## 4. Mirror Changes in Mobile (`apps/mobile`)

- Update models, enums, and `fromJson` / `toJson` codecs in `apps/mobile/lib/core/protocol/deck_models.dart` (host-only action enums intentionally stay macOS-only).
- If any new logical SF-Symbol icon token is used in a fixture or editor preset, map it in `apps/mobile/lib/features/deck/widgets/icon_mapper.dart` (otherwise mobile falls back to `Icons.grid_view_rounded`).
- Update downstream consumers as needed:
  - New haptic profiles → `apps/mobile/lib/core/haptics/tactile_engine.dart`
  - New wire messages/state patches → `apps/mobile/lib/features/deck/deck_controller.dart` and `apps/mobile/lib/core/transport/tls_websocket_transport.dart`
  - New widget types/configs → `apps/mobile/lib/features/deck/widgets/`

## 5. Update Protocol Documentation & Validator Tests

- Update `docs/protocol.md` if handshake messages, QR pairing URI parameters, Bonjour TXT keys, or safety invariants changed.
- If you modify `validate_protocol.py` or `.agents/scripts/protocol_post_edit_hook.py`, update `.agents/skills/protocol-sync/scripts/test_validate_protocol.py` to cover the new behavior.

## 6. Validate End-to-End

1. Run the canonical protocol & schema validation target (runs `.agents/` Python tests via `pytest` with `unittest` fallback, `validate_protocol.py --strict` for schemas/fixtures/grid/semantics/Swift-Dart enum sync/icon coverage, and Draft 2020-12 `check-jsonschema` checks when installed). Do **not** use ad-hoc `python3 -c` validation snippets:

   ```bash
   make protocol-check
   ```

2. Run both live platform test suites and secret scanning via the root `Makefile` (never rely on static schema checks alone):

   ```bash
   make macos-test
   make mobile-test
   make secrets-check
   ```
