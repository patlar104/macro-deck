# Macro Deck Protocol v1

## Transport & Security Model

- **Encrypted WebSocket (`wss://`)**: The macOS companion hosts a TLS 1.2/1.3 WebSocket server (`Network.framework` `NWListener` + `NWProtocolTLS.Options`) using a locally generated self-signed ECDSA P-256 X.509 certificate.
- **Certificate-Fingerprint Pinning**: The SHA-256 hex digest of the host certificate's DER bytes (`fp`) is encoded in the QR pairing URI and stored on the mobile device. Clients reject any TLS connection whose server certificate DER SHA-256 does not match `fp`.
- **Bonjour Identity Anchoring**: The host advertises `_macrodeck._tcp` with TXT keys:
  - `id`: Stable host UUID (`hostId`)
  - `v`: Protocol major version (`1`)
  - `fp`: First 16 hex characters of the SHA-256 cert fingerprint
- **Server-Side Action Resolution**: Mobile clients **never** transmit hotkeys, shell commands, or AppleScripts. `control.event` messages contain only `{ widgetId, event, delta?, value?, velocity?, ts }`, resolved strictly against the host's local `ProfileStore`. Before syncing any profile to a mobile client, the host strips `bindings` via `clientSanitized()`.

## QR Pairing URI Format

```text
macrodeck://pair?id=<hostId>&bonjour=<urlEncodedServiceName>&hint=<ip>:<port>&fp=<64-hex-sha256>&code=<oneTimeCode>
```

- `id`: Persistent host UUID (primary key stored on the phone for DHCP-resilient Bonjour reconnects).
- `bonjour`: Bonjour service name (`_macrodeck._tcp`) used for display and `.local` fallback.
- `hint`: Current LAN `ip:port` fast-path hint for the first handshake.
- `fp`: Full 64-character lowercase SHA-256 DER fingerprint of the host TLS certificate.
- `code`: Short-lived (120s TTL), single-use pairing code exchanged over pinned `wss://` via `auth.pair` for a persisted 256-bit `deviceToken`.

## Wire Message Lifecycle

1. **Pairing**: Client connects to `wss://<hint>` with pinned `fp` → sends `auth.pair` → host validates `code` → responds `auth.paired { hostId, hostName, deviceToken }` → immediately pushes `profile.activate`.
2. **Returning Connection**: Client resolves `hostId` via Bonjour `_macrodeck._tcp` (fallback: `<bonjour>.local`, then `lastKnownHint`) → connects over pinned `wss://` → sends `auth.hello { clientId, deviceToken }` → host responds `auth.ok` → pushes `profile.activate`.
3. **Interaction**: Client triggers local native haptic immediately (<5ms) and sends `control.event`. Host resolves action locally, executes it, and pushes any resulting `state.patch` updates (e.g., CoreAudio volume/mute).
4. **Safety Invariant**: On client disconnect, heartbeat timeout, or `profile.activate`, the host automatically releases all held modifier keys (`keyUp`) tracked for that client.

## Schemas & Fixtures

- Profile schema: `protocol/schema/v1/profile.schema.json`
- Wire message schema: `protocol/schema/v1/messages.schema.json`
- Shared test fixtures: `protocol/fixtures/*.json`
