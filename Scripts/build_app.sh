#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd -P)"

# Command Line Tools ship without the SwiftUIMacros plugin. SDKs whose SwiftUI
# declares @State as a macro then fail to compile, so fall back to the newest
# installed SDK that still uses the property wrapper. Xcode installs are unaffected.
if [[ -z ${SDKROOT:-} ]]; then
    toolchain_plugins="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins"
    if [[ ! -e $toolchain_plugins/libSwiftUIMacros.dylib ]]; then
        swiftui_needs_plugin() {
            grep -q 'macro State()' "$1/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface" 2>/dev/null
        }
        default_sdk="$(xcrun --sdk macosx --show-sdk-path)"
        if swiftui_needs_plugin "$default_sdk"; then
            for candidate in $(ls -d "$(dirname "$default_sdk")"/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV); do
                if [[ ! -L $candidate ]] && ! swiftui_needs_plugin "$candidate"; then
                    export SDKROOT="$candidate"
                    printf 'Using %s (toolchain has no SwiftUIMacros plugin)\n' "$SDKROOT" >&2
                    break
                fi
            done
        fi
    fi
fi

output="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox.XXXXXXXX")"
scratch_path="$output/.build"
export CLANG_MODULE_CACHE_PATH="$output/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$output/swift-cache"
build_options=(
    --package-path "$project_root"
    --scratch-path "$scratch_path"
    --cache-path "$output/swiftpm-cache"
    --config-path "$output/swiftpm-config"
    --security-path "$output/swiftpm-security"
    --configuration debug
)
swift build "${build_options[@]}" "$@"
binary_dir="$(swift build "${build_options[@]}" "$@" --show-bin-path)"

app="$output/BalloonBox.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$binary_dir/BalloonBox" "$contents/MacOS/"
cp -R "$binary_dir/BalloonBox_BalloonBox.bundle" "$contents/Resources/"
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleExecutable</key>
    <string>BalloonBox</string>
    <key>CFBundleIdentifier</key>
    <string>local.balloonbox.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>BalloonBox</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>BalloonBox 文稿</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>local.balloonbox.project</string>
                <string>local.balloonbox.project-gzip</string>
                <string>local.balloonbox.pose</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>local.balloonbox.project</string>
            <key>UTTypeDescription</key>
            <string>BalloonBox 场景项目</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string><string>public.content</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>bbproj</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>local.balloonbox.project-gzip</string>
            <key>UTTypeDescription</key>
            <string>BalloonBox 压缩项目</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string><string>public.content</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>bbprojgz</string></array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>local.balloonbox.pose</string>
            <key>UTTypeDescription</key>
            <string>BalloonBox 人物姿势</string>
            <key>UTTypeConformsTo</key>
            <array><string>public.data</string><string>public.content</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array><string>bbpose</string></array>
            </dict>
        </dict>
    </array>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

bash "$project_root/Extensions/ProjectQuickLook/build.sh" "$contents" "$output/quicklook-cache"
codesign --force --sign - "$app"
plutil -lint "$contents/Info.plist"
codesign --verify --strict "$app"
# Always check the packaged resource; scene conformance is an explicit QA task.
if [[ ${BBOX_RUN_SCENE_CHECK:-0} == 1 ]]; then
    "$contents/MacOS/BalloonBox" --self-check
else
    "$contents/MacOS/BalloonBox" --check-packaged-resources
fi
printf '\n%s\n' "$app"
