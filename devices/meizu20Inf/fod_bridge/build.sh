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
HIDLBASE_SO="$DONOR_FS/system/system/lib64/libhidlbase.so"
XJSD_FP_SO="$WS/work/flyme12.5.1/fs/vendor/lib64/vendor.xjsd.hardware.fingerprint@2.1.so"
OUT="$HERE/vendor.meizu.fod_bridge"

"$CXX" -std=c++17 -O2 -Wall -Wextra -fno-exceptions -fno-rtti -nostdlib++ -fPIE -pie \
  "$HERE/vendor_meizu_fod_bridge.cpp" \
  "$BINDER_NDK_SO" \
  "$XJSD_FP_SO" \
  "$HIDLBASE_SO" \
  -Wl,--no-as-needed -llog -ldl -lm \
  -Wl,--allow-shlib-undefined \
  -o "$OUT"

"$STRIP" --strip-unneeded "$OUT"
chmod 0755 "$OUT"

echo "Built: $OUT ($(stat -c%s "$OUT") bytes)"
"$READELF" -d "$OUT" | grep NEEDED
