#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACAPP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

REPO="${PROMPTROOM_REPO:-aashishpatil/promptroom}"
TAG="${1:-latest}"
DEST_DIR="${MACAPP_DIR}/Resources/CoreImageAdapter"
DEST_FILE="${DEST_DIR}/adapters.safetensors"

mkdir -p "${DEST_DIR}"

if [ "${TAG}" = "latest" ]; then
  URL="https://github.com/${REPO}/releases/latest/download/adapters.safetensors"
else
  URL="https://github.com/${REPO}/releases/download/${TAG}/adapters.safetensors"
fi

echo "Downloading Core Image LoRA adapter from ${URL} ..."
curl -fL --progress-bar "${URL}" -o "${DEST_FILE}.tmp"
mv "${DEST_FILE}.tmp" "${DEST_FILE}"
echo "Saved ${DEST_FILE} ($(wc -c < "${DEST_FILE}" | tr -d ' ') bytes)"
