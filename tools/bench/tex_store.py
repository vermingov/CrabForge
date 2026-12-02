#!/usr/bin/env python3
"""A TTPF store shaped like a game's streamed textures, for the texture benchmark
(tools/bench/tex.goose): BC7 colour maps, BC5 normals, BC1/BC3 older textures,
BC4 masks, a few RGBA8 and BC6H, 256-4096 pixels on a side, full mip chains,
cut into zlib chunks of 64 KiB of the virtual space as the game's are.

    tex_store.py <out.ttpf> [count] [seed]

The texels are random blocks (BC7 spread over the modes an encoder picks), so
they decode at the speed real ones do, but look like noise. No BCPack chunks:
there is no encoder for them here."""

import os
import random
import struct
import sys
import zlib

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "cli"))
from fixture import FORMATS, layout_total  # noqa: E402

FORMATS = {**FORMATS, 99: (4, 16)}

CHUNK = 0x10000
# dxgi, share: BC7 (sRGB and not), BC5, BC1, BC3, BC4, RGBA8, BC6H.
KINDS = [(98, 22), (99, 18), (83, 20), (71, 12), (77, 12), (80, 8), (28, 5), (95, 3)]
SIDES = [(256, 12), (512, 33), (1024, 32), (2048, 19), (4096, 4)]


def pick(rng, table):
    r = rng.uniform(0, sum(w for _, w in table))
    for v, w in table:
        r -= w
        if r <= 0:
            return v
    return table[-1][0]


def pool(rng, dxgi, size=1 << 20):
    """Random blocks of the format, every fourth a copy of the one before (zlib finds some)."""
    bpe = FORMATS[dxgi][1]
    data = bytearray(rng.randbytes(size))
    modes = [6] * 6 + [1] * 4 + [5] * 3 + [3] * 2 + [4, 2, 0, 7]
    types = [0, 1, 2, 3, 6, 7, 10, 11, 14, 15, 18, 22, 26, 30]
    for b in range(size // bpe):
        at = b * bpe
        if b % 4 == 3:
            data[at:at + bpe] = data[at - bpe:at]
        elif dxgi in (98, 99):
            m = rng.choice(modes)
            data[at] = ((data[at] << (m + 1)) | (1 << m)) & 0xff
        elif dxgi == 95:
            t = rng.choice(types)
            data[at] = (data[at] & (0xfc if t < 2 else 0xe0)) | t
    return bytes(data)


def store(rng, count):
    pools = {dxgi: pool(rng, dxgi) for dxgi, _ in KINDS}
    textures = []
    chunks = []
    virt = 0x1000
    for _ in range(count):
        dxgi = pick(rng, KINDS)
        bd, bpe = FORMATS[dxgi]
        side = pick(rng, SIDES)
        w, h = side, side
        if rng.random() < 0.2:
            h = max(side // 2, 4)
        mips = max(w, h).bit_length() - 2 if bd == 4 else max(w, h).bit_length()
        tile = rng.choice([1, 1, 2, 3, 0])
        sw = "D64K" if tile == 0 else "S4K"
        total = layout_total(sw, -(-w // bd), -(-h // bd), mips, bpe)
        textures.append((rng.getrandbits(64), (w - 1) | (h - 1) << 14 | (mips - 1) << 28,
                         dxgi << 3 | tile << 24, (virt - 0x1000) // 0x1000))
        src = pools[dxgi]
        at = 0
        while at < total:
            n = min(CHUNK, total - at)
            off = rng.randrange(0, len(src) - n) // bpe * bpe
            chunks.append((virt + at, zlib.compress(src[off:off + n], 6)))
            at += n
        virt += (total + 0xfff) & ~0xfff
    chunks.append((virt, bytes(256)))
    return textures, chunks, virt


def write(path, textures, chunks, virt):
    n = len(chunks) + 1
    eoff = (0x10 + 8 * n + 0xff) & ~0xff
    etpf = b"ETPF" + struct.pack("<III", 0, len(textures), 0)
    etpf += b"".join(struct.pack("<IIQ", d0, d1, loc) for _, d0, d1, loc in textures)
    etpf += b"".join(struct.pack("<Q", hsh) for hsh, _, _, _ in textures)
    file_off = (eoff + len(etpf) + 0xff) & ~0xff
    table = bytearray()
    places = []
    for i, (v, payload) in enumerate(chunks):
        rel = v - 0x1000
        flags = 0x01 if i + 1 < len(chunks) else 0
        table += struct.pack("<II", (file_off >> 8) | ((flags | (rel % 0x4000 // 0x1000) << 6) << 24), rel // 0x4000)
        places.append(file_off)
        file_off = (file_off + len(payload) + 0xff) & ~0xff
    table += struct.pack("<II", 0, 0)
    with open(path, "wb") as f:
        f.write(b"RDS5" + struct.pack("<II", n, virt + 0x1000) + bytes(12) + table)
        f.write(bytes(eoff - f.tell()) + etpf)
        for off, (_, payload) in zip(places, chunks):
            f.write(bytes(off - f.tell()) + payload)


def main():
    out = sys.argv[1]
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 200
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    textures, chunks, virt = store(random.Random(seed), count)
    write(out, textures, chunks, virt)
    print("%s: %d textures, %d chunks, %.0f MB virtual" % (out, len(textures), len(chunks), virt / 1e6))


if __name__ == "__main__":
    main()
