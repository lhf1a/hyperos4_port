#!/usr/bin/env python3
"""
Patch HyperOS 4 /system/app/NQNfcNci/NQNfcNci.apk so
NfcService$NfcAdapterService.getNfcAdapterVendorInterface("nxp") returns our
NxpNfcAdapterBridge (implementing Flyme's com.nxp.nfc.INxpNfcAdapter TX 0x01..0x22
over HyperOS's existing NfcService / MiNfcAdapterService / NativeNfcManager /
NativeNfcSecureElement stack), preserving Xiaomi's V3 platform APK Signing Block
and 4096-byte page alignment on all embedded arm64-v8a .so libraries.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

from apk_v3_preserve import dex_api_level, repack_and_preserve_v3

ANDROID_JAR = os.environ.get("ANDROID_PLATFORM_JAR") or (os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar") if "ANDROID_SDK_ROOT" in os.environ and os.path.isfile(os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar")) else "/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar")
D8_BIN = shutil.which("d8") or (os.path.join(os.environ["ANDROID_BUILD_TOOLS"], "d8") if "ANDROID_BUILD_TOOLS" in os.environ else "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/d8")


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


def patch_nfc_adapter_service(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor = (
        ".method public getNfcAdapterVendorInterface(Ljava/lang/String;)Landroid/os/IBinder;\n"
        "    .registers 2\n"
        "\n"
        "    const/4 p0, 0x0\n"
        "\n"
        "    return-object p0\n"
        ".end method"
    )
    replacement = (
        ".method public getNfcAdapterVendorInterface(Ljava/lang/String;)Landroid/os/IBinder;\n"
        "    .registers 4\n"
        "\n"
        "    const-string v0, \"nxp\"\n"
        "\n"
        "    invoke-virtual {v0, p1}, Ljava/lang/String;->equalsIgnoreCase(Ljava/lang/String;)Z\n"
        "\n"
        "    move-result v0\n"
        "\n"
        "    if-eqz v0, :cond_11\n"
        "\n"
        "    iget-object v0, p0, Lcom/android/nfc/NfcService$NfcAdapterService;->this$0:Lcom/android/nfc/NfcService;\n"
        "\n"
        "    invoke-static {v0}, Lcom/meizu/nfc/compat/NxpNfcAdapterBridge;->getOrCreate(Ljava/lang/Object;)Landroid/os/IBinder;\n"
        "\n"
        "    move-result-object v0\n"
        "\n"
        "    return-object v0\n"
        "\n"
        "    :cond_11\n"
        "    const/4 v0, 0x0\n"
        "\n"
        "    return-object v0\n"
        ".end method"
    )
    assert text.count(anchor) == 1, (
        f"Expected 1 getNfcAdapterVendorInterface method in NfcService$NfcAdapterService.smali, found {text.count(anchor)}"
    )
    text = text.replace(anchor, replacement, 1)
    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_card_emulation_manager(smali_path: str) -> None:
    """Recognize FlymePay's eSE off-host PaymentServiceSMX alongside ESEWalletDummyService
    in HyperOS WALLET_FUSION route selection so selecting FlymePay routes NFC to eSE (1)
    rather than forcing Host/DH (0)."""
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor1 = (
        "    sget-object v5, Lcom/android/nfc/cardemulation/ESEWalletDummyService;->COMPONENT:Landroid/content/ComponentName;\n"
        "\n"
        "    invoke-virtual {p1}, Landroid/nfc/ComponentNameAndUser;->getComponentName()Landroid/content/ComponentName;\n"
        "\n"
        "    move-result-object v7\n"
        "\n"
        "    invoke-virtual {v5, v7}, Landroid/content/ComponentName;->equals(Ljava/lang/Object;)Z\n"
        "\n"
        "    move-result v5"
    )
    repl1 = (
        "    invoke-virtual {p1}, Landroid/nfc/ComponentNameAndUser;->getComponentName()Landroid/content/ComponentName;\n"
        "\n"
        "    move-result-object v7\n"
        "\n"
        "    invoke-static {v7}, Lcom/meizu/nfc/compat/NxpNfcAdapterBridge;->isEseWalletComponent(Landroid/content/ComponentName;)Z\n"
        "\n"
        "    move-result v5"
    )
    assert text.count(anchor1) == 1, (
        f"Expected 1 WALLET_FUSION onPreferredPaymentServiceChanged check in CardEmulationManager.smali, found {text.count(anchor1)}"
    )
    text = text.replace(anchor1, repl1, 1)

    anchor2 = (
        "    sget-object v0, Lcom/android/nfc/cardemulation/ESEWalletDummyService;->COMPONENT:Landroid/content/ComponentName;\n"
        "\n"
        "    invoke-interface {v1, v5}, Ljava/util/List;->get(I)Ljava/lang/Object;\n"
        "\n"
        "    move-result-object v3\n"
        "\n"
        "    check-cast v3, Landroid/nfc/cardemulation/ApduServiceInfo;\n"
        "\n"
        "    invoke-virtual {v3}, Landroid/nfc/cardemulation/ApduServiceInfo;->getComponent()Landroid/content/ComponentName;\n"
        "\n"
        "    move-result-object v3\n"
        "\n"
        "    invoke-virtual {v0, v3}, Landroid/content/ComponentName;->equals(Ljava/lang/Object;)Z\n"
        "\n"
        "    move-result v0"
    )
    repl2 = (
        "    invoke-interface {v1, v5}, Ljava/util/List;->get(I)Ljava/lang/Object;\n"
        "\n"
        "    move-result-object v3\n"
        "\n"
        "    check-cast v3, Landroid/nfc/cardemulation/ApduServiceInfo;\n"
        "\n"
        "    invoke-virtual {v3}, Landroid/nfc/cardemulation/ApduServiceInfo;->getComponent()Landroid/content/ComponentName;\n"
        "\n"
        "    move-result-object v3\n"
        "\n"
        "    invoke-static {v3}, Lcom/meizu/nfc/compat/NxpNfcAdapterBridge;->isEseWalletComponent(Landroid/content/ComponentName;)Z\n"
        "\n"
        "    move-result v0"
    )
    assert text.count(anchor2) == 1, (
        f"Expected 1 WALLET_FUSION first-boot route check in CardEmulationManager.smali, found {text.count(anchor2)}"
    )
    text = text.replace(anchor2, repl2, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def patch_mi_nfc_adapter_service(smali_path: str) -> None:
    """Intercept setSeRouting(0) from HyperOS Settings (MiuiNfcPayPreferenceController.onResume)
    and keep SE routing on eSE (1) whenever FlymePay PaymentServiceSMX is the default wallet."""
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    anchor = (
        ".method public setSeRouting(I)Z\n"
        "    .registers 7\n"
        "\n"
        "    .line 984\n"
        "    new-instance v0, Ljava/lang/StringBuilder;"
    )
    repl = (
        ".method public setSeRouting(I)Z\n"
        "    .registers 7\n"
        "\n"
        "    iget-object v0, p0, Lcom/android/nfc/NfcService$MiNfcAdapterService;->this$0:Lcom/android/nfc/NfcService;\n"
        "\n"
        "    invoke-static {v0, p1}, Lcom/meizu/nfc/compat/NxpNfcAdapterBridge;->normalizeSeRoute(Ljava/lang/Object;I)I\n"
        "\n"
        "    move-result p1\n"
        "\n"
        "    .line 984\n"
        "    new-instance v0, Ljava/lang/StringBuilder;"
    )
    assert text.count(anchor) == 1, (
        f"Expected 1 setSeRouting(I)Z method in NfcService$MiNfcAdapterService.smali, found {text.count(anchor)}"
    )
    text = text.replace(anchor, repl, 1)

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {sys.argv[0]} <target_NQNfcNci_dir>")

    script_dir = os.path.dirname(os.path.abspath(__file__))
    target_dir = os.path.abspath(sys.argv[1])
    target_apk = os.path.join(target_dir, "NQNfcNci.apk")
    bridge_java = os.path.join(script_dir, "NxpNfcAdapterBridge.java")

    assert os.path.isfile(target_apk), f"Missing {target_apk}"
    assert os.path.isfile(bridge_java), f"Missing {bridge_java}"

    with tempfile.TemporaryDirectory(prefix="meizu_nqnfc_patch_") as tmp:
        bridge_dex_path = compile_java_to_dex(bridge_java, os.path.join(tmp, "bridge"))

        orig_dex = os.path.join(tmp, "orig_classes.dex")
        with zipfile.ZipFile(target_apk, "r") as zin:
            with open(orig_dex, "wb") as f:
                f.write(zin.read("classes.dex"))

        api = dex_api_level(orig_dex)
        smali_dir = os.path.join(tmp, "smali")
        subprocess.check_call(["baksmali", "d", "-a", str(api), orig_dex, "-o", smali_dir])

        patch_nfc_adapter_service(
            os.path.join(smali_dir, "com/android/nfc/NfcService$NfcAdapterService.smali")
        )
        patch_card_emulation_manager(
            os.path.join(smali_dir, "com/android/nfc/cardemulation/CardEmulationManager.smali")
        )
        patch_mi_nfc_adapter_service(
            os.path.join(smali_dir, "com/android/nfc/NfcService$MiNfcAdapterService.smali")
        )

        patched_dex = os.path.join(tmp, "patched_classes.dex")
        subprocess.check_call(["smali", "a", "-a", str(api), smali_dir, "-o", patched_dex])

        with open(patched_dex, "rb") as f1, open(bridge_dex_path, "rb") as f2:
            repack_and_preserve_v3(
                target_apk,
                target_apk,
                {"classes.dex": f1.read(), "classes2.dex": f2.read()},
            )

    removed = 0
    for rel in ("NQNfcNci.apk.fsv_meta", "NQNfcNci.apk.prof", "oat"):
        p = os.path.join(target_dir, rel)
        if os.path.isdir(p):
            shutil.rmtree(p)
            removed += 1
        elif os.path.exists(p):
            os.remove(p)
            removed += 1

    print(
        f"Patched {target_apk} (api={api}, +classes2.dex NxpNfcAdapterBridge, "
        f"preserved V3 platform cert & page-aligned libs, cleaned {removed} stale artifacts)."
    )


if __name__ == "__main__":
    main()
