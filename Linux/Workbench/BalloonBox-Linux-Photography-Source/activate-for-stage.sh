#!/usr/bin/env bash
# Source this file in the shell that will launch the Linux workbench.
_bb_photo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
export BB_DEPTH_EDITOR="$_bb_photo_root/launch-depth-editor.sh"
export BB_DEPTH_WORKER="$_bb_photo_root/build/photo-depth"
export BB_CAPTURE_EXIF="$_bb_photo_root/build/write-heic"
export BB_SCENE_HEIC="$_bb_photo_root/build/write-heic"
export BB_DEPTH_HDR_EXPORT="$_bb_photo_root/launch-depth-png.sh"
export BB_DEPTH_HEIC_EXPORT="$_bb_photo_root/generate.sh"
export BB_REGISTERED_PHOTO_EXPORT="$_bb_photo_root/build/render-hdr"
export BB_REGISTERED_HEIC_EXPORT="$_bb_photo_root/generate.sh"
unset _bb_photo_root
