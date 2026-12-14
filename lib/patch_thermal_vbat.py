#!/usr/bin/env python3
"""Fix VBAT; pair IBAT with the software trip zone only on matching builds."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


LIB = Path(__file__).resolve().parent
STOCK = "1814ee9dcca2864baa32261859089a5d2af463cad21c22f7e9252b23bf72f84f"
PATCHED = "adeaeca25657dcc370a70843aa6f51b038398fe86304056eb8339964c2208868"
# Each range is within .text (file offset == VA in the supported PIE).
WINDOWS = (
    (0x22574, 0x225C0),  # initialize_sensor: NaN in unused VBAT upper slots
    (0x2342C, 0x234AC),  # estimateSeverity: 100 mV recovery, unchanged trips
    (0x23BA0, 0x23BA4),  # initThreshold: do not write an undefined upper trip
)


IBAT_FIXED = "9aabb087244510b35ec5de95458bca0febeb2bbabc12559824cac0fcb58dbcfa"
IBAT_MODULE = "m2392_thermal_ibat.ko"
IBAT_HW = b"pm8550b-ibat-lvl0"
IBAT_MONITOR = b"pm8550b-ibat-hal0"


def has_ibat_monitor(image: Path, extractor: Path) -> bool:
    """Never select a required HAL sensor missing from the paired vendor_dlkm."""
    with tempfile.TemporaryDirectory(prefix="m2392-ibat-") as td:
        modules = Path(td) / "vendor_dlkm/lib/modules"

        def get(name: str) -> Path:
            subprocess.run([str(extractor), "-i", str(image), "-o", td,
                            "-T1", "-s", "-X", f"lib/modules/{name}"],
                           check=True, stdout=subprocess.DEVNULL)
            return modules / name

        loaded = get("modules.load").read_text().splitlines()
        if IBAT_MODULE not in loaded:
            print("Legacy vendor_dlkm: keeping original IBAT source", file=sys.stderr)
            return False
        blob = get(IBAT_MODULE).read_bytes()
        if not blob.startswith(b"\x7fELF") or IBAT_MONITOR not in blob or IBAT_HW not in blob:
            raise SystemExit("Unexpected IBAT module in vendor_dlkm")
        return True


def assemble() -> bytes:
    src = LIB / "thermal_vbat.S"
    with tempfile.TemporaryDirectory(prefix="m2392-vbat-") as td:
        obj, raw = Path(td) / "vbat.o", Path(td) / "vbat.raw"
        if shutil.which("aarch64-linux-gnu-as") and shutil.which("aarch64-linux-gnu-objcopy"):
            assembler = ["aarch64-linux-gnu-as"]
            objcopy = "aarch64-linux-gnu-objcopy"
        elif shutil.which("clang") and shutil.which("llvm-objcopy"):
            assembler = ["clang", "--target=aarch64-linux-gnu", "-x", "assembler", "-c"]
            objcopy = "llvm-objcopy"
        else:
            raise SystemExit("Install binutils-aarch64-linux-gnu or clang + llvm-objcopy")
        subprocess.run([*assembler, str(src), "-o", str(obj)], check=True)
        subprocess.run([objcopy, "-O", "binary", "-j", ".text", str(obj), str(raw)], check=True)
        return raw.read_bytes()


def patch(path: Path, ibat: bool = False) -> None:
    if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1:
        raise SystemExit(f"Expected a private staged HAL copy: {path}")
    if LIB.parent / "stock_erofs" in path.resolve().parents:
        raise SystemExit("Refusing to modify stock_erofs")
    data = bytearray(path.read_bytes())
    digest = hashlib.sha256(data).hexdigest()
    goal = IBAT_FIXED if ibat else PATCHED
    if digest == goal:
        print(f"{path}: requested thermal profile already applied")
        return
    if digest not in (STOCK, PATCHED):
        raise SystemExit(f"{path}: unsupported Thermal HAL SHA-256 {digest}")
    raw = assemble()
    for start, end in WINDOWS:
        data[start:end] = raw[start:end]
    if hashlib.sha256(data).hexdigest() != PATCHED:
        raise SystemExit("VBAT fix verification failed; staged file not changed")
    if ibat:
        # The kalama constructor loads 16 bytes from 0x780a then appends '0'.
        if data[0x780a:0x781b] != IBAT_HW or len(IBAT_HW) != len(IBAT_MONITOR):
            raise SystemExit("Unexpected IBAT sensor name")
        data[0x780a:0x781b] = IBAT_MONITOR
        data[0x23b34:0x23b84] = raw[0x23b34:0x23b84]
    if hashlib.sha256(data).hexdigest() != goal:
        raise SystemExit("Thermal profile verification failed; staged file not changed")
    # Write the existing private staging inode; keep its executable mode.
    path.write_bytes(data)
    print(f"{path}: VBAT fixed; IBAT reporting zone={ibat}")


if __name__ == "__main__":
    if len(sys.argv) not in (2, 4):
        raise SystemExit(f"Usage: {sys.argv[0]} STAGED_HAL [VENDOR_DLKM_IMG EXTRACT_EROFS]")
    enable_ibat = len(sys.argv) == 4 and has_ibat_monitor(Path(sys.argv[2]), Path(sys.argv[3]))
    patch(Path(sys.argv[1]), ibat=enable_ibat)
