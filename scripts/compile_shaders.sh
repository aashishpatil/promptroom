#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [ -f "${APP_DIR}/PromptRoomCore/Shaders/PromptRoomKernels.metal" ]; then
  CORE_DIR="${APP_DIR}/PromptRoomCore"
elif [ -f "${APP_DIR}/../PromptRoomCore/Shaders/PromptRoomKernels.metal" ]; then
  CORE_DIR="$(cd "${APP_DIR}/../PromptRoomCore" && pwd)"
else
  echo "ERROR: Could not locate PromptRoomCore/Shaders/PromptRoomKernels.metal" >&2
  exit 1
fi
SHADER_SRC="${CORE_DIR}/Shaders/PromptRoomKernels.metal"

BUILD_IOS=false
if [ "${1:-}" = "--all" ] || [ "${1:-}" = "--ios" ]; then
  BUILD_IOS=true
fi

compile_metallib() {
  local sdk="$1"
  local out_path="$2"
  local tmp_air
  tmp_air="$(mktemp -t PromptRoomKernels).air"
  trap 'rm -f "${tmp_air}"' RETURN
  mkdir -p "$(dirname "${out_path}")"
  echo "Compiling ${SHADER_SRC} [${sdk}] -> ${out_path} ..."
  xcrun -sdk "${sdk}" metal -fcikernel -c "${SHADER_SRC}" -o "${tmp_air}"
  xcrun -sdk "${sdk}" metallib -cikernel "${tmp_air}" -o "${out_path}"
  echo "Done: ${out_path} ($(wc -c < "${out_path}" | tr -d ' ') bytes)"
}

compile_metallib macosx "${APP_DIR}/Resources/PromptRoomKernels.metallib"

if [ "${BUILD_IOS}" = true ]; then
  compile_metallib iphoneos "${CORE_DIR}/CompiledShaders/PromptRoomKernels-ios.metallib"
  compile_metallib iphonesimulator "${CORE_DIR}/CompiledShaders/PromptRoomKernels-iossim.metallib"
fi
