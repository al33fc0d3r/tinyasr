#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${APP_DIR}/.." && pwd)"
OUT_DIR="${APP_DIR}/assets/models"

mkdir -p "${OUT_DIR}"

echo "Extracting tinyasr and Silero VAD models from ${REPO_ROOT}/models..."
gzip -dc "${REPO_ROOT}/models/ta-te-kn-ml.tzf.gz" > "${OUT_DIR}/ta-te-kn-ml.tzf"
gzip -dc "${REPO_ROOT}/models/en-ru-uk.tzf.gz" > "${OUT_DIR}/en-ru-uk.tzf"
gzip -dc "${REPO_ROOT}/models/silero_vad.onnx.gz" > "${OUT_DIR}/silero_vad.onnx"
rm -f "${OUT_DIR}/ta-te-kn-ml.tzf.gz" "${OUT_DIR}/en-ru-uk.tzf.gz" "${OUT_DIR}/silero_vad.onnx.gz"

CAMPPLUS_NAME="3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
CAMPPLUS_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/${CAMPPLUS_NAME}"
CAMPPLUS_SHA256="53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b"
CAMPPLUS_DEST="${OUT_DIR}/${CAMPPLUS_NAME}"

verify_sha256() {
  local file="$1"
  local expected="$2"
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${file}" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "${file}" | awk '{print $1}')"
  else
    echo "WARNING: neither sha256sum nor shasum found; skipping hash check" >&2
    return 0
  fi
  if [[ "${actual}" != "${expected}" ]]; then
    echo "ERROR: SHA-256 mismatch for ${file}: got ${actual}, expected ${expected}" >&2
    return 1
  fi
  echo "Verified SHA-256 for ${file}: ${actual}"
}

if [[ -f "${CAMPPLUS_DEST}" ]] && verify_sha256 "${CAMPPLUS_DEST}" "${CAMPPLUS_SHA256}" 2>/dev/null; then
  echo "CAM++ model already present and verified."
else
  echo "Downloading ${CAMPPLUS_NAME}..."
  tmp_file="${CAMPPLUS_DEST}.part"
  rm -f "${tmp_file}"
  curl -fL --retry 3 --retry-delay 2 -o "${tmp_file}" "${CAMPPLUS_URL}"
  verify_sha256 "${tmp_file}" "${CAMPPLUS_SHA256}"
  mv -f "${tmp_file}" "${CAMPPLUS_DEST}"
fi

ls -lh "${OUT_DIR}"
