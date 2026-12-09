#!/usr/bin/env bash
set -euo pipefail

# Idempotent, non-interactive environment setup for Macro Deck.
# Invoked automatically by .agents/environment.json from the repository root.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOCAL_BIN="${HOME}/.local/bin"
GITLEAKS_VERSION="8.30.1"
CHECK_JSONSCHEMA_VERSION="0.40.0"

mkdir -p "${LOCAL_BIN}"

# Persist ~/.local/bin on PATH before any non-interactive early-return guards in ~/.bashrc.
PATH_EXPORT='export PATH="$HOME/.local/bin:$PATH"'
if [[ -f "${HOME}/.bashrc" ]] && ! grep -qxF "${PATH_EXPORT}" "${HOME}/.bashrc"; then
  TMP_BASHRC="$(mktemp "${HOME}/.bashrc.tmp.XXXXXX")"
  {
    printf '%s\n' "${PATH_EXPORT}"
    cat "${HOME}/.bashrc"
  } > "${TMP_BASHRC}"
  mv "${TMP_BASHRC}" "${HOME}/.bashrc"
fi
export PATH="${LOCAL_BIN}:${PATH}"

# 1. JSON Schema validator (for `make protocol-check`) in an isolated venv (PEP 668 safe)
if ! command -v check-jsonschema >/dev/null 2>&1; then
  if command -v python3 >/dev/null 2>&1; then
    VENV_DIR="${HOME}/.local/share/macro-deck/venvs/check-jsonschema"
    mkdir -p "$(dirname "${VENV_DIR}")"
    if [[ ! -x "${VENV_DIR}/bin/check-jsonschema" ]]; then
      python3 -m venv "${VENV_DIR}"
      "${VENV_DIR}/bin/pip" install --quiet "check-jsonschema==${CHECK_JSONSCHEMA_VERSION}"
    fi
    ln -sfn "${VENV_DIR}/bin/check-jsonschema" "${LOCAL_BIN}/check-jsonschema"
  fi
fi

# 2. Gitleaks (pinned to match CI & docker-compose.ci.yml, for `make secrets-check`)
if ! command -v gitleaks >/dev/null 2>&1; then
  OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
  ARCH="$(uname -m)"
  case "${ARCH}" in
    x86_64|amd64) GL_ARCH="x64" ;;
    aarch64|arm64) GL_ARCH="arm64" ;;
    *)
      echo "Unsupported architecture for gitleaks: ${ARCH}" >&2
      exit 1
      ;;
  esac

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT
  curl -fsSL \
    "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_${OS}_${GL_ARCH}.tar.gz" \
    -o "${TMP_DIR}/gitleaks.tar.gz"
  tar -xzf "${TMP_DIR}/gitleaks.tar.gz" -C "${TMP_DIR}" gitleaks
  install -m 0755 "${TMP_DIR}/gitleaks" "${LOCAL_BIN}/gitleaks"
fi

# 3. Flutter / Dart dependencies (for `make mobile-test`)
if command -v flutter >/dev/null 2>&1 && [[ -d "${ROOT_DIR}/apps/mobile" ]]; then
  (cd "${ROOT_DIR}/apps/mobile" && flutter pub get)
fi

# 4. SwiftPM dependencies on macOS hosts (for `make macos-build` / `make macos-test`)
if [[ "$(uname -s)" == "Darwin" ]] && command -v swift >/dev/null 2>&1 && [[ -x "${ROOT_DIR}/scripts/macos-swift.sh" ]]; then
  "${ROOT_DIR}/scripts/macos-swift.sh" package resolve
fi
