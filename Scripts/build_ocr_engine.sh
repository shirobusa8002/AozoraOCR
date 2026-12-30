#!/bin/bash
# Standalone developer build. Never replace the bundled runtime.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
arch="${ENGINE_ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported architecture: $arch" >&2; exit 2 ;; esac
build="$root/.build/ocr-engine/$arch"
cmake_bin="${CMAKE:-cmake}"
if [[ -z "${CMAKE:-}" ]] && ! command -v cmake >/dev/null; then
    cmake_bin="$root/.build/tools/bin/cmake"
fi
"$cmake_bin" -S "$root/Engine" -B "$build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0
"$cmake_bin" --build "$build" --config Release --target aozora-engine -j "${INFERENCE_JOBS:-6}"
