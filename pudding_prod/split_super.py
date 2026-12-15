"""Read the verified 20261215 production super stream (one linear extent per A partition)."""

from pathlib import Path
from struct import unpack_from as unpack
from hashlib import sha256
import sys

if not __debug__:
    sys.exit("This reader requires validation checks enabled")
d = Path(sys.argv[1])
f = sys.stdin.buffer
head = f.read(2**20)
hdr = head[12288:12544]
assert unpack("<I", hdr)[0] == 0x414C5030
assert sha256(hdr[:12] + bytes(32) + hdr[44:]).digest() == hdr[12:44]
table = head[12544 : 12544 + unpack("<I", hdr, 44)[0]]
assert sha256(table).digest() == hdr[48:80]
po, pn, ps, eo, en, es = unpack("<6I", hdr, 80)
parts = []
for i in range(pn):
    nm, attrs, first, n, g = unpack("<36sIIII", table, po + i * ps)
    name = nm.rstrip(bytes(1)).decode()
    if name.endswith("_b"):
        assert not n
        continue
    assert n == 1 and name.endswith("_a") and attrs & 1 and first < en
    sectors, ty, lba, dev = unpack("<QIQI", table, eo + first * es)
    assert ty == dev == 0
    parts.append((lba * 512, sectors * 512, name[:-2]))
assert len(parts) == 7 and set(p[2] for p in parts) == set(
    "vendor odm system system_ext product system_dlkm vendor_dlkm".split()
)
pos = len(head)
for start, size, name in sorted(parts):
    assert start >= pos
    f.read(start - pos)
    h = sha256()
    with (d / (name + ".img")).open("xb") as out:
        rest = size
        while rest:
            buf = f.read(min(4194304, rest))
            assert buf
            out.write(buf)
            h.update(buf)
            rest -= len(buf)
    pos = start + size
    print(h.hexdigest(), name + ".img", size, flush=True)
assert pos + len(f.read()) == 8589934592
