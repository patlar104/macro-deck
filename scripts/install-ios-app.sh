#!/usr/bin/env bash
set -euo pipefail

# Builds and optionally installs the iOS Macro Deck app for either:
#   - prod  ("Macro Deck",       com.macrodeck.macroDeckMobile)
#   - debug ("Macro Deck Debug", com.macrodeck.macroDeckMobile.debug)
#
# Defaults to --mode release (AOT standalone) so the installed app launches
# directly from the iPhone Home Screen without a terminal, USB cable, or IDE.

usage() {
  cat <<'EOF'
Usage: scripts/install-ios-app.sh <prod|debug> [options]

Options:
  --mode <release|profile|debug>  Flutter build mode (default: release)
  --device <id>                   Target iOS device ID/UDID (auto-detects if omitted)
  --build-only                    Build the signed iOS .app without installing to a device
  --launch                        Also launch the app on the device after installing
  -h, --help                      Show this help
EOF
}

if [[ $# -lt 1 ]]; then
  usage
  exit 1
fi

FLAVOR="$1"
shift

MODE="release"
DEVICE_ID=""
BUILD_ONLY=0
DO_LAUNCH=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      [[ $# -ge 2 ]] || { echo "Error: --mode requires a value." >&2; usage; exit 1; }
      MODE="$2"
      shift 2
      ;;
    --device)
      [[ $# -ge 2 ]] || { echo "Error: --device requires a value." >&2; usage; exit 1; }
      DEVICE_ID="$2"
      shift 2
      ;;
    --build-only)
      BUILD_ONLY=1
      shift
      ;;
    --launch)
      DO_LAUNCH=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

case "$FLAVOR" in
  prod)
    BUNDLE_ID="com.macrodeck.macroDeckMobile"
    DISPLAY_NAME="Macro Deck"
    ;;
  debug)
    BUNDLE_ID="com.macrodeck.macroDeckMobile.debug"
    DISPLAY_NAME="Macro Deck Debug"
    ;;
  *)
    echo "Invalid flavor: $FLAVOR (expected 'prod' or 'debug')" >&2
    exit 1
    ;;
esac

case "$MODE" in
  release|profile|debug) ;;
  *)
    echo "Invalid mode: $MODE (expected 'release', 'profile', or 'debug')" >&2
    exit 1
    ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOBILE_DIR="${ROOT_DIR}/apps/mobile"

echo "==> Building iOS app: ${DISPLAY_NAME} (flavor=${FLAVOR}, mode=${MODE}, id=${BUNDLE_ID})..."
(
  cd "${MOBILE_DIR}"
  flutter build ios "--${MODE}" --flavor "${FLAVOR}" --dart-define="APP_FLAVOR=${FLAVOR}"
)

APP_PATH="${MOBILE_DIR}/build/ios/iphoneos/Runner.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "Error: Built iOS app not found at ${APP_PATH}" >&2
  exit 1
fi

if [[ "${BUILD_ONLY}" -eq 1 ]]; then
  echo "✅ Built standalone iOS app: ${APP_PATH} (${DISPLAY_NAME} / ${BUNDLE_ID})"
  exit 0
fi

# Auto-detect connected physical iOS device via xcrun devicectl if --device wasn't passed
if [[ -z "${DEVICE_ID}" ]]; then
  TMP_JSON="$(mktemp)"
  TMP_ERR="$(mktemp)"
  trap 'rm -f "${TMP_JSON}" "${TMP_ERR}"' EXIT
  if xcrun devicectl list devices --json-output "${TMP_JSON}" >/dev/null 2>"${TMP_ERR}"; then
    DEVICE_LINES="$(python3 - "${TMP_JSON}" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
devices = data.get("result", {}).get("devices", [])
connected = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    props = d.get("deviceProperties", {})
    platform = (hw.get("platform") or "").lower()
    if platform not in ("ios", "ipados"):
        continue
    state = (conn.get("tunnelState") or "").lower()
    transport = conn.get("transportType")
    if state in ("connected", "available") or transport in ("wired", "localNetwork"):
        ident = d.get("identifier") or hw.get("udid") or ""
        name = props.get("name") or hw.get("marketingName") or "iOS Device"
        if ident:
            connected.append(f"{ident}\t{name}")
for line in connected:
    print(line)
PY
)"
  else
    DEVICE_LINES=""
    if [[ -s "${TMP_ERR}" ]]; then
      echo "Warning: xcrun devicectl list devices failed:" >&2
      cat "${TMP_ERR}" >&2
    fi
  fi

  COUNT="$(printf '%s\n' "${DEVICE_LINES}" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [[ "${COUNT}" -eq 1 ]]; then
    DEVICE_ID="$(printf '%s\n' "${DEVICE_LINES}" | head -n 1 | cut -f1)"
    DEVICE_NAME="$(printf '%s\n' "${DEVICE_LINES}" | head -n 1 | cut -f2)"
    echo "==> Detected iOS device: ${DEVICE_NAME} (${DEVICE_ID})"
  elif [[ "${COUNT}" -eq 0 ]]; then
    echo "⚠️  Build succeeded (${APP_PATH}), but no connected iOS device was detected."
    echo "Connect & unlock your iPhone via USB (or Wi-Fi pairing in Xcode), then re-run:"
    echo "  scripts/install-ios-app.sh ${FLAVOR} --mode ${MODE}"
    exit 1
  else
    echo "Multiple iOS devices detected. Re-run with --device <id>:"
    printf '%s\n' "${DEVICE_LINES}" | awk -F'\t' '{ printf "  %s  (%s)\n", $1, $2 }'
    exit 1
  fi
fi

echo "==> Installing ${DISPLAY_NAME} (${BUNDLE_ID}) onto device ${DEVICE_ID}..."
xcrun devicectl device install app --device "${DEVICE_ID}" "${APP_PATH}"
echo "✅ Installed ${DISPLAY_NAME} (${BUNDLE_ID}) on device ${DEVICE_ID}."
echo "   You can now launch '${DISPLAY_NAME}' directly from your iPhone Home Screen without a terminal or IDE."

if [[ "${DO_LAUNCH}" -eq 1 ]]; then
  echo "==> Launching ${BUNDLE_ID} on device ${DEVICE_ID}..."
  xcrun devicectl device process launch --device "${DEVICE_ID}" "${BUNDLE_ID}" || true
fi
