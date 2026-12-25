#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACAPP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${MACAPP_DIR}"

TMP_AIR="$(mktemp -t PromptRoomKernels).air"
trap 'rm -f "${TMP_AIR}"' EXIT

echo "Compiling Shaders/PromptRoomKernels.metal -> Resources/PromptRoomKernels.metallib ..."
xcrun -sdk macosx metal -fcikernel -c Shaders/PromptRoomKernels.metal -o "${TMP_AIR}"
xcrun -sdk macosx metallib -cikernel "${TMP_AIR}" -o Resources/PromptRoomKernels.metallib
echo "Done: Resources/PromptRoomKernels.metallib ($(wc -c < Resources/PromptRoomKernels.metallib | tr -d ' ') bytes)"
