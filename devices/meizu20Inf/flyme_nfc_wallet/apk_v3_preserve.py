#!/usr/bin/env python3
"""
Shared helper to repack an APK with updated/added DEX files while:
  1) Storing .dex, .so, and resources.arsc uncompressed (preserving original
     compression for all other entries),
  2) Running `zipalign -f -p 4` (4096-byte page alignment for .so, 4-byte for .dex/.arsc),
  3) Transplanting the original raw APK Signing Block (V2/V3) immediately before
     the Central Directory and updating EOCD cd_offset without shifting any entry data.

Because the APK Signing Block is inserted AFTER all local file entries and BEFORE the
Central Directory, all entry alignments remain intact and Android's
ApkSignatureSchemeV3Verifier.unsafeGetCertsWithoutVerification() extracts the exact
original platform X.509 signing certificate.
"""
import os
import shutil
import struct
import subprocess
import tempfile
import zipfile

ZIPALIGN_BIN = shutil.which("zipalign") or (os.path.join(os.environ["ANDROID_BUILD_TOOLS"], "zipalign") if "ANDROID_BUILD_TOOLS" in os.environ else "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/zipalign")
APK_SIG_BLOCK_MAGIC = b"APK Sig Block 42"
EOCD_SIG = b"PK\x05\x06"


def dex_api_level(dex_path: str) -> int:
    with open(dex_path, "rb") as f:
        magic = f.read(8)
    ver = magic[4:7].decode("ascii", errors="ignore")
    return {"035": 21, "037": 24, "038": 26, "039": 28, "040": 34, "041": 35}.get(ver, 35)


def _find_eocd(data: bytes) -> int:
    # EOCD is at least 22 bytes; comment max length is 65535
    search_start = max(0, len(data) - 65557)
    idx = data.rfind(EOCD_SIG, search_start)
    if idx < 0 or idx + 22 > len(data):
        raise ValueError("ZIP End of Central Directory (EOCD) not found")
    comment_len = struct.unpack_from("<H", data, idx + 20)[0]
    if idx + 22 + comment_len != len(data):
        raise ValueError("EOCD comment length mismatch")
    return idx


def extract_apk_signing_block(apk_path: str) -> bytes:
    with open(apk_path, "rb") as f:
        data = f.read()
    eocd_off = _find_eocd(data)
    cd_offset = struct.unpack_from("<I", data, eocd_off + 16)[0]
    if cd_offset < 32:
        raise ValueError(f"{apk_path}: cd_offset={cd_offset} too small for APK Signing Block")
    magic = data[cd_offset - 16 : cd_offset]
    if magic != APK_SIG_BLOCK_MAGIC:
        raise ValueError(f"{apk_path}: missing APK Signing Block magic (got {magic!r})")
    size_footer = struct.unpack_from("<Q", data, cd_offset - 24)[0]
    block_start = cd_offset - 8 - size_footer
    if block_start < 0:
        raise ValueError(f"{apk_path}: invalid signing block size {size_footer}")
    size_header = struct.unpack_from("<Q", data, block_start)[0]
    if size_header != size_footer:
        raise ValueError(
            f"{apk_path}: APK Signing Block header/footer mismatch ({size_header} != {size_footer})"
        )
    return data[block_start:cd_offset]


def inject_apk_signing_block(aligned_apk: str, sig_block: bytes, out_apk: str) -> None:
    with open(aligned_apk, "rb") as f:
        data = bytearray(f.read())
    eocd_off = _find_eocd(bytes(data))
    cd_offset = struct.unpack_from("<I", data, eocd_off + 16)[0]

    # Insert APK Signing Block directly before Central Directory and bump EOCD cd_offset.
    new_cd_offset = cd_offset + len(sig_block)
    out = bytearray()
    out.extend(data[:cd_offset])
    out.extend(sig_block)
    out.extend(data[cd_offset:])
    new_eocd_off = eocd_off + len(sig_block)
    struct.pack_into("<I", out, new_eocd_off + 16, new_cd_offset)

    with open(out_apk, "wb") as f:
        f.write(out)


def repack_and_preserve_v3(
    orig_apk: str,
    out_apk: str,
    dex_replacements: dict[str, bytes],
) -> None:
    sig_block = extract_apk_signing_block(orig_apk)

    with tempfile.TemporaryDirectory(prefix="apk_v3_repack_") as tmp:
        raw_apk = os.path.join(tmp, "raw.apk")
        aligned_apk = os.path.join(tmp, "aligned.apk")
        final_apk = os.path.join(tmp, "final.apk")

        with zipfile.ZipFile(orig_apk, "r") as zin, zipfile.ZipFile(raw_apk, "w") as zout:
            for item in zin.infolist():
                if item.filename in dex_replacements:
                    continue
                payload = zin.read(item.filename)
                zi = zipfile.ZipInfo(item.filename, date_time=(2009, 1, 1, 0, 0, 0))
                if (
                    item.compress_type == zipfile.ZIP_STORED
                    or item.filename.endswith((".dex", ".so"))
                    or item.filename == "resources.arsc"
                ):
                    zi.compress_type = zipfile.ZIP_STORED
                else:
                    zi.compress_type = zipfile.ZIP_DEFLATED
                zout.writestr(zi, payload)

            for name in sorted(dex_replacements.keys()):
                zi = zipfile.ZipInfo(name, date_time=(2009, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_STORED
                zout.writestr(zi, dex_replacements[name])

        subprocess.check_call([ZIPALIGN_BIN, "-f", "-p", "4", raw_apk, aligned_apk])
        inject_apk_signing_block(aligned_apk, sig_block, final_apk)

        # Self-verify ZIP integrity, page/4-byte alignment, and intact V3 signing block.
        subprocess.check_call(
            [ZIPALIGN_BIN, "-c", "-p", "4", final_apk],
            stdout=subprocess.DEVNULL,
        )
        with zipfile.ZipFile(final_apk, "r") as zchk:
            bad = zchk.testzip()
            assert bad is None, f"Corrupted ZIP entry in repacked APK: {bad}"
        roundtrip_sig = extract_apk_signing_block(final_apk)
        assert roundtrip_sig == sig_block, "V3 APK Signing Block roundtrip mismatch"

        shutil.copy2(final_apk, out_apk)
        os.chmod(out_apk, 0o644)
