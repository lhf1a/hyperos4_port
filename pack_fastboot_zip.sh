#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../.." && pwd)"

OUT="${OUT:-$HERE/out}"
KDIST="${KDIST:-$WS/work/build_k618/dist}"
FLASHTOOLS_ZIP="$WS/work/ref/build_local_hyperos/tools/flashscript/flashtools.zip"

STAGE="${STAGE:-$HERE/work_build/fastboot_stage}"
ZIP_NAME="${ZIP_NAME:-HyperOS4-m2392-k618-OS4.0.4.0-Fastboot.zip}"
BUILD_LABEL="${BUILD_LABEL:-Linux 6.18.33 + HyperOS 4 (OS4.0.4.0)}"
README_SRC="${README_SRC:-$HERE/FLASHING_README.md}"
OUT_ZIP="$OUT/$ZIP_NAME"

REQUIRED=(
  "$KDIST/boot.img"
  "$KDIST/dtbo.img"
  "$KDIST/vendor_boot.img"
  "$OUT/init_boot.img"
  "$OUT/vbmeta.img"
  "$OUT/vbmeta_system.img"
  "$OUT/super.img"
  "$FLASHTOOLS_ZIP"
)
for f in "${REQUIRED[@]}"; do
  [ -f "$f" ] || { echo "ERROR: missing required file: $f" >&2; exit 1; }
done

rm -rf "$STAGE" "$OUT_ZIP"
mkdir -p "$STAGE/bin/Windows" "$STAGE/images"

echo "=== [1/5] Staging Windows fastboot/zstd tools and partition images ==="
WIN_TOOLS=(
  bin/Windows/adb.exe
  bin/Windows/AdbWinApi.dll
  bin/Windows/AdbWinUsbApi.dll
  bin/Windows/fastboot.exe
  bin/Windows/libwinpthread-1.dll
  bin/Windows/make_f2fs.exe
  bin/Windows/make_f2fs_casefold.exe
  bin/Windows/mke2fs.conf
  bin/Windows/mke2fs.exe
  bin/Windows/NOTICE.txt
  bin/Windows/source.properties
  bin/Windows/zstd.exe
)
unzip -o -j "$FLASHTOOLS_ZIP" "${WIN_TOOLS[@]}" -d "$STAGE/bin/Windows" >/dev/null

cp -f "$KDIST/boot.img" "$STAGE/images/boot.img"
cp -f "$KDIST/dtbo.img" "$STAGE/images/dtbo.img"
cp -f "$KDIST/vendor_boot.img" "$STAGE/images/vendor_boot.img"
cp -f "$OUT/init_boot.img" "$STAGE/images/init_boot.img"
cp -f "$OUT/vbmeta.img" "$STAGE/images/vbmeta.img"
cp -f "$OUT/vbmeta_system.img" "$STAGE/images/vbmeta_system.img"

echo "=== [2/5] Compressing super.img with zstd ==="
SUPER_SHA256=$(sha256sum "$OUT/super.img" | awk '{print $1}')
SUPER_SZ=$(stat -c%s "$OUT/super.img")
echo "Source super.img: $SUPER_SZ bytes, sha256=$SUPER_SHA256"
zstd -3 -T0 -c "$OUT/super.img" > "$STAGE/images/super.img.zst"
ls -lh "$STAGE/images/super.img.zst"

echo "=== [3/5] Writing flash_windows.bat, flash_linux.sh, README.md, and sha256sums.txt ==="
if [ -f "$README_SRC" ]; then
  cp -f "$README_SRC" "$STAGE/README.md"
fi

cat > "$STAGE/flash_windows.bat" <<BATEOF
@echo off
setlocal EnableExtensions EnableDelayedExpansion
cd /d "%~dp0"
title Meizu 20 INFINITY (m2392) - ${BUILD_LABEL}

echo ============================================================
echo   Meizu 20 INFINITY (m2392) Bootloader Fastboot Flasher
echo   ${BUILD_LABEL}
echo ============================================================
echo.
echo [WARNING] Make sure the phone is in Bootloader Fastboot mode
echo           (Vol- + Power, or: adb reboot bootloader).
echo           NEVER enter userspace fastbootd on m2392!
echo.

if not exist "bin\Windows\fastboot.exe" (
    echo [ERROR] bin\Windows\fastboot.exe not found. Please extract the full ZIP first.
    pause
    exit /b 1
)
if not exist "bin\Windows\zstd.exe" (
    echo [ERROR] bin\Windows\zstd.exe not found. Please extract the full ZIP first.
    pause
    exit /b 1
)

if not exist "images\super.img" (
    if exist "images\super.img.zst" (
        echo [1/3] Decompressing images\super.img.zst ...
        bin\Windows\zstd.exe -d -f "images\super.img.zst" -o "images\super.img.tmp"
        if errorlevel 1 (
            del /q "images\super.img.tmp" 2>nul
            echo [ERROR] Failed to decompress images\super.img.zst ^(need ~8 GB free space^).
            pause
            exit /b 1
        )
        move /y "images\super.img.tmp" "images\super.img" >nul
        del /q "images\super.img.zst" 2>nul
    ) else (
        echo [ERROR] Missing images\super.img and images\super.img.zst!
        pause
        exit /b 1
    )
) else (
    echo [1/3] Found images\super.img, skipping decompression.
)

set "WIPE="
set /p "WIPE=Wipe data (REQUIRED when switching from Flyme/AOSP/other ROMs)? [y/N]: "

echo.
echo Waiting for device in Bootloader Fastboot mode ...
set "IS_US="
for /f "tokens=2 delims=: " %%A in ('bin\Windows\fastboot.exe getvar is-userspace 2^>^&1 ^| findstr /i "is-userspace"') do set "IS_US=%%A"
if /i "!IS_US!"=="yes" (
    echo [ERROR] Device is in userspace fastbootd!
    echo NEVER flash or stay in fastbootd on Meizu 20 INFINITY ^(m2392^).
    echo Reboot to Bootloader ^(Vol- + Power, or: fastboot reboot bootloader^) and retry.
    pause
    exit /b 1
)

echo [2/3] Flashing Slot A + super partitions ...
bin\Windows\fastboot.exe set_active a || goto :fail
bin\Windows\fastboot.exe flash vbmeta_a "images\vbmeta.img" || goto :fail
bin\Windows\fastboot.exe flash vbmeta_system_a "images\vbmeta_system.img" || goto :fail
bin\Windows\fastboot.exe flash boot_a "images\boot.img" || goto :fail
bin\Windows\fastboot.exe flash dtbo_a "images\dtbo.img" || goto :fail
bin\Windows\fastboot.exe flash vendor_boot_a "images\vendor_boot.img" || goto :fail
bin\Windows\fastboot.exe flash init_boot_a "images\init_boot.img" || goto :fail
bin\Windows\fastboot.exe flash super "images\super.img" || goto :fail

set "DO_WIPE="
if /i "!WIPE!"=="y" set "DO_WIPE=1"
if /i "!WIPE!"=="yes" set "DO_WIPE=1"
if defined DO_WIPE (
    echo [3/3] Erasing metadata and userdata ...
    bin\Windows\fastboot.exe erase metadata || goto :fail
    bin\Windows\fastboot.exe erase userdata || goto :fail
) else (
    echo [3/3] Skipping data wipe.
)

echo.
echo ============================================================
echo   Flash complete! Rebooting device ...
echo ============================================================
bin\Windows\fastboot.exe reboot
pause
exit /b 0

:fail
echo.
echo [ERROR] Fastboot command failed! Please check USB connection and Bootloader mode.
pause
exit /b 1
BATEOF

# Convert flash_windows.bat to CRLF for Windows cmd.exe
python3 - "$STAGE/flash_windows.bat" <<'PYEOF'
import sys
p = sys.argv[1]
with open(p, "rb") as f:
    data = f.read().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
with open(p, "wb") as f:
    f.write(data)
PYEOF

cat > "$STAGE/flash_linux.sh" <<SHEOF
#!/usr/bin/env bash
set -Eeuo pipefail

cd "\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"

SERIAL=""
WIPE_OPT=""

while [ "\$#" -gt 0 ]; do
  case "\$1" in
    -s)
      [ "\$#" -ge 2 ] || { echo "ERROR: -s requires a serial number" >&2; exit 2; }
      SERIAL="\$2"
      shift 2
      ;;
    --wipe)
      WIPE_OPT="y"
      shift
      ;;
    --no-wipe)
      WIPE_OPT="n"
      shift
      ;;
    -h|--help)
      echo "Usage: \$0 [-s <serial>] [--wipe | --no-wipe]"
      exit 0
      ;;
    *)
      echo "ERROR: unknown option: \$1" >&2
      exit 2
      ;;
  esac
done

command -v fastboot >/dev/null 2>&1 || { echo "ERROR: fastboot not found in PATH" >&2; exit 1; }
command -v zstd >/dev/null 2>&1 || { echo "ERROR: zstd not found in PATH" >&2; exit 1; }

echo "============================================================"
echo "  Meizu 20 INFINITY (m2392) Bootloader Fastboot Flasher"
echo "  ${BUILD_LABEL}"
echo "============================================================"
echo "WARNING: Ensure phone is in Bootloader mode (Vol- + Power),"
echo "         NEVER userspace fastbootd!"

if [ -z "\$SERIAL" ]; then
  DEV_COUNT=\$(fastboot devices | awk 'NF{c++} END{print c+0}')
  if [ "\$DEV_COUNT" -gt 1 ]; then
    echo "ERROR: Multiple fastboot devices connected; specify one with -s <serial>:" >&2
    fastboot devices >&2
    exit 1
  fi
fi

FB_ARGS=()
[ -n "\$SERIAL" ] && FB_ARGS=(-s "\$SERIAL")

if [ ! -f "images/super.img" ]; then
  if [ -f "images/super.img.zst" ]; then
    echo "[1/3] Decompressing images/super.img.zst ..."
    zstd -d -f "images/super.img.zst" -o "images/super.img.tmp"
    mv -f "images/super.img.tmp" "images/super.img"
    rm -f "images/super.img.zst"
  else
    echo "ERROR: Missing images/super.img and images/super.img.zst" >&2
    exit 1
  fi
else
  echo "[1/3] Found images/super.img, skipping decompression."
fi

if [ -z "\$WIPE_OPT" ]; then
  read -r -p "Wipe data (REQUIRED when switching from Flyme/AOSP/other ROMs)? [y/N]: " WIPE_OPT
fi

echo "Waiting for device in Bootloader Fastboot mode ..."
IS_US=\$(fastboot "\${FB_ARGS[@]}" getvar is-userspace 2>&1 | awk -F': ' '/is-userspace/{print \$2}' | tr -d '\r\n ')
if [ "\$IS_US" = "yes" ]; then
  echo "ERROR: Device is in userspace fastbootd! NEVER use fastbootd on m2392." >&2
  echo "Reboot to Bootloader (Vol- + Power, or: fastboot reboot bootloader) and retry." >&2
  exit 1
fi

echo "[2/3] Flashing Slot A + super partitions ..."
fastboot "\${FB_ARGS[@]}" set_active a
fastboot "\${FB_ARGS[@]}" flash vbmeta_a images/vbmeta.img
fastboot "\${FB_ARGS[@]}" flash vbmeta_system_a images/vbmeta_system.img
fastboot "\${FB_ARGS[@]}" flash boot_a images/boot.img
fastboot "\${FB_ARGS[@]}" flash dtbo_a images/dtbo.img
fastboot "\${FB_ARGS[@]}" flash vendor_boot_a images/vendor_boot.img
fastboot "\${FB_ARGS[@]}" flash init_boot_a images/init_boot.img
fastboot "\${FB_ARGS[@]}" flash super images/super.img

case "\${WIPE_OPT:-n}" in
  y|Y|yes|YES)
    echo "[3/3] Erasing metadata and userdata ..."
    fastboot "\${FB_ARGS[@]}" erase metadata
    fastboot "\${FB_ARGS[@]}" erase userdata
    ;;
  *)
    echo "[3/3] Skipping data wipe."
    ;;
esac

echo "Flash complete! Rebooting device ..."
fastboot "\${FB_ARGS[@]}" reboot
SHEOF

chmod 0755 "$STAGE/flash_linux.sh"
bash -n "$STAGE/flash_linux.sh"

(
  cd "$STAGE"
  {
    sha256sum images/boot.img images/dtbo.img images/vendor_boot.img images/init_boot.img images/vbmeta.img images/vbmeta_system.img images/super.img.zst
    echo "$SUPER_SHA256  images/super.img"
  } > sha256sums.txt
)

echo "=== [4/5] Packing uncompressed store-mode ZIP ($OUT_ZIP) ==="
(
  cd "$STAGE"
  zip -0 -r "$OUT_ZIP" bin images flash_windows.bat flash_linux.sh sha256sums.txt $([ -f README.md ] && echo README.md) >/dev/null
)

echo "=== [5/5] Verifying Fastboot ZIP integrity and super.img.zst stream ==="
zip -T "$OUT_ZIP"
unzip -l "$OUT_ZIP"
python3 - "$OUT_ZIP" "$SUPER_SHA256" "$SUPER_SZ" <<'PYEOF'
import hashlib, subprocess, sys
zip_path, expected_sha, expected_sz = sys.argv[1], sys.argv[2], int(sys.argv[3])
u = subprocess.Popen(["unzip", "-p", zip_path, "images/super.img.zst"], stdout=subprocess.PIPE)
z = subprocess.Popen(["zstd", "-c", "-d"], stdin=u.stdout, stdout=subprocess.PIPE)
u.stdout.close()
h = hashlib.sha256()
total = 0
while True:
    buf = z.stdout.read(4 * 1024 * 1024)
    if not buf:
        break
    total += len(buf)
    h.update(buf)
u.wait()
z.wait()
assert u.returncode == 0, f"unzip failed: {u.returncode}"
assert z.returncode == 0, f"zstd failed: {z.returncode}"
assert total == expected_sz, f"Size mismatch: {total} != {expected_sz}"
assert h.hexdigest() == expected_sha, f"SHA256 mismatch: {h.hexdigest()} != {expected_sha}"
print(f"OK fastboot super.img.zst verified: {total} B, sha256={h.hexdigest()}")
PYEOF

ls -lh "$OUT_ZIP"
sha256sum "$OUT_ZIP" > "${OUT_ZIP}.sha256"
cat "${OUT_ZIP}.sha256"
rm -rf "$STAGE"
