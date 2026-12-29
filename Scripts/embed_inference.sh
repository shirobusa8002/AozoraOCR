#!/bin/bash
set -euo pipefail
repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
runtime="$repo_dir/.build/inference/runtime"
revision=7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9
if [[ ! -x "$runtime/llama-server" || ! -x "$runtime/inference-supervisor" || \
      ! -f "$runtime/runtime-manifest.json" || ! -f "$runtime/llama.cpp-revision.txt" || "$(cat "$runtime/llama.cpp-revision.txt")" != "$revision" || \
      "$repo_dir/Scripts/build_inference.sh" -nt "$runtime/llama-server" || \
      "$repo_dir/Scripts/runtime_manifest.py" -nt "$runtime/runtime-manifest.json" || \
      "$repo_dir/Scripts/inference_supervisor.c" -nt "$runtime/inference-supervisor" ]]; then
    "$repo_dir/Scripts/build_inference.sh" "$runtime"
fi
for executable in llama-server inference-supervisor; do
    for architecture in ${ARCHS:-arm64 x86_64}; do
        lipo -verify_arch "$architecture" "$runtime/$executable"
    done
done
destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Inference"
mkdir -p "$destination"
for file in llama-server inference-supervisor llama.cpp-LICENSE.txt llama.cpp-NOTICES.txt llama.cpp-revision.txt runtime-manifest.json; do
    cp "$runtime/$file" "$destination/$file"
done
for executable in llama-server inference-supervisor; do
    identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
    [[ -n "$identity" ]] || identity=-
    codesign --force --sign "$identity" "$destination/$executable"
done

python3 "$repo_dir/Scripts/runtime_manifest.py" "$destination" --refresh
