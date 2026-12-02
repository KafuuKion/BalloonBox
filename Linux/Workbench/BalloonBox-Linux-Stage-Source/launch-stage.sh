#!/usr/bin/env bash
set -euo pipefail

if [[ ${1:-} == --help ]]; then
    printf '%s\n' '用法：./launch-stage.sh [一份或多份 .bbstage / .bbstagegz，或一个以上 GLB / VRM / 静态 USDZ]' \
        '可设置 BB_QT_PYTHON、BB_VTK_PYTHON 和 BB_BUILD_DIR。详见 START-HERE.zh-CN.md。'
    exit 0
fi

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
package="$root/Tools/LinuxProjectInspector"
swift_bin="${BB_SWIFT:-swift}"
qt_python="${BB_QT_PYTHON:-/usr/bin/python3}"
render_python="${BB_VTK_PYTHON:-$qt_python}"

if ! command -v "$swift_bin" >/dev/null; then
    printf '%s\n' '请先把 Swift 6.2 或更新版本加入 PATH。' >&2
    exit 1
fi
if ! "$qt_python" -c 'from PyQt5.QtWidgets import QApplication' >/dev/null 2>&1; then
    printf '%s\n' 'Qt Python 未提供 PyQt5。请安装系统 Qt 绑定，或设置 BB_QT_PYTHON。' >&2
    exit 1
fi
if ! "$qt_python" -c 'import numpy' >/dev/null 2>&1; then
    printf '%s\n' 'Qt Python 未提供 NumPy，工作台界面启动需要它。请为该 Python 安装 NumPy（Debian/Ubuntu：python3-numpy），或设置 BB_QT_PYTHON。' >&2
    exit 1
fi
if ! "$render_python" -c 'import numpy; from vtkmodules.vtkRenderingOpenGL2 import vtkEGLRenderWindow; from vtkmodules.vtkIOCore import vtkFileResourceStream' >/dev/null 2>&1; then
    printf '%s\n' '渲染 Python 未提供 NumPy 或带 EGL 的 VTK。请设置 BB_VTK_PYTHON。' >&2
    exit 1
fi

if [[ -z ${BB_BUILD_DIR:-} ]]; then
    key="$(printf '%s' "$root" | sha256sum | cut -c1-16)"
    BB_BUILD_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/balloonbox-linux-stage/$key"
fi
build=(--package-path "$package" --scratch-path "$BB_BUILD_DIR" -c release)
"$swift_bin" build "${build[@]}"
bin="$("$swift_bin" build "${build[@]}" --show-bin-path)"
export PYTHONDONTWRITEBYTECODE=1
exec "$qt_python" -B "$package/desktop/static_stage.py" \
    --render-python "$render_python" --codec "$bin/balloonbox-stage" -- "$@"
