#!/bin/bash
set -euo pipefail
D=$(realpath -e "$1")
export D
source recovery_auto/env.sh
export CARGO_TARGET_DIR=$D/sky-target CARGO_BUILD_JOBS=16
W=$(cd .. && pwd)
python3 recovery_auto/skyward.py
cd "$D/skyward"
cargo ndk -t arm64-v8a --platform 30 build --locked --offline --release -p skyward
cargo build -p skyward-pack --locked --offline --release
mkdir -p "$D/release"
img=Skyward-V6-m2392-ManualZIP.img
"$CARGO_TARGET_DIR/release/skyward-pack" recovery --stock "$W/flyme12.5.1/images/recovery.img" \
 --binary "$CARGO_TARGET_DIR/aarch64-linux-android/release/skyward" \
 --recovery-kernel "$D/kdist/boot.img" --config devices/m2392.toml \
 --font resources/fonts/MiSansVF.ttf --mono resources/fonts/KirkMono-Regular.ttf \
 --mono-license resources/fonts/KirkMono-OFL.txt --out "$D/release/$img"
cd "$D/release"
test "$(stat -c%s "$img")" = 104857600
sha256sum "$img" | tee "$img.sha256"
