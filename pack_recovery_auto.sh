#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../.." && pwd)"

# One ZIP; the installer, not the filename, chooses Single vs Dual.
cd "$HERE"
if (( $# == 0 )); then
  D=$(mktemp -d "$HERE/out_recovery_$(date +%Y%m%d).XXXXXXXX")
  echo "Build: $D"
  mkdir "$D/evidence"
  bash recovery_auto/build_images.sh "$D" > "$D/evidence/images.log" 2>&1
elif (( $# == 2 )) && [ "$1" = --images ]; then
  D=$(realpath -e "$2")
  [[ $D == "$HERE"/out_recovery_* ]] || exit 2
else
  echo "Usage: $0 [--images /absolute/path/to/out_recovery_*]" >&2; exit 2
fi
export D
OUT="$D/images"
OUT_PARTS="$OUT/partitions"
KDIST="$D/kdist"
DEV_DIR="$HERE/devices/meizu20Inf"
LPMAKE="$WS/work/ref/build_local_hyperos/tools/binary/lpmake"
source recovery_auto/env.sh
while IFS='=' read -r _k _v; do
  [[ -z "$_k" || "$_k" =~ ^[[:space:]]*# ]] && continue
  case "$_k" in
    super_size|super_group_name|super_group_size) printf -v "$_k" '%s' "$_v" ;;
  esac
done < "$DEV_DIR/device.conf"

# Verify all required input images exist
REQUIRED=(
  "$KDIST/boot.img"
  "$KDIST/dtbo.img"
  "$KDIST/vendor_boot.img"
  "$KDIST/vendor_dlkm.img"
  "$KDIST/system_dlkm.img"
  "$OUT/init_boot.img"
  "$OUT/vbmeta.img"
  "$OUT/vbmeta_system.img"
  "$OUT_PARTS/system.img"
  "$OUT_PARTS/system_ext.img"
  "$OUT_PARTS/product.img"
  "$OUT_PARTS/vendor.img"
  "$OUT_PARTS/odm.img"
)
for f in "${REQUIRED[@]}"; do
  [ -f "$f" ] || { echo "ERROR: missing required image: $f" >&2; exit 1; }
done

# Do not relabel old --images input as pudding.
guard=$(mktemp -d "$D/check-version.XXXXXXXX")
"$WS/work/ref/hyperos_oneplus/bin/Linux/x86_64/extract.erofs" -s -T1 \
  -i "$OUT_PARTS/product.img" -o "$guard" -X etc/build.prop >/dev/null
grep -Fxq "ro.mi.os.version.incremental=$AUTO_INCREMENTAL" "$guard/product/etc/build.prop" || {
  echo "Expected pudding $AUTO_INCREMENTAL product.img" >&2; exit 1;
}
mkdir "$D/chunks"
echo "=== [1/5] Building raw super_raw.img (lpmake -F) for streaming ==="
SYS_IMG="$OUT_PARTS/system.img"
SYSEXT_IMG="$OUT_PARTS/system_ext.img"
PROD_IMG="$OUT_PARTS/product.img"
VEND_IMG="$OUT_PARTS/vendor.img"
ODM_IMG="$OUT_PARTS/odm.img"
VDLKM_IMG="$KDIST/vendor_dlkm.img"
SDLKM_IMG="$KDIST/system_dlkm.img"

SYS_SZ=$(stat -c%s "$SYS_IMG")
SYSEXT_SZ=$(stat -c%s "$SYSEXT_IMG")
PROD_SZ=$(stat -c%s "$PROD_IMG")
VEND_SZ=$(stat -c%s "$VEND_IMG")
ODM_SZ=$(stat -c%s "$ODM_IMG")
VDLKM_SZ=$(stat -c%s "$VDLKM_IMG")
SDLKM_SZ=$(stat -c%s "$SDLKM_IMG")

TOTAL_SZ=$((SYS_SZ + SYSEXT_SZ + PROD_SZ + VEND_SZ + ODM_SZ + VDLKM_SZ + SDLKM_SZ))
echo "Dynamic partitions total: $TOTAL_SZ / $super_group_size bytes"
[ "$TOTAL_SZ" -lt "$super_group_size" ]

RAW_SUPER="$D/chunks/super.raw"
"$LPMAKE" \
  --device "super:$super_size" \
  --virtual-ab \
  --metadata-size 65536 \
  --super-name super \
  --block-size 4096 \
  --metadata-slots 3 \
  --group "${super_group_name}_a:$super_group_size" \
  --group "${super_group_name}_b:$super_group_size" \
  --partition "system_a:readonly:${SYS_SZ}:${super_group_name}_a" --image "system_a=$SYS_IMG" \
  --partition "system_ext_a:readonly:${SYSEXT_SZ}:${super_group_name}_a" --image "system_ext_a=$SYSEXT_IMG" \
  --partition "product_a:readonly:${PROD_SZ}:${super_group_name}_a" --image "product_a=$PROD_IMG" \
  --partition "vendor_a:readonly:${VEND_SZ}:${super_group_name}_a" --image "vendor_a=$VEND_IMG" \
  --partition "odm_a:readonly:${ODM_SZ}:${super_group_name}_a" --image "odm_a=$ODM_IMG" \
  --partition "vendor_dlkm_a:readonly:${VDLKM_SZ}:${super_group_name}_a" --image "vendor_dlkm_a=$VDLKM_IMG" \
  --partition "system_dlkm_a:readonly:${SDLKM_SZ}:${super_group_name}_a" --image "system_dlkm_a=$SDLKM_IMG" \
  --partition "system_b:readonly:0:${super_group_name}_b" \
  --partition "system_ext_b:readonly:0:${super_group_name}_b" \
  --partition "product_b:readonly:0:${super_group_name}_b" \
  --partition "vendor_b:readonly:0:${super_group_name}_b" \
  --partition "odm_b:readonly:0:${super_group_name}_b" \
  --partition "vendor_dlkm_b:readonly:0:${super_group_name}_b" \
  --partition "system_dlkm_b:readonly:0:${super_group_name}_b" \
  -F --output "$RAW_SUPER"

RAW_SZ=$(stat -c%s "$RAW_SUPER")
echo "super_raw.img: $RAW_SZ bytes (expected $super_size)"
[ "$RAW_SZ" -eq "$super_size" ]
echo "=== [2/5] Hash and compress independent 32 MiB frames ==="
python3 recovery_auto/bundle.py prepare
echo "=== [3/5] Build pinned ARM64 update-binary ==="
(cd recovery_auto && cargo ndk -t arm64-v8a --platform 30 build --locked --offline --release)
echo "=== [4/5] Write one ZIP64 and check all CRCs ==="
python3 recovery_auto/bundle.py package
echo "=== [5/5] Verify both paths on sparse fixtures ==="
(cd recovery_auto && cargo test --locked --release --offline -- --nocapture --test-threads=1)
python3 recovery_auto/inspect.py
bash recovery_auto/recovery.sh "$D"
export REAL_PACKAGE="$(cat "$D/zip.path")" CARGO_TARGET_DIR="$D/sky-target" CARGO_BUILD_JOBS=16
(
  cd "$D/skyward"
  python3 "$HERE/recovery_auto/test_skyward.py"
  cargo test --locked --offline -p skyward-install -p skyward-ui --lib -- \
    m2392_auto_real_zip64 script_zips_compressed a_zip_runs_ a_script_turned_down the_install_page_offers_to_check_a_zip
)
cp recovery_auto/README.md "$D/release/README.md"
(cd "$D/release" && sha256sum -c *.sha256)
echo "Done: $D/release"
