#!/bin/bash
# Build a self-contained runtime. No system libraries from Homebrew are bundled.
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
revision="${INFERENCE_REVISION:-7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9}"
tag="${INFERENCE_TAG:-b13743}"
source_sha="${INFERENCE_SOURCE_SHA256:-d8a956f315a190fd25b1f11103a8394b1009d05fa18d63715731d25c4039fd92}"
[[ "$revision" =~ ^[0-9a-f]{40}$ && "$source_sha" =~ ^[0-9a-f]{64}$ && "$tag" =~ ^[A-Za-z0-9._-]+$ ]] || { echo 'リビジョン・タグ・SHA-256が不正です。' >&2; exit 1; }
if [[ "$revision" != 7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9 && $# -eq 0 ]]; then
    echo '候補ランタイムには別の出力ディレクトリを指定してください。' >&2; exit 1
fi
build_number=0
[[ ! "$tag" =~ ^b([0-9]+)$ ]] || build_number="${BASH_REMATCH[1]}"
cache="$repo_dir/.build/inference"
source_dir="$cache/llama.cpp-$revision"
output="${1:-$cache/runtime}"
if [[ "$revision" != 7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9 || "$tag" != b13743 || "$source_sha" != d8a956f315a190fd25b1f11103a8394b1009d05fa18d63715731d25c4039fd92 ]]; then
    [[ $# -gt 0 ]] || { echo '候補ランタイムには別の出力先が必要です。' >&2; exit 1; }
    python3 -c 'import os,sys; sys.exit(os.path.realpath(sys.argv[1]) == os.path.realpath(sys.argv[2]))' "$output" "$cache/runtime" || {
        echo '候補ランタイムで同梱用キャッシュを上書きできません。' >&2; exit 1;
    }
fi
architectures="${INFERENCE_ARCHS:-arm64 x86_64}"
cmake_bin="${CMAKE:-cmake}"
if [[ -z "${CMAKE:-}" ]] && ! command -v cmake >/dev/null && [[ -x "$repo_dir/.build/tools/bin/cmake" ]]; then
    cmake_bin="$repo_dir/.build/tools/bin/cmake"
fi
command -v "$cmake_bin" >/dev/null || { echo 'CMake 3.14以上が必要です。CMAKEで実行ファイルを指定できます。' >&2; exit 1; }
mkdir -p "$cache" "$output"
if [[ ! -f "$source_dir/CMakeLists.txt" ]]; then
    archive="$cache/llama-$revision.tar.gz"
    curl -fL --retry 2 "https://github.com/ggml-org/llama.cpp/archive/$revision.tar.gz" -o "$archive.tmp"
    mv "$archive.tmp" "$archive"
    printf '%s  %s\n' "$source_sha" "$archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C "$cache"
fi
for architecture in $architectures; do
    build="$cache/build-$architecture"
    [[ "$revision" == 7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9 ]] || build="$cache/build-$revision-$architecture"
    metal=OFF
    [[ "$architecture" != arm64 ]] || metal=ON
    "$cmake_bin" -S "$source_dir" -B "$build" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES="$architecture" -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
        -DLLAMA_BUILD_NUMBER="$build_number" -DLLAMA_BUILD_COMMIT="$revision" \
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
    for architecture in $architectures; do
        build="$cache/build-$architecture"
        [[ "$revision" == 7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9 ]] || build="$cache/build-$revision-$architecture"
        inputs+=("$build/bin/$executable")
    done
    lipo -create "${inputs[@]}" -output "$output/$executable"
    chmod +x "$output/$executable"
done
cp "$source_dir/LICENSE" "$output/llama.cpp-LICENSE.txt"
# CMake aggregates the licenses of the dependencies actually linked into this build.
sed -e '1,3d' -e '/^nullptr$/,$d' -e 's/^R"=L=(//' -e 's/)=L="[,]*$//' \
    "$build/license.cpp" > "$output/llama.cpp-NOTICES.txt"
printf '%s\n' "$revision" > "$output/llama.cpp-revision.txt"
for executable in llama-server inference-supervisor; do
    # All inference libraries must be statically linked into the executable.
    if otool -L "$output/$executable" | grep '^[[:space:]]' | grep -Ev '^[[:space:]]+(/usr/lib/|/System/Library/)' >/dev/null; then
        echo "配布できない動的ライブラリ参照: $executable" >&2; exit 1
    fi
done

for executable in llama-server inference-supervisor; do codesign --force --sign - "$output/$executable"; done
python3 "$repo_dir/Scripts/runtime_manifest.py" "$output" --tag "$tag" --revision "$revision" \
    --source-sha256 "$source_sha"
