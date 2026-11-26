#!/bin/bash
set -euo pipefail
if [[ "$#" != 4 ]]; then
    echo 'usage: run-placement-integration.sh <merged source root> <Donut_P_r866_Open_Static.usdz> <ContactRod_4mm.usdz> <results directory>' >&2
    exit 64
fi
merged="$(cd "$1" && pwd -P)"
experiment="$(cd "$(dirname "$0")" && pwd -P)"
build="$(mktemp -d "${TMPDIR:-/tmp}/bb-history-placement.XXXXXXXX")"
cp "$merged/Package.swift" "$build/"
cp -R "$merged/Sources" "$build/"
export CLANG_MODULE_CACHE_PATH="$build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$build/swift-cache"
swift build --disable-sandbox --package-path "$build" --scratch-path "$build/scratch" \
    --cache-path "$build/cache" --config-path "$build/config" --security-path "$build/security" -j 3
"$build/scratch/debug/BalloonBox" --offscreen-history-placement-integration "$2" "$3" "$4"
