#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="$(cd "$HERE/../.." && pwd)"

# Old callers may identify the donor solely by HAOTIAN_FS / HAOTIAN_IMG.
if [[ -z ${DONOR:-} && -z ${DONOR_FS:-} && -z ${DONOR_IMG:-} && -n ${HAOTIAN_FS:-}${HAOTIAN_IMG:-} ]]; then
  DONOR=haotian
fi
DONOR="${DONOR:-pudding}"
FLYME_FS="$WS/work/flyme12.5.1/fs"
FLYME_IMG="$WS/work/flyme12.5.1/images"
STOCK_EROFS="$HERE/stock_erofs"
KDIST="${KDIST:-}"

WORK_BUILD="${WORK_BUILD:-$HERE/work_build}"
OUT="${OUT:-$HERE/out}"
OUT_PARTS="$OUT/partitions"

INCLUDE_SU_MANAGER="${INCLUDE_SU_MANAGER:-auto}"
SU_MANAGER_APK="${SU_MANAGER_APK:-$WS/work/downloads/sukisu_nova/SukiSU_Nova_v3.0.0_35000-arm64-v8a-release.apk}"
SU_MANAGER_PKG="${SU_MANAGER_PKG:-com.sukisu.nova}"
SU_MANAGER_NAME="${SU_MANAGER_NAME:-${SU_MANAGER_PKG}-1}"
# Pre-bundled KSU modules are opt-in (default 0 for clean standard production builds).
INCLUDE_KSU_MODULES="${INCLUDE_KSU_MODULES:-0}"
KSU_MODULE_DIR="${KSU_MODULE_DIR:-$WS/work/pixelos17_port/inputs/ksu}"
KEYBOX_XML="${KEYBOX_XML:-$WS/work/keybox/keybox.nocmt.xml}"
INCLUDE_AMBIENT_STREAMING="${INCLUDE_AMBIENT_STREAMING:-1}"
AMBIENT_STREAMING_DIR="${AMBIENT_STREAMING_DIR:-$WS/work/pixelos17_port/inputs/ambient_streaming}"
ENABLE_BUILTIN_PIF="${ENABLE_BUILTIN_PIF:-1}"
ENABLE_EARLY_ADB="${ENABLE_EARLY_ADB:-0}"
ENABLE_MILLET="${ENABLE_MILLET:-1}"
M2392_IDLE_AOD="${M2392_IDLE_AOD:-0}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --profile)
      [ "$#" -ge 2 ] || { echo "ERROR: --profile requires an argument (prod | dev)" >&2; exit 2; }
      case "$2" in
        prod) ENABLE_EARLY_ADB=0 ;;
        dev)  ENABLE_EARLY_ADB=1 ;;
        *)    echo "ERROR: invalid --profile '$2' (expected: prod | dev)" >&2; exit 2 ;;
      esac
      shift 2
      ;;
    --millet)
      ENABLE_MILLET=1
      shift
      ;;
    --no-millet)
      ENABLE_MILLET=0
      shift
      ;;
    --with-ksu-modules)
      INCLUDE_KSU_MODULES=1
      shift
      ;;
    --no-ksu-modules)
      INCLUDE_KSU_MODULES=0
      shift
      ;;
    --with-ambient-streaming)
      INCLUDE_AMBIENT_STREAMING=1
      shift
      ;;
    --no-ambient-streaming)
      INCLUDE_AMBIENT_STREAMING=0
      shift
      ;;
    --with-pif)
      ENABLE_BUILTIN_PIF=1
      shift
      ;;
    --no-pif)
      ENABLE_BUILTIN_PIF=0
      shift
      ;;
    --idle-aod)
      M2392_IDLE_AOD=1
      shift
      ;;
    --no-idle-aod)
      M2392_IDLE_AOD=0
      shift
      ;;
    --donor)
      [ "$#" -ge 2 ] || { echo "ERROR: --donor requires an argument (e.g. haotian | pudding)" >&2; exit 2; }
      DONOR="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $(basename "$0") [--donor pudding|haotian] [--profile prod|dev] [--millet|--no-millet] [--idle-aod|--no-idle-aod] [--with-ksu-modules|--no-ksu-modules] [--with-ambient-streaming|--no-ambient-streaming] [--with-pif|--no-pif]"
      echo "Default donor: pudding (OS4.0.8.0.XPCCNXM); --donor haotian selects the legacy donor."
      exit 0
      ;;
    *)
      echo "ERROR: unknown option: $1" >&2
      exit 2
      ;;
  esac
done

DEV_DIR="$HERE/devices/meizu20Inf"
FIXES="$HERE/fixes"
EROFS_CFG="$HERE/lib/erofs_config.py"

EXTRACT_EROFS="$WS/work/ref/hyperos_oneplus/bin/Linux/x86_64/extract.erofs"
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
case "$DONOR" in
  pudding) ;;
  haotian)
    DONOR_FS="${DONOR_FS:-${HAOTIAN_FS:-}}"
    DONOR_IMG="${DONOR_IMG:-${HAOTIAN_IMG:-}}"
    ;;
  *) echo "ERROR: invalid donor: $DONOR" >&2; exit 2 ;;
esac
DONOR_FS="${DONOR_FS:-$WS/work/${DONOR}_os4/fs}"
DONOR_IMG="${DONOR_IMG:-$WS/work/${DONOR}_os4/images}"
[ -d "$DONOR_FS/system" ] || { echo "ERROR: missing donor fs at $DONOR_FS" >&2; exit 1; }
[ -f "$DONOR_IMG/init_boot.img" ] || { echo "ERROR: missing donor init_boot.img at $DONOR_IMG/init_boot.img" >&2; exit 1; }

# Fail before cleaning output directories on an incompatible pudding input.
if [[ $DONOR == pudding ]]; then
  grep -Fxq 'ro.mi.os.version.incremental=OS4.0.8.0.XPCCNXM' "$DONOR_FS/mi_ext/etc/build.prop" || {
    echo "ERROR: unsupported pudding release (expected OS4.0.8.0.XPCCNXM)" >&2; exit 1
  }
  test -f "$DEV_DIR/game_dock/patch_game_rotation.py"
  if [[ -z $KDIST ]]; then
    if [[ $ENABLE_EARLY_ADB == 0 ]]; then
      KDIST="$WS/work/build_k618_root_pudding_prod/dist"
      [[ -d $KDIST ]] || KDIST="$WS/work/build_k618_root_20261214/dist"
    elif [[ -d $WS/work/build_k618_root_pudding_dev/dist ]]; then
      KDIST="$WS/work/build_k618_root_pudding_dev/dist"
    fi
  fi
fi
KDIST="${KDIST:-$WS/work/build_k618/dist}"
if [[ $INCLUDE_SU_MANAGER == auto ]]; then
  INCLUDE_SU_MANAGER=0
  if [[ $DONOR == pudding && -f $KDIST/variant.txt ]] && grep -Fxq VARIANT=root "$KDIST/variant.txt"; then
    INCLUDE_SU_MANAGER=1
  fi
fi
if [[ $DONOR == pudding && $ENABLE_EARLY_ADB == 0 ]]; then
  grep -Fxq 'SERIAL_CONSOLE=0' "$KDIST/variant.txt" || {
    echo 'ERROR: production requires a verified --no-console kernel dist' >&2; exit 1
  }
fi
for img in system_dlkm vendor_dlkm; do
  [[ -s $KDIST/$img.img ]] || { echo "ERROR: missing $KDIST/$img.img" >&2; exit 1; }
done

TS="${PORT_TIMESTAMP:-$(date +%s)}"
OS_VERSION="17.0.0"
if [ -z "${OS_PATCH_LEVEL:-}" ]; then
  _donor_patch="$(grep -m1 '^ro\.build\.version\.security_patch=' "$DONOR_FS/product/etc/build.prop" "$DONOR_FS/system/system/build.prop" 2>/dev/null | head -n1 | cut -d= -f2 | cut -d- -f1,2 || true)"
  OS_PATCH_LEVEL="${_donor_patch:-2026-10}"
fi
echo "Donor: $DONOR ($DONOR_FS), OS_PATCH_LEVEL=$OS_PATCH_LEVEL"

echo "=== [1/8] Staging fresh working tree under work_build ==="
if [ -d "$WORK_BUILD" ]; then
  chmod -R u+w "$WORK_BUILD" || true
  rm -rf "$WORK_BUILD"
fi
rm -rf "$OUT"
mkdir -p "$WORK_BUILD/config" "$OUT_PARTS"

for part in system system_ext product; do
  echo "  copying $DONOR $part ..."
  cp -a "$DONOR_FS/$part" "$WORK_BUILD/$part"
  cp -f "$DONOR_FS/config/${part}_fs_config" "$WORK_BUILD/config/"
  cp -f "$DONOR_FS/config/${part}_file_contexts" "$WORK_BUILD/config/"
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
if [ -d "$DONOR_FS/mi_ext/product" ]; then
  cp -a "$DONOR_FS/mi_ext/product/." "$PRODUCT/"
fi
# Pudding resolves SIM features via the original mi_ext path, not /product.
# Expose only the configuration directory, never the entire product tree.
if [[ $DONOR == pudding ]]; then
  for config in device_features.xml cust_features.xml cust_sim_features.xml; do
    test -s "$PRODUCT/etc/cust_features/$config" || { echo "Missing carrier file: $config" >&2; exit 1; }
  done
  cust_path="$WORK_BUILD/system/mi_ext/product/etc/cust_features"
  mkdir -p "$(dirname "$cust_path")"
  if [[ -e $cust_path || -L $cust_path ]]; then
    [[ -L $cust_path && $(readlink "$cust_path") == /product/etc/cust_features ]] || {
      echo "Conflicting mi_ext path: $cust_path" >&2; exit 1
    }
  else
    ln -s /product/etc/cust_features "$cust_path"
  fi
fi
if [ -d "$PRODUCT/ai/taiyi" ]; then
  # AIService (Taiyi) hardcodes /mi_ext/product/ai/taiyi when scanning prebuilt
  # configs/models/plugins. Expose ai/taiyi under /mi_ext/product (not all
  # of /product) to avoid duplicate APK/overlay scans.
  mkdir -p "$WORK_BUILD/system/mi_ext/product/ai"
  ln -sfn /product/ai/taiyi "$WORK_BUILD/system/mi_ext/product/ai/taiyi"
  # Newer donors (haotian SM8750 -> Hexagon V79, pudding SM8850 -> Hexagon V81)
  # ship non-V73 QNN plugins, whereas m2392 (SM8550) has Hexagon V73 CDSP.
  # Swap in matching QNN HTP V73 libs from system_ext/lib64/litert while leaving
  # the signed plugin APK and taiyi_hash.json untouched.
  LITERT_DIR="$SYSEXT/lib64/litert"
  for QNN_TAIYI in "$PRODUCT"/ai/taiyi/plugin/qcom_qnn_*/*/*.taiyi; do
    [ -f "$QNN_TAIYI" ] || continue
    [ -f "$LITERT_DIR/libQnnHtpV73Skel.so" ] || continue
    python3 - "$QNN_TAIYI" "$LITERT_DIR" <<'PYEOF'
import os, sys, zipfile
taiyi_path, litert_dir = sys.argv[1], sys.argv[2]
base_map = {
    "lib/arm64-v8a/libQnnHtp.so": os.path.join(litert_dir, "libQnnHtp.so"),
    "lib/arm64-v8a/libQnnSystem.so": os.path.join(litert_dir, "libQnnSystem.so"),
    "lib/arm64-v8a/libQnnHtpV73Stub.so": os.path.join(litert_dir, "libQnnHtpV73Stub.so"),
    "lib/arm64-v8a/libQnnHtpV73Skel.so": os.path.join(litert_dir, "libQnnHtpV73Skel.so"),
}
drop_entries = {"lib/arm64-v8a/libQnnHtpV79Skel.so", "lib/arm64-v8a/libQnnHtpV81Skel.so"}
optional_stubs = {
    "lib/arm64-v8a/libQnnHtpV79Stub.so": os.path.join(litert_dir, "libQnnHtpV79Stub.so"),
    "lib/arm64-v8a/libQnnHtpV81Stub.so": os.path.join(litert_dir, "libQnnHtpV81Stub.so"),
}
for dst, src in base_map.items():
    assert os.path.isfile(src), f"Missing SM8550 QNN lib: {src}"
tmp_path = taiyi_path + ".tmp"
written = set()
with zipfile.ZipFile(taiyi_path, "r") as zin, zipfile.ZipFile(tmp_path, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    names = {item.filename for item in zin.infolist()}
    replace_map = dict(base_map)
    for dst, src in optional_stubs.items():
        if dst in names and os.path.isfile(src):
            replace_map[dst] = src
    for item in zin.infolist():
        if item.filename in drop_entries:
            continue
        if item.filename in replace_map:
            zout.write(replace_map[item.filename], item.filename)
            written.add(item.filename)
        else:
            zout.writestr(item, zin.read(item.filename))
            written.add(item.filename)
    for dst, src in replace_map.items():
        if dst not in written:
            zout.write(src, dst)
os.replace(tmp_path, taiyi_path)
print(f"Patched {os.path.basename(taiyi_path)} with SM8550 Hexagon V73 QNN libs.")
PYEOF
  done
fi
if [ -d "$DONOR_FS/mi_ext/system" ]; then
  cp -a "$DONOR_FS/mi_ext/system/." "$SYS/"
fi
if [ -f "$DONOR_FS/mi_ext/etc/build.prop" ]; then
  python3 - "$DONOR_FS/mi_ext/etc/build.prop" "$PROD_BP" "$SYS_BP" <<'PYEOF'
import sys
src, prod_bp, sys_bp = sys.argv[1:]
lines = []
with open(src, "r", encoding="utf-8") as f:
    for line in f:
        if line.startswith(("ro.vendor.build.ab_ota_partitions=", "ro.vendor.nfc.reader_only=")):
            continue
        if line.startswith("ro.product.mod_device="):
            line = "ro.product.mod_device=meizu20Inf\n"
        lines.append(line)
block = "\n# Folded from mi_ext/etc/build.prop\n" + "".join(lines)
for dst in (prod_bp, sys_bp):
    with open(dst, "a", encoding="utf-8") as f:
        f.write(block)
PYEOF
fi
if [ -f "$DONOR_FS/mi_product/etc/build.prop" ]; then
  {
    printf "\n# Folded from mi_product/etc/build.prop\n"
    cat "$DONOR_FS/mi_product/etc/build.prop"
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
# Keep Flyme 12.5.1 stock A2DP hardware offload (kernel SLIMbus qcom-ngd-ctrl
# fixes QTI ADSP PUSH/PULL protocol + FL bit so offload streams play cleanly).
grep -qxF 'persist.bluetooth.a2dp_offload.disabled=false' "$VENDOR_BP"

# Patch Flyme audio.primary.kalama.so XjAudioDevice constructor so non-flyme
# ro.build.user ("builder") does not trigger cts_on/MMITest fallback (which
# breaks USB-C audio with ACDB Error[19] and downgrades speaker tuning).
python3 "$HERE/lib/patch_audio_hal_xj.py" \
  "$VENDOR/lib64/hw/audio.primary.kalama.so" \
  "$VENDOR/lib/hw/audio.primary.kalama.so"

# Strip unsupported QTI audio-coupled haptics mixPort ("haptics output" /
# AUDIO_CHANNEL_OUT_STEREO_HAPTIC_A) from vendor audio policy configs.
# m2392 uses a dedicated I2C linear motor rather than CODEC_DMA-LPAIF_RXTX-RX-6;
# libar-pal.so aborts (SIGABRT) in SessionAlsaUtils::open whenever GMS/system
# opens a haptic-coupled track, triggering ADSP NOC_error crash loops and audio loss.
python3 - "$VENDOR/etc/audio/sku_kalama/audio_policy_configuration.xml" \
          "$VENDOR/etc/audio/sku_kalama_qssi/audio_policy_configuration.xml" <<'PYEOF'
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

mixport_re = re.compile(r'[ \t]*<mixPort\s+name="haptics output"[^>]*>.*?</mixPort>\r?\n?', re.DOTALL)
for arg in sys.argv[1:]:
    path = Path(arg)
    text = path.read_text()
    new_text, n = mixport_re.subn("", text)
    assert n == 1, f"Expected 1 haptics output mixPort in {path}, removed {n}"
    new_text = new_text.replace(",haptics output", "").replace("haptics output,", "")
    assert "haptics output" not in new_text and "STEREO_HAPTIC" not in new_text, f"Residual haptics output in {path}"
    ET.fromstring(new_text)
    path.write_text(new_text)
    print(f"Stripped unsupported haptics output mixPort from {path}")
PYEOF

# Enable Super XiaoAI (com.miui.voicetrigger) hardware voice wakeup on m2392:
# 1) Patch libar-pal.so so SVAInterface::GenerateCallbackEvent retains the FTRT
#    keyword audio buffer when VoiceTrigger uses standard RecognitionConfig(data=null).
# 2) Register Xiaomi VoiceTrigger UUID (61696d69-30f2-11e6-b0ac-40a8f03d3f1b) as a
#    PDK6-only QC_VOICE_UI stream_config in resourcemanager_kalama_qrd.xml and disable
#    Flyme's leftover enable_debug_dumps="true" (which otherwise writes *.bin dumps to
#    /data/vendor/audio/ on every wakeup).
# 3) Install the Kalama (SM8550, EAI2 v2.12) Stage-1 model to /odm/etc/XiaoAiTongXueMi.udm.
python3 "$HERE/lib/patch_pal_st_lab.py" "$VENDOR/lib64/libar-pal.so"
python3 - "$VENDOR/etc/audio/sku_kalama/resourcemanager_kalama_qrd.xml" <<'PYEOF'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")

# Disable debug PCM dumps to /data/vendor/audio/{dsp_output,lab_reading,det_event}_*.bin
text = text.replace('<param enable_debug_dumps="true" />', '<param enable_debug_dumps="false" />')
assert '<param enable_debug_dumps="false" />' in text, f"Missing enable_debug_dumps in {path}"

xiaomi_uuid = "61696d69-30f2-11e6-b0ac-40a8f03d3f1b"
if xiaomi_uuid not in text:
    anchor = "            <!-- Hotword Voice UI-->"
    assert anchor in text, f"Missing Hotword Voice UI anchor in {path}"
    xiaomi_block = """            <!-- Xiaomi VoiceTrigger (Super XiaoAI) Voice UI -->
            <stream_config>
                <name>QC_VOICE_UI</name>
                <param vendor_uuid="61696d69-30f2-11e6-b0ac-40a8f03d3f1b" />
                <param merge_first_stage_sound_models="false" />
                <!--For now total 3 engines are supported, if more engine instances are needed,-->
                <!-- do update acdb and usecaseKvManager.xml files by adding more instances    -->
                <param pdk_first_stage_max_engine_count="3"/>
                <!-- Profile specific data which the algorithm can support -->
                <param capture_keyword="2000" /> <!-- Default history buffer length -->
                <param client_capture_read_delay="2000" /> <!-- reserved buffer duration for rt data -->
                <param pre_roll_duration="500" /> <!-- Default preroll duration -->
                <!-- durations in us -->
                <param kw_start_tolerance="360000" />
                <param kw_end_tolerance="240000" />
                <param data_before_kw_start="360000" />
                <param data_after_kw_end="480000" />
                <param sample_rate="16000" />
                <param bit_width="16" />
                <!-- Module output channels -->
                <param out_channels="1" />
                <operating_modes>
                    <low_power capture_profile_handset="DUAL_MIC_16KHZ_16BIT_FFNS" capture_profile_headset="SINGLE_MIC_16KHZ_16BIT_HEADSET_RAW_LPI" />
                    <high_performance capture_profile_handset="DUAL_MIC_16KHZ_16BIT_FFECNS" capture_profile_headset="SINGLE_MIC_16KHZ_16BIT_HEADSET_FFECNS" />
                    <high_performance_and_charging capture_profile_handset="DUAL_MIC_16KHZ_16BIT_FFECNS" capture_profile_headset="SINGLE_MIC_16KHZ_16BIT_HEADSET_FFECNS" />
                </operating_modes>
                <sound_model_info>
                    <first_stage_module_params>
                        <param module_type="PDK" />
                        <param load_sound_model_ids="0xC0000008, 0x0800124E" />
                        <param unload_sound_model_ids="0xC0000008, 0x08001250" />
                        <param wakeup_config_ids="0xC0000008, 0x08001049" />
                        <param buffering_config_ids="0xC0000008, 0x0800124F" />
                        <param engine_reset_ids="0xC0000008, 0x08001051" />
                    </first_stage_module_params>
                    <arm_ss_module_params>
                        <!-- Options are "KEYWORD_DETECTION", "USER_VERIFICATION", "CUSTOM_DETECTION" -->
                        <param sm_detection_type= "KEYWORD_DETECTION" />
                        <param sm_id="0x2" />
                        <param module_lib="libcapiv2svacnnvendor.so" />
                        <param sample_rate="16000" />
                        <param bit_width="16" />
                        <param channel_count="1" />
                    </arm_ss_module_params>
                    <arm_ss_module_params>
                        <param sm_detection_type= "USER_VERIFICATION" />
                        <param sm_id="0x4" />
                        <param module_lib="libcapiv2uvvendor.so" />
                        <param sample_rate="16000" />
                        <param bit_width="16" />
                        <param channel_count="1" />
                    </arm_ss_module_params>
                    <arm_ss_module_params>
                        <param sm_detection_type= "KEYWORD_DETECTION" />
                        <param sm_id="0x8" />
                        <param module_lib="libcapiv2svarnnvendor.so" />
                        <param sample_rate="16000" />
                        <param bit_width="16" />
                        <param channel_count="1" />
                    </arm_ss_module_params>
                    <arm_ss_module_params>
                        <param sm_detection_type= "KEYWORD_DETECTION" />
                        <param sm_id="0x40" />
                        <param module_lib="libcapiv2udk7vendor.so" />
                        <param sample_rate="16000" />
                        <param bit_width="16" />
                        <param channel_count="1" />
                    </arm_ss_module_params>
                </sound_model_info>
            </stream_config>
"""
    text = text.replace(anchor, xiaomi_block + anchor, 1)

ET.fromstring(text)
path.write_text(text, encoding="utf-8")
print(f"Patched SoundTrigger QC_VOICE_UI (Xiaomi PDK6) and disabled debug dumps in {path}")
PYEOF
install -m 0644 "$DEV_DIR/soundtrigger/XiaoAiTongXueMi.udm" "$ODM/etc/XiaoAiTongXueMi.udm"

# QCRIL reads poweron_opt from its database. Apply the same migration to the
# seed for clean installs and ship it for devices that keep /data/vendor/radio.
QCRIL_DB_DIR="$VENDOR/etc/qcril_database"
QCRIL_SMS_SQL="$QCRIL_DB_DIR/upgrade/config/13.0_config.sql"
install -m 0644 "$FIXES/13.0_config.sql" "$QCRIL_SMS_SQL"
python3 - "$QCRIL_DB_DIR/qcrilNr.db" "$QCRIL_SMS_SQL" <<'PYEOF'
from pathlib import Path
import sqlite3
import sys

with sqlite3.connect(Path(sys.argv[1]).resolve().as_uri() + "?mode=rw", uri=True) as db:
    version = db.execute("SELECT def_val FROM qcril_properties_table WHERE property='qcrildb_version'").fetchone()
    if version != ("12.0",):
        raise SystemExit(f"Unexpected Flyme QCRIL database version: {version}")
    db.executescript(Path(sys.argv[2]).read_text())
    setting = db.execute("SELECT value FROM qcril_properties_table WHERE property='persist.vendor.radio.poweron_opt'").fetchone()
    if setting != ("0",):
        raise SystemExit("QCRIL SMS power optimization setting was not applied")
PYEOF

rm -rf \
  "$SYSEXT/priv-app/qcrilmsgtunnel" \
  "$PRODUCT/priv-app/MiuiCamera" \
  "$PRODUCT/priv-app/MIUIFindDeviceCN" \
  "$PRODUCT/app/MITSMClient" \
  "$PRODUCT/app/UPTsmService" \
  "$PRODUCT/app/MINextpay" \
  "$PRODUCT/app/SoterService" \
  "$PRODUCT/etc/permissions/cn.google.services.xml" \
  "$PRODUCT/etc/device_features/haotian.xml" \
  "$PRODUCT/etc/device_features/${DONOR}.xml" \
  "$PRODUCT/etc/displayconfig/display_id_"*.xml \
  "$SYSEXT/etc/permissions/com.nxp.nfc.xml" \
  "$SYSEXT/framework/com.nxp.nfc.jar" \
  "$SYSEXT/framework/com.nxp.nfc.jar.fsv_meta" \
  "$SYSEXT/framework/oat/arm/com.nxp.nfc."* \
  "$SYSEXT/framework/oat/arm64/com.nxp.nfc."* \
  "$SYSEXT/framework/com.nxp.nfc.nq.jar.fsv_meta" \
  "$SYSEXT/framework/oat/arm/com.nxp.nfc.nq."* \
  "$SYSEXT/framework/oat/arm64/com.nxp.nfc.nq."*

mkdir -p "$PRODUCT/app/MIUIFindDeviceCN" "$PRODUCT/app/MiuiCameraParallelStub" "$PRODUCT/etc/device_features" "$PRODUCT/etc/displayconfig" "$PRODUCT/etc/sysconfig" "$VENDOR/etc/displayconfig" "$VENDOR/overlay"
if [ ! -f "$DEV_DIR/finddevice_stub/MIUIFindDeviceCN.apk" ] || \
   [ -n "$(find "$DEV_DIR/finddevice_stub/src" "$DEV_DIR/finddevice_stub/AndroidManifest.xml" -newer "$DEV_DIR/finddevice_stub/MIUIFindDeviceCN.apk" 2>/dev/null)" ]; then
  bash "$DEV_DIR/finddevice_stub/build.sh"
fi
cp -f "$DEV_DIR/finddevice_stub/MIUIFindDeviceCN.apk" "$PRODUCT/app/MIUIFindDeviceCN/MIUIFindDeviceCN.apk"
chmod 0755 "$PRODUCT/app/MIUIFindDeviceCN"
chmod 0644 "$PRODUCT/app/MIUIFindDeviceCN/MIUIFindDeviceCN.apk"
# HyperOS 4 MIUIGallery (libapp_gallery.so) unconditionally accesses
# content://com.xiaomi.camera.parallelservice.provider.SpecialTypesProvider/processing
# and aborts via Rust Result::unwrap() when stock MiuiCamera is removed.
if [ ! -f "$DEV_DIR/camera_parallel_stub/MiuiCameraParallelStub.apk" ] || \
   [ -n "$(find "$DEV_DIR/camera_parallel_stub/src" "$DEV_DIR/camera_parallel_stub/res" "$DEV_DIR/camera_parallel_stub/AndroidManifest.xml" -newer "$DEV_DIR/camera_parallel_stub/MiuiCameraParallelStub.apk" 2>/dev/null)" ]; then
  bash "$DEV_DIR/camera_parallel_stub/build.sh"
fi
cp -f "$DEV_DIR/camera_parallel_stub/MiuiCameraParallelStub.apk" "$PRODUCT/app/MiuiCameraParallelStub/MiuiCameraParallelStub.apk"
chmod 0755 "$PRODUCT/app/MiuiCameraParallelStub"
chmod 0644 "$PRODUCT/app/MiuiCameraParallelStub/MiuiCameraParallelStub.apk"
cp -f "$FIXES/m2392_disable_finddevice.xml" "$PRODUCT/etc/sysconfig/m2392_disable_finddevice.xml"
chmod 0644 "$PRODUCT/etc/sysconfig/m2392_disable_finddevice.xml"
cp -f "$DEV_DIR/device_features.xml" "$PRODUCT/etc/device_features/meizu20Inf.xml"
cp -f "$DEV_DIR/displayconfig/display_id_4630946425541686403.xml" \
      "$PRODUCT/etc/displayconfig/display_id_4630946425541686403.xml"
cp -f "$DEV_DIR/displayconfig/display_id_4630946425541686403_pvt.xml" \
      "$PRODUCT/etc/displayconfig/display_id_4630946425541686403_pvt.xml"
cp -f "$DEV_DIR/displayconfig/display_id_4630946425541686403.xml" \
      "$VENDOR/etc/displayconfig/display_port_131.xml"
cp -f "$DEV_DIR/displayconfig/display_id_4630946425541686403_pvt.xml" \
      "$VENDOR/etc/displayconfig/display_port_131_pvt.xml"
cp -f "$DEV_DIR/biometric_overlay/Meizu20InfBiometricOverlay.apk" \
      "$VENDOR/overlay/Meizu20InfBiometricOverlay.apk"

# Align display cutout, status bar height/padding, and HyperIsland vertical center with
# physical m2392 punch-hole camera (1368x3192 @ 560dpi: circle center y=65px, y=28..102px).
# Placed in /product/overlay (highest partition precedence per partition_order.xml, priority=2000).
mkdir -p "$PRODUCT/overlay"
if [ ! -f "$DEV_DIR/display_overlay/Meizu20InfDisplayFrameworkOverlay.apk" ] || \
   [ ! -f "$DEV_DIR/display_overlay/Meizu20InfDisplayMiuiOverlay.apk" ] || \
   [ ! -f "$DEV_DIR/display_overlay/Meizu20InfDisplaySystemUIOverlay.apk" ] || \
   [ ! -f "$DEV_DIR/display_overlay/Meizu20InfDisplayPluginOverlay.apk" ] || \
   [ -n "$(find "$DEV_DIR/display_overlay/Meizu20InfDisplayFrameworkOverlay" \
                "$DEV_DIR/display_overlay/Meizu20InfDisplayMiuiOverlay" \
                "$DEV_DIR/display_overlay/Meizu20InfDisplaySystemUIOverlay" \
                "$DEV_DIR/display_overlay/Meizu20InfDisplayPluginOverlay" \
                -type f -newer "$DEV_DIR/display_overlay/Meizu20InfDisplayMiuiOverlay.apk" 2>/dev/null)" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/display_overlay/build.sh"
fi
for ovl in Meizu20InfDisplayFrameworkOverlay.apk Meizu20InfDisplaySystemUIOverlay.apk Meizu20InfDisplayPluginOverlay.apk; do
  cp -f "$DEV_DIR/display_overlay/$ovl" "$PRODUCT/overlay/$ovl"
  chmod 0644 "$PRODUCT/overlay/$ovl"
done

# Static RRO for com.miui.misound: override only effect_selector_titles/values arrays
# (never res/xml, avoiding cross-package 0x7f string ID gibberish) to expose only
# Dolby Atmos (+ Original on headsets) and hide the unused MiSound/Harman Kardon placeholders.
if [ ! -f "$DEV_DIR/misound_overlay/Meizu20InfMiSoundOverlay.apk" ] || \
   [ -n "$(find "$DEV_DIR/misound_overlay/Meizu20InfMiSoundOverlay" \
                -type f -newer "$DEV_DIR/misound_overlay/Meizu20InfMiSoundOverlay.apk" 2>/dev/null)" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/misound_overlay/build.sh"
fi
cp -f "$DEV_DIR/misound_overlay/Meizu20InfMiSoundOverlay.apk" "$PRODUCT/overlay/Meizu20InfMiSoundOverlay.apk"
chmod 0644 "$PRODUCT/overlay/Meizu20InfMiSoundOverlay.apk"
# libmiui_runtime.so (AssetManagerNative.nativeCreateIdmapsForStaticOverlaysTargetingMiui)
# only preloads a hardcoded whitelist of com.miui.rom overlays into Zygote Resources.getSystem();
# /product/overlay/MiuiDefaultConfigOverlay.apk is LAST in that list (highest stacking order)
# and is absent in haotian_os4, so installing Meizu20InfDisplayMiuiOverlay.apk under that name
# ensures Zygote loads our V1 brightness curve & Full-Screen AOD overrides on top of MiuiFrameworkResOverlay.apk.
cp -f "$DEV_DIR/display_overlay/Meizu20InfDisplayMiuiOverlay.apk" "$PRODUCT/overlay/MiuiDefaultConfigOverlay.apk"
chmod 0644 "$PRODUCT/overlay/MiuiDefaultConfigOverlay.apk"

# Scope stock Meizu product identity (ro.product.manufacturer=meizu, etc.) strictly
# inside vendor.qti.camera.provider-service_64 so ArcSoft 3SAT / SuperNight / HDR /
# Bokeh HMAC license verification succeeds while global HyperOS Build.MANUFACTURER stays Xiaomi.
if [ ! -f "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.so" ] || \
   [ "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.c" -nt "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.so" ] || \
   [ "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.map" -nt "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.so" ]; then
  bash "$DEV_DIR/camera_prop_shim/build.sh"
fi
cp -f "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.so" "$VENDOR/lib64/libmeizu_cam_prop.so"
chmod 0644 "$VENDOR/lib64/libmeizu_cam_prop.so"
CAM_PROV_BIN="$VENDOR/bin/hw/vendor.qti.camera.provider-service_64"
if ! readelf -d "$CAM_PROV_BIN" | grep -q '\[libmeizu_cam_prop\.so\]'; then
  patchelf --page-size 4096 --add-needed libmeizu_cam_prop.so "$CAM_PROV_BIN"
  chmod 0755 "$CAM_PROV_BIN"
fi

# Fix NULL-pointer dereference in /vendor/lib64/vd6281_camx.so STALS_Init()
# (ported from PixelOS 17 m2392): when /dev/vd6281 is absent, mainRoutine()
# passes pClient=NULL (x1=0) and STALS_Init() crashes vendor.qti.camera.provider.
# Replace the NOP at 0xa990 (after `cbz x2, 0xa9bc`) with `cbz x1, 0xa9bc`.
python3 - "$VENDOR/lib64/vd6281_camx.so" <<'PYEOF'
from pathlib import Path
import sys
p = Path(sys.argv[1])
data = bytearray(p.read_bytes())
assert len(data) > 0xa994, f"Unexpected {p} size: {len(data)}"
assert bytes(data[0xa98c:0xa990]) == b"\x82\x01\x00\xb4", f"Unexpected insn at 0xa98c in {p}"
if bytes(data[0xa990:0xa994]) != b"\x61\x01\x00\xb4":
    assert bytes(data[0xa990:0xa994]) == b"\x1f\x20\x03\xd5", f"Unexpected insn at 0xa990 in {p}"
    data[0xa990:0xa994] = b"\x61\x01\x00\xb4"
    p.write_bytes(bytes(data))
    print(f"Patched {p}: STALS_Init() NULL pClient guard.")
else:
    print(f"Already patched {p}: STALS_Init() NULL pClient guard.")
PYEOF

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

# Optional SU Manager preinstall into /product/data-app (auto-installed into /data/app on first boot,
# required so SukiSU Nova throne_tracker recognizes the manager under /data/app and user can upgrade/uninstall it).
# Note: HyperOS PreinstallApp copies /product/data-app/<name>/<name>.apk -> /data/app/<name>/base.apk,
# while SukiSU Nova/KernelSU get_pkg_from_apk_path() extracts the package name from "<pkg>-<suffix>" before
# the first '-' in the parent directory of base.apk. Therefore <name> must be "<pkg>-<suffix>" (e.g.
# com.sukisu.nova-1), otherwise first boot fails with "Failed to get package name from apk path".
if [ "$INCLUDE_SU_MANAGER" = "1" ]; then
  [ -f "$SU_MANAGER_APK" ] || { echo "ERROR: INCLUDE_SU_MANAGER=1 but missing APK: $SU_MANAGER_APK" >&2; exit 1; }
  case "$SU_MANAGER_NAME" in
    "${SU_MANAGER_PKG}-"*) ;;
    *)
      echo "ERROR: SU_MANAGER_NAME ('$SU_MANAGER_NAME') must start with '${SU_MANAGER_PKG}-' so /data/app/$SU_MANAGER_NAME/base.apk is parseable by SukiSU Nova throne_tracker." >&2
      exit 1
      ;;
  esac
  echo "  preinstalling $SU_MANAGER_NAME ($SU_MANAGER_PKG) -> /product/data-app/$SU_MANAGER_NAME/$SU_MANAGER_NAME.apk ..."
  mkdir -p "$PRODUCT/data-app/$SU_MANAGER_NAME"
  cp -f "$SU_MANAGER_APK" "$PRODUCT/data-app/$SU_MANAGER_NAME/$SU_MANAGER_NAME.apk"
  chmod 0755 "$PRODUCT/data-app/$SU_MANAGER_NAME"
  chmod 0644 "$PRODUCT/data-app/$SU_MANAGER_NAME/$SU_MANAGER_NAME.apk"
  if [ -f "$PRODUCT/etc/removable_apk_info.xml" ]; then
    python3 - "$PRODUCT/etc/removable_apk_info.xml" "$SU_MANAGER_PKG" "/product/data-app/$SU_MANAGER_NAME/$SU_MANAGER_NAME.apk" <<'PYEOF'
import sys
xml_path, pkg, apk_path = sys.argv[1:]
with open(xml_path, "r", encoding="utf-8") as f:
    txt = f.read()
if f"<item>{pkg}</item>" not in txt:
    marker = '<string-array name="removable_apk_list">'
    idx = txt.index(marker)
    end = txt.index("</string-array>", idx)
    txt = txt[:end] + f"    <item>{pkg}</item>\n" + txt[end:]
if f"<item>{apk_path}</item>" not in txt:
    marker = '<string-array name="removable_apk_path_list">'
    idx = txt.index(marker)
    end = txt.index("</string-array>", idx)
    txt = txt[:end] + f"    <item>{apk_path}</item>\n" + txt[end:]
with open(xml_path, "w", encoding="utf-8") as f:
    f.write(txt)
print(f"Registered {pkg} -> {apk_path} in removable_apk_info.xml")
PYEOF
  fi

  # First-boot self-heal for the "SU manager shows 未安装" window: the SukiSU
  # kernel injects the [ksu_driver] supercall fd into manager processes only at
  # process spawn, and only after throne_tracker has crowned com.sukisu.nova.
  # On a wiped /data the crown lags behind HyperOS PreinstallApp copying this
  # APK into /data/app; a manager launched inside that window stays "未安装"
  # until its process restarts. Ship the one-shot self-heal hook with every
  # manager build (production included: independent of INCLUDE_KSU_MODULES).
  cp -f "$FIXES/m2392-su-manager-selfheal.sh" "$SYS/bin/m2392-su-manager-selfheal.sh"
  cp -f "$FIXES/m2392-su-manager-selfheal.rc" "$SYS/etc/init/m2392-su-manager-selfheal.rc"
  chmod 0755 "$SYS/bin/m2392-su-manager-selfheal.sh"
  chmod 0644 "$SYS/etc/init/m2392-su-manager-selfheal.rc"
fi

# Native Google Cross-Device Services / Nearby / Quick Share / Task Handoff / App Cast
# Built directly into /product (works in both --root and --nonroot builds without any KSU module).
if [ "$INCLUDE_AMBIENT_STREAMING" = "1" ]; then
  [ -f "$AMBIENT_STREAMING_DIR/base.apk" ] || {
    echo "ERROR: INCLUDE_AMBIENT_STREAMING=1 but missing $AMBIENT_STREAMING_DIR/base.apk (pass --no-ambient-streaming to skip)" >&2
    exit 1
  }
  echo "  integrating native Google Cross-Device Services (com.google.ambient.streaming) -> /product ..."
  mkdir -p \
    "$PRODUCT/priv-app/AmbientStreaming" \
    "$PRODUCT/etc/permissions" \
    "$PRODUCT/etc/sysconfig" \
    "$PRODUCT/etc/default-permissions"
  cp -f "$AMBIENT_STREAMING_DIR"/*.apk "$PRODUCT/priv-app/AmbientStreaming/"
  chmod 0755 "$PRODUCT/priv-app/AmbientStreaming"
  chmod 0644 "$PRODUCT/priv-app/AmbientStreaming"/*.apk
  cp -f "$FIXES/privapp-permissions-ambient-streaming.xml" \
        "$PRODUCT/etc/permissions/privapp-permissions-ambient-streaming.xml"
  cp -f "$FIXES/google_cross_device.xml" \
        "$PRODUCT/etc/sysconfig/google_cross_device.xml"
  cp -f "$FIXES/default-permissions-ambient-streaming.xml" \
        "$PRODUCT/etc/default-permissions/default-permissions-ambient-streaming.xml"
  chmod 0644 \
    "$PRODUCT/etc/permissions/privapp-permissions-ambient-streaming.xml" \
    "$PRODUCT/etc/sysconfig/google_cross_device.xml" \
    "$PRODUCT/etc/default-permissions/default-permissions-ambient-streaming.xml"
  if [ -f "$SYSEXT/etc/sysconfig/power-save-conf.xml" ]; then
    python3 - "$SYSEXT/etc/sysconfig/power-save-conf.xml" <<'PYEOF'
import sys
p = sys.argv[1]
entry = '    <allow-in-power-save package="com.google.ambient.streaming"/>\n'
with open(p, "r", encoding="utf-8") as f:
    txt = f.read()
if 'package="com.google.ambient.streaming"' not in txt:
    marker = "</permissions>"
    idx = txt.rindex(marker)
    txt = txt[:idx] + entry + txt[idx:]
    with open(p, "w", encoding="utf-8") as f:
        f.write(txt)
    print(f"Added com.google.ambient.streaming to {p}")
PYEOF
  fi
fi

# Default KSU modules + pre-configured runtime seeds for root builds (INCLUDE_KSU_MODULES=1):
# - Extracts device_faker_gfx's 3 sphal vendor proxy libraries natively into /vendor/lib64/{hw,egl}/
#   so zero OverlayFS mounts are needed for bundled modules.
# - Stages ksud, 7 KSU modules (with HMA-OSS config patched for Duck Detector + Termux), OMK
#   injector/PIF defaults (and optional keybox.xml), plus one-shot first-boot seeder into ROM.
if [ "$INCLUDE_KSU_MODULES" = "1" ]; then
  [ -f "$SU_MANAGER_APK" ] || { echo "ERROR: INCLUDE_KSU_MODULES=1 but missing SU_MANAGER_APK: $SU_MANAGER_APK" >&2; exit 1; }
  for _kz in \
    00_meta_overlayfs.zip \
    01_zygisk_next.zip \
    02_keymint.zip \
    03_hma_oss.zip \
    04_fusehide.zip \
    05_hide_list_loader.zip \
    06_device_faker_gfx.zip; do
    [ -f "$KSU_MODULE_DIR/$_kz" ] || {
      echo "ERROR: INCLUDE_KSU_MODULES=1 but missing $KSU_MODULE_DIR/$_kz" >&2
      exit 1
    }
  done
  echo "  integrating default KSU modules, vendor sphal proxies & first-boot seeder (INCLUDE_KSU_MODULES=1) ..."
  KSU_STAGE="$PRODUCT/etc/m2392_ksu"
  mkdir -p "$KSU_STAGE" "$VENDOR/lib64/hw" "$VENDOR/lib64/egl" "$SYS/bin" "$SYS/etc/init"

  python3 - "$SU_MANAGER_APK" "$KSU_MODULE_DIR" "$KSU_STAGE" "$VENDOR" <<'PYEOF'
import json, os, shutil, sys, zipfile

apk_path, mod_dir, stage_dir, vendor_dir = sys.argv[1:]

# 1. Extract ksud from Manager APK (supports both libksud.so and obfuscated SukiSU Nova lib*.so)
with zipfile.ZipFile(apk_path, "r") as zf:
    ksud_entry = "lib/arm64-v8a/libksud.so"
    if ksud_entry not in zf.namelist():
        cands = [
            info for info in zf.infolist()
            if info.filename.startswith("lib/arm64-v8a/") and info.filename.endswith(".so") and info.file_size > 1_000_000
        ]
        cands.sort(key=lambda i: i.file_size, reverse=True)
        assert cands, f"Could not find ksud binary in {apk_path}"
        ksud_entry = cands[0].filename
    ksud_bytes = zf.read(ksud_entry)
assert ksud_bytes[:4] == b"\x7fELF" and len(ksud_bytes) > 1_000_000, f"Unexpected ksud binary ({ksud_entry}): {len(ksud_bytes)}"
ksud_out = os.path.join(stage_dir, "ksud")
with open(ksud_out, "wb") as f:
    f.write(ksud_bytes)
os.chmod(ksud_out, 0o755)

# 2. Extract device_faker_gfx 3 vendor sphal proxy libs natively into /vendor/lib64/{hw,egl}/
df_zip = os.path.join(mod_dir, "06_device_faker_gfx.zip")
proxies = (
    ("system/vendor/lib64/hw/vulkan.df_proxy.so", "lib64/hw/vulkan.df_proxy.so"),
    ("system/vendor/lib64/egl/libEGL_df_proxy.so", "lib64/egl/libEGL_df_proxy.so"),
    ("system/vendor/lib64/egl/libGLESv2_df_proxy.so", "lib64/egl/libGLESv2_df_proxy.so"),
)
with zipfile.ZipFile(df_zip, "r") as zf:
    for src, rel in proxies:
        dst = os.path.join(vendor_dir, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(dst, "wb") as f:
            f.write(zf.read(src))
        os.chmod(dst, 0o644)

# 3. Copy untouched module zips (00..04, 06)
for zname in (
    "00_meta_overlayfs.zip",
    "01_zygisk_next.zip",
    "02_keymint.zip",
    "03_hma_oss.zip",
    "04_fusehide.zip",
    "06_device_faker_gfx.zip",
):
    dst = os.path.join(stage_dir, zname)
    shutil.copy2(os.path.join(mod_dir, zname), dst)
    os.chmod(dst, 0o644)

# 4. Stage 05_hide_list_loader.zip with cfg/hma.json patched:
#    - Add com.termux to blacklist template "黑"
#    - Switch com.eltavine.duckdetector & com.studio.duckdetector to blacklist "黑"
hma_src = os.path.join(mod_dir, "05_hide_list_loader.zip")
hma_dst = os.path.join(stage_dir, "05_hide_list_loader.zip")
with zipfile.ZipFile(hma_src, "r") as zin, zipfile.ZipFile(hma_dst, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    patched_hma = False
    for item in zin.infolist():
        raw = zin.read(item.filename)
        if item.filename == "cfg/hma.json":
            cfg = json.loads(raw.decode("utf-8"))
            blk = cfg.setdefault("templates", {}).setdefault("黑", {"isWhitelist": False, "appList": []})
            if "com.termux" not in blk["appList"]:
                blk["appList"].append("com.termux")
            scope = cfg.setdefault("scope", {})
            for pkg in ("com.eltavine.duckdetector", "com.studio.duckdetector"):
                entry = scope.get(pkg)
                if entry is not None:
                    entry["useWhitelist"] = False
                    entry["applyTemplates"] = ["黑"]
            raw = json.dumps(cfg, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            patched_hma = True
        zout.writestr(item, raw)
    assert patched_hma, "cfg/hma.json not found in 05_hide_list_loader.zip"
os.chmod(hma_dst, 0o644)
print("Staged ksud, 3 native vendor df_proxy libs, and 7 KSU modules (with patched HMA config).")
PYEOF

  cp -f "$FIXES/omk_injector.toml" "$KSU_STAGE/injector.toml"
  cp -f "$FIXES/omk_pif_fingerprint.json" "$KSU_STAGE/pif_fingerprint.json"
  chmod 0644 "$KSU_STAGE/injector.toml" "$KSU_STAGE/pif_fingerprint.json"
  if [ -f "$KEYBOX_XML" ]; then
    cp -f "$KEYBOX_XML" "$KSU_STAGE/keybox.xml"
    chmod 0644 "$KSU_STAGE/keybox.xml"
    echo "  staged local keybox.xml from $KEYBOX_XML"
  else
    echo "  NOTE: KEYBOX_XML not found at $KEYBOX_XML (skipping built-in keybox seed)"
  fi
  cat > "$KSU_STAGE/build_profile" <<BPEOF
ENABLE_EARLY_ADB=$ENABLE_EARLY_ADB
OS_PATCH_DATE=${OS_PATCH_LEVEL}-01
BPEOF
  chmod 0644 "$KSU_STAGE/build_profile"

  cp -f "$FIXES/m2392-ksu-seed.sh" "$SYS/bin/m2392-ksu-seed.sh"
  cp -f "$FIXES/m2392-ksu-seed.rc" "$SYS/etc/init/m2392-ksu-seed.rc"
  chmod 0755 "$SYS/bin/m2392-ksu-seed.sh"
  chmod 0644 "$SYS/etc/init/m2392-ksu-seed.rc"
fi

# Port Flyme 12.5.1 Wallet & NFC stack (MeizuPay + UPTsmService + SmartCard + MzAccount + MzPay + eID)
# keeping HyperOS 4 Android 17 NQNfcNci JNI/NCI base and original Meizu/UnionPay APK signatures.
FLYME_SYS="$FLYME_FS/system/system"
FLYME_WALLET_DIR="$DEV_DIR/flyme_nfc_wallet"
_ensure_flyme_sys_file() {
  local rel="$1"
  if [ ! -f "$FLYME_SYS/$rel" ]; then
    echo "  extracting Flyme system/$rel from system.img ..."
    mkdir -p "$FLYME_FS"
    "$EXTRACT_EROFS" -i "$FLYME_IMG/system.img" -o "$FLYME_FS" -X "system/$rel" >/dev/null
  fi
  [ -f "$FLYME_SYS/$rel" ] || { echo "Missing Flyme asset: $FLYME_SYS/$rel" >&2; exit 1; }
}
for _rel in \
  MzApp/MeizuPay/MeizuPay.apk \
  app/MzAccount/MzAccount.apk \
  app/MzPay/MzPay.apk \
  app/SmartCard/SmartCard.apk \
  app/UPTsmService/UPTsmService.apk \
  app/SecureElement/SecureElement.apk \
  etc/permissions/org.simalliance.openmobileapi.xml \
  framework/org.simalliance.openmobileapi.jar \
  lib64/libuptsmaddon.so \
  lib64/libuptsmservice.so \
  lib64/libupstatesec.so \
  lib64/libxdjacrypto.so \
  lib64/libsnowballNxpNfc.so \
  lib64/libcom_meizu_mznfcpay_security.so \
  lib64/libeidjni.so \
  app/XjCamera/XjCamera.apk \
  lib64/libjni_offlinepostproc.so \
  lib64/vendor.qti.hardware.camera.postproc-V1-ndk.so \
  lib64/vendor.qti.hardware.camera.offlinecamera-V1-ndk.so \
  lib64/vendor.qti.hardware.camera.offlinecamera-V2-ndk.so \
  lib64/android.hardware.camera.device-V2-ndk.so \
  lib64/android.hardware.camera.metadata-V2-ndk.so \
  lib64/android.hardware.camera.common-V1-ndk.so; do
  _ensure_flyme_sys_file "$_rel"
done

mkdir -p \
  "$SYS/priv-app/MeizuPay" \
  "$SYS/app/MzAccount" \
  "$SYS/app/MzPay" \
  "$SYS/app/SmartCard" \
  "$SYS/app/UPTsmService" \
  "$SYS/app/XjCamera" \
  "$SYS/etc/permissions" \
  "$SYS/framework" \
  "$SYS/lib64"

cp -f "$FLYME_SYS/MzApp/MeizuPay/MeizuPay.apk" "$SYS/priv-app/MeizuPay/MeizuPay.apk"
cp -f "$FLYME_SYS/app/MzAccount/MzAccount.apk" "$SYS/app/MzAccount/MzAccount.apk"
cp -f "$FLYME_SYS/app/MzPay/MzPay.apk" "$SYS/app/MzPay/MzPay.apk"
cp -f "$FLYME_SYS/app/SmartCard/SmartCard.apk" "$SYS/app/SmartCard/SmartCard.apk"
cp -f "$FLYME_SYS/app/UPTsmService/UPTsmService.apk" "$SYS/app/UPTsmService/UPTsmService.apk"
cp -f "$FLYME_SYS/app/XjCamera/XjCamera.apk" "$SYS/app/XjCamera/XjCamera.apk"
chmod 0755 "$SYS/priv-app/MeizuPay" "$SYS/app/MzAccount" "$SYS/app/MzPay" "$SYS/app/SmartCard" "$SYS/app/UPTsmService" "$SYS/app/XjCamera"
chmod 0644 \
  "$SYS/priv-app/MeizuPay/MeizuPay.apk" \
  "$SYS/app/MzAccount/MzAccount.apk" \
  "$SYS/app/MzPay/MzPay.apk" \
  "$SYS/app/SmartCard/SmartCard.apk" \
  "$SYS/app/UPTsmService/UPTsmService.apk" \
  "$SYS/app/XjCamera/XjCamera.apk"

# Extract arm64-v8a native libs beside each Flyme system APK (preserving original APK signatures;
# MeizuPay & UPTsmService ship DEFLATE-compressed .so entries that Android cannot dlopen in-APK,
# and XjCamera's 11 ArcSoft libs need libmeizu_cam_prop.so interposed ahead of libc.so).
python3 - \
  "$SYS/priv-app/MeizuPay/MeizuPay.apk" \
  "$SYS/app/UPTsmService/UPTsmService.apk" \
  "$SYS/app/MzAccount/MzAccount.apk" \
  "$SYS/app/MzPay/MzPay.apk" \
  "$SYS/app/SmartCard/SmartCard.apk" \
  "$SYS/app/XjCamera/XjCamera.apk" <<'PYEOF'
import os, sys, zipfile
for apk in sys.argv[1:]:
    app_dir = os.path.dirname(apk)
    lib_dir = os.path.join(app_dir, "lib", "arm64")
    count = 0
    with zipfile.ZipFile(apk, "r") as z:
        for info in z.infolist():
            if info.filename.startswith("lib/arm64-v8a/") and info.filename.endswith(".so"):
                os.makedirs(lib_dir, exist_ok=True)
                out_so = os.path.join(lib_dir, os.path.basename(info.filename))
                with open(out_so, "wb") as f:
                    f.write(z.read(info.filename))
                os.chmod(out_so, 0o644)
                count += 1
    if count:
        os.chmod(os.path.join(app_dir, "lib"), 0o755)
        os.chmod(lib_dir, 0o755)
        print(f"Extracted {count} arm64 libs -> {lib_dir}")
PYEOF

# Scope Meizu product identity inside Flyme XjCamera's ArcSoft native libs (libArcFilter,
# libamipengine, libarcsoft_*) via libmeizu_cam_prop.so without modifying XjCamera.apk's signature
# or altering global HyperOS ro.product.manufacturer=Xiaomi.
XJ_LIB_DIR="$SYS/app/XjCamera/lib/arm64"
cp -f "$DEV_DIR/camera_prop_shim/libmeizu_cam_prop.so" "$XJ_LIB_DIR/libmeizu_cam_prop.so"
chmod 0644 "$XJ_LIB_DIR/libmeizu_cam_prop.so"
for _arc_so in \
  libArcFilter.so \
  libamipengine.so \
  libarcsoft_aiscene.so \
  libarcsoft_aiscenedetection.so \
  libarcsoft_back_panorama.so \
  libarcsoft_bokeh.so \
  libarcsoft_filter.so \
  libarcsoft_panorama.so \
  libarcsoft_pic_trace.so \
  libarcsoft_scbokeh_image.so \
  libarcsoft_scbokeh_video.so; do
  if [ -f "$XJ_LIB_DIR/$_arc_so" ] && ! readelf -d "$XJ_LIB_DIR/$_arc_so" | grep -q '\[libmeizu_cam_prop\.so\]'; then
    patchelf --page-size 4096 --add-needed libmeizu_cam_prop.so "$XJ_LIB_DIR/$_arc_so"
    chmod 0644 "$XJ_LIB_DIR/$_arc_so"
  fi
done

cp -f "$FLYME_WALLET_DIR/com.meizu.mznfcpay.xml" "$SYS/etc/permissions/com.meizu.mznfcpay.xml"
cp -f "$FLYME_WALLET_DIR/com.meizu.brand.compat.xml" "$SYS/etc/permissions/com.meizu.brand.compat.xml"
cp -f "$FLYME_SYS/etc/permissions/org.simalliance.openmobileapi.xml" "$SYS/etc/permissions/org.simalliance.openmobileapi.xml"
cp -f "$FLYME_SYS/framework/org.simalliance.openmobileapi.jar" "$SYS/framework/org.simalliance.openmobileapi.jar"
cp -f "$FLYME_FS/system_ext/framework/com.nxp.nfc.nq.jar" "$SYSEXT/framework/com.nxp.nfc.nq.jar"
chmod 0644 \
  "$SYS/etc/permissions/com.meizu.mznfcpay.xml" \
  "$SYS/etc/permissions/com.meizu.brand.compat.xml" \
  "$SYS/etc/permissions/org.simalliance.openmobileapi.xml" \
  "$SYS/framework/org.simalliance.openmobileapi.jar" \
  "$SYSEXT/framework/com.nxp.nfc.nq.jar"

for _so in \
  libuptsmaddon.so \
  libuptsmservice.so \
  libupstatesec.so \
  libxdjacrypto.so \
  libsnowballNxpNfc.so \
  libcom_meizu_mznfcpay_security.so \
  libeidjni.so \
  libjni_offlinepostproc.so \
  vendor.qti.hardware.camera.postproc-V1-ndk.so \
  vendor.qti.hardware.camera.offlinecamera-V1-ndk.so \
  vendor.qti.hardware.camera.offlinecamera-V2-ndk.so; do
  cp -f "$FLYME_SYS/lib64/$_so" "$SYS/lib64/$_so"
  chmod 0644 "$SYS/lib64/$_so"
done
for _opt_so in \
  android.hardware.camera.device-V2-ndk.so \
  android.hardware.camera.metadata-V2-ndk.so \
  android.hardware.camera.common-V1-ndk.so; do
  if [ ! -f "$SYS/lib64/$_opt_so" ]; then
    cp -f "$FLYME_SYS/lib64/$_opt_so" "$SYS/lib64/$_opt_so"
    chmod 0644 "$SYS/lib64/$_opt_so"
  fi
done

# Grant original-signed Flyme XjCamera (com.flyme.bxcamera) platform_app SELinux domain
# via system_ext_mac_permissions.xml + system_ext_seapp_contexts so OfflinePostProc can
# bind vendor.qti.hardware.camera.postproc.IPostProcService (hal_campostproc_client).
python3 - \
  "$SYS/app/XjCamera/XjCamera.apk" \
  "$SYSEXT/etc/selinux/system_ext_mac_permissions.xml" \
  "$SYSEXT/etc/selinux/system_ext_seapp_contexts" <<'PYEOF'
import base64, re, subprocess, sys
apk_path, mac_path, seapp_path = sys.argv[1:]
pem_out = subprocess.check_output(["keytool", "-printcert", "-jarfile", apk_path, "-rfc"], text=True)
blocks = re.findall(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----", pem_out, re.S)
assert blocks, f"No signing certificate found in {apk_path}"
cert_hex = base64.b64decode("".join(blocks[0].split())).hex()

with open(mac_path, "r", encoding="utf-8") as f:
    mac_txt = f.read()
entry = f'<signer signature="{cert_hex}"><package name="com.flyme.bxcamera"><seinfo value="meizu_camera"/></package></signer>'
if entry not in mac_txt:
    assert "</policy>" in mac_txt, f"Unexpected format in {mac_path}"
    mac_txt = mac_txt.replace("</policy>", entry + "</policy>", 1)
    with open(mac_path, "w", encoding="utf-8") as f:
        f.write(mac_txt)

seapp_line = "user=_app seinfo=meizu_camera name=com.flyme.bxcamera domain=platform_app type=app_data_file levelFrom=user"
with open(seapp_path, "r", encoding="utf-8") as f:
    seapp_txt = f.read()
if seapp_line not in seapp_txt:
    with open(seapp_path, "a", encoding="utf-8") as f:
        if not seapp_txt.endswith("\n"):
            f.write("\n")
        f.write(seapp_line + "\n")
print(f"Configured SELinux seinfo=meizu_camera -> platform_app for com.flyme.bxcamera (cert={cert_hex[:16]}...).")
PYEOF

# Exempt original-signed Flyme XjCamera and Flyme Wallet packages from Android
# hidden-API blacklisting (on stock Flyme they were platform-signed and exempted
# implicitly). Without com.flyme.bxcamera, ART blocks CaptureResult.getNativeCopy()
# and stalls still capture saving + triggers a switch-camera timeout crash.
python3 - "$SYS/etc/sysconfig/hiddenapi-package-whitelist.xml" <<'PYEOF'
import sys
path = sys.argv[1]
pkgs = (
    "com.flyme.bxcamera",
    "com.meizu.mznfcpay",
    "com.unionpay.tsmservice",
    "com.flyme.smartcard",
    "com.meizu.account",
    "com.meizu.account.pay",
)
with open(path, "r", encoding="utf-8") as f:
    txt = f.read()
additions = []
for pkg in pkgs:
    if f'package="{pkg}"' not in txt:
        additions.append(f'  <hidden-api-whitelisted-app package="{pkg}" />\n')
if additions:
    assert "</config>" in txt, f"Unexpected format in {path}"
    txt = txt.replace("</config>", "".join(additions) + "</config>", 1)
    with open(path, "w", encoding="utf-8") as f:
        f.write(txt)
    print(f"Added {len(additions)} Flyme package(s) to {path}")
PYEOF

# Redirect HyperOS cameraserver client-package session parameter tag from Xiaomi's
# "com.xiaomi.sessionparams.clientName" to Flyme's "com.meizu.device.package_name"
# so Flyme's stock com.qti.chi.override.so dynamically sets vendor.debug.camera.appname
# for every camera client (preventing the 3rd-party sensor mode 8 override that broke
# 240fps HFR Slow Motion, 4:3 Photo, and 4:3 Portrait Bokeh on Camera 0 IMX766).
python3 - "$SYSEXT/lib64/libcameraimpl.so" "$SYSEXT/lib/libcameraimpl.so" <<'PYEOF'
import os, sys
old = b"com.xiaomi.sessionparams.clientName\x00"
new = b"com.meizu.device.package_name\x00\x00\x00\x00\x00\x00\x00"
assert len(old) == len(new) == 36
for path in sys.argv[1:]:
    if not os.path.isfile(path):
        continue
    data = bytearray(open(path, "rb").read())
    if new in data:
        print(f"Already patched {path}")
        continue
    cnt = data.count(old)
    assert cnt == 1, f"Expected 1 occurrence of clientName tag in {path}, found {cnt}"
    off = data.index(old)
    data[off:off + len(new)] = new
    with open(path, "wb") as f:
        f.write(data)
    print(f"Patched {path} at 0x{off:x}: clientName -> com.meizu.device.package_name")
PYEOF

# MiShare SEND_TASK can carry a Parcelable[] after Binder unmarshalling.
# Retain creator-token traversal; check each nested Intent rather than casting the array.
python3 "$HERE/lib/patch_intent_array.py" "$SYS/framework/framework.jar"
if [ "$ENABLE_BUILTIN_PIF" = "1" ]; then
  echo "  integrating built-in ROM PIF fix (MeizuPifHooks + /product/etc/pif.json) ..."
  python3 "$DEV_DIR/pif_hooks/patch_framework_pif.py" --no-sync-boot-artifacts "$SYS/framework/framework.jar"
  mkdir -p "$PRODUCT/etc"
  cp -f "$FIXES/omk_pif_fingerprint.json" "$PRODUCT/etc/pif.json"
  chmod 0644 "$PRODUCT/etc/pif.json"
fi
# Apply the verified assistant rotation fix once, before the shared profile sync.
if [[ $DONOR == pudding ]]; then
  python3 -B "$DEV_DIR/game_dock/patch_game_rotation.py" "$SYS/framework/framework.jar" "$DEV_DIR/pif_hooks/patch_framework_pif.py"
fi
# Modifying framework.jar invalidates the monolithic 29-component prebuilt primary
# boot image (boot.{art,oat,vdex} + boot-*.{art,oat,vdex}), the mainline extension
# (boot-framework-adservices.* bound via bootclasspath-checksums), and the stock
# framework.jar CRCs/indices inside /system/etc/boot-image.{prof,bprof}. Strip all
# stale boot* files and remap boot-image.{prof,bprof} so Android 17 odrefresh
# cleanly recompiles the full boot image on /data.
python3 "$DEV_DIR/pif_hooks/patch_framework_pif.py" --sync-boot-artifacts \
  "$DONOR_FS/system/system/framework/framework.jar" \
  "$SYS/framework/framework.jar" \
  "$SYS"
rm -f "$SYS/framework/framework.jar.fsv_meta"

# Patch services.jar (+ build meizu-brand-compat.jar), SecureElement.apk, and NQNfcNci.apk
python3 "$FLYME_WALLET_DIR/patch_services_jar.py" "$SYS"
python3 "$FLYME_WALLET_DIR/patch_secure_element.py" \
  "$FLYME_SYS/app/SecureElement/SecureElement.apk" \
  "$SYS/app/SecureElement"
python3 "$FLYME_WALLET_DIR/patch_nqnfcnci.py" "$SYS/app/NQNfcNci"

# Match Meizu 20 INFINITY's left-side physical volume buttons for the floating volume dialog
# (leaves the Control Center volume panel untouched).
python3 "$DEV_DIR/volume_left/patch_volume_left.py" "$PRODUCT/app/MIUISystemUIPlugin"

# HyperOS 4 NQNfcNci (AOSP/MW15 libsn100nfc_nci_jni) uses raw NCI 2.0 NFCEE IDs
# directly (SN220 eSE = 0xC0), whereas stock Meizu vendor libnfc-*.conf files use
# legacy logical eSE ID 0x01. Update eSE route entries to 0xC0 so AID/ISO-DEP/Tech A/B/F
# route to hardware eSE (0xC0) instead of falling back to Host/DH (0x00).
python3 - "$VENDOR/etc" <<'PYEOF'
import os, sys
etc_dir = sys.argv[1]
repls = [
    ("DEFAULT_AID_ROUTE=0x01", "DEFAULT_AID_ROUTE=0xC0"),
    ("DEFAULT_ISODEP_ROUTE=0x01", "DEFAULT_ISODEP_ROUTE=0xC0"),
    ("DEFAULT_MIFARE_CLT_ROUTE=0x01", "DEFAULT_MIFARE_CLT_ROUTE=0xC0"),
    ("DEFAULT_FELICA_CLT_ROUTE=0x01", "DEFAULT_FELICA_CLT_ROUTE=0xC0"),
    ("DEFAULT_OFFHOST_ROUTE=0x01", "DEFAULT_OFFHOST_ROUTE=0xC0"),
    ("OFFHOST_ROUTE_ESE={01}", "OFFHOST_ROUTE_ESE={C0}"),
]
for fn in sorted(os.listdir(etc_dir)):
    if not (fn.startswith("libnfc-") and fn.endswith(".conf")):
        continue
    p = os.path.join(etc_dir, fn)
    with open(p, "r", encoding="utf-8", errors="ignore") as f:
        txt = f.read()
    changed = False
    for old, new in repls:
        if old in txt:
            txt = txt.replace(old, new)
            changed = True
    if changed:
        with open(p, "w", encoding="utf-8") as f:
            f.write(txt)
        print(f"Patched eSE route 0x01 -> 0xC0 in {p}")
PYEOF

# Remove unused vui_dmgr_client (no qsap_voiceui daemon on m2392; libar-pal dlopens it
# optionally and stops the 2s /dev/socket/vuidmgr reconnect error loop when absent)
rm -f "$VENDOR/lib/libvui_dmgr_client.so" "$VENDOR/lib64/libvui_dmgr_client.so"

# Downgrade noisy benign ERROR logs to DEBUG in stock vendor QSEE/minksocket blobs
# (ported from PixelOS 17 m2392):
# - libQSEEComAPI.so: is_dma_buf_fd() @ 0xa818 (mov w0, #6 -> mov w0, #3)
# - libminksocket_vendor.so: QRTR_TYPE_DEL_CLIENT @ 0x5e70 (mov w0, #6 -> mov w0, #3)
python3 - "$VENDOR/lib64/libQSEEComAPI.so" "$VENDOR/lib64/libminksocket_vendor.so" <<'PYEOF'
from pathlib import Path
import sys

patches = [
    (
        Path(sys.argv[1]),
        0xa818,
        0xa814,
        bytes.fromhex("42cc1491 c0008052 e303132a"),
        bytes.fromhex("42cc1491 60008052 e303132a"),
        bytes.fromhex("c0008052"),
        bytes.fromhex("60008052"),
        "is_dma_buf_fd",
    ),
    (
        Path(sys.argv[2]),
        0x5e70,
        0x5e6c,
        bytes.fromhex("e3ffffb0 c0008052 e10318aa 42d80791"),
        bytes.fromhex("e3ffffb0 60008052 e10318aa 42d80791"),
        bytes.fromhex("c0008052"),
        bytes.fromhex("60008052"),
        "QRTR_TYPE_DEL_CLIENT",
    ),
]
for p, off, win_off, orig_win, patched_win, old_insn, new_insn, label in patches:
    data = bytearray(p.read_bytes())
    cur_win = bytes(data[win_off:win_off + len(orig_win)])
    if cur_win == patched_win:
        print(f"Already patched {p} ({label})")
        continue
    assert cur_win == orig_win, f"{p}: context mismatch at 0x{win_off:x}"
    assert bytes(data[off:off + len(old_insn)]) == old_insn, f"{p}: instruction mismatch at 0x{off:x}"
    data[off:off + len(new_insn)] = new_insn
    p.write_bytes(bytes(data))
    print(f"Patched {p} ({label}): downgraded benign ERROR log -> DEBUG.")
PYEOF

# Keep stock Flyme 12.5.1 64-bit Adreno 740 user-space stack (V@0676.32) and SQE
# microcode (a740_sqe.fw 0x1740158) matching stock gmu_gen70200.bin, a740_zap.*,
# 32-bit /vendor/lib/*, and CamX/ArcSoft vendor blobs.
# NOTE: Upgrading to V@0676.77 + a740_sqe.fw 0x1740181 without a matching GMU fw
# caused Portrait mode CP opcode errors / GPU 99% busy hangs, and V@0676.77 UMD
# broke stock libarcsoft_beautyshot.so Init() (solid-green Front camera preview).

# Use the existing Adreno pitch for CPU-written YV12 textures on Vulkan.
# Patch the staged allocator/mapper dependency only, never stock_erofs.
python3 "$HERE/lib/patch_gralloc_yv12.py" "$VENDOR/lib64/libgrallocutils.so"

# Flyme Thermal HAL: unused VBAT hot thresholds are NaN, not zero.
# Keep the 3.2/3.0 V low trips; use 100 mV release hysteresis on VBAT only.
# Require the matching kernel reporting zone before redirecting IBAT trip 1.
python3 "$HERE/lib/patch_thermal_vbat.py" "$VENDOR/bin/hw/android.hardware.thermal@2.0-service.qti-v2" \
  "$KDIST/vendor_dlkm.img" "$EXTRACT_EROFS"

# Install Meizu mEngine <-> Xiaomi HyperOS 4 Vibrator Translation HAL
# (exposes BOTH IVibrator/vibratorfeature + IVibratorExt AND IVibrator/default)
if [ ! -x "$DEV_DIR/vibrator_bridge/vendor.qti.hardware.vibrator.service" ] || \
   [ "$DEV_DIR/vibrator_bridge/vendor_mengine_xiaomi_vibrator.cpp" -nt "$DEV_DIR/vibrator_bridge/vendor.qti.hardware.vibrator.service" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/vibrator_bridge/build.sh"
fi
cp -f "$DEV_DIR/vibrator_bridge/vendor.qti.hardware.vibrator.service" \
      "$VENDOR/bin/hw/vendor.qti.hardware.vibrator.service"
chmod 0755 "$VENDOR/bin/hw/vendor.qti.hardware.vibrator.service"
mkdir -p "$VENDOR/etc/aac"
cp -f "$DEV_DIR/vibrator_bridge/192_HapticsVideo_24k.bin" \
      "$VENDOR/etc/aac/192_HapticsVideo_24k.bin"
chmod 0644 "$VENDOR/etc/aac/192_HapticsVideo_24k.bin"

cat > "$VENDOR/etc/init/vendor.qti.hardware.vibrator.service.rc" <<'RCEOF'
on late-fs
    chmod 0666 /dev/aac_richtap_dev
    chown system system /dev/aac_richtap_dev
    # Ensure 2-element (<effectId>,<strength>) sys.haptic.* map is active before zygote/system_server
    setprop sys.haptic.tap.normal 0,2
    setprop sys.haptic.tap.light 2,2
    setprop sys.haptic.down 10,2
    setprop sys.haptic.down.normal 2
    setprop sys.haptic.down.strong 5
    setprop sys.haptic.down.weak 0
    setprop sys.haptic.up 11,2
    setprop sys.haptic.long.press 5,1
    setprop sys.haptic.flick 12,2
    setprop sys.haptic.flick.light 13,2
    setprop sys.haptic.switch 14,2
    setprop sys.haptic.mesh.heavy 15,2
    setprop sys.haptic.mesh.normal 16,2
    setprop sys.haptic.mesh.light 17,1
    setprop sys.haptic.popup.normal 3,2
    setprop sys.haptic.popup.light 4,1
    setprop sys.haptic.pickup 18,2
    setprop sys.haptic.scroll.edge 19,0
    setprop sys.haptic.trigger.drawer 20,0
    setprop sys.haptic.hold 22,0
    setprop sys.haptic.boundary_spatial 19,2
    setprop sys.haptic.boundary_time 20,2
    setprop sys.haptic.button_large 24,2
    setprop sys.haptic.button_middle 25,2
    setprop sys.haptic.button_small 26,2
    setprop sys.haptic.gear_light 27,2
    setprop sys.haptic.gear_heavy 28,2
    setprop sys.haptic.keyboard 7,2
    setprop sys.haptic.alert 1,2
    setprop sys.haptic.zaxis_switch 14,2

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

# Do not enable Goodix per-capture dumps on post-fs-data. Only edit staged vendor.
sed -i -E 's/^([[:space:]]*setprop[[:space:]]+persist\.vendor\.goodix\.dump_data[[:space:]]+)1([[:space:]]*)$/\10\2/' "$VENDOR/etc/init/hw/init.xingji.rc"
grep -Eq '^[[:space:]]*setprop[[:space:]]+persist\.vendor\.goodix\.dump_data[[:space:]]+0[[:space:]]*$' "$VENDOR/etc/init/hw/init.xingji.rc" || { echo "Unexpected Goodix dump directive" >&2; exit 1; }

# Install Meizu 20 Inf (GW9628 + NT37290_BOE Global HBM) <-> HyperOS 4 Optical FOD Bridge HAL
if [ ! -x "$DEV_DIR/fod_bridge/vendor.meizu.fod_bridge" ] || \
   [ "$DEV_DIR/fod_bridge/vendor_meizu_fod_bridge.cpp" -nt "$DEV_DIR/fod_bridge/vendor.meizu.fod_bridge" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/fod_bridge/build.sh"
fi
cp -f "$DEV_DIR/fod_bridge/vendor.meizu.fod_bridge" \
      "$VENDOR/bin/hw/vendor.meizu.fod_bridge"
chmod 0755 "$VENDOR/bin/hw/vendor.meizu.fod_bridge"

cat > "$VENDOR/etc/init/vendor.meizu.fod_bridge.rc" <<'RCEOF'
on boot
    chown system system /sys/kernel/display_drivers/hbm
    chmod 0666 /sys/kernel/display_drivers/hbm
    chown system system /sys/kernel/display_drivers/ofp_press_status
    chmod 0666 /sys/kernel/display_drivers/ofp_press_status
    chown system system /sys/kernel/display_drivers/fp_result
    chmod 0666 /sys/kernel/display_drivers/fp_result
    chown system system /sys/kernel/display_drivers/panel_status
    chmod 0444 /sys/kernel/display_drivers/panel_status
    chown system system /sys/devices/platform/goodix_ts.0/fod_en
    chmod 0666 /sys/devices/platform/goodix_ts.0/fod_en
    chown system system /sys/devices/platform/goodix_ts.0/fod_report
    chmod 0666 /sys/devices/platform/goodix_ts.0/fod_report
    chown system system /sys/devices/platform/goodix_ts.0/goodix_ts_FOD_node
    chmod 0666 /sys/devices/platform/goodix_ts.0/goodix_ts_FOD_node
    chown system system /sys/devices/platform/goodix_ts.0/gesture/double_en
    chmod 0664 /sys/devices/platform/goodix_ts.0/gesture/double_en
    chown system system /sys/devices/platform/mx-gs/gesture_control
    chmod 0664 /sys/devices/platform/mx-gs/gesture_control
    # Keep BOE NT37290 in Normal-Mode (0x9c) AOD when M2392_IDLE_AOD=0; use hardware Idle-Mode (0x39) AOD when 1.
    write /sys/module/msm_drm/parameters/m2392_idle_aod __M2392_IDLE_AOD__

on property:init.svc.surfaceflinger=running
    chown system system /sys/kernel/display_drivers/hbm
    chmod 0666 /sys/kernel/display_drivers/hbm
    chown system system /sys/kernel/display_drivers/ofp_press_status
    chmod 0666 /sys/kernel/display_drivers/ofp_press_status
    chown system system /sys/kernel/display_drivers/fp_result
    chmod 0666 /sys/kernel/display_drivers/fp_result
    chown system system /sys/kernel/display_drivers/panel_status
    chmod 0444 /sys/kernel/display_drivers/panel_status
    write /sys/module/msm_drm/parameters/m2392_idle_aod __M2392_IDLE_AOD__

service vendor.meizu.fod_bridge /vendor/bin/hw/vendor.meizu.fod_bridge
    class late_start
    user system
    group system input
    interface aidl vendor.xiaomi.hw.touchfeature.ITouchFeature/default
    interface aidl vendor.xiaomi.hardware.displayfeature_aidl.IDisplayFeature/default
RCEOF
sed -i "s/__M2392_IDLE_AOD__/${M2392_IDLE_AOD}/g" "$VENDOR/etc/init/vendor.meizu.fod_bridge.rc"

cat > "$VENDOR/etc/vintf/manifest/vendor.meizu.fod_bridge.xml" <<'XMLEOF'
<manifest version="1.0" type="device">
    <hal format="aidl">
        <name>vendor.xiaomi.hw.touchfeature</name>
        <version>1</version>
        <fqname>ITouchFeature/default</fqname>
    </hal>
    <hal format="aidl">
        <name>vendor.xiaomi.hardware.displayfeature_aidl</name>
        <version>1</version>
        <fqname>IDisplayFeature/default</fqname>
    </hal>
</manifest>
XMLEOF

if ! grep -q 'vendor\\\.meizu\\\.fod_bridge' "$VENDOR/etc/selinux/vendor_file_contexts"; then
  printf '/(vendor|system/vendor)/bin/hw/vendor\\.meizu\\.fod_bridge      u:object_r:hal_fingerprint_default_exec:s0\n' >> "$VENDOR/etc/selinux/vendor_file_contexts"
fi

# Install Meizu 20 Inf (QSH/SLPI sensors.ssc.so) <-> HyperOS 4 MultiHAL 2.1 Virtual Sensor Wrapper
# Synthesizes xiaomi.sensor.nonui (0x1fa2653 wake/non-wake), xiaomi.sensor.aod (0x1fa2655 wake),
# and xiaomi.sensor.putup (0x1fa2656 wake) for AOD proximity/dark screen-off & pocket anti-mistouch.
if [ ! -f "$DEV_DIR/sensor_bridge/sensors.m2392_xiaomi.so" ] || \
   [ "$DEV_DIR/sensor_bridge/sensors_m2392_xiaomi.cpp" -nt "$DEV_DIR/sensor_bridge/sensors.m2392_xiaomi.so" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/sensor_bridge/build.sh"
fi
cp -f "$DEV_DIR/sensor_bridge/sensors.m2392_xiaomi.so" \
      "$VENDOR/lib64/hw/sensors.m2392_xiaomi.so"
chmod 0644 "$VENDOR/lib64/hw/sensors.m2392_xiaomi.so"
cat > "$VENDOR/etc/sensors/hals.conf" <<'HALEOF'
sensors.m2392_xiaomi.so
sensors.dynamic_sensor_hal.so
HALEOF
chmod 0644 "$VENDOR/etc/sensors/hals.conf"

# Install Meizu 20 Inf (qcom_battmgr) <-> HyperOS 4 IMiCharge V2 AIDL Bridge HAL
if [ ! -x "$DEV_DIR/micharge_bridge/vendor.xiaomi.hardware.micharge-service" ] || \
   [ "$DEV_DIR/micharge_bridge/vendor_meizu_micharge_bridge.cpp" -nt "$DEV_DIR/micharge_bridge/vendor.xiaomi.hardware.micharge-service" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/micharge_bridge/build.sh"
fi
cp -f "$DEV_DIR/micharge_bridge/vendor.xiaomi.hardware.micharge-service" \
      "$VENDOR/bin/hw/vendor.xiaomi.hardware.micharge-service"
chmod 0755 "$VENDOR/bin/hw/vendor.xiaomi.hardware.micharge-service"

cat > "$VENDOR/etc/init/vendor.xiaomi.hardware.micharge-service.rc" <<'RCEOF'
service vendor.xiaomi.hardware.micharge-service /vendor/bin/hw/vendor.xiaomi.hardware.micharge-service
    class hal
    user system
    group system
    interface aidl vendor.xiaomi.hardware.micharge.IMiCharge/default

on boot
    chown system system /sys/class/power_supply/wireless/reverse_chg_enable
    chmod 0664 /sys/class/power_supply/wireless/reverse_chg_enable
    chown system system /sys/class/power_supply/wireless/wireless_boost_en
    chmod 0664 /sys/class/power_supply/wireless/wireless_boost_en

on property:sys.boot_completed=1
    chown system system /sys/class/power_supply/wireless/reverse_chg_enable
    chmod 0664 /sys/class/power_supply/wireless/reverse_chg_enable
    chown system system /sys/class/power_supply/wireless/wireless_boost_en
    chmod 0664 /sys/class/power_supply/wireless/wireless_boost_en
RCEOF

cat > "$VENDOR/etc/vintf/manifest/vendor.xiaomi.hardware.micharge.xml" <<'XMLEOF'
<manifest version="1.0" type="device">
    <hal format="aidl">
        <name>vendor.xiaomi.hardware.micharge</name>
        <version>2</version>
        <fqname>IMiCharge/default</fqname>
    </hal>
</manifest>
XMLEOF

if ! grep -q 'vendor\\\.xiaomi\\\.hardware\\\.micharge-service' "$VENDOR/etc/selinux/vendor_file_contexts"; then
  printf '/(vendor|system/vendor)/bin/hw/vendor\\.xiaomi\\.hardware\\.micharge-service      u:object_r:hal_health_default_exec:s0\n' >> "$VENDOR/etc/selinux/vendor_file_contexts"
fi

# Install Meizu 20 Inf (SenseTime stapp64 + Front Camera "1") AIDL IFace V3 HAL Bridge
if [ ! -x "$DEV_DIR/face_bridge/vendor.meizu.face_bridge" ] || \
   [ "$DEV_DIR/face_bridge/vendor_meizu_face_bridge.cpp" -nt "$DEV_DIR/face_bridge/vendor.meizu.face_bridge" ]; then
  DONOR_FS="$DONOR_FS" bash "$DEV_DIR/face_bridge/build.sh"
fi
cp -f "$DEV_DIR/face_bridge/vendor.meizu.face_bridge" \
      "$VENDOR/bin/hw/vendor.meizu.face_bridge"
chmod 0755 "$VENDOR/bin/hw/vendor.meizu.face_bridge"

mkdir -p "$VENDOR/etc/permissions"
cat > "$VENDOR/etc/permissions/android.hardware.biometrics.face.xml" <<'XMLEOF'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <feature name="android.hardware.biometrics.face" />
</permissions>
XMLEOF
chmod 0644 "$VENDOR/etc/permissions/android.hardware.biometrics.face.xml"

cat > "$VENDOR/etc/init/vendor.meizu.face_bridge.rc" <<'RCEOF'
service vendor.meizu.face_bridge /vendor/bin/hw/vendor.meizu.face_bridge
    class late_start
    user system
    group system camera
    task_profiles ProcessCapacityHigh
    interface aidl android.hardware.biometrics.face.IFace/default
RCEOF
chmod 0644 "$VENDOR/etc/init/vendor.meizu.face_bridge.rc"

rm -f "$VENDOR/etc/vintf/manifest/manifest_xingji_face_default.xml"
cat > "$VENDOR/etc/vintf/manifest/android.hardware.biometrics.face.xml" <<'XMLEOF'
<manifest version="1.0" type="device">
    <hal format="aidl">
        <name>android.hardware.biometrics.face</name>
        <version>3</version>
        <fqname>IFace/default</fqname>
    </hal>
</manifest>
XMLEOF
chmod 0644 "$VENDOR/etc/vintf/manifest/android.hardware.biometrics.face.xml"

if ! grep -q 'vendor\\\.meizu\\\.face_bridge' "$VENDOR/etc/selinux/vendor_file_contexts"; then
  printf '/(vendor|system/vendor)/bin/hw/vendor\\.meizu\\.face_bridge      u:object_r:vendor_biometricsface_exec:s0\n' >> "$VENDOR/etc/selinux/vendor_file_contexts"
fi

# Install Pure-SW ARM64 Dolby Atmos DAP + DMS@2.0 + MiSound NO_PROCESS stub
# Enables native HyperOS 4 MiSound (Sound & Effects -> Dolby Atmos + 10-band Graphic EQ)
# on m2392's 64-bit HIDL audio HAL without requiring ADSP hardware offload modules.
bash "$DEV_DIR/dolby/build.sh"
mkdir -p "$VENDOR/etc/dolby" "$VENDOR/lib64/soundfx"
cp -f "$DEV_DIR/dolby/prebuilt/bin/hw/vendor.dolby.hardware.dms@2.0-service" \
      "$VENDOR/bin/hw/vendor.dolby.hardware.dms@2.0-service"
chmod 0755 "$VENDOR/bin/hw/vendor.dolby.hardware.dms@2.0-service"
cp -f "$DEV_DIR/dolby/vendor.dolby.hardware.dms@2.0-service.rc" \
      "$VENDOR/etc/init/vendor.dolby.hardware.dms@2.0-service.rc"
chmod 0644 "$VENDOR/etc/init/vendor.dolby.hardware.dms@2.0-service.rc"
cp -f "$DEV_DIR/dolby/vendor.dolby.hardware.dms@2.0-service.xml" \
      "$VENDOR/etc/vintf/manifest/vendor.dolby.hardware.dms@2.0-service.xml"
chmod 0644 "$VENDOR/etc/vintf/manifest/vendor.dolby.hardware.dms@2.0-service.xml"
cp -f "$DEV_DIR/dolby/dax-default.xml" "$VENDOR/etc/dolby/dax-default.xml"
chmod 0644 "$VENDOR/etc/dolby/dax-default.xml"
for dlb_so in libdapparamstorage.so libdlbdsservice.so libdlbpreg.so \
              libstagefright_foundation-v33.so \
              vendor.dolby.hardware.dms@2.0.so vendor.dolby.hardware.dms@2.0-impl.so; do
  cp -f "$DEV_DIR/dolby/prebuilt/lib64/$dlb_so" "$VENDOR/lib64/$dlb_so"
  chmod 0644 "$VENDOR/lib64/$dlb_so"
done
for sfx_so in libswdap.so libdlbvol.so libswgamedap.so; do
  cp -f "$DEV_DIR/dolby/prebuilt/lib64/soundfx/$sfx_so" "$VENDOR/lib64/soundfx/$sfx_so"
  chmod 0644 "$VENDOR/lib64/soundfx/$sfx_so"
done
cp -f "$DEV_DIR/dolby/libmisoundfx_stub.so" "$VENDOR/lib64/soundfx/libmisoundfx_stub.so"
chmod 0644 "$VENDOR/lib64/soundfx/libmisoundfx_stub.so"

python3 - "$VENDOR/etc/audio/sku_kalama/audio_effects.xml" <<'PYEOF'
import sys
from pathlib import Path
p = Path(sys.argv[1])
txt = p.read_text(encoding="utf-8")
if "9d4921da-8225-4f29-aefa-39537a04bcaa" not in txt:
    libs = '''        <!--DOLBY DAP + MISOUND STUB-->
        <library name="dap" path="libswdap.so"/>
        <library name="dvl" path="libdlbvol.so"/>
        <library name="gamedap" path="libswgamedap.so"/>
        <library name="misoundfx" path="libmisoundfx_stub.so"/>
        <!--DOLBY END-->
'''
    effs = '''        <!--DOLBY DAP + MISOUND STUB-->
        <effect name="dap" library="dap" uuid="9d4921da-8225-4f29-aefa-39537a04bcaa"/>
        <effect name="dlb_music_listener" library="dvl" uuid="40f66c8b-5aa5-4345-8919-53ec431aaa98"/>
        <effect name="dlb_ring_listener" library="dvl" uuid="21d14087-558a-4f21-94a9-5002dce64bce"/>
        <effect name="dlb_alarm_listener" library="dvl" uuid="6aff229c-30c6-4cc8-9957-dbfe5c1bd7f6"/>
        <effect name="dlb_system_listener" library="dvl" uuid="874db4d8-051d-4b7b-bd95-a3bebc837e9e"/>
        <effect name="dlb_notification_listener" library="dvl" uuid="1f0091e3-6ad8-40fe-9b09-5948f9a26e7e"/>
        <effect name="dlb_voice_call_listener" library="dvl" uuid="58d13383-b41d-05df-d94e-bb23db293260"/>
        <effect name="gamedap" library="gamedap" uuid="3783c334-d3a0-4d13-874f-0032e5fb80e2"/>
        <effect name="misoundfx" library="misoundfx" uuid="5b8e36a5-144a-4c38-b1d7-0002a5d5c51b"/>
        <!--DOLBY END-->
'''
    assert "    </libraries>\n" in txt and "    </effects>\n" in txt, "unexpected audio_effects.xml layout"
    txt = txt.replace("    </libraries>\n", libs + "    </libraries>\n", 1)
    txt = txt.replace("    </effects>\n", effs + "    </effects>\n", 1)
    p.write_text(txt, encoding="utf-8")
print("Patched vendor audio_effects.xml with Dolby Atmos SW DAP + MiSound stub.")
PYEOF

if ! grep -q 'vendor\\\.dolby\\\.hardware\\\.dms@2\\\.0-service' "$VENDOR/etc/selinux/vendor_file_contexts"; then
  printf '/(vendor|system/vendor)/bin/hw/vendor\\.dolby\\.hardware\\.dms@2\\.0-service      u:object_r:hal_audio_default_exec:s0\n' >> "$VENDOR/etc/selinux/vendor_file_contexts"
fi
if ! grep -q '^/data/vendor/dolby' "$VENDOR/etc/selinux/vendor_file_contexts"; then
  printf '/data/vendor/dolby(/.*)?                                                      u:object_r:vendor_data_file:s0\n' >> "$VENDOR/etc/selinux/vendor_file_contexts"
fi
if ! grep -q '^vendor\.dolby\.hardware\.dms::IDms' "$VENDOR/etc/selinux/vendor_hwservice_contexts"; then
  printf 'vendor.dolby.hardware.dms::IDms                                               u:object_r:hal_dms_hwservice:s0\n' >> "$VENDOR/etc/selinux/vendor_hwservice_contexts"
fi

# Patch system_ext/framework/miui-services.jar: embed 0%-CPU POLLPRI MeizuFodSpotlight
# inside system_server and map Goodix GW9628 vendor codes (6,2)/(6,3) for MiuiGxzwIconView
python3 "$DEV_DIR/fod_spotlight/patch_miui_services.py" \
  "$DEV_DIR/fod_spotlight/MeizuFodSpotlight.java" \
  "$SYSEXT"

# Ensure ueventd creates /dev/aac_richtap_dev & /dev/goodix_fp with system:system
# regardless of vendor_dlkm module load order
if ! grep -q '^/dev/aac_richtap_dev' "$VENDOR/etc/ueventd.rc"; then
  printf '\n# Meizu mEngine AAC RichTap device node\n/dev/aac_richtap_dev      0666   system     system\n' >> "$VENDOR/etc/ueventd.rc"
fi
if ! grep -q '^/dev/goodix_fp' "$VENDOR/etc/ueventd.rc"; then
  printf '\n# Meizu m2392 Goodix optical fingerprint device node\n/dev/goodix_fp            0660   system     system\n' >> "$VENDOR/etc/ueventd.rc"
fi
if ! grep -q '^/dev/srxxx' "$VENDOR/etc/ueventd.rc"; then
  printf '\n# Meizu m2392 NXP SR100T UWB device node\n/dev/srxxx                0660   uwb        uwb\n' >> "$VENDOR/etc/ueventd.rc"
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
if ! grep -q '^vendor\.xiaomi\.hw\.touchfeature\.ITouchFeature/default' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf 'vendor.xiaomi.hw.touchfeature.ITouchFeature/default                   u:object_r:vendor_hal_touchfeature_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^vendor\.xiaomi\.hardware\.displayfeature_aidl\.IDisplayFeature/default' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf 'vendor.xiaomi.hardware.displayfeature_aidl.IDisplayFeature/default    u:object_r:vendor_hal_displayfeature_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^vendor\.xiaomi\.hardware\.micharge\.IMiCharge/default' "$VENDOR/etc/selinux/vendor_service_contexts"; then
  printf 'vendor.xiaomi.hardware.micharge.IMiCharge/default                     u:object_r:vendor_hal_micharge_service:s0\n' >> "$VENDOR/etc/selinux/vendor_service_contexts"
fi
if ! grep -q '^mi_nfc[[:space:]]' "$SYSEXT/etc/selinux/system_ext_service_contexts"; then
  printf '\nmi_nfc                                         u:object_r:nfc_service:s0\n' >> "$SYSEXT/etc/selinux/system_ext_service_contexts"
fi
if ! grep -q '^device_states[[:space:]]' "$SYSEXT/etc/selinux/system_ext_service_contexts"; then
  printf 'device_states                                  u:object_r:device_state_service:s0\n' >> "$SYSEXT/etc/selinux/system_ext_service_contexts"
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

# Strip shell -> su transition rules from userdebug_plat_sepolicy.cil so DirtySepolicy
# probes do not flag a userdebug SELinux transition leak, while keeping adbd -> su
# (dyntransition) and init -> su (transition) intact for early ADB & adb root.
if [ -f "$SYSEXT/etc/selinux/userdebug_plat_sepolicy.cil" ]; then
  python3 - "$SYSEXT/etc/selinux/userdebug_plat_sepolicy.cil" <<'PYEOF'
import sys
cil_path = sys.argv[1]
drop_lines = {
    "(allow shell su (process (transition)))",
    "(allow shell su (process (siginh rlimitinh)))",
}
with open(cil_path, "r", encoding="utf-8") as f:
    lines = f.readlines()
removed = 0
kept = []
for line in lines:
    if line.strip() in drop_lines:
        removed += 1
        continue
    kept.append(line)
txt = "".join(kept)
assert "(allow adbd su (process (dyntransition)))" in txt, "Missing adbd->su rule in userdebug_plat_sepolicy.cil"
assert "(allow init su (process (transition)))" in txt, "Missing init->su rule in userdebug_plat_sepolicy.cil"
assert "(allow shell su (process (transition)))" not in txt, "Failed to strip shell->su transition rule"
with open(cil_path, "w", encoding="utf-8") as f:
    f.write(txt)
print(f"Patched {cil_path}: stripped {removed} shell->su rule(s), preserved adbd->su & init->su.")
PYEOF
fi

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
    # Allow mainline Linux 6.18 kernel firmware_load for /vendor/etc/wifi/kiwi_v2/WCNSS_qcom_cfg.ini
    '(allow kernel_33_0 vendor_configs_file (system (firmware_load)))',
    # Cross-brand HyperOS 4 read access for vendor audio props, usb power_supply, gpuclk, NFC, and AIDL qspmhal/perf probes
    '(allow system_server_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow system_app_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow platform_app_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow platform_app_33_0 vendor_sysfs_usb_supply (dir (search)))',
    '(allow platform_app_33_0 vendor_sysfs_usb_supply (file (read getattr open)))',
    '(allow system_app_33_0 vendor_sysfs_kgsl_gpuclk (file (read getattr open)))',
    '(allow nfc_33_0 hal_nfc_service_33_0 (service_manager (find)))',
    '(allow nfc_33_0 vendor_turbosched_prop (file (read getattr map open)))',
    '(allow nfc_33_0 vendor_nfc_nq_prop (file (read getattr map open)))',
    '(type vendor_hal_qspmhal_service)',
    '(roletype object_r vendor_hal_qspmhal_service)',
    '(typeattributeset service_manager_type (vendor_hal_qspmhal_service))',
    '(allow system_server_33_0 vendor_hal_qspmhal_service (service_manager (find)))',
    '(type vendor_hal_perf_service)',
    '(roletype object_r vendor_hal_perf_service)',
    '(typeattributeset service_manager_type (vendor_hal_perf_service))',
    '(allow nfc_33_0 vendor_hal_perf_service (service_manager (find)))',
    '(allow system_server_33_0 vendor_hal_perf_service (service_manager (find)))',
    # Optical FOD bridge (ITouchFeature + IDisplayFeature -> IXjsdFingerprint + Global HBM + goodix_ts)
    '(type vendor_hal_touchfeature_service)',
    '(roletype object_r vendor_hal_touchfeature_service)',
    '(typeattributeset service_manager_type (vendor_hal_touchfeature_service))',
    '(typeattributeset hal_service_type (vendor_hal_touchfeature_service))',
    '(type vendor_hal_displayfeature_service)',
    '(roletype object_r vendor_hal_displayfeature_service)',
    '(typeattributeset service_manager_type (vendor_hal_displayfeature_service))',
    '(typeattributeset hal_service_type (vendor_hal_displayfeature_service))',
    '(allow hal_fingerprint_default servicemanager_33_0 (binder (call transfer)))',
    '(allow servicemanager_33_0 hal_fingerprint_default (dir (search)))',
    '(allow servicemanager_33_0 hal_fingerprint_default (file (read open)))',
    '(allow servicemanager_33_0 hal_fingerprint_default (process (getattr)))',
    '(allow hal_fingerprint_default vendor_hal_touchfeature_service (service_manager (add find)))',
    '(allow hal_fingerprint_default vendor_hal_displayfeature_service (service_manager (add find)))',
    '(allow hal_fingerprint_default self (binder (call transfer)))',
    '(allow hal_fingerprint_default input_device_33_0 (dir (read open search)))',
    '(allow hal_fingerprint_default input_device_33_0 (chr_file (ioctl read getattr open)))',
    '(allow hal_fingerprint_default sysfs_33_0 (dir (read open search)))',
    '(allow hal_fingerprint_default sysfs_33_0 (file (read write getattr open)))',
    '(type vendor_sysfs_display_drivers)',
    '(roletype object_r vendor_sysfs_display_drivers)',
    '(typeattributeset sysfs_type (vendor_sysfs_display_drivers))',
    '(genfscon sysfs "/kernel/display_drivers" (u object_r vendor_sysfs_display_drivers ((s0) (s0))))',
    '(allow hal_fingerprint_default vendor_sysfs_display_drivers (dir (read open search)))',
    '(allow hal_fingerprint_default vendor_sysfs_display_drivers (file (read write getattr open)))',
    '(allow init_33_0 vendor_sysfs_display_drivers (file (setattr)))',
    '(allow vendor_init_33_0 vendor_sysfs_display_drivers (file (setattr)))',
    '(allow system_server_33_0 vendor_sysfs_display_drivers (dir (search)))',
    '(allow system_server_33_0 vendor_sysfs_display_drivers (file (read getattr open)))',
    '(allow system_server_33_0 vendor_hal_touchfeature_service (service_manager (find)))',
    '(allow system_server_33_0 vendor_hal_displayfeature_service (service_manager (find)))',
    '(allow platform_app_33_0 vendor_hal_touchfeature_service (service_manager (find)))',
    '(allow platform_app_33_0 vendor_hal_displayfeature_service (service_manager (find)))',
    '(allow system_app_33_0 vendor_hal_touchfeature_service (service_manager (find)))',
    '(allow system_app_33_0 vendor_hal_displayfeature_service (service_manager (find)))',
    '(allow system_server_33_0 hal_fingerprint_default (binder (call transfer)))',
    '(allow platform_app_33_0 hal_fingerprint_default (binder (call transfer)))',
    '(allow system_app_33_0 hal_fingerprint_default (binder (call transfer)))',
    '(allow hal_fingerprint_default system_server_33_0 (binder (call transfer)))',
    '(allow hal_fingerprint_default platform_app_33_0 (binder (call transfer)))',
    '(allow hal_fingerprint_default system_app_33_0 (binder (call transfer)))',
    # HyperOS 4 IMiCharge V2 AIDL bridge (running in hal_health_default domain)
    '(type vendor_hal_micharge_service)',
    '(roletype object_r vendor_hal_micharge_service)',
    '(typeattributeset service_manager_type (vendor_hal_micharge_service))',
    '(typeattributeset hal_service_type (vendor_hal_micharge_service))',
    '(allow hal_health_default servicemanager_33_0 (binder (call transfer)))',
    '(allow servicemanager_33_0 hal_health_default (dir (search)))',
    '(allow servicemanager_33_0 hal_health_default (file (read open)))',
    '(allow servicemanager_33_0 hal_health_default (process (getattr)))',
    '(allow hal_health_default vendor_hal_micharge_service (service_manager (add find)))',
    '(allow hal_health_default self (binder (call transfer)))',
    '(allow hal_health_default sysfs_33_0 (dir (read open search)))',
    '(allow hal_health_default sysfs_33_0 (file (read getattr open)))',
    '(allow hal_health_default sysfs_33_0 (lnk_file (read getattr)))',
    '(allow system_app_33_0 vendor_sysfs_usb_supply (dir (search)))',
    '(allow system_app_33_0 vendor_sysfs_usb_supply (file (read getattr open)))',
    '(allow system_app_33_0 vendor_sysfs_battery_supply (dir (search)))',
    '(allow system_app_33_0 vendor_sysfs_battery_supply (file (read getattr open)))',
    '(allow system_server_33_0 vendor_hal_micharge_service (service_manager (find)))',
    '(allow platform_app_33_0 vendor_hal_micharge_service (service_manager (find)))',
    '(allow system_app_33_0 vendor_hal_micharge_service (service_manager (find)))',
    '(allow priv_app_33_0 vendor_hal_micharge_service (service_manager (find)))',
    '(allow system_server_33_0 hal_health_default (binder (call transfer)))',
    '(allow platform_app_33_0 hal_health_default (binder (call transfer)))',
    '(allow system_app_33_0 hal_health_default (binder (call transfer)))',
    '(allow priv_app_33_0 hal_health_default (binder (call transfer)))',
    '(allow hal_health_default system_server_33_0 (binder (call transfer)))',
    '(allow hal_health_default platform_app_33_0 (binder (call transfer)))',
    '(allow hal_health_default system_app_33_0 (binder (call transfer)))',
    '(allow hal_health_default priv_app_33_0 (binder (call transfer)))',
    # HyperOS 4 Settings haptic page (com.android.settings, system_app) talks to
    # IVibrator/default directly (vendor.hardware.vibratorfeature.Vibrator.setAmplitude);
    # stock Xiaomi vendor carries the same grant. Without it the call fails with
    # DeadObjectException ("Transaction failed on small parcel").
    '(allow system_app_33_0 hal_vibrator_default (binder (call transfer)))',
    # Allow HyperOS 4 Taiyi AI service (com.xiaomi.aiservice, priv_app_36) and platform_app
    # to obtain /dev/adsprpc-smd FDs via vendor_dspservice (vendor.qti.hardware.dsp@1.0)
    # for SM8550 Hexagon V73 QNN HTP inference (depth wallpaper segmentation, OCR, etc.)
    '(typeattributeset vendor_hal_dspmanager_client (priv_app_33_0 platform_app_33_0))',
    '(typeattributeset mlstrustedsubject (vendor_dspservice))',
    # Meizu 20 INFINITY AIDL IFace V3 bridge (vendor.meizu.face_bridge in vendor_biometricsface domain)
    '(allow vendor_biometricsface servicemanager_33_0 (binder (call transfer)))',
    '(allow servicemanager_33_0 vendor_biometricsface (dir (search)))',
    '(allow servicemanager_33_0 vendor_biometricsface (file (read open)))',
    '(allow servicemanager_33_0 vendor_biometricsface (process (getattr)))',
    '(allow vendor_biometricsface self (binder (call transfer)))',
    '(allow vendor_biometricsface dmabuf_heap_device_33_0 (dir (ioctl read getattr lock open watch watch_reads search)))',
    '(allow vendor_biometricsface vendor_dmabuf_qseecom_heap_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))',
    '(allow vendor_biometricsface vendor_dmabuf_qseecom_ta_heap_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))',
    '(allow vendor_biometricsface dmabuf_system_heap_device_33_0 (chr_file (ioctl read getattr lock map open watch watch_reads)))',
    '(allow vendor_biometricsface cameraserver_33_0 (binder (call transfer)))',
    '(allow cameraserver_33_0 vendor_biometricsface (binder (call transfer)))',
    '(allow vendor_biometricsface cameraserver_33_0 (fd (use)))',
    '(allow cameraserver_33_0 vendor_biometricsface (fd (use)))',
    '(allow vendor_biometricsface surfaceflinger_33_0 (fd (use)))',
    '(allow surfaceflinger_33_0 vendor_biometricsface (fd (use)))',
    '(allow vendor_biometricsface hal_graphics_allocator_default (fd (use)))',
    '(allow vendor_biometricsface gpu_device_33_0 (chr_file (ioctl read write getattr lock append map open watch watch_reads)))',
    '(allow vendor_biometricsface vendor_hal_perf_hwservice (hwservice_manager (find)))',
    '(allow vendor_biometricsface vendor_hal_perf_default (binder (call transfer)))',
    # Pure-SW Dolby Atmos DMS@2.0 (running in hal_audio_default domain) + AudioFlinger DAX version prop
    '(type hal_dms_hwservice)',
    '(roletype object_r hal_dms_hwservice)',
    '(typeattributeset hwservice_manager_type (hal_dms_hwservice))',
    '(allow hal_audio_default hal_dms_hwservice (hwservice_manager (add find)))',
    '(allow hal_audio_default hidl_base_hwservice_33_0 (hwservice_manager (add)))',
    '(allow hal_audio_default self (binder (call transfer)))',
    '(allow hal_audio_default vendor_data_file_33_0 (dir (ioctl read write create getattr setattr lock append open watch watch_reads add_name remove_name search)))',
    '(allow hal_audio_default vendor_data_file_33_0 (file (ioctl read write create getattr setattr lock append map unlink open watch watch_reads)))',
    '(allow hal_audio_default property_socket_33_0 (sock_file (write)))',
    '(allow hal_audio_default init_33_0 (unix_stream_socket (connectto)))',
    '(allow hal_audio_default vendor_audio_prop (property_service (set)))',
    '(allow hal_audio_default vendor_audio_prop (file (read getattr map open)))',
    '(allow audioserver_33_0 vendor_audio_prop (file (read getattr map open)))',
    '(allow audioserver_33_0 hal_dms_hwservice (hwservice_manager (find)))',
    '(allow mediacodec hal_dms_hwservice (hwservice_manager (find)))',
    '(allow mediacodec hal_audio_default (binder (call transfer)))',
    '(allow hal_audio_default mediacodec (binder (call transfer)))',
    '(allow mediacodec hal_audio_default (fd (use)))',
    '(allow hal_audio_default mediacodec (fd (use)))',
    '(allow platform_app_33_0 hal_dms_hwservice (hwservice_manager (find)))',
    '(allow platform_app_33_0 hal_audio_default (binder (call transfer)))',
    '(allow hal_audio_default platform_app_33_0 (binder (call transfer)))',
    '(allow platform_app_33_0 hal_audio_default (fd (use)))',
    '(allow hal_audio_default platform_app_33_0 (fd (use)))',
    '(allow system_app_33_0 hal_dms_hwservice (hwservice_manager (find)))',
    '(allow system_app_33_0 hal_audio_default (binder (call transfer)))',
    '(allow hal_audio_default system_app_33_0 (binder (call transfer)))',
    '(allow system_app_33_0 hal_audio_default (fd (use)))',
    '(allow hal_audio_default system_app_33_0 (fd (use)))',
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
# - vendor.biomertics.face-hal-1-0-default (replaced by AIDL V3 vendor.meizu.face_bridge)
ENABLE_MILLET="$ENABLE_MILLET" python3 - "$VENDOR/etc/init/hw/init.qcom.rc" "$SYSEXT/etc/init/init.launch_boost.rc" "$SYSEXT/etc/init/init.milletmonitor.rc" "$VENDOR/etc/init/android.hardware.nfc@1.2-service-st.rc" "$VENDOR/etc/init/vendor.xingji.hardware.biometrics.face@1.0-service.rc" <<'PYEOF'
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
import os
if os.environ.get("ENABLE_MILLET", "1") != "1":
    disable_service(sys.argv[3], "millet_monitor")
else:
    print(f"Keeping millet_monitor enabled in {sys.argv[3]} (ENABLE_MILLET=1).")
disable_service(sys.argv[4], "nfc_hal_service")
disable_service(sys.argv[5], "vendor.biomertics.face-hal-1-0-default")
PYEOF

# Performance & power userspace fixes (MGLRU, bwmon sample_ms, CPU hwmin floors, UFS I/O scheduler, ZRAM double-init, perfboostsconfig FPS mapping):
# - init.rc: disable Xiaomi OOT SmartCache trigger that zeroes /sys/kernel/mm/lru_gen/enabled (even on dirty flash)
# - init.kernel.post_boot-kalama.sh: raise bwmon-llcc/ddr sample_ms 4 -> 20 ms (50 Hz vs 250 Hz, stays well
#   under 16-bit HW threshold limit thres_lim=65535 for count_unit=0x10000 and evenly divides window_ms=40)
#   and lower idle CPU scaling_min_freq floors to actual SM8550 EPSS hwmin (307200/499200/595200)
# - init.kernel.post_boot.sh & perfservice.rc: prevent vendor ZRAM init from racing/colliding with Android 17 mmd_setup
# - init.qti.kernel.rc: switch UFS sda..sdh scheduler from BFQ to mq-deadline (lower per-I/O CPU/lock overhead)
# - perfboostsconfig.xml: map unsupported panel FPS buckets to nearest native NT37290_BOE tiers
#   (30->30, 45->60, 60->60, 90->120, 120+->120) and align 120+ memlat sample_ms 8->12 (kernel MIN_SAMPLE_MS=12)
python3 - \
  "$SYS/etc/init/hw/init.rc" \
  "$VENDOR/bin/init.kernel.post_boot-kalama.sh" \
  "$VENDOR/bin/init.kernel.post_boot.sh" \
  "$VENDOR/etc/init/hw/init.qti.kernel.rc" \
  "$SYSEXT/etc/init/perfservice.rc" \
  "$VENDOR/etc/perf/perfboostsconfig.xml" <<'PYEOF'
import re
import sys
import xml.etree.ElementTree as ET

init_rc, post_boot_kalama, post_boot, qti_kernel_rc, perfservice_rc, perfboosts_xml = sys.argv[1:]

# 1. Keep MGLRU enabled: comment out SmartCache trigger in system init.rc
with open(init_rc, "r", encoding="utf-8") as f:
    txt = f.read()
smartcache_pat = re.compile(
    r"(on property:persist\.sys\.stability\.SmartCacheEnable=true\n"
    r"[ \t]+write /sys/kernel/mm/lru_gen/enabled 0\n)"
)
txt_new, n = smartcache_pat.subn(
    lambda m: "".join(f"# disabled (keep MGLRU enabled): {l}" for l in m.group(1).splitlines(True)),
    txt,
)
assert n == 1, f"Expected 1 SmartCache lru_gen block in {init_rc}, found {n}"
assert not re.search(r"^[ \t]*write\s+/sys/kernel/mm/lru_gen/enabled\s+0\b", txt_new, re.M), \
    f"Active lru_gen disable still present in {init_rc}"
with open(init_rc, "w", encoding="utf-8") as f:
    f.write(txt_new)
print(f"Patched {init_rc}: disabled SmartCache MGLRU override.")

# 2. Tune bwmon-llcc/ddr sample_ms (4 -> 20 ms) and CPU scaling_min_freq floors
with open(post_boot_kalama, "r", encoding="utf-8") as f:
    txt = f.read()
repls = [
    ("echo 4 > $llccbw/sample_ms", "echo 20 > $llccbw/sample_ms"),
    ("echo 4 > $ddrbw/sample_ms", "echo 20 > $ddrbw/sample_ms"),
    (
        "echo 556800 > /sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq",
        "echo 307200 > /sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq",
    ),
    (
        "echo 537600 > /sys/devices/system/cpu/cpufreq/policy3/scaling_min_freq",
        "echo 499200 > /sys/devices/system/cpu/cpufreq/policy3/scaling_min_freq",
    ),
    (
        "echo 748800 > /sys/devices/system/cpu/cpufreq/policy7/scaling_min_freq",
        "echo 595200 > /sys/devices/system/cpu/cpufreq/policy7/scaling_min_freq",
    ),
]
for old, new in repls:
    cnt = txt.count(old)
    assert cnt == 1, f"Expected 1 occurrence of {old!r} in {post_boot_kalama}, found {cnt}"
    txt = txt.replace(old, new, 1)
with open(post_boot_kalama, "w", encoding="utf-8") as f:
    f.write(txt)
print(f"Patched {post_boot_kalama}: bwmon sample_ms=20 and CPU hwmin floors (307200/499200/595200).")

# 3. Guard vendor ZRAM setup against racing with Android 17 mmd_setup
with open(post_boot, "r", encoding="utf-8") as f:
    txt = f.read()
zram_old = """\tif [ -f /sys/block/zram0/disksize ]; then
\t\tif [ -f /sys/block/zram0/use_dedup ]; then
\t\t\techo 1 > /sys/block/zram0/use_dedup
\t\tfi
\t\techo "$zRamSizeMB""$diskSizeUnit" > /sys/block/zram0/disksize

\t\t# ZRAM may use more memory than it saves if SLAB_STORE_USER
\t\t# debug option is enabled.
\t\tif [ -e /sys/kernel/slab/zs_handle ]; then
\t\t\techo 0 > /sys/kernel/slab/zs_handle/store_user
\t\tfi
\t\tif [ -e /sys/kernel/slab/zspage ]; then
\t\t\techo 0 > /sys/kernel/slab/zspage/store_user
\t\tfi

\t\tmkswap /dev/block/zram0
\t\tswapon /dev/block/zram0 -p 32758
\tfi"""
zram_new = """\t# ZRAM may use more memory than it saves if SLAB_STORE_USER
\t# debug option is enabled.
\tif [ -e /sys/kernel/slab/zs_handle ]; then
\t\techo 0 > /sys/kernel/slab/zs_handle/store_user
\tfi
\tif [ -e /sys/kernel/slab/zspage ]; then
\t\techo 0 > /sys/kernel/slab/zspage/store_user
\tfi

\t# Skip legacy vendor zram0 setup when Android 17 mmd_setup manages zram0 or zram0 is already initialized
\tzram_disable=`getprop vendor.zram.disable`
\tmmd_enabled=`getprop mmd.enabled_aconfig`
\tzram_cur_sz=`cat /sys/block/zram0/disksize 2>/dev/null`
\tif [ "$zram_disable" != "1" ] && [ "$mmd_enabled" != "true" ] && [ "${zram_cur_sz:-0}" = "0" ] && [ -f /sys/block/zram0/disksize ]; then
\t\tif [ -f /sys/block/zram0/use_dedup ]; then
\t\t\techo 1 > /sys/block/zram0/use_dedup
\t\tfi
\t\techo "$zRamSizeMB""$diskSizeUnit" > /sys/block/zram0/disksize
\t\tmkswap /dev/block/zram0
\t\tswapon /dev/block/zram0 -p 32758
\tfi"""
assert txt.count(zram_old) == 1, f"Expected exact zram0 block in {post_boot}"
txt = txt.replace(zram_old, zram_new, 1)
with open(post_boot, "w", encoding="utf-8") as f:
    f.write(txt)
print(f"Patched {post_boot}: guarded vendor zram0 setup against mmd_setup race.")

# 4. Switch UFS block scheduler from bfq to mq-deadline and drop BFQ-only slice_idle writes
with open(qti_kernel_rc, "r", encoding="utf-8") as f:
    txt = f.read()
txt, n_sched = re.subn(
    r"^([ \t]*write /sys/block/sd[a-h]/queue/scheduler )bfq$",
    r"\1mq-deadline",
    txt,
    flags=re.M,
)
assert n_sched == 8, f"Expected 8 sd[a-h] bfq scheduler lines in {qti_kernel_rc}, found {n_sched}"
txt, n_slice = re.subn(
    r"^([ \t]*)(write /sys/block/sd[a-h]/queue/iosched/slice_idle 0)$",
    r"\1# disabled (mq-deadline): \2",
    txt,
    flags=re.M,
)
assert n_slice == 8, f"Expected 8 sd[a-h] slice_idle lines in {qti_kernel_rc}, found {n_slice}"
with open(qti_kernel_rc, "w", encoding="utf-8") as f:
    f.write(txt)
print(f"Patched {qti_kernel_rc}: UFS sd[a-h] scheduler bfq -> mq-deadline.")

# 5. Comment out nonexistent /vendor/etc/fstab.default swapon_all in perfservice.rc
with open(perfservice_rc, "r", encoding="utf-8") as f:
    txt = f.read()
swapon_old = "    swapon_all /vendor/etc/fstab.default\n"
assert txt.count(swapon_old) == 1, f"Expected swapon_all fstab.default in {perfservice_rc}"
txt = txt.replace(swapon_old, "    # disabled (absent on m2392 vendor; mmd_setup owns zram): swapon_all /vendor/etc/fstab.default\n", 1)
with open(perfservice_rc, "w", encoding="utf-8") as f:
    f.write(txt)
print(f"Patched {perfservice_rc}: disabled nonexistent fstab.default swapon_all.")

# 6. Nearest-tier FPS mapping in vendor/etc/perf/perfboostsconfig.xml for BOE NT37290 (30/60/120 Hz):
#    30->30, 45->60, 60->60, 90->120, 120+->120, plus memlat sample_ms 8->12 on 120+ FPS Update/Immediate hints.
with open(perfboosts_xml, "r", encoding="utf-8") as f:
    pb_txt = f.read()

cfg_re = re.compile(r"<Config\b[^>]*/>", re.S)
attr_re = re.compile(r'(\b\w+)="([^"]*)"')
res_attr_re = re.compile(r'(Resources=")([^"]*)(")')
fps_tier_map = {"45": "60", "90": "120", "144": "120", "180": "120", "240": "120"}
type_fps_ids = {"0x00001094", "0x0000109B"}

def parse_attrs(tag_text):
    return dict(attr_re.findall(tag_text))

def align_memlat_120(res_str):
    return re.sub(r"\b0x43468000,\s*8\b", "0x43468000, 12", res_str)

# First pass: collect canonical 60 and 120 Resources per section (preserving exact formatting)
canon_type_res = {}   # (Id, canonical_fps) -> Resources string
canon_fps_res = {}    # (Id, Type, canonical_fps) -> Resources string

for m in cfg_re.finditer(pb_txt):
    attrs = parse_attrs(m.group(0))
    if attrs.get("Target") != "kalama":
        continue
    cid = attrs.get("Id", "")
    ctype = attrs.get("Type", "")
    cfps = attrs.get("Fps")
    cres = attrs.get("Resources", "")
    if cid in type_fps_ids and ctype in ("60", "120"):
        canon_type_res[(cid, ctype)] = align_memlat_120(cres) if ctype == "120" else cres
    elif cfps is not None:
        fps_tokens = [tok.strip() for tok in cfps.split(",")]
        for tier in ("60", "120"):
            if tier in fps_tokens:
                canon_fps_res[(cid, ctype, tier)] = cres

# Second pass: idempotently rewrite Resources on target kalama FPS buckets while preserving comments/layout
patched_configs = 0
def rewrite_cfg(m):
    global patched_configs
    tag = m.group(0)
    attrs = parse_attrs(tag)
    if attrs.get("Target") != "kalama":
        return tag
    cid = attrs.get("Id", "")
    ctype = attrs.get("Type", "")
    cfps = attrs.get("Fps")
    new_res = None
    if cid in type_fps_ids:
        if ctype == "120":
            new_res = canon_type_res[(cid, "120")]
        elif ctype in fps_tier_map:
            new_res = canon_type_res[(cid, fps_tier_map[ctype])]
    elif cfps is not None:
        fps_tokens = [tok.strip() for tok in cfps.split(",")]
        if len(fps_tokens) == 1 and fps_tokens[0] in fps_tier_map:
            target_tier = fps_tier_map[fps_tokens[0]]
            if (cid, ctype, target_tier) in canon_fps_res:
                new_res = canon_fps_res[(cid, ctype, target_tier)]
    if new_res is None or new_res == attrs.get("Resources", ""):
        return tag
    new_tag, n_sub = res_attr_re.subn(lambda rm: rm.group(1) + new_res + rm.group(3), tag, count=1)
    assert n_sub == 1, f"Failed to rewrite Resources in {cid}/{ctype}/{cfps}"
    patched_configs += 1
    return new_tag

pb_new = cfg_re.sub(rewrite_cfg, pb_txt)
assert patched_configs > 0 or pb_new == pb_txt
with open(perfboosts_xml, "w", encoding="utf-8") as f:
    f.write(pb_new)

# Validate resulting XML parses cleanly and every kalama FPS bucket matches nearest native tier
pb_root = ET.parse(perfboosts_xml).getroot()
def norm_res(s):
    return " ".join(s.split())

by_type_id = {}
by_fps_group = {}
for cfg in pb_root.iter("Config"):
    a = cfg.attrib
    if a.get("Target") != "kalama":
        continue
    cid, ctype, cfps = a.get("Id", ""), a.get("Type", ""), a.get("Fps")
    res_n = norm_res(a.get("Resources", ""))
    if cid in type_fps_ids:
        by_type_id[(cid, ctype)] = res_n
    elif cfps is not None:
        for tok in [t.strip() for t in cfps.split(",")]:
            by_fps_group[(cid, ctype, tok)] = res_n

for cid in sorted(type_fps_ids):
    expected_120 = "0x40CA4000, 2, 0x43468000, 12, 0x40C74000, 7, 0x40408000, 3, 0x40800100, 600, 0x40CC8000, 119"
    assert by_type_id[(cid, "30")] == "0x40CA4000, 8, 0x43468000, 32", f"{cid} Type=30 mismatch"
    assert by_type_id[(cid, "45")] == by_type_id[(cid, "60")], f"{cid} Type=45 != Type=60"
    assert by_type_id[(cid, "120")] == expected_120, f"{cid} Type=120 mismatch: {by_type_id[(cid, '120')]}"
    for src in ("90", "144", "180", "240"):
        assert by_type_id[(cid, src)] == expected_120, f"{cid} Type={src} != Type=120"
assert by_type_id[("0x00001094", "45")] == "0x40CA4000, 4, 0x42804000, 5, 0x43468000, 16"
assert by_type_id[("0x0000109B", "45")] == "0x40CA4000, 4, 0x43468000, 16"

for (cid, ctype, fps), res_n in sorted(by_fps_group.items()):
    if fps in fps_tier_map:
        tgt = fps_tier_map[fps]
        assert res_n == by_fps_group[(cid, ctype, tgt)], f"{cid} Type={ctype} Fps={fps} != Fps={tgt}"

print(f"Patched & verified {perfboosts_xml}: {patched_configs} Config blocks updated for 30/60/120 Hz mapping.")
PYEOF

# Comment out SM8750/SM8850-specific tango / cust_erofs / ST-NFC / SmartCache / MGLRU / core-affinity / QSPM / empty Flyme use_vulkan props
sed -i -E 's/^(tango\.(enabled|debug|pretrans[^=]*)=)/# \1/' "$SYS_BP"
sed -i -E 's/^(media\.settings\.xml=)/# \1/' "$SYS_BP"
sed -i -E 's/^(ro\.nfc\.st\.oldFW=)/# \1/' "$SYS_BP" "$PROD_BP"
sed -i -E 's/^(ro\.vendor\.nfc\.reader_only=)/# \1/' "$SYS_BP" "$PROD_BP"
sed -i -E 's/^(persist\.sys\.powmillet\.enable=)/# \1/' "$PROD_BP"
sed -i -E 's/^(ro\.miui\.(cust_erofs|preinstall_to_data|product_to_cust|cust_img_path)=)/# \1/' "$PROD_BP"
sed -i -E 's/^(persist\.sys\.stability\.SmartCacheEnable=)/# \1/' "$PROD_BP"
sed -i -E 's/^(persist\.device_config\.mglru_native\.lru_gen_config=)/# \1/' "$PROD_BP"
sed -i -E 's/^(persist\.sf\.force_setaffinity\.bigcore=)/# \1/' "$PROD_BP"
sed -i -E 's/^(ro\.miui\.affinity\.(sfui|sfre)=)/# \1/' "$PROD_BP"
sed -i -E 's/^(persist\.sys\.dexpreload\.(big_prime_cores|other_cores)=)/# \1/' "$PROD_BP"
sed -i -E 's/^(ro\.display\.enable_pwm_switch=)/# \1/' "$PROD_BP"
sed -i -E 's/^(ro\.vendor\.qspm\.enable=)/# \1/' "$VENDOR_BP"
sed -i -E 's/^(ro\.hwui\.use_vulkan=)/# \1/' "$VENDOR_BP"
# Align stock Flyme vendor security patch (2022-11-05) with system/init_boot OS_PATCH_LEVEL
# (required for Android 13+ Play Integrity / Key Attestation < 1-year patchlevel coherence)
sed -i -E "s/^ro\.vendor\.build\.security_patch=.*/ro.vendor.build.security_patch=${OS_PATCH_LEVEL}-01/" "$VENDOR_BP"
grep -q "^ro\.vendor\.build\.security_patch=${OS_PATCH_LEVEL}-01$" "$VENDOR_BP" || {
  echo "ro.vendor.build.security_patch=${OS_PATCH_LEVEL}-01" >> "$VENDOR_BP"
}

# Remove import lines from odm/etc/build.prop
sed -i '/^import[[:space:]]/d' "$ODM_BP"

{ printf '\n'; cat "$FIXES/system.build.prop"; } >> "$SYS_BP"
{ printf '\n'; cat "$FIXES/system_ext.build.prop"; } >> "$SYSEXT_BP"
if [ "$ENABLE_MILLET" = "1" ]; then
  cat >> "$SYSEXT_BP" <<'MILLETP'
# Enable HyperOS Millet kernel freezer monitor (CONFIG_MILLET=y, NETLINK_MILLET=31)
persist.sys.powmillet.enable=true
MILLETP
else
  cat >> "$SYSEXT_BP" <<'MILLETP'
# Disable Xiaomi OOT millet kernel freezer monitor (ENABLE_MILLET=0)
persist.sys.powmillet.enable=false
MILLETP
fi
{ printf '\n'; cat "$FIXES/product.build.prop"; } >> "$PROD_BP"
{ printf '\n'; cat "$FIXES/vendor.build.prop"; } >> "$VENDOR_BP"
if [ "$ENABLE_EARLY_ADB" = "1" ]; then
  echo "  injecting dev early-ADB / adb-root props into vendor/build.prop (ENABLE_EARLY_ADB=1) ..."
  cat >> "$VENDOR_BP" <<'ADBEOF'

# Dev bring-up early ADB / adb root props (disabled when ENABLE_EARLY_ADB=0 / --profile prod)
persist.service.adb.enable=1
persist.service.debuggable=1
persist.sys.usb.config=mtp,adb
ro.adb.secure=0
ro.secure=0
ro.debuggable=1
ADBEOF
else
  echo "  prod profile (ENABLE_EARLY_ADB=0): enforcing ADB-off default, silent logcat, log/ramdump suppression, and serial console off ..."
  # Comment out donor debug/ramdump/logcat/USB-ADB/console properties before writing clean prod defaults
  for _bp in "$SYS_BP" "$SYSEXT_BP" "$PROD_BP" "$VENDOR_BP" "$ODM_BP"; do
    sed -i -E 's/^(persist\.vendor\.ssr\.enable_ramdumps=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.sys\.qseelogd=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.sys\.offlinelog\.[^=]*=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.traced\.enable=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.logd\.logpersistd[^=]*=)/# \1/' "$_bp"
    sed -i -E 's/^((ro|persist)\.logd\.size[^=]*=)/# \1/' "$_bp"
    sed -i -E 's/^((persist\.)?log\.tag(\.[^=]*)?=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.(sys|vendor)\.usb\.config=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.service\.(adb\.enable|debuggable)=)/# \1/' "$_bp"
    sed -i -E 's/^(ro\.boot\.serialconsole=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.serial\.enable=)/# \1/' "$_bp"
    sed -i -E 's/^(persist\.vendor\.console\.silent\.config=)/# \1/' "$_bp"
  done
  cat >> "$PROD_BP" <<'PRODEOF'

# Standard production defaults (ENABLE_EARLY_ADB=0):
# 1) No early ADB; ADB disabled by default
ro.adb.secure=1
ro.secure=1
ro.debuggable=0
persist.service.adb.enable=0
persist.service.debuggable=0
persist.sys.usb.config=none
persist.vendor.usb.config=none

# 2) Silent logcat default level & minimal ring buffers
log.tag=S
persist.log.tag=S
ro.logd.size=64K
ro.logd.size.stats=64K
persist.logd.size=64K

# 3) Disable log dumping & subsystem ramdumps
ro.boot.ramdump=disable
persist.vendor.ssr.enable_ramdumps=0
persist.sys.qseelogd=false
persist.sys.offlinelog.bootlog=false
persist.sys.offlinelog.logcat=false
persist.sys.offlinelog.logcatkernel=false
persist.sys.offlinelog.poweroff_charger_log=false
persist.logd.logpersistd=off
persist.logd.logpersistd.enable=false
persist.traced.enable=0

# 4) Disable serial console (prevents init console shell & "Serial console enabled" notification)
ro.boot.serialconsole=0
persist.serial.enable=0
PRODEOF
  cat >> "$VENDOR_BP" <<'VPRODEOF'

# Production serial console silence (ENABLE_EARLY_ADB=0):
# Read by /vendor/bin/init.kernel.post_boot-kalama.sh -> echo 0 > /proc/sys/kernel/printk
persist.vendor.console.silent.config=1
VPRODEOF
  # Disable background WLAN & Meizu kernel log dumpers in production
  if [ -f "$VENDOR/etc/init/hw/init.target.rc" ]; then
    sed -i -E 's/^([[:space:]]*)(start[[:space:]]+vendor\.cnss_diag)/\1# \2/' "$VENDOR/etc/init/hw/init.target.rc"
  fi
  if [ -f "$VENDOR/etc/init/vendor.meizu.mkelog_parser.rc" ]; then
    sed -i -E 's/^([[:space:]]*)(start[[:space:]]+mkelog_parser)/\1# \2/' "$VENDOR/etc/init/vendor.meizu.mkelog_parser.rc"
  fi
  # Disable serial console auto-start & silence early kernel console printk in production
  python3 - \
    "$SYS/etc/init/hw/init.rc" \
    "$VENDOR/etc/init/hw/init.qti.kernel.rc" \
    "$VENDOR/etc/init/hw/init.xingji.overlay.rc" <<'PYEOF'
import os, re, sys

init_rc, qti_kernel_rc, xingji_overlay_rc = sys.argv[1:]

with open(init_rc, "r", encoding="utf-8") as f:
    txt = f.read()
console_pat = re.compile(
    r"(on init && property:ro\.debuggable=1\n"
    r"[ \t]+start console\n)"
)
txt_new, n = console_pat.subn(
    lambda m: "".join(f"# disabled in prod (serial console off): {l}" for l in m.group(1).splitlines(True)),
    txt,
)
assert n == 1, f"Expected 1 'start console' trigger in {init_rc}, found {n}"
assert not re.search(r"^[ \t]*start[ \t]+console\b", txt_new, re.M), \
    f"Active 'start console' still present in {init_rc}"
with open(init_rc, "w", encoding="utf-8") as f:
    f.write(txt_new)
print(f"Patched {init_rc}: disabled serial console auto-start (prod).")

if os.path.exists(qti_kernel_rc):
    with open(qti_kernel_rc, "r", encoding="utf-8") as f:
        txt = f.read()
    txt_new, n = re.subn(
        r'^([ \t]*write[ \t]+/proc/sys/kernel/printk[ \t]+)"[^"]+"',
        r'\1"0 4 1 4"',
        txt,
        flags=re.M,
    )
    assert n == 1, f"Expected 1 printk line in {qti_kernel_rc}, found {n}"
    with open(qti_kernel_rc, "w", encoding="utf-8") as f:
        f.write(txt_new)
    print(f"Patched {qti_kernel_rc}: silenced early kernel console printk (0 4 1 4).")

if os.path.exists(xingji_overlay_rc):
    with open(xingji_overlay_rc, "r", encoding="utf-8") as f:
        txt = f.read()
    txt_new, n = re.subn(
        r'^([ \t]*write[ \t]+/sys/module/printk/parameters/console_no_auto_verbose[ \t]+)0\b',
        r'\g<1>1',
        txt,
        flags=re.M,
    )
    assert n == 1, f"Expected 1 console_no_auto_verbose line in {xingji_overlay_rc}, found {n}"
    with open(xingji_overlay_rc, "w", encoding="utf-8") as f:
        f.write(txt_new)
    print(f"Patched {xingji_overlay_rc}: kept console_no_auto_verbose=1 (prod).")
PYEOF
  if grep -nE '^(ro\.debuggable=1|ro\.adb\.secure=0|ro\.secure=0|persist\.service\.adb\.enable=1|persist\.service\.debuggable=1|ro\.force\.debuggable=1|persist\.(sys|vendor)\.usb\.config=.*adb|persist\.vendor\.ssr\.enable_ramdumps=1|persist\.sys\.qseelogd=true|persist\.sys\.offlinelog\.[^=]*=true|ro\.boot\.serialconsole=1|persist\.serial\.enable=1|persist\.vendor\.console\.silent\.config=0)$' \
      "$SYS_BP" "$SYSEXT_BP" "$PROD_BP" "$VENDOR_BP" "$ODM_BP"; then
    echo "ERROR: unexpected dev/early-ADB/log-dump/serial-console prop found in prod build!" >&2
    exit 1
  fi
fi
{ printf '\n'; cat "$FIXES/odm.build.prop"; } >> "$ODM_BP"

VENDOR_PC="$VENDOR/etc/selinux/vendor_property_contexts"
{ printf '\n'; cat "$FIXES/vendor.property_contexts"; } >> "$VENDOR_PC"
PROD_PC="$PRODUCT/etc/selinux/product_property_contexts"
cat >> "$PROD_PC" <<'PCEOF'

# Flyme Wallet / UnionPay CUPTSM / SmartCard readable properties (exported_default_prop)
ro.product.cuptsm             u:object_r:exported_default_prop:s0
ro.product.flyme.             u:object_r:exported_default_prop:s0
ro.meizu.                     u:object_r:exported_default_prop:s0
ro.build.flyme.               u:object_r:exported_default_prop:s0
ro.flyme.                     u:object_r:exported_default_prop:s0
PCEOF
python3 - "$VENDOR_PC" "$PROD_PC" <<'PYEOF'
import collections, sys
for pc_path in sys.argv[1:]:
    keys = []
    with open(pc_path, "r", encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if not s or s.startswith("#"):
                continue
            keys.append(s.split()[0])
    dups = [k for k, c in collections.Counter(keys).items() if c > 1]
    assert not dups, f"Duplicate property_contexts keys in {pc_path}: {dups}"
    print(f"Verified {pc_path} ({len(keys)} entries, 0 duplicates).")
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
python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/displayconfig/display_id_4630946425541686403.xml" system_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/displayconfig/display_id_4630946425541686403_pvt.xml" system_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/displayconfig" vendor_configs_file 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/displayconfig/display_port_131.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/displayconfig/display_port_131_pvt.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "overlay/Meizu20InfBiometricOverlay.apk" vendor_overlay_file 0644
for ovl in Meizu20InfDisplayFrameworkOverlay.apk MiuiDefaultConfigOverlay.apk Meizu20InfDisplaySystemUIOverlay.apk Meizu20InfDisplayPluginOverlay.apk Meizu20InfMiSoundOverlay.apk; do
  python3 "$EROFS_CFG" set "$WORK_BUILD" product "overlay/$ovl" system_file 0644
done
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "bin/hw/vendor.dolby.hardware.dms@2.0-service" hal_audio_default_exec 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/init/vendor.dolby.hardware.dms@2.0-service.rc" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/vintf/manifest/vendor.dolby.hardware.dms@2.0-service.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/dolby" vendor_configs_file 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/dolby/dax-default.xml" vendor_configs_file 0644
for dlb_so in libdapparamstorage.so libdlbdsservice.so libdlbpreg.so \
              libstagefright_foundation-v33.so \
              vendor.dolby.hardware.dms@2.0.so vendor.dolby.hardware.dms@2.0-impl.so; do
  python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/$dlb_so" vendor_file 0644
done
for sfx_so in libswdap.so libdlbvol.so libswgamedap.so libmisoundfx_stub.so; do
  python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/soundfx/$sfx_so" vendor_file 0644
done
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "bin/hw/vendor.meizu.fod_bridge" hal_fingerprint_default_exec 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/init/vendor.meizu.fod_bridge.rc" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/vintf/manifest/vendor.meizu.fod_bridge.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "bin/hw/vendor.xiaomi.hardware.micharge-service" hal_health_default_exec 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/init/vendor.xiaomi.hardware.micharge-service.rc" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/vintf/manifest/vendor.xiaomi.hardware.micharge.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "bin/hw/vendor.meizu.face_bridge" vendor_biometricsface_exec 0755
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/init/vendor.meizu.face_bridge.rc" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/vintf/manifest/android.hardware.biometrics.face.xml" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/libmeizu_cam_prop.so" vendor_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/hw/sensors.m2392_xiaomi.so" vendor_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/sensors/hals.conf" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "etc/aac/192_HapticsVideo_24k.bin" vendor_configs_file 0644
python3 "$EROFS_CFG" set "$WORK_BUILD" odm "etc/XiaoAiTongXueMi.udm" vendor_configs_file 0644
if [ "$INCLUDE_AMBIENT_STREAMING" = "1" ]; then
  python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/permissions/privapp-permissions-ambient-streaming.xml" system_file 0644
  python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/sysconfig/google_cross_device.xml" system_file 0644
  python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/default-permissions/default-permissions-ambient-streaming.xml" system_file 0644
fi
if [ "$ENABLE_BUILTIN_PIF" = "1" ]; then
  python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/pif.json" system_file 0644
fi
if [ "$INCLUDE_SU_MANAGER" = "1" ]; then
  python3 "$EROFS_CFG" set "$WORK_BUILD" system "system/bin/m2392-su-manager-selfheal.sh" system_file 0755
  python3 "$EROFS_CFG" set "$WORK_BUILD" system "system/etc/init/m2392-su-manager-selfheal.rc" system_file 0644
fi
if [ "$INCLUDE_KSU_MODULES" = "1" ]; then
  python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/hw/vulkan.df_proxy.so" same_process_hal_file 0644
  python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/egl/libEGL_df_proxy.so" same_process_hal_file 0644
  python3 "$EROFS_CFG" set "$WORK_BUILD" vendor "lib64/egl/libGLESv2_df_proxy.so" same_process_hal_file 0644
  python3 "$EROFS_CFG" set "$WORK_BUILD" product "etc/m2392_ksu/ksud" system_file 0755
  python3 "$EROFS_CFG" set "$WORK_BUILD" system "system/bin/m2392-ksu-seed.sh" system_file 0755
  python3 "$EROFS_CFG" set "$WORK_BUILD" system "system/etc/init/m2392-ksu-seed.rc" system_file 0644
fi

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
python3 "$UNPACK_BOOTIMG" --boot_img "$DONOR_IMG/init_boot.img" --out "$WORK_BUILD/init_boot_unpack"
INIT_RAMDISK="$WORK_BUILD/init_boot_unpack/ramdisk"
if [ "$ENABLE_EARLY_ADB" = "1" ] && [ -f "$FIXES/adb_debug.prop" ]; then
  echo "  injecting /force_debuggable and /adb_debug.prop into init_boot ramdisk (ENABLE_EARLY_ADB=1) ..."
  rm -rf "$WORK_BUILD/init_boot_ramdisk_fs"
  mkdir -p "$WORK_BUILD/init_boot_ramdisk_fs"
  (
    cd "$WORK_BUILD/init_boot_ramdisk_fs"
    lz4 -dc "$INIT_RAMDISK" | cpio -idmu --quiet
    : > force_debuggable
    cp -f "$FIXES/adb_debug.prop" adb_debug.prop
    chmod 0644 force_debuggable adb_debug.prop
    find . | sed 's|^\./||' | sed '/^\.$/d' | LC_ALL=C sort | cpio -H newc -R 0:0 -o --quiet
  ) | lz4 -l -9 > "$WORK_BUILD/init_boot_unpack/ramdisk_debug.lz4"
  INIT_RAMDISK="$WORK_BUILD/init_boot_unpack/ramdisk_debug.lz4"
fi
python3 "$MKBOOTIMG" \
  --header_version 4 \
  --ramdisk "$INIT_RAMDISK" \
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
