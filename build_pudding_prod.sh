#!/usr/bin/env bash
# Build the protected pudding profile in a fresh tree. Never flash a device.
set -euo pipefail
mode=${1:---check}
if (( $# > 1 )) || [[ $mode != --check && $mode != --recovery && $mode != --fastboot && $mode != --both ]]; then
  echo 'Usage: [KDIST=/path/to/root-prod/dist] ./build_pudding_prod.sh [--check|--recovery|--fastboot|--both]' >&2
  exit 2
fi

base=$(cd "$(dirname "$0")" && pwd -P)
work=$(cd "$base/.." && pwd -P)
ENABLE_BTF="${ENABLE_BTF:-1}"
default_dist="$work/build_k618_root_pudding_prod/dist"
if [[ $ENABLE_BTF == 0 && ! -d $default_dist ]]; then
  default_dist="$work/build_k618_root_20261214/dist"
fi
KDIST=$(realpath -e "${KDIST:-$default_dist}")
export KDIST
required_flags=(VARIANT=root MILLET=1 SERIAL_CONSOLE=0)
if [[ $ENABLE_BTF == 1 ]]; then
  required_flags+=(BTF=1 SCHED_EXT=1)
fi
for flag in "${required_flags[@]}"; do
  grep -Fxq "$flag" "$KDIST/variant.txt" || { echo "Expected $flag in $KDIST/variant.txt (pass ENABLE_BTF=0 for legacy non-BTF KDIST)" >&2; exit 1; }
done
for image in boot dtbo vendor_boot vendor_dlkm system_dlkm; do
  test -s "$KDIST/$image.img" || { echo "Missing $KDIST/$image.img" >&2; exit 1; }
done

export DONOR_FS="${DONOR_FS:-$work/pudding_os4/fs}" DONOR_IMG="${DONOR_IMG:-$work/pudding_os4/images}"
version=4.0.8.0
test -s "$DONOR_IMG/init_boot.img"
grep -Fqx "ro.mi.os.version.incremental=OS$version.XPCCNXM" \
  "$DONOR_FS/mi_ext/etc/build.prop" || {
  echo 'Expected pudding OS4.0.8.0.XPCCNXM donor' >&2
  exit 1
}
grep -Fxq "ro.product.build.version.incremental=OS$version.XPCCNXM" "$DONOR_FS/product/etc/build.prop" || {
  echo 'Expected matching pudding product build' >&2
  exit 1
}

port=$(mktemp -d "$work/build_k618_pudding_prod.XXXXXX")
echo "Port copy: $port"
cp -a "$base"/{devices,fixes,lib,port_m2392.sh,pack_orangefox_zip.sh,pack_fastboot_zip.sh,FLASHING_README.md} "$port/"
ln -s "$base/stock_erofs" "$port/stock_erofs"
cd "$port"
export OUT="$port/out" WORK_BUILD="$port/work_build" STAGE="$port/recovery_stage"
export ENABLE_EARLY_ADB=0 ENABLE_MILLET=1 INCLUDE_SU_MANAGER=1
export INCLUDE_KSU_MODULES=0 INCLUDE_AMBIENT_STREAMING=1 ENABLE_BUILTIN_PIF=1

dev=devices/meizu20Inf
test -f "$dev/pif_hooks/patch_framework_pif.py"
test -x lib/patch_pal_st_lab.py
test -s "$dev/soundtrigger/XiaoAiTongXueMi.udm"
# The port now owns both fixes. Never re-apply the historical staging patches.
test -s "$dev/game_dock/patch_game_rotation.py"
test "$(grep -Ec '^ +python3 -B .*game_dock/patch_game_rotation.py' port_m2392.sh)" = 1
test "$(grep -Fc 'ln -s /product/etc/cust_features' port_m2392.sh)" = 1
bash -n port_m2392.sh
bash -n pack_orangefox_zip.sh
bash -n pack_fastboot_zip.sh
bash "$dev/display_overlay/build.sh"
rro="$dev/display_overlay/Meizu20InfDisplayMiuiOverlay.apk"
if [[ $mode == --check ]]; then
  echo 'Staged pudding sources and rebuilt the display overlays; no ROM was built.'
  exit 0
fi

idle_aod_flag=()
if [[ ${M2392_IDLE_AOD:-0} == 1 ]]; then
  idle_aod_flag=(--idle-aod)
fi
bash ./port_m2392.sh --donor pudding --profile prod --millet --no-ksu-modules --with-ambient-streaming "${idle_aod_flag[@]}"
for suffix in '' _pvt; do
  src="display_id_4630946425541686403$suffix.xml"
  cmp "$dev/displayconfig/$src" "$WORK_BUILD/product/etc/displayconfig/$src"
  cmp "$dev/displayconfig/$src" "$WORK_BUILD/vendor/etc/displayconfig/display_port_131$suffix.xml"
done
cmp "$rro" "$WORK_BUILD/product/overlay/MiuiDefaultConfigOverlay.apk"
test "$(readlink "$WORK_BUILD/system/mi_ext/product/etc/cust_features")" = /product/etc/cust_features
test -s "$WORK_BUILD/product/etc/cust_features/cust_sim_features.xml"
test -s "$WORK_BUILD/product/etc/cust_features/device_features.xml"
cmp "$dev/soundtrigger/XiaoAiTongXueMi.udm" "$WORK_BUILD/odm/etc/XiaoAiTongXueMi.udm"
grep -Fq '61696d69-30f2-11e6-b0ac-40a8f03d3f1b' "$WORK_BUILD/vendor/etc/audio/sku_kalama/resourcemanager_kalama_qrd.xml"
grep -Fq 'enable_debug_dumps="false"' "$WORK_BUILD/vendor/etc/audio/sku_kalama/resourcemanager_kalama_qrd.xml"

day=$(date +%Y%m%d)
prefix="HyperOS4-m2392-k618-OS$version-root-prod-$day"
export BUILD_LABEL="HyperOS 4 OS$version.XPCCNXM | pudding | m2392 k618 root-prod $day"
package() {
  local name=$1 script=$2 stage=$3
  ZIP_NAME="$name" STAGE="$stage" bash "$script"
  (
    cd "$OUT"
    sha256sum -c "$name.sha256"
    sha256sum "$name" > "$name.sha256"
    sha256sum -c "$name.sha256"
  )
  echo "Verified: $OUT/$name"
}
if [[ $mode == --recovery || $mode == --both ]]; then
  package "$prefix-Recovery.zip" ./pack_orangefox_zip.sh "$port/recovery_stage"
fi
if [[ $mode == --fastboot || $mode == --both ]]; then
  # The Windows packer expands BUILD_LABEL in unquoted title/echo lines.
  export BUILD_LABEL="HyperOS 4 OS$version.XPCCNXM - pudding - m2392 k618 root-prod $day"
  suffix=Fastboot
  if [[ ${INCLUDE_RECOVERY:-1} == 1 ]]; then suffix=Fastboot-SkywardRec; fi
  if [[ -z ${README_SRC:-} ]]; then
    sed "s/OS4\.0\.4\.0\.XOBCNXM/OS$version.XPCCNXM/g" FLASHING_README.md > pudding-flashing.md
    export README_SRC="$port/pudding-flashing.md"
  fi
  package "$prefix-$suffix.zip" ./pack_fastboot_zip.sh "$port/fastboot_stage"
fi
