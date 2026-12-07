#!/usr/bin/env bash
set -euo pipefail

# Single source of truth for SwiftPM/Clang module caches and offline-first builds.
# Usage: scripts/macos-swift.sh <build|test|run|package> [extra swift args...]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="${ROOT_DIR}/apps/macos"
MACOS_BUILD="${MACOS_DIR}/.build"
MODULE_CACHE="${MACOS_BUILD}/module-cache"
SPM_CACHE="${MACOS_BUILD}/spm"
SHARED_CACHE_PATH="${SWIFTPM_CACHE_PATH:-${HOME}/Library/Caches/org.swift.swiftpm}"
RESOLVED_FILE="${MACOS_DIR}/Package.resolved"

mkdir -p "${MODULE_CACHE}" "${SPM_CACHE}"

if [[ $# -lt 1 ]]; then
  echo "Usage: scripts/macos-swift.sh <build|test|run|package> [args...]" >&2
  exit 1
fi

SUBCOMMAND="$1"
shift

HAS_CACHE_FLAG=0
HAS_RESOLVED_FLAG=0
HAS_SKIP_UPDATE_FLAG=0
for arg in "$@"; do
  case "${arg}" in
    --cache-path|--cache-path=*|--disable-dependency-cache|--no-cache)
      HAS_CACHE_FLAG=1
      ;;
    --only-use-versions-from-resolved-file|--force-resolved-versions|--disable-automatic-resolution)
      HAS_RESOLVED_FLAG=1
      ;;
    --skip-update)
      HAS_SKIP_UPDATE_FLAG=1
      ;;
  esac
done

SWIFT_ARGS=(
  --disable-sandbox
  --package-path "${MACOS_DIR}"
  --config-path "${SPM_CACHE}/config"
  --security-path "${SPM_CACHE}/security"
)

if [[ "${HAS_CACHE_FLAG}" -eq 0 ]]; then
  mkdir -p "${SHARED_CACHE_PATH}"
  SWIFT_ARGS+=(--cache-path "${SHARED_CACHE_PATH}")
fi

case "${SUBCOMMAND}" in
  build|test|run)
    if [[ -f "${RESOLVED_FILE}" ]]; then
      if [[ "${HAS_RESOLVED_FLAG}" -eq 0 ]]; then
        SWIFT_ARGS+=(--only-use-versions-from-resolved-file)
      fi
      if [[ "${HAS_SKIP_UPDATE_FLAG}" -eq 0 ]]; then
        SWIFT_ARGS+=(--skip-update)
      fi
    fi
    ;;
esac

SWIFT_ARGS+=(
  -Xswiftc -module-cache-path -Xswiftc "${MODULE_CACHE}"
  "$@"
)

SWIFT_CMD=(
  env
  "CLANG_MODULE_CACHE_PATH=${MODULE_CACHE}"
  "SWIFTPM_MODULECACHE_OVERRIDE=${MODULE_CACHE}"
  swift
  "${SUBCOMMAND}"
  "${SWIFT_ARGS[@]}"
)

case "${SUBCOMMAND}" in
  build|test|run)
    STDERR_LOG="$(mktemp)"
    trap 'rm -f "${STDERR_LOG}"' EXIT
    set +e
    "${SWIFT_CMD[@]}" 2>"${STDERR_LOG}"
    RC=$?
    set -e
    if [[ -s "${STDERR_LOG}" ]]; then
      cat "${STDERR_LOG}" >&2
    fi
    if [[ "${RC}" -ne 0 ]] && grep -qiE 'Failed to clone repository|not allowed by policy|unable to access|Could not resolve host|failed to fetch|cannot be resolved|not found in cache|Network is unreachable' "${STDERR_LOG}"; then
      cat >&2 <<'EOF'

Error: Offline SwiftPM command failed because a dependency in Package.resolved is missing from the local cache or checkouts.
Run the following in a networked shell first, then retry:
  ./scripts/macos-swift.sh package resolve
EOF
    fi
    exit "${RC}"
    ;;
  *)
    exec "${SWIFT_CMD[@]}"
    ;;
esac
