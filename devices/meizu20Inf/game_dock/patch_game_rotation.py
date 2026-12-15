#!/usr/bin/env python3
"""Narrow m2392/pudding dock orientation correction, before normal boot profile sync."""
import hashlib
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

TARGET = 'classes4.dex'
EXPECTED = 'bf4c485b078cdff027c5a913be11e0a411bc79714397a84cc37bf856813189f3'
METHOD = '.method public whitelist getRotation()I'
BEGIN = '    invoke-direct {p0}, Landroid/view/Display;->getLocalRotation()I\n\n    move-result v2\n'
END = '\n    monitor-exit v1\n\n    return v2'
# v1 is the monitor. v0 is the package name, v2 the current answer, v3 scratch.
# Only use the display info fetched by updateDisplayInfoLocked in this same method.
EXTRA = """
    # meizu20Inf: do not let a stale portrait service context push the game dock below the screen.
    and-int/lit8 v3, v2, 0x1
    if-nez v3, :m2392_dock_done
    iget v3, p0, Landroid/view/Display;->mDisplayId:I
    if-nez v3, :m2392_dock_done
    iget-object v3, p0, Landroid/view/Display;->mDisplayInfo:Landroid/view/DisplayInfo;
    iget v3, v3, Landroid/view/DisplayInfo;->rotation:I
    and-int/lit8 v3, v3, 0x1
    if-eqz v3, :m2392_dock_done
    const-string/jumbo v3, "com.miui.securitycenter"
    invoke-virtual {v3, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v3
    if-eqz v3, :m2392_dock_done
    invoke-static {}, Landroid/app/ActivityThread;->currentProcessName()Ljava/lang/String;
    move-result-object v0
    const-string/jumbo v3, "com.miui.securitycenter:ui"
    invoke-virtual {v3, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v3
    if-eqz v3, :m2392_dock_done
    iget-object v3, p0, Landroid/view/Display;->mDisplayInfo:Landroid/view/DisplayInfo;
    iget v2, v3, Landroid/view/DisplayInfo;->rotation:I
    :m2392_dock_done
"""


def change(text):
    if text.count(METHOD) != 1:
        raise ValueError("Expected one Display.getRotation() definition")
    start = text.index(METHOD)
    end = text.index(".end method", start)
    body = text[start:end]
    if (".registers 5" not in body or body.count(BEGIN + END) != 1
            or "Landroid/app/ActivityThread;->currentPackageName()Ljava/lang/String;" not in body
            or "->updateDisplayInfoLocked()V" not in body[:body.index(BEGIN)]):
        raise ValueError("Unexpected Display.getRotation() fallback")
    return text[:start] + body.replace(BEGIN + END, BEGIN + EXTRA + END) + text[end:]


def run(jar, utils):
    if not jar.is_file() or jar.is_symlink() or jar.name != "framework.jar":
        raise ValueError("Expected a staged framework.jar")
    spec = importlib.util.spec_from_file_location("port_dex", utils)
    lib = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lib)

    with tempfile.TemporaryDirectory(prefix="m2392_dock_", dir=jar.parent) as tmp:
        work = Path(tmp)
        dex = work / TARGET
        with zipfile.ZipFile(jar) as src:
            data = src.read(TARGET)
        if hashlib.sha256(data).hexdigest() != EXPECTED:
            raise ValueError("Unexpected pudding Display DEX; refusing to patch a different ROM")
        dex.write_bytes(data)

        tree = work / "tree"
        output = work / "out.dex"
        subprocess.run(["baksmali", "d", "-j", "8", "-o", tree, dex], check=True)
        display = tree / "android/view/Display.smali"
        display.write_text(change(display.read_text()))
        subprocess.run(["smali", "a", "-j", "8", "-a", "35", "-o", output, tree], check=True)
        patched = lib.restore_hiddenapi_flags(data, output.read_bytes(), label=TARGET)
        if b"com.miui.securitycenter:ui" not in patched:
            raise ValueError("Game Dock guard missing from assembled DEX")

        raw = work / "raw.jar"
        aligned = work / "aligned.jar"
        with zipfile.ZipFile(jar) as src, zipfile.ZipFile(raw, "w") as out:
            for entry in src.infolist():
                item = zipfile.ZipInfo(entry.filename, entry.date_time)
                item.external_attr = entry.external_attr
                item.compress_type = entry.compress_type
                out.writestr(item, patched if entry.filename == TARGET else src.read(entry))
        subprocess.run([lib.ZIPALIGN_BIN, "-f", "-p", "4", raw, aligned], check=True)
        subprocess.run([lib.ZIPALIGN_BIN, "-c", "-p", "4", aligned], check=True)
        with zipfile.ZipFile(jar) as src, zipfile.ZipFile(aligned) as out:
            if out.testzip() or src.namelist() != out.namelist():
                raise ValueError("Invalid repacked framework.jar")
            if [k for k in src.namelist() if src.read(k) != out.read(k)] != [TARGET]:
                raise ValueError("Unexpected framework.jar changes")
        aligned.chmod(0o644)
        aligned.replace(jar)
        print(f"m2392: Display.getRotation() fallback applied to {TARGET}; boot profile sync follows.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: patch_game_rotation.py FRAMEWORK_JAR BOOT_PROFILE_HELPER")
    run(Path(sys.argv[1]), Path(sys.argv[2]))
