# Macro Deck Protocol v1

## Transport & Security Model

- **Encrypted WebSocket (`wss://`)**: The macOS companion hosts a TLS 1.2/1.3 WebSocket server (`Network.framework` `NWListener` + `NWProtocolTLS.Options`) using a locally generated self-signed ECDSA P-256 X.509 certificate without macOS Keychain prompts. Default ports are `9443` (production) and `9444` (debug), overridable via `MACRODECK_PORT` / `MacroDeckPort`.
- **Certificate-Fingerprint Pinning**: The SHA-256 hex digest of the host certificate's DER bytes (`fp`) is encoded in the QR pairing URI and stored on the mobile device. Clients reject any TLS connection whose server certificate DER SHA-256 does not match `fp`, halt auto-reconnection immediately, and surface an actionable re-pair required error.
- **Bonjour Identity Anchoring**: The host advertises `_macrodeck._tcp` (debug builds append `" (Debug)"` to the service name) with TXT keys:
  - Required keys:
    - `id`: Stable host UUID (`hostId`)
    - `v`: String representation of host `protocolVersion` (e.g. `"1"`)
    - `fp`: First 16 lowercase hex characters of the SHA-256 DER cert fingerprint
  - Optional compatibility keys (omitted by older `v: 1` hosts):
    - `pv`: String integer of host `protocolVersion` (max supported version; clients fall back to `v`, default `1`)
    - `minv`: String integer of host `minProtocolVersion` (minimum supported version; clients fall back to `protocolVersion`)
    - `caps`: Comma-separated list of supported capability tokens (e.g. `profile_sync,context_switch,live_feedback,macros,haptic_preview,tolerant_grid`), truncated at a comma boundary to remain within the 255-byte mDNS single-value TXT attribute limit. If omitted, clients treat the host as supporting baseline `v: 1` capabilities.
  - **Strict `hostId` Matching**: Returning connections (`resolveByHostId`) match strictly on TXT `id == hostId` and **never** fall back to matching by `bonjourName` alone across differing `hostId`s (preventing cross-matching between distinct instances such as Production `:9443` and Debug `:9444`).
- **Server-Side Action Resolution**: Mobile clients **never** transmit hotkeys, `shellCommand` actions, or host bindings. `control.event` messages carry only input telemetry (`widgetId`, `event`, optional `delta`/`value`/`velocity`, `ts`) and resolve strictly against the host's currently `activeProfile` (with `shellCommand` disabled by default via `allowShellCommands = false`). Before syncing any profile to a mobile client, the host strips `bindings` on all widgets (including unknown/unsupported widget types) via `clientSanitized()`.

## QR Pairing URI Format

```text
macrodeck://pair?id=<hostId>&bonjour=<urlEncodedServiceName>&hint=<ip>:<port>&fp=<64-hex-sha256>&code=<oneTimeCode>[&pv=<int>&minv=<int>&caps=<commaSeparated>]
```

- Required parameters:
  - `id`: Persistent host UUID (primary key stored on the phone for DHCP-resilient Bonjour reconnects).
  - `bonjour`: URL-encoded Bonjour service name (`_macrodeck._tcp`) used for display.
  - `hint`: Current LAN `ip:port` fast-path hint for the first handshake.
  - `fp`: Full 64-character lowercase SHA-256 DER fingerprint of the host TLS certificate.
  - `code`: Short-lived (120s TTL), single-use pairing code exchanged over pinned `wss://` via `auth.pair` for a persisted 256-bit `deviceToken`.
- Optional compatibility parameters:
  - `pv`: Host's max `protocolVersion` (positive integer; defaults to `1` when omitted; invalid non-positive values are rejected).
  - `minv`: Host's `minProtocolVersion` (positive integer; defaults to `pv` when omitted, matching Bonjour TXT; invalid non-positive values are rejected).
  - `caps`: Comma-separated host capabilities list (omission is treated as baseline `v: 1` compatibility).
- Parsers must remain 100% backwards-compatible with legacy URIs that omit `pv`, `minv`, and `caps`.

## Version & Capability Negotiation

- **Baseline & Default Capabilities**:
  - `v1BaselineCapabilities`: `["profile_sync", "context_switch", "live_feedback", "macros", "haptic_preview"]`.
  - `defaultSupportedCapabilities`: `["profile_sync", "context_switch", "live_feedback", "macros", "haptic_preview", "tolerant_grid"]`.
- **Handshake Fields (`auth.pair`, `auth.hello`, `auth.paired`, `auth.ok`)**:
  - `protocolVersion` (optional integer `>= 1`): Maximum protocol version supported by the sender (client omits -> defaults to `v`; host reply carries the negotiated version).
  - `minProtocolVersion` (optional integer `>= 1`): Minimum protocol version supported by the sender (client omits -> defaults to `v`; host reply carries the host's `minProtocolVersion`).
  - `capabilities` (optional `string[]`):
    - If **omitted** (`null`/`nil`) by a legacy `v: 1` peer, it defaults to `v1BaselineCapabilities`.
    - If **present** (even `[]`), exact set intersection is computed.
- **Range Overlap & Negotiation Rules**:
  - Evaluated by the host on `auth.pair` and `auth.hello` **before** consuming `pairingCode` or validating `deviceToken`:
    - `clientMax = msg.protocolVersion ?? msg.v`
    - `clientMin = msg.minProtocolVersion ?? msg.v`
  - Reject with `auth.error` (`code: "protocol_error"`) and close the socket if version ranges are invalid or do not overlap:
    `clientMin < 1 || clientMax < clientMin || clientMin > host.protocolVersion || host.minProtocolVersion > clientMax`
  - Otherwise compute:
    - `negotiatedProtocolVersion = min(clientMax, host.protocolVersion)`
    - `negotiatedCapabilities = sorted(intersection(clientCapabilitiesOrV1Baseline, host.supportedCapabilities))`
  - Host returns `v: negotiatedProtocolVersion`, `protocolVersion: negotiatedProtocolVersion`, `minProtocolVersion: host.minProtocolVersion`, and `capabilities: negotiatedCapabilities` in `auth.paired` / `auth.ok`.
  - Post-auth outbound messages from both host and client for that session use `v = negotiatedProtocolVersion` (`1` for v1 sessions).
- **Capability Feature Gating**:
  - `"live_feedback"`: Gates `state.patch` broadcasts and `profile.activate.initialState` (preserved automatically for legacy `v: 1` clients omitting `capabilities`).
  - `"haptic_preview"`: Gates `haptic.preview` broadcasts.
  - `"context_switch"`: Gates `profile.activate.activeApp` metadata.
  - `"tolerant_grid"`: Gates including unrecognized (`unknown`) future widget types in `profile.activate.profile.widgets` (filtered out for legacy/minimal clients that did not negotiate `"tolerant_grid"`).
  - Future capability tokens gate additional post-v1 features on `negotiatedCapabilities.contains(<cap>)`.

## Connection, Timing & Heartbeat

- **Envelope**: Every JSON text frame includes integer `"v" >= 1` and string `"type"`.
- **Initial Pairing (`auth.pair`)**: Client tries `wss://<hint>` with pinned `fp` first; if unreachable due to network errors, it falls back to `resolveByHostId` over Bonjour `_macrodeck._tcp`. A TLS pin mismatch halts immediately and does not mask the mismatch behind fallback errors or corrupt prior paired host state.
- **Returning Connection (`auth.hello`)**: Client queries Bonjour `_macrodeck._tcp` (matching strictly on TXT `id == hostId`, preferring a resolved IPv4 address over `service.hostname`) with a **3s** timeout, then falls back directly to `lastKnownHost:lastKnownPort`. If Bonjour reports a `fingerprintPrefix` (`fp`) for that `hostId` that does not match the pinned fingerprint prefix, the client halts auto-reconnection with a TLS pin mismatch error.
- **Timeouts & Heartbeat**:
  - Host closes unauthenticated connections after **5s** (`auth.error` with `code: "unauthenticated"`).
  - Once authenticated, the client sends `ping { v: negotiatedProtocolVersion, type: "ping", ts }` (epoch ms) every **5s**; the host replies with `pong { v: negotiatedProtocolVersion, type: "pong", ts }` (also enabling WebSocket-level `autoReplyPing`).
  - Host sweeps and disconnects authenticated sessions with **>20s** of inbound inactivity.

## Wire Messages

### Auth (`Client <-> Host`)

| Message | Direction | Required Fields | Optional Fields | Notes |
|---|---|---|---|---|
| `auth.pair` | Client → Host | `v`, `type`, `clientId`, `deviceName`, `platform`, `pairingCode` | `protocolVersion`, `minProtocolVersion`, `capabilities` | `v >= 1`; `platform`: `ios \| android \| other`; `pairingCode` minLength `6` |
| `auth.paired` | Host → Client | `v`, `type`, `hostId`, `hostName`, `deviceToken` | `protocolVersion`, `minProtocolVersion`, `capabilities` | `v` = negotiated version; followed immediately by unicast `profile.activate` (`initial_sync`) |
| `auth.hello` | Client → Host | `v`, `type`, `clientId`, `deviceName`, `platform`, `deviceToken` | `protocolVersion`, `minProtocolVersion`, `capabilities` | `v >= 1`; `deviceToken` minLength `16`; updates stored device metadata |
| `auth.ok` | Host → Client | `v`, `type`, `hostId`, `hostName` | `protocolVersion`, `minProtocolVersion`, `capabilities` | `v` = negotiated version; followed immediately by unicast `profile.activate` (`initial_sync`) |
| `auth.error` | Host → Client | `v`, `type`, `code`, `message` | — | `v >= 1`; see error & reconnect semantics below |

### `auth.error` & Mismatch Semantics

- `invalid_code`, `expired_code`: Host sends `auth.error` and closes the socket during `auth.pair`. Mobile rejects the pairing attempt without starting auto-reconnect or overwriting any previously paired host.
- `invalid_token`: Host sends `auth.error` and closes the socket during `auth.hello`. Mobile halts auto-reconnection and surfaces an actionable **re-pair required** status.
- `unauthenticated`: Host sends `auth.error` and closes the socket (5s auth timeout, or `control.event` / `profile.select` sent before auth). During paired reconnect, mobile allows normal backoff reconnect.
- `protocol_error`:
  - **Handshake / version mismatch (or socket closed immediately after)**: Host sends `auth.error` (`code: "protocol_error"`) when client/host `minProtocolVersion`..`protocolVersion` ranges do not overlap (or bounds are invalid) and closes the socket. Mobile halts auto-reconnection immediately and surfaces an actionable **update required** status.
  - **Post-auth while session remains open**: Host sends `auth.error` (`code: "protocol_error"`) on malformed JSON or out-of-range `v` for known message types **without** closing the session; connected clients log and ignore it without tearing down the active session.
- **TLS pin mismatch / Host-identity mismatch (`auth.ok` or `auth.paired` `hostId != expectedHostId`)**: Mobile closes the socket, halts auto-reconnection immediately, and surfaces a distinct **re-pair required** status.

### Profiles, Controls, State & Haptics

- **`profile.activate`** (`Host → Client`): `{ v, type, reason, profile, activeApp?, availableProfiles?, initialState? }`
  - `reason`: `initial_sync` | `context_switch` | `manual_select` | `profile_edited`.
  - `activeApp`: `{ bundleId, name, windowTitle? }` (included when `"context_switch"` is negotiated).
  - `availableProfiles`: `[{ id, name, icon? }]`.
  - `initialState`: `{ [widgetId]: WidgetState }` (included when `"live_feedback"` is negotiated).
  - `initial_sync` is sent to the newly authenticated client; `context_switch`, `manual_select`, and `profile_edited` are broadcast to all connected clients.
- **`profile.select`** (`Client → Host`): `{ v, type, profileId, pin? }` (`pin` defaults to `false`). Switches the host's active profile (pinning or unpinning context auto-switching) and broadcasts `profile.activate` (`manual_select`).
- **`control.event`** (`Client → Host`): `{ v, type, widgetId, event, delta?, value?, velocity?, ts }` (`velocity >= 0.0`, `ts` epoch ms).
  - Client triggers local native haptics immediately (<5ms) before sending.
  - `event`: `press` | `release` | `long_press` | `dial_step` | `center_press` | `center_release` | `slider_change`.
  - For `dial_step`, positive `delta` maps to `turnCW` and negative `delta` maps to `turnCCW`, with host repeat count capped at `min(abs(delta), 12)` (`0` is ignored).
- **`state.patch`** (`Host → Client`): `{ v, type, updates }` where `updates` maps `widgetId` → `WidgetState` (`active?`, `value?`, `muted?`, `label?`, `sublabel?`). Broadcast on action state changes (e.g., `modifierHold`, `systemVolume`, `watcherControl`), external CoreAudio volume/mute updates, and watcher status changes to sessions with `"live_feedback"` negotiated; clients merge non-null fields into existing widget state.
  - Known `widget.config.stateSource` tokens: `system.volume`, `system.mute`, `watcher.status`, `watcher.emergencyStop`, `watcher.lastAction`, `watcher.speed`, `watcher.mute`.
- **`haptic.preview`** (`Host → Client`): `{ v, type, profile, intensity? }` (`intensity` `0.0..1.0`, default `0.9`). Broadcast by the macOS Deck Editor to preview `mechanical_click | soft_tap | heavy_detent | fine_detent | rubber_fader` on sessions with `"haptic_preview"` negotiated.

### Host-Only Watcher Actions (`profile.schema.json`)

- `action.type = "watcherControl"` dispatches server-side browser/screen watcher and playback commands (`watcherCommand`: `togglePause | emergencyStop | resume | skipIntro | nextEpisode | speedStep | speedSet | speedReset | toggleMute | toggleFullscreen`, with optional `playbackRate` `0.25..16.0` for `speedSet`).
- Like all other `bindings`, `watcherControl` actions are stripped by `DeckProfile.clientSanitized()` prior to `profile.activate`; mobile clients only send `control.event` (`widgetId`, `event`) and receive live feedback via `profile.activate.initialState` and `state.patch`.

## Tolerant Decoding & Unknown Widget Rendering

- **Wire Frames & Unknown Message Types**:
  - Both host and mobile decoders accept any positive integer `v >= 1` and tolerate unrecognized JSON fields.
  - Any valid JSON object with an unrecognized `type` string (even carrying a higher `v`, such as `v: 2`) is decoded as an unknown message and safely logged/ignored **without** returning `protocol_error`, closing the WebSocket, or triggering a reconnect loop.
  - Malformed or non-JSON frames are caught, logged, and ignored without throwing uncaught exceptions into the transport stream.
- **Profiles, Enums, & Geometry**:
  - Profile decoders accept any `schemaVersion` string (defaulting to `"1.0"` if omitted), tolerate extra fields, supply safe defaults for omitted optional properties, and map unrecognized enum values (`orientation`, `material`, `haptic.profile`, `action.type`, `control.event`, `reason`, `platform`, `auth.error.code`) to safe defaults or explicit `unknown` cases.
  - Widget grid geometry is clamped (`col >= 0`, `row >= 0`, `colSpan >= 1`, `rowSpan >= 1`) so out-of-range or non-positive spans never crash layout rendering.
- **Unknown Widget Placeholder & State Patch Handling**:
  - Widgets with unrecognized `type` strings decode into an explicit `unknown` widget (preserving `rawType` across host persistence/round-trips without emitting extra `rawType` JSON keys).
  - On mobile, `unknown` widgets render inside `DeckGrid` as a **non-interactive placeholder tile** (`IgnorePointer`, zero gesture handlers, never emitting `control.event`) at their original `(col, row, colSpan, rowSpan)` coordinates, preserving layout geometry without shifting valid tiles. Incoming `state.patch` / `initialState` entries targeting `unknown` placeholder tiles or omitted widget IDs are ignored cleanly without triggering unnecessary state updates or widget rebuilds.
  - On macOS, `clientSanitized()` strips `bindings` on all widgets including `unknown`, the editor renders a muted placeholder tile with `rawType`, and `ActionRouter` safely returns no-op results for unknown widgets, missing widget IDs, unknown events (`control.event`), or unknown actions without leaving modifier keys or stateful bindings stuck.

## Safety & Implementation Invariants

- **Modifier Key Release**: Held modifier keys (`keyUp`) tracked per client are automatically released on client disconnect, >20s heartbeat timeout, host server stop, and active profile switches (`context_switch`, `manual_select`, or profile reload/deletion) — **not** when sending `initial_sync` `profile.activate` to a newly authenticated client.
- **Server-Side Bindings Stripping**: `DeckProfile.clientSanitized()` strips all `bindings` (including on `.unknown` widgets) before transmitting profiles over `wss://`.
- **Zero New Third-Party Dependencies**: Wire and profile parsing uses native Swift `Codable` custom decoding and Dart `dart:convert` safe `Map<String, dynamic>` accessors.

## Schemas & Fixtures

- Profile schema (strict canonical v1): [`protocol/schema/v1/profile.schema.json`](../protocol/schema/v1/profile.schema.json)
- Wire message schema: [`protocol/schema/v1/messages.schema.json`](../protocol/schema/v1/messages.schema.json)
- Canonical v1 test fixtures: [`protocol/fixtures/*.json`](../protocol/fixtures/)
- Forward-compatibility fixture (future unknown-widget v2 profile): [`protocol/fixtures/compat/future-unknown-widget-profile.json`](../protocol/fixtures/compat/future-unknown-widget-profile.json)
