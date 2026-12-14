#!/usr/bin/env python3
"""
Patch HyperOS 4 /system/framework/services.jar and build /system/framework/meizu-brand-compat.jar:
  1) Build meizu-brand-compat.jar (MeizuAppComponentFactory) for per-process
     Build.BRAND/MANUFACTURER="meizu" spoofing on the 5 Flyme Wallet/UPTsm/SmartCard apps.
  2) Compile MeizuCompatHelper.java -> classes5.dex in services.jar.
  3) Patch services.jar (including HIDL capture-end notifications to MeizuFodSpotlight):
     - ScanPackageUtils.collectCertificatesLI: skip digest verification ONLY for
       /system/app/NQNfcNci (com.android.nfc) and /system/app/SecureElement (com.android.se)
       so their transplanted Xiaomi platform V3 certs remain intact.
     - InstallPackageHelper (2 ParsingPackageUtils.getSigningDetails sites): same narrow guard.
     - ScanPackageUtils.applyPolicy: invoke MeizuCompatHelper.applyPackageCompat(parsedPackage).
  4) Repack services.jar with uncompressed 4-byte-aligned DEX entries and delete stale
     services.jar.fsv_meta and oat/arm64/services.{art,odex,vdex}*.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

from apk_v3_preserve import ZIPALIGN_BIN, dex_api_level

ANDROID_JAR = os.environ.get("ANDROID_PLATFORM_JAR") or (os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar") if "ANDROID_SDK_ROOT" in os.environ and os.path.isfile(os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar")) else "/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar")
D8_BIN = shutil.which("d8") or (os.path.join(os.environ["ANDROID_BUILD_TOOLS"], "d8") if "ANDROID_BUILD_TOOLS" in os.environ else "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/d8")


def compile_java_to_dex(java_srcs, work_dir: str) -> str:
    if isinstance(java_srcs, str):
        java_srcs = [java_srcs]
    cls_dir = os.path.join(work_dir, "classes")
    dex_dir = os.path.join(work_dir, "dex")
    os.makedirs(cls_dir, exist_ok=True)
    os.makedirs(dex_dir, exist_ok=True)
    subprocess.check_call([
        "javac", "--release", "17", "-cp", ANDROID_JAR, "-d", cls_dir, *java_srcs
    ])
    class_files = []
    for root, _, files in os.walk(cls_dir):
        for fn in sorted(files):
            if fn.endswith(".class"):
                class_files.append(os.path.join(root, fn))
    assert class_files, f"No .class files produced from {java_srcs}"
    subprocess.check_call([
        D8_BIN, "--min-api", "33", "--lib", ANDROID_JAR, "--output", dex_dir, *class_files
    ])
    dex_path = os.path.join(dex_dir, "classes.dex")
    assert os.path.isfile(dex_path), f"d8 failed to produce classes.dex for {java_srcs}"
    return dex_path


def build_brand_compat_jar(java_srcs: list[str], out_jar: str) -> None:
    with tempfile.TemporaryDirectory(prefix="meizu_brand_jar_") as tmp:
        dex_path = compile_java_to_dex(java_srcs, tmp)
        raw_jar = os.path.join(tmp, "raw.jar")
        aligned_jar = os.path.join(tmp, "aligned.jar")
        with zipfile.ZipFile(raw_jar, "w") as zout:
            zi = zipfile.ZipInfo("classes.dex", date_time=(2009, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_STORED
            with open(dex_path, "rb") as f:
                zout.writestr(zi, f.read())
        subprocess.check_call([ZIPALIGN_BIN, "-f", "-p", "4", raw_jar, aligned_jar])
        shutil.copy2(aligned_jar, out_jar)
        os.chmod(out_jar, 0o644)


def patch_scan_package_utils(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    # 1. ScanPackageUtils.collectCertificatesLI: guard ParsingPackageUtils.getSigningDetails
    cert_anchor = (
        "    invoke-static {v4, p1, p4}, "
        "Lcom/android/internal/pm/pkg/parsing/ParsingPackageUtils;->getSigningDetails("
        "Landroid/content/pm/parsing/result/ParseInput;"
        "Lcom/android/internal/pm/parsing/pkg/ParsedPackage;Z)"
        "Landroid/content/pm/parsing/result/ParseResult;\n"
    )
    cert_replacement = (
        "    invoke-static {p1, p4}, "
        "Lcom/meizu/server/MeizuCompatHelper;->maybeSkipVerify(Ljava/lang/Object;Z)Z\n"
        "\n"
        "    move-result p4\n"
        "\n"
        + cert_anchor
    )
    assert text.count(cert_anchor) == 1, (
        f"Expected 1 collectCertificatesLI anchor in ScanPackageUtils.smali, found {text.count(cert_anchor)}"
    )
    text = text.replace(cert_anchor, cert_replacement, 1)

    # 2. ScanPackageUtils.applyPolicy: inject MeizuCompatHelper.applyPackageCompat(p0)
    policy_anchor = (
        "    invoke-static {p0, v0, p3}, "
        "Lcom/android/server/pm/parsing/library/PackageBackwardCompatibility;->modifySharedLibraries("
        "Lcom/android/internal/pm/parsing/pkg/ParsedPackage;ZZ)V\n"
    )
    policy_replacement = (
        policy_anchor
        + "\n"
        + "    invoke-static {p0}, "
        "Lcom/meizu/server/MeizuCompatHelper;->applyPackageCompat(Ljava/lang/Object;)V\n"
    )
    assert text.count(policy_anchor) == 1, (
        f"Expected 1 applyPolicy anchor in ScanPackageUtils.smali, found {text.count(policy_anchor)}"
    )
    text = text.replace(policy_anchor, policy_replacement, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_install_package_helper(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    pat = re.compile(
        r"([ \t]*)(invoke-static \{([vp]\d+), ([vp]\d+), ([vp]\d+)\}, "
        r"Lcom/android/internal/pm/pkg/parsing/ParsingPackageUtils;->getSigningDetails\("
        r"Landroid/content/pm/parsing/result/ParseInput;"
        r"Lcom/android/internal/pm/parsing/pkg/ParsedPackage;Z\)"
        r"Landroid/content/pm/parsing/result/ParseResult;\n)"
    )

    def repl(m: re.Match) -> str:
        indent, call_line, _input_reg, pkg_reg, skip_reg = m.groups()
        return (
            f"{indent}invoke-static {{{pkg_reg}, {skip_reg}}}, "
            f"Lcom/meizu/server/MeizuCompatHelper;->maybeSkipVerify(Ljava/lang/Object;Z)Z\n\n"
            f"{indent}move-result {skip_reg}\n\n"
            f"{indent}{call_line}"
        )

    new_text, count = pat.subn(repl, text)
    assert count == 2, (
        f"Expected 2 ParsingPackageUtils.getSigningDetails calls in InstallPackageHelper.smali, found {count}"
    )
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(new_text)


def patch_system_server(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    pat = re.compile(
        r'([ \t]*const-string v0, "StartSecurityStateManagerService"\n.*?'
        r'invoke-static \{v0, v3\}, Landroid/os/ServiceManager;->addService\(Ljava/lang/String;Landroid/os/IBinder;\)V\n.*?'
        r'invoke-virtual \{v2\}, Lcom/android/server/utils/TimingsTraceAndSlog;->traceEnd\(\)V\n)',
        re.S,
    )
    matches = list(pat.finditer(text))
    assert len(matches) == 1, (
        f"Expected 1 StartSecurityStateManagerService block in SystemServer.smali, found {len(matches)}"
    )
    inject = (
        "\n"
        "    invoke-static {v6}, "
        "Lcom/meizu/server/MeizuCompatHelper;->registerDeviceStateService(Landroid/content/Context;)V\n"
    )
    m = matches[0]
    new_text = text[: m.end()] + inject + text[m.end() :]
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(new_text)


def patch_broadcast_controller(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor = (
        "    const-wide/32 v7, 0x99ae1c7\n"
        "\n"
        "    invoke-static {v7, v8, v4}, "
        "Landroid/app/compat/CompatChanges;->isChangeEnabled(JI)Z\n"
        "\n"
        "    move-result v24\n"
    )
    replacement = (
        "    const-wide/32 v7, 0x99ae1c7\n"
        "\n"
        "    invoke-static {v7, v8, v4}, "
        "Landroid/app/compat/CompatChanges;->isChangeEnabled(JI)Z\n"
        "\n"
        "    move-result v0\n"
        "\n"
        "    invoke-static {v3, v0}, "
        "Lcom/meizu/server/MeizuCompatHelper;->shouldRequireExplicitReceiverExport(Ljava/lang/String;Z)Z\n"
        "\n"
        "    move-result v24\n"
    )
    assert text.count(anchor) == 1, (
        f"Expected 1 DYNAMIC_RECEIVER_EXPLICIT_EXPORT_REQUIRED anchor in BroadcastController.smali, "
        f"found {text.count(anchor)}"
    )
    text = text.replace(anchor, replacement, 1)
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_display_device_config(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor = (
        ".method public initFromFile(Ljava/io/File;)Z\n"
        "    .registers 10\n"
        "    .param p1, \"configFile\"    # Ljava/io/File;\n"
        "\n"
        "    .line 2097\n"
        "    invoke-virtual {p1}, Ljava/io/File;->exists()Z\n"
    )
    replacement = (
        ".method public initFromFile(Ljava/io/File;)Z\n"
        "    .registers 10\n"
        "    .param p1, \"configFile\"    # Ljava/io/File;\n"
        "\n"
        "    invoke-static {p1}, Lcom/meizu/server/MeizuCompatHelper;->resolveDisplayConfigFile(Ljava/io/File;)Ljava/io/File;\n"
        "\n"
        "    move-result-object p1\n"
        "\n"
        "    .line 2097\n"
        "    invoke-virtual {p1}, Ljava/io/File;->exists()Z\n"
    )
    assert text.count(anchor) == 1, (
        f"Expected 1 initFromFile anchor in DisplayDeviceConfig.smali, found {text.count(anchor)}"
    )
    text = text.replace(anchor, replacement, 1)
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_display_brightness_mapping_config(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor = (
        "    invoke-static {v0, v1}, "
        "Lcom/android/server/display/DisplayDeviceConfig;->getFloatArray(Landroid/content/res/TypedArray;F)[F\n"
        "\n"
        "    move-result-object v0\n"
        "\n"
        "    iput-object v0, p0, "
        "Lcom/android/server/display/config/DisplayBrightnessMappingConfig;->mBrightnessLevelsNits:[F\n"
    )
    replacement = (
        "    invoke-static {v0, v1}, "
        "Lcom/android/server/display/DisplayDeviceConfig;->getFloatArray(Landroid/content/res/TypedArray;F)[F\n"
        "\n"
        "    move-result-object v0\n"
        "\n"
        "    invoke-static {v0}, "
        "Lcom/meizu/server/MeizuCompatHelper;->resolveAutoBrightnessNits([F)[F\n"
        "\n"
        "    move-result-object v0\n"
        "\n"
        "    iput-object v0, p0, "
        "Lcom/android/server/display/config/DisplayBrightnessMappingConfig;->mBrightnessLevelsNits:[F\n"
    )
    assert text.count(anchor) == 1, (
        f"Expected 1 mBrightnessLevelsNits anchor in DisplayBrightnessMappingConfig.smali, "
        f"found {text.count(anchor)}"
    )
    text = text.replace(anchor, replacement, 1)
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


FINGERPRINT = "com/android/server/biometrics/sensors/fingerprint"
HIDL_CALLBACK = FINGERPRINT + "/hidl/HidlToAidlCallbackConverter"


def patch_fod_callbacks(smali_path: str) -> None:
    """End optical illumination on capture, not on eventual UI/session teardown.
    Leave the original HIDL -> MIUI callback arguments and dispatch untouched.
    """
    with open(smali_path, encoding="utf-8") as f:
        text = f.read()
    for signature, registers, hook in (
        ("onAcquired_2_2(JII)V", "p3, p4", "onHidlAcquired(II)V"),
        ("onAuthenticated(JIILjava/util/ArrayList;)V", "p3", "onHidlAuthenticated(I)V"),
        ("onEnrollResult(JIII)V", "p5", "onHidlEnrollResult(I)V"),
        ("onError(JII)V", "", "onHidlError()V"),
    ):
        # Keep .param and signature annotations ahead of the new instruction.
        method = r"^\.method public " + re.escape(signature) + r"\n(?:(?!^\.end method).)*?(?=^    \.line )"
        call = f"    invoke-static {{{registers}}}, L{FINGERPRINT}/MeizuFodSpotlight;->{hook}\n\n"
        text, count = re.subn(method, lambda m: m[0] + call, text, flags=re.M | re.S)
        assert count == 1, f"Expected one fingerprint {signature} entry, got {count}"
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {sys.argv[0]} <system_dir (e.g. work_build/system/system)>")

    script_dir = os.path.dirname(os.path.abspath(__file__))
    sys_dir = os.path.abspath(sys.argv[1])
    fw_dir = os.path.join(sys_dir, "framework")
    jar_path = os.path.join(fw_dir, "services.jar")
    assert os.path.isfile(jar_path), f"Missing {jar_path}"

    brand_srcs = [
        os.path.join(script_dir, "MeizuAppComponentFactory.java"),
        os.path.join(script_dir, "BuildExt.java"),
        os.path.join(script_dir, "ContextExt.java"),
        os.path.join(script_dir, "FlymeFeature.java"),
        os.path.join(script_dir, "IDeviceStateService.java"),
        os.path.join(script_dir, "DeviceStateManager.java"),
        os.path.join(script_dir, "MzTelephonyManager.java"),
    ]
    helper_srcs = [
        os.path.join(script_dir, "MeizuCompatHelper.java"),
        os.path.join(script_dir, "MeizuDeviceStateService.java"),
    ]
    brand_jar = os.path.join(fw_dir, "meizu-brand-compat.jar")
    build_brand_compat_jar(brand_srcs, brand_jar)

    with tempfile.TemporaryDirectory(prefix="meizu_services_") as tmp:
        helper_dex = compile_java_to_dex(helper_srcs, os.path.join(tmp, "helper"))

        # Locate DEX files holding ScanPackageUtils/InstallPackageHelper, SystemServer,
        # BroadcastController, and DisplayDeviceConfig/DisplayBrightnessMappingConfig.
        with zipfile.ZipFile(jar_path, "r") as zin:
            dex_names = sorted(
                n for n in zin.namelist() if re.fullmatch(r"classes\d*\.dex", n)
            )
            pm_dex_name = None
            ss_dex_name = None
            bc_dex_name = None
            disp_dex_name = None
            fp_dex_name = None
            for n in dex_names:
                d = zin.read(n)
                if f"L{HIDL_CALLBACK};".encode() in d:
                    assert fp_dex_name is None, "Ambiguous fingerprint HIDL callback DEX"
                    fp_dex_name = n
                if b"Lcom/android/server/pm/ScanPackageUtils;" in d:
                    assert b"Lcom/android/server/pm/InstallPackageHelper;" in d, (
                        "ScanPackageUtils and InstallPackageHelper unexpectedly in different DEX files"
                    )
                    pm_dex_name = n
                if b"Lcom/android/server/SystemServer;" in d:
                    ss_dex_name = n
                if b"Lcom/android/server/am/BroadcastController;" in d:
                    bc_dex_name = n
                if (
                    b"Display configuration is not a file: " in d
                    and b"Lcom/android/server/display/config/DisplayBrightnessMappingConfig;" in d
                ):
                    disp_dex_name = n
            assert pm_dex_name is not None, "ScanPackageUtils not found in services.jar"
            assert ss_dex_name is not None, "SystemServer not found in services.jar"
            assert bc_dex_name is not None, "BroadcastController not found in services.jar"
            assert disp_dex_name is not None, (
                "DisplayDeviceConfig/DisplayBrightnessMappingConfig not found in services.jar"
            )

            assert fp_dex_name is not None, "Fingerprint HIDL callback not found in services.jar"
            dex_targets = sorted({pm_dex_name, ss_dex_name, bc_dex_name, disp_dex_name, fp_dex_name})
            orig_dex_paths = {}
            for dn in dex_targets:
                p = os.path.join(tmp, f"orig_{dn}")
                with open(p, "wb") as f:
                    f.write(zin.read(dn))
                orig_dex_paths[dn] = p

        next_dex_idx = max(
            1 if n == "classes.dex" else int(n[len("classes") : -len(".dex")])
            for n in dex_names
        ) + 1
        extra_dex_name = f"classes{next_dex_idx}.dex"

        replacements = {extra_dex_name: helper_dex}
        dex_apis = {}
        for dn in dex_targets:
            api = dex_api_level(orig_dex_paths[dn])
            dex_apis[dn] = api
            smali_dir = os.path.join(tmp, f"smali_{dn}")
            subprocess.check_call(["baksmali", "d", "-a", str(api), orig_dex_paths[dn], "-o", smali_dir])
            if dn == fp_dex_name:
                patch_fod_callbacks(os.path.join(smali_dir, HIDL_CALLBACK + ".smali"))
            if dn == pm_dex_name:
                patch_scan_package_utils(
                    os.path.join(smali_dir, "com/android/server/pm/ScanPackageUtils.smali")
                )
                patch_install_package_helper(
                    os.path.join(smali_dir, "com/android/server/pm/InstallPackageHelper.smali")
                )
            if dn == ss_dex_name:
                patch_system_server(
                    os.path.join(smali_dir, "com/android/server/SystemServer.smali")
                )
            if dn == bc_dex_name:
                patch_broadcast_controller(
                    os.path.join(smali_dir, "com/android/server/am/BroadcastController.smali")
                )
            if dn == disp_dex_name:
                patch_display_device_config(
                    os.path.join(smali_dir, "com/android/server/display/DisplayDeviceConfig.smali")
                )
                patch_display_brightness_mapping_config(
                    os.path.join(
                        smali_dir,
                        "com/android/server/display/config/DisplayBrightnessMappingConfig.smali",
                    )
                )
            patched_dex = os.path.join(tmp, f"patched_{dn}")
            subprocess.check_call(["smali", "a", "-a", str(api), smali_dir, "-o", patched_dex])
            replacements[dn] = patched_dex

        raw_jar = os.path.join(tmp, "services.raw.jar")
        aligned_jar = os.path.join(tmp, "services.aligned.jar")
        with zipfile.ZipFile(jar_path, "r") as zin, zipfile.ZipFile(raw_jar, "w") as zout:
            for item in zin.infolist():
                if item.filename in replacements:
                    continue
                data = zin.read(item.filename)
                zi = zipfile.ZipInfo(item.filename, date_time=(2009, 1, 1, 0, 0, 0))
                zi.compress_type = (
                    zipfile.ZIP_STORED if item.filename.endswith(".dex") else zipfile.ZIP_DEFLATED
                )
                zout.writestr(zi, data)
            for dex_name, dex_file in replacements.items():
                zi = zipfile.ZipInfo(dex_name, date_time=(2009, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_STORED
                with open(dex_file, "rb") as f:
                    zout.writestr(zi, f.read())

        subprocess.check_call([ZIPALIGN_BIN, "-f", "-p", "4", raw_jar, aligned_jar])
        shutil.copy2(aligned_jar, jar_path)
        os.chmod(jar_path, 0o644)

    stale = [
        os.path.join(fw_dir, "services.jar.fsv_meta"),
        os.path.join(fw_dir, "oat/arm64/services.art"),
        os.path.join(fw_dir, "oat/arm64/services.art.fsv_meta"),
        os.path.join(fw_dir, "oat/arm64/services.odex"),
        os.path.join(fw_dir, "oat/arm64/services.odex.fsv_meta"),
        os.path.join(fw_dir, "oat/arm64/services.vdex"),
        os.path.join(fw_dir, "oat/arm64/services.vdex.fsv_meta"),
    ]
    removed = 0
    for p in stale:
        if os.path.exists(p):
            os.remove(p)
            removed += 1

    dex_summary = ", ".join(f"{dn} api={dex_apis[dn]}" for dn in dex_targets)
    print(
        f"Patched {jar_path} ({dex_summary}, "
        f"+{extra_dex_name} MeizuCompatHelper+MeizuDeviceStateService, "
        f"built {brand_jar}, removed {removed} stale oat/fsv_meta files)."
    )


if __name__ == "__main__":
    main()
