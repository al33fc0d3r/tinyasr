#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
CRATE_DIR="${APP_DIR}/native/tinyasr_ffi"
JNI_OUT="${APP_DIR}/android/app/src/main/jniLibs"

# Pick Android NDK automatically if ANDROID_NDK_HOME is unset.
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [[ -n "${SDK_ROOT}" && -d "${SDK_ROOT}/ndk" ]]; then
    LATEST_NDK="$(ls -1 "${SDK_ROOT}/ndk" | sort -V | tail -n 1 || true)"
    if [[ -n "${LATEST_NDK}" ]]; then
      export ANDROID_NDK_HOME="${SDK_ROOT}/ndk/${LATEST_NDK}"
    fi
  fi
fi

if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "${ANDROID_NDK_HOME}" ]]; then
  echo "ERROR: ANDROID_NDK_HOME is not set and could not be auto-detected under ANDROID_HOME/ndk." >&2
  exit 1
fi

echo "Using ANDROID_NDK_HOME=${ANDROID_NDK_HOME}"
mkdir -p "${JNI_OUT}"

cargo ndk \
  --manifest-path "${CRATE_DIR}/Cargo.toml" \
  -t arm64-v8a \
  --platform 24 \
  -o "${JNI_OUT}" \
  build --release

SO_PATH="${JNI_OUT}/arm64-v8a/libtinyasr_ffi.so"
if [[ ! -f "${SO_PATH}" ]]; then
  echo "ERROR: Expected output library not found at ${SO_PATH}" >&2
  exit 1
fi

echo "Built ${SO_PATH} ($(du -h "${SO_PATH}" | awk '{print $1}'))"

# Verify exported tinyasr_* symbols.
NM_BIN="$(find "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt" -name llvm-nm 2>/dev/null | head -n 1 || true)"
if [[ -z "${NM_BIN}" ]] && command -v nm >/dev/null 2>&1; then
  NM_BIN="$(command -v nm)"
fi
if [[ -n "${NM_BIN}" ]]; then
  echo "Checking exported tinyasr_* symbols via ${NM_BIN}:"
  "${NM_BIN}" -D --defined-only "${SO_PATH}" | grep -E ' T tinyasr_' | tee /tmp/tinyasr_symbols.txt
  COUNT="$(wc -l < /tmp/tinyasr_symbols.txt | tr -d ' ')"
  echo "Exported tinyasr_* symbol count: ${COUNT}"
  for sym in tinyasr_version tinyasr_load_file tinyasr_free tinyasr_set_threads tinyasr_file_new tinyasr_file_push tinyasr_file_next tinyasr_file_finish tinyasr_file_progress tinyasr_file_position tinyasr_file_free tinyasr_ffi_init_logging tinyasr_android_pin_big_cores; do
    if ! grep -q " ${sym}\$" /tmp/tinyasr_symbols.txt; then
      echo "ERROR: Missing required exported symbol: ${sym}" >&2
      exit 1
    fi
  done
  rm -f /tmp/tinyasr_symbols.txt
fi
