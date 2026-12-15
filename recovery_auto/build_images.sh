#!/bin/bash
# Run from the HyperOS port. Use a unique output root; never overwrite an old build.
set -euo pipefail
P=$PWD
W=$(cd .. && pwd)
K=$W/build_k618_root
KS=$W/k618_src
KOUT=$K/out/kernel
D=$(realpath -e "$1")
R=$D/thermal
mkdir "$R"
grep -qx 'KREL=6.18.33-android17-6-lhf1a-ga87bd5d230b8' "$K/dist/variant.txt"
grep -qx 'MILLET=1' "$K/dist/variant.txt"
grep -qx 'VARIANT=root' "$K/dist/variant.txt"
# After cleanup accept only the exact V5/V6 boot images and the matching
# vendor modules from the verified 20261214 Auto release.
if [[ ! -f $KOUT/.config || ! -d $K/staging ]]; then
  frozen=${AUTO_VENDOR_DLKM:-$W/build_k618_auto_v56/vendor_dlkm.img}
  [[ -s $frozen ]] || { echo "Missing V5/V6 build tree and pinned AUTO_VENDOR_DLKM: $frozen" >&2; exit 1; }
  test ! -e "$D/kdist"
  mkdir "$D/kdist"
  cp "$K/dist"/{boot.img,dtbo.img,vendor_boot.img,system_dlkm.img,variant.txt} "$D/kdist/"
  cp "$frozen" "$D/kdist/vendor_dlkm.img"
  (cd "$D/kdist" && sha256sum -c - <<'EOF'
89a18010e4978b8748f7c32787a564be8a0e5d0f95b969b47683fc2bdb2fd5be  boot.img
b820364f8b16234441e90bff90091ccebafe0c24b2860d74c2a2294de6facfcc  dtbo.img
08632bd4d14638c2d66927494e3e329875824c5b00f22dff7390001198ed00f7  vendor_boot.img
d74a438f5edc6a17d685fb625b0ccec0d057331bd6041dc57aa81722aab7b7a2  system_dlkm.img
e46a152849c9ac515bcc67290717fb6489594cd810f193fcd1f6e1f39b461f7c  vendor_dlkm.img
EOF
  )
  exec bash "$P/recovery_auto/port.sh" "$D"
fi
grep -qx 'CONFIG_KSU=y' "$KOUT/.config"
export ANDROID_SDK_ROOT=$HOME/nte-ue-gradle/sdk
export ANDROID_BUILD_TOOLS=$ANDROID_SDK_ROOT/build-tools/35.0.1
export ANDROID_NDK_HOME=/mnt/spx-workspace/toolchains/sq2-graphics/android-ndk-r28c
export PATH="$ANDROID_BUILD_TOOLS:$HOME/.cargo/bin:$PATH"
(
export PATH="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin:$PATH" RUSTUP_TOOLCHAIN=1.91.1
rel=meizu/thermal-users
mkdir -p "$R/out/m2391-modules/$rel" "$R/out/obj" "$R/staging"
ln -s ../m2391-modules "$R/out/obj/m2391-modules"
ln -s "$KOUT" "$R/out/kernel"
cp -a "$K"/kernel_{variant,millet}.txt "$R/"
cp -a "$K/staging/." "$R/staging/"
for op in modules modules_install; do
  make -s -C "$KS/m2391-modules/$rel" KERNEL_SRC="$KS/kernel" O="$KOUT" OUT_DIR="$KOUT" OUT="$R/out" M="../m2391-modules/$rel" MO="$R/out/m2391-modules/$rel" ARCH=arm64 LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++ "HOSTCFLAGS=-I$W/tools/host_sysroot/usr/include" "HOSTLDFLAGS=-L$W/tools/host_sysroot/usr/lib/x86_64-linux-gnu" DEPMOD=depmod -j4 INSTALL_MOD_PATH="$R/staging/ext" INSTALL_MOD_STRIP=1 "$op"
done
# Build df_gpu_vfs.ko from standalone device_faker_gfx repo against frozen V5/V6 KOUT ABI
# so both Single-boot and Dual-boot auto-load df_gpu_vfs via vendor_dlkm with exact vermagic.
mkdir -p "$R/out/df_gpu_vfs/lkm" "$R/out/df_gpu_vfs/include"
cp -f "$KS/device_faker_gfx/lkm"/* "$R/out/df_gpu_vfs/lkm/"
cp -f "$KS/device_faker_gfx/include"/* "$R/out/df_gpu_vfs/include/"
for op in modules modules_install; do
  make -s -C "$KOUT" M="$R/out/df_gpu_vfs/lkm" ARCH=arm64 LLVM=1 LLVM_IAS=1 HOSTCC=gcc HOSTCXX=g++ "HOSTCFLAGS=-I$W/tools/host_sysroot/usr/include" "HOSTLDFLAGS=-L$W/tools/host_sysroot/usr/lib/x86_64-linux-gnu" DEPMOD=depmod -j4 INSTALL_MOD_PATH="$R/staging/ext" INSTALL_MOD_STRIP=1 "$op"
done
)
bash "$KS/pack_m2392_k618.sh" --root --out "$R"
for m in m2392_thermal_ibat.ko m2392_thermal_users.ko df_gpu_vfs.ko;do
  grep -nx "$m" "$R/pack_work/vendor_dlkm/lib/modules/modules.load"
  modinfo "$R/pack_work/vendor_dlkm/lib/modules/$m" | grep -E '^(name|signer|vermagic):'
done
# Keep V5/V6 kernel ABI, original vendor ramdisk, DT and system_dlkm.
cp -a "$K/dist" "$D/kdist"
cmp "$R/dist/boot.img" "$D/kdist/boot.img"
cmp "$R/dist/dtbo.img" "$D/kdist/dtbo.img"
cp "$R/dist/vendor_dlkm.img" "$D/kdist/"
bash "$P/recovery_auto/port.sh" "$D"
