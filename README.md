# Macro Deck — Hardware Remote & Tactile Macro Deck

Turns your smartphone into a customizable, haptic-heavy physical macro controller—with rotary dials, sliders, and multi-touch button grids—for controlling macOS desktop apps with automatic contextual switching over encrypted local WebSockets (`wss://`).

## Repository Layout

```text
macro-deck/
├── protocol/
│   ├── schema/v1/          # Shared JSON schemas (profile.schema.json, messages.schema.json)
│   └── fixtures/           # Built-in profiles & cross-language Swift/Dart test fixtures
├── apps/
│   ├── macos/              # Native Swift 6 / SwiftUI Menu Bar Companion + Visual Deck Editor
│   └── mobile/             # Cross-platform Flutter controller (iOS Core Haptics + Android VibrationEffect)
└── docs/
    └── protocol.md         # Wire protocol, TLS pinning, and Bonjour anchoring spec
```

## Quick Start

### 1. Run the macOS Companion & Deck Studio
```bash
cd apps/macos
swift run MacroDeckApp
```
- Click the dial icon in the macOS menu bar → grant **Accessibility** permission when prompted (required for global hotkeys and event-driven `AXObserver` window-title matching).
- Click **Pair Phone** to display the TLS-pinned QR code, or **Deck Editor** to visually design layouts and push changes live.

### 2. Run the Mobile Controller (iOS / Android)
```bash
cd apps/mobile
flutter run
```
- On a physical iPhone, Core Haptics (`CHHapticEngine`) pre-allocates reusable player rings for zero-latency rotary detents and mechanical switch clicks.
- Tap the QR scanner icon in the top bezel to scan the Mac's pairing QR code (or paste the `macrodeck://pair?...` URI in Simulator).

## Running Tests

```bash
# macOS Core unit + loopback TLS wss:// integration tests
# (stores Swift/Clang module cache cleanly inside apps/macos/.build/module-cache)
make macos-test

# Flutter static analysis, unit tests, and multi-touch widget tests
make mobile-test

# Verify iOS native build
make mobile-ios
```
