#!/usr/bin/env python3
"""
Patch HyperOS 4 /system/app/SecureElement/SecureElement.apk with Flyme 12.5.1
Meizu eSE access whitelist & SET_DEFAULT_CARD broadcast, preserving Xiaomi's
original V3 platform APK Signing Block:
  1) Extract 6 independent Flyme classes (Visitor, VistorList, MzEseAccess,
     visitors/{Meizu,Dcep,Tms}) from Flyme's SecureElement.apk into classes.dex.
  2) Compile MzTerminalCompat.java -> classes2.dex.
  3) Wire SecureElementService.onCreate(), Terminal.openBasicChannel(),
     Terminal.openLogicalChannel(), and Terminal.transmitInternal().
  4) Repack with uncompressed 4-byte-aligned DEX + original V3 signing block and
     remove stale oat/ and .fsv_meta files.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

from apk_v3_preserve import dex_api_level, repack_and_preserve_v3

ANDROID_JAR = "/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar"
D8_BIN = "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/d8"

FLYME_SE_CLASSES = [
    "com/android/se/Visitor.smali",
    "com/android/se/VistorList.smali",
    "com/android/se/MzEseAccess.smali",
    "com/android/se/visitors/Meizu.smali",
    "com/android/se/visitors/Dcep.smali",
    "com/android/se/visitors/Tms.smali",
]


def compile_java_to_dex(java_src: str, work_dir: str) -> str:
    cls_dir = os.path.join(work_dir, "classes")
    dex_dir = os.path.join(work_dir, "dex")
    os.makedirs(cls_dir, exist_ok=True)
    os.makedirs(dex_dir, exist_ok=True)
    subprocess.check_call([
        "javac", "--release", "17", "-cp", ANDROID_JAR, "-d", cls_dir, java_src
    ])
    class_files = []
    for root, _, files in os.walk(cls_dir):
        for fn in sorted(files):
            if fn.endswith(".class"):
                class_files.append(os.path.join(root, fn))
    subprocess.check_call([
        D8_BIN, "--min-api", "33", "--lib", ANDROID_JAR, "--output", dex_dir, *class_files
    ])
    dex_path = os.path.join(dex_dir, "classes.dex")
    assert os.path.isfile(dex_path), f"d8 failed for {java_src}"
    return dex_path


def patch_se_service(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor = "    invoke-direct {p0}, Lcom/android/se/SecureElementService;->createTerminals()V\n"
    replacement = (
        anchor
        + "\n"
        + "    invoke-static {p0}, Lcom/android/se/MzTerminalCompat;->init(Landroid/content/Context;)V\n"
    )
    assert text.count(anchor) == 1, (
        f"Expected 1 createTerminals() call in SecureElementService.smali, found {text.count(anchor)}"
    )
    text = text.replace(anchor, replacement, 1)
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_terminal(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    # 1. openBasicChannel: skip setUpChannelAccess when caller is on Flyme MzEseAccess whitelist
    basic_anchor = (
        "    :cond_9f\n"
        "    move-object v15, v12\n"
        "\n"
        "    goto :goto_ab\n"
        "\n"
        "    :cond_a1\n"
        "    :goto_a1\n"
        "    const/4 v6, 0x1\n"
        "\n"
        "    move-object/from16 v4, p6\n"
        "\n"
        "    move/from16 v5, p7\n"
        "\n"
        "    .line 857\n"
        "    :try_start_a6\n"
        "    invoke-direct/range {v1 .. v6}, Lcom/android/se/Terminal;->setUpChannelAccess("
        "[BLjava/lang/String;[BIZ)Lcom/android/se/security/ChannelAccess;\n"
    )
    basic_replacement = (
        "    :cond_9f\n"
        "    move-object v15, v12\n"
        "\n"
        "    goto :goto_ab\n"
        "\n"
        "    :cond_a1\n"
        "    :goto_a1\n"
        "    iget-object v4, v1, Lcom/android/se/Terminal;->mContext:Landroid/content/Context;\n"
        "\n"
        "    invoke-static {v4, v3}, Lcom/android/se/MzTerminalCompat;->hasFullAccess("
        "Landroid/content/Context;Ljava/lang/String;)Z\n"
        "\n"
        "    move-result v4\n"
        "\n"
        "    if-eqz v4, :cond_mz_basic_ac\n"
        "\n"
        "    goto :cond_9f\n"
        "\n"
        "    :cond_mz_basic_ac\n"
        "    const/4 v6, 0x1\n"
        "\n"
        "    move-object/from16 v4, p6\n"
        "\n"
        "    move/from16 v5, p7\n"
        "\n"
        "    .line 857\n"
        "    :try_start_a6\n"
        "    invoke-direct/range {v1 .. v6}, Lcom/android/se/Terminal;->setUpChannelAccess("
        "[BLjava/lang/String;[BIZ)Lcom/android/se/security/ChannelAccess;\n"
    )
    assert text.count(basic_anchor) == 1, (
        f"Expected 1 openBasicChannel anchor in Terminal.smali, found {text.count(basic_anchor)}"
    )
    text = text.replace(basic_anchor, basic_replacement, 1)

    # 2. openLogicalChannel: skip setUpChannelAccess when caller is on Flyme MzEseAccess whitelist
    logical_anchor = (
        "    :cond_9a\n"
        "    move-object v13, v10\n"
        "\n"
        "    goto :goto_a6\n"
        "\n"
        "    :cond_9c\n"
        "    :goto_9c\n"
        "    const/4 v6, 0x0\n"
        "\n"
        "    move-object/from16 v4, p6\n"
        "\n"
        "    move/from16 v5, p7\n"
        "\n"
        "    .line 987\n"
        "    :try_start_a1\n"
        "    invoke-direct/range {v1 .. v6}, Lcom/android/se/Terminal;->setUpChannelAccess("
        "[BLjava/lang/String;[BIZ)Lcom/android/se/security/ChannelAccess;\n"
    )
    logical_replacement = (
        "    :cond_9a\n"
        "    move-object v13, v10\n"
        "\n"
        "    goto :goto_a6\n"
        "\n"
        "    :cond_9c\n"
        "    :goto_9c\n"
        "    iget-object v4, v1, Lcom/android/se/Terminal;->mContext:Landroid/content/Context;\n"
        "\n"
        "    invoke-static {v4, v3}, Lcom/android/se/MzTerminalCompat;->hasFullAccess("
        "Landroid/content/Context;Ljava/lang/String;)Z\n"
        "\n"
        "    move-result v4\n"
        "\n"
        "    if-eqz v4, :cond_mz_logical_ac\n"
        "\n"
        "    goto :cond_9a\n"
        "\n"
        "    :cond_mz_logical_ac\n"
        "    const/4 v6, 0x0\n"
        "\n"
        "    move-object/from16 v4, p6\n"
        "\n"
        "    move/from16 v5, p7\n"
        "\n"
        "    .line 987\n"
        "    :try_start_a1\n"
        "    invoke-direct/range {v1 .. v6}, Lcom/android/se/Terminal;->setUpChannelAccess("
        "[BLjava/lang/String;[BIZ)Lcom/android/se/security/ChannelAccess;\n"
    )
    assert text.count(logical_anchor) == 1, (
        f"Expected 1 openLogicalChannel anchor in Terminal.smali, found {text.count(logical_anchor)}"
    )
    text = text.replace(logical_anchor, logical_replacement, 1)

    # 3. transmitInternal: broadcast com.meizu.nfc.action.SET_DEFAULT_CARD on eSE F0 01 SW=9000
    tx_anchor = (
        "    :goto_3e\n"
        "    sget-boolean v1, Lcom/android/se/Terminal;->DEBUG:Z\n"
        "\n"
        "    if-eqz v1, :cond_70\n"
    )
    tx_replacement = (
        "    :goto_3e\n"
        "    iget-object v1, p0, Lcom/android/se/Terminal;->mContext:Landroid/content/Context;\n"
        "\n"
        "    iget-object v2, p0, Lcom/android/se/Terminal;->mName:Ljava/lang/String;\n"
        "\n"
        "    invoke-static {v1, v2, p1, v0}, "
        "Lcom/android/se/MzTerminalCompat;->maybeBroadcastSetDefaultCard("
        "Landroid/content/Context;Ljava/lang/String;[B[B)V\n"
        "\n"
        "    sget-boolean v1, Lcom/android/se/Terminal;->DEBUG:Z\n"
        "\n"
        "    if-eqz v1, :cond_70\n"
    )
    assert text.count(tx_anchor) == 1, (
        f"Expected 1 transmitInternal anchor in Terminal.smali, found {text.count(tx_anchor)}"
    )
    text = text.replace(tx_anchor, tx_replacement, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit(
            f"Usage: {sys.argv[0]} <flyme_SecureElement.apk> <target_SecureElement_dir>"
        )

    script_dir = os.path.dirname(os.path.abspath(__file__))
    flyme_se_apk = os.path.abspath(sys.argv[1])
    target_se_dir = os.path.abspath(sys.argv[2])
    target_se_apk = os.path.join(target_se_dir, "SecureElement.apk")
    compat_java = os.path.join(script_dir, "MzTerminalCompat.java")

    assert os.path.isfile(flyme_se_apk), f"Missing {flyme_se_apk}"
    assert os.path.isfile(target_se_apk), f"Missing {target_se_apk}"

    with tempfile.TemporaryDirectory(prefix="meizu_se_patch_") as tmp:
        # 1. Compile MzTerminalCompat.java -> classes2.dex
        compat_dex_path = compile_java_to_dex(compat_java, os.path.join(tmp, "compat"))

        # 2. Disassemble Flyme SecureElement.apk classes.dex to extract the 6 whitelist classes
        flyme_dex = os.path.join(tmp, "flyme.dex")
        with zipfile.ZipFile(flyme_se_apk, "r") as zf:
            with open(flyme_dex, "wb") as f:
                f.write(zf.read("classes.dex"))
        flyme_smali = os.path.join(tmp, "flyme_smali")
        subprocess.check_call(
            ["baksmali", "d", "-a", str(dex_api_level(flyme_dex)), flyme_dex, "-o", flyme_smali]
        )

        # 3. Disassemble HyperOS SecureElement.apk classes.dex
        hyper_dex = os.path.join(tmp, "hyper.dex")
        with zipfile.ZipFile(target_se_apk, "r") as zh:
            with open(hyper_dex, "wb") as f:
                f.write(zh.read("classes.dex"))
        api = dex_api_level(hyper_dex)
        hyper_smali = os.path.join(tmp, "hyper_smali")
        subprocess.check_call(["baksmali", "d", "-a", str(api), hyper_dex, "-o", hyper_smali])

        # Copy the 6 independent Flyme classes into HyperOS smali tree
        for rel in FLYME_SE_CLASSES:
            src = os.path.join(flyme_smali, rel)
            dst = os.path.join(hyper_smali, rel)
            assert os.path.isfile(src), f"Missing Flyme SE class {src}"
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy2(src, dst)

        patch_se_service(os.path.join(hyper_smali, "com/android/se/SecureElementService.smali"))
        patch_terminal(os.path.join(hyper_smali, "com/android/se/Terminal.smali"))

        patched_dex = os.path.join(tmp, "patched_classes.dex")
        subprocess.check_call(["smali", "a", "-a", str(api), hyper_smali, "-o", patched_dex])

        with open(patched_dex, "rb") as f1, open(compat_dex_path, "rb") as f2:
            repack_and_preserve_v3(
                target_se_apk,
                target_se_apk,
                {"classes.dex": f1.read(), "classes2.dex": f2.read()},
            )

    # Remove stale AOT/fsverity artifacts
    removed = 0
    for rel in ("SecureElement.apk.fsv_meta", "SecureElement.apk.prof", "oat"):
        p = os.path.join(target_se_dir, rel)
        if os.path.isdir(p):
            shutil.rmtree(p)
            removed += 1
        elif os.path.exists(p):
            os.remove(p)
            removed += 1

    print(
        f"Patched {target_se_apk} (api={api}, +6 Flyme SE classes, +classes2.dex MzTerminalCompat, "
        f"preserved V3 platform cert, cleaned {removed} stale artifacts)."
    )


if __name__ == "__main__":
    main()
