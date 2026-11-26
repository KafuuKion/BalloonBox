#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd -P)"
src="$here/../../../Sources/BalloonBox"
out="$3"
mkdir -p "$out"
python3 "$here/prepare.py" "$1" "$2" "$out"
CLANG_MODULE_CACHE_PATH="$out/cache" /usr/bin/xcrun swiftc -O "$here/main.swift" \
    "$src"/{ImportedFinitePadContact,ImportedRigidContact,DonutAirChamber,ImportedLocalMembrane,ImportedDoublePressMembrane}.swift -o "$out/probe"
"$out/probe" "$out/points.bin" "$out/faces.bin" "$here/pad-mesh.json" "$here/route.json" "$out/receipt.json" "$out/normals.bin"

PYTHONDONTWRITEBYTECODE=1 python3 "$here/audit_finite_hold.py" "$out"
