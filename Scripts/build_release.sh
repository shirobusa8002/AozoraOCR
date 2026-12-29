#!/bin/bash
# Build an ad-hoc signed universal app and a read-only distribution image.
# Only the two named release artifacts are replaced; other dist files are untouched.
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo_dir"
command -v xcodegen >/dev/null || { printf '%s\n' 'XcodeGen が必要です。' >&2; exit 1; }
[[ -f Distribution/はじめに.txt ]] || { printf '%s\n' 'Distribution/はじめに.txt が見つかりません。' >&2; exit 1; }
mkdir -p dist
stage_dir="$(mktemp -d "$repo_dir/dist/.aozora-release.XXXXXXXX")"
committed=0
old_app=0
old_dmg=0
new_app=0
new_dmg=0
app_target="$repo_dir/dist/AozoraOCR.app"
dmg_target=""
cleanup() {
    local status=$?
    local failed=0
    trap - EXIT INT TERM
    set +e
    if [[ "$committed" -ne 1 ]]; then
        # Keep the staging directory, including backups, if any restoration fails.
        if [[ "$new_dmg" -eq 1 && ( -e "$dmg_target" || -L "$dmg_target" ) ]]; then mv "$dmg_target" "$stage_dir/rejected.dmg" || failed=1; fi
        if [[ "$new_app" -eq 1 && ( -e "$app_target" || -L "$app_target" ) ]]; then mv "$app_target" "$stage_dir/rejected.app" || failed=1; fi
        if [[ "$old_dmg" -eq 1 && ( -e "$stage_dir/previous.dmg" || -L "$stage_dir/previous.dmg" ) ]]; then mv "$stage_dir/previous.dmg" "$dmg_target" || failed=1; fi
        if [[ "$old_app" -eq 1 && ( -e "$stage_dir/previous.app" || -L "$stage_dir/previous.app" ) ]]; then mv "$stage_dir/previous.app" "$app_target" || failed=1; fi
    fi
    if [[ "$failed" -eq 0 ]]; then
        rm -rf -- "$stage_dir"
    else
        printf '復元できなかったファイルがあります。バックアップを保持しました: %s\n' "$stage_dir" >&2
        status=1
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

xcodegen generate
xcodebuild -project AozoraOCR.xcodeproj -scheme AozoraOCR -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$stage_dir/DerivedData" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET=15.0 \
    CODE_SIGNING_ALLOWED=NO build
built_app="$stage_dir/DerivedData/Build/Products/Release/AozoraOCR.app"
[[ -d "$built_app" ]] || { printf '%s\n' 'ビルド済みアプリが見つかりません。' >&2; exit 1; }
plist="$built_app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || { printf '不正なバージョン: %s\n' "$version" >&2; exit 1; }
build_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
icon_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$plist")"
[[ -n "$build_version" && "$icon_name" == "AppIcon" ]] || { printf '%s\n' 'ビルド番号またはアイコン設定が不正です。' >&2; exit 1; }
[[ -f "$built_app/Contents/Resources/AppIcon.icns" && -s "$built_app/Contents/Resources/AppIcon.icns" ]] || { printf '%s\n' 'AppIcon.icns が見つからないか空です。' >&2; exit 1; }
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
[[ "$executable" == "AozoraOCR" ]] || { printf '%s\n' '実行ファイル名が予期した値ではありません。' >&2; exit 1; }
archs="$(/usr/bin/lipo -archs "$built_app/Contents/MacOS/$executable")"
case " $archs " in *' arm64 '*) ;; *) printf '%s\n' 'arm64 が含まれていません。' >&2; exit 1 ;; esac
case " $archs " in *' x86_64 '*) ;; *) printf '%s\n' 'x86_64 が含まれていません。' >&2; exit 1 ;; esac

for executable in llama-server inference-supervisor; do
    runtime_executable="$built_app/Contents/Resources/Inference/$executable"
    [[ -x "$runtime_executable" ]] || { printf '推論実行ファイルがありません: %s\n' "$executable" >&2; exit 1; }
    for architecture in arm64 x86_64; do /usr/bin/lipo -verify_arch "$architecture" "$runtime_executable"; done
    if /usr/bin/otool -L "$runtime_executable" | grep '^[[:space:]]' | grep -Ev '^[[:space:]]+(/usr/lib/|/System/Library/)' >/dev/null; then
        printf '推論ランタイムに外部ライブラリへの参照があります: %s\n' "$executable" >&2; exit 1
    fi
    /usr/bin/codesign --force --sign - "$runtime_executable"
done
python3 "$repo_dir/Scripts/runtime_manifest.py" "$built_app/Contents/Resources/Inference" --refresh
/usr/bin/codesign --force --sign - "$built_app"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$built_app"

image_root="$stage_dir/image-root"
mkdir "$image_root"
/usr/bin/ditto "$built_app" "$image_root/AozoraOCR.app"
ln -s /Applications "$image_root/Applications"
cp 'Distribution/はじめに.txt' "$image_root/はじめに.txt"
image="$stage_dir/candidate.dmg"
/usr/bin/hdiutil create -quiet -fs HFS+ -format UDZO -volname AozoraOCR -srcfolder "$image_root" "$image"
/usr/bin/hdiutil verify "$image"

# Nothing is published until the app signature, architectures, and image pass.
dmg_target="$repo_dir/dist/AozoraOCR-$version.dmg"
# Ignore interruption only during the short pair of artifact replacements.
trap '' INT TERM
if [[ -e "$app_target" || -L "$app_target" ]]; then old_app=1; mv "$app_target" "$stage_dir/previous.app"; fi
if [[ -e "$dmg_target" || -L "$dmg_target" ]]; then old_dmg=1; mv "$dmg_target" "$stage_dir/previous.dmg"; fi
new_app=1; mv "$built_app" "$app_target"
new_dmg=1; mv "$image" "$dmg_target"
committed=1
trap 'exit 130' INT
trap 'exit 143' TERM
printf '\n完了: %s\n完了: %s\n' "$app_target" "$dmg_target"
