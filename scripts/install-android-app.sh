#!/usr/bin/env bash
set -euo pipefail

# Builds and optionally installs the Android Macro Deck APK for either:
#   - prod  ("Macro Deck",       com.macrodeck.macro_deck_mobile,       Gradle flavor: prod)
#   - debug ("Macro Deck Debug", com.macrodeck.macro_deck_mobile.debug, Gradle flavor: dev)
#
# Defaults to --mode release (standalone AOT APK) so the installed app launches
# directly from the Android Home Screen without a terminal, USB cable, or IDE.

usage() {
  cat <<'EOF'
Usage: scripts/install-android-app.sh <prod|debug> [options]

Options:
  --mode <release|profile|debug>  Flutter build mode (default: release)
  --device <serial>               Target Android device/emulator serial (auto-detects if omitted)
  --build-only                    Build the APK without installing to a device
  --launch                        Also launch the app on the device after installing
  -h, --help                      Show this help
EOF
}

if [[ $# -lt 1 ]]; then
  usage
  exit 1
fi

RAW_FLAVOR="$1"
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

case "$RAW_FLAVOR" in
  prod)
    FLAVOR="prod"
    GRADLE_FLAVOR="prod"
    APP_ID="com.macrodeck.macro_deck_mobile"
    DISPLAY_NAME="Macro Deck"
    ;;
  debug|dev)
    FLAVOR="debug"
    GRADLE_FLAVOR="dev"
    APP_ID="com.macrodeck.macro_deck_mobile.debug"
    DISPLAY_NAME="Macro Deck Debug"
    ;;
  *)
    echo "Invalid flavor: $RAW_FLAVOR (expected 'prod' or 'debug')" >&2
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

resolve_java_home() {
  if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java" ]]; then
    return 0
  fi
  if java -version >/dev/null 2>&1; then
    return 0
  fi

  local candidate
  for candidate in \
    "/Applications/Android Studio.app/Contents/jbr/Contents/Home" \
    "/Applications/Android Studio Preview.app/Contents/jbr/Contents/Home" \
    "${HOME}/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
    if [[ -x "${candidate}/bin/java" ]]; then
      export JAVA_HOME="${candidate}"
      export PATH="${JAVA_HOME}/bin:${PATH}"
      return 0
    fi
  done

  if [[ -x "/usr/libexec/java_home" ]]; then
    if candidate="$(/usr/libexec/java_home 2>/dev/null)" && [[ -x "${candidate}/bin/java" ]]; then
      export JAVA_HOME="${candidate}"
      export PATH="${JAVA_HOME}/bin:${PATH}"
      return 0
    fi
  fi

  echo "Error: No working JDK found. Install Android Studio or a JDK (17+) and set JAVA_HOME." >&2
  exit 1
}

resolve_android_sdk() {
  if [[ -z "${ANDROID_HOME:-}" ]]; then
    local sdk_candidate
    for sdk_candidate in \
      "${ANDROID_SDK_ROOT:-}" \
      "${HOME}/Library/Android/sdk" \
      "${HOME}/Android/Sdk"; do
      if [[ -n "${sdk_candidate}" && -d "${sdk_candidate}" ]]; then
        export ANDROID_HOME="${sdk_candidate}"
        break
      fi
    done
  fi
}

resolve_adb() {
  if command -v adb >/dev/null 2>&1; then
    command -v adb
    return 0
  fi
  if [[ -n "${ANDROID_HOME:-}" && -x "${ANDROID_HOME}/platform-tools/adb" ]]; then
    printf '%s\n' "${ANDROID_HOME}/platform-tools/adb"
    return 0
  fi
  echo "Error: adb not found. Install Android SDK Platform-Tools or add adb to PATH." >&2
  exit 1
}

resolve_java_home
resolve_android_sdk

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOBILE_DIR="${ROOT_DIR}/apps/mobile"

echo "==> Building Android app: ${DISPLAY_NAME} (flavor=${FLAVOR}/gradle=${GRADLE_FLAVOR}, mode=${MODE}, id=${APP_ID})..."
(
  cd "${MOBILE_DIR}"
  flutter build apk "--${MODE}" --flavor "${GRADLE_FLAVOR}" --dart-define="APP_FLAVOR=${FLAVOR}"
)

APK_PATH="${MOBILE_DIR}/build/app/outputs/flutter-apk/app-${GRADLE_FLAVOR}-${MODE}.apk"
if [[ ! -f "${APK_PATH}" ]]; then
  echo "Error: Built Android APK not found at ${APK_PATH}" >&2
  exit 1
fi

if [[ "${BUILD_ONLY}" -eq 1 ]]; then
  echo "✅ Built standalone Android APK: ${APK_PATH} (${DISPLAY_NAME} / ${APP_ID})"
  exit 0
fi

ADB_BIN="$(resolve_adb)"

if [[ -z "${DEVICE_ID}" ]]; then
  DEVICE_LINES="$("${ADB_BIN}" devices -l | awk 'NR>1 && $2 == "device" {
    serial = $1
    model = ""
    for (i = 3; i <= NF; i++) {
      if ($i ~ /^model:/) {
        sub(/^model:/, "", $i)
        model = $i
        break
      }
    }
    if (model == "") model = "Android Device"
    printf "%s\t%s\n", serial, model
  }')"

  COUNT="$(printf '%s\n' "${DEVICE_LINES}" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [[ "${COUNT}" -eq 1 ]]; then
    DEVICE_ID="$(printf '%s\n' "${DEVICE_LINES}" | head -n 1 | cut -f1)"
    DEVICE_NAME="$(printf '%s\n' "${DEVICE_LINES}" | head -n 1 | cut -f2)"
    echo "==> Detected Android device: ${DEVICE_NAME} (${DEVICE_ID})"
  elif [[ "${COUNT}" -eq 0 ]]; then
    echo "⚠️  Build succeeded (${APK_PATH}), but no connected Android device or emulator was detected."
    echo "Connect an Android device with USB debugging enabled (or start an emulator), then re-run:"
    echo "  scripts/install-android-app.sh ${FLAVOR} --mode ${MODE}"
    exit 1
  else
    echo "Multiple Android devices detected. Re-run with --device <serial>:"
    printf '%s\n' "${DEVICE_LINES}" | awk -F'\t' '{ printf "  %s  (%s)\n", $1, $2 }'
    exit 1
  fi
fi

echo "==> Installing ${DISPLAY_NAME} (${APP_ID}) onto device ${DEVICE_ID}..."
"${ADB_BIN}" -s "${DEVICE_ID}" install -r "${APK_PATH}"
echo "✅ Installed ${DISPLAY_NAME} (${APP_ID}) on device ${DEVICE_ID}."
echo "   You can now launch '${DISPLAY_NAME}' directly from your Android launcher without a terminal or IDE."

if [[ "${DO_LAUNCH}" -eq 1 ]]; then
  echo "==> Launching ${APP_ID} on device ${DEVICE_ID}..."
  "${ADB_BIN}" -s "${DEVICE_ID}" shell am start -n "${APP_ID}/com.macrodeck.macro_deck_mobile.MainActivity" || true
fi
