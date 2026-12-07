# Macro Deck Protocol v1

## Transport & Security Model

- **Encrypted WebSocket (`wss://`)**: The macOS companion hosts a TLS 1.2/1.3 WebSocket server (`Network.framework` `NWListener` + `NWProtocolTLS.Options`) using a locally generated self-signed ECDSA P-256 X.509 certificate. Default ports are `9443` (production) and `9444` (debug), overridable via `MACRODECK_PORT` / `MacroDeckPort`.
- **Certificate-Fingerprint Pinning**: The SHA-256 hex digest of the host certificate's DER bytes (`fp`) is encoded in the QR pairing URI and stored on the mobile device. Clients reject any TLS connection whose server certificate DER SHA-256 does not match `fp`.
- **Bonjour Identity Anchoring**: The host advertises `_macrodeck._tcp` (debug builds append `" (Debug)"` to the service name) with TXT keys:
  - `id`: Stable host UUID (`hostId`)
  - `v`: Protocol major version (`1`)
  - `fp`: First 16 hex characters of the SHA-256 cert fingerprint
- **Server-Side Action Resolution**: Mobile clients **never** transmit hotkeys, `shellCommand` actions, or host bindings. `control.event` messages carry only input telemetry (`widgetId`, `event`, optional `delta`/`value`/`velocity`, `ts`) and resolve strictly against the host's currently `activeProfile` (with `shellCommand` disabled by default via `allowShellCommands = false`). Before syncing any profile to a mobile client, the host strips `bindings` via `clientSanitized()`.

## QR Pairing URI Format

```text
macrodeck://pair?id=<hostId>&bonjour=<urlEncodedServiceName>&hint=<ip>:<port>&fp=<64-hex-sha256>&code=<oneTimeCode>
```

- `id`: Persistent host UUID (primary key stored on the phone for DHCP-resilient Bonjour reconnects).
- `bonjour`: URL-encoded Bonjour service name (`_macrodeck._tcp`) used for display and fallback service-name matching.
- `hint`: Current LAN `ip:port` fast-path hint for the first handshake.
- `fp`: Full 64-character lowercase SHA-256 DER fingerprint of the host TLS certificate.
- `code`: Short-lived (120s TTL), single-use pairing code exchanged over pinned `wss://` via `auth.pair` for a persisted 256-bit `deviceToken`.

## Connection, Timing & Heartbeat

- **Envelope**: Every JSON text frame includes `"v": 1` and `"type": "<messageType>"`.
- **Initial Pairing (`auth.pair`)**: Client tries `wss://<hint>` with pinned `fp` first; if unreachable, it falls back to `resolveByHostId` over Bonjour `_macrodeck._tcp`.
- **Returning Connection (`auth.hello`)**: Client queries Bonjour `_macrodeck._tcp` (matching TXT `id` or `bonjourName`, preferring a resolved IPv4 address over `service.hostname`) with a **3s** timeout, then falls back directly to `lastKnownHost:lastKnownPort`.
- **Timeouts & Heartbeat**:
  - Host closes unauthenticated connections after **5s** (`auth.error` with `code: "unauthenticated"`).
  - Once authenticated, the client sends `ping { v: 1, type: "ping", ts }` (epoch ms) every **5s**; the host replies with `pong { v: 1, type: "pong", ts }` (also enabling WebSocket-level `autoReplyPing`).
  - Host sweeps and disconnects authenticated sessions with **>20s** of inbound inactivity.

## Wire Messages (`v: 1`)

### Auth (`Client <-> Host`)

| Message | Direction | Required Fields | Notes |
|---|---|---|---|
| `auth.pair` | Client → Host | `v`, `type`, `clientId`, `deviceName`, `platform`, `pairingCode` | `platform`: `ios \| android \| other`; `pairingCode` minLength `6` |
| `auth.paired` | Host → Client | `v`, `type`, `hostId`, `hostName`, `deviceToken` | Followed immediately by unicast `profile.activate` (`initial_sync`) |
| `auth.hello` | Client → Host | `v`, `type`, `clientId`, `deviceName`, `platform`, `deviceToken` | `deviceToken` minLength `16`; updates stored device metadata |
| `auth.ok` | Host → Client | `v`, `type`, `hostId`, `hostName` | Followed immediately by unicast `profile.activate` (`initial_sync`) |
| `auth.error` | Host → Client | `v`, `type`, `code`, `message` | See error codes below |

**`auth.error` codes**:
- `invalid_code`, `expired_code`: Host sends `auth.error` and closes the socket during `auth.pair`.
- `invalid_token`: Host sends `auth.error` and closes the socket during `auth.hello`; mobile client disables auto-reconnect until re-paired.
- `unauthenticated`: Host sends `auth.error` and closes the socket (5s auth timeout, or `control.event` / `profile.select` sent before auth).
- `protocol_error`: Host sends `auth.error` for invalid JSON, unsupported `v`, or unknown `type` **without** closing the session.

### Profiles, Controls, State & Haptics

- **`profile.activate`** (`Host → Client`): `{ v, type, reason, profile, activeApp?, availableProfiles?, initialState? }`
  - `reason`: `initial_sync` | `context_switch` | `manual_select` | `profile_edited`.
  - `activeApp`: `{ bundleId, name, windowTitle? }`; `availableProfiles`: `[{ id, name, icon? }]`; `initialState`: `{ [widgetId]: WidgetState }`.
  - `initial_sync` is sent to the newly authenticated client; `context_switch`, `manual_select`, and `profile_edited` are broadcast to all connected clients.
- **`profile.select`** (`Client → Host`): `{ v, type, profileId, pin? }` (`pin` defaults to `false`). Switches the host's active profile (pinning or unpinning context auto-switching) and broadcasts `profile.activate` (`manual_select`).
- **`control.event`** (`Client → Host`): `{ v, type, widgetId, event, delta?, value?, velocity?, ts }` (`velocity >= 0.0`, `ts` epoch ms).
  - Client triggers local native haptics immediately (<5ms) before sending.
  - `event`: `press` | `release` | `long_press` | `dial_step` | `center_press` | `center_release` | `slider_change`.
  - For `dial_step`, positive `delta` maps to `turnCW` and negative `delta` maps to `turnCCW`, with host repeat count capped at `min(abs(delta), 12)` (`0` is ignored).
- **`state.patch`** (`Host → Client`): `{ v, type, updates }` where `updates` maps `widgetId` → `WidgetState` (`active?`, `value?`, `muted?`, `label?`, `sublabel?`). Broadcast on action state changes (e.g., `modifierHold`, `systemVolume`) and external CoreAudio volume/mute updates; clients merge non-null fields into existing widget state.
- **`haptic.preview`** (`Host → Client`): `{ v, type, profile, intensity? }` (`intensity` `0.0..1.0`, default `0.9`). Broadcast by the macOS Deck Editor to preview `mechanical_click | soft_tap | heavy_detent | fine_detent | rubber_fader`.

## Safety Invariant (Modifier Key Release)

- Held modifier keys (`keyUp`) tracked per client are automatically released on client disconnect, >20s heartbeat timeout, host server stop, and active profile switches (`context_switch`, `manual_select`, or profile reload/deletion) — **not** when sending `initial_sync` `profile.activate` to a newly authenticated client.

## Schemas & Fixtures

- Profile schema: [`protocol/schema/v1/profile.schema.json`](../protocol/schema/v1/profile.schema.json)
- Wire message schema: [`protocol/schema/v1/messages.schema.json`](../protocol/schema/v1/messages.schema.json)
- Shared test fixtures: [`protocol/fixtures/*.json`](../protocol/fixtures/)
