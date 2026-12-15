#!/usr/bin/env python3
"""Fix Intent.extractIntentFromKey on supported m2392 HyperOS 4 donors."""
import hashlib
from pathlib import Path
import struct
import sys
import zlib

# classes.dex, android.content.Intent.extractIntentFromKey, switch case 2.
# Parcel can restore an Intent[] as Parcelable[]. Keep the typed Bundle getter
# and validate the indexed element, not the container. Reuse mExtras (v0)
# and the index (v1) to fit the existing code item. :86 returns null.
DONORS = {
    # haotian OS4.0.4.0.XOBCNXM
    "e89f03f3dc3c8a2e59df816e45548ad6a853a261ddbb610796e3f1559245cb97": {
        "name": "haotian OS4.0.4.0",
        "fixed": "5476790df980239b2a848123d07177d6e6532f79164fbc4c1313ea37e62027dc",
        "offset": 27844,
        "size": 9811540,
        "site": 0x3DF29E,
        "crc_positions": (27814, 51394712),
        "old": bytes.fromhex(
            "5440 a07e 7110 4da6 0500 0c03 6e30 37e3 3001 0c00 1f00 a223 "
            "3800 2300 7110 4ca6 0500 0a01 2103 3531 1c00 7110 4ca6 0500 "
            "0a01 4601 0001 1101"
        ),
        "new": bytes.fromhex(
            "7110 4da6 0500 0c03 "  # 57: v3 = key.mKey
            "6e30 37e3 3001 0c00 "  # 5b: v0 = extras.getParcelableArray(v3, Intent.class)
            "7110 4ca6 0500 0a01 "  # 5f: v1 = key.mIndex
            "3800 2300 "            # 63: if-eqz v0, :86
            "3a01 2100 "            # 65: if-ltz v1, :86
            "2103 3531 1e00 "       # 67: if v1 >= v0.length, :86
            "4601 0001 "            # 6a: aget-object v1, v0, v1
            "2013 1713 3803 1800 "  # 6c: unless v1 instanceof Intent, :86
            "1f01 1713 1101"        # 70: return (Intent) v1
        ),
    },
    # pudding OS4.0.8.0.XPCCNXM
    "f2d2ed241df9da7aabd4f1870ad0e0fbdfcf3e1036e66cc3f81ad429665b9a99": {
        "name": "pudding OS4.0.8.0",
        "fixed": "9b260c1fffe1c5c8eb6ebddf7c516a188ce5056246e214eee0763e620a647aee",
        "offset": 27844,
        "size": 9811884,
        "site": 0x3DF246,
        "crc_positions": (27814, 51398340),
        "old": bytes.fromhex(
            "5440 a07e 7110 4fa6 0500 0c03 6e30 3ce3 3001 0c00 1f00 a423 "
            "3800 2300 7110 4ea6 0500 0a01 2103 3531 1c00 7110 4ea6 0500 "
            "0a01 4601 0001 1101"
        ),
        "new": bytes.fromhex(
            "7110 4fa6 0500 0c03 "  # 57: v3 = key.mKey
            "6e30 3ce3 3001 0c00 "  # 5b: v0 = extras.getParcelableArray(v3, Intent.class)
            "7110 4ea6 0500 0a01 "  # 5f: v1 = key.mIndex
            "3800 2300 "            # 63: if-eqz v0, :86
            "3a01 2100 "            # 65: if-ltz v1, :86
            "2103 3531 1e00 "       # 67: if v1 >= v0.length, :86
            "4601 0001 "            # 6a: aget-object v1, v0, v1
            "2013 1713 3803 1800 "  # 6c: unless v1 instanceof Intent, :86
            "1f01 1713 1101"        # 70: return (Intent) v1
        ),
    },
}
FIXED_DIGESTS = {spec["fixed"] for spec in DONORS.values()}


def patch(path: Path) -> None:
    if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1:
        raise SystemExit(f"{path}: expected a private staged copy")
    jar = bytearray(path.read_bytes())
    digest = hashlib.sha256(jar).hexdigest()
    if digest in FIXED_DIGESTS:
        print(f"{path}: Intent array fix already applied")
        return
    spec = DONORS.get(digest)
    if spec is None:
        raise SystemExit(f"{path}: unsupported framework.jar SHA256 {digest}")

    # The pinned JAR stores classes.dex uncompressed. Keep all ZIP offsets,
    # alignment, other DEXes and resources byte-for-byte identical.
    offset, size = spec["offset"], spec["size"]
    site, old, new = spec["site"], spec["old"], spec["new"]
    dex = memoryview(jar)[offset:offset + size]
    if dex[site:site + len(old)] != old or len(new) != len(old):
        raise SystemExit("Unexpected extractIntentFromKey bytecode")
    old_crc = struct.pack("<I", zlib.crc32(dex))
    dex[site:site + len(old)] = new
    dex[12:32] = hashlib.sha1(dex[32:]).digest()
    struct.pack_into("<I", dex, 8, zlib.adler32(dex[12:]))
    # CRC-32 in the local file header and the central directory entry.
    new_crc = struct.pack("<I", zlib.crc32(dex))
    for pos in spec["crc_positions"]:
        if jar[pos:pos + 4] != old_crc:
            raise SystemExit("Unexpected classes.dex ZIP CRC")
        jar[pos:pos + 4] = new_crc
    if hashlib.sha256(jar).hexdigest() != spec["fixed"]:
        raise SystemExit("Patched framework.jar SHA256 mismatch")
    path.write_bytes(jar)
    print(f"{path}: applied element-wise nested Intent array check ({spec['name']})")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {sys.argv[0]} STAGED_SYSTEM/framework/framework.jar")
    patch(Path(sys.argv[1]))
