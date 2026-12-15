#!/usr/bin/env bash
# Replay the verified 20261215 changes without modifying the classic port, inputs or any phone.
set -euo pipefail
if [[ $# != 3 || $1 != --profile || $2 != prod || ! $3 =~ ^--(hotfix|partitions|recovery)$ ]]; then
    echo "Usage: $0 --profile prod {--hotfix|--partitions|--recovery}" >&2
    exit 2
fi
mode=$3
here=$(cd "$(dirname "$0")" && pwd -P)
hp=$(dirname "$here")
work=$(dirname "$hp")
dev="$hp/devices/meizu20Inf"
export DONOR_FS="$work/pudding_os4/fs"
python3 -B "$here/verify.py"
KDIST=$(realpath -e "${KDIST:-$work/build_k618_root_20261214/dist}")
export KDIST
for flag in VARIANT=root MILLET=1 SERIAL_CONSOLE=0; do
    grep -Fxq "$flag" "$KDIST/variant.txt" || { echo "Missing KDIST flag: $flag" >&2; exit 1; }
done
grep -Fxq ro.mi.os.version.incremental=OS4.0.8.0.XPCCNXM "$DONOR_FS/mi_ext/etc/build.prop"
check() {
    printf '%s  %s\n' "$1" "$2" | sha256sum -c -
}
if [[ $mode != --hotfix ]]; then
    # Only pair the resolved BPF with its verified quiet kernel, never an arbitrary new build.
    (cd "$KDIST"; sha256sum -c "$here/quiet.sha256")
fi
job=$(mktemp -d "$work/build_k618_pudding_pp1.XXXXXXXX")
echo "Build root: $job"
cd "$job"
bpf=system/system/etc/bpf/cputimeinstate/timeInState.bpf
rro=Meizu20InfDisplayFrameworkOverlay
apk="product/overlay/$rro.apk"
mkdir -p payload
python3 -B "$here/resolve_tis.py" "$DONOR_FS/$bpf" "$KDIST/boot.img" payload/timeInState.bpf

# Reuse existing RRO sources and signing setup in a private tree. No key in this repo.
mkdir display_overlay
ln -s "$dev/biometric_overlay" biometric_overlay
cp -a "$dev/display_overlay/build.sh" "$dev/display_overlay/"Meizu20Inf*Overlay display_overlay/
install -Dm644 "$here/power_profile.xml" "display_overlay/$rro/res/xml/power_profile.xml"
export ANDROID_BUILD_TOOLS="${ANDROID_BUILD_TOOLS:-$HOME/nte-ue-gradle/sdk/build-tools/35.0.1}"
bash display_overlay/build.sh
install -m644 "display_overlay/$rro.apk" payload/
"$ANDROID_BUILD_TOOLS/apksigner" verify "payload/$rro.apk"
check 8d48feb23ba3d76dccc5858c3e4aeea315051828790f173962a2a5b362558e06 "payload/$rro.apk"

if [[ $mode == --hotfix ]]; then
    cp -a "$here/module" module
    mv payload module/files
    chmod 0644 module/files/*
    (cd module; zip -q -r ../m2392_pudding_tis_pp1.zip module.prop skip_mount post-fs-data.sh post-mount.sh files)
    unzip -t m2392_pudding_tis_pp1.zip
    sha256sum m2392_pudding_tis_pp1.zip >m2392_pudding_tis_pp1.zip.sha256
    echo "Hotfix: $job/m2392_pudding_tis_pp1.zip"
    exit 0
fi

export ZIP_NAME=HyperOS4-m2392-k618-OS4.0.8.0-root-prod-20261215-Recovery.zip
export BUILD_LABEL='HyperOS 4 OS4.0.8.0.XPCCNXM | pudding | m2392 k618 root-prod 20261215 | quiet r1 + TIS + PP1'
export OUT="$job/out" STAGE="$job/stage"
base="$hp/out_pudding_root_prod_20261215/$ZIP_NAME"
check 1aa550cf9eb6498956974af352aaa0be339898794d91724e54fc35c250443058 "$base"
mkdir -p base out/partitions
for suffix in 00 01 02 03 04; do
    unzip -p "$base" "super/super.zst.$suffix"
done | zstd -qdc | python3 -B "$here/split_super.py" base
for part in init_boot vbmeta vbmeta_system; do
    unzip -p "$base" "images/$part.img" > "out/$part.img"
done
for part in system_dlkm vendor_dlkm; do cmp "base/$part.img" "$KDIST/$part.img"; done
cp base/odm.img out/partitions/
tools="$work/ref/hyperos_oneplus/bin/Linux/x86_64"
declare -A times
for part in system system_ext vendor product; do
    "$tools/extract.erofs" -s -T12 -i "base/$part.img" -x -o "$job/fs" > "$part.extract.log"
    case "$part" in
        system) prop=system/build.prop ;;
        vendor) prop=build.prop ;;
        *) prop=etc/build.prop ;;
    esac
    times[$part]=$(stat -c %Y "fs/$part/$prop")
done
cmp "fs/$bpf" "$DONOR_FS/$bpf"
check dce8964794b4f9349d4c4a762e33db72ce48a712f5adf08e2178fc960ffe7c07 "fs/$apk"
check fd1411becfb1c47d672df30081faab15d60f048539c35afc4014db1e60f444fb fs/vendor/overlay/FrameworksResTarget_Vendor.apk
python3 -B "$here/quiet.py" --profile prod "$job/fs"
install -m644 payload/timeInState.bpf "fs/$bpf"
install -m644 "payload/$rro.apk" "fs/$apk"
for part in system system_ext vendor product; do
    uuid=$(dump.erofs -s "base/$part.img" | awk '/UUID:/{print $NF}')
    "$tools/mkfs.erofs" -zlz4hc,0 -T "${times[$part]}" -U "$uuid" --mount-point="/$part" \
        --product-out="$job/fs" --fs-config-file="$job/fs/config/${part}_fs_config" \
        --file-contexts="$job/fs/config/${part}_file_contexts" \
        "$OUT/partitions/$part.img" "$job/fs/$part" > "$part.mkfs.log"
done
(cd out/partitions; sha256sum -c "$here/pp1.sha256")
if [[ $mode == --recovery ]]; then
    bash "$hp/pack_orangefox_zip.sh"
    (cd "$OUT"; sha256sum "$ZIP_NAME" > "$ZIP_NAME.sha256"; sha256sum -c "$ZIP_NAME.sha256")
fi
echo "Verified PP1: $OUT"
