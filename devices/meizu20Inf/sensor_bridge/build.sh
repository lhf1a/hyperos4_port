#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../../../../.." && pwd)"

NDK_BIN="/mnt/spx-workspace/toolchains/sq2-graphics/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64/bin"
CXX="$NDK_BIN/aarch64-linux-android33-clang++"
STRIP="$NDK_BIN/llvm-strip"
READELF="$NDK_BIN/llvm-readelf"

DONOR_FS="${DONOR_FS:-$WS/work/haotian_os4/fs}"
WAKELOCK_SO="$WS/work/flyme12.5.1/fs/vendor/lib64/android.hardware.sensors@2.0-ScopedWakelock.so"
HIDLBASE_SO="$DONOR_FS/system/system/lib64/libhidlbase.so"
UTILS_SO="$DONOR_FS/system/system/lib64/libutils.so"
OUT="$HERE/sensors.m2392_xiaomi.so"

# Compile WITHOUT -fsanitize=cfi (matching stock sensors.dynamic_sensor_hal.so)
# so cross-DSO CFI checks from multihal and sensors.ssc.so treat this DSO as
# kUncheckedShadow via Bionic __cfi_slowpath.
"$CXX" -std=c++17 -O2 -Wall -Wextra -fno-exceptions -fno-rtti -nostdlib++ \
  -fPIC -shared -Wl,-soname,sensors.m2392_xiaomi.so \
  "$HERE/sensors_m2392_xiaomi.cpp" \
  "$WAKELOCK_SO" \
  "$HIDLBASE_SO" \
  "$UTILS_SO" \
  -Wl,--no-as-needed -llog -ldl -lm \
  -Wl,--allow-shlib-undefined \
  -o "$OUT"

"$STRIP" --strip-unneeded "$OUT"
chmod 0644 "$OUT"

echo "Built: $OUT ($(stat -c%s "$OUT") bytes)"
"$READELF" -d "$OUT" | grep -E "NEEDED|SONAME"
"$READELF" -sW "$OUT" | grep -E "sensorsHalGetSubHal_2_1|__cfi_check" || true
