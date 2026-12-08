# Macro Deck Browser & Screen Watcher — Exploratory Findings

**Environment Observed:** macOS `27.3` (Build `26C60`), Xcode `27.2` (`27B52`), Swift `6.0` strict concurrency.

---

## 1. What Works Reliably (and Why)

1. **Tier 1 Chromium DOM Watcher (`MutationObserver` + `<video>` Manipulation)**:
   - Installing an idempotent `MutationObserver` via `ChromiumDOMScripts.ensureObserverAndScanScript` reacts immediately to dynamically inserted ad containers and skip buttons without polling lag, while buffering observer-triggered click/overlay events for the next host tick.
   - Setting `video.muted = true` and `video.playbackRate = 16` works reliably on unrestricted HTML5 `<video>` elements; checking read-back `video.playbackRate` detects player-clamped rates immediately and falls back to muting + seeking `video.currentTime = Math.max(0, duration - 0.5)` when `duration` and `seekable` ranges are valid.
   - Modal overlay removal excluding any element that contains a `<video>` (`overlay.contains(v)`) reliably clears scroll locks (`overflow: auto`) without accidentally hiding the video player wrapper.
2. **Tier 2 Frame-Diff + ROI-Cropped Vision OCR (`VNRecognizeTextRequest`)**:
   - Cropping to `bottomRightSkip` `(0.50, 0.55, 0.50, 0.45)` and `centerModal` `(0.20, 0.20, 0.60, 0.60)` eliminates false positives from bottom-center subtitles while shrinking OCR input area by ~75–80%.
   - Gating OCR behind `FrameDiffDetector` (32×18 grayscale downsampled MAD) skips Vision passes completely on static video frames and only bypasses on app/window focus changes (`forceScan: true`).
3. **Single-Coordinator Arbitration & Kill Switch (`WatcherStateCoordinator`)**:
   - Running Tier 1 before Tier 2 and short-circuiting Tier 2 whenever Tier 1 acted in the same cycle prevents double-clicks.
   - Enforcing shared `postClickCooldownSeconds` (`0.75s`) and `signatureDedupeWindowSeconds` (`2.0s`) under an internal `NSLock` with a `stateEpoch` counter prevents stale in-flight tasks from overwriting state after `emergencyStop()`.
   - Reusing `state.patch` / `control.event` via `watcherControl` action bindings keeps all scripts, hotkeys, and target lists server-side (`DeckProfile.clientSanitized()` strips all `bindings`).

---

## 2. Arc Window-Hierarchy Behavior (`company.thebrowser.Browser`)

- Unlike standard Chrome where `active tab of front window` usually targets the main browsing tab, Arc frequently spawns **Little Arc** popups, Picture-in-Picture windows, or auxiliary windows with no standard `active tab` URL at `window 1`.
- `ChromiumBridge` therefore routes `company.thebrowser.Browser` (and any browser where `active tab of front window` fails or `preferredWindowTitle` is provided) through a two-step window probe:
  1. Enumerates `windows` (`index`, `name`, `visible`, `minimized`/`miniaturized`, `hasActiveTabURL`).
  2. Filters out invisible, minimized, and auxiliary/Little Arc windows (`!hasActiveTabURL`, `"little arc"`, `"picture-in-picture"`, `"devtools"`), matching `preferredWindowTitle` (from AX focused window title) first, then falling back to the first visible non-auxiliary window with a valid URL.
- **Note on Verification:** Because `Arc.app` (`company.thebrowser.Browser`), `Brave Browser.app` (`com.brave.Browser`), and `Microsoft Edge.app` (`com.microsoft.edgemac`) are not installed on this test host, Arc window-hierarchy resolution and multi-browser bundle ID routing were verified deterministically using `ChromiumBridge` AppleScript probe/execute test doubles in `ChromiumWatcherTests` and `WatcherCoordinatorTests`.

---

## 3. Required macOS & Browser Permissions

| Permission / Setting | Framework / Mechanism | Failure Signature | Impact When Missing |
|---|---|---|---|
| **Automation (Apple Events)** | `NSAppleEventsUsageDescription` + `/usr/bin/osascript` | Error `-1743` (`"Not authorized to send Apple events"`) -> `.automationDenied` | Tier 1 DOM watcher and DOM R2 playback scripts cannot reach browser tabs. |
| **Browser JS from Apple Events** | Chrome/Chromium menu: **View → Developer → Allow JavaScript from Apple Events** | Error `-1728` (`"turned off"`) -> `.jsFromAppleEventsDisabled` | AppleScript connects to browser, but `execute <tab> javascript` fails; falls back to Tier 2 / shortcuts. |
| **Accessibility (AX)** | `AXIsProcessTrusted()` / `AXObserver` / `CGEvent` | `ScreenWatcherStatus.accessibilityDenied` | `WorkspaceWatcherAppObserver` cannot read live window titles; `AXTargetMatcher` cannot walk/press controls; `SystemShiftNDispatcher` immediately returns `false` so `NextEpisodeResolver` falls through to Vision OCR; `HotkeyExecutor` `CGEvent` taps cannot be delivered. |
| **Screen Recording** | `ScreenCaptureKit` (`SCScreenshotManager` + `CGPreflightScreenCaptureAccess()`) | `ScreenCaptureError.permissionDenied` -> `.screenRecordingDenied` | Tier 2 Vision OCR screen watcher and `NextEpisodeResolver` Step 3 cannot capture window frames. Note: `CGWindowListCreateImage` is obsolete on macOS 14+/15+, so `ScreenCaptureKitProvider` uses `SCScreenshotManager`. |

---

## 4. Practical Limitations Observed During Testing

1. **Installed vs. Uninstalled Target Apps on Host**:
   - Verified locally installed: `Google Chrome.app` (`com.google.Chrome`, `NSAppleScriptEnabled = 1`, `scripting.sdef` exposes `Chromium Suite` `execute <tab> javascript <text>`) and `Safari.app` (`com.apple.Safari`).
   - Not installed on this host: `Arc.app`, `Brave Browser.app`, `Microsoft Edge.app`, `IINA.app`, and `VLC.app`. Live cross-app AppleScript dispatch against those uninstalled bundles was therefore verified via injectable `AppleScriptExecuting` / `ChromiumBridging` test doubles and `WKWebView` HTML fixtures (`mock-player.html`), while `Google Chrome.app`'s AppleScript dictionary was inspected directly.
2. **DRM, Cross-Origin Iframes, & Non-Chromium Speed Limits**:
   - AppleScript `execute active tab javascript` runs in the top-level document context; video players isolated inside cross-origin `<iframe>`s or EME/DRM-protected contexts that ignore `playbackRate` cannot be accelerated beyond player limits (handled via the mute + `duration - 0.5s` seek fallback when seekable, or Tier 2 AX/Vision fallback).
   - Non-Chromium browsers (such as Safari) and general native apps do not expose the Chromium `execute` AppleScript DOM suite for arbitrary `<video>.playbackRate` control; `WatcherStateCoordinator` explicitly records `.unsupportedControl` (`"Speed requires Chromium DOM"`) instead of faking speed updates, while whitelisted `IINA`/`VLC` targets use `]`/`[` shortcuts and `toggleMute` falls back to `CoreAudioExecutor`.
3. **Sandbox & Test Isolation Caveats**:
   - Loopback `wss://127.0.0.1` integration tests require running outside a network-restricted agent sandbox (`BypassSandbox: true` when executing `make macos-test` / `make ci`).
   - `MacroDeckCoordinator` defaults `startBackgroundWatchers = false` (set `true` in `MacroDeckApp`) so automated tests never trigger unexpected OS Automation or Screen Recording TCC prompts.
