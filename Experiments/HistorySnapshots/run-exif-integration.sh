#!/bin/bash
# First integrate the history and EXIF sources, then apply ConnectPhotoExifHistory.patch.
set -eu
if [ "$#" -ne 2 ]; then
    echo "usage: bash run-exif-integration.sh /path/to/combined/project /path/to/D84_iPhone_15/IMG_1277.HEIC" >&2
    exit 2
fi
project=$(cd "$1" && pwd)
photo=$2
assets=$(cd "$(dirname "$0")" && pwd)
testroot=$(mktemp -d /private/tmp/bb-exif-action-check.XXXXXX)
mkdir -p "$testroot/project" "$testroot/output"
cp "$project/Package.swift" "$testroot/project/"
cp -R "$project/Sources" "$testroot/project/Sources"
cp "$assets/ExifActionIntegrationCheck.swift" "$testroot/project/Sources/BalloonBox/"
python3 - "$testroot/project/Sources/BalloonBox/BalloonBoxApp.swift" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
tag = '            case "--offscreen-action-history-check":'
assert s.count(tag) == 1, 'History CLI route is missing or ambiguous'
s = s.replace(tag, '''            case "--offscreen-exif-history-integration":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和输出目录。") }
                try await ExifActionIntegrationCheck.run(source: URL(fileURLWithPath: arguments[2]), output: URL(fileURLWithPath: arguments[3]))
''' + tag)
p.write_text(s)
PY
export SWIFTPM_MODULECACHE_OVERRIDE="$testroot/modules"
export CLANG_MODULE_CACHE_PATH="$testroot/modules"
swift build --disable-sandbox --package-path "$testroot/project" --scratch-path "$testroot/build" --cache-path "$testroot/cache" --config-path "$testroot/config" --security-path "$testroot/security" -j 2
"$testroot/build/debug/BalloonBox" --offscreen-exif-history-integration "$photo" "$testroot/output"
