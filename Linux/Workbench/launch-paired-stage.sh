#!/usr/bin/env bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ ${1:-} == --help ]]; then
  echo '用法：./launch-paired-stage.sh [场景或模型…]（没有摄影伴侣时，照常启动普通工作台）'
  exit
fi
photo="$root/BalloonBox-Linux-Photography-Source"
if [[ -x "$photo/build/render-hdr" ]]; then
    source "$photo/activate-for-stage.sh"
else
    printf '%s\n' '摄影伴侣尚未构建，继续启动普通工作台；摄影功能的安装见 START.zh-CN.md。' >&2
fi
exec "$root/BalloonBox-Linux-Stage-Source/launch-stage.sh" "$@"
