#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../.." && pwd)"

HAOTIAN_FS="$WS/work/haotian_os4/fs"
HAOTIAN_IMG="$WS/work/haotian_os4/images"
FLYME_FS="$WS/work/flyme12.5.1/fs"
STOCK_EROFS="$HERE/stock_erofs"
KDIST="$WS/work/build_k618/dist"

WORK_BUILD="$HERE/work_build"
OUT="$HERE/out"
OUT_PARTS="$OUT/partitions"

DEV_DIR="$HERE/devices/meizu20Inf"
FIXES="$HERE/fixes"
EROFS_CFG="$HERE/lib/erofs_config.py"

MKFS_EROFS="$WS/work/ref/hyperos_oneplus/bin/Linux/x86_64/mkfs.erofs"
LPMAKE="$WS/work/ref/build_local_hyperos/tools/binary/lpmake"
MKBOOTIMG="$WS/work/tools/bin/mkbootimg.py"
UNPACK_BOOTIMG="$WS/work/tools/bin/unpack_bootimg.py"

while IFS='=' read -r _k _v; do
  [[ -z "$_k" || "$_k" =~ ^[[:space:]]*# ]] && continue
  case "$_k" in
    super_size|super_group_name|super_group_size) printf -v "$_k" '%s' "$_v" ;;
  esac
done < "$DEV_DIR/device.conf"
TS="${PORT_TIMESTAMP:-$(date +%s)}"
OS_VERSION="17.0.0"
OS_PATCH_LEVEL="2026-10"

echo "=== [1/8] Staging fresh working tree under work_build ==="
if [ -d "$WORK_BUILD" ]; then
  chmod -R u+w "$WORK_BUILD" || true
  rm -rf "$WORK_BUILD"
fi
rm -rf "$OUT"
mkdir -p "$WORK_BUILD/config" "$OUT_PARTS"

for part in system system_ext product; do
  echo "  copying haotian $part ..."
  cp -a "$HAOTIAN_FS/$part" "$WORK_BUILD/$part"
  cp -f "$HAOTIAN_FS/config/${part}_fs_config" "$WORK_BUILD/config/"
  cp -f "$HAOTIAN_FS/config/${part}_file_contexts" "$WORK_BUILD/config/"
done
chmod -R u+w "$WORK_BUILD/system" || true

for part in vendor odm; do
  echo "  copying Flyme stock $part ..."
  cp -a "$STOCK_EROFS/$part" "$WORK_BUILD/$part"
  cp -f "$STOCK_EROFS/config/${part}_fs_config" "$WORK_BUILD/config/"
  cp -f "$STOCK_EROFS/config/${part}_file_contexts" "$WORK_BUILD/config/"
done

SYS="$WORK_BUILD/system/system"
SYSEXT="$WORK_BUILD/system_ext"
PRODUCT="$WORK_BUILD/product"
VENDOR="$WORK_BUILD/vendor"
ODM="$WORK_BUILD/odm"
PROD_BP="$PRODUCT/etc/build.prop"
SYS_BP="$SYS/build.prop"
SYSEXT_BP="$SYSEXT/etc/build.prop"
VENDOR_BP="$VENDOR/build.prop"
ODM_BP="$ODM/etc/build.prop"

echo "=== [2/8] Folding mi_ext and mi_product ==="
if [ -d "$HAOTIAN_FS/mi_ext/product" ]; then
  cp -a "$HAOTIAN_FS/mi_ext/product/." "$PRODUCT/"
fi
if [ -d "$HAOTIAN_FS/mi_ext/system" ]; then
  cp -a "$HAOTIAN_FS/mi_ext/system/." "$SYS/"
fi
if [ -f "$HAOTIAN_FS/mi_ext/etc/build.prop" ]; then
  python3 - "$HAOTIAN_FS/mi_ext/etc/build.prop" "$PROD_BP" "$SYS_BP" <<'PYEOF'
import sys
src, prod_bp, sys_bp = sys.argv[1:]
lines = []
with open(src, "r", encoding="utf-8") as f:
    for line in f:
        if line.startswith("ro.vendor.build.ab_ota_partitions="):
            continue
        if line.strip() == "ro.product.mod_device=haotian":
            line = "ro.product.mod_device=meizu20Inf\n"
        lines.append(line)
block = "\n# Folded from mi_ext/etc/build.prop\n" + "".join(lines)
for dst in (prod_bp, sys_bp):
    with open(dst, "a", encoding="utf-8") as f:
        f.write(block)
PYEOF
fi
if [ -f "$HAOTIAN_FS/mi_product/etc/build.prop" ]; then
  {
    printf "\n# Folded from mi_product/etc/build.prop\n"
    cat "$HAOTIAN_FS/mi_product/etc/build.prop"
  } >> "$PROD_BP"
fi
if [ -d "$PRODUCT/pangu/system" ]; then
  cp -a "$PRODUCT/pangu/system/." "$SYS/"
  rm -rf "$PRODUCT/pangu/system"
fi

echo "=== [3/8] Injecting VNDK v33 APEX & patching VINTF compatibility ==="
cp -f "$FLYME_FS/system_ext/apex/com.android.vndk.v33.apex" "$SYSEXT/apex/com.android.vndk.v33.apex"
python3 - "$SYSEXT/etc/vintf/manifest.xml" "$PRODUCT/etc/vintf/compatibility_matrix.xml" <<'PYEOF'
import re
import sys
import xml.etree.ElementTree as ET

sysext_manifest, prod_matrix = sys.argv[1:]

with open(sysext_manifest, "r", encoding="utf-8") as f:
    txt = f.read()
if "<version>33</version>" not in txt:
    txt = txt.replace(
        "</manifest>",
        "    <vendor-ndk>\n        <version>33</version>\n    </vendor-ndk>\n</manifest>\n",
        1,
    )
    with open(sysext_manifest, "w", encoding="utf-8") as f:
        f.write(txt)
ET.parse(sysext_manifest)

with open(prod_matrix, "r", encoding="utf-8") as f:
    mtxt = f.read()
mtxt_new = re.sub(r'<hal\s+format="aidl">', '<hal format="aidl" optional="true">', mtxt)
with open(prod_matrix, "w", encoding="utf-8") as f:
    f.write(mtxt_new)
root = ET.parse(prod_matrix).getroot()
req = [h.find("name").text for h in root.findall("hal") if h.attrib.get("optional", "false") != "true"]
assert not req, f"Still required HALs in product compatibility_matrix: {req}"
print("Verified system_ext manifest.xml (VNDK 33) and product compatibility_matrix.xml (all optional).")
PYEOF

echo "=== [4/8] Applying SM8550 cleanups, device_features.xml, and build.prop/property_contexts fixes ==="
rm -rf \
  "$SYSEXT/priv-app/qcrilmsgtunnel" \
  "$PRODUCT/priv-app/MiuiCamera" \
  "$PRODUCT/etc/permissions/cn.google.services.xml" \
  "$PRODUCT/etc/device_features/haotian.xml" \
  "$PRODUCT/etc/displayconfig/display_id_4630946654109872275.xml"

mkdir -p "$PRODUCT/etc/device_features"
cp -f "$DEV_DIR/device_features.xml" "$PRODUCT/etc/device_features/meizu20Inf.xml"

# Comment out SM8750-specific tango / vkpipelinecache / cust_erofs props
sed -i -E 's/^(tango\.(enabled|debug|pretrans[^=]*)=)/# \1/' "$SYS_BP"
sed -i -E 's/^(persist\.sys\.enhance_vkpipelinecache\.enable=)/# \1/' "$PROD_BP"
sed -i -E 's/^(ro\.miui\.(cust_erofs|preinstall_to_data|product_to_cust|cust_img_path)=)/# \1/' "$PROD_BP"

# Remove import lines from odm/etc/build.prop
sed -i '/^import[[:space:]]/d' "$ODM_BP"

{ printf '\n'; cat "$FIXES/system.build.prop"; } >> "$SYS_BP"
{ printf '\n'; cat "$FIXES/system_ext.build.prop"; } >> "$SYSEXT_BP"
{ printf '\n'; cat "$FIXES/product.build.prop"; } >> "$PROD_BP"
{ printf '\n'; cat "$FIXES/vendor.build.prop"; } >> "$VENDOR_BP"
{ printf '\n'; cat "$FIXES/odm.build.prop"; } >> "$ODM_BP"

VENDOR_PC="$VENDOR/etc/selinux/vendor_property_contexts"
{ printf '\n'; cat "$FIXES/vendor.property_contexts"; } >> "$VENDOR_PC"
python3 - "$VENDOR_PC" <<'PYEOF'
import collections, sys
pc_path = sys.argv[1]
keys = []
with open(pc_path, "r", encoding="utf-8") as f:
    for line in f:
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        keys.append(s.split()[0])
dups = [k for k, c in collections.Counter(keys).items() if c > 1]
assert not dups, f"Duplicate property_contexts keys: {dups}"
print(f"Verified vendor_property_contexts ({len(keys)} entries, 0 duplicates).")
PYEOF

echo "=== [5/8] Syncing SELinux configs & packing 5 EROFS partitions ==="
for part in system system_ext product vendor odm; do
  python3 "$EROFS_CFG" sync "$WORK_BUILD" "$part"
done
if [ -d "$VENDOR/etc/permissions" ]; then
  for f in "$VENDOR/etc/permissions"/*.xml; do
    [ -e "$f" ] || continue
    python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/permissions/$(basename "$f")" vendor_configs_file 0644
  done
fi

for part in system system_ext product vendor odm; do
  img="$OUT_PARTS/${part}.img"
  echo "  packing $part.img ..."
  "$MKFS_EROFS" -zlz4hc,0 -T "$TS" \
    "--mount-point=/$part" \
    "--product-out=$WORK_BUILD" \
    "--fs-config-file=$WORK_BUILD/config/${part}_fs_config" \
    "--file-contexts=$WORK_BUILD/config/${part}_file_contexts" \
    "$img" "$WORK_BUILD/$part" >/dev/null
  echo "    $part.img -> $(stat -c%s "$img") bytes"
done

echo "=== [6/8] Assembling super.img ==="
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
echo "Total dynamic partitions: $TOTAL_SZ / $super_group_size bytes"
[ "$TOTAL_SZ" -lt "$super_group_size" ]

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
  --sparse --output "$OUT/super.img"

echo "=== [7/8] Packing init_boot.img and disabled vbmeta images ==="
mkdir -p "$WORK_BUILD/init_boot_unpack"
python3 "$UNPACK_BOOTIMG" --boot_img "$HAOTIAN_IMG/init_boot.img" --out "$WORK_BUILD/init_boot_unpack"
python3 "$MKBOOTIMG" \
  --header_version 4 \
  --ramdisk "$WORK_BUILD/init_boot_unpack/ramdisk" \
  --os_version "$OS_VERSION" \
  --os_patch_level "$OS_PATCH_LEVEL" \
  --output "$OUT/init_boot.img"
IB_SZ=$(stat -c%s "$OUT/init_boot.img")
echo "init_boot.img: $IB_SZ bytes (limit 8388608)"
[ "$IB_SZ" -le 8388608 ]

python3 - "$OUT/vbmeta.img" "$OUT/vbmeta_system.img" <<'PYEOF'
import struct, sys
hdr = struct.pack(
    ">4sIIQQI11QII48s80s",
    b"AVB0", 1, 0,
    0, 0, 0,
    *([0] * 11),
    3, 0,
    b"avbtool 1.3.0".ljust(48, b"\x00"),
    b"\x00" * 80,
)
assert len(hdr) == 256
blob = hdr + b"\x00" * (4096 - len(hdr))
for out_p in sys.argv[1:]:
    with open(out_p, "wb") as f:
        f.write(blob)
PYEOF

echo "=== [8/8] Done ==="
ls -lh "$OUT" "$OUT_PARTS"
