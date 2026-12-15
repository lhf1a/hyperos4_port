#!/bin/bash
# The display branch predates synced fingerprint capture. Keep the later scaled spotlight.
set -euo pipefail
P=$PWD
W=$(cd .. && pwd)
D=$(realpath -e "$1")
export ANDROID_SDK_ROOT=$HOME/nte-ue-gradle/sdk
export ANDROID_BUILD_TOOLS=$ANDROID_SDK_ROOT/build-tools/35.0.1
export PATH="$ANDROID_BUILD_TOOLS:$PATH"
export DONOR=pudding DONOR_FS="$W/pudding_os4/fs" DONOR_IMG="$W/pudding_os4/images"
export WORK_BUILD="$D/tree" OUT="$D/images" KDIST="$D/kdist" INCLUDE_SU_MANAGER=1
test ! -e "$WORK_BUILD" && test ! -e "$OUT" || exit 1
S=$D/merged/work/hyperos4_port
mkdir -p "$S"
cp -a devices fixes lib port_m2392.sh "$S/"
ln -s "$P/stock_erofs" "$S/"
for w in pudding_os4 flyme12.5.1 ref tools downloads pixelos17_port;do
  ln -s "$W/$w" "$S/../$w"
done
if [ -e "$W/keybox" ]; then
  ln -s "$W/keybox" "$S/../keybox"
fi
cd "$S"
if [ ! -f devices/meizu20Inf/fod_spotlight/MeizuColor.java ]; then
  patch --batch --forward --fuzz=0 -p1 < "$P/recovery_auto/display.patch"
fi
grep -q 'tx.setScale(spot, scaleX, scaleY)' devices/meizu20Inf/fod_spotlight/MeizuFodSpotlight.java
grep -q 'MeizuColor' devices/meizu20Inf/fod_spotlight/patch_miui_services.py
cp "$P/recovery_auto/dev_props.py" lib/
sed -i '/^ADBEOF$/a\  python3 "$HERE/lib/dev_props.py" "$SYS_BP" "$VENDOR_BP" "$FIXES/adb_debug.prop"' port_m2392.sh
test "$(grep -c 'lib/dev_props.py' port_m2392.sh)" = 1
bash ./port_m2392.sh --donor pudding --profile dev --millet --with-ambient-streaming --with-ksu-modules --no-pif
