#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
exec "${PYTHON:-/usr/bin/python3}" "$root/Tools/export_depth_png.py" "$root/build/render-hdr" "$@"
