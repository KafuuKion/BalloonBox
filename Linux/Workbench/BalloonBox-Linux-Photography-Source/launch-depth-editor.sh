#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
exec "${PYTHON:-/usr/bin/python3}" "$root/Editor/photo_depth_window.py" --worker "$root/build/photo-depth" "$@"
