#!/usr/bin/env python3
"""Fix mixed CPU/GPU YV12 allocation on the stock m2392 Adreno 740 stack."""
import hashlib
from pathlib import Path
import sys

STOCK = "02c964d28f2fe05c42e5f73d49830167b9868ae5f71f066ca0ecda14569b3cd9"
FIXED = "78380a12d4333b7fd0cd2bd65d6745639d2d4742c158c56336cafd4fb3fbd204"

# GetAlignedWidthAndHeight, YV12 only, after the GPU usage test at 0xe7dc.
# The CPU fallback rounds Y to 16, but the Vulkan importer advances by 64-
# aligned rows. Use the existing Adreno pixel alignment path for a sampled
# texture + CPU access, leaving higher producer flags (camera etc.) alone.
# Keep GetSize and GetYUVPlaneInfo's CPU chroma rule: align(Y_stride/2,16).
# In particular, 704 still has 352-byte chroma rows, not 384.
OFFSET = 0xe7e4
OLD = bytes.fromhex("2808a0521f0308eae8079f1a1f1f40f28000005409ff74d32801080ae8060036")
NEW = bytes.fromhex(
    "1f1f40f2"  # tst x24, #0xff                 ; CPU access bits
    "e0000054"  # b.eq 0xe804                     ; GPU-only, as before
    "1f0308f1"  # cmp x24, #0x200                 ; prior tst #0x300 is nonzero
    "a3000054"  # b.lo 0xe804                     ; plain texture + CPU
    "5807a0b6"  # tbz x24, #52, 0xe8dc            ; preserve stock exception
    "2808a052"  # mov w8, #0x410000
    "1f0308ea"  # tst x24, x8
    "e0060054"  # b.eq 0xe8dc                     ; otherwise fall through to GPU
)


def patch(path: Path) -> None:
    if path.is_symlink() or path.stat().st_nlink != 1:
        raise SystemExit(f"{path}: expected a private staged copy")
    original = path.read_bytes()
    digest = hashlib.sha256(original).hexdigest()
    if digest == FIXED:
        print(f"{path}: YV12 alignment already patched")
        return
    if digest != STOCK or original[OFFSET:OFFSET + len(OLD)] != OLD:
        raise SystemExit(f"{path}: unsupported libgrallocutils.so SHA256 {digest}")
    result = original[:OFFSET] + NEW + original[OFFSET + len(OLD):]
    if len(result) != len(original) or hashlib.sha256(result).hexdigest() != FIXED:
        raise SystemExit(f"{path}: bad YV12 patch result")
    path.write_bytes(result)
    print(f"{path}: use Adreno Y stride for CPU-accessible YV12 textures")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {sys.argv[0]} STAGED_VENDOR/lib64/libgrallocutils.so")
    patch(Path(sys.argv[1]))
