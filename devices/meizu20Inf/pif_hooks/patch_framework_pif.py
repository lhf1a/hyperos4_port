#!/usr/bin/env python3
"""
Inject built-in Play Integrity Fix (MeizuPifHooks) into HyperOS 4 /system/framework/framework.jar
and keep Android 17 ART boot-image artifacts & boot-image.{prof,bprof} 100% consistent.

- Compiles MeizuPifHooks.java -> next classesN.dex (classes7.dex on haotian/pudding).
- Hooks android.app.Instrumentation.newApplication (both overloads) to call
  MeizuPifHooks.onNewApplication(context).
- Hooks android.security.keystore2.AndroidKeyStoreSpi.engineGetCertificateChain(String)
  to call MeizuPifHooks.onEngineGetCertificateChain().
- Preserves Android 17 DEX hiddenapi_class_data_item (0xf000) flags with 0 differences
  (working around Debian baksmali/smali 2.5.2 stripping bit 0x20 / max-target-s flags).
- Repacks framework.jar with uncompressed 4-byte-aligned DEX entries and removes stale
  framework.jar.fsv_meta.
- Strips all stale prebuilt /system/framework/{,arm64/,arm/}boot* boot-image artifacts
  invalidated by modifying framework.jar (primary 29-component boot.art + mainline
  boot-framework-adservices.art bound via bootclasspath-checksums) and remaps
  /system/etc/boot-image.{prof,bprof} so Android 17 odrefresh cleanly recompiles the
  full boot image on /data without ProfileCompilationInfo::VerifyProfileData failure.

Must run AFTER lib/patch_intent_array.py (which validates stock donor framework.jar SHA-256).
"""
import argparse
import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
FLYME_WALLET_DIR = HERE.parent / "flyme_nfc_wallet"
sys.path.insert(0, str(FLYME_WALLET_DIR))

from apk_v3_preserve import ZIPALIGN_BIN, dex_api_level  # noqa: E402

ANDROID_JAR = os.environ.get("ANDROID_PLATFORM_JAR") or (
    os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar")
    if "ANDROID_SDK_ROOT" in os.environ
    and os.path.isfile(os.path.join(os.environ["ANDROID_SDK_ROOT"], "platforms/android-35/android.jar"))
    else "/home/kanoyami/nte-ue-gradle/sdk/platforms/android-35/android.jar"
)
D8_BIN = shutil.which("d8") or (
    os.path.join(os.environ["ANDROID_BUILD_TOOLS"], "d8")
    if "ANDROID_BUILD_TOOLS" in os.environ
    else "/home/kanoyami/nte-ue-gradle/sdk/build-tools/35.0.1/d8"
)

TYPE_MAP_LIST = 0x1000
TYPE_HIDDENAPI_CLASS_DATA_ITEM = 0xF000

# Methods whose bytecode instructions are mutated (inline-cache dex_pc inside
# these methods would shift, so any inline caches on them are cleared while
# preserving their hot/startup/post_startup flags).
MUTATED_METHODS = {
    (
        b"Landroid/app/Instrumentation;",
        b"newApplication",
        b"(Ljava/lang/Class;Landroid/content/Context;)Landroid/app/Application;",
    ),
    (
        b"Landroid/app/Instrumentation;",
        b"newApplication",
        b"(Ljava/lang/ClassLoader;Ljava/lang/String;Landroid/content/Context;)Landroid/app/Application;",
    ),
    (
        b"Landroid/security/keystore2/AndroidKeyStoreSpi;",
        b"engineGetCertificateChain",
        b"(Ljava/lang/String;)[Ljava/security/cert/Certificate;",
    ),
    (
        b"Landroid/content/Intent;",
        b"extractIntentFromKey",
        b"(Landroid/content/Intent$IntentKey;)Landroid/content/Intent;",
    ),
}


# ---------------------------------------------------------------------------
# DEX binary helpers & exact hiddenapi_class_data_item (0xf000) preservation
# ---------------------------------------------------------------------------

def _read_uleb128(buf: bytes | bytearray | memoryview, pos: int) -> tuple[int, int]:
    val = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if (b & 0x80) == 0:
            return val, pos
        shift += 7


def _encode_uleb128(val: int) -> bytes:
    assert val >= 0
    out = bytearray()
    while True:
        b = val & 0x7F
        val >>= 7
        if val:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


class DexInfo:
    """Minimal, exact DEX 035-041 structural parser for hiddenapi & boot-profile remapping."""

    def __init__(self, data: bytes):
        self.data = data
        if not data.startswith(b"dex\n") or data[7:8] != b"\x00":
            raise ValueError(f"Not a valid DEX file (magic={data[:8]!r})")
        (
            self.file_size,
            self.header_size,
            self.endian_tag,
            _link_size,
            _link_off,
            self.map_off,
            self.string_ids_size,
            self.string_ids_off,
            self.type_ids_size,
            self.type_ids_off,
            self.proto_ids_size,
            self.proto_ids_off,
            self.field_ids_size,
            self.field_ids_off,
            self.method_ids_size,
            self.method_ids_off,
            self.class_defs_size,
            self.class_defs_off,
            self.data_size,
            self.data_off,
        ) = struct.unpack_from("<20I", data, 32)
        if self.endian_tag != 0x12345678:
            raise ValueError(f"Unsupported DEX endian tag: 0x{self.endian_tag:08x}")

        # Parse string_ids -> raw MUTF-8 bytes (safe against surrogate pairs)
        str_offs = struct.unpack_from(f"<{self.string_ids_size}I", data, self.string_ids_off)
        strings: list[bytes] = []
        for off in str_offs:
            _, p = _read_uleb128(data, off)
            z = data.index(0, p)
            strings.append(data[p:z])
        self.strings = strings

        # Parse type_ids -> descriptor bytes
        type_str_idxs = struct.unpack_from(f"<{self.type_ids_size}I", data, self.type_ids_off)
        self.types = [strings[i] for i in type_str_idxs]

        # Parse proto_ids -> b"(param1param2...)ret"
        protos: list[bytes] = []
        for i in range(self.proto_ids_size):
            _shorty, ret_idx, params_off = struct.unpack_from("<III", data, self.proto_ids_off + i * 12)
            if params_off == 0:
                param_bytes = b""
            else:
                plen = struct.unpack_from("<I", data, params_off)[0]
                pidxs = struct.unpack_from(f"<{plen}H", data, params_off + 4)
                param_bytes = b"".join(self.types[t] for t in pidxs)
            protos.append(b"(" + param_bytes + b")" + self.types[ret_idx])
        self.protos = protos

        # Parse field_ids -> (class_desc, name, type_desc)
        fields: list[tuple[bytes, bytes, bytes]] = []
        for i in range(self.field_ids_size):
            cls_i, typ_i, name_i = struct.unpack_from("<HHI", data, self.field_ids_off + i * 8)
            fields.append((self.types[cls_i], strings[name_i], self.types[typ_i]))
        self.fields = fields

        # Parse method_ids -> (class_desc, name, proto_sig)
        methods: list[tuple[bytes, bytes, bytes]] = []
        for i in range(self.method_ids_size):
            cls_i, proto_i, name_i = struct.unpack_from("<HHI", data, self.method_ids_off + i * 8)
            methods.append((self.types[cls_i], strings[name_i], protos[proto_i]))
        self.methods = methods

        # Parse map_list
        map_cnt = struct.unpack_from("<I", data, self.map_off)[0]
        self.map_items: list[tuple[int, int, int, int]] = [
            struct.unpack_from("<HHII", data, self.map_off + 4 + i * 12)
            for i in range(map_cnt)
        ]

    def iter_class_members(self) -> list[tuple[int, bytes, int, list[tuple[str, bytes, bytes]]]]:
        """
        Return list of (class_def_idx, class_desc, class_data_off, members) in exact class_defs order.
        Each member is (kind, name, sig) in exact class_data_item order: sf, if, dm, vm.
        """
        data = self.data
        res = []
        for cidx in range(self.class_defs_size):
            cls_type_idx = struct.unpack_from("<I", data, self.class_defs_off + cidx * 32)[0]
            cdata_off = struct.unpack_from("<I", data, self.class_defs_off + cidx * 32 + 24)[0]
            cls_desc = self.types[cls_type_idx]
            if cdata_off == 0:
                res.append((cidx, cls_desc, 0, []))
                continue
            p = cdata_off
            sf_cnt, p = _read_uleb128(data, p)
            if_cnt, p = _read_uleb128(data, p)
            dm_cnt, p = _read_uleb128(data, p)
            vm_cnt, p = _read_uleb128(data, p)
            members: list[tuple[str, bytes, bytes]] = []
            for kind, cnt in (("sf", sf_cnt), ("if", if_cnt)):
                idx = 0
                for _ in range(cnt):
                    diff, p = _read_uleb128(data, p)
                    _access, p = _read_uleb128(data, p)
                    idx += diff
                    _fcls, fname, ftype = self.fields[idx]
                    members.append((kind, fname, ftype))
            for kind, cnt in (("dm", dm_cnt), ("vm", vm_cnt)):
                idx = 0
                for _ in range(cnt):
                    diff, p = _read_uleb128(data, p)
                    _access, p = _read_uleb128(data, p)
                    _code_off, p = _read_uleb128(data, p)
                    idx += diff
                    _mcls, mname, mproto = self.methods[idx]
                    members.append((kind, mname, mproto))
            res.append((cidx, cls_desc, cdata_off, members))
        return res

    def extract_hiddenapi(self) -> tuple[dict[tuple[bytes, str, bytes, bytes], int], set[bytes]]:
        """
        Parse hiddenapi_class_data_item (0xf000) into:
          - flags_map: {(class_desc, kind, name, sig): flags_int} for EVERY member in the DEX
          - classes_with_entry: set of class_desc that had a non-zero offset in 0xf000
        """
        h_items = [m for m in self.map_items if m[0] == TYPE_HIDDENAPI_CLASS_DATA_ITEM]
        flags_map: dict[tuple[bytes, str, bytes, bytes], int] = {}
        classes_with_entry: set[bytes] = set()
        class_members = self.iter_class_members()
        if not h_items:
            for _cidx, cls_desc, _cdata_off, members in class_members:
                for kind, name, sig in members:
                    flags_map[(cls_desc, kind, name, sig)] = 0
            return flags_map, classes_with_entry

        _, _, _, h_off = h_items[0]
        h_size = struct.unpack_from("<I", self.data, h_off)[0]
        offsets = struct.unpack_from(f"<{self.class_defs_size}I", self.data, h_off + 4)

        for cidx, cls_desc, _cdata_off, members in class_members:
            rel_off = offsets[cidx]
            if rel_off == 0:
                for kind, name, sig in members:
                    flags_map[(cls_desc, kind, name, sig)] = 0
            else:
                assert rel_off < h_size, f"hiddenapi rel_off {rel_off} >= size {h_size}"
                classes_with_entry.add(cls_desc)
                hp = h_off + rel_off
                for kind, name, sig in members:
                    fl, hp = _read_uleb128(self.data, hp)
                    flags_map[(cls_desc, kind, name, sig)] = fl
                assert hp - h_off <= h_size, f"hiddenapi stream overran size ({hp - h_off} > {h_size})"

        return flags_map, classes_with_entry


def restore_hiddenapi_flags(stock_dex: bytes, assembled_dex: bytes, label: str = "") -> bytes:
    """
    Replace assembled_dex's hiddenapi_class_data_item (0xf000) with the exact original
    Android 17 flags from stock_dex, recomputing map_list, file_size, data_size, SHA-1,
    and Adler32, and self-verifying 0 differences across 100% of members.
    """
    stock_info = DexInfo(stock_dex)
    stock_flags, stock_has_entry = stock_info.extract_hiddenapi()

    asm_info = DexInfo(assembled_dex)
    asm_classes = asm_info.iter_class_members()

    header_len = 4 + 4 * asm_info.class_defs_size
    offsets = [0] * asm_info.class_defs_size
    stream_buf = bytearray()
    matched_keys: set[tuple[bytes, str, bytes, bytes]] = set()
    missing_keys: list[tuple[bytes, str, bytes, bytes]] = []

    for cidx, cls_desc, cdata_off, members in asm_classes:
        if cdata_off == 0 or not members:
            offsets[cidx] = 0
            continue
        cls_flags: list[int] = []
        for kind, name, sig in members:
            key = (cls_desc, kind, name, sig)
            if key not in stock_flags:
                missing_keys.append(key)
                cls_flags.append(0)
            else:
                matched_keys.add(key)
                cls_flags.append(stock_flags[key])
        if any(f != 0 for f in cls_flags) or cls_desc in stock_has_entry:
            offsets[cidx] = header_len + len(stream_buf)
            for f in cls_flags:
                stream_buf.extend(_encode_uleb128(f))
        else:
            offsets[cidx] = 0

    if missing_keys:
        raise RuntimeError(
            f"{label}: {len(missing_keys)} assembled member(s) not found in stock DEX hiddenapi map "
            f"(first: {missing_keys[0]!r})"
        )
    if len(matched_keys) != len(stock_flags):
        extra = set(stock_flags.keys()) - matched_keys
        raise RuntimeError(
            f"{label}: {len(extra)} stock member(s) missing from assembled DEX "
            f"(first: {next(iter(extra))!r})"
        )

    has_any_hiddenapi = bool(stream_buf)
    sorted_map = sorted(asm_info.map_items, key=lambda x: x[3])
    if sorted_map[-1][0] != TYPE_MAP_LIST:
        raise RuntimeError(f"{label}: expected map_list (0x1000) to be last DEX section, got 0x{sorted_map[-1][0]:04x}")

    if len(sorted_map) >= 2 and sorted_map[-2][0] == TYPE_HIDDENAPI_CLASS_DATA_ITEM:
        cut_off = sorted_map[-2][3]
        base_map_items = [m for m in asm_info.map_items if m[0] not in (TYPE_HIDDENAPI_CLASS_DATA_ITEM, TYPE_MAP_LIST)]
    else:
        if any(m[0] == TYPE_HIDDENAPI_CLASS_DATA_ITEM for m in asm_info.map_items):
            raise RuntimeError(f"{label}: hiddenapi section (0xf000) is not immediately before map_list")
        cut_off = sorted_map[-1][3]
        base_map_items = [m for m in asm_info.map_items if m[0] != TYPE_MAP_LIST]

    assert cut_off % 4 == 0, f"{label}: hiddenapi cut_off {cut_off} is not 4-byte aligned"

    out = bytearray(assembled_dex[:cut_off])
    new_map_items = list(base_map_items)

    if has_any_hiddenapi:
        h_off = len(out)
        total_size = header_len + len(stream_buf)
        out.extend(struct.pack("<I", total_size))
        out.extend(struct.pack(f"<{len(offsets)}I", *offsets))
        out.extend(stream_buf)
        pad = (-len(out)) & 3
        if pad:
            out.extend(b"\x00" * pad)
        new_map_items.append((TYPE_HIDDENAPI_CLASS_DATA_ITEM, 0, 1, h_off))

    new_map_off = len(out)
    assert new_map_off % 4 == 0
    new_map_items.append((TYPE_MAP_LIST, 0, 1, new_map_off))
    out.extend(struct.pack("<I", len(new_map_items)))
    for m_type, m_unused, m_size, m_off in new_map_items:
        out.extend(struct.pack("<HHII", m_type, m_unused, m_size, m_off))

    new_file_size = len(out)
    new_data_size = new_file_size - asm_info.data_off
    struct.pack_into("<I", out, 32, new_file_size)
    struct.pack_into("<I", out, 52, new_map_off)
    struct.pack_into("<I", out, 104, new_data_size)

    out[12:32] = hashlib.sha1(memoryview(out)[32:]).digest()
    struct.pack_into("<I", out, 8, zlib.adler32(memoryview(out)[12:]) & 0xFFFFFFFF)

    final_bytes = bytes(out)

    # Built-in 0-diff self-verification
    verify_flags, _ = DexInfo(final_bytes).extract_hiddenapi()
    if verify_flags != stock_flags:
        diffs = sum(1 for k, v in stock_flags.items() if verify_flags.get(k) != v)
        raise RuntimeError(f"{label}: hiddenapi self-verification failed ({diffs} diffs)")

    return final_bytes


# ---------------------------------------------------------------------------
# Android 17 boot-image.{prof,bprof} remapping & stale boot* artifact cleanup
# ---------------------------------------------------------------------------

def _dex_profile_key(dex_name: str) -> str:
    return "framework.jar" if dex_name == "classes.dex" else f"framework.jar!{dex_name}"


def _dex_bprof_key(dex_name: str) -> str:
    return "/system/framework/framework.jar" if dex_name == "classes.dex" else f"/system/framework/framework.jar!{dex_name}"


def _build_dex_remap(orig_dex: bytes, new_dex: bytes, new_crc: int) -> dict:
    orig_info = DexInfo(orig_dex)
    new_info = DexInfo(new_dex)

    if orig_info.types == new_info.types and orig_info.methods == new_info.methods:
        # In-place bytecode-only patch (e.g. patch_intent_array.py): indices unchanged!
        return {
            "crc": new_crc,
            "old_nt": orig_info.type_ids_size,
            "new_nt": new_info.type_ids_size,
            "old_nm": orig_info.method_ids_size,
            "new_nm": new_info.method_ids_size,
            "type_map": None,
            "method_map": None,
            "mutated_old_mids": {
                i for i, m in enumerate(orig_info.methods) if m in MUTATED_METHODS
            },
        }

    new_type_idx = {desc: i for i, desc in enumerate(new_info.types)}
    type_map: dict[int, int] = {}
    for old_i, desc in enumerate(orig_info.types):
        ni = new_type_idx.get(desc)
        if ni is not None:
            type_map[old_i] = ni

    new_meth_idx = {sig: i for i, sig in enumerate(new_info.methods)}
    method_map: dict[int, int] = {}
    for old_i, sig in enumerate(orig_info.methods):
        ni = new_meth_idx.get(sig)
        if ni is not None:
            method_map[old_i] = ni

    mutated_old_mids = {
        i for i, m in enumerate(orig_info.methods) if m in MUTATED_METHODS
    }

    return {
        "crc": new_crc,
        "old_nt": orig_info.type_ids_size,
        "new_nt": new_info.type_ids_size,
        "old_nm": orig_info.method_ids_size,
        "new_nm": new_info.method_ids_size,
        "type_map": type_map,
        "method_map": method_map,
        "mutated_old_mids": mutated_old_mids,
    }


def _remap_tid(tid: int, rm: dict) -> int | None:
    if tid < rm["old_nt"]:
        if rm["type_map"] is None:
            return tid
        return rm["type_map"].get(tid)
    # Extra descriptor index: encoded as (num_type_ids + extra_idx)
    extra_idx = tid - rm["old_nt"]
    return rm["new_nt"] + extra_idx


def _remap_class_section(sec_bytes: bytes, remaps_by_idx: dict[int, dict]) -> bytes:
    p = 0
    out = bytearray()
    while p < len(sec_bytes):
        idx, ncls = struct.unpack_from("<HH", sec_bytes, p)
        p += 4
        tids: list[int] = []
        cur = 0
        for _ in range(ncls):
            cur += struct.unpack_from("<H", sec_bytes, p)[0]
            p += 2
            tids.append(cur)
        rm = remaps_by_idx.get(idx)
        if rm is not None and rm["type_map"] is not None:
            remapped = []
            for t in tids:
                nt = _remap_tid(t, rm)
                if nt is not None:
                    remapped.append(nt)
            remapped = sorted(set(remapped))
        else:
            remapped = tids
        if remapped:
            out.extend(struct.pack("<HH", idx, len(remapped)))
            prev = 0
            for t in remapped:
                out.extend(struct.pack("<H", t - prev))
                prev = t
    assert p == len(sec_bytes)
    return bytes(out)


def _remap_methods_section(
    sec_bytes: bytes,
    dex_entries: list[tuple[str, int, int, int]],
    remaps_by_idx: dict[int, dict],
) -> bytes:
    p = 0
    out = bytearray()
    while p < len(sec_bytes):
        idx, dsz = struct.unpack_from("<HI", sec_bytes, p)
        p += 6
        end = p + dsz
        rm = remaps_by_idx.get(idx)
        if rm is None or (rm["method_map"] is None and not rm["mutated_old_mids"]):
            out.extend(struct.pack("<HI", idx, dsz))
            out.extend(sec_bytes[p:end])
            p = end
            continue

        mask = struct.unpack_from("<H", sec_bytes, p)[0]
        p += 2
        old_nm = dex_entries[idx][3]
        new_nm = rm["new_nm"]
        bmap_flags = mask & ~1
        pop = bin(bmap_flags).count("1")
        old_bm_bytes = (pop * old_nm + 7) // 8
        old_bm = sec_bytes[p : p + old_bm_bytes]
        p += old_bm_bytes

        # Remap startup / post_startup bitmaps
        if rm["method_map"] is None:
            new_bm = old_bm
        else:
            new_bm_bytes = (pop * new_nm + 7) // 8
            new_bm_arr = bytearray(new_bm_bytes)
            mmap = rm["method_map"]
            for plane in range(pop):
                old_base = plane * old_nm
                new_base = plane * new_nm
                for old_mid in range(old_nm):
                    bit_pos = old_base + old_mid
                    if old_bm[bit_pos >> 3] & (1 << (bit_pos & 7)):
                        new_mid = mmap.get(old_mid)
                        if new_mid is not None:
                            nb = new_base + new_mid
                            new_bm_arr[nb >> 3] |= 1 << (nb & 7)
            new_bm = bytes(new_bm_arr)

        # Parse & remap hot methods + inline caches
        hot_records: list[tuple[int, bytes]] = []
        if mask & 1:
            cur_m = 0
            while p < end:
                mdelta, ic_cnt = struct.unpack_from("<HH", sec_bytes, p)
                p += 4
                cur_m += mdelta
                ics_out = bytearray()
                kept_ic = 0
                is_mutated = cur_m in rm["mutated_old_mids"]
                for _ in range(ic_cnt):
                    dex_pc = struct.unpack_from("<H", sec_bytes, p)[0]
                    enc = sec_bytes[p + 2]
                    p += 3
                    if enc in (6, 7):
                        if not is_mutated:
                            ics_out.extend(struct.pack("<HB", dex_pc, enc))
                            kept_ic += 1
                    else:
                        assert 1 <= enc <= 5, f"Unexpected inline cache encoding {enc}"
                        raw_tids = [struct.unpack_from("<H", sec_bytes, p + 2 * k)[0] for k in range(enc)]
                        p += 2 * enc
                        if is_mutated:
                            continue
                        new_tids = []
                        ok = True
                        for t in raw_tids:
                            nt = _remap_tid(t, rm)
                            if nt is None:
                                ok = False
                                break
                            new_tids.append(nt)
                        if ok:
                            ics_out.extend(struct.pack("<HB", dex_pc, len(new_tids)))
                            for nt in new_tids:
                                ics_out.extend(struct.pack("<H", nt))
                            kept_ic += 1
                new_mid = cur_m if rm["method_map"] is None else rm["method_map"].get(cur_m)
                if new_mid is not None:
                    hot_records.append((new_mid, struct.pack("<H", kept_ic) + bytes(ics_out)))
        assert p == end, f"Method section parse mismatch for dex {idx}: {p} != {end}"

        hot_records.sort(key=lambda x: x[0])
        body = bytearray()
        body.extend(struct.pack("<H", mask))
        body.extend(new_bm)
        prev_m = 0
        for new_mid, ic_blob in hot_records:
            body.extend(struct.pack("<H", new_mid - prev_m))
            body.extend(ic_blob)
            prev_m = new_mid

        out.extend(struct.pack("<HI", idx, len(body)))
        out.extend(body)
    assert p == len(sec_bytes)
    return bytes(out)


def _sync_boot_image_prof(prof_path: Path, remaps_by_prof_key: dict[str, dict], patched_crcs: dict[str, tuple[int, int, int]]) -> bool:
    """
    Update /system/etc/boot-image.prof (pro\\0016\\0) to match patched framework.jar DEX CRCs,
    type_ids_size, method_ids_size, and remapped type/method indices.
    Returns True if updated, False if already up-to-date.
    """
    data = prof_path.read_bytes()
    if data[:8] != b"pro\x00016\x00":
        raise RuntimeError(f"{prof_path}: unsupported profile magic {data[:8]!r}")

    num_sec = struct.unpack_from("<I", data, 8)[0]
    sec_meta: list[tuple[int, int, int, int]] = []
    secs: dict[int, bytes] = {}
    off = 12
    for _ in range(num_sec):
        t, o, sz, inf = struct.unpack_from("<IIII", data, off)
        off += 16
        sec_meta.append((t, o, sz, inf))
        raw = data[o : o + sz]
        secs[t] = zlib.decompress(raw) if inf else raw

    # Parse Section 0 (kDexFiles)
    s0 = secs[0]
    cnt = struct.unpack_from("<H", s0, 0)[0]
    p = 2
    dex_entries: list[tuple[str, int, int, int]] = []
    for _ in range(cnt):
        cs, nt, nm, klen = struct.unpack_from("<IIIH", s0, p)
        p += 14
        key = s0[p : p + klen].decode("utf-8")
        p += klen
        dex_entries.append((key, cs, nt, nm))
    assert p == len(s0)

    # Idempotency check: already matches patched framework.jar?
    already_synced = True
    for key, cs, nt, nm in dex_entries:
        if key in patched_crcs:
            p_cs, p_nt, p_nm = patched_crcs[key]
            if (cs, nt, nm) != (p_cs, p_nt, p_nm):
                already_synced = False
                break
    if already_synced:
        return False

    remaps_by_idx: dict[int, dict] = {}
    new_s0 = bytearray(struct.pack("<H", cnt))
    for i, (key, cs, nt, nm) in enumerate(dex_entries):
        rm = remaps_by_prof_key.get(key)
        if rm is not None:
            if (nt, nm) != (rm["old_nt"], rm["old_nm"]):
                raise RuntimeError(
                    f"{prof_path}: {key} baseline mismatch "
                    f"(prof has types={nt} methods={nm}, orig jar has types={rm['old_nt']} methods={rm['old_nm']})"
                )
            remaps_by_idx[i] = rm
            cs, nt, nm = rm["crc"], rm["new_nt"], rm["new_nm"]
        kb = key.encode("utf-8")
        new_s0.extend(struct.pack("<IIIH", cs, nt, nm, len(kb)))
        new_s0.extend(kb)

    new_secs = dict(secs)
    new_secs[0] = bytes(new_s0)
    if 2 in new_secs:
        new_secs[2] = _remap_class_section(new_secs[2], remaps_by_idx)
    if 4 in new_secs:
        # kClassesNoPreload (if present in future ART profiles) uses identical class-set format
        new_secs[4] = _remap_class_section(new_secs[4], remaps_by_idx)
    if 3 in new_secs:
        new_secs[3] = _remap_methods_section(new_secs[3], dex_entries, remaps_by_idx)

    # Re-encode pro\0016\0 with original section order & compression flags
    header_size = 12 + 16 * len(sec_meta)
    cur_off = header_size
    sec_table = bytearray()
    payload = bytearray()
    for t, _old_o, _old_sz, old_inf in sec_meta:
        uncomp = new_secs[t]
        if old_inf != 0:
            comp = zlib.compress(uncomp)
            sec_table.extend(struct.pack("<IIII", t, cur_off, len(comp), len(uncomp)))
            payload.extend(comp)
            cur_off += len(comp)
        else:
            sec_table.extend(struct.pack("<IIII", t, cur_off, len(uncomp), 0))
            payload.extend(uncomp)
            cur_off += len(uncomp)

    out_bytes = b"pro\x00016\x00" + struct.pack("<I", len(sec_meta)) + bytes(sec_table) + bytes(payload)
    prof_path.write_bytes(out_bytes)
    os.chmod(prof_path, 0o644)

    # Self-verify rewritten profile matches VerifyProfileData invariants
    _verify_boot_image_prof(prof_path, patched_crcs)
    return True


def _verify_boot_image_prof(prof_path: Path, expected_dex_meta: dict[str, tuple[int, int, int]]) -> None:
    data = prof_path.read_bytes()
    assert data[:8] == b"pro\x00016\x00"
    num_sec = struct.unpack_from("<I", data, 8)[0]
    secs: dict[int, bytes] = {}
    off = 12
    for _ in range(num_sec):
        t, o, sz, inf = struct.unpack_from("<IIII", data, off)
        off += 16
        raw = data[o : o + sz]
        secs[t] = zlib.decompress(raw) if inf else raw
    s0 = secs[0]
    cnt = struct.unpack_from("<H", s0, 0)[0]
    p = 2
    dex_entries = []
    for _ in range(cnt):
        cs, nt, nm, klen = struct.unpack_from("<IIIH", s0, p)
        p += 14
        key = s0[p : p + klen].decode("utf-8")
        p += klen
        dex_entries.append((key, cs, nt, nm))
        if key in expected_dex_meta:
            assert (cs, nt, nm) == expected_dex_meta[key], (
                f"boot-image.prof verify mismatch for {key}: {(cs, nt, nm)} != {expected_dex_meta[key]}"
            )
    assert p == len(s0)
    extra_cnt = struct.unpack_from("<H", secs[1], 0)[0] if 1 in secs else 0
    if 2 in secs:
        s2 = secs[2]
        p = 0
        while p < len(s2):
            idx, ncls = struct.unpack_from("<HH", s2, p)
            p += 4
            nt = dex_entries[idx][2]
            cur = 0
            for _ in range(ncls):
                cur += struct.unpack_from("<H", s2, p)[0]
                p += 2
                assert cur < nt + extra_cnt
        assert p == len(s2)
    if 3 in secs:
        s3 = secs[3]
        p = 0
        while p < len(s3):
            idx, dsz = struct.unpack_from("<HI", s3, p)
            p += 6
            end = p + dsz
            mask = struct.unpack_from("<H", s3, p)[0]
            p += 2
            nt, nm = dex_entries[idx][2], dex_entries[idx][3]
            pop = bin(mask & ~1).count("1")
            p += (pop * nm + 7) // 8
            if mask & 1:
                cur_m = 0
                while p < end:
                    mdelta, ic_cnt = struct.unpack_from("<HH", s3, p)
                    p += 4
                    cur_m += mdelta
                    assert cur_m < nm
                    for _ in range(ic_cnt):
                        enc = s3[p + 2]
                        p += 3
                        if enc in (6, 7):
                            continue
                        assert 1 <= enc <= 5
                        for _ in range(enc):
                            tid = struct.unpack_from("<H", s3, p)[0]
                            p += 2
                            assert tid < nt + extra_cnt
            assert p == end
        assert p == len(s3)


def _sync_boot_image_bprof(bprof_path: Path, remaps_by_bprof_key: dict[str, dict]) -> bool:
    """Remap (dex_idx, method_idx) pairs in /system/etc/boot-image.bprof (ProfileBootInfo)."""
    data = bprof_path.read_bytes()
    p = 0
    dex_locs: list[str] = []
    while p < len(data):
        l = data[p]
        p += 1
        if l == 0:
            break
        dex_locs.append(data[p : p + l].decode("utf-8"))
        p += l
    header = data[:p]
    rem = len(data) - p
    assert rem % 8 == 0, f"{bprof_path}: trailing bytes ({rem})"

    any_method_remap = any(
        remaps_by_bprof_key[k]["method_map"] is not None
        for k in dex_locs
        if k in remaps_by_bprof_key
    )
    if not any_method_remap:
        return False

    out = bytearray(header)
    for off in range(p, len(data), 8):
        di, mi = struct.unpack_from("<II", data, off)
        loc = dex_locs[di]
        rm = remaps_by_bprof_key.get(loc)
        if rm is not None and rm["method_map"] is not None:
            new_mi = rm["method_map"].get(mi)
            if new_mi is None:
                continue
            mi = new_mi
        out.extend(struct.pack("<II", di, mi))

    bprof_path.write_bytes(bytes(out))
    os.chmod(bprof_path, 0o644)
    return True


def strip_stale_boot_images(sys_dir: Path) -> int:
    """
    Remove all prebuilt /system/framework/{,arm64/,arm/}boot* boot-image artifacts
    invalidated by modifying framework.jar.

    On Android 17 HyperOS 4:
    - /system/framework/{arm64,arm}/boot.{art,oat,vdex} is a monolithic 29-component
      primary boot image containing boot-framework.{art,oat,vdex} as component #6.
    - /system/framework/{arm64,arm}/boot-framework-adservices.{art,oat,vdex} is a
      36-component mainline extension bound to boot.art via bootclasspath-checksums.
    - /system/framework/boot*.vdex{,.fsv_meta} are shared vdex backing files.
    Removing all of them forces odrefresh to cleanly regenerate the complete primary
    + mainline boot image on /data matching the patched framework.jar.
    """
    fw_dir = sys_dir / "framework"
    removed = 0
    for pattern_dir, glob_pat in (
        (fw_dir, "boot*.vdex*"),
        (fw_dir / "arm64", "boot*"),
        (fw_dir / "arm", "boot*"),
    ):
        if not pattern_dir.is_dir():
            continue
        for p in sorted(pattern_dir.glob(glob_pat)):
            if p.is_file() or p.is_symlink():
                p.unlink()
                removed += 1
    fsv = fw_dir / "framework.jar.fsv_meta"
    if fsv.exists() or fsv.is_symlink():
        fsv.unlink()
        removed += 1
    return removed


def sync_framework_boot_artifacts(orig_jar: Path, patched_jar: Path, sys_dir: Path) -> None:
    """
    Strip stale prebuilt boot-image artifacts under sys_dir/framework/ and remap
    sys_dir/etc/boot-image.{prof,bprof} from orig_jar -> patched_jar.
    """
    removed = strip_stale_boot_images(sys_dir)

    with zipfile.ZipFile(orig_jar, "r") as z_orig, zipfile.ZipFile(patched_jar, "r") as z_new:
        orig_dex_info = {
            e.filename: (e.CRC, z_orig.read(e.filename))
            for e in z_orig.infolist()
            if re.fullmatch(r"classes\d*\.dex", e.filename)
        }
        new_dex_info = {
            e.filename: (e.CRC, z_new.read(e.filename))
            for e in z_new.infolist()
            if re.fullmatch(r"classes\d*\.dex", e.filename)
        }

    remaps_prof: dict[str, dict] = {}
    remaps_bprof: dict[str, dict] = {}
    patched_meta: dict[str, tuple[int, int, int]] = {}

    for dn, (new_crc, new_bytes) in new_dex_info.items():
        if dn not in orig_dex_info:
            continue
        orig_crc, orig_bytes = orig_dex_info[dn]
        if orig_crc != new_crc:
            rm = _build_dex_remap(orig_bytes, new_bytes, new_crc)
            pkey = _dex_profile_key(dn)
            bkey = _dex_bprof_key(dn)
            remaps_prof[pkey] = rm
            remaps_bprof[bkey] = rm
            patched_meta[pkey] = (new_crc, rm["new_nt"], rm["new_nm"])
        else:
            dinfo = DexInfo(new_bytes)
            patched_meta[_dex_profile_key(dn)] = (new_crc, dinfo.type_ids_size, dinfo.method_ids_size)

    etc_dir = sys_dir / "etc"
    prof_path = etc_dir / "boot-image.prof"
    bprof_path = etc_dir / "boot-image.bprof"
    prof_updated = False
    bprof_updated = False

    if remaps_prof and prof_path.is_file():
        prof_updated = _sync_boot_image_prof(prof_path, remaps_prof, patched_meta)
        prof_fsv = Path(str(prof_path) + ".fsv_meta")
        if prof_fsv.exists() or prof_fsv.is_symlink():
            prof_fsv.unlink()

    # boot-image.bprof does not carry DEX checksums, so gate remapping on
    # prof_updated (or absence of boot-image.prof) to guarantee idempotency.
    if remaps_bprof and bprof_path.is_file() and (prof_updated or not prof_path.is_file()):
        bprof_updated = _sync_boot_image_bprof(bprof_path, remaps_bprof)
        bprof_fsv = Path(str(bprof_path) + ".fsv_meta")
        if bprof_fsv.exists() or bprof_fsv.is_symlink():
            bprof_fsv.unlink()

    print(
        f"Synced framework boot artifacts in {sys_dir}: "
        f"stripped {removed} stale boot* file(s), "
        f"boot-image.prof={'updated' if prof_updated else 'ok'}, "
        f"boot-image.bprof={'updated' if bprof_updated else 'ok'} "
        f"(modified dexes: {sorted(remaps_prof.keys())})."
    )


# ---------------------------------------------------------------------------
# MeizuPifHooks compilation & framework.jar patching
# ---------------------------------------------------------------------------

def compile_pif_dex(java_src: Path, work_dir: Path) -> Path:
    cls_dir = work_dir / "classes"
    dex_dir = work_dir / "dex"
    cls_dir.mkdir(parents=True, exist_ok=True)
    dex_dir.mkdir(parents=True, exist_ok=True)
    subprocess.check_call([
        "javac", "--release", "17", "-cp", ANDROID_JAR, "-d", str(cls_dir), str(java_src)
    ])
    class_files = sorted(str(p) for p in cls_dir.rglob("*.class"))
    assert class_files, f"No .class files produced from {java_src}"
    subprocess.check_call([
        D8_BIN, "--min-api", "33", "--lib", ANDROID_JAR, "--output", str(dex_dir), *class_files
    ])
    dex_path = dex_dir / "classes.dex"
    assert dex_path.is_file(), "d8 failed to produce classes.dex for MeizuPifHooks"
    return dex_path


def find_class_dex(jar_path: Path, class_desc: str) -> str:
    with zipfile.ZipFile(jar_path, "r") as zf:
        dex_names = sorted(
            (n for n in zf.namelist() if re.fullmatch(r"classes\d*\.dex", n)),
            key=lambda n: 1 if n == "classes.dex" else int(n[7:-4]),
        )
        with tempfile.TemporaryDirectory(prefix="pif_scan_") as td:
            for dn in dex_names:
                raw = zf.read(dn)
                if class_desc.encode("ascii") not in raw:
                    continue
                dp = Path(td) / dn
                dp.write_bytes(raw)
                cls_list = subprocess.check_output(["baksmali", "list", "classes", str(dp)], text=True)
                if class_desc in cls_list.splitlines():
                    return dn
    raise RuntimeError(f"Class {class_desc} not found in {jar_path}")


def patch_instrumentation_smali(smali_path: Path) -> None:
    txt = smali_path.read_text(encoding="utf-8")
    if "Lcom/meizu/pif/MeizuPifHooks;->onNewApplication" in txt:
        return
    pattern = re.compile(
        r"(invoke-virtual \{v0, (p[13])\}, Landroid/app/Application;->attach\(Landroid/content/Context;\)V\n)"
    )
    new_txt, count = pattern.subn(
        r"\1\n    invoke-static {\2}, Lcom/meizu/pif/MeizuPifHooks;->onNewApplication(Landroid/content/Context;)V\n",
        txt,
    )
    assert count == 2, f"Expected 2 Instrumentation.newApplication attach() sites in {smali_path}, found {count}"
    smali_path.write_text(new_txt, encoding="utf-8")


def patch_keystore_spi_smali(smali_path: Path) -> None:
    txt = smali_path.read_text(encoding="utf-8")
    if "Lcom/meizu/pif/MeizuPifHooks;->onEngineGetCertificateChain" in txt:
        return
    pattern = re.compile(
        r"(\.method public [^\n]*engineGetCertificateChain\(Ljava/lang/String;\)\[Ljava/security/cert/Certificate;\n"
        r"(?:    \.(?:registers|locals|param)[^\n]*\n|\n)*)"
    )
    new_txt, count = pattern.subn(
        r"\1    invoke-static {}, Lcom/meizu/pif/MeizuPifHooks;->onEngineGetCertificateChain()V\n\n",
        txt,
        count=1,
    )
    assert count == 1, f"Failed to locate AndroidKeyStoreSpi.engineGetCertificateChain() in {smali_path}"
    smali_path.write_text(new_txt, encoding="utf-8")


def patch_framework_jar(jar_path: Path, sync_boot_artifacts: bool = True) -> None:
    if jar_path.is_symlink() or not jar_path.is_file() or jar_path.stat().st_nlink != 1:
        raise SystemExit(f"{jar_path}: expected a private staged copy")

    instr_dex = find_class_dex(jar_path, "Landroid/app/Instrumentation;")
    ks_dex = find_class_dex(jar_path, "Landroid/security/keystore2/AndroidKeyStoreSpi;")

    with tempfile.TemporaryDirectory(prefix="pif_framework_") as td:
        td_path = Path(td)
        orig_snapshot = td_path / "framework_before_pif.jar"
        if sync_boot_artifacts:
            shutil.copy2(jar_path, orig_snapshot)

        pif_dex = compile_pif_dex(HERE / "MeizuPifHooks.java", td_path / "pif_build")

        with zipfile.ZipFile(jar_path, "r") as zin:
            entries = zin.infolist()
            dex_nums = [
                1 if e.filename == "classes.dex" else int(e.filename[7:-4])
                for e in entries
                if re.fullmatch(r"classes\d*\.dex", e.filename)
            ]
            next_dex_name = f"classes{max(dex_nums) + 1}.dex"
            orig_data = {e.filename: zin.read(e.filename) for e in entries}

        # Check idempotency
        for dn in orig_data:
            if re.fullmatch(r"classes\d*\.dex", dn) and b"Lcom/meizu/pif/MeizuPifHooks;" in orig_data[dn]:
                print(f"{jar_path}: MeizuPifHooks already injected ({dn})")
                if sync_boot_artifacts and jar_path.parent.name == "framework":
                    strip_stale_boot_images(jar_path.parent.parent)
                return

        patched_dex: dict[str, bytes] = {}
        target_dex_set = sorted({instr_dex, ks_dex})
        for dn in target_dex_set:
            in_dex = td_path / dn
            in_dex.write_bytes(orig_data[dn])
            api = max(dex_api_level(str(in_dex)), 35)
            smali_dir = td_path / f"smali_{dn}"
            subprocess.check_call(["baksmali", "d", "-o", str(smali_dir), str(in_dex)])
            if dn == instr_dex:
                patch_instrumentation_smali(smali_dir / "android/app/Instrumentation.smali")
            if dn == ks_dex:
                patch_keystore_spi_smali(smali_dir / "android/security/keystore2/AndroidKeyStoreSpi.smali")
            out_dex = td_path / f"out_{dn}"
            subprocess.check_call(["smali", "a", "-a", str(api), "-o", str(out_dex), str(smali_dir)])
            # Preserve exact Android 17 hiddenapi_class_data_item (0xf000) flags
            patched_dex[dn] = restore_hiddenapi_flags(orig_data[dn], out_dex.read_bytes(), label=dn)

        raw_jar = td_path / "framework_raw.jar"
        aligned_jar = td_path / "framework_aligned.jar"
        with zipfile.ZipFile(raw_jar, "w") as zout:
            for e in entries:
                data = patched_dex.get(e.filename, orig_data[e.filename])
                zi = zipfile.ZipInfo(e.filename, date_time=e.date_time)
                zi.compress_type = (
                    zipfile.ZIP_STORED
                    if re.fullmatch(r"classes\d*\.dex", e.filename)
                    else e.compress_type
                )
                zi.external_attr = e.external_attr
                zout.writestr(zi, data)
            zi_new = zipfile.ZipInfo(next_dex_name, date_time=(2009, 1, 1, 0, 0, 0))
            zi_new.compress_type = zipfile.ZIP_STORED
            zout.writestr(zi_new, pif_dex.read_bytes())

        subprocess.check_call([ZIPALIGN_BIN, "-f", "-p", "4", str(raw_jar), str(aligned_jar)])
        shutil.copy2(aligned_jar, jar_path)
        os.chmod(jar_path, 0o644)

        if sync_boot_artifacts and jar_path.parent.name == "framework":
            sync_framework_boot_artifacts(orig_snapshot, jar_path, jar_path.parent.parent)

    fsv = Path(str(jar_path) + ".fsv_meta")
    if fsv.exists():
        fsv.unlink()
    print(
        f"Patched {jar_path}: injected MeizuPifHooks ({next_dex_name}), "
        f"hooked Instrumentation ({instr_dex}) & AndroidKeyStoreSpi ({ks_dex}), "
        f"preserved exact Android 17 hiddenapi flags (0 diffs)."
    )


def main(argv: list[str]) -> None:
    parser = argparse.ArgumentParser(description="Patch framework.jar with MeizuPifHooks and sync ART boot artifacts.")
    parser.add_argument(
        "--sync-boot-artifacts",
        nargs=3,
        metavar=("ORIG_FRAMEWORK_JAR", "PATCHED_FRAMEWORK_JAR", "STAGED_SYSTEM"),
        help="Strip stale boot* artifacts and remap boot-image.{prof,bprof} from ORIG -> PATCHED.",
    )
    parser.add_argument(
        "--no-sync-boot-artifacts",
        action="store_true",
        help="Skip automatic boot-artifact sync inside patch_framework_jar (caller invokes --sync-boot-artifacts).",
    )
    parser.add_argument(
        "framework_jar",
        nargs="?",
        help="Path to staged STAGED_SYSTEM/framework/framework.jar",
    )
    args = parser.parse_args(argv)

    if args.sync_boot_artifacts:
        orig_jar, patched_jar, sys_dir = (Path(p) for p in args.sync_boot_artifacts)
        sync_framework_boot_artifacts(orig_jar, patched_jar, sys_dir)
        return

    if not args.framework_jar:
        parser.error("Expected STAGED_SYSTEM/framework/framework.jar or --sync-boot-artifacts")
    patch_framework_jar(Path(args.framework_jar), sync_boot_artifacts=not args.no_sync_boot_artifacts)


if __name__ == "__main__":
    main(sys.argv[1:])
