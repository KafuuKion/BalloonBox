#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
usage() {
  cat <<'HELP'
Usage: bash generate.sh ORIGINAL.HEIC EDIT.depth-edit.json OUTPUT.heic [OPTIONS]

  Use "-" instead of EDIT.depth-edit.json for the supported photo's original acquisition grid.
  A --registered-frame can still add object depth where the object is visible.
  --projection EXACT.png      Required only if the record references a projection.
  --registered-frame FRAME.png  Encode a full registered HDR stage frame as-is;
                                do not re-render the record or its old projection.
  --profile p3-444|main10|sdr-depth
                              sdr-depth uses sRGB and a --registered-sdr-bundle.
                              Default: p3-444, Display P3/PQ 10-bit 4:4:4.
                              main10: BT.2020/PQ 10-bit 4:2:0 candidate; requires FFmpeg zscale.
  --quality PERCENT|lossless  Remember color quality. p3-444 supports lossless.
                              main10 uses numeric quality and always subsamples color.
  --exif on|off               Remember whether source capture EXIF is included.
  --mode full|slice            Full frame by default; slice uses the D84 sample crop.
  --help                      Show these options without compiling or opening data.

Depth is kept losslessly in either profile. No output is published on failure
or if a destination already exists. Full frames require their verified
original HEIC and associated native disparity. The optional sample slice
uses the legacy D84 fixture only. It does not emit a rendition gain map
or claim Apple Photos / iPhone lock-screen compatibility.
HELP
}
if [[ $# == 1 && ("$1" == --help || "$1" == -h) ]]; then usage; exit 0; fi
if [[ $# -lt 3 ]]; then usage >&2; exit 64; fi
source="$1"; record="$2"; out="$3"; shift 3
mode=full
profile=p3-444
projection=()
registered=''
registered_sdr=''
capture=''
quality=''
while [[ $# -gt 0 ]]; do
  if [[ $# -lt 2 ]]; then echo "Option $1 requires a value." >&2; exit 64; fi
  case "$1" in
    --projection) projection=(--projection "$2");;
    --registered-frame) registered="$2";;
    --registered-sdr-bundle) registered_sdr="$2";;
    --exif) capture="$2"; [[ "$capture" == on || "$capture" == off ]] || exit 64;;
    --quality) quality="$2";;
    --profile) profile="$2"; [[ "$profile" == p3-444 || "$profile" == main10 || "$profile" == sdr-depth ]] || { echo "Unknown export profile: $profile" >&2; exit 64; };;
    --mode) mode="$2"; [[ "$mode" == full || "$mode" == slice ]] || exit 64;;
    *) echo "Unknown option: $1" >&2; exit 64;;
  esac
  shift 2
done
if [[ "$profile" == sdr-depth && ( -z "$registered_sdr" || -n "$registered" || "$mode" != full || "$quality" == lossless ) ||
      "$profile" != sdr-depth && -n "$registered_sdr" ]]; then
  echo "SDR depth export requires a full registered SDR bundle and numeric quality." >&2
  exit 64
fi
if [[ "$record" == - && "${#projection[@]}" != 0 ]]; then
  echo "An external legacy projection needs its own edit record." >&2
  exit 64
fi
if [[ -n "$registered" && ( "${#projection[@]}" != 0 || "$mode" != full ) ]]; then
  echo "A registered HDR frame is already composed and uses its whole source photo." >&2
  exit 64
fi
if [[ "$profile" == main10 && "$quality" == lossless ]]; then
  echo "Main10 subsamples color. Use p3-444 for lossless RGB or choose a numeric Main10 quality." >&2
  exit 64
fi
[[ "$out" == *.heic ]] || { echo "Output must end in .heic" >&2; exit 64; }
[[ ! -e "$out" && ! -L "$out" ]] || { echo "Output already exists." >&2; exit 1; }
if [[ ! -x "$root/build/write-heic" || ! -x "$root/build/render-hdr" || ! -r "$root/build/libheif-x265.so" ]]; then
  bash "$root/build.sh"
fi
umask 077
work="$(mktemp -d "$(dirname "$out")/.bb-heic-render.XXXXXXXX")"
trap 'rm -r -- "$work"' EXIT
py="${PYTHON:-/usr/bin/python3}"
if [[ -n "$capture" ]]; then "$root/build/render-hdr" capture-option "$capture"; fi
if [[ "$profile" == sdr-depth ]]; then
  stage="$work/full"; mkdir "$stage"
  dims="$("$py" "$root/Tools/source_frames.py" registered-sdr-aux "$source" "$registered_sdr" "$stage")"
  read -r w h dw dh <<< "$dims"
  for name in rgb8.raw depth.u8; do ln -s -- "$(realpath "$registered_sdr/$name")" "$stage/$name"; done
  if [[ "$("$root/build/render-hdr" capture-enabled)" == on ]]; then
    "$root/build/write-heic" capture "$source" "$stage/source-exif.tiff"
    "$root/build/render-hdr" capture-prepare "$stage/source-exif.tiff" "$stage/render-exif.tiff" "$w" "$h"
  fi
  "$root/build/write-heic" sdr-depth "$root/build/libheif-x265.so" "$stage" "$work/result.heic" "$w" "$h" "$dw" "$dh" "$quality"
  "$root/build/write-heic" read-sdr-depth - "$stage" "$work/result.heic" "$w" "$h" "$dw" "$dh" "$quality"
  ln -- "$work/result.heic" "$out"
  exit 0
fi
if [[ "$profile" == main10 ]]; then
  if [[ -n "$quality" ]]; then "$root/build/render-hdr" heic-numeric-option "$quality"; fi
  color_quality="$("$root/build/render-hdr" heic-numeric-quality)"
else
  if [[ -n "$quality" ]]; then "$root/build/render-hdr" heic-quality-option "$quality"; fi
  color_quality="$("$root/build/render-hdr" heic-quality)"
fi
proof=()
if [[ "$mode" == full ]]; then
  "$root/build/render-hdr" registered-photo-proof "$source" "$(sha256sum -- "$source" | cut -d ' ' -f 1)" "$record" > "$work/source-proof.json"
  proof=("$work/source-proof.json")
fi
frame="$registered"
if [[ -z "$frame" ]]; then
  frame="$work/frame.png"
  # Bind the private encoder input to the actual original. Ordinary user
  # PNG exports do not inherit this handoff flag or a new identity chunk.
  BB_EXPORT_ENCODER_HANDOFF="$mode" "$py" "$root/Tools/export_depth_png.py" "$root/build/render-hdr" "$source" "$record" "$frame" "${projection[@]}"
fi
"$py" "$root/Tools/source_frames.py" "$source" "$frame" "$work" "$mode" "$profile" "$record" "${proof[@]}"
stage="$work/$mode"
read -r w h dw dh < "$stage/dims"
if [[ "$("$root/build/render-hdr" capture-enabled)" == on ]]; then
  "$root/build/write-heic" capture "$source" "$stage/source-exif.tiff"
  "$root/build/render-hdr" capture-prepare "$stage/source-exif.tiff" "$stage/render-exif.tiff" "$w" "$h"
fi
"$root/build/write-heic" write "$root/build/libheif-x265.so" "$stage" "$work/result.heic" "$w" "$h" "$dw" "$dh" "$color_quality" "$profile"
"$root/build/write-heic" read - "$stage" "$work/result.heic" "$w" "$h" "$dw" "$dh" "$color_quality" "$profile"
if [[ "$profile" == main10 ]]; then "$py" "$root/Tools/source_frames.py" confirm-main10 "$work/result.heic"; fi
ln -- "$work/result.heic" "$out"
