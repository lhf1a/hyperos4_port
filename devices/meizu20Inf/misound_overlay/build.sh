#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SDK_BT="/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1"
AAPT2="$SDK_BT/aapt2"
ZIPALIGN="$SDK_BT/zipalign"
APKSIGNER="$SDK_BT/apksigner"
ANDROID_JAR="/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar"
HAOTIAN_FW_RES="$HERE/../../../../haotian_os4/fs/system/system/framework/framework-res.apk"
HAOTIAN_MISOUND="$HERE/../../../../haotian_os4/fs/product/app/MiSound/MiSound.apk"
if [ -f "$HAOTIAN_FW_RES" ]; then
  FW_RES="$HAOTIAN_FW_RES"
else
  FW_RES="$ANDROID_JAR"
fi
KEYSTORE="$HERE/../biometric_overlay/overlay_testkey.jks"

NAME="Meizu20InfMiSoundOverlay"
SRC_DIR="$HERE/$NAME"
OUT_APK="$HERE/${NAME}.apk"
BUILD_DIR="$HERE/build/$NAME"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

"$AAPT2" compile --dir "$SRC_DIR/res" -o "$BUILD_DIR/res.zip"
"$AAPT2" link \
  -I "$FW_RES" \
  -I "$HAOTIAN_MISOUND" \
  --manifest "$SRC_DIR/AndroidManifest.xml" \
  --min-sdk-version 33 \
  --target-sdk-version 35 \
  -o "$BUILD_DIR/unsigned.apk" \
  "$BUILD_DIR/res.zip"
"$ZIPALIGN" -f -p 4 "$BUILD_DIR/unsigned.apk" "$BUILD_DIR/aligned.apk"
"$APKSIGNER" sign \
  --ks "$KEYSTORE" \
  --ks-key-alias overlay \
  --ks-pass pass:android \
  --key-pass pass:android \
  --out "$OUT_APK" \
  "$BUILD_DIR/aligned.apk"
rm -f "${OUT_APK}.idsig"
echo "Built $OUT_APK ($(stat -c%s "$OUT_APK") bytes)"
