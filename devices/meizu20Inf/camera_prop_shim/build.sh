#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLANG="${CLANG:-/mnt/spx-workspace/toolchains/sq2-graphics/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android33-clang}"
STRIP="${STRIP:-/mnt/spx-workspace/toolchains/sq2-graphics/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip}"

"$CLANG" -shared -fPIC -O2 -Wall -Wextra \
  -Wl,-soname,libmeizu_cam_prop.so \
  -Wl,-z,global \
  -Wl,-z,max-page-size=16384 \
  -Wl,--version-script="$HERE/libmeizu_cam_prop.map" \
  "$HERE/libmeizu_cam_prop.c" \
  -ldl \
  -o "$HERE/libmeizu_cam_prop.so"

"$STRIP" --strip-unneeded "$HERE/libmeizu_cam_prop.so"
echo "Built $HERE/libmeizu_cam_prop.so ($(stat -c%s "$HERE/libmeizu_cam_prop.so") bytes)"
