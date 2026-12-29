#!/bin/bash
# Build a self-contained runtime. No system libraries from Homebrew are bundled.
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
revision=7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9
cache="$repo_dir/.build/inference"
source_dir="$cache/llama.cpp-$revision"
output="${1:-$cache/runtime}"
architectures="${INFERENCE_ARCHS:-arm64 x86_64}"
cmake_bin="${CMAKE:-cmake}"
command -v "$cmake_bin" >/dev/null || { echo 'CMake 3.14以上が必要です。CMAKEで実行ファイルを指定できます。' >&2; exit 1; }
mkdir -p "$cache" "$output"
if [[ ! -f "$source_dir/CMakeLists.txt" ]]; then
    archive="$cache/llama-$revision.tar.gz"
    curl -fL --retry 2 "https://github.com/ggml-org/llama.cpp/archive/$revision.tar.gz" -o "$archive.tmp"
    mv "$archive.tmp" "$archive"
    printf '%s  %s\n' d8a956f315a190fd25b1f11103a8394b1009d05fa18d63715731d25c4039fd92 "$archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C "$cache"
fi
for architecture in $architectures; do
    build="$cache/build-$architecture"
    metal=OFF
    [[ "$architecture" != arm64 ]] || metal=ON
    "$cmake_bin" -S "$source_dir" -B "$build" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES="$architecture" -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
        -DLLAMA_BUILD_NUMBER=13743 -DLLAMA_BUILD_COMMIT="$revision" \
        -DBUILD_SHARED_LIBS=OFF -DGGML_BACKEND_DL=OFF -DGGML_NATIVE=OFF \
        -DGGML_METAL="$metal" -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_BLAS=OFF \
        -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF \
        -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_TOOLS=ON \
        -DLLAMA_BUILD_UI=OFF
    "$cmake_bin" --build "$build" --config Release --target llama-server -j "${INFERENCE_JOBS:-6}"
    xcrun clang -O2 -Wall -Wextra -Werror -arch "$architecture" -mmacosx-version-min=15.0 \
        "$repo_dir/Scripts/inference_supervisor.c" -o "$build/bin/inference-supervisor"
done
for executable in llama-server inference-supervisor; do
    inputs=()
    for architecture in $architectures; do inputs+=("$cache/build-$architecture/bin/$executable"); done
    lipo -create "${inputs[@]}" -output "$output/$executable"
    chmod +x "$output/$executable"
done
cp "$source_dir/LICENSE" "$output/llama.cpp-LICENSE.txt"
# CMake aggregates the licenses of the dependencies actually linked into this build.
sed -e '1,3d' -e '/^nullptr$/,$d' -e 's/^R"=L=(//' -e 's/)=L="[,]*$//' \
    "$cache/build-${architectures%% *}/license.cpp" > "$output/llama.cpp-NOTICES.txt"
printf '%s\n' "$revision" > "$output/llama.cpp-revision.txt"
for executable in llama-server inference-supervisor; do
    # All inference libraries must be statically linked into the executable.
    if otool -L "$output/$executable" | grep '^[[:space:]]' | grep -Ev '^[[:space:]]+(/usr/lib/|/System/Library/)' >/dev/null; then
        echo "配布できない動的ライブラリ参照: $executable" >&2; exit 1
    fi
done

python3 "$repo_dir/Scripts/runtime_manifest.py" "$output" --tag b13743 --revision "$revision" \
    --source-sha256 d8a956f315a190fd25b1f11103a8394b1009d05fa18d63715731d25c4039fd92
