#!/usr/bin/env python3
"""
Patch HyperOS 4 /system_ext/framework/miui-services.jar for Meizu 20 INFINITY (m2392):
  1) Compile MeizuFodSpotlight.java -> classes3.dex (0%-CPU POLLPRI pure-white FOD spotlight
     + screen-off PowerManager.wakeUp() running inside system_server).
  2) Patch FingerprintServiceStubImpl in classes.dex:
     - Call MeizuFodSpotlight.startOnce() in <init>().
     - Accept Goodix GW9628 HIDL 2.1 vendor codes (6, 2) in isFingerDownAcquireCode
       and (6, 3) in isFingerUpAcquireCode so MiuiGxzwIconView cancels its 5s AOD
       screen-off timer and triggers native press/lift handling.
  3) Repack jar with uncompressed 4-byte-aligned DEX entries (required by ART mmap)
     and remove stale precompiled oat/arm64/miui-services.{art,odex,vdex} & .fsv_meta.
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

ANDROID_JAR = "/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar"
D8_BIN = "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/d8"
ZIPALIGN_BIN = "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/zipalign"


def dex_api_level(dex_path: str) -> int:
    with open(dex_path, "rb") as f:
        magic = f.read(8)
    # dex\n035\0 -> 21, 037 -> 24, 038 -> 26, 039 -> 28, 040 -> 34, 041 -> 35
    ver = magic[4:7].decode("ascii", errors="ignore")
    return {"035": 21, "037": 24, "038": 26, "039": 28, "040": 34, "041": 35}.get(ver, 35)


def patch_stub_smali(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    # 1. Call MeizuFodSpotlight.startOnce() at end of FingerprintServiceStubImpl.<init>()
    init_anchor = (
        "    iput v0, p0, Lcom/android/server/biometrics/sensors/fingerprint/"
        "FingerprintServiceStubImpl;->WAIT_FINISH_GOING_TO_SLEEP_TIMEOUT:I\n"
        "\n"
        "    return-void\n"
        ".end method"
    )
    init_replacement = (
        "    iput v0, p0, Lcom/android/server/biometrics/sensors/fingerprint/"
        "FingerprintServiceStubImpl;->WAIT_FINISH_GOING_TO_SLEEP_TIMEOUT:I\n"
        "\n"
        "    invoke-static {}, Lcom/android/server/biometrics/sensors/fingerprint/"
        "MeizuFodSpotlight;->startOnce()V\n"
        "\n"
        "    return-void\n"
        ".end method"
    )
    assert init_anchor in text, "Failed to find <init>() anchor in FingerprintServiceStubImpl.smali"
    text = text.replace(init_anchor, init_replacement, 1)

    # 2. isFingerDownAcquireCode(II)Z: accept (6, 0x16) OR (6, 0x2)
    down_anchor = (
        ".method public isFingerDownAcquireCode(II)Z\n"
        "    .registers 4\n"
        "    .param p1, \"acquiredInfo\"    # I\n"
        "    .param p2, \"vendorCode\"    # I\n"
        "\n"
        "    .line 236\n"
        "    const/4 v0, 0x6\n"
        "\n"
        "    if-ne p1, v0, :cond_9\n"
        "\n"
        "    const/16 v0, 0x16\n"
        "\n"
        "    if-ne p2, v0, :cond_9\n"
        "\n"
        "    .line 237\n"
        "    const/4 v0, 0x1\n"
        "\n"
        "    return v0\n"
        "\n"
        "    .line 239\n"
        "    :cond_9\n"
        "    const/4 v0, 0x0\n"
        "\n"
        "    return v0\n"
        ".end method"
    )
    down_replacement = (
        ".method public isFingerDownAcquireCode(II)Z\n"
        "    .registers 4\n"
        "    .param p1, \"acquiredInfo\"    # I\n"
        "    .param p2, \"vendorCode\"    # I\n"
        "\n"
        "    const/4 v0, 0x6\n"
        "\n"
        "    if-ne p1, v0, :cond_ret_false\n"
        "\n"
        "    const/16 v0, 0x16\n"
        "\n"
        "    if-eq p2, v0, :cond_ret_true\n"
        "\n"
        "    const/4 v0, 0x2\n"
        "\n"
        "    if-ne p2, v0, :cond_ret_false\n"
        "\n"
        "    :cond_ret_true\n"
        "    const/4 v0, 0x1\n"
        "\n"
        "    return v0\n"
        "\n"
        "    :cond_ret_false\n"
        "    const/4 v0, 0x0\n"
        "\n"
        "    return v0\n"
        ".end method"
    )
    assert down_anchor in text, "Failed to find isFingerDownAcquireCode anchor"
    text = text.replace(down_anchor, down_replacement, 1)

    # 3. isFingerUpAcquireCode(II)Z: accept (6, 0x17) OR (6, 0x3)
    up_anchor = (
        ".method public isFingerUpAcquireCode(II)Z\n"
        "    .registers 4\n"
        "    .param p1, \"acquiredInfo\"    # I\n"
        "    .param p2, \"vendorCode\"    # I\n"
        "\n"
        "    .line 244\n"
        "    const/4 v0, 0x6\n"
        "\n"
        "    if-ne p1, v0, :cond_9\n"
        "\n"
        "    const/16 v0, 0x17\n"
        "\n"
        "    if-ne p2, v0, :cond_9\n"
        "\n"
        "    .line 245\n"
        "    const/4 v0, 0x1\n"
        "\n"
        "    return v0\n"
        "\n"
        "    .line 247\n"
        "    :cond_9\n"
        "    const/4 v0, 0x0\n"
        "\n"
        "    return v0\n"
        ".end method"
    )
    up_replacement = (
        ".method public isFingerUpAcquireCode(II)Z\n"
        "    .registers 4\n"
        "    .param p1, \"acquiredInfo\"    # I\n"
        "    .param p2, \"vendorCode\"    # I\n"
        "\n"
        "    const/4 v0, 0x6\n"
        "\n"
        "    if-ne p1, v0, :cond_ret_false\n"
        "\n"
        "    const/16 v0, 0x17\n"
        "\n"
        "    if-eq p2, v0, :cond_ret_true\n"
        "\n"
        "    const/4 v0, 0x3\n"
        "\n"
        "    if-ne p2, v0, :cond_ret_false\n"
        "\n"
        "    :cond_ret_true\n"
        "    const/4 v0, 0x1\n"
        "\n"
        "    return v0\n"
        "\n"
        "    :cond_ret_false\n"
        "    const/4 v0, 0x0\n"
        "\n"
        "    return v0\n"
        ".end method"
    )
    assert up_anchor in text, "Failed to find isFingerUpAcquireCode anchor"
    text = text.replace(up_anchor, up_replacement, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit(f"Usage: {sys.argv[0]} <MeizuFodSpotlight.java> <system_ext_dir>")

    java_src = os.path.abspath(sys.argv[1])
    sysext_dir = os.path.abspath(sys.argv[2])
    fw_dir = os.path.join(sysext_dir, "framework")
    jar_path = os.path.join(fw_dir, "miui-services.jar")
    assert os.path.isfile(java_src), f"Missing {java_src}"
    assert os.path.isfile(jar_path), f"Missing {jar_path}"

    with tempfile.TemporaryDirectory(prefix="meizu_fod_ms_") as tmp:
        # Step 1: Compile MeizuFodSpotlight.java -> classes3.dex
        cls_dir = os.path.join(tmp, "classes")
        dex_dir = os.path.join(tmp, "dex")
        os.makedirs(cls_dir)
        os.makedirs(dex_dir)
        subprocess.check_call([
            "javac", "--release", "17", "-cp", ANDROID_JAR, "-d", cls_dir, java_src
        ])
        class_files = []
        for r, _, fs in os.walk(cls_dir):
            for fn in sorted(fs):
                if fn.endswith(".class"):
                    class_files.append(os.path.join(r, fn))
        subprocess.check_call([
            D8_BIN, "--min-api", "33", "--lib", ANDROID_JAR, "--output", dex_dir, *class_files
        ])
        spot_dex = os.path.join(dex_dir, "classes.dex")
        assert os.path.isfile(spot_dex), "d8 failed to produce classes.dex"

        # Step 2: Disassemble classes.dex from miui-services.jar, patch FingerprintServiceStubImpl, reassemble
        orig_dex = os.path.join(tmp, "orig_classes.dex")
        with zipfile.ZipFile(jar_path, "r") as zin:
            with open(orig_dex, "wb") as f:
                f.write(zin.read("classes.dex"))
        api = dex_api_level(orig_dex)
        smali_dir = os.path.join(tmp, "smali")
        subprocess.check_call(["baksmali", "d", "-a", str(api), orig_dex, "-o", smali_dir])

        stub_smali = os.path.join(
            smali_dir,
            "com/android/server/biometrics/sensors/fingerprint/FingerprintServiceStubImpl.smali",
        )
        patch_stub_smali(stub_smali)

        patched_dex = os.path.join(tmp, "patched_classes.dex")
        subprocess.check_call(["smali", "a", "-a", str(api), smali_dir, "-o", patched_dex])

        # Step 3: Repack miui-services.jar (ZIP_STORED for all .dex entries, zipaligned to 4 bytes)
        raw_jar = os.path.join(tmp, "miui-services.raw.jar")
        aligned_jar = os.path.join(tmp, "miui-services.aligned.jar")
        with zipfile.ZipFile(jar_path, "r") as zin, zipfile.ZipFile(raw_jar, "w") as zout:
            for item in zin.infolist():
                if item.filename in ("classes.dex", "classes3.dex"):
                    continue
                data = zin.read(item.filename)
                zi = zipfile.ZipInfo(item.filename, date_time=(2009, 1, 1, 0, 0, 0))
                zi.compress_type = (
                    zipfile.ZIP_STORED if item.filename.endswith(".dex") else zipfile.ZIP_DEFLATED
                )
                zout.writestr(zi, data)
            for dex_name, dex_file in (("classes.dex", patched_dex), ("classes3.dex", spot_dex)):
                zi = zipfile.ZipInfo(dex_name, date_time=(2009, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_STORED
                with open(dex_file, "rb") as f:
                    zout.writestr(zi, f.read())

        subprocess.check_call([ZIPALIGN_BIN, "-f", "-p", "4", raw_jar, aligned_jar])
        shutil.copy2(aligned_jar, jar_path)
        os.chmod(jar_path, 0o644)

    # Step 4: Remove stale precompiled AOT / fsverity metadata for miui-services.jar
    stale = [
        os.path.join(fw_dir, "miui-services.jar.fsv_meta"),
        os.path.join(fw_dir, "oat/arm64/miui-services.art"),
        os.path.join(fw_dir, "oat/arm64/miui-services.art.fsv_meta"),
        os.path.join(fw_dir, "oat/arm64/miui-services.odex"),
        os.path.join(fw_dir, "oat/arm64/miui-services.odex.fsv_meta"),
        os.path.join(fw_dir, "oat/arm64/miui-services.vdex"),
        os.path.join(fw_dir, "oat/arm64/miui-services.vdex.fsv_meta"),
    ]
    removed = 0
    for p in stale:
        if os.path.exists(p):
            os.remove(p)
            removed += 1

    print(
        f"Patched {jar_path} (api={api}, +classes3.dex MeizuFodSpotlight, "
        f"removed {removed} stale oat/fsv_meta files)."
    )


if __name__ == "__main__":
    main()
