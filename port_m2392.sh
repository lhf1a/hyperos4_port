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
  "$PRODUCT/priv-app/MIUIFindDeviceCN" \
  "$PRODUCT/etc/permissions/cn.google.services.xml" \
  "$PRODUCT/etc/device_features/haotian.xml" \
  "$PRODUCT/etc/displayconfig/display_id_4630946654109872275.xml"

mkdir -p "$PRODUCT/etc/device_features" "$PRODUCT/etc/displayconfig" "$VENDOR/etc/displayconfig" "$VENDOR/overlay"
cp -f "$DEV_DIR/device_features.xml" "$PRODUCT/etc/device_features/meizu20Inf.xml"
cp -f "$DEV_DIR/displayconfig/display_id_4630946425541686403.xml" \
      "$PRODUCT/etc/displayconfig/display_id_4630946425541686403.xml"
cp -f "$DEV_DIR/displayconfig/display_id_4630946425541686403.xml" \
      "$VENDOR/etc/displayconfig/display_port_131.xml"
cp -f "$DEV_DIR/biometric_overlay/Meizu20InfBiometricOverlay.apk" \
      "$VENDOR/overlay/Meizu20InfBiometricOverlay.apk"

# Replace 64-bit-only haotian LyraSdkSpp with dual-ABI (arm64-v8a + armeabi-v7a) APK
# so 32-bit com.android.phone loads continuity_sdk_app without NoClassDefFoundError
cp -f "$WS/work/ref/build_local_hyperos/common_files/LyraSdkSpp/LyraSdkSpp.apk" \
      "$PRODUCT/app/LyraSdkSpp/LyraSdkSpp.apk"
rm -rf "$PRODUCT/app/LyraSdkSpp/oat"

# Replace haotian STMicroelectronics NFC app (Nfc_st) with Xiaomi NXP NFC app (NQNfcNci)
# matching m2392's NXP SN110T/SN220 chip (/dev/nq-nci, vendor.nxp.hardware.nfc@2.0-service)
rm -rf "$SYS/app/Nfc_st" "$SYS/app/NQNfcNci"
mkdir -p "$SYS/app/NQNfcNci"
cp -f "$WS/work/ref/build_local_hyperos/common_files/NQNfcNci/NQNfcNci.apk" \
      "$SYS/app/NQNfcNci/NQNfcNci.apk"

# Remove unused vui_dmgr_client (no qsap_voiceui daemon on m2392; libar-pal dlopens it
# optionally and stops the 2s /dev/socket/vuidmgr reconnect error loop when absent)
rm -f "$VENDOR/lib/libvui_dmgr_client.so" "$VENDOR/lib64/libvui_dmgr_client.so"

# Install Meizu mEngine <-> Xiaomi HyperOS 4 Vibrator Translation HAL
# (exposes BOTH IVibrator/vibratorfeature + IVibratorExt AND IVibrator/default)
if [ ! -x "$DEV_DIR/vibrator_bridge/vendor.qti.hardware.vibrator.service" ] || \
   [ "$DEV_DIR/vibrator_bridge/vendor_mengine_xiaomi_vibrator.cpp" -nt "$DEV_DIR/vibrator_bridge/vendor.qti.hardware.vibrator.service" ]; then
  bash "$DEV_DIR/vibrator_bridge/build.sh"
fi
cp -f "$DEV_DIR/vibrator_bridge/vendor.qti.hardware.vibrator.service" \
      "$VENDOR/bin/hw/vendor.qti.hardware.vibrator.service"
chmod 0755 "$VENDOR/bin/hw/vendor.qti.hardware.vibrator.service"

cat > "$VENDOR/etc/init/vendor.qti.hardware.vibrator.service.rc" <<'RCEOF'
on late-fs
    chmod 0666 /dev/aac_richtap_dev
    chown system system /dev/aac_richtap_dev

on boot
    chmod 0666 /dev/aac_richtap_dev
    chown system system /dev/aac_richtap_dev

service vendor.qti.vibrator /vendor/bin/hw/vendor.qti.hardware.vibrator.service
    class hal
    user system
    group system input
    setenv RICHTAP_DEVICE_PATH /dev/aac_richtap_dev
    setenv ENV_RICHTAP_CONFIG_PATH /odm/etc/aac_richtap.config
    interface aidl android.hardware.vibrator.IVibrator/default
    interface aidl android.hardware.vibrator.IVibrator/vibratorfeature

on property:sys.boot_completed=1
    setprop vendor.haptic.calibrate.done 1
RCEOF

cat > "$VENDOR/etc/vintf/manifest/vendor.qti.hardware.vibrator.service.xml" <<'XMLEOF'
<manifest version="1.0" type="device">
    <hal format="aidl">
        <name>android.hardware.vibrator</name>
        <version>2</version>
        <fqname>IVibrator/default</fqname>
        <fqname>IVibrator/vibratorfeature</fqname>
    </hal>
</manifest>
XMLEOF

# Ensure ueventd creates /dev/aac_richtap_dev & /dev/goodix_fp with system:system
# regardless of vendor_dlkm module load order
if ! grep -q '^/dev/aac_richtap_dev' "$VENDOR/etc/ueventd.rc"; then
  printf '\n# Meizu mEngine AAC RichTap device node\n/dev/aac_richtap_dev      0666   system     system\n' >> "$VENDOR/etc/ueventd.rc"
fi
if ! grep -q '^/dev/goodix_fp' "$VENDOR/etc/ueventd.rc"; then
  printf '\n# Meizu m2392 Goodix optical fingerprint device node\n/dev/goodix_fp            0660   system     system\n' >> "$VENDOR/etc/ueventd.rc"
fi

# Label android.hardware.vibrator.IVibrator/vibratorfeature, qspmhal, nxp nfc aidl, perf2, and Xiaomi NXP mi_nfc
if ! grep -q '^android\.hardware\.vibrator\.IVibrator/vibratorfeature' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf '\nandroid.hardware.vibrator.IVibrator/vibratorfeature                   u:object_r:hal_vibrator_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^vendor\.qti\.qspmhal\.IQspmhal/default' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf 'vendor.qti.qspmhal.IQspmhal/default                                   u:object_r:vendor_hal_qspmhal_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^vendor\.nxp\.nxpnfc_aidl\.INxpNfc/default' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf 'vendor.nxp.nxpnfc_aidl.INxpNfc/default                                u:object_r:hal_nfc_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^vendor\.qti\.hardware\.perf2\.IPerf/default' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf 'vendor.qti.hardware.perf2.IPerf/default                               u:object_r:vendor_hal_perf_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^mi_nfc[[:space:]]' "$SYSEXT/etc/selinux/system_ext_service_contexts"; then
  printf '\nmi_nfc                                         u:object_r:nfc_service:s0\n' >> "$SYSEXT/etc/selinux/system_ext_service_contexts"
fi

# Enable WLAN self-recovery BEFORE the END marker in WCNSS_qcom_cfg.ini so QMI timeout
# triggers SSR instead of QDF_DEBUG_PANIC kernel panic
python3 - "$VENDOR/etc/wifi/kiwi_v2/WCNSS_qcom_cfg.ini" <<'PYEOF'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    lines = f.readlines()
end_idx = next((i for i, l in enumerate(lines) if l.strip() == "END"), None)
assert end_idx is not None, f"Missing END marker in {p}"
before_end = lines[:end_idx]
if not any(l.strip().startswith("gEnableSelfRecovery=") for l in before_end):
    lines.insert(end_idx, "gEnableSelfRecovery=1\n")
    with open(p, "w", encoding="utf-8") as f:
        f.writelines(lines)
with open(p, "r", encoding="utf-8") as f:
    txt = f.read()
assert txt.index("gEnableSelfRecovery=1") < txt.index("\nEND\n"), "gEnableSelfRecovery must precede END"
print("Verified WCNSS_qcom_cfg.ini: gEnableSelfRecovery=1 before END.")
PYEOF

# Add mainline Linux 6.18 pmic_glink sysfs genfscon labels for health HAL & wakeups,
# and Android 17 netlink_xperm (nlmsg/allowx) compat rules for API-33 vendor domains
python3 - "$VENDOR/etc/selinux/vendor_sepolicy.cil" <<'PYEOF'
import sys
cil_path = sys.argv[1]
rules = [
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/power_supply/battery" (u object_r vendor_sysfs_battery_supply ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/power_supply/usb" (u object_r vendor_sysfs_usb_supply ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/power_supply/wireless" (u object_r vendor_sysfs_usb_supply ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/power_supply/battery/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/power_supply/usb/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/power_supply/wireless/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.power-supply.0/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:qcom,pmic_glink/pmic_glink.ucsi.0/power_supply/ucsi-source-psy-pmic_glink.ucsi.01/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    # Android 17 enables (policycap netlink_xperm); Linux 6.18 enforces nlmsg + allowx on
    # netlink_{route,xfrm,tcpdiag,audit}_socket. Map API-33 vendor nlmsg_* grants to nlmsg/allowx.
    '(allow vendor_netmgrd self (netlink_route_socket (nlmsg)))',
    '(allowx vendor_netmgrd self (nlmsg netlink_route_socket ((range 0x10 0x7a))))',
    '(allow vendor_netmgrd self (netlink_xfrm_socket (nlmsg)))',
    '(allow hal_tetheroffload self (netlink_route_socket (nlmsg)))',
    '(allowx hal_tetheroffload self (nlmsg netlink_route_socket (0x12 0x16 0x1a 0x1e 0x22 0x26 0x2a 0x2e 0x32 0x3a 0x3e 0x42 0x4a 0x4e 0x52 0x56 0x5a 0x5c 0x5e 0x60 0x66 0x6a 0x72 0x76 0x7a)))',
    '(allow vendor_shsusrd self (netlink_route_socket (nlmsg)))',
    '(allowx vendor_shsusrd self (nlmsg netlink_route_socket ((range 0x10 0x7a))))',
    '(allow vendor_fstman self (netlink_route_socket (nlmsg)))',
    '(allowx vendor_fstman self (nlmsg netlink_route_socket ((range 0x10 0x7a))))',
    '(allow hal_can_socketcan self (netlink_route_socket (nlmsg)))',
    '(allowx hal_can_socketcan self (nlmsg netlink_route_socket ((range 0x10 0x7a))))',
    '(allow vendor_qms self (netlink_route_socket (nlmsg)))',
    '(allowx vendor_qms self (nlmsg netlink_route_socket (0x12 0x16 0x1a 0x1e 0x22 0x26 0x2a 0x2e 0x32 0x3a 0x3e 0x42 0x4a 0x4e 0x52 0x56 0x5a 0x5c 0x5e 0x60 0x66 0x6a 0x72 0x76 0x7a)))',
    # Additional mainline Linux 6.18 wakeup paths for system_suspend
    '(genfscon sysfs "/devices/platform/soc/a600000.ssusb/a600000.dwc3/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/ac0000.qcom,qupv3_1_geni_se/a90000.i2c/i2c-3/3-005d/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/c42d000.qcom,spmi/spmi-0/0-00/c42d000.qcom,spmi:qcom,pmk8550@0:rtc@6100/rtc/rtc0/alarmtimer.1.auto/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    '(genfscon sysfs "/devices/platform/soc/soc:goodix_fp/wakeup" (u object_r sysfs_wakeup ((s0) (s0))))',
    # Cross-brand HyperOS 4 read access for vendor audio props, usb power_supply, gpuclk, NFC, and AIDL qspmhal/perf probes
    '(allow system_server_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow system_app_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow platform_app_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow platform_app_33_0 vendor_sysfs_usb_supply (dir (search)))',
    '(allow platform_app_33_0 vendor_sysfs_usb_supply (file (read getattr open)))',
    '(allow system_app_33_0 vendor_sysfs_kgsl_gpuclk (file (read getattr open)))',
    '(allow nfc_33_0 hal_nfc_service_33_0 (service_manager (find)))',
    '(allow nfc_33_0 vendor_turbosched_prop (file (read getattr map open)))',
    '(type vendor_hal_qspmhal_service)',
    '(roletype object_r vendor_hal_qspmhal_service)',
    '(typeattributeset service_manager_type (vendor_hal_qspmhal_service))',
    '(allow system_server_33_0 vendor_hal_qspmhal_service (service_manager (find)))',
    '(type vendor_hal_perf_service)',
    '(roletype object_r vendor_hal_perf_service)',
    '(typeattributeset service_manager_type (vendor_hal_perf_service))',
    '(allow nfc_33_0 vendor_hal_perf_service (service_manager (find)))',
    '(allow system_server_33_0 vendor_hal_perf_service (service_manager (find)))',
]
with open(cil_path, "r", encoding="utf-8") as f:
    existing = f.read()
to_add = [r for r in rules if r not in existing]
if to_add:
    with open(cil_path, "a", encoding="utf-8") as f:
        if not existing.endswith("\n"):
            f.write("\n")
        for r in to_add:
            f.write(r + "\n")
print(f"Verified vendor_sepolicy.cil: +{len(to_add)} mainline pmic_glink & Android 17 netlink_xperm entries.")
PYEOF

# Disable redundant/incompatible services:
# - vendor.qrtr-ns (Linux 6.18 runs in-kernel QRTR nameserver)
# - iorapd (requires Xiaomi OOT /dev/iorap_dev absent on mainline 6.18)
# - millet_monitor (requires Xiaomi OOT NETLINK_MILLET absent on mainline 6.18)
# - nfc_hal_service (ST NFC HAL; m2392 uses NXP nqnfc_2_0_hal_service)
python3 - "$VENDOR/etc/init/hw/init.qcom.rc" "$SYSEXT/etc/init/init.launch_boost.rc" "$SYSEXT/etc/init/init.milletmonitor.rc" "$VENDOR/etc/init/android.hardware.nfc@1.2-service-st.rc" <<'PYEOF'
import sys

def disable_service(path, svc_name):
    with open(path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    out = []
    in_svc = False
    already = False
    found = False
    for line in lines:
        stripped = line.strip()
        if stripped.startswith(f"service {svc_name} "):
            in_svc = True
            found = True
            already = False
            out.append(line)
            continue
        if in_svc:
            if stripped == "disabled":
                already = True
            elif stripped.startswith("onrestart "):
                indent = line[: len(line) - len(line.lstrip())]
                out.append(f"{indent}# disabled: {stripped}\n")
                continue
            elif stripped == "" or (not line.startswith((" ", "\t")) and not stripped.startswith("#")):
                if not already:
                    out.append("    disabled\n")
                in_svc = False
        if stripped == f"start {svc_name}":
            indent = line[: len(line) - len(line.lstrip())]
            out.append(f"{indent}# disabled: {stripped}\n")
            continue
        out.append(line)
    if in_svc and not already:
        out.append("    disabled\n")
    assert found, f"Service {svc_name} not found in {path}"
    with open(path, "w", encoding="utf-8") as f:
        f.writelines(out)
    print(f"Disabled service {svc_name} in {path}.")

disable_service(sys.argv[1], "vendor.qrtr-ns")
disable_service(sys.argv[2], "iorapd")
disable_service(sys.argv[3], "millet_monitor")
disable_service(sys.argv[4], "nfc_hal_service")
PYEOF

# Comment out SM8750-specific tango / vkpipelinecache / cust_erofs / ST-NFC props
sed -i -E 's/^(tango\.(enabled|debug|pretrans[^=]*)=)/# \1/' "$SYS_BP"
sed -i -E 's/^(ro\.nfc\.st\.oldFW=)/# \1/' "$SYS_BP" "$PROD_BP"
sed -i -E 's/^(persist\.sys\.powmillet\.enable=)/# \1/' "$PROD_BP"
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
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/displayconfig" vendor_configs_file 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/displayconfig/display_port_131.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "overlay/Meizu20InfBiometricOverlay.apk" vendor_overlay_file 0644

for part in system system_ext product vendor odm; do
  img="$OUT_PARTS/${part}.img"
  ts_var="TS_${part^^}"
  part_ts="${!ts_var:-$TS}"
  echo "  packing $part.img (T=$part_ts) ..."
  "$MKFS_EROFS" -zlz4hc,0 -T "$part_ts" \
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
