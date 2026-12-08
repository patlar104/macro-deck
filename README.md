# Macro Deck

A local TLS-pinned (`wss://`) macro controller pairing a native **macOS menu bar companion and visual deck editor** (Swift 6 / SwiftUI) with a **Flutter mobile controller** for multi-touch button grids, rotary dials, and tactile sliders—featuring native haptics, Bonjour discovery, QR pairing, and automatic per-app profile switching over a shared [v1 protocol](docs/protocol.md).

## Repository Layout

<pre><code>macro-deck/
├── <a href="protocol/">protocol/</a>
│   ├── <a href="protocol/schema/v1/">schema/v1/</a>                   # Canonical v1 JSON Schemas (profiles, wire messages)
│   └── <a href="protocol/fixtures/">fixtures/</a>                    # Built-in profiles and cross-language Swift/Dart test fixtures
├── <a href="apps/">apps/</a>
│   ├── <a href="apps/macos/">macos/</a>                       # Native Swift 6 / SwiftUI companion
│   │   ├── <a href="apps/macos/Sources/">Sources/</a>
│   │   │   ├── <a href="apps/macos/Sources/MacroDeckCore/">MacroDeckCore/</a>       # Core module (<a href="apps/macos/Sources/MacroDeckCore/Actions/">Actions/</a>, <a href="apps/macos/Sources/MacroDeckCore/Context/">Context/</a>, <a href="apps/macos/Sources/MacroDeckCore/Coordinator/">Coordinator/</a>, <a href="apps/macos/Sources/MacroDeckCore/Protocol/">Protocol/</a>, <a href="apps/macos/Sources/MacroDeckCore/Security/">Security/</a>, <a href="apps/macos/Sources/MacroDeckCore/Server/">Server/</a>, <a href="apps/macos/Sources/MacroDeckCore/Storage/">Storage/</a>)
│   │   │   └── <a href="apps/macos/Sources/MacroDeckApp/">MacroDeckApp/</a>        # Menu bar app and deck editor (<a href="apps/macos/Sources/MacroDeckApp/Editor/">Editor/</a>, <a href="apps/macos/Sources/MacroDeckApp/Views/">Views/</a>)
│   │   └── <a href="apps/macos/Tests/">Tests/</a>
│   │       └── <a href="apps/macos/Tests/MacroDeckCoreTests/">MacroDeckCoreTests/</a>  # Core unit and loopback wss:// integration tests
│   └── <a href="apps/mobile/">mobile/</a>                      # Cross-platform Flutter controller
│       ├── <a href="apps/mobile/lib/">lib/</a>
│       │   ├── <a href="apps/mobile/lib/core/">core/</a>                # Core modules (<a href="apps/mobile/lib/core/config/">config/</a>, <a href="apps/mobile/lib/core/haptics/">haptics/</a>, <a href="apps/mobile/lib/core/protocol/">protocol/</a>, <a href="apps/mobile/lib/core/storage/">storage/</a>, <a href="apps/mobile/lib/core/transport/">transport/</a>)
│       │   └── <a href="apps/mobile/lib/features/">features/</a>            # Feature modules (<a href="apps/mobile/lib/features/deck/">deck/</a>, <a href="apps/mobile/lib/features/deck/widgets/">deck/widgets/</a>, <a href="apps/mobile/lib/features/pairing/">pairing/</a>, <a href="apps/mobile/lib/features/settings/">settings/</a>)
│       ├── <a href="apps/mobile/ios/">ios/</a>                     # iOS runner and Core Haptics integration
│       ├── <a href="apps/mobile/android/">android/</a>                 # Android runner and VibrationEffect plugin
│       └── <a href="apps/mobile/test/">test/</a>                    # Unit and multi-touch widget tests
├── <a href="docs/">docs/</a>                            # Wire protocol, TLS pinning, and Bonjour anchoring spec
├── <a href="scripts/">scripts/</a>                         # macOS packaging and iOS/Android build & install scripts
├── <a href="docker/">docker/</a>                          # Containerized CI environment
├── <a href="Makefile">Makefile</a>                         # Local build, test, app packaging, install, and CI targets
├── <a href="docker-compose.ci.yml">docker-compose.ci.yml</a>            # Containerized CI checks (protocol validation, Gitleaks secret scan)
├── <a href="docker-compose.ci.worktree.yml">docker-compose.ci.worktree.yml</a>   # Compose volume override for scanning linked Git worktrees
├── <a href=".gitleaks.toml">.gitleaks.toml</a>                   # Gitleaks secret-scanning configuration and allowlists
├── <a href=".gitignore">.gitignore</a>                       # Ignored build artifacts, tool caches, and local state
├── <a href="AGENTS.md">AGENTS.md</a>                        # Repository architecture rules, commands, and safety invariants
└── <a href="README.md">README.md</a>                        # Project overview, quick start, and test guide</code></pre>

## Quick Start

### 1. Standalone Install (Production & Debug Side-by-Side)

macOS, iOS, and Android all support independent **Production** and **Debug** installs so you can launch them directly from `~/Applications` / Spotlight / Launch at Login (macOS) and your phone's launcher / Home Screen (iOS & Android) without running a command or IDE.

| Platform | Production | Debug |
|---|---|---|
| **macOS** | `~/Applications/Macro Deck.app` (`com.macrodeck.macos`, port `9443`, `~/Library/Application Support/MacroDeck`) | `~/Applications/Macro Deck Debug.app` (`com.macrodeck.macos.debug`, port `9444`, `~/Library/Application Support/MacroDeck-Debug`) |
| **iOS** | **Macro Deck** (`com.macrodeck.macroDeckMobile`, scheme `prod`) | **Macro Deck Debug** (`com.macrodeck.macroDeckMobile.debug`, scheme `debug`) |
| **Android** | **Macro Deck** (`com.macrodeck.macro_deck_mobile`, flavor `prod`) | **Macro Deck Debug** (`com.macrodeck.macro_deck_mobile.debug`, flavor `dev`) |

```bash
# Build & install both macOS apps to ~/Applications
make macos-install-all

# Or build/install individually (app-only writes to apps/macos/.build/dist/):
make macos-install-prod
make macos-install-debug
make macos-app-prod
make macos-app-debug

# Build & install standalone iOS apps onto your connected iPhone (AOT Release builds)
make mobile-ios-install-all

# Or build/install individually:
make mobile-ios-install-prod
make mobile-ios-install-debug
make mobile-ios-prod
make mobile-ios-debug

# Build & install standalone Android APKs onto a connected device or emulator (AOT Release builds)
make mobile-android-install-all

# Or build/install individually:
make mobile-android-install-prod
make mobile-android-install-debug
make mobile-android-prod
make mobile-android-debug
```

- **macOS**: Open **Macro Deck** (or **Macro Deck Debug**) from Spotlight or `~/Applications`. The `wss://` server starts automatically on launch, and you can toggle **Launch at Login** directly inside the menu bar popover. For extra options (like `--open`), use [`scripts/package-macos-app.sh`](scripts/package-macos-app.sh).
- **iOS**: Installing with `--mode release` (default for `make mobile-ios-install-*`) creates standalone AOT builds that launch directly from the iPhone Home Screen without a USB cable or IDE. For extra options (like `--mode`, `--device`, or `--launch`), use [`scripts/install-ios-app.sh`](scripts/install-ios-app.sh).
- **Android**: Installing with `--mode release` (default for `make mobile-android-install-*`) builds standalone AOT APKs using Android Gradle flavors (`prod` / `dev`) and installs via `adb`. Optional release keystore signing is supported via `apps/mobile/android/key.properties` (gitignored); without it, local builds fall back to debug signing. For extra options (`--mode`, `--device`, `--launch`), use [`scripts/install-android-app.sh`](scripts/install-android-app.sh).

### 2. Development Run (IDE / Hot Reload)

```bash
# Build macOS targets (stores Swift/Clang module cache inside apps/macos/.build/)
make macos-build

# Run macOS Companion (debug environment, port 9444 — won't clash with installed Production app)
make macos-run

# Mobile Controller (iOS with hot reload)
cd apps/mobile && flutter run --flavor debug

# Mobile Controller (Android with hot reload)
cd apps/mobile && flutter run --flavor dev
```
- Click the dial icon in the macOS menu bar → grant **Accessibility** permission when prompted (required for global hotkeys and event-driven `AXObserver` window-title matching).
- Click **Pair Phone** to display the TLS-pinned QR code, or **Deck Editor** to visually design layouts and push changes live.
- On a physical iPhone, Core Haptics (`CHHapticEngine`) pre-allocates reusable player rings for zero-latency rotary detents and mechanical switch clicks.
- Tap the QR scanner icon in the top bezel to scan the Mac's pairing QR code (or paste the `macrodeck://pair?...` URI in Simulator).

## Running Tests & CI

| Suite | Command | What It Verifies |
|---|---|---|
| **macOS** | `make macos-test` | [MacroDeckCoreTests.swift](apps/macos/Tests/MacroDeckCoreTests/MacroDeckCoreTests.swift) — fixture round-trip & `clientSanitized()` binding stripping, ECDSA P-256 TLS identity persistence, pairing lifecycle, context matching, modifier `keyUp` safety, `ProfileStore` watch behavior, loopback `wss://` integration, and `prod`/`debug` isolation |
| **Mobile** | `make mobile-test` | `flutter analyze` + [widget_test.dart](apps/mobile/test/widget_test.dart) — shared fixture decoding, icon mapping, `macrodeck://pair` URI parsing, rotary angle/detent math, pointer-cancel release, slider anti-jitter, simultaneous multi-touch `DeckGrid` chording, and flavor resolution |
| **iOS Build** | `make mobile-ios` | iOS simulator native build verification (`flutter build ios --simulator --no-codesign`) |
| **Android Build** | `make mobile-android` | Android debug APK native build verification (`dev` flavor, `minSdk` 24+) |
| **Protocol** | `make protocol-check` | `pytest` across `.agents/` ([test_validate_protocol.py](.agents/skills/protocol-sync/scripts/test_validate_protocol.py) + [test_secrets_pre_tool_guard.py](.agents/scripts/test_secrets_pre_tool_guard.py), with `unittest` fallback), [validate_protocol.py](.agents/skills/protocol-sync/scripts/validate_protocol.py) cross-language fixture/icon sync, and `check-jsonschema` Draft 2020-12 checks (if installed) |
| **Secrets** | `make secrets-check` | Local `gitleaks` repository secret scan using [`.gitleaks.toml`](.gitleaks.toml) (if installed) |
| **Docker CI** | `make docker-checks` | Runs `.agents/` `pytest` tests, `protocol-check` (`check-jsonschema` + validator), and `secrets-check` (`gitleaks`) in read-only, network-disabled containers ([`docker-compose.ci.yml`](docker-compose.ci.yml)); automatically falls back to local `protocol-check` + `secrets-check` if Docker isn't installed or running (set `DOCKER_REQUIRED=1` to require Docker) |

```bash
# Run individual test & verification suites
make macos-build
make macos-test
make mobile-test
make mobile-ios
make mobile-android
make protocol-check
make secrets-check
make docker-checks

# Run full CI suite (native vs. Dockerized protocol/secret checks + native builds/tests)
make ci
make ci-docker

# Clean macOS (.build) and Flutter (build) artifacts
make clean
```
