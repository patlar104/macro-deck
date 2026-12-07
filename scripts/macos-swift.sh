#!/usr/bin/env bash
set -euo pipefail

# Single source of truth for isolated SwiftPM/Clang module caches in apps/macos/.build.
# Usage: scripts/macos-swift.sh <build|test|run> [extra swift args...]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="${ROOT_DIR}/apps/macos"
MACOS_BUILD="${MACOS_DIR}/.build"
MODULE_CACHE="${MACOS_BUILD}/module-cache"
SPM_CACHE="${MACOS_BUILD}/spm"

mkdir -p "${MODULE_CACHE}" "${SPM_CACHE}"

if [[ $# -lt 1 ]]; then
  echo "Usage: scripts/macos-swift.sh <build|test|run> [args...]" >&2
  exit 1
fi

SUBCOMMAND="$1"
shift

exec env \
  CLANG_MODULE_CACHE_PATH="${MODULE_CACHE}" \
  SWIFTPM_MODULECACHE_OVERRIDE="${MODULE_CACHE}" \
  swift "${SUBCOMMAND}" \
    --disable-sandbox \
    --package-path "${MACOS_DIR}" \
    --cache-path "${SPM_CACHE}/cache" \
    --config-path "${SPM_CACHE}/config" \
    --security-path "${SPM_CACHE}/security" \
    -Xswiftc -module-cache-path -Xswiftc "${MODULE_CACHE}" \
    "$@"
