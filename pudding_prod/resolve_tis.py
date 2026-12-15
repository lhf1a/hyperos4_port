#!/usr/bin/env python3
"""Specialize the one AOSP CPU accounting CO-RE field for the two verified m2392 kernels only."""
import sys, hashlib, struct
from pathlib import Path


def check(ok, why):
    if not ok:
        raise SystemExit(why)


def resolve(src, boot):
    before = src.read_bytes()
    check(
        hashlib.sha256(before).hexdigest()
        == "eb0ab840dfab5b7ca1ade55a406a3b9c6ee04b090c546885003e0db01559499c",
        "unexpected timeInState.bpf; refusing",
    )
    check(
        hashlib.sha256(boot.read_bytes()).hexdigest()
        in {
            "1ee6307570c42a0d09ee9c6d055ddc9ff7e7c4899c68fd7aa4c26fd9b06cd731",
            "0c549c78c5fc550a8280dff4e1c355df4d78bde0262f77f3ccef6a31a1ba1b4a",
        },
        "kernel not validated; regenerate from matching DWARF instead",
    )
    # Verified by pahole and Kbuild static assertions on the two exact Images
    # above. Never infer this value from a kernel version string.
    pid_offset = 1432
    out = bytearray(before)
    u = lambda pos, fmt: struct.unpack_from("<" + fmt, out, pos)
    (shoff,) = u(40, "Q")
    ents, n, names = u(58, "HHH")
    sect = [u(shoff + i * ents, "IIQQQQIIQQ") for i in range(n)]
    cstr = lambda pos: before[pos : before.index(0, pos)].decode()
    sections = {cstr(sect[names][4] + item[0]): item[4] for item in sect}
    bt = sections[".BTF"]
    ext = sections[".BTF.ext"]
    strbase = bt + u(bt + 4, "I")[0] + u(bt + 16, "I")[0]
    (hdr,) = u(ext + 4, "I")
    start, length = u(ext + 24, "II")
    check(hdr == 32 and length == 28, "not exactly one CO-RE record")
    sz, sec, n, ins, typ, acc, kind = u(ext + hdr + start, "7I")
    name = cstr(strbase + sec)
    check(
        (sz, name, n, ins, typ, cstr(strbase + acc), kind)
        == (16, "raw_tp/sched_process_free", 1, 0, 109, "0:0", 0),
        "unexpected CO-RE record",
    )
    pos = sections[name] + ins
    check(u(pos, "BBhi") == (0xB7, 2, 0, 0), "unexpected relocation instruction")
    # Resolve task_struct.pid as libbpf would. Do not change BTF types, func_info, line_info or tracepoint/map layout.
    struct.pack_into("<i", out, pos + 4, pid_offset)
    struct.pack_into("<I", out, ext + 28, 0)
    print("task_struct.pid byte offset:", pid_offset, "CO-RE records: 1 -> 0")
    check(
        hashlib.sha256(out).hexdigest()
        == "e8e388d58cbb772fc3ea812ce9e76ac68b8311ee1f74fc6898545e87db272f1e",
        "output differs from device-verified BPF",
    )
    print(
        "changed bytes:",
        sum(a != b for a, b in zip(before, out)),
        "sha256:",
        hashlib.sha256(out).hexdigest(),
    )
    return out


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("resolve_tis.py ORIGINAL.bpf boot.img NEW.bpf")
    src, boot, dst = map(Path, sys.argv[1:])
    data = resolve(src, boot)
    with dst.open("xb") as f:
        f.write(data)
    dst.chmod(src.stat().st_mode & 0o777)
