#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../.." && pwd)"

DEV_DIR="$HERE/devices/meizu20Inf"
OUT="${OUT:-$HERE/out}"
OUT_PARTS="$OUT/partitions"
KDIST="${KDIST:-$WS/work/build_k618/dist}"
LPMAKE="$WS/work/ref/build_local_hyperos/tools/binary/lpmake"
FLASHTOOLS_ZIP="$WS/work/ref/build_local_hyperos/tools/flashscript/flashtools.zip"

STAGE="${STAGE:-$HERE/work_build/ofox_stage}"
ZIP_NAME="${ZIP_NAME:-HyperOS4-m2392-k618-OS4.0.4.0-OrangeFox.zip}"
BUILD_LABEL="${BUILD_LABEL:-Linux 6.18.33 + HyperOS 4 (OS4.0.4.0)}"
OUT_ZIP="$OUT/$ZIP_NAME"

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

rm -rf "$STAGE" "$OUT_ZIP"
mkdir -p "$STAGE/META-INF/com/google/android" "$STAGE/bin/android" "$STAGE/images" "$STAGE/super"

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

RAW_SUPER="$(dirname "$STAGE")/super_raw.img"
mkdir -p "$(dirname "$RAW_SUPER")"
rm -f "$RAW_SUPER"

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
RAW_SHA256=$(sha256sum "$RAW_SUPER" | awk '{print $1}')
echo "super_raw.img sha256: $RAW_SHA256"

echo "=== [2/5] Compressing super_raw.img with zstd and splitting (<1.5 GiB chunks) ==="
zstd -3 -T0 -c "$RAW_SUPER" | split -b 1500M -d -a 2 - "$STAGE/super/super.zst."
rm -f "$RAW_SUPER"
ls -lh "$STAGE/super/"

echo "=== [3/5] Staging images, ARM64 zstd, and OrangeFox update-binary ==="
unzip -o -j "$FLASHTOOLS_ZIP" bin/android/zstd -d "$STAGE/bin/android" >/dev/null
chmod 0755 "$STAGE/bin/android/zstd"

cp -f "$KDIST/boot.img" "$STAGE/images/boot.img"
cp -f "$KDIST/dtbo.img" "$STAGE/images/dtbo.img"
cp -f "$KDIST/vendor_boot.img" "$STAGE/images/vendor_boot.img"
cp -f "$OUT/init_boot.img" "$STAGE/images/init_boot.img"
cp -f "$OUT/vbmeta.img" "$STAGE/images/vbmeta.img"
cp -f "$OUT/vbmeta_system.img" "$STAGE/images/vbmeta_system.img"

CHUNK_LIST=$(cd "$STAGE" && ls super/super.zst.* | LC_ALL=C sort | tr '\n' ' ')
SUPER_GIB=$((super_size / 1073741824))

cat > "$STAGE/META-INF/com/google/android/updater-script" <<'USEOF'
# Dummy file; update-binary is a POSIX shell script.
USEOF

cat > "$STAGE/META-INF/com/google/android/update-binary" <<UBEOF
#!/sbin/sh
# OrangeFox / TWRP flashable script for Meizu 20 INFINITY (m2392)
# Linux 6.18.33 + Flyme 12.5.1 vendor/odm + HyperOS 4 (OS4.0.4.0.XOBCNXM)

OUTFD="/proc/self/fd/\$2"
ZIPFILE="\$3"
WORKDIR="/tmp/m2392_ofox_flash"
SUPER_CHUNKS="${CHUNK_LIST% }"

ui_print() {
  echo "ui_print \$1" > "\$OUTFD"
  echo "ui_print" > "\$OUTFD"
}

abort() {
  ui_print "! ERROR: \$1"
  rm -rf "\$WORKDIR"
  exit 1
}

ui_print "============================================="
ui_print "  Meizu 20 INFINITY (m2392)"
ui_print "  ${BUILD_LABEL}"
ui_print "---------------------------------------------"
ui_print "  制作人 / 作者: 令和为一@酷安"
ui_print "  GitHub: https://github.com/lhf1a"
ui_print "  QQ 交流群: 1063292345"
ui_print "  [免费声明] 获取本刷机包完全免费！如果您向他人支付了"
ui_print "             费用，与作者无关，且您大概率被骗了！"
ui_print "---------------------------------------------"
ui_print "  Author: lhf1a (CoolApk: 令和为一@酷安)"
ui_print "  GitHub: https://github.com/lhf1a"
ui_print "  Telegram: https://t.me/meizu20inf_hyper"
ui_print "  [FREE NOTICE] This ROM is completely FREE. If you"
ui_print "  paid anyone for it, it has nothing to do with the"
ui_print "  author and you have most likely been scammed!"
ui_print "============================================="

if [ -d /dev/block/bootdevice/by-name ]; then
  BYNAME="/dev/block/bootdevice/by-name"
elif [ -d /dev/block/by-name ]; then
  BYNAME="/dev/block/by-name"
else
  abort "Cannot find /dev/block/bootdevice/by-name or /dev/block/by-name"
fi
ui_print "- Block device path: \$BYNAME"

# Device info notice (do not hard-abort on recovery codename aliases)
DEV_PROP="\$(getprop ro.product.device 2>/dev/null || true)"
ui_print "- Recovery ro.product.device: \${DEV_PROP:-unknown}"

# Pre-flight verify all target block nodes exist before flashing anything
for p in vbmeta_a vbmeta_system_a boot_a dtbo_a vendor_boot_a init_boot_a super; do
  [ -e "\$BYNAME/\$p" ] || abort "Missing target partition node: \$BYNAME/\$p"
done

# Pre-flight verify physical super partition can hold the image
if command -v blockdev >/dev/null 2>&1; then
  PHYS_SUPER_SZ="\$(blockdev --getsize64 "\$BYNAME/super" 2>/dev/null || echo 0)"
  ui_print "- Physical super size: \${PHYS_SUPER_SZ} B (image: ${super_size} B / ${SUPER_GIB} GiB)"
  if [ "\$PHYS_SUPER_SZ" -gt 0 ] && [ "\$PHYS_SUPER_SZ" -lt "${super_size}" ]; then
    abort "Physical super (\${PHYS_SUPER_SZ} B) is smaller than image (${super_size} B)"
  fi
fi

rm -rf "\$WORKDIR"
mkdir -p "\$WORKDIR"
unzip -o -j "\$ZIPFILE" "bin/android/zstd" -d "\$WORKDIR" >/dev/null || abort "Failed to extract zstd binary"
chmod 0755 "\$WORKDIR/zstd"

flash_img() {
  part="\$1"
  entry="\$2"
  ui_print "- Flashing \$part ..."
  unzip -p "\$ZIPFILE" "\$entry" > "\$BYNAME/\$part" || abort "Failed flashing \$part"
}

# Unmount dynamic partitions if mounted before writing super (supports both Skyward and OrangeFox)
for mp in /mnt/system /mnt/system_ext /mnt/product /system_root /system /system_ext /product /vendor /odm /vendor_dlkm /system_dlkm; do
  umount -f "\$mp" 2>/dev/null || true
done

flash_img vbmeta_a images/vbmeta.img
flash_img vbmeta_system_a images/vbmeta_system.img
flash_img boot_a images/boot.img
flash_img dtbo_a images/dtbo.img
flash_img vendor_boot_a images/vendor_boot.img
flash_img init_boot_a images/init_boot.img

ui_print "- Streaming super.zst chunks -> super (${SUPER_GIB} GiB, please wait) ..."
(
  for chunk in \$SUPER_CHUNKS; do
    unzip -p "\$ZIPFILE" "\$chunk" || exit 1
  done
) | "\$WORKDIR/zstd" -c -d > "\$BYNAME/super" || abort "Failed streaming super image"

sync

# Switch active slot to Slot A (index 0)
if command -v bootctl >/dev/null 2>&1; then
  if bootctl set-active-boot-slot 0 2>/dev/null || bootctl set-active-boot-slot a 2>/dev/null; then
    ui_print "- Active boot slot set to Slot A."
  else
    ui_print "! Warning: bootctl failed; please select Slot A manually in OrangeFox Reboot menu."
  fi
else
  ui_print "! Note: bootctl not found; please confirm Slot A is active in OrangeFox Reboot menu."
fi

# Auto clean caches & double-wipe (metadata + userdata) at the end
ui_print "- Cleaning caches & attempting auto double-wipe (metadata + userdata) ..."
[ -d /cache ] && rm -rf /cache/* 2>/dev/null || true
[ -d /data/cache ] && rm -rf /data/cache/* 2>/dev/null || true
[ -d /data/system/package_cache ] && rm -rf /data/system/package_cache/* 2>/dev/null || true
[ -d /data/dalvik-cache ] && rm -rf /data/dalvik-cache/* 2>/dev/null || true

sync
for mp in /sdcard /data/media/0 /data/media /data /metadata /cache; do
  umount -f "\$mp" 2>/dev/null || true
done

WIPE_DONE=0
if ! grep -qE " (/data|/metadata) " /proc/mounts 2>/dev/null; then
  if [ -e "\$BYNAME/metadata" ] && [ -e "\$BYNAME/userdata" ]; then
    wipe_part() {
      local node="\$1" cnt="\$2"
      if command -v blkdiscard >/dev/null 2>&1 && blkdiscard "\$node" 2>/dev/null; then
        return 0
      fi
      dd if=/dev/zero of="\$node" bs=4096 count="\$cnt" conv=notrunc 2>/dev/null
    }
    if wipe_part "\$BYNAME/metadata" 1024 && wipe_part "\$BYNAME/userdata" 4096; then
      sync
      WIPE_DONE=1
      ui_print "- 自动双清完成 (已清理 metadata + userdata + 缓存)！"
      ui_print "- Auto double-wipe complete (metadata + userdata + caches wiped)!"
    fi
  fi
fi

rm -rf "\$WORKDIR"

ui_print "============================================="
if [ "\$WIPE_DONE" = "1" ]; then
  ui_print "  刷机与自动双清完成！(Recovery 完好)"
else
  ui_print "  刷机完成！(因内置存储安装包正在占用 /data，仅清理了缓存)"
  ui_print "  提示: 请重启前在 Recovery 中手动格式化 Data！"
fi
ui_print "  QQ 交流群: 1063292345"
ui_print "---------------------------------------------"
if [ "\$WIPE_DONE" = "1" ]; then
  ui_print "  Flash & auto double-wipe complete! (Recovery intact)"
else
  ui_print "  Flash complete! (Caches wiped; /data busy holding ZIP)"
  ui_print "  NOTE: Please Format Data manually before rebooting!"
fi
ui_print "  Telegram: https://t.me/meizu20inf_hyper"
ui_print "============================================="
exit 0
UBEOF

chmod 0755 "$STAGE/META-INF/com/google/android/update-binary"
sh -n "$STAGE/META-INF/com/google/android/update-binary"

echo "=== [4/5] Packing uncompressed store-mode ZIP ($OUT_ZIP) ==="
(
  cd "$STAGE"
  zip -0 -r "$OUT_ZIP" META-INF bin images super >/dev/null
)

echo "=== [5/5] Verifying ZIP integrity and streaming super.zst with ARM64 zstd ==="
zip -T "$OUT_ZIP"
unzip -l "$OUT_ZIP"
STREAM_INFO=$(python3 - "$OUT_ZIP" "$STAGE/bin/android/zstd" "$RAW_SHA256" "$super_size" <<'PYEOF'
import hashlib, subprocess, sys

zip_path, zstd_arm64, expected_sha, expected_sz = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
out = subprocess.check_output(["unzip", "-Z1", zip_path], text=True)
chunks = sorted(line.strip() for line in out.splitlines() if line.strip().startswith("super/super.zst."))
assert chunks, "No super chunks found in zip"

zproc = subprocess.Popen(["qemu-aarch64", zstd_arm64, "-c", "-d"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
h = hashlib.sha256()
total = 0

import threading
def feed():
    for c in chunks:
        u = subprocess.Popen(["unzip", "-p", zip_path, c], stdout=subprocess.PIPE)
        while True:
            buf = u.stdout.read(4 * 1024 * 1024)
            if not buf:
                break
            zproc.stdin.write(buf)
        u.wait()
        if u.returncode != 0:
            raise RuntimeError(f"unzip failed for {c}")
    zproc.stdin.close()

t = threading.Thread(target=feed)
t.start()
while True:
    buf = zproc.stdout.read(4 * 1024 * 1024)
    if not buf:
        break
    total += len(buf)
    h.update(buf)
t.join()
zproc.wait()
assert zproc.returncode == 0, f"qemu zstd exit {zproc.returncode}"
got_sha = h.hexdigest()
assert total == expected_sz, f"Size mismatch: {total} != {expected_sz}"
assert got_sha == expected_sha, f"SHA256 mismatch: {got_sha} != {expected_sha}"
print(f"OK ARM64 zstd stream verified: {len(chunks)} chunks -> {total} B, sha256={got_sha}")
PYEOF
)
echo "$STREAM_INFO"
ls -lh "$OUT_ZIP"
sha256sum "$OUT_ZIP" > "${OUT_ZIP}.sha256"
cat "${OUT_ZIP}.sha256"
rm -rf "$STAGE"
