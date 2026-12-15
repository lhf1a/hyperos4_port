#!/usr/bin/env bash
# Isolate pudding-specific path and display changes from the classic port.
set -euo pipefail
mode=${1:---check}
if (( $# > 1 )) || [[ $mode != --check && $mode != --recovery ]]; then
  echo 'Usage: [KDIST=/path/to/root-prod/dist] ./build_pudding_prod.sh [--check|--recovery]' >&2
  exit 2
fi

base=$(cd "$(dirname "$0")" && pwd -P)
work=$(cd "$base/.." && pwd -P)
KDIST=$(realpath -e "${KDIST:-$work/build_k618_root_20261214/dist}")
export KDIST
for flag in VARIANT=root MILLET=1 SERIAL_CONSOLE=0; do
  grep -Fxq "$flag" "$KDIST/variant.txt" || { echo "Expected $flag in $KDIST/variant.txt" >&2; exit 1; }
done
for image in boot dtbo vendor_boot vendor_dlkm system_dlkm; do
  test -s "$KDIST/$image.img" || { echo "Missing $KDIST/$image.img" >&2; exit 1; }
done

export DONOR_FS="$work/pudding_os4/fs" DONOR_IMG="$work/pudding_os4/images"
version=4.0.8.0
test -s "$DONOR_IMG/init_boot.img"
grep -Fqx "ro.mi.os.version.incremental=OS$version.XPCCNXM" \
  "$DONOR_FS/mi_ext/etc/build.prop" "$DONOR_FS/product/etc/build.prop" || {
  echo 'Expected pudding OS4.0.8.0.XPCCNXM donor' >&2
  exit 1
}

port=$(mktemp -d "$work/build_k618_pudding_prod.XXXXXX")
echo "Port copy: $port"
cp -a "$base"/{devices,fixes,lib,port_m2392.sh,pack_orangefox_zip.sh} "$port/"
ln -s "$base/stock_erofs" "$port/stock_erofs"
cd "$port"
export OUT="$port/out" WORK_BUILD="$port/work_build" STAGE="$port/recovery_stage"
export ENABLE_EARLY_ADB=0 ENABLE_MILLET=1 INCLUDE_SU_MANAGER=1
export INCLUDE_KSU_MODULES=0 INCLUDE_AMBIENT_STREAMING=1 ENABLE_BUILTIN_PIF=1

dev=devices/meizu20Inf
test -f "$dev/pif_hooks/patch_framework_pif.py"
patch --batch --fuzz=0 -p1 < "$dev/cust_features/m2392-cust-path.patch"
python3 -B "$dev/game_dock/stage_game_dock.py" "$port/port_m2392.sh"
bash -n port_m2392.sh
bash -n pack_orangefox_zip.sh
bash "$dev/display_overlay/build.sh"
rro="$dev/display_overlay/Meizu20InfDisplayMiuiOverlay.apk"
if [[ $mode == --check ]]; then
  echo 'Staged pudding sources and rebuilt the display overlays; no ROM was built.'
  exit 0
fi

bash ./port_m2392.sh --donor pudding --profile prod --millet --no-ksu-modules --with-ambient-streaming
for suffix in '' _pvt; do
  src="display_id_4630946425541686403$suffix.xml"
  cmp "$dev/displayconfig/$src" "$WORK_BUILD/product/etc/displayconfig/$src"
  cmp "$dev/displayconfig/$src" "$WORK_BUILD/vendor/etc/displayconfig/display_port_131$suffix.xml"
done
cmp "$rro" "$WORK_BUILD/product/overlay/MiuiDefaultConfigOverlay.apk"
test "$(readlink "$WORK_BUILD/system/mi_ext/product/etc/cust_features")" = /product/etc/cust_features
test -s "$WORK_BUILD/product/etc/cust_features/cust_sim_features.xml"
test -s "$WORK_BUILD/product/etc/cust_features/device_features.xml"

day=$(date +%Y%m%d)
export ZIP_NAME="HyperOS4-m2392-k618-OS$version-root-prod-$day-Recovery.zip"
export BUILD_LABEL="HyperOS 4 OS$version.XPCCNXM | pudding | m2392 k618 root-prod $day"
bash ./pack_orangefox_zip.sh
cd "$OUT"
sha256sum -c "$ZIP_NAME.sha256"
sha256sum "$ZIP_NAME" > "$ZIP_NAME.sha256"
sha256sum -c "$ZIP_NAME.sha256"
echo "Recovery ZIP: $OUT/$ZIP_NAME"
