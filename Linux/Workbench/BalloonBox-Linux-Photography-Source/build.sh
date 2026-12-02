#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
: "${LIBHEIF_SOURCE_ROOT:?Set path to tagged upstream libheif v1.23.2 source}"
: "${X265_INCLUDE:?Set path to the x265 4.1 development include directory}"
up="$(realpath "$LIBHEIF_SOURCE_ROOT")"
headers="$(realpath "$X265_INCLUDE")"
heif="$(realpath "${HEIF_LIB:-/usr/lib/x86_64-linux-gnu/libheif.so.1}")"
x265="$(realpath "${X265_LIB:-/usr/lib/x86_64-linux-gnu/libx265.so.215}")"
test -f "$heif" && test -f "$x265"
test -f "$headers/x265.h"
if [[ -e "$up/.git" ]]; then test "$(git -C "$up" rev-parse HEAD)" = ac1cb05c39008f01525c991ff8b88f84ddf70fd2; fi
mkdir -p build
stage="$(mktemp -d "$PWD/build/.compile.XXXXXXXX")"
trap 'rm -r -- "$stage"' EXIT
mkdir -p "$stage/headers/libheif" "$stage/link"
ln -s "$heif" "$stage/link/libheif.so"
sed -e 's/@PROJECT_VERSION_MAJOR@/1/g' -e 's/@PROJECT_VERSION_MINOR@/23/g' -e 's/@PROJECT_VERSION_PATCH@/2/g' \
  -e 's#@PLUGIN_DIRECTORY@#/unused#' "$up/libheif/api/libheif/heif_version.h.in" > "$stage/headers/libheif/heif_version.h"
# Upstream x265 uses range-extension constraints by default for 10bit stills.
# Apply the actual Main10 profile to 420 only; the one data item is still one IDR.
vendor="$up/libheif/plugins/encoder_x265.cc"
grep -Fq 'else if (bit_depth == 10) api->param_apply_profile(param, "main10-intra");' "$vendor"
grep -Fq 'param->totalFrames = image_sequence ? 0 : 1;' "$vendor"
sed -e 's/else if (bit_depth == 10) api->param_apply_profile(param, "main10-intra");/else if (bit_depth == 10) api->param_apply_profile(param, chroma == heif_chroma_420 ? "main10" : "main10-intra");/' \
    -e 's/param->totalFrames = image_sequence ? 0 : 1;/param->totalFrames = (image_sequence || (bit_depth == 10 \&\& chroma == heif_chroma_420)) ? 0 : 1;/' \
    "$vendor" > "$stage/encoder_x265_main10.cc"
"${CXX:-g++}" -std=c++17 -O2 -fPIC -DPLUGIN_X265=1 -I"$up/libheif" -I"$up/libheif/api" -I"$stage/headers" -I"$headers" -I"$up/libheif/plugins" \
  -shared "$stage/encoder_x265_main10.cc" "$up/libheif/api/libheif/heif_plugin.cc" "$heif" "$x265" \
  -Wl,-rpath,"$(dirname "$heif")" -Wl,-rpath,"$(dirname "$x265")" -o "$stage/libheif-x265.so"
"${CC:-cc}" -std=c11 -O2 -I"$up/libheif/api" -I"$stage/headers" Sources/C/heic_pq_depth.c "$heif" \
  -Wl,-rpath,"$(dirname "$heif")" -o "$stage/write-heic"
"${CC:-cc}" -I Sources/Crypto/include -c Sources/Crypto/BBLinuxCrypto.c -o "$stage/crypto.o"
"${SWIFTC:-swiftc}" -O -I Modules/BBLinuxCrypto -I Modules/LinuxHEIF -I Modules/zlib \
  -Xcc -I"$PWD/Sources/Crypto/include" -Xcc -I"$up/libheif/api" -Xcc -I"$stage/headers" \
  -module-cache-path "$stage/modules" -L "$stage/link" -Xlinker -rpath -Xlinker "$(dirname "$heif")" \
  -lcrypto "$stage/crypto.o" Sources/Swift/*.swift -o "$stage/render-hdr"
"${SWIFTC:-swiftc}" -O -I Modules/BBLinuxCrypto -I Modules/LinuxHEIF \
  -Xcc -I"$PWD/Sources/Crypto/include" -Xcc -I"$up/libheif/api" -Xcc -I"$stage/headers" \
  -module-cache-path "$stage/modules" -L "$stage/link" -Xlinker -rpath -Xlinker "$(dirname "$heif")" \
  -lcrypto "$stage/crypto.o" Sources/Swift/{LinuxHEICAuxiliary,LinuxRelativeDisparityGrid,DepthBrushRecord,PhotoImportLens}.swift \
  Editor/*.swift -o "$stage/photo-depth"
mv -- "$stage/libheif-x265.so" "$stage/write-heic" "$stage/render-hdr" "$stage/photo-depth" build/
