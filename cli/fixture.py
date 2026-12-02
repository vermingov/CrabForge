#!/usr/bin/env python3
"""Synthetic game folders for the CLI checks, the C# parity check and the
benchmark. Never game files: every archive, store and resource is built here.

  python3 -I cli/fixture.py small  GAME TTPF_FIXTURE   the folder cli/test_cli.sh checks
  python3 -I cli/fixture.py random GAME SEED [SCALE]   a randomized folder (cli/parity.sh)
  python3 -I cli/fixture.py bench  GAME GIGABYTES      large archives (cli/bench.sh)
  python3 -I cli/fixture.py world  GAME [SEED]         a 6 km map world (tools/bench/world.sh)

Archives are RPF9 headers followed by an unreadable table of contents and
the files the carver finds by scanning: zlib streams (resources split into
64 KiB chunks, XML, text, binaries, shader caches) and raw AWC / Bink 2
blobs. Resource layouts follow the fixtures of tests/*_test.goose.
"""

import ctypes
import ctypes.util
import math
import os
import random
import struct
import sys
import zlib

CHUNK = 65536
SYS = 0x50000000
GFX = 0x60000000


def joaat(text):
    h = 0
    for c in text.lower().encode():
        h = (h + c) & 0xffffffff
        h = (h + (h << 10)) & 0xffffffff
        h ^= h >> 6
    h = (h + (h << 3)) & 0xffffffff
    h ^= h >> 11
    return (h + (h << 15)) & 0xffffffff


def align16(n):
    return (n + 15) & ~15


def u16(b, o, v):
    struct.pack_into("<H", b, o, v)


def u32(b, o, v):
    struct.pack_into("<I", b, o, v & 0xffffffff)


def u64(b, o, v):
    struct.pack_into("<Q", b, o, v)


def f32(b, o, v):
    struct.pack_into("<f", b, o, v)


def sp(o):
    return SYS | o


def gp(o):
    return GFX | o


# --- the fixed folder of cli/test_cli.sh -------------------------------------

def archive(streams, header=None):
    f = bytearray(0x140)
    f[0:4] = b"9FPR"
    struct.pack_into("<I", f, 4, 0x100)
    if header:
        header(f)
    for at, data in streams:
        f += bytes(at - len(f))
        f[at:at + len(data)] = data
    return bytes(f + bytes(16))


def resource(fill, size=0x400):
    sys_page = bytearray(size)
    sys_page[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x2b)
    fill(sys_page)
    return zlib.compress(bytes(sys_page))


def named(name):
    def fill(p):
        p[0x100:0x100 + len(name)] = name
    return fill


def placement(p):
    struct.pack_into("<Q12xH", p, 0x38, 0x50000100, 1)
    struct.pack_into("<IIQ", p, 0x100, 0xce501483, 2 * 0x90, 0x50000200)
    for i in range(2):
        b = 0x200 + i * 0x90
        struct.pack_into("<fffI", p, b + 0x38, 10.0 + 20 * i, 20.0 + 20 * i, 30.0, joaat("xa_tower_big_01"))
        struct.pack_into("<f", p, b + 0x1c, 1.0)
        struct.pack_into("<ffI", p, b + 0x54, 1.0, 1.0, 0xffffffff)


def drawable_pages(name, tex=None, positions=None, uvs=None, color=0xff0000ff, params=(0.5, -2.25, 1.0 / 3.0),
                   shader=0x12345678, tex_name=b"test_tex", children=()):
    """synthetic_drawable of tests/model_test.goose: one textured quad (an
    embedded texture, 16x16 RGBA8 "test_tex" unless `tex` = (dxgi, w, h,
    swizzled, data) says otherwise) as a system page and a graphics page.
    `children` (hashes) turns the page into a drawable dictionary whose
    children all share the quad."""
    s = bytearray(0x1000 if children else 0xc00)
    s[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x2b)
    s[0xb00:0xb00 + len(name)] = name
    dxgi, tw, th, swizzled, texels = tex or (28, 16, 16, 0, struct.pack("<I", 0xff0000ff) * 256)
    g = bytearray(0x200 + len(texels))
    u32(g, 0, 0x3063)
    u32(g, 4, ((0xc0 // 2) << 8) | 0x26)
    u32(g, 8, ((0x90 // 2) << 8) | 0x21)
    u32(g, 12, ((0xa0 // 2) << 8) | 0x42)
    for i, v in enumerate(positions or [0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0]):
        f32(g, 0x60 + 4 * i, v)
    up = 0x80000000 | 511 | (511 << 10)
    for o, v in [(0x90, up), (0x94, up), (0x98, up), (0x9c, 0)]:
        u32(g, o, v)
    for i, v in enumerate(uvs or [0, 0, 1, 0, 1, 1, 0, 1]):
        f32(g, 0xa0 + 4 * i, v)
    for i in range(4):
        u32(g, 0xc0 + 4 * i, color)
    u16(g, 0x100, 1); u16(g, 0x104, 3); u16(g, 0x108, 4); u16(g, 0x110, 0)
    tri = lambda a, b, c: a | b << 7 | c << 14
    u32(g, 0x11c, tri(0, 1, 2)); u32(g, 0x120, tri(0, 3, 2)); u32(g, 0x124, tri(1, 1, 2))
    for i in range(4):
        u16(g, 0x128 + 2 * i, i)
    g[0x200:] = texels
    u32(s, 0x108, 0xd0 // 4); u16(s, 0x10c, 4); u16(s, 0x10e, 8); u64(s, 0x118, gp(0))
    u32(s, 0x148, 0x30 // 4); u16(s, 0x14c, 4); u16(s, 0x14e, 9); u64(s, 0x158, gp(0x100))
    u64(s, 0x200, sp(0x100)); u64(s, 0x238, sp(0x280)); u64(s, 0x280, sp(0x140))
    s[0x304:0x308] = b"atem"
    u32(s, 0x300, shader); u64(s, 0x310, sp(0x800)); u64(s, 0x320, sp(0x480)); u64(s, 0x400, sp(0x300))
    s[0x481] = 2
    u32(s, 0x488, 0xc8e8c282); u32(s, 0x48c, 0); u32(s, 0x490, 0xdeadbeef); u32(s, 0x494, 4)
    u64(s, 0x800, sp(0x680))
    f32(s, 0x808, params[0]); f32(s, 0x80c, params[1]); f32(s, 0x810, params[2])
    u64(s, 0x508, sp(0x600)); u64(s, 0x510, sp(0x400)); u16(s, 0x518, 1)
    u64(s, 0x630, sp(0x640)); u16(s, 0x638, 1); u64(s, 0x640, sp(0x680)); u64(s, 0x698, gp(0x200))
    u64(s, 0x6b0, sp(0x700) if tex_name else 0); u16(s, 0x6b8, tw); u16(s, 0x6ba, th)
    s[0x6bf] = dxgi
    s[0x6c0] = swizzled
    s[0x6c2] = 1
    s[0x700:0x700 + len(tex_name)] = tex_name
    u64(s, 0x910, sp(0x500)); u64(s, 0x950, sp(0xa00)); u64(s, 0xa00, sp(0xa40)); u16(s, 0xa08, 1)
    u64(s, 0xa40, sp(0xa80)); u64(s, 0xa88, sp(0xac0)); u16(s, 0xa90, 1); u64(s, 0xac0, sp(0x1f8))
    if children:
        # Every child is a drawable struct naming the same shader group and LODs.
        n = len(children)
        u64(s, 0x20, sp(0xe00)); u16(s, 0x28, n); u16(s, 0x2a, n)
        u64(s, 0x30, sp(0xe80)); u16(s, 0x38, n); u16(s, 0x3a, n)
        for k, h in enumerate(children):
            d = 0x900 if k == 0 else 0xc00 + 0x80 * (k - 1)
            if k:
                u64(s, d + 0x10, sp(0x500)); u64(s, d + 0x50, sp(0xa00))
            u32(s, 0xe00 + 4 * k, h)
            u64(s, 0xe80 + 8 * k, sp(d))
    return bytes(s), bytes(g)


def drawable(name):
    s, g = drawable_pages(name)
    zs = zlib.compress(s)
    pad = (-len(zs)) % 16
    return zs + bytes(pad) + zlib.compress(g)


def small_header(f):
    struct.pack_into("<III", f, 4, 0x100, 0x40, 0x1234)
    struct.pack_into(">Q", f, 0x10, 0x0123456789abcdef)
    struct.pack_into("<IIHHIIII", f, 0x18, 293376, 336, 0, 0, 5, 0xdeadbeef, 2, 16)


def words(ws):
    return b"".join(struct.pack("<I", w) for w in ws)


def sample_cache():
    """The Rdna2/Ps09 sample cache of tests/shaders_test.goose (sample_cache)."""
    code = words([0, 0, 0, 0, 0, 0, 0xd5800000, 0x03fe0100, 0,
                  0x7e0002ff, 0x3f800000, 0x06020300, 0xbf8cc07f, 0xf8001811, 0x80808007, 0xbf810000])
    c1 = 0x80 + 0x70
    c2 = c1 + 0x18
    c3 = c2 + 16
    meta = c3 + 16
    ps = bytearray(meta + 0x40) + code + code
    ps[0:14] = b"PS\0\t  cache-7 "
    ps[0x24:0x2c] = b"AMD 23.1"
    for o, v in [(0x50, 1), (0x54, 1), (0x58, 2), (0x5c, 2), (0x60, 0x40), (c1 + 8, 0), (c1 + 16, 0), (c1 + 20, 1),
                 (c2, 0), (c2 + 4, 0x20), (c2 + 8, 0x20), (c2 + 12, 0x20), (meta + 12, 8 | 8 << 16), (meta + 16, 1),
                 (meta + 0x20, 0x41), (meta + 0x24, 0x0302), (meta + 0x28, 0x40), (meta + 0x2c, 3), (meta + 0x30, 16),
                 (c3, 0), (c3 + 4, len(code)), (c3 + 8, len(code)), (c3 + 12, len(code))]:
        u32(ps, o, v)
    u64(ps, 0x80, 0x1111222233334444)
    for slot in range(7):
        u32(ps, 0x80 + 0x38 + slot * 8, 1 if slot == 0 else 0xffffffff)
        u32(ps, 0x80 + 0x3c + slot * 8, 0xffffffff)
    u64(ps, c1, 0xabcdef0012345678)
    return bytes(ps)


def small(game, ttpf):
    bk2 = bytearray(2048)
    bk2[0:4] = b"KB2g"
    struct.pack_into("<IIIIIIII", bk2, 4, len(bk2) - 8, 30, 0, 30, 640, 360, 30000, 1001)
    data = archive([
        (0x1000, zlib.compress(b'<?xml version="1.0"?>\n<root>hello crab</root>\n')),
        (0x2000, zlib.compress(b"This is a plain text file for the CrabForge CLI test.\n" * 3)),
        (0x3000, zlib.compress(bytes([0xfe, 0xed, 0xfa, 0xce]) + bytes(range(256)) * 2)),
        (0x4000, drawable(b"xa_tower_big_01.#dr")),
        (0x5000, resource(named(b"bench_textures.#td"))),
        (0x6000, bytes(bk2)),
        (0x7000, resource(placement)),
        (0x8000, resource(named(b"legacypedworld_ma1_01_fullbody_ws00_full.#dr"), 0x1000)),
        (0x9000, resource(named(b"crc_deer_m_01_head_00.#dr"), 0x1000)),
        (0xa000, resource(named(b"crc_deer_m_01_body_00.#dr"), 0x1000)),
    ], small_header)
    os.makedirs(game + "/x64/data")
    os.makedirs(game + "/textures")
    open(game + "/x64/data/test.rpf", "wb").write(data)
    open(game + "/shaders.rpf", "wb").write(archive([(0x1000, zlib.compress(sample_cache()))]))
    open(game + "/textures/store.ttpf", "wb").write(open(ttpf, "rb").read())


# --- archives written front to back -------------------------------------------

class Archive:
    """An RPF9 archive streamed to disk: header, an unreadable table of
    contents, then every file 16-aligned with a gap before it, so neighbours
    never glue together."""

    def __init__(self, path, rng, magic=b"9FPR", toc_end=None):
        self.rng = rng
        self.f = open(path, "wb")
        toc_end = toc_end if toc_end is not None else rng.choice([0x100, 0x400, 0x1000, 0x2c0])
        h = bytearray(64)
        h[0:4] = magic
        u32(h, 4, toc_end)
        u32(h, 8, rng.randrange(0, toc_end + 1))
        u32(h, 12, rng.randrange(1 << 20))
        struct.pack_into(">Q", h, 0x10, rng.getrandbits(64))
        if rng.random() < 0.8:
            struct.pack_into("<IIHHIIII", h, 0x18, 293376, 336, rng.randrange(1 << 16), rng.randrange(1 << 16),
                             rng.randrange(1, 5000), rng.getrandbits(32), rng.choice([1, 2]), 16)
        else:
            struct.pack_into("<IIHHIIII", h, 0x18, rng.getrandbits(32), 336, 0, 0, 7, rng.getrandbits(32), 0x81, 8)
        self.f.write(h)
        self.f.write(rng.randbytes(toc_end))
        self.pos = 64 + toc_end

    def pad_to(self, off):
        while self.pos < off:
            n = min(off - self.pos, 1 << 20)
            self.f.write(bytes(n))
            self.pos += n

    def write(self, data):
        self.f.write(data)
        self.pos += len(data)

    def add(self, streams, gap=None):
        """Writes one file (its streams back to back, 16-aligned); returns its offset."""
        gap = self.rng.randint(1, 6) if gap is None else gap
        start = align16(self.pos) + 16 * gap
        self.pad_to(start)
        for i, s in enumerate(streams):
            if i:
                self.pad_to(align16(self.pos))
            self.write(s)
        return start

    def junk(self, n):
        self.pad_to(align16(self.pos) + 16)
        self.write(self.rng.randbytes(n))

    def close(self, tail=16):
        self.pad_to(align16(self.pos) + tail)
        self.f.close()


def z(data, level=6):
    return zlib.compress(data, level)


def chunked(data, level=6):
    """A page as the game stores it: one zlib stream per 64 KiB."""
    return [z(data[i:i + CHUNK], level) for i in range(0, len(data), CHUNK)]


def resource_streams(sys_page, gfx_page=None, level=6):
    sys_page = bytearray(sys_page)
    if len(sys_page) > CHUNK:
        # The page map at 8 says how much of the stream run is system page.
        u64(sys_page, 8, SYS | (len(sys_page) - 8))
    streams = chunked(bytes(sys_page), level)
    if gfx_page:
        streams += chunked(gfx_page, level)
    return streams


# --- random content -----------------------------------------------------------

PREFIXES = ["prop_", "v_", "w_pi_", "w_ar_", "wpn_", "veg_", "int_", "lo_", "xa_", "xy_42c_", "des_", "test_",
            "a_c_", "p_", "hei_", "ch1_", "a_m_y_", "s_f_", "gmt_", "mint_", "sea_", "prefab_", "zz_07_", "b_",
            "decal_", "cvar_", ""]
WORDS = ["tower", "bench", "crate", "barrel", "lamp", "door", "fence", "rock", "tree", "bush", "chair", "table",
         "sign", "pipe", "wall", "roof", "floor", "stair", "rail", "bin", "box", "car", "truck", "heli", "boat",
         "van", "coach", "plane", "jet", "ship", "deck", "hair", "head", "body", "torso", "bumper", "spoiler",
         "wheel", "exhaust", "livery", "phone", "laptop", "bottle", "atm", "sofa", "cup", "plant", "light",
         "building", "roofhelipad", "rooftop", "access", "detail", "glass", "tug", "titan", "dodo"]
SUFFIXES = ["", "_01", "_02", "_01a", "_lod", "_slod1", "_hi", "_mid", "_dmg", "_int", "_mr1_01", "_fb1_02", "_c"]


def model_name(rng):
    n = rng.choice(PREFIXES) + "_".join(rng.choice(WORDS) for _ in range(rng.randint(1, 3)))
    return n + rng.choice(SUFFIXES) + "_" + "%03d" % rng.randrange(1000)


def human_names(rng):
    """Parts of one human character, as split_piece reads them."""
    owner = rng.choice(["cs_", "u_", "player_", "sc_", "hc_"]) + rng.choice(["amanda", "bob", "kim", "lee", "zed"])
    body = rng.choice(["ma1", "fa1", "mb1", "fo1", "mr1"])
    parts = ["head", "eyes", "jacket", "shirt", "pants", "shoes", "skin", "hair", "dress", "boots", "bra"]
    out = []
    for t in rng.sample(parts, rng.randint(2, 6)):
        tail = rng.choice(["01", "01_full", "02", "02_alt_01", "01_eyes", "03_cull_02"])
        out.append("%s_%s_%s_%s" % (owner, t, body, tail))
    return out


def texels(rng, dxgi, w, h):
    """Bytes for one mip of a w x h texture: random for block formats,
    gradients with noise for plain colour."""
    bpe = {28: 4, 87: 4, 71: 8, 80: 8, 77: 16, 83: 16, 98: 16, 61: 1, 49: 2, 10: 8}[dxgi]
    block = dxgi in (71, 77, 80, 83, 98)
    if block:
        return rng.randbytes(((w + 3) // 4) * ((h + 3) // 4) * bpe)
    out = bytearray()
    for y in range(h):
        out += bytes((x * 7 + y * 3 + rng.randrange(8)) & 0xff for x in range(w * bpe))
    return bytes(out)


def random_drawable(rng, name, children=()):
    dxgi = rng.choice([28, 28, 87, 71, 77, 98, 80, 83])
    w, h = rng.choice([4, 8, 16, 32, 64]), rng.choice([4, 8, 16, 32])
    tex = (dxgi, w, h, rng.choice([0, 0, 1]), texels(rng, dxgi, w, h))
    p = [rng.uniform(-50, 50) for _ in range(12)]
    s, g = drawable_pages(name.encode() + b".#dr", tex, p, [rng.uniform(-2, 2) for _ in range(8)],
                          rng.getrandbits(32), (rng.uniform(-10, 10), rng.uniform(-1, 1), rng.uniform(0, 1000)),
                          rng.getrandbits(32), rng.choice([b"test_tex", b"diffuse_" + str(rng.randrange(99)).encode(),
                                                           b""]), children)
    return resource_streams(s, g)


def texture_dictionary(rng, name):
    """A texture dictionary: the textures' structs, names and pixels."""
    n = rng.randint(1, 6)
    s = bytearray(0x200 + n * 0x80 + 0x40 * n + 0x100)
    s[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x0d)
    tag = name.encode() + b".#td"
    s[len(s) - 0x100:len(s) - 0x100 + len(tag)] = tag
    u64(s, 0x30, sp(0x100)); u16(s, 0x38, n)
    gfx = bytearray()
    names_at = 0x200 + n * 0x80
    for i in range(n):
        tp = 0x200 + i * 0x80
        u64(s, 0x100 + 8 * i, sp(tp))
        dxgi = rng.choice([28, 87, 71, 77, 98, 80, 83, 61, 49])
        w, h = rng.choice([4, 8, 16, 32, 64, 128]), rng.choice([4, 8, 16, 32, 64])
        mips = rng.choice([1, 1, 2, 3])
        data = b"".join(texels(rng, dxgi, max(w >> m, 1), max(h >> m, 1)) for m in range(mips))
        u64(s, tp + 0x18, gp(len(gfx)))
        u16(s, tp + 0x38, w); u16(s, tp + 0x3a, h)
        s[tp + 0x3f] = dxgi
        s[tp + 0x40] = rng.choice([0, 1])
        s[tp + 0x42] = mips
        if rng.random() < 0.85:
            nm = (rng.choice(["albedo", "normal", "spec", "detail", "Mask", "atlas"]) + "_%02d" % rng.randrange(40)).encode()
            at = names_at + 0x40 * i
            s[at:at + len(nm)] = nm
            u64(s, tp + 0x30, sp(at))
        gfx += data
        gfx += bytes((-len(gfx)) % 256)
    return resource_streams(s, bytes(gfx))


def entity_block(rng, archetypes, interior, schema):
    n = rng.randint(1, 24)
    fields = []
    ents = bytearray(n * 0x90)
    tint_at, level_at = (0x70, 0x7e) if not schema else (rng.choice([0x6c, 0x74]), rng.choice([0x7c, 0x80]))
    for i in range(n):
        b = i * 0x90
        q = [rng.uniform(-1, 1) for _ in range(4)]
        norm = math.sqrt(sum(v * v for v in q)) or 1.0
        struct.pack_into("<4f", ents, b + 0x10, *(v / norm for v in q))
        u64(ents, b + 0x08, rng.getrandbits(64))
        struct.pack_into("<3f", ents, b + 0x38, rng.uniform(-400, 400), rng.uniform(-400, 400), rng.uniform(0, 80))
        u32(ents, b + 0x44, rng.choice(archetypes) if rng.random() < 0.85 else rng.getrandbits(32))
        u32(ents, b + 0x48, rng.getrandbits(8))
        struct.pack_into("<ff", ents, b + 0x54, rng.uniform(0.5, 2), rng.uniform(0.5, 2))
        u32(ents, b + 0x5c, rng.choice([0xffffffff, 0xffff0000 | rng.randrange(n), rng.getrandbits(32)]))
        struct.pack_into("<ff", ents, b + 0x60, rng.choice([0.0, rng.uniform(10, 500)]),
                         rng.choice([0.0, 0.0, rng.uniform(10, 500)]))
        u32(ents, b + tint_at, rng.randrange(8))
        ents[b + level_at] = rng.choice([0, 0, 1, 2, 5, 7, 9])
    fields.append((0xce501483, bytes(ents)))
    if interior:
        rooms = bytearray(rng.randint(1, 4) * 0x70)
        for k in range(0, len(rooms), 0x70):
            u32(rooms, k, rng.getrandbits(32))
        fields.append((0x0b1811f1, bytes(rooms)))
        if rng.random() < 0.7:
            fields.append((0x00000033, bytes(rng.randint(1, 5) * 0x40)))
        if rng.random() < 0.5:
            sets = bytearray(rng.randint(1, 3) * 0x28)
            for k in range(0, len(sets), 0x28):
                u32(sets, k, rng.getrandbits(32))
            fields.append((0xd6a799f9, bytes(sets)))
    if rng.random() < 0.3:
        blk = bytearray(0x40)
        u64(blk, 0x10, rng.getrandbits(64))
        count = rng.randint(1, 3)
        u32(blk, 0x18, count)
        fields.append((0xd3593fa6, bytes(blk)))
        fields.append((0x0000004f, b"".join(struct.pack("<Q", rng.getrandbits(64)) for _ in range(count))))
    return fields, (tint_at, level_at) if schema else None


def field_page(fields, schema=None, version=0x2b):
    """A page with a PSO-style field table at 0x38 (count at 0x4c), each
    field's data after it, and with `schema` an entity struct description."""
    s = bytearray(0x200)
    s[0x10:0x18] = b"0DRP" + struct.pack("<I", version)
    table = 0x100
    u64(s, 0x38, sp(table)); u16(s, 0x4c, len(fields))
    for k, (hsh, data) in enumerate(fields):
        at = align16(len(s))
        s += bytes(at - len(s)) + data
        u32(s, table + 16 * k, hsh); u32(s, table + 16 * k + 4, len(data)); u64(s, table + 16 * k + 8, sp(at))
    if schema:
        tint_at, level_at = schema
        structs = align16(len(s))
        s += bytes(structs - len(s) + 0x20)
        members = len(s)
        s += bytes(0x20)
        u64(s, 0x28, sp(structs)); u16(s, 0x48, 1)
        u32(s, structs, 0xce501483); u64(s, structs + 0x10, sp(members)); u32(s, structs + 0x18, 0x90)
        u16(s, structs + 0x1e, 2)
        u32(s, members, 0x3c852527); u32(s, members + 4, tint_at); u32(s, members + 8, 0x15)
        u32(s, members + 16, 0x6c8f1715); u32(s, members + 20, level_at); u32(s, members + 24, 0x60)
    return bytes(s)


def archetype_defs(rng, names):
    recs = bytearray(len(names) * 0xb8)
    for k, n in enumerate(names):
        f32(recs, k * 0xb8 + 0x38, rng.choice([0.0, rng.uniform(50, 1500)]))
        f32(recs, k * 0xb8 + 0x64, rng.uniform(1, 80))
        u32(recs, k * 0xb8 + 0x74, joaat(n))
    return resource_streams(field_page([(0x82d6fc83, bytes(recs))]))


def named_resource(rng, name, tag, size=None):
    """A resource that is only its name (no geometry): "<name>.#<tag>"."""
    size = size or rng.choice([0x400, 0x1000, 0x1000, 0x3000])
    s = bytearray(size)
    s[0x10:0x18] = b"0DRP" + struct.pack("<I", rng.choice([0x2b, 0x0d, 0x9a, 0x6e]))
    for o in range(0x200, size - 0x100, 4):
        f32(s, o, rng.uniform(-100, 100)) if rng.random() < 0.5 else None
    tagged = name.encode() + b".#" + tag.encode()
    at = rng.randrange(0x100, size - len(tagged) - 1)
    s[at - 1] = 0
    s[at:at + len(tagged)] = tagged
    if tag == "ft" and rng.random() < 0.3:
        bone = rng.choice([b"wheel_lf", b"rotor_main", b"chassis", b"nothing"])
        s += bytes(300) + bone + bytes(28000)
    return resource_streams(s, rng.randbytes(rng.randint(0, 3) * 4096) if rng.random() < 0.5 else None)


def big_resource(rng, name):
    """A resource whose system page spans several 64 KiB streams."""
    size = rng.randint(2, 5) * CHUNK + rng.randrange(0, CHUNK, 16)
    s = bytearray(size)
    s[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x2b)
    for o in range(0x100, size - 0x200, 8):
        f32(s, o, (o % 977) * 0.25)
    tagged = name.encode() + b".#ft"
    s[size - 0x100:size - 0x100 + len(tagged)] = tagged
    return resource_streams(s, rng.randbytes(rng.randint(1, 3) * CHUNK + 512))


def opus_lib():
    path = ctypes.util.find_library("opus") or "libopus.so.0"
    try:
        lib = ctypes.CDLL(path)
    except OSError:
        return None
    lib.opus_encoder_create.restype = ctypes.c_void_p
    lib.opus_encoder_create.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.POINTER(ctypes.c_int)]
    lib.opus_encode.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_int16), ctypes.c_int,
                                ctypes.c_char_p, ctypes.c_int32]
    lib.opus_encoder_destroy.argtypes = [ctypes.c_void_p]
    return lib


OPUS = None


def opus_packets(rng, frames, channels):
    """20 ms Opus packets of a few tones with noise (libopus, as the tests use)."""
    err = ctypes.c_int(0)
    enc = OPUS.opus_encoder_create(48000, channels, 2049, ctypes.byref(err))
    freqs = [rng.uniform(80, 2000) for _ in range(3)]
    pcm = (ctypes.c_int16 * (960 * channels))()
    out = ctypes.create_string_buffer(1500)
    packets = []
    for f in range(frames):
        for i in range(960):
            t = (f * 960 + i) / 48000.0
            v = sum(math.sin(t * fr * 6.283185307179586) for fr in freqs) * 6000 + rng.uniform(-300, 300)
            for c in range(channels):
                pcm[i * channels + c] = int(max(-32767, min(32767, v * (1 - 0.3 * c))))
        n = OPUS.opus_encode(enc, pcm, 960, out, 1500)
        packets.append(out.raw[:max(n, 0)])
    OPUS.opus_encoder_destroy(enc)
    return packets


def opus_blocks(packets):
    out = bytearray()
    used = 0
    for p in packets:
        if used + 2 + len(p) > 2048:
            out += bytes(2048 - used)
            used = 0
        out += struct.pack("<H", len(p)) + p
        used += 2 + len(p)
    if used:
        out += bytes(2048 - used)
    return bytes(out)


def awc_bank(rng):
    """An AWC with 1-4 streams, each a 48 kHz format chunk and Opus data."""
    streams = []
    for _ in range(rng.randint(1, 4)):
        frames = rng.randint(5, 60)
        body = opus_blocks(opus_packets(rng, frames, rng.choice([1, 1, 2])))
        streams.append((rng.getrandbits(29), frames * 960, rng.choice([48000, 48000, 24000, 32000]), body))
    sc = len(streams)
    doff = 16 + 4 * sc + 2 * 8 * sc
    head = bytearray(doff)
    head[0:4] = b"ADAT"
    u16(head, 6, 0xff00)
    u32(head, 8, sc)
    u32(head, 12, doff)
    data = bytearray()
    for i, (sid, samples, rate, body) in enumerate(streams):
        u32(head, 16 + 4 * i, (2 << 29) | sid)
        fmt_at = doff + len(data)
        fmt = bytearray(10)
        u32(fmt, 0, samples)
        u16(fmt, 8, rate)
        data += fmt + bytes(6)
        body_at = doff + len(data)
        data += body
        word = lambda tag, size, off: (tag << 56) | (size << 28) | off
        u64(head, 16 + 4 * sc + 16 * i, word(0x76, 10, fmt_at))
        u64(head, 16 + 4 * sc + 16 * i + 8, word(0x55, len(body), body_at))
    return bytes(head + data)


def bk2_blob(rng, size):
    b = bytearray(rng.randbytes(size))
    frames = rng.randint(1, 900)
    b[0:4] = b"KB2" + bytes([rng.choice(b"dfghijn")])
    struct.pack_into("<IIIIIIII", b, 4, size - 8, frames, rng.getrandbits(32), frames,
                     rng.choice([640, 1280, 1920, 256]), rng.choice([360, 720, 1080, 144]),
                     rng.choice([30, 25, 30000, 60000, 24000]), rng.choice([1, 1, 1001, 1000]))
    return bytes(b)


def xml_text(rng):
    items = "".join('  <Item name="%s" value="%d" scale="%.3f"/>\n' % (model_name(rng), rng.randrange(1 << 20),
                                                                     rng.uniform(0, 10))
                    for _ in range(rng.randint(1, 400)))
    bom = "﻿" if rng.random() < 0.2 else ""
    head = '<?xml version="1.0" encoding="UTF-8"?>\n' if rng.random() < 0.7 else ""
    return (bom + head + "<CMapTypes>\n" + items + "</CMapTypes>\n").encode()


def plain_text(rng):
    lines = []
    for _ in range(rng.randint(2, 3000)):
        lines.append(" ".join(rng.choice(WORDS) for _ in range(rng.randint(1, 12))))
    text = "\n".join(lines) + "\n"
    if rng.random() < 0.2:
        text += "naïve café åæø ☃\n"
    return text.encode()


def binary_blob(rng):
    kind = rng.random()
    n = rng.randint(64, 200000)
    if kind < 0.15:
        return b"RBF0" + rng.randbytes(n)
    if kind < 0.25:
        return b"PSIN" + rng.randbytes(n)
    if kind < 0.32:
        return rng.choice([b"GFX", b"CFX"]) + rng.randbytes(n)
    if kind < 0.40:
        return b"DDS " + rng.randbytes(n)
    if kind < 0.48:
        return b"\x89PNG\r\n\x1a\n" + rng.randbytes(n)
    if kind < 0.55:
        obj = bytearray(rng.randbytes(n))
        u32(obj, 8, 0x50000000 | rng.randrange(1 << 20))
        u32(obj, 12, 0)
        return bytes(obj)
    if kind < 0.75:
        return bytes(rng.randrange(256) if rng.random() < 0.3 else 0 for _ in range(min(n, 20000)))
    return rng.randbytes(n)


RDNA2_WORDS = [0x7e0002ff, 0x3f800000, 0x06020300, 0xbf8cc07f, 0xf8001811, 0x80808007, 0xbe8b0309, 0xf80008cf,
               0x03020100, 0xd5800000, 0x03fe0100, 0xc0020002, 0x00000010, 0xe0001000, 0x80020100, 0x4a000501,
               0x02000080, 0xd70f6a00, 0x00020300, 0xbf800000, 0xbf8c0070, 0xf0000f00, 0x00000000]


def shader_cache(rng):
    """A PS09 cache with random graphics and compute PSOs and shaders made of
    known instruction words and random ones."""
    c0, c1, c3 = rng.randint(0, 3), rng.randint(0, 3), rng.randint(1, 8)
    c2 = rng.randint(1, 4)
    off_c1 = 0x80 + c0 * 0x70
    off_c2 = off_c1 + c1 * 0x18
    off_c3 = off_c2 + c2 * 8
    off_meta = off_c3 + c3 * 8
    meta = bytearray(c2 * 0x40)
    for m in range(c2):
        mo = m * 0x40
        u32(meta, mo + 12, rng.choice([8 | 8 << 16, 64 | 1 << 16, 0, 2000]))
        u32(meta, mo + 16, rng.choice([1, 1, 4, 0]))
        if rng.random() < 0.6:
            u32(meta, mo + 0x20, 0x41)
            u32(meta, mo + 0x24, rng.choice([0x0300, 0x0302, 0x0303, 0x0401, 0x0002, 0x1234]))
            u32(meta, mo + 0x28, rng.randrange(0x100))
            u32(meta, mo + 0x2c, rng.randrange(16))
            u32(meta, mo + 0x30, rng.randrange(64))
    codes = []
    for _ in range(c3):
        body = [0, 0, 0, 0, 0, 0, 0xd5800000, 0x03fe0100, 0]
        for _ in range(rng.randint(1, 60)):
            body.append(rng.choice(RDNA2_WORDS) if rng.random() < 0.6 else rng.getrandbits(32))
        body.append(0xbf810000)
        codes.append(words(body))
    head = bytearray(off_meta)
    head[0:4] = b"PS\0\t"
    ident = (" cache-%d " % rng.randrange(100)).encode()
    head[4:4 + len(ident)] = ident
    drv = rng.choice([b"AMD 23.1", b"  RDNA2 drv \x01", b"x" * 31])
    head[0x24:0x24 + len(drv)] = drv
    u32(head, 0x50, c0); u32(head, 0x54, c1); u32(head, 0x58, c2); u32(head, 0x5c, c3); u32(head, 0x60, len(meta))
    for i in range(c0):
        p = 0x80 + i * 0x70
        u64(head, p, rng.getrandbits(64))
        for slot in range(7):
            u32(head, p + 0x38 + slot * 8, rng.randrange(c3) if rng.random() < 0.4 else 0xffffffff)
            u32(head, p + 0x3c + slot * 8, rng.randrange(c2 + 1) if rng.random() < 0.5 else 0xffffffff)
    for i in range(c1):
        p = off_c1 + i * 0x18
        u64(head, p, rng.getrandbits(64))
        u32(head, p + 8, rng.randrange(c2 + 1))
        u32(head, p + 16, rng.randrange(c3))
        u32(head, p + 20, rng.randrange(c2 + 1))
    for m in range(c2):
        u32(head, off_c2 + 8 * m, 0x40 * m)
        u32(head, off_c2 + 8 * m + 4, 0x40)
    at = 0
    for i, code in enumerate(codes):
        u32(head, off_c3 + 8 * i, at)
        u32(head, off_c3 + 8 * i + 4, len(code))
        at += len(code)
    return bytes(head + meta + b"".join(codes))


# --- TTPF stores ----------------------------------------------------------------

EQ = {  # GFX10 swizzle equations, is_x per bit, for (swizzle, bytes per element)
    ("S4K", 16): "yyxxyxyx", ("S4K", 8): "xyyxxyxyx", ("S4K", 4): "xxyyyxyxyx",
    ("S4K", 2): "xxxyyyxyxyx", ("S4K", 1): "xxxxyyyyyxyx",
    ("D64K", 16): "xyxyyxyxyxyx", ("D64K", 8): "xyxxyyxyxyxyx", ("D64K", 4): "xxyyxyyxyxyxyx",
    ("D64K", 2): "xxxyyyxyxyxyxyx", ("D64K", 1): "yyyxxxyxxyxyxyxy",
}
FORMATS = {28: (1, 4), 87: (1, 4), 71: (4, 8), 74: (4, 16), 77: (4, 16), 80: (4, 8), 83: (4, 16), 95: (4, 16),
           96: (4, 16), 98: (4, 16), 61: (1, 1), 49: (1, 2), 54: (1, 2), 10: (1, 8), 11: (1, 8)}


def layout_total(sw, w, h, mips, bpe, slices=1):
    """Bytes a texture's layout takes (gfx10_layout.goose create)."""
    eq = EQ[(sw, bpe)]
    nx = eq.count("x")
    bw, bh = 1 << nx, 1 << (len(eq) - nx)
    bs = bw * bh * bpe
    log2 = bs.bit_length() - 1
    max_tail = 1 + (1 << (log2 - 9)) if log2 <= 11 else log2 - 4
    dims = [(max(w >> i, 1), max(h >> i, 1)) for i in range(max(mips, 1))]
    first = len(dims)
    for i, (mw, mh) in enumerate(dims):
        if mw <= bw // 2 and mh <= bh and len(dims) - i <= max_tail:
            first = i
            break
    off = bs if first < len(dims) else 0
    for i in range(first - 1, -1, -1):
        mw, mh = dims[i]
        off += (-(-mw // bw) * bw) * (-(-mh // bh) * bh) * bpe
    return off * max(slices, 1)


def ttpf_store(rng, count, big=False, pixels=None, level=6, formats=None, side=None, codecs=None, specs=None):
    """An RDS5 store: textures of every decodable format, tile mode and a
    few mip counts, one chunk each (raw, zlib, or flagged as a BCPack codec
    nothing decodes), the textures' layouts back to back in virtual space.
    `formats`, `side` and `codecs` (flags) narrow it down for the benchmark;
    `specs` lists exact textures as (hash, dxgi, width, height, mips)."""
    textures = []
    chunks = []
    virt = 0x1000
    for i in range(len(specs) if specs else count):
        if specs:
            hsh, dxgi, w, h, mips = specs[i]
        else:
            dxgi = rng.choice(formats or list(FORMATS))
        bd, bpe = FORMATS[dxgi]
        sizes = [64, 128, 256, 512, 1024, 2048] if big else [4, 8, 16, 32, 64, 128, 256]
        if not specs:
            w, h = (side, side) if side else (rng.choice(sizes), rng.choice(sizes))
        tile = rng.choice([0, 1, 1, 2, 3])
        sw = "D64K" if tile == 0 else "S4K"
        if not specs:
            mips = rng.randint(1, min(6, (max(w, h)).bit_length()))
        total = layout_total(sw, -(-w // bd), -(-h // bd), mips, bpe)
        declared = mips if specs or rng.random() < 0.85 else max(1, mips - 1)
        d0 = (w - 1) | (h - 1) << 14 | (declared - 1) << 28
        d1 = dxgi << 3 | tile << 24
        loc = (virt - 0x1000) // 0x1000
        textures.append((hsh if specs else rng.getrandbits(64), d0, d1, loc))
        data = pixels(total) if pixels else rng.randbytes(total)
        codec = rng.random()
        flags = rng.choice(codecs) if codecs else 0x00 if codec < 0.45 else 0x01 if codec < 0.9 else 0x08
        payload = data if flags == 0 else z(data, level) if flags == 1 else data[:max(256, total // 4)]
        chunks.append((virt, flags, payload))
        virt += (total + 0xfff) & ~0xfff
    chunks.append((virt, 0, bytes(256)))
    n = len(chunks) + 1
    eoff = (0x10 + 8 * n + 0xff) & ~0xff
    etpf = b"ETPF" + struct.pack("<III", 0, len(textures), 0)
    etpf += b"".join(struct.pack("<IIQ", d0, d1, loc) for _, d0, d1, loc in textures)
    etpf += b"".join(struct.pack("<Q", hsh) for hsh, _, _, _ in textures)
    file_off = (eoff + len(etpf) + 0xff) & ~0xff
    table = b""
    layout = []
    for v, flags, payload in chunks:
        rel = v - 0x1000
        a = (file_off >> 8) | ((flags | (rel % 0x4000 // 0x1000) << 6) << 24)
        table += struct.pack("<II", a, rel // 0x4000)
        layout.append((file_off, payload))
        file_off = (file_off + len(payload) + 0xff) & ~0xff
    table += struct.pack("<II", 0, 0)
    head = b"RDS5" + struct.pack("<II", n, virt + 0x1000) + bytes(12)
    out = bytearray(head + table)
    out += bytes(eoff - len(out)) + etpf
    for off, payload in layout:
        out += bytes(off - len(out)) + payload
    return bytes(out)


# --- the randomized folder ---------------------------------------------------------

def random_game(game, seed, scale=1):
    global OPUS
    OPUS = OPUS or opus_lib()
    rng = random.Random(seed)
    os.makedirs(game, exist_ok=True)
    models = []          # (name, archive) of drawables with geometry
    dirs = ["", "x64/data", "x64/levels/gta", "update/x64/dlcpacks/patch01", "common/data"]

    def plan():
        kinds = (["drawable"] * 6 + ["named"] * 8 + ["td"] * 3 + ["xml"] * 3 + ["text"] * 2 + ["bin"] * 4
                 + ["awc"] * (2 if OPUS else 0) + ["bk2"] + ["big"] + ["dict"] + ["human"] * 2 + ["animal"]
                 + ["worldped"] + ["unnamed"] * 2 + ["junk"] * 2)
        return [rng.choice(kinds) for _ in range(rng.randint(15, 30) * scale)]

    for a in range(rng.randint(3, 5)):
        rel = rng.choice(dirs)
        os.makedirs(os.path.join(game, rel), exist_ok=True)
        path = os.path.join(game, rel, "%s_%d.rpf" % (rng.choice(["common", "level", "props", "vehicles", "peds"]), a))
        ar = Archive(path, rng)
        local = []
        for kind in plan():
            if kind == "drawable":
                name = model_name(rng)
                ar.add(random_drawable(rng, name))
                local.append(name)
            elif kind == "dict":
                kids = [model_name(rng) for _ in range(rng.randint(2, 4))]
                ar.add(random_drawable(rng, model_name(rng), [joaat(k) for k in kids]))
                local += kids
            elif kind == "named":
                ar.add(named_resource(rng, model_name(rng), rng.choice(["dr", "ft", "ft", "cl", "yd", "dr"])))
            elif kind == "human":
                for n in human_names(rng):
                    ar.add(named_resource(rng, n, "dr", 0x1000 + rng.choice([0, 0x800, 0x3000])))
            elif kind == "animal":
                g = "cr%s_%s_%s_%02d" % (rng.choice("abcfm"), rng.choice(["deer", "boar", "cat", "hawk"]),
                                         rng.choice("mf"), rng.randrange(99))
                for part in rng.sample(["body", "head", "tail", "fur", "eyes"], rng.randint(1, 4)):
                    ar.add(named_resource(rng, "%s_%s_00" % (g, part), "dr", 0x1000))
            elif kind == "worldped":
                n = "legacypedworld_%s_%02d_fullbody_ws00_full" % (rng.choice(["ma1", "fb2", "mz3"]), rng.randrange(99))
                ar.add(named_resource(rng, n, "dr", rng.choice([0x1000, 0x400])))
            elif kind == "td":
                ar.add(texture_dictionary(rng, rng.choice(["txd_", "tex_", "v_", ""]) + model_name(rng)))
            elif kind == "xml":
                ar.add(chunked(xml_text(rng)))
            elif kind == "text":
                ar.add(chunked(plain_text(rng)))
            elif kind == "bin":
                ar.add(chunked(binary_blob(rng)))
            elif kind == "awc":
                ar.add([awc_bank(rng)])
            elif kind == "bk2":
                ar.add([bk2_blob(rng, rng.randint(1024, 300000))])
            elif kind == "big":
                ar.add(big_resource(rng, model_name(rng)))
            elif kind == "unnamed":
                s = bytearray(rng.randbytes(rng.choice([0x400, 0x2000])))
                s[0x10:0x18] = b"0DRP" + struct.pack("<I", rng.choice([0x2b, 0x9a, 0x01]))
                ar.add(resource_streams(bytes(s)))
            elif kind == "junk":
                ar.junk(rng.randint(64, 20000))
        models += local
        # Placements and archetypes name this archive's models, and some of other archives.
        known = local + models[-10:]
        if known:
            for _ in range(rng.randint(1, 3) * scale):
                interior = rng.random() < 0.3
                schema = rng.random() < 0.3
                fields, sch = entity_block(rng, [joaat(n) for n in known], interior, schema)
                ar.add(resource_streams(field_page(fields, sch)))
            ar.add(archetype_defs(rng, rng.sample(known, min(len(known), rng.randint(1, 6)))))
        if rng.random() < 0.5:
            ar.add([z(shader_cache(rng))])
        if rng.random() < 0.3:
            # A stream cut short by the end of the file is not indexed.
            ar.add([z(rng.randbytes(5000))[:-40]], gap=1)
            ar.f.close()
        else:
            ar.close()

    # Archives the carver finds nothing in.
    open(os.path.join(game, "empty.rpf"), "wb").close()
    bad = Archive(os.path.join(game, "x64", "notrpf.rpf") if os.path.isdir(os.path.join(game, "x64"))
                  else os.path.join(game, "notrpf.rpf"), rng, magic=b"RPF8")
    bad.add([z(b"<?xml?><x/>" * 10)])
    bad.close()
    head = bytearray(64 + 0x100)
    head[0:4] = b"9FPR"
    u32(head, 4, 0x100000)
    open(os.path.join(game, "cut.rpf"), "wb").write(bytes(head))  # its table of contents runs past the end
    sh = Archive(os.path.join(game, "shaders_%d.rpf" % seed), rng)
    for _ in range(rng.randint(1, 2)):
        sh.add([z(shader_cache(rng))])
    sh.close()

    tdir = os.path.join(game, "textures", rng.choice(["", "world", "ui"]))
    os.makedirs(tdir, exist_ok=True)
    for k in range(rng.randint(1, 3)):
        open(os.path.join(tdir, "store_%d.ttpf" % k), "wb").write(ttpf_store(rng, rng.randint(2, 12)))
    open(os.path.join(game, "textures", "broken.ttpf"), "wb").write(b"RDS5" + struct.pack("<I", 40))
    open(os.path.join(game, "readme.txt"), "w").write("not an archive\n")


# --- the benchmark folder ----------------------------------------------------------

def bench_payload(rng, n):
    """Graphics-page-like bytes: runs of vertex floats, 16-bit indices and
    texture blocks, about 2:1 under zlib like real pages."""
    from array import array
    out = bytearray()
    while len(out) < n:
        part = rng.random()
        k = rng.randint(2048, 32768)
        if part < 0.4:
            base = [rng.uniform(-100, 100) for _ in range(3)]
            noise = [rng.uniform(-0.5, 0.5) for _ in range(k // 4)]
            out += array("f", (base[i % 3] + v for i, v in enumerate(noise))).tobytes()
        elif part < 0.7:
            start = rng.randrange(1 << 16)
            out += array("H", ((start + i + (i * 7919 >> 8) % 17) & 0xffff for i in range(k // 2))).tobytes()
        else:
            out += rng.randbytes(k)
    return bytes(out[:n])


class Pool:
    """Slices of one big run of payload bytes: cheap to hand out by the gigabyte."""

    def __init__(self, rng, size):
        self.rng = rng
        self.data = bench_payload(rng, size)

    def take(self, n):
        out = bytearray()
        while len(out) < n:
            k = min(n - len(out), len(self.data))
            at = self.rng.randrange(0, len(self.data) - k + 1)
            out += self.data[at:at + k]
        return bytes(out)


def bench_game(game, gigabytes):
    """Large archives: thousands of resources (multi-stream system and
    graphics pages), XML, text, binaries, AWC and Bink 2 blobs, placements,
    plus one big TTPF store. Payloads are made once and reused, so this
    takes minutes, not hours; the carver inflates every copy anyway."""
    global OPUS
    OPUS = OPUS or opus_lib()
    rng = random.Random(1234)
    os.makedirs(game, exist_ok=True)
    pool = Pool(rng, 16 << 20)
    gfx_pool = [chunked(pool.take(rng.choice([96, 160, 256, 512, 1024]) * 1024), 6) for _ in range(24)]
    texts = [chunked(xml_text(rng)) for _ in range(8)] + [chunked(plain_text(rng)) for _ in range(8)]
    bins = [chunked(binary_blob(rng)) for _ in range(16)]
    awcs = [awc_bank(rng) for _ in range(5)] if OPUS else []
    bk2s = [bk2_blob(rng, rng.choice([2, 8, 24]) << 20) for _ in range(4)]
    target = int(gigabytes * (1 << 30))
    written = 0
    a = 0
    while written < target:
        path = os.path.join(game, "x64", "data%d" % (a % 3), "bench_%02d.rpf" % a)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        ar = Archive(path, rng, toc_end=0x1000)
        names = []
        limit = min(target - written, 700 << 20)
        start = ar.pos
        while ar.pos - start < limit:
            r = rng.random()
            if r < 0.55:
                name = model_name(rng)
                sys_page = bytearray(rng.choice([0x2000, 0x8000, 0x20000]))
                sys_page[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x2b)
                for o in range(0x200, len(sys_page) - 0x200, 64):
                    struct.pack_into("<4f", sys_page, o, o * 0.5, -o * 0.25, 1.0, 0.0)
                tagged = (name + rng.choice([".#dr", ".#dr", ".#ft", ".#yd"])).encode()
                sys_page[-0x100:-0x100 + len(tagged)] = tagged
                if len(sys_page) > CHUNK:
                    u64(sys_page, 8, SYS | (len(sys_page) - 8))
                ar.add(chunked(bytes(sys_page)) + rng.choice(gfx_pool))
                names.append(name)
            elif r < 0.62:
                ar.add(random_drawable(rng, model_name(rng)))
            elif r < 0.66:
                ar.add(texture_dictionary(rng, model_name(rng)))
            elif r < 0.75:
                ar.add(rng.choice(texts))
            elif r < 0.85:
                ar.add(rng.choice(bins))
            elif r < 0.92 and awcs:
                ar.add([rng.choice(awcs)])
            elif r < 0.93:
                ar.add([rng.choice(bk2s)])
            elif r < 0.96 and names:
                fields, sch = entity_block(rng, [joaat(n) for n in names[-50:]], rng.random() < 0.2, False)
                ar.add(resource_streams(field_page(fields, sch)))
            else:
                ar.junk(rng.randint(256, 65536))
        written += ar.pos - start
        ar.close()
        a += 1
    os.makedirs(os.path.join(game, "textures"), exist_ok=True)
    open(os.path.join(game, "textures", "big.ttpf"), "wb").write(ttpf_store(rng, 160, big=True, pixels=pool.take, level=1))
    # Stores that single out stages of `ttpf dump`: RGBA8 needs no decoding,
    # so it times untiling and PNG writing; BC7 adds the block decoder.
    open(os.path.join(game, "textures", "rgba8.ttpf"), "wb").write(
        ttpf_store(rng, 24, big=True, pixels=pool.take, formats=[28], side=1024, codecs=[0x00]))
    open(os.path.join(game, "textures", "bc7.ttpf"), "wb").write(
        ttpf_store(rng, 24, big=True, pixels=pool.take, formats=[98], side=2048, codecs=[0x00]))
    # One 256 MiB text file in 4096 zlib streams: `show` inflates all of it
    # (and prints 64 KiB), so it times inflating.
    text = plain_text(random.Random(5))
    blob = (text * (1 + (256 << 20) // len(text)))[:256 << 20]
    big = Archive(os.path.join(game, "x64", "huge_text.rpf"), rng, toc_end=0x1000)
    big.add(chunked(blob, 6))
    big.close()


# --- the world benchmark folder ------------------------------------------------------
#
# A 6 km map laid out like the game's: 16 regions of 1.5 km, each an archive of
# its own buildings, LOD models and map blocks; HD blocks of 125 m whose
# entities point at LOD entities, LOD blocks of 750 m under SLOD1, SLOD2 and
# SLOD3 blocks; shared prop archives; interiors; archetype definitions with
# radii and LOD distances; and TTPF stores of BC1/BC3/BC5/BC7 textures with
# full mip chains, Gfx10-tiled, that the drawables name by hash.

Q24 = (1 << 24) - 1
WORLD_SIZE = 6000.0
REGION = 1500.0
HD_CELL = 125.0
REGION_CODES = ["dt1", "ss1", "kt1", "id2", "hw1", "ap1", "ch1", "po1", "cs2", "sm1", "vb1", "bh1", "ma1", "sc1",
                "cy1", "pa1"]
# Per class: vertex count range (log-uniform), radius range (m), LOD distance range (m).
CLASSES = {
    "small": ((150, 1200), (0.5, 5.0), (60, 120)),
    "mid": ((800, 5000), (5.0, 15.0), (120, 250)),
    "large": ((3000, 30000), (15.0, 60.0), (250, 500)),
    "lod": ((300, 3000), (40.0, 110.0), (750, 1500)),
    "slod1": ((1000, 6000), (350.0, 550.0), (1600, 1600)),
    "slod2": ((2000, 8000), (700.0, 1100.0), (3200, 3200)),
    "slod3": ((3000, 12000), (1400.0, 2200.0), (6000, 6000)),
}
GEOMETRY_VERTICES = 16000
DIFFUSE = 0xc8e8c282
BUMP = 0x1e77bf4c
LEVEL = {"hd": 0, "lod": 1, "slod1": 2, "slod2": 3, "slod3": 4, "orphan": 5}


def octa(x, y, z):
    """A unit normal as the 10:10 octahedral word decode_mesh reads (bit 31: valid)."""
    s = abs(x) + abs(y) + abs(z) or 1.0
    px, py = x / s, y / s
    if z < 0:
        px, py = (1 - abs(py)) * (1 if px >= 0 else -1), (1 - abs(px)) * (1 if py >= 0 else -1)
    q = lambda v: min(1023, max(0, int(round((v + 1) * 0.5 * 1023))))
    return q(px) | q(py) << 10 | 1 << 31


def dome(cols, rows):
    """A unit dome, `cols` around (the seam column repeated) and `rows` up, as
    a quantized vertex blob (positions, colours, normals, uvs) and a meshlet
    index buffer with one meshlet per pair of rows."""
    from array import array
    pos, nrm, uv = array("Q"), array("I"), array("h")
    for r in range(rows):
        phi = r / (rows - 1) * 1.45
        z, ring = math.sin(phi), math.cos(phi)
        for c in range(cols):
            th = 2 * math.pi * c / (cols - 1)
            x, y = ring * math.cos(th), ring * math.sin(th)
            xq, yq, zq = int((x + 1) * 0.5 * Q24), int((y + 1) * 0.5 * Q24), int(z * 65535)
            pos.append((xq & 0xff) | (yq & 0xff) << 8 | (xq >> 8) << 16 | (yq >> 8) << 32 | zq << 48)
            nrm.append(octa(x, y, z))
            uv.extend((int(c / (cols - 1) * 3.9 * 8192), int(r / (rows - 1) * 3.9 * 8192)))
    n = cols * rows
    col_at = 0x80 + 8 * n
    nrm_at = col_at + 4 * n
    uv_at = nrm_at + 4 * n
    head = bytearray(0x80)
    u32(head, 0, 0x4042)  # slot 0: quantized positions at 0x80
    u32(head, 4, (col_at // 2) << 8 | 0x26)
    u32(head, 8, (nrm_at // 2) << 8 | 0x21)
    u32(head, 12, (uv_at // 2) << 8 | 0x28)
    u32(head, 0x6c, 2)
    vb = bytes(head) + pos.tobytes() + b"\xc0\xc0\xc0\xff" * n + nrm.tobytes() + uv.tobytes()
    lets = rows - 1
    tris = array("I")
    for k in range(lets):
        for c in range(cols - 1):
            tris.extend((c | (c + 1) << 7 | (cols + c) << 14 | k << 21,
                         (c + 1) | (cols + c + 1) << 7 | (cols + c) << 14 | k << 21))
    remap = array("H", (k * cols + i for k in range(lets) for i in range(2 * cols)))
    ib = bytearray(0x0c + 16 * lets)
    u16(ib, 0, lets); u16(ib, 4, len(tris)); u16(ib, 8, len(remap))
    for k in range(lets):
        u16(ib, 0x10 + 16 * k, k * 2 * cols)
    return vb, bytes(ib) + tris.tobytes() + remap.tobytes()


def mesh_template(vertices):
    """Geometries of about `vertices` in all, at most GEOMETRY_VERTICES each."""
    parts = max(1, -(-vertices // GEOMETRY_VERTICES))
    each = vertices // parts
    cols = max(8, min(64, int(math.sqrt(each))))
    rows = max(4, each // cols)
    g = dome(cols, rows)
    return [g] * parts


def scaled(vb, radius, height):
    b = bytearray(vb)
    struct.pack_into("<3f", b, 0x60, -radius, -radius, 0.0)
    struct.pack_into("<3f", b, 0x70, 2 * radius / Q24, 2 * radius / Q24, height / 65535)
    return bytes(b)


class Page:
    """A system page laid out front to back; offsets 16-aligned."""

    def __init__(self):
        self.b = bytearray(0x100)
        self.b[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x2b)

    def alloc(self, n, align=16):
        at = (len(self.b) + align - 1) & ~(align - 1)
        self.b += bytes(at + n - len(self.b))
        return at


def gput(gfx, data, align=16):
    gfx += bytes((-len(gfx)) % align)
    at = len(gfx)
    gfx += data
    return at


def world_drawable(name, parts, shaders, embedded=None, hashes=None):
    """A drawable, or with several `parts` a dictionary of them (child name
    hashes in `hashes`), sharing one shader group. A part is a list of
    (vertex blob, index buffer, shader index); a shader a list of
    (parameter hash, ("stream", texture hash) or ("embedded",)); `embedded`
    is (dxgi, width, height, mips, bytes) of the dictionary's one texture."""
    s = Page()
    gfx = bytearray()
    sg = s.alloc(0x20)
    etp = None
    if embedded:
        d = s.alloc(0x40)
        arr = s.alloc(8)
        etp = s.alloc(0x80)
        tname = s.alloc(0x40)
        s.b[tname:tname + 12] = b"embedded_dif"
        u64(s.b, d + 0x30, sp(arr)); u16(s.b, d + 0x38, 1); u64(s.b, arr, sp(etp))
        u64(s.b, etp + 0x30, sp(tname))
        dxgi, w, h, mips, _ = embedded
        u16(s.b, etp + 0x38, w); u16(s.b, etp + 0x3a, h)
        s.b[etp + 0x3f] = dxgi
        s.b[etp + 0x40] = 1
        s.b[etp + 0x42] = mips
        u64(s.b, sg + 8, sp(d))
    shader_ptrs = []
    for k, params in enumerate(shaders):
        sh = s.alloc(0x40)
        pars = s.alloc(8 + 8 * len(params))
        slots = s.alloc(8 * len(params))
        u32(s.b, sh, 0x2e4f1a6c + k); s.b[sh + 4:sh + 8] = b"atem"
        u64(s.b, sh + 0x10, sp(slots)); u64(s.b, sh + 0x20, sp(pars))
        s.b[pars + 1] = len(params)
        for j, (param, tex) in enumerate(params):
            u32(s.b, pars + 8 + 8 * j, param); u32(s.b, pars + 12 + 8 * j, 4 * j)
            if tex[0] == "stream":
                tp = s.alloc(0x40)
                ref = s.alloc(0x20)
                u64(s.b, tp + 0x10, 0x980); u64(s.b, tp + 0x30, sp(ref))
                u64(s.b, ref + 8, tex[1]); u32(s.b, ref + 0x10, 6)
            else:
                tp = etp
            u64(s.b, slots + 8 * j, sp(tp))
        shader_ptrs.append(sh)
    array_at = s.alloc(8 * len(shader_ptrs))
    for k, sh in enumerate(shader_ptrs):
        u64(s.b, array_at + 8 * k, sp(sh))
    u64(s.b, sg + 0x10, sp(array_at)); u16(s.b, sg + 0x18, len(shader_ptrs))

    drawables = []
    for part in parts:
        geos = []
        for vb, ib, _ in part:
            vbs, ibs, holder, geo = s.alloc(0x20), s.alloc(0x20), s.alloc(0x10), s.alloc(0x50)
            for st, data, kind in ((vbs, vb, 8), (ibs, ib, 9)):
                u32(s.b, st + 8, len(data) // 4); u16(s.b, st + 0x0c, 4); u16(s.b, st + 0x0e, kind)
                u64(s.b, st + 0x18, gp(gput(gfx, data)))
            u64(s.b, holder, sp(ibs)); u64(s.b, geo + 8, sp(vbs)); u64(s.b, geo + 0x40, sp(holder))
            geos.append(geo)
        g_arr, si_arr, model, models, coll, dr = (s.alloc(8 * len(geos)), s.alloc(2 * len(geos)), s.alloc(0x30),
                                                  s.alloc(8), s.alloc(0x10), s.alloc(0x70))
        for k, (geo, (_, _, si)) in enumerate(zip(geos, part)):
            u64(s.b, g_arr + 8 * k, sp(geo)); u16(s.b, si_arr + 2 * k, si)
        u64(s.b, model + 8, sp(g_arr)); u16(s.b, model + 0x10, len(geos)); u16(s.b, model + 0x12, len(geos))
        u64(s.b, model + 0x20, sp(si_arr))
        u64(s.b, models, sp(model)); u64(s.b, coll, sp(models)); u16(s.b, coll + 8, 1)
        u64(s.b, dr + 0x10, sp(sg)); u64(s.b, dr + 0x50, sp(coll))
        drawables.append(dr)
    if hashes:
        n = len(drawables)
        ha, it = s.alloc(4 * n), s.alloc(8 * n)
        for k, (h, dr) in enumerate(zip(hashes, drawables)):
            u32(s.b, ha + 4 * k, h); u64(s.b, it + 8 * k, sp(dr))
        u64(s.b, 0x20, sp(ha)); u16(s.b, 0x28, n); u16(s.b, 0x2a, n)
        u64(s.b, 0x30, sp(it)); u16(s.b, 0x38, n); u16(s.b, 0x3a, n)
    if embedded:
        u64(s.b, etp + 0x18, gp(gput(gfx, embedded[4], 256)))
    tag = name.encode() + b".#dr"
    at = s.alloc(0x100)
    s.b[at + 8:at + 8 + len(tag)] = tag
    return resource_streams(bytes(s.b), bytes(gfx))


def entity_bytes(ents):
    """Entities as the 0x90-byte records parse_placement reads: dicts with
    archetype, pos, yaw, parent (index or -1), lod, child_lod, level."""
    out = bytearray(len(ents) * 0x90)
    for i, e in enumerate(ents):
        b = i * 0x90
        u64(out, b + 0x08, e["guid"])
        struct.pack_into("<4f", out, b + 0x10, 0.0, 0.0, math.sin(e["yaw"] / 2), math.cos(e["yaw"] / 2))
        struct.pack_into("<3fI", out, b + 0x38, *e["pos"], e["archetype"])
        struct.pack_into("<ff", out, b + 0x54, 1.0, 1.0)
        u32(out, b + 0x5c, 0xffff0000 | e["parent"] if e["parent"] >= 0 else 0xffffffff)
        struct.pack_into("<ff", out, b + 0x60, e["lod"], e.get("child_lod", 0.0))
        out[b + 0x7e] = e["level"]
    return bytes(out)


def block_page(ents, name, parents=(), rooms=0):
    """A map block: its entities, its name and parent blocks, and for an interior its rooms."""
    fields = [(0xce501483, entity_bytes(ents))]
    blk = bytearray(0x40)
    u64(blk, 0x10, joaat(name)); u32(blk, 0x18, len(parents))
    fields.append((0xd3593fa6, bytes(blk)))
    if parents:
        fields.append((0x0000004f, b"".join(struct.pack("<Q", joaat(p)) for p in parents)))
    if rooms:
        r = bytearray(rooms * 0x70)
        for k in range(rooms):
            u32(r, k * 0x70, joaat("%s_room%d" % (name, k)))
        fields.append((0x0b1811f1, bytes(r)))
        fields.append((0x00000033, bytes(rooms * 0x40)))
    return resource_streams(field_page(fields))


def archetype_page(archs):
    recs = bytearray(len(archs) * 0xb8)
    for k, a in enumerate(archs):
        f32(recs, k * 0xb8 + 0x38, a["lod"])
        f32(recs, k * 0xb8 + 0x64, a["radius"])
        u32(recs, k * 0xb8 + 0x74, joaat(a["name"]))
    return resource_streams(field_page([(0x82d6fc83, bytes(recs))]))


def ground(x, y):
    return 40 + 30 * math.sin(x / 700) + 20 * math.cos(y / 520) + 8 * math.sin((x + y) / 190)


def world_game(game, seed=7):
    """The world benchmark's game: see the comment above."""
    rng = random.Random(seed)
    os.makedirs(game, exist_ok=True)
    pool = Pool(rng, 16 << 20)

    def zipf(n, a=0.8):
        return list(__import__("itertools").accumulate(1 / (i + 1) ** a for i in range(n)))

    def side(weights):
        return rng.choices([256, 512, 1024, 2048], weights)[0]

    def full_mips(w, h):
        return max(w, h).bit_length()

    def tex_specs(n, formats, fweights, sweights):
        out = []
        for _ in range(n):
            w = side(sweights)
            h = w if rng.random() < 0.8 else w // 2
            out.append((rng.getrandbits(64), rng.choices(formats, fweights)[0], w, h, full_mips(w, h)))
        return out

    diffuse = tex_specs(400, [71, 77, 98], [45, 20, 35], [30, 40, 22, 8])
    normal = tex_specs(200, [83], [1], [40, 45, 15, 0])
    atlas = tex_specs(120, [71, 98], [60, 40], [0, 35, 45, 20])
    diffuse_w, normal_w, atlas_w = zipf(len(diffuse)), zipf(len(normal)), zipf(len(atlas), 0.5)

    embedded = []
    for _ in range(60):
        dxgi = rng.choice([71, 77, 98])
        w = rng.choice([128, 256, 256, 512])
        mips = full_mips(w, w)
        bd, bpe = FORMATS[dxgi]
        embedded.append((dxgi, w, w, mips, pool.take(layout_total("S4K", w // bd, w // bd, mips, bpe))))

    templates = {}
    for cls, ((lo, hi), _, _) in CLASSES.items():
        templates[cls] = [mesh_template(int(math.exp(rng.uniform(math.log(lo), math.log(hi))))) for _ in range(10)]

    def archetype(name, cls):
        _, (r0, r1), (l0, l1) = CLASSES[cls]
        lod_class = cls not in ("small", "mid", "large")
        a = {"name": name, "cls": cls, "radius": rng.uniform(r0, r1), "lod": rng.uniform(l0, l1),
             "mesh": rng.choice(templates[cls])}
        a["height"] = a["radius"] * (0.15 if lod_class else rng.uniform(0.6, 1.6))
        if lod_class:
            a["shaders"] = [[(DIFFUSE, ("stream", rng.choices(atlas, cum_weights=atlas_w)[0][0]))]]
            a["embedded"] = None
        else:
            a["embedded"] = rng.choice(embedded) if rng.random() < 0.2 else None
            dif = ("embedded",) if a["embedded"] else ("stream", rng.choices(diffuse, cum_weights=diffuse_w)[0][0])
            first = [(DIFFUSE, dif)]
            if rng.random() < 0.6:
                first.append((BUMP, ("stream", rng.choices(normal, cum_weights=normal_w)[0][0])))
            a["shaders"] = [first]
            if len(a["mesh"]) > 1 or rng.random() < 0.3:
                a["shaders"].append([(DIFFUSE, ("stream", rng.choices(diffuse, cum_weights=diffuse_w)[0][0]))])
        return a

    def parts_of(a):
        n = len(a["shaders"])
        return [(scaled(vb, a["radius"], a["height"]), ib, k % n) for k, (vb, ib) in enumerate(a["mesh"])]

    def write_drawables(ar, archs, dict_share=0.0):
        """Each archetype as a drawable; a share of them in dictionaries of 4 to 8."""
        k = 0
        while k < len(archs):
            if rng.random() < dict_share:
                group = archs[k:k + rng.randint(4, 8)]
                first = group[0]
                parts = [[(scaled(vb, a["radius"], a["height"]), ib, 0) for vb, ib in a["mesh"]] for a in group]
                ar.add(world_drawable(first["name"] + "_dict", parts, first["shaders"][:1], first["embedded"],
                                      [joaat(a["name"]) for a in group]))
                k += len(group)
            else:
                a = archs[k]
                ar.add(world_drawable(a["name"], [parts_of(a)], a["shaders"], a["embedded"]))
                k += 1

    words = ["bench", "crate", "barrel", "lamp", "fence", "rock", "bush", "sign", "pipe", "bin", "box", "rail", "pole",
             "cone", "tyre", "planter", "kiosk", "awning", "hydrant", "meter", "chair", "table", "skip", "pallet"]
    props = []
    for i in range(800):
        props.append(archetype("%s%s_%s_%03d" % (rng.choice(["prop_", "prop_", "v_", "p_"]), rng.choice(words),
                                                 rng.choice(words), i), "small" if rng.random() < 0.7 else "mid"))
    prop_w = zipf(len(props))
    base = os.path.join(game, "x64", "levels", "gta")
    for k in range(4):
        os.makedirs(os.path.join(base, "props"), exist_ok=True)
        ar = Archive(os.path.join(base, "props", "props_%d.rpf" % k), rng, toc_end=0x1000)
        mine = props[k * 200:(k + 1) * 200]
        write_drawables(ar, mine, 0.1)
        ar.add(archetype_page(mine))
        ar.close()

    def ent(a, pos, level, parent=-1, child_lod=0.0):
        return {"archetype": joaat(a["name"]), "pos": pos, "yaw": rng.uniform(0, 2 * math.pi), "parent": parent,
                "lod": a["lod"], "child_lod": child_lod, "level": level, "guid": rng.getrandbits(64)}

    def centre(x, y):
        return (x, y, ground(x, y))

    slod1_names = {}
    per_side = int(REGION / HD_CELL)
    quads = 2
    hd_per_quad = per_side // quads
    slod_archs = []
    slod2_ents = []
    for ri, code in enumerate(REGION_CODES):
        rx0 = -WORLD_SIZE / 2 + (ri % 4) * REGION
        ry0 = -WORLD_SIZE / 2 + (ri // 4) * REGION
        name = "%s_%02d" % (code, ri)
        kinds = ["build", "detail", "props", "roads", "struct", "ground"]
        own = [archetype("%s_%s_%02d" % (name, rng.choice(kinds), i),
                         rng.choices(["small", "mid", "large"], [25, 40, 35])[0]) for i in range(90)]
        own_w = zipf(len(own), 0.6)
        lods, ymaps = [], []
        slod1 = [archetype("slod1_%s_%d" % (name, q), "slod1") for q in range(quads * quads)]
        slod_archs += slod1
        slod1_block = "%s_slod1" % name
        slod1_ents = []
        for qx in range(quads):
            for qy in range(quads):
                q = qx * quads + qy
                lod_block = "%s_lod_%d" % (name, q)
                lod_ents = []
                qcx = rx0 + (qx + 0.5) * REGION / quads
                qcy = ry0 + (qy + 0.5) * REGION / quads
                slod1_ents.append(ent(slod1[q], centre(qcx, qcy), LEVEL["slod1"], ri, 1600.0))
                for hx in range(hd_per_quad):
                    for hy in range(hd_per_quad):
                        x0 = rx0 + (qx * hd_per_quad + hx) * HD_CELL
                        y0 = ry0 + (qy * hd_per_quad + hy) * HD_CELL
                        la = archetype("%s_lod_%03d" % (name, len(lods)), "lod")
                        lods.append(la)
                        parent = len(lod_ents)
                        lod_ents.append(ent(la, centre(x0 + HD_CELL / 2, y0 + HD_CELL / 2), LEVEL["lod"], q, 300.0))
                        hd = []
                        for _ in range(max(4, int(rng.gauss(18, 8)))):
                            a = rng.choices(own, cum_weights=own_w)[0] if rng.random() < 0.55 else \
                                rng.choices(props, cum_weights=prop_w)[0]
                            x, y = x0 + rng.uniform(0, HD_CELL), y0 + rng.uniform(0, HD_CELL)
                            linked = a["cls"] != "small" or rng.random() < 0.3
                            hd.append(ent(a, (x, y, ground(x, y)), LEVEL["hd"] if linked else LEVEL["orphan"],
                                          parent if linked else -1))
                        ymaps.append(block_page(hd, "%s_hd_%d_%d_%d" % (name, q, hx, hy), [lod_block]))
                ymaps.append(block_page(lod_ents, lod_block, [slod1_block]))
        ymaps.append(block_page(slod1_ents, slod1_block, ["slod2_map"]))
        slod2 = archetype("slod2_%s" % name, "slod2")
        slod_archs.append(slod2)
        slod2_ents.append(ent(slod2, centre(rx0 + REGION / 2, ry0 + REGION / 2), LEVEL["slod2"],
                              (ri % 4) // 2 + 2 * ((ri // 4) // 2), 3200.0))
        ar = Archive(os.path.join(base, "%s.rpf" % name), rng, toc_end=0x1000)
        write_drawables(ar, own)
        write_drawables(ar, lods)
        for y in ymaps:
            ar.add(y)
        ar.add(archetype_page(own + lods))
        ar.close()

    slod3_ents = []
    for q in range(4):
        a = archetype("slod3_map_%d" % q, "slod3")
        slod_archs.append(a)
        x = -WORLD_SIZE / 4 + (q % 2) * WORLD_SIZE / 2
        y = -WORLD_SIZE / 4 + (q // 2) * WORLD_SIZE / 2
        slod3_ents.append(ent(a, centre(x, y), LEVEL["slod3"], -1, 6000.0))
    ar = Archive(os.path.join(base, "lods.rpf"), rng, toc_end=0x1000)
    write_drawables(ar, slod_archs)
    ar.add(block_page(slod2_ents, "slod2_map", ["slod3_map"]))
    ar.add(block_page(slod3_ents, "slod3_map"))
    ar.add(archetype_page(slod_archs))
    ar.close()

    ar = Archive(os.path.join(base, "interiors.rpf"), rng, toc_end=0x1000)
    inner = [archetype("int_%s_%02d" % (rng.choice(words), i), "small") for i in range(40)]
    write_drawables(ar, inner)
    for i in range(24):
        cx, cy = rng.uniform(-2800, 2800), rng.uniform(-2800, 2800)
        ents = []
        for _ in range(rng.randint(40, 150)):
            a = rng.choice(inner) if rng.random() < 0.5 else rng.choices(props, cum_weights=prop_w)[0]
            x, y = cx + rng.uniform(-20, 20), cy + rng.uniform(-20, 20)
            ents.append(ent(a, (x, y, ground(cx, cy) + rng.uniform(0, 9)), LEVEL["orphan"]))
        ar.add(block_page(ents, "int_%s_%02d_milo" % (rng.choice(words), i), rooms=rng.randint(3, 8)))
    ar.add(archetype_page(inner))
    ar.close()

    tdir = os.path.join(game, "textures")
    os.makedirs(tdir, exist_ok=True)
    stores = [("diffuse_%d" % k, diffuse[k::5]) for k in range(5)] + [("normal", normal), ("lod_atlas", atlas)]
    for name, specs in stores:
        open(os.path.join(tdir, name + ".ttpf"), "wb").write(
            ttpf_store(rng, 0, pixels=pool.take, level=1, codecs=[0x00, 0x01, 0x01], specs=specs))


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "small" and len(sys.argv) == 4:
        small(sys.argv[2], sys.argv[3])
    elif mode == "random" and len(sys.argv) in (4, 5):
        random_game(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]) if len(sys.argv) == 5 else 1)
    elif mode == "bench" and len(sys.argv) == 4:
        bench_game(sys.argv[2], float(sys.argv[3]))
    elif mode == "world" and len(sys.argv) in (3, 4):
        world_game(sys.argv[2], int(sys.argv[3]) if len(sys.argv) == 4 else 7)
    else:
        sys.exit(__doc__)
