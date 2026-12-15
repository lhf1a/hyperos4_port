#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WS="$(cd "$HERE/../../../../.." && pwd)"
NDK_BIN="${NDK_BIN:-/mnt/spx-workspace/toolchains/sq2-graphics/android-ndk-r28c/toolchains/llvm/prebuilt/linux-x86_64/bin}"
CLANG="${CLANG:-$NDK_BIN/aarch64-linux-android33-clang}"
STRIP="${STRIP:-$NDK_BIN/llvm-strip}"

# 1. Build zero-overhead MiSound NO_PROCESS stub
if [ ! -f "$HERE/libmisoundfx_stub.so" ] || [ "$HERE/libmisoundfx_stub.c" -nt "$HERE/libmisoundfx_stub.so" ]; then
  "$CLANG" -shared -fPIC -O2 -Wall -Wextra \
    -o "$HERE/libmisoundfx_stub.so" \
    "$HERE/libmisoundfx_stub.c"
  "$STRIP" --strip-unneeded "$HERE/libmisoundfx_stub.so"
  echo "Built $HERE/libmisoundfx_stub.so ($(stat -c%s "$HERE/libmisoundfx_stub.so") bytes)"
fi

# 2. Ensure pure-SW ARM64 Dolby Atmos binaries from PixelOS aston donor are staged in prebuilt/
PREBUILT="$HERE/prebuilt"
REQUIRED=(
  "bin/hw/vendor.dolby.hardware.dms@2.0-service"
  "lib64/libdapparamstorage.so"
  "lib64/libdlbdsservice.so"
  "lib64/libdlbpreg.so"
  "lib64/libstagefright_foundation-v33.so"
  "lib64/vendor.dolby.hardware.dms@2.0.so"
  "lib64/vendor.dolby.hardware.dms@2.0-impl.so"
  "lib64/soundfx/libswdap.so"
  "lib64/soundfx/libdlbvol.so"
  "lib64/soundfx/libswgamedap.so"
)

missing=0
for rel in "${REQUIRED[@]}"; do
  if [ ! -f "$PREBUILT/$rel" ]; then
    missing=1
    break
  fi
done

if [ "$missing" = "1" ]; then
  DONOR_ZIP="${DOLBY_DONOR_ZIP:-$WS/work/pixelos17_port/inputs/donor/PixelOS_aston-17.0-20261109-2000.zip}"
  PAYLOAD_DUMPER="${PAYLOAD_DUMPER:-$WS/work/tools/bin/payload-dumper-go}"
  if [ ! -f "$DONOR_ZIP" ]; then
    echo "ERROR: Missing PixelOS aston donor zip for Dolby binaries: $DONOR_ZIP" >&2
    exit 1
  fi
  echo "Extracting pure-SW ARM64 Dolby Atmos binaries from $DONOR_ZIP ..."
  TMPDIR="$(mktemp -d)"
  trap 'rm -rf "$TMPDIR"' EXIT
  python3 - "$DONOR_ZIP" "$PAYLOAD_DUMPER" "$TMPDIR" "$PREBUILT" "${REQUIRED[@]}" <<'PY'
import sys, zipfile, shutil, subprocess as sp
from pathlib import Path

donor, dumper, tmpdir, prebuilt = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4])
rels = sys.argv[5:]

payload = tmpdir / "payload.bin"
with zipfile.ZipFile(donor) as z:
    with z.open("payload.bin") as src, payload.open("wb") as dst:
        shutil.copyfileobj(src, dst, 16 << 20)

sp.run([dumper, "-q", "-c", "4", "-p", "vendor", "-o", str(tmpdir / "img"), str(payload)], check=True)
payload.unlink()

ex = tmpdir / "vendor_ex"
ex.mkdir()
sp.run(["fsck.erofs", f"--extract={ex}", str(tmpdir / "img/vendor.img")], check=True, capture_output=True)

for rel in rels:
    src = ex / rel
    if not src.is_file():
        raise FileNotFoundError(f"Missing donor Dolby binary: {rel}")
    dst = prebuilt / rel
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)
print(f"Staged {len(rels)} Dolby binaries into {prebuilt}")
PY
fi
