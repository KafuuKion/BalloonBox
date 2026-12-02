#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
stage="$root/BalloonBox-Linux-Stage-Source"
package="$stage/Tools/LinuxProjectInspector"
swift_bin="${BB_SWIFT:-swift}"
qt_python="${BB_QT_PYTHON:-/usr/bin/python3}"

if ! command -v "$swift_bin" >/dev/null; then
    printf '%s\n' '请先把 Swift 6.2 或更新版本加入 PATH。' >&2
    exit 1
fi

# Share the stage's compiled Swift reader, but do not require VTK, a scene
# renderer, or a photography companion to view the saved snapshot.
if [[ -z ${BB_BUILD_DIR:-} ]]; then
    key="$(printf '%s' "$stage" | sha256sum | cut -c1-16)"
    BB_BUILD_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/balloonbox-linux-stage/$key"
fi
build=(--package-path "$package" --scratch-path "$BB_BUILD_DIR" -c release)
"$swift_bin" build "${build[@]}" --product balloonbox-project
bin="$("$swift_bin" build "${build[@]}" --show-bin-path)"
exec "$qt_python" -B "$package/desktop/balloonbox_preview.py" --inspector "$bin/balloonbox-project" -- "$@"
