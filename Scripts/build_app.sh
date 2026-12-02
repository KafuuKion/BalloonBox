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

# Release by default: the editing target is 60 fps and debug is much slower.
# BBOX_CONFIGURATION=debug overrides it. BBOX_OFFSCREEN=1 builds the separate
# diagnostic app with the windowless --offscreen-* commands compiled in.
configuration="${BBOX_CONFIGURATION:-release}"
build_dir="${BBOX_BUILD_DIR:-${TMPDIR:-/tmp}/BalloonBox-build}"
mkdir -p "$build_dir"
build_dir="$(cd "$build_dir" && pwd -P)"
if [[ ${BBOX_OFFSCREEN:-0} == 1 ]]; then
    variant=offscreen
    app_name=BalloonBox-Offscreen
    swift_flags=(-Xswiftc -DBALLOONBOX_OFFSCREEN)
else
    variant=shipped
    app_name=BalloonBox
    swift_flags=()
fi

# Each variant keeps its own scratch directory so rebuilds stay incremental.
export CLANG_MODULE_CACHE_PATH="$build_dir/cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$build_dir/cache/swift"
build_options=(
    --package-path "$project_root"
    --scratch-path "$build_dir/scratch/$variant"
    --cache-path "$build_dir/cache/swiftpm"
    --config-path "$build_dir/swiftpm-config"
    --security-path "$build_dir/swiftpm-security"
    --configuration "$configuration"
    ${swift_flags[@]+"${swift_flags[@]}"}
)
swift build "${build_options[@]}" "$@"
binary_dir="$(swift build "${build_options[@]}" "$@" --show-bin-path)"

app="$build_dir/$app_name.app"
contents="$app/Contents"
rm -rf "$app"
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

if [[ $variant == offscreen ]]; then
    # Its own identity keeps diagnostics out of the user's BalloonBox preferences, and
    # without document types or Quick Look it never offers itself in Finder.
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.balloonbox.offscreen' \
        -c 'Set :CFBundleName BalloonBox Offscreen' -c 'Delete :CFBundleDocumentTypes' "$contents/Info.plist"
else
    bash "$project_root/Extensions/ProjectQuickLook/build.sh" "$contents" "$build_dir/cache/quicklook"
fi
codesign --force --sign - "$app"
printf '\n%s\n' "$app"
