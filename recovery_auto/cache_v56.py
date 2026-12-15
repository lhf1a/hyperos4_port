"""Recover the frozen Auto module and two test headers on a healthy build disk.
Usage: python3 recovery_auto/cache_v56.py OLD_AUTO.zip OLD_HYPEROS.zip OLD_PIXEL.zip
Only the pre-validated V5/V6 image and 1 MiB fixture headers are retained.
"""
import hashlib
from pathlib import Path
import struct
import subprocess
import sys
import zipfile

BLOCK = 32 << 20
MIB = 1 << 20


def check(data, expected):
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError('frozen input SHA-256 mismatch')
    return data


def vendor(path):
    with path.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != '5de49b225ff6e88795620592d18f1b77d1b90a02db72d945939b194793d2e115':
            raise ValueError('expected original 20261214 V5/V6 Auto ZIP')
        with zipfile.ZipFile(source) as z:
            def frame(n):
                raw = subprocess.check_output(['zstd', '-qdc'], input=z.read(f'super/super.zst.{n:03d}'))
                if len(raw) != BLOCK:
                    raise ValueError('unexpected super chunk size')
                return raw

            hdr = frame(0)[12288:12288+65536]
            size = struct.unpack_from('<I', hdr, 8)[0]
            po, pn, ps, eo, en, es = struct.unpack_from('<6I', hdr, 80)
            for i in range(pn):
                name, _, ix, count, _ = struct.unpack_from('<36s4I', hdr, size+po+i*ps)
                if name.rstrip(b'\0') != b'vendor_dlkm_a':
                    continue
                sectors, kind, lba, dev = struct.unpack_from('<QIQI', hdr, size+eo+ix*es)
                if count != 1 or ix >= en or kind != 0 or dev != 0:
                    raise ValueError('unexpected V5/V6 LP layout')
                start = lba*512
                end = start+sectors*512
                blob = b''.join(frame(j) for j in range(start//BLOCK, (end-1)//BLOCK+1))
                return check(blob[start % BLOCK:][:end-start], 'e46a152849c9ac515bcc67290717fb6489594cd810f193fcd1f6e1f39b461f7c')
    raise ValueError('missing vendor_dlkm_a')


def header(path, expected):
    with zipfile.ZipFile(path) as z, z.open('super/super.zst.00') as chunk:
        # Use a bounded prefix; zstd reports incomplete input and its result
        # is used ONLY if the resulting LP header matches the pinned digest.
        part = subprocess.run(['zstd', '-qdc'], input=chunk.read(2*MIB),
                              capture_output=True)
        return check(part.stdout[:MIB], expected)


if __name__ == '__main__':
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    auto, hyperos, pixelos = map(Path, sys.argv[1:])
    dst = Path(__file__).resolve().parents[2]/'build_k618_auto_v56'
    if dst.exists():
        raise SystemExit('Refusing to replace an existing cache')
    images = {
        'vendor_dlkm.img': vendor(auto),
        'hyperos.header': header(hyperos, '531b619889f0b645dcba94792d438f77a65ec469812460f7092d1b87b669b938'),
        'pixelos.header': header(pixelos, '99ba39b47b1481777e005298039ba3d3ad5edc049f24d15ee746eea7e40a72f2'),
    }
    dst.mkdir()
    for name, data in images.items():
        with (dst/name).open('xb') as out:
            out.write(data)
        check((dst/name).read_bytes(), hashlib.sha256(data).hexdigest())
        print(name, len(data), hashlib.sha256(data).hexdigest())
