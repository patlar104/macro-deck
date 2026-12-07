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

### 1. Standalone Install (Production & Debug Side-by-Side)

Both macOS and iOS support independent **Production** and **Debug** installs so you can launch them directly from `~/Applications` / Spotlight / Launch at Login (macOS) and your iPhone Home Screen (iOS) without running a command or IDE.

| Platform | Production | Debug |
|---|---|---|
| **macOS** | `~/Applications/Macro Deck.app` (`com.macrodeck.macos`, port `9443`, `~/Library/Application Support/MacroDeck`) | `~/Applications/Macro Deck Debug.app` (`com.macrodeck.macos.debug`, port `9444`, `~/Library/Application Support/MacroDeck-Debug`) |
| **iOS** | **Macro Deck** (`com.macrodeck.macroDeckMobile`, scheme `prod`) | **Macro Deck Debug** (`com.macrodeck.macroDeckMobile.debug`, scheme `debug`) |

```bash
# Build & install both macOS apps to ~/Applications
make macos-install-all

# Or install individually:
make macos-install-prod
make macos-install-debug

# Build & install standalone iOS apps onto your connected iPhone (AOT Release builds)
make mobile-ios-install-all

# Or install individually:
make mobile-ios-install-prod
make mobile-ios-install-debug
```

- **macOS**: Open **Macro Deck** (or **Macro Deck Debug**) from Spotlight or `~/Applications`. The `wss://` server starts automatically on launch, and you can toggle **Launch at Login** directly inside the menu bar popover.
- **iOS**: Installing with `--mode release` (default for `make mobile-ios-install-*`) creates standalone AOT builds that launch directly from the iPhone Home Screen without a USB cable or IDE.

### 2. Development Run (IDE / Hot Reload)

```bash
# macOS Companion (debug environment, port 9444 — won't clash with installed Production app)
make macos-run

# Mobile Controller (iOS with hot reload)
cd apps/mobile && flutter run --flavor debug
```
- Click the dial icon in the macOS menu bar → grant **Accessibility** permission when prompted (required for global hotkeys and event-driven `AXObserver` window-title matching).
- Click **Pair Phone** to display the TLS-pinned QR code, or **Deck Editor** to visually design layouts and push changes live.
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
