#!/usr/bin/env python3
"""A synthetic map for timing World streaming: HD map blocks over a 3.2 km
square, LOD/SLOD blocks above them, ~1500 archetypes whose drawables have
game-like vertex counts (100 to 15000 per geometry, 1-4 geometries, one
shader each) and streamed BC textures from TTPF stores, plus archetype
definitions with bounding radii. Not game data: every byte is made here.

  python3 -I tools/bench/stream_world.py OUT [SEED]
"""

import importlib.util
import os
import random
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("fixture", os.path.expanduser(
    "~/projects/crabforge/CrabForge/cli/fixture.py"))
fx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fx)

u16, u32, u64, f32, sp, gp, joaat = fx.u16, fx.u32, fx.u64, fx.f32, fx.sp, fx.gp, fx.joaat

DIFFUSE = 0xc8e8c282
NORMAL = 0x1e77bf4c
STREAMED_REF = 0x980
CELL = 200.0
CELLS = 16


class Page:
    """A system page laid out front to back."""

    def __init__(self, size=0x100):
        self.b = bytearray(size)
        self.b[0x10:0x18] = b"0DRP" + struct.pack("<I", 0x2b)

    def alloc(self, n, align=16):
        at = (len(self.b) + align - 1) // align * align
        self.b += bytes(at - len(self.b) + n)
        return at


def grid_mesh(w, h, radius):
    """A w x h vertex sheet (float positions, normals, uvs, colours) and its
    meshlet index buffer: one meshlet per row pair, remap = identity."""
    v = w * h
    pos = bytearray()
    for j in range(h):
        for i in range(w):
            x = (i / (w - 1) - 0.5) * radius * 1.4
            y = (j / (h - 1) - 0.5) * radius * 1.4
            z = radius * 0.2 * (((i * 7 + j * 3) % 11) / 11.0)
            pos += struct.pack("<3f", x, y, z)
    a1 = 0x60 + len(pos)
    a2 = a1 + 4 * v
    a3 = a2 + 8 * v
    total = a3 + 4 * v
    blob = bytearray(total)
    u32(blob, 0, 0x3063)
    u32(blob, 4, ((a3 // 2) << 8) | 0x26)
    u32(blob, 8, ((a1 // 2) << 8) | 0x21)
    u32(blob, 12, ((a2 // 2) << 8) | 0x42)
    blob[0x60:0x60 + len(pos)] = pos
    up = struct.pack("<I", 0x80000000 | 511 | (511 << 10))
    blob[a1:a2] = up * v
    uvs = bytearray()
    for j in range(h):
        for i in range(w):
            uvs += struct.pack("<2f", i / 8.0, j / 8.0)
    blob[a2:a3] = uvs
    blob[a3:total] = b"\xff\xff\xff\xff" * v
    tris = []
    for j in range(h - 1):
        for i in range(w - 1):
            a, b, c, d = i, i + 1, w + i, w + i + 1
            tris.append((j, a, c, b))
            tris.append((j, b, c, d))
    n = h - 1
    ib = bytearray(0x0c + 16 * n + 4 * len(tris) + 2 * v)
    u16(ib, 0, n)
    u16(ib, 4, len(tris))
    u16(ib, 8, v)
    for ml in range(n):
        u16(ib, 0x10 + 16 * ml, ml * w)
    t0 = 0x0c + 16 * n
    for k, (ml, a, b, c) in enumerate(tris):
        u32(ib, t0 + 4 * k, a | b << 7 | c << 14 | ml << 21)
    r0 = t0 + 4 * len(tris)
    for k in range(v):
        u16(ib, r0 + 2 * k, k)
    pad = (-len(blob)) % 16
    return bytes(blob) + bytes(pad), bytes(ib) + bytes((-len(ib)) % 16)


TEMPLATES = {}


def template(w, h):
    if (w, h) not in TEMPLATES:
        TEMPLATES[(w, h)] = grid_mesh(w, h, 10.0)
    return TEMPLATES[(w, h)]


def add_drawable(page, gfx, geoms):
    """One drawable struct in `page`: geometries [(w, h, diffuse, normal)],
    each with its own shader. Returns the drawable struct offset."""
    shaders = []
    records = []
    for (w, h, diffuse, normal) in geoms:
        blob, ib = template(w, h)
        vb_at = len(gfx)
        gfx += blob
        ib_at = len(gfx)
        gfx += ib
        vbs = page.alloc(0x20)
        u32(page.b, vbs + 8, len(blob) // 4); u16(page.b, vbs + 0xc, 4); u16(page.b, vbs + 0xe, 8)
        u64(page.b, vbs + 0x18, gp(vb_at))
        ibs = page.alloc(0x20)
        u32(page.b, ibs + 8, len(ib) // 4); u16(page.b, ibs + 0xc, 4); u16(page.b, ibs + 0xe, 9)
        u64(page.b, ibs + 0x18, gp(ib_at))
        geo = page.alloc(0x50)              # geometry struct; its record is +8
        holder = page.alloc(0x10)
        u64(page.b, geo + 8, sp(vbs))
        u64(page.b, geo + 8 + 0x38, sp(holder))
        u64(page.b, holder, sp(ibs))
        records.append(geo)
        params = [(DIFFUSE, diffuse)] + ([(NORMAL, normal)] if normal else [])
        sh = page.alloc(0x40)
        u32(page.b, sh, 0x12345678)
        page.b[sh + 4:sh + 8] = b"atem"
        slots = page.alloc(8 * 2 * len(params))
        pars = page.alloc(8 + 8 * len(params))
        page.b[pars + 1] = len(params)
        for k, (name, hsh) in enumerate(params):
            u32(page.b, pars + 8 + 8 * k, name)
            u32(page.b, pars + 12 + 8 * k, 4 * k)
            tp = page.alloc(0x40)
            ref = page.alloc(0x20)
            u64(page.b, tp + 0x10, STREAMED_REF)
            u64(page.b, tp + 0x30, sp(ref))
            u64(page.b, ref + 8, hsh)
            u32(page.b, ref + 0x10, 6)
            u64(page.b, slots + 8 * k, sp(tp))
        u64(page.b, sh + 0x10, sp(slots))
        u64(page.b, sh + 0x20, sp(pars))
        shaders.append(sh)
    arr = page.alloc(8 * len(shaders))
    for k, sh in enumerate(shaders):
        u64(page.b, arr + 8 * k, sp(sh))
    sg = page.alloc(0x20)
    u64(page.b, sg + 0x10, sp(arr)); u16(page.b, sg + 0x18, len(shaders))
    geo_arr = page.alloc(8 * len(records))
    for k, g in enumerate(records):
        u64(page.b, geo_arr + 8 * k, sp(g))
    idx = page.alloc(2 * len(records))
    for k in range(len(records)):
        u16(page.b, idx + 2 * k, k)
    model = page.alloc(0x30)
    u64(page.b, model + 8, sp(geo_arr)); u16(page.b, model + 0x10, len(records)); u16(page.b, model + 0x12, len(records))
    u64(page.b, model + 0x20, sp(idx))
    models = page.alloc(8)
    u64(page.b, models, sp(model))
    coll = page.alloc(0x10)
    u64(page.b, coll, sp(models)); u16(page.b, coll + 8, 1)
    d = page.alloc(0x80)
    u64(page.b, d + 0x10, sp(sg))
    u64(page.b, d + 0x50, sp(coll))
    return d


def finish(page, name):
    tag = name.encode() + b".#dr"
    at = page.alloc(len(tag) + 16)
    page.b[at:at + len(tag)] = tag
    page.alloc(0x40)
    return bytes(page.b)


def drawable_resource(name, geoms):
    page = Page()
    gfx = bytearray()
    add_drawable(page, gfx, geoms)
    return fx.resource_streams(finish(page, name), bytes(gfx))


def dictionary_resource(name, children):
    """children: [(hash, geoms)]"""
    page = Page(0x100)
    n = len(children)
    hashes = page.alloc(4 * n)
    items = page.alloc(8 * n)
    gfx = bytearray()
    for k, (h, geoms) in enumerate(children):
        d = add_drawable(page, gfx, geoms)
        u32(page.b, hashes + 4 * k, h)
        u64(page.b, items + 8 * k, sp(d))
    u64(page.b, 0x20, sp(hashes)); u16(page.b, 0x28, n); u16(page.b, 0x2a, n)
    u64(page.b, 0x30, sp(items)); u16(page.b, 0x38, n); u16(page.b, 0x3a, n)
    return fx.resource_streams(finish(page, name), bytes(gfx))


def store_with_hashes(rng, count, side, formats):
    data = fx.ttpf_store(rng, count, big=True, formats=formats, side=side, codecs=[0x00, 0x01])
    at = data.index(b"ETPF")
    n = struct.unpack_from("<I", data, at + 8)[0]
    h0 = at + 16 + 16 * n
    return data, [struct.unpack_from("<Q", data, h0 + 8 * k)[0] for k in range(n)]


def entities_page(ents):
    """ents: [(archetype, x, y, z, level, lod_distance)]"""
    b = bytearray(len(ents) * 0x90)
    for i, (arch, x, y, z, level, lod) in enumerate(ents):
        o = i * 0x90
        u64(b, o + 0x08, (i * 2654435761) & 0xffffffffffffffff)
        struct.pack_into("<4f", b, o + 0x10, 0.0, 0.0, 0.0, 1.0)
        struct.pack_into("<3f", b, o + 0x38, x, y, z)
        u32(b, o + 0x44, arch)
        struct.pack_into("<ff", b, o + 0x54, 1.0, 1.0)
        u32(b, o + 0x5c, 0xffffffff)
        struct.pack_into("<f", b, o + 0x60, lod)
        b[o + 0x7e] = level
    return fx.resource_streams(fx.field_page([(0xce501483, bytes(b))]))


def defs_page(defs):
    """defs: [(name, radius, lod_distance)]"""
    recs = bytearray(len(defs) * 0xb8)
    for k, (n, radius, lod) in enumerate(defs):
        f32(recs, k * 0xb8 + 0x38, lod)
        f32(recs, k * 0xb8 + 0x64, radius)
        u32(recs, k * 0xb8 + 0x74, joaat(n))
    return fx.resource_streams(fx.field_page([(0x82d6fc83, bytes(recs))]))


def main():
    out = sys.argv[1]
    rng = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 7)
    os.makedirs(os.path.join(out, "x64", "levels"), exist_ok=True)
    os.makedirs(os.path.join(out, "textures"), exist_ok=True)

    # Textures: colour (BC1/BC3/BC7) and normal (BC5) maps of game sizes.
    colour, normal = [], []
    for k, (count, side, fmts, pool) in enumerate([(300, 256, [71, 77, 98], colour), (300, 512, [71, 98], colour),
                                                    (80, 1024, [71, 98], colour), (200, 128, [71, 77], colour),
                                                    (150, 512, [83], normal)]):
        data, hashes = store_with_hashes(rng, count, side, fmts)
        open(os.path.join(out, "textures", "world_%d.ttpf" % k), "wb").write(data)
        pool += hashes

    def zipf_pick(pool):
        # Skewed to the front: a few models and textures are used everywhere.
        return pool[min(len(pool) - 1, int(len(pool) * rng.random() ** 2.5))]

    def geoms_for(kind):
        sizes = {"small": [(10, 10), (20, 15), (30, 30)], "medium": [(40, 50), (50, 80)],
                 "large": [(60, 150), (60, 250)], "lod": [(30, 40), (50, 60)], "slod": [(40, 40), (60, 100)]}[kind]
        n = {"small": rng.randint(1, 2), "medium": rng.randint(1, 2), "large": rng.randint(1, 3),
             "lod": rng.randint(1, 2), "slod": rng.randint(1, 2)}[kind]
        out = []
        for _ in range(n):
            w, h = rng.choice(sizes)
            out.append((w, h, zipf_pick(colour), zipf_pick(normal) if rng.random() < 0.4 else 0))
        return out

    # HD archetypes, one drawable each, spread over 8 archives.
    hd = []
    defs = []
    for i in range(1200):
        r = rng.random()
        kind = "small" if r < 0.7 else "medium" if r < 0.92 else "large"
        radius = {"small": rng.uniform(0.5, 4.9), "medium": rng.uniform(5, 14.9), "large": rng.uniform(15, 60)}[kind]
        name = "prop_%s_%04d" % (kind, i)
        hd.append((name, kind))
        defs.append((name, radius, rng.uniform(50, 200)))
    lods = ["lod_block_%03d" % i for i in range(160)]
    slods = {lvl: ["slod%d_block_%03d" % (lvl, i) for i in range(n)] for lvl, n in [(1, 40), (2, 12), (3, 4)]}
    for n in lods:
        defs.append((n, rng.uniform(80, 200), 700.0))
    for lvl, names in slods.items():
        for n in names:
            defs.append((n, rng.uniform(300, 900), [0, 1500.0, 3000.0, 8000.0][lvl]))

    for a in range(8):
        ar = fx.Archive(os.path.join(out, "x64", "levels", "props_%d.rpf" % a), rng)
        for name, kind in hd[a::8]:
            ar.add(drawable_resource(name, geoms_for(kind)))
        ar.close()
    ar = fx.Archive(os.path.join(out, "x64", "levels", "lods.rpf"), rng)
    for k in range(0, len(lods), 10):
        ar.add(dictionary_resource("lodlib_%02d" % (k // 10), [(joaat(n), geoms_for("lod")) for n in lods[k:k + 10]]))
    for lvl, names in slods.items():
        for k in range(0, len(names), 8):
            ar.add(dictionary_resource("slodlib%d_%02d" % (lvl, k // 8),
                                       [(joaat(n), geoms_for("slod")) for n in names[k:k + 8]]))
    ar.add(defs_page(defs))
    ar.close()

    # Map blocks: two HD blocks per 200 m cell, Zipf over archetypes; LOD
    # blocks per 400 m, SLOD1 per 800 m, SLOD2 per 1600 m, SLOD3 one.
    hd_hashes = [joaat(n) for n, _ in hd]
    rng.shuffle(hd_hashes)
    total = 0
    ar = fx.Archive(os.path.join(out, "x64", "levels", "maps.rpf"), rng)
    for cy in range(CELLS):
        for cx in range(CELLS):
            for b in range(2):
                n = rng.randint(120, 350)
                ox, oy = (cx + 0.5) * CELL, (cy + 0.5) * CELL
                ents = [(zipf_pick(hd_hashes), ox + rng.uniform(-140, 140), oy + rng.uniform(-140, 140),
                         rng.uniform(0, 30), 0, 0.0) for _ in range(n)]
                total += n
                ar.add(entities_page(ents))
    for level, step, names in [(1, 2, lods), (2, 4, slods[1]), (3, 8, slods[2]), (4, 16, slods[3])]:
        for cy in range(0, CELLS, step):
            for cx in range(0, CELLS, step):
                size = step * CELL
                ents = [(joaat(rng.choice(names)), cx * CELL + rng.uniform(0, size), cy * CELL + rng.uniform(0, size),
                         10.0, level, 0.0) for _ in range(rng.randint(15, 40))]
                ar.add(entities_page(ents))
    ar.close()
    print("entities", total, "archetypes", len(hd), "colour textures", len(colour), "normal", len(normal))


main()
