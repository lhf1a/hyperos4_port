#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -n "${ANDROID_BUILD_TOOLS:-}" ] && [ -x "$ANDROID_BUILD_TOOLS/aapt2" ]; then
  SDK_BT="$ANDROID_BUILD_TOOLS"
elif command -v aapt2 >/dev/null 2>&1; then
  SDK_BT="$(dirname "$(command -v aapt2)")"
else
  SDK_BT="/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1"
fi
AAPT2="$SDK_BT/aapt2"
ZIPALIGN="$SDK_BT/zipalign"
APKSIGNER="$SDK_BT/apksigner"
if [ -n "${ANDROID_PLATFORM_JAR:-}" ] && [ -f "$ANDROID_PLATFORM_JAR" ]; then
  ANDROID_JAR="$ANDROID_PLATFORM_JAR"
else
  ANDROID_JAR="/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar"
fi
HAOTIAN_FW_RES="$HERE/../../../../haotian_os4/fs/system/system/framework/framework-res.apk"
HAOTIAN_MIUI_RES="$HERE/../../../../haotian_os4/fs/system_ext/framework/framework-ext-res/framework-ext-res.apk"
if [ -f "$HAOTIAN_FW_RES" ]; then
  FW_RES="$HAOTIAN_FW_RES"
else
  FW_RES="$ANDROID_JAR"
fi
KEYSTORE="$HERE/../biometric_overlay/overlay_testkey.jks"

build_rro() {
  local name="$1"
  shift || true
  local extra_includes=("$@")
  local src_dir="$HERE/$name"
  local out_apk="$HERE/${name}.apk"
  local build_dir="$HERE/build/$name"

  rm -rf "$build_dir"
  mkdir -p "$build_dir"

  "$AAPT2" compile --dir "$src_dir/res" -o "$build_dir/res.zip"
  "$AAPT2" link \
    -I "$FW_RES" \
    "${extra_includes[@]}" \
    --manifest "$src_dir/AndroidManifest.xml" \
    --min-sdk-version 33 \
    --target-sdk-version 35 \
    -o "$build_dir/unsigned.apk" \
    "$build_dir/res.zip"
  "$ZIPALIGN" -f -p 4 "$build_dir/unsigned.apk" "$build_dir/aligned.apk"
  "$APKSIGNER" sign \
    --ks "$KEYSTORE" \
    --ks-key-alias overlay \
    --ks-pass pass:android \
    --key-pass pass:android \
    --out "$out_apk" \
    "$build_dir/aligned.apk"
  rm -f "${out_apk}.idsig"
  echo "Built $out_apk ($(stat -c%s "$out_apk") bytes)"
}

build_rro Meizu20InfDisplayFrameworkOverlay
if [ -f "$HAOTIAN_MIUI_RES" ]; then
  build_rro Meizu20InfDisplayMiuiOverlay -I "$HAOTIAN_MIUI_RES"
else
  build_rro Meizu20InfDisplayMiuiOverlay
fi
build_rro Meizu20InfDisplaySystemUIOverlay
build_rro Meizu20InfDisplayPluginOverlay
