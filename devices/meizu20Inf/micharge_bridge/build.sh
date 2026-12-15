#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../../../../.." && pwd)"

NDK_BIN="/mnt/spx-workspace/toolchains/sq2-graphics/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64/bin"
CXX="$NDK_BIN/aarch64-linux-android33-clang++"
STRIP="$NDK_BIN/llvm-strip"
READELF="$NDK_BIN/llvm-readelf"

DONOR_FS="${DONOR_FS:-$WS/work/haotian_os4/fs}"
BINDER_NDK_SO="$DONOR_FS/system/system/lib64/libbinder_ndk.so"
OUT="$HERE/vendor.xiaomi.hardware.micharge-service"

"$CXX" -std=c++17 -O2 -Wall -Wextra -fno-exceptions -fno-rtti -nostdlib++ -fPIE -pie \
  "$HERE/vendor_meizu_micharge_bridge.cpp" \
  "$BINDER_NDK_SO" \
  -Wl,--no-as-needed -llog \
  -Wl,--allow-shlib-undefined \
  -o "$OUT"

"$STRIP" --strip-unneeded "$OUT"
chmod 0755 "$OUT"

echo "Built: $OUT ($(stat -c%s "$OUT") bytes)"
"$READELF" -d "$OUT" | grep NEEDED
