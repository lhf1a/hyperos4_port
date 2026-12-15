#!/usr/bin/env python3
"""
Patch HyperOS 4 /system_ext/framework/miui-services.jar for Meizu 20 INFINITY (m2392):
  1) Compile MeizuFodSpotlight.java and MeizuColor.java -> classes3.dex (0%-CPU POLLPRI pure-white FOD spotlight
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

ANDROID_JAR = os.environ.get("ANDROID_PLATFORM_JAR") or (os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar") if "ANDROID_SDK_ROOT" in os.environ and os.path.isfile(os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar")) else "/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar")
D8_BIN = shutil.which("d8") or (os.path.join(os.environ["ANDROID_BUILD_TOOLS"], "d8") if "ANDROID_BUILD_TOOLS" in os.environ else "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/d8")
ZIPALIGN_BIN = shutil.which("zipalign") or (os.path.join(os.environ["ANDROID_BUILD_TOOLS"], "zipalign") if "ANDROID_BUILD_TOOLS" in os.environ else "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/zipalign")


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


def patch_fod_quick_open(smali_dir: str) -> None:
    """Disable the owner user's post-unlock radial menu at sensor init, not per touch."""
    path = os.path.join(smali_dir, "com/android/server/biometrics/sensors/fingerprint",
                        "FingerprintServiceInjectorStubImpl.smali")
    with open(path, encoding="utf-8") as f:
        text = f.read()
    # Both HIDL and AIDL call this method. Reuse its resolver (v0) before
    # MIUI initializes v1-v3 for its separate miui_keyguard preference.
    start = text.index(".method public initRecordFeature(Landroid/content/Context;)V\n")
    end = text.index(".end method", start)
    anchor = '    move-result-object v0\n\n    const-string/jumbo v1, "miui_keyguard"'
    pos = text.index(anchor, start, end) + len("    move-result-object v0\n")
    if ".registers 6\n" not in text[start:pos] or '"fod_quick_open"' in text[start:end]:
        raise ValueError("Unexpected fingerprint settings initialization")
    # SystemUI reads Secure.fod_quick_open for user 0, default 1. Handle
    # both clean installs and upgrades. A provider error must not block FOD.
    block = """
    :try_start_m2392_quick_open
    const-string/jumbo v1, "fod_quick_open"
    const/4 v2, 0x1
    const/4 v3, 0x0
    invoke-static {v0, v1, v2, v3}, Landroid/provider/Settings$Secure;->getIntForUser(Landroid/content/ContentResolver;Ljava/lang/String;II)I
    move-result v2
    if-eqz v2, :m2392_quick_open_done
    invoke-static {v0, v1, v3, v3}, Landroid/provider/Settings$Secure;->putIntForUser(Landroid/content/ContentResolver;Ljava/lang/String;II)Z
    :try_end_m2392_quick_open
    .catch Ljava/lang/RuntimeException; {:try_start_m2392_quick_open .. :try_end_m2392_quick_open} :catch_m2392_quick_open
    goto :m2392_quick_open_done

    :catch_m2392_quick_open
    move-exception v1

    :m2392_quick_open_done
"""
    with open(path, "w", encoding="utf-8") as f:
        f.write(text[:pos] + block + text[pos:])


def patch_shortcut_actions_smali(smali_path: str) -> None:
    """Route HyperOS double-click power wallet shortcuts ('launch_QAW_wallet' and
    'mi_pay') to FlymePay's quick-pay swipe screen (com.meizu.mznfcpay.SHOW_PAY_PAGE_ACTION)."""
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    # 1. Redirect launchMiPay() from com.miui.tsmclient -> com.meizu.mznfcpay
    mipay_anchor = (
        "    const-string v2, \"com.miui.intent.action.DOUBLE_CLICK\"\n"
        "\n"
        "    invoke-virtual {v1, v2}, Landroid/content/Intent;->setAction(Ljava/lang/String;)Landroid/content/Intent;\n"
        "\n"
        "    .line 1600\n"
        "    const-string v2, \"event_source\"\n"
        "\n"
        "    invoke-virtual {v1, v2, v0}, Landroid/content/Intent;->putExtra(Ljava/lang/String;Ljava/lang/String;)Landroid/content/Intent;\n"
        "\n"
        "    .line 1601\n"
        "    const-string v2, \"com.miui.tsmclient\"\n"
        "\n"
        "    invoke-virtual {v1, v2}, Landroid/content/Intent;->setPackage(Ljava/lang/String;)Landroid/content/Intent;"
    )
    mipay_repl = (
        "    const-string v2, \"com.meizu.mznfcpay.SHOW_PAY_PAGE_ACTION\"\n"
        "\n"
        "    invoke-virtual {v1, v2}, Landroid/content/Intent;->setAction(Ljava/lang/String;)Landroid/content/Intent;\n"
        "\n"
        "    .line 1600\n"
        "    const-string v2, \"event_source\"\n"
        "\n"
        "    invoke-virtual {v1, v2, v0}, Landroid/content/Intent;->putExtra(Ljava/lang/String;Ljava/lang/String;)Landroid/content/Intent;\n"
        "\n"
        "    .line 1601\n"
        "    const-string v2, \"com.meizu.mznfcpay\"\n"
        "\n"
        "    invoke-virtual {v1, v2}, Landroid/content/Intent;->setPackage(Ljava/lang/String;)Landroid/content/Intent;"
    )
    assert text.count(mipay_anchor) == 1, (
        f"Expected 1 launchMiPay intent anchor in ShortCutActionsUtils.smali, found {text.count(mipay_anchor)}"
    )
    text = text.replace(mipay_anchor, mipay_repl, 1)

    # 2. In launchDefaultWallet() ('launch_QAW_wallet'), when no QAW service is
    #    installed, fall back to launchMiPay("double_click_power_key") (FlymePay)
    #    before showing the unsupported toast.
    qaw_anchor = (
        "    .line 2205\n"
        "    sget v3, Landroid/miui/R$string;->double_tap_power_wallet_not_supported:I\n"
        "\n"
        "    invoke-direct {p0, v3, v0}, Lcom/miui/server/input/util/ShortCutActionsUtils;->showWalletToast(II)V\n"
        "\n"
        "    .line 2206\n"
        "    return v1"
    )
    qaw_repl = (
        "    const-string v3, \"double_click_power_key\"\n"
        "\n"
        "    invoke-direct {p0, v3}, Lcom/miui/server/input/util/ShortCutActionsUtils;->launchMiPay(Ljava/lang/String;)Z\n"
        "\n"
        "    move-result v3\n"
        "\n"
        "    if-eqz v3, :cond_qaw_unavail_toast\n"
        "\n"
        "    const/4 v1, 0x1\n"
        "\n"
        "    return v1\n"
        "\n"
        "    :cond_qaw_unavail_toast\n"
        "    .line 2205\n"
        "    sget v3, Landroid/miui/R$string;->double_tap_power_wallet_not_supported:I\n"
        "\n"
        "    invoke-direct {p0, v3, v0}, Lcom/miui/server/input/util/ShortCutActionsUtils;->showWalletToast(II)V\n"
        "\n"
        "    .line 2206\n"
        "    return v1"
    )
    assert text.count(qaw_anchor) == 1, (
        f"Expected 1 launchDefaultWallet fallback anchor in ShortCutActionsUtils.smali, found {text.count(qaw_anchor)}"
    )
    text = text.replace(qaw_anchor, qaw_repl, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_refactor_animator_smali(smali_path: str) -> None:
    """Tune HyperOS 4 RefactorAutoBrightnessAnimator darkening ramp durations so
    dimming responds smoothly in ~2.0-3.5s (max 6s) instead of stock haotian's
    ultra-slow 12-60s crawl that makes covering the ALS appear unresponsive."""
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    # 1. updateFactor(): factor transition duration 10.0s (darken) / 5.0s (brighten) -> 3.0s / 2.5s
    factor_anchor = (
        "    const-wide/high16 v8, 0x4024000000000000L    # 10.0\n"
        "\n"
        "    const-wide/high16 v10, 0x4014000000000000L    # 5.0"
    )
    factor_repl = (
        "    const-wide/high16 v8, 0x4008000000000000L    # 3.0\n"
        "\n"
        "    const-wide/high16 v10, 0x4004000000000000L    # 2.5"
    )
    assert text.count(factor_anchor) == 1, (
        f"Expected 1 updateFactor duration anchor in RefactorAutoBrightnessAnimator.smali, found {text.count(factor_anchor)}"
    )
    text = text.replace(factor_anchor, factor_repl, 1)

    # 2. updatePerceptualDuration(): darkening [60, 60, 18, 12, 6, 5]s -> [6.0, 6.0, 3.5, 2.8, 2.0, 1.8]s
    dur_anchor = (
        "    :array_ce\n"
        "    .array-data 4\n"
        "        0x42700000    # 60.0f\n"
        "        0x42700000    # 60.0f\n"
        "        0x41900000    # 18.0f\n"
        "        0x41400000    # 12.0f\n"
        "        0x40c00000    # 6.0f\n"
        "        0x40a00000    # 5.0f\n"
        "        0x40a00000    # 5.0f\n"
        "        0x40a00000    # 5.0f\n"
        "        0x40891eb8    # 4.285f\n"
        "        0x4036e148    # 2.8575f\n"
        "        0x40200000    # 2.5f\n"
        "        0x40200000    # 2.5f\n"
        "        0x40200000    # 2.5f\n"
        "    .end array-data"
    )
    dur_repl = (
        "    :array_ce\n"
        "    .array-data 4\n"
        "        0x40c00000    # 6.0f\n"
        "        0x40c00000    # 6.0f\n"
        "        0x40600000    # 3.5f\n"
        "        0x40333333    # 2.8f\n"
        "        0x40000000    # 2.0f\n"
        "        0x3fe66666    # 1.8f\n"
        "        0x3fe66666    # 1.8f\n"
        "        0x40200000    # 2.5f\n"
        "        0x40200000    # 2.5f\n"
        "        0x400ccccd    # 2.2f\n"
        "        0x40000000    # 2.0f\n"
        "        0x40000000    # 2.0f\n"
        "        0x40000000    # 2.0f\n"
        "    .end array-data"
    )
    assert text.count(dur_anchor) == 1, (
        f"Expected 1 updatePerceptualDuration array_ce anchor in RefactorAutoBrightnessAnimator.smali, found {text.count(dur_anchor)}"
    )
    text = text.replace(dur_anchor, dur_repl, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_display_feature(smali_dir: str) -> None:
    """Forward screen effects to the m2392 color adapter without replacing the HAL."""
    service = "com/android/server/display/DisplayFeatureManagerService"
    path = os.path.join(smali_dir, service + ".smali")
    with open(path, encoding="utf-8") as f:
        text = f.read()
    # Xiaomi relies on the display HAL's saved profile for live expert selection.
    # Our bridge is stateless: replay the same nine ExpertData values used at boot.
    scheme = text.index(".method private handleScreenSchemeChange(Z)V")
    stop = text.index(".end method", scheme)
    guard = text.index(f"    iget-boolean v2, p0, L{service};->mBootCompleted:Z", scheme, stop)
    replay = text.index(f"    invoke-direct {{p0}}, L{service};->setExpertScreenMode()V", guard, stop)
    if "if-eqz p1, :cond_30" not in text[guard:replay]:
        raise ValueError("Unexpected HyperOS expert-mode guard")
    text = text[:guard] + text[replay:]
    start = text.index(".method private setScreenEffectInternal(III)V\n    .registers 7\n")
    end = text.index(".end method", start)
    anchor = f"    invoke-direct {{p0}}, L{service};->getEffectedDisplayIndex()[I"
    offset = text.index(anchor, start, end)
    hook = (
        f"    iget-object v0, p0, L{service};->mContext:Landroid/content/Context;\n"
        f"    iget-object v1, p0, L{service};->mHandler:Landroid/os/Handler;\n"
        "    invoke-static {v0, v1, p1, p2, p3}, Lcom/android/server/display/MeizuColor;"
        "->effect(Landroid/content/Context;Landroid/os/Handler;III)V\n\n"
    )
    with open(path, "w", encoding="utf-8") as f:
        f.write(text[:offset] + hook + text[offset:])


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit(f"Usage: {sys.argv[0]} <MeizuFodSpotlight.java> <system_ext_dir>")

    java_src = os.path.abspath(sys.argv[1])
    color_src = os.path.join(os.path.dirname(java_src), "MeizuColor.java")
    sysext_dir = os.path.abspath(sys.argv[2])
    fw_dir = os.path.join(sysext_dir, "framework")
    jar_path = os.path.join(fw_dir, "miui-services.jar")
    assert os.path.isfile(java_src), f"Missing {java_src}"
    assert os.path.isfile(jar_path), f"Missing {jar_path}"

    with tempfile.TemporaryDirectory(prefix="meizu_fod_ms_") as tmp:
        # Step 1: Compile MeizuFodSpotlight.java and MeizuColor.java -> classes3.dex
        cls_dir = os.path.join(tmp, "classes")
        dex_dir = os.path.join(tmp, "dex")
        os.makedirs(cls_dir)
        os.makedirs(dex_dir)
        subprocess.check_call([
            "javac", "--release", "17", "-cp", ANDROID_JAR, "-d", cls_dir, java_src, color_src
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

        # Step 2: Disassemble classes.dex & classes2.dex from miui-services.jar, patch, reassemble
        orig_dex = os.path.join(tmp, "orig_classes.dex")
        orig_dex2 = os.path.join(tmp, "orig_classes2.dex")
        with zipfile.ZipFile(jar_path, "r") as zin:
            with open(orig_dex, "wb") as f:
                f.write(zin.read("classes.dex"))
            with open(orig_dex2, "wb") as f:
                f.write(zin.read("classes2.dex"))
        api = dex_api_level(orig_dex)
        api2 = dex_api_level(orig_dex2)
        smali_dir = os.path.join(tmp, "smali")
        smali_dir2 = os.path.join(tmp, "smali2")
        subprocess.check_call(["baksmali", "d", "-a", str(api), orig_dex, "-o", smali_dir])
        subprocess.check_call(["baksmali", "d", "-a", str(api2), orig_dex2, "-o", smali_dir2])

        stub_smali = os.path.join(
            smali_dir,
            "com/android/server/biometrics/sensors/fingerprint/FingerprintServiceStubImpl.smali",
        )
        patch_stub_smali(stub_smali)
        patch_display_feature(smali_dir)

        animator_smali = os.path.join(
            smali_dir,
            "com/android/server/display/RefactorAutoBrightnessAnimator.smali",
        )
        patch_refactor_animator_smali(animator_smali)

        shortcut_smali = os.path.join(
            smali_dir2,
            "com/miui/server/input/util/ShortCutActionsUtils.smali",
        )
        patch_shortcut_actions_smali(shortcut_smali)
        patch_fod_quick_open(smali_dir)

        patched_dex = os.path.join(tmp, "patched_classes.dex")
        patched_dex2 = os.path.join(tmp, "patched_classes2.dex")
        subprocess.check_call(["smali", "a", "-a", str(api), smali_dir, "-o", patched_dex])
        subprocess.check_call(["smali", "a", "-a", str(api2), smali_dir2, "-o", patched_dex2])

        # Step 3: Repack miui-services.jar (ZIP_STORED for all .dex entries, zipaligned to 4 bytes)
        raw_jar = os.path.join(tmp, "miui-services.raw.jar")
        aligned_jar = os.path.join(tmp, "miui-services.aligned.jar")
        with zipfile.ZipFile(jar_path, "r") as zin, zipfile.ZipFile(raw_jar, "w") as zout:
            for item in zin.infolist():
                if item.filename in ("classes.dex", "classes2.dex", "classes3.dex"):
                    continue
                data = zin.read(item.filename)
                zi = zipfile.ZipInfo(item.filename, date_time=(2009, 1, 1, 0, 0, 0))
                zi.compress_type = (
                    zipfile.ZIP_STORED if item.filename.endswith(".dex") else zipfile.ZIP_DEFLATED
                )
                zout.writestr(zi, data)
            for dex_name, dex_file in (
                ("classes.dex", patched_dex),
                ("classes2.dex", patched_dex2),
                ("classes3.dex", spot_dex),
            ):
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
        f"Patched {jar_path} (api={api}, +classes3.dex MeizuFodSpotlight/MeizuColor, "
        f"removed {removed} stale oat/fsv_meta files)."
    )


if __name__ == "__main__":
    main()
