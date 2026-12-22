#!/usr/bin/env bash
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SDK_ROOT="${ANDROID_SDK_ROOT:-/home/kanoyami/nte-ue-gradle/sdk}"
BUILD_TOOLS="${ANDROID_BUILD_TOOLS:-$SDK_ROOT/build-tools/35.0.1}"
ANDROID_JAR="${ANDROID_PLATFORM_JAR:-$SDK_ROOT/platforms/android-35/android.jar}"

AAPT2="$BUILD_TOOLS/aapt2"
D8="$BUILD_TOOLS/d8"
ZIPALIGN="$BUILD_TOOLS/zipalign"
APKSIGNER="$BUILD_TOOLS/apksigner"

KEYSTORE="$HERE/camera_parallel_stub_key.jks"
OUT_APK="$HERE/MiuiCameraParallelStub.apk"
BUILD_DIR="$HERE/build"

for f in "$AAPT2" "$D8" "$ZIPALIGN" "$APKSIGNER" "$ANDROID_JAR"; do
  [ -e "$f" ] || { echo "Missing required SDK tool/jar: $f" >&2; exit 1; }
done

if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair \
    -keystore "$KEYSTORE" \
    -storepass android \
    -keypass android \
    -alias cameraparallelstub \
    -keyalg RSA \
    -keysize 2048 \
    -validity 10000 \
    -dname "CN=m2392 CameraParallel Stub, OU=HyperOS4Port, O=m2392, L=CN, ST=CN, C=CN"
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/classes" "$BUILD_DIR/dex"

mapfile -t JAVA_FILES < <(find "$HERE/src" -name '*.java' | LC_ALL=C sort)
javac --release 11 -cp "$ANDROID_JAR" -d "$BUILD_DIR/classes" "${JAVA_FILES[@]}"

mapfile -t CLASS_FILES < <(find "$BUILD_DIR/classes" -name '*.class' | LC_ALL=C sort)
"$D8" --min-api 33 --lib "$ANDROID_JAR" --output "$BUILD_DIR/dex" "${CLASS_FILES[@]}"

if [ -d "$HERE/res" ]; then
  "$AAPT2" compile --dir "$HERE/res" -o "$BUILD_DIR/res.zip"
  "$AAPT2" link \
    -I "$ANDROID_JAR" \
    --manifest "$HERE/AndroidManifest.xml" \
    --min-sdk-version 33 \
    --target-sdk-version 35 \
    -o "$BUILD_DIR/base.apk" \
    "$BUILD_DIR/res.zip"
else
  "$AAPT2" link \
    -I "$ANDROID_JAR" \
    --manifest "$HERE/AndroidManifest.xml" \
    --min-sdk-version 33 \
    --target-sdk-version 35 \
    -o "$BUILD_DIR/base.apk"
fi

python3 - "$BUILD_DIR/base.apk" "$BUILD_DIR/dex/classes.dex" <<'PYEOF'
import sys, zipfile
apk_path, dex_path = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk_path, "a", compression=zipfile.ZIP_STORED) as zf:
    zf.write(dex_path, "classes.dex")
PYEOF

"$ZIPALIGN" -f -p 4 "$BUILD_DIR/base.apk" "$BUILD_DIR/aligned.apk"

"$APKSIGNER" sign \
  --ks "$KEYSTORE" \
  --ks-key-alias cameraparallelstub \
  --ks-pass pass:android \
  --key-pass pass:android \
  --v1-signing-enabled true \
  --v2-signing-enabled true \
  --v3-signing-enabled true \
  --out "$OUT_APK" \
  "$BUILD_DIR/aligned.apk"

rm -f "${OUT_APK}.idsig"
"$APKSIGNER" verify --verbose "$OUT_APK"
"$AAPT2" dump badging "$OUT_APK"
ls -lh "$OUT_APK"
