#!/bin/bash
set -euo pipefail

extension_root="$(cd "$(dirname "$0")" && pwd -P)"
project_root="$(cd "$extension_root/../.." && pwd -P)"
app_contents="$1"
module_cache="$2"
extension_contents="$app_contents/PlugIns/BalloonBoxProjectQuickLook.appex/Contents"
mkdir -p "$extension_contents/MacOS" "$module_cache"
cp "$extension_root/Info.plist" "$extension_contents/Info.plist"

xcrun swiftc -swift-version 6 -target arm64-apple-macosx26.0 \
    -application-extension -parse-as-library -module-name BalloonBoxProjectQuickLook \
    -module-cache-path "$module_cache" -Xlinker -e -Xlinker _NSExtensionMain \
    "$extension_root/PreviewProvider.swift" \
    "$project_root/Sources/BalloonBox/ProjectAttachmentArchive.swift" \
    "$project_root/Sources/BalloonBox/ProjectPreviewSnapshot.swift" \
    -o "$extension_contents/MacOS/BalloonBoxProjectQuickLook"

plutil -lint "$extension_contents/Info.plist"
extension_bundle="$(dirname "$extension_contents")"
codesign --force --sign - --entitlements "$extension_root/Entitlements.plist" "$extension_bundle"
codesign --verify --strict "$extension_bundle"
