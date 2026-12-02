// Decoded meshes, kept the way a GPU wants them: one MeshSet owns flat
// vertex and index arrays shared by all its meshes, and each Mesh is a
// fixed-size record of ranges into them plus its material. A C#
// List<DecodedMesh> is one MeshSet; several models share one set and tell
// themselves apart by `group`.

import std;
import vec;
import math;
import dictionary;
import core.bytes;
import core.ttpf.format;
import core.ttpf.decoder;
import core.model.mesh_blob;
namespace model;

enum MaterialPass { Opaque, Alpha, Decal, Cutout }

// A decoded texture: rgba bytes in MeshSet.pixels[first..first + bytes].
// With chain_levels > 0 the texture's own mips in `format` (one the GPU
// takes as it is) follow them, chain_of(s, t); level 0 is the same image.
struct Texture {
    width: u32,
    height: u32,
    mip: u32,
    key: u64,
    first: i64,
    bytes: i64,
    format: ttpf::TtpfFormat = ttpf::TtpfFormat.Rgba8,
    chain_levels: i64 = 0,
}

// A tint palette: rgba texels in MeshSet.palette_rgba[first..first + 4 * width].
struct TintPalette { width: i64, row_length: i64, rows: i64, first: i64 }

struct TexParam { param: u32, hash: u64 }

struct Mesh {
    group: i64 = 0,
    vertex_buffer: i64 = -1,            // the resource's buffer struct it came from, in find_buffers order
    first_vertex: i64 = 0,
    vertex_count: i64 = 0,
    first_index: i64 = 0,
    index_count: i64 = 0,
    has_normals: bool = false,          // normals[first_vertex..] is valid
    uv_slots: u32[..4] = [],            // stream slot of each uv set
    uv_first: i64[..4] = [],            // uv set k is uvs[uv_first[k]..][..vertex_count]
    color_first: i64 = -1,              // rgba bytes in colors, 4 per vertex
    flipped: i64 = 0,
    dropped: i64 = 0,
    rebuilt_normals: i64 = 0,
    axis_order: i64[3] = [0, 1, 2],
    hashes_first: i64 = 0,              // every streamed texture hash the shader names
    hashes_count: i64 = 0,
    has_texture_hash: bool = false,
    texture_hash: u64 = 0,
    texture: i64 = -1,                  // index into MeshSet.textures
    texture_cutout: bool = false,
    texture_name: u8[..128] = "",
    normal_map: i64 = -1,
    has_normal_hash: bool = false,
    normal_hash: u64 = 0,
    has_terrain_material: bool = false,
    terrain_mask_hash: u64 = 0,
    terrain_layer_hashes: u64[..4] = [],
    shader: u32 = 0,
    texture_fallback: bool = false,
    params_first: i64 = 0,
    params_count: i64 = 0,
    has_terrain: bool = false,
    terrain_mask: i64 = -1,             // texture index
    terrain_layers: i64[..4] = [],      // texture index per layer hash, -1 if missing
    terrain_uv: i64 = -1,               // uv set index for the layers, -1 for none
    tint: i64 = -1,                     // index into MeshSet.palettes
    pass: MaterialPass = MaterialPass.Opaque,
}

root struct MeshSet {
    meshes: Mesh[>..] = [],
    positions: float3[>..] = [],
    normals: float3[>..] = [],          // parallel to positions; zero where a mesh has none
    uvs: float2[>..] = [],
    colors: u8[>..] = [],
    indices: u32[>..] = [],             // relative to the mesh's first_vertex
    textures: Texture[>..] = [],
    pixels: u8[>..] = [],
    palettes: TintPalette[>..] = [],
    palette_rgba: u8[>..] = [],
    hashes: u64[>..] = [],
    params: TexParam[>..] = [],
    // Streamed texture hash -> index in textures (-1: undecodable), shared by
    // every extraction into this set so models reuse one copy.
    streamed: dictionary<u64, i64> = dictionary<u64, i64> {},
}

fn is_translucent(m: const Mesh&) -> bool { m.pass == MaterialPass.Alpha || m.pass == MaterialPass.Decal }

fn positions_of(s: const MeshSet&, m: const Mesh&) -> const float3[:] { s.positions[m.first_vertex..m.first_vertex + m.vertex_count] }
fn normals_of(s: const MeshSet&, m: const Mesh&) -> const float3[:] { s.normals[m.first_vertex..m.first_vertex + m.vertex_count] }
fn indices_of(s: const MeshSet&, m: const Mesh&) -> const u32[:] { s.indices[m.first_index..m.first_index + m.index_count] }
fn uv_of(s: const MeshSet&, m: const Mesh&, k: i64) -> const float2[:] { s.uvs[m.uv_first[k]..m.uv_first[k] + m.vertex_count] }
fn hashes_of(s: const MeshSet&, m: const Mesh&) -> const u64[:] { s.hashes[m.hashes_first..m.hashes_first + m.hashes_count] }
fn params_of(s: const MeshSet&, m: const Mesh&) -> const TexParam[:] { s.params[m.params_first..m.params_first + m.params_count] }
fn rgba_of(s: const MeshSet&, t: Texture) -> const u8[:] { s.pixels[t.first..t.first + t.bytes] }

fn chain_bytes(t: Texture) -> i64 {
    var n = 0;
    for k in t.chain_levels { n += ttpf::block_level_bytes(t.format, t.width, t.height, k); }
    return n;
}

fn chain_of(s: const MeshSet&, t: Texture) -> const u8[:] {
    let at = t.first + t.bytes;
    return s.pixels[at..at + chain_bytes(t)];
}

// Appends a decoded texture to the set, with its compressed mips when it has some.
fn push_texture(s: MeshSet&, d: const ttpf::DecodedTexture&, chain: const ttpf::MipChain&) -> i64 {
    var t = Texture { width: d.width, height: d.height, mip: d.mip, key: d.key, first: s.pixels.len, bytes: d.rgba.len };
    s.pixels.append(d.rgba);
    if ttpf::level_count(chain) > 0 && chain.width == d.width && chain.height == d.height {
        t.format = chain.format;
        t.chain_levels = ttpf::level_count(chain);
        s.pixels.append(chain.data);
    }
    s.textures.push(t);
    return s.textures.len - 1;
}

// The mesh's vertex colours (4 bytes each), empty when it has none.
fn colors_of(s: const MeshSet&, m: const Mesh&) -> const u8[:] {
    if m.color_first < 0 { return s.colors[0..0]; }
    return s.colors[m.color_first..m.color_first + 4 * m.vertex_count];
}

// C# KeepVertexAlpha: each vertex's colour alpha, for translucent meshes.
fn vertex_alpha(s: const MeshSet&, m: const Mesh&, out: u8[>..]&) -> bool {
    if !is_translucent(m) || m.color_first < 0 { return false; }
    let c = colors_of(s, m);
    for i in m.vertex_count { out.push(c[4 * i + 3]); }
    return true;
}

// C# KeepTintIndex: each vertex's palette index (blue channel), for tinted meshes.
fn tint_index(s: const MeshSet&, m: const Mesh&, out: u8[>..]&) -> bool {
    if m.tint < 0 || m.color_first < 0 { return false; }
    let c = colors_of(s, m);
    for i in m.vertex_count { out.push(c[4 * i + 2]); }
    return true;
}

let ORDERS: i64[3][6] = [[0, 1, 2], [2, 0, 1], [1, 2, 0], [0, 2, 1], [2, 1, 0], [1, 0, 2]];
let UV_SLOTS: u32[4] = [3, 4, 14, 15];

fn decode_positions(b: const u8[:], h: const MeshBlobHeader&, out: float3[>..]&) {
    let n = h.vertex_count as i64;
    if h.float_positions {
        for i in n {
            let o = 0x60 + 12 * i;
            if o + 12 > b.len { break; }
            out.push(f3at(b, o));
        }
        return;
    }
    let bx = h.position_base;
    let sx = h.position_step;
    for i in n {
        let o = 0x80 + 8 * i;
        if o + 8 > b.len { break; }
        let q = bytes::u64le(b, o);
        let x: f32 = (((q >> 16) & 0xffff) << 8 | (q & 0xff)) * sx.x + bx.x;
        let y: f32 = (((q >> 32) & 0xffff) << 8 | ((q >> 8) & 0xff)) * sx.y + bx.y;
        let z: f32 = (q >> 48) * sx.z + bx.z;
        out.push(float3 { x, y, z });
    }
}

fn octa(w: u32) -> float3 {
    var x = ((w & 1023) as f32) / 1023.0 * 2.0 - 1.0;
    var y = (((w >> 10) & 1023) as f32) / 1023.0 * 2.0 - 1.0;
    let z = 1.0 - abs(x) - abs(y);
    let t = max(-z, 0.0);
    x += if x >= 0.0 { -t } else { t };
    y += if y >= 0.0 { -t } else { t };
    let l = max(sqrt(x * x + y * y + z * z), 1e-12);
    return float3 { x / l, y / l, z / l };
}

// A meshlet index buffer's layout: meshlet, triangle and remap counts, and
// the width of a remap entry.
struct MeshletLayout { meshlets: i64, triangles: i64, remaps: i64, remap_bytes: i64 }

fn meshlet_bytes(l: MeshletLayout) -> i64 { 0x0c + 16 * l.meshlets + 4 * l.triangles + l.remap_bytes * l.remaps }

// The header holds three 32-bit counts. The C# read only their low halves,
// which holds while a geometry stays under 65536 triangles and remaps; big
// ones (the _hi fragments) wrapped and read triangles as remaps. The full
// counts are taken when they fit the buffer, and 32-bit remaps when the
// geometry has more vertices than 16 bits address and the buffer holds them.
fn meshlet_layout(ib: const u8[:], vertex_count: i64) -> MeshletLayout {
    var l = MeshletLayout { meshlets: bytes::u16le(ib, 0), triangles: bytes::u16le(ib, 4), remaps: bytes::u16le(ib, 8), remap_bytes: 2 };
    if ib.len < 12 { return l; }
    let wide = MeshletLayout { meshlets: bytes::u32le(ib, 0), triangles: bytes::u32le(ib, 4), remaps: bytes::u32le(ib, 8), remap_bytes: 2 };
    if meshlet_bytes(wide) <= ib.len { l = wide; }
    if vertex_count > 65536 {
        var four = l;
        four.remap_bytes = 4;
        if meshlet_bytes(four) <= ib.len { l = four; }
    }
    return l;
}

// Appends the meshlet-packed triangle list as vertex indices; returns how
// many triangles were dropped (bad meshlet, remap or vertex, or degenerate).
// A triangle names its meshlet in 11 bits and a meshlet its first remap in
// 16: past 2048 meshlets or 65536 remaps they wrap, and are unwrapped in
// order, as meshlets and their remaps are laid out.
fn decode_meshlets(ib: const u8[:], vertex_count: i64, out: u32[>..]&) -> i64 {
    if ib.len < 10 { return 0; }
    let l = meshlet_layout(ib, vertex_count);
    let n = l.meshlets;
    let ntri = l.triangles;
    let tri0 = 0x0c + 16 * n;
    let rem0 = tri0 + 4 * ntri;
    let nremap = min(l.remaps, max(0, ib.len - rem0) / l.remap_bytes);

    var bases: i64[>..] = [];
    var wraps = 0;
    for k in n {
        if !bytes::fits(ib, 0x10 + 16 * k, 2) { break; }
        let low = bytes::u16le(ib, 0x10 + 16 * k) as i64;
        if nremap > 65536 && k > 0 && low < (bases[k - 1] & 0xffff) { wraps++; }
        bases.push(low + 65536 * wraps);
    }

    var dropped = 0;
    var last_low: i64 = 0;
    var meshlet_wraps = 0;
    for t in ntri {
        if tri0 + 4 * t + 4 > ib.len { break; }
        let w = bytes::u32le(ib, tri0 + 4 * t);
        let low = (w >> 21) as i64;
        if n > 2048 && low < last_low { meshlet_wraps++; }
        last_low = low;
        let ml = low + 2048 * meshlet_wraps;
        if ml >= bases.len { dropped++; continue; }
        let basei = bases[ml];
        var v: u32[3] = [0, 0, 0];
        var ok = true;
        for k in 3 {
            let rr = basei + ((w >> (7 * k)) & 0x7f);
            let at = rem0 + l.remap_bytes * rr;
            if rr >= nremap || !bytes::fits(ib, at, l.remap_bytes) { ok = false; break; }
            let val: i64 = if l.remap_bytes == 4 { bytes::u32le(ib, at) } else { bytes::u16le(ib, at) };
            if val >= vertex_count { ok = false; break; }
            v[k] = val as! u32;
        }
        if ok && v[0] != v[1] && v[1] != v[2] && v[0] != v[2] {
            out.append(v);
        } else {
            dropped++;
        }
    }
    return dropped;
}

fn permute(p: float3, o: i64[3]) -> float3 {
    var r: f32[3] = [0.0, 0.0, 0.0];
    r[o[0]] = p.x;
    r[o[1]] = p.y;
    r[o[2]] = p.z;
    return float3 { r[0], r[1], r[2] };
}

fn face(a: float3, b: float3, c: float3) -> float3 { cross(b - a, c - a) }

// MathF.Round (to even) then a long cast, as x64 .NET does it: out of range
// and NaN become i64.min.
fn round_key(x: f32) -> i64 {
    let d = x as f64;
    if !(d >= -9.2e18 && d <= 9.2e18) { return -9223372036854775808; }
    var r = floor(d);
    let frac = d - r;
    if frac > 0.5 || (frac == 0.5 && fmod_even(r)) { r += 1.0; }
    return r as! i64;
}

fn fmod_even(r: f64) -> bool { r - 2.0 * floor(r / 2.0) != 0.0 }

struct Key3 { x: i64, y: i64, z: i64 }
// Global, so dictionary's plain `hash(key)` call finds it.
fn ::hash(k: model::Key3) -> u64 { hash_combine(hash_combine(hash(k.x), hash(k.y)), hash(k.z)) }
fn key3(p: float3) -> Key3 { Key3 { round_key(p.x * 1e4), round_key(p.y * 1e4), round_key(p.z * 1e4) } }

fn find_section(h: const MeshBlobHeader&, slot: u32) -> Section? {
    for &s in h.sections { if s.slot == slot { return s; } }
    return null;
}

// Decodes one vertex blob and its index buffer onto the end of `s`,
// filling `m`'s geometry fields. The caller decides whether to keep it.
fn decode_mesh(blob: const u8[:], h: const MeshBlobHeader&, ib: const u8[:], s: MeshSet&, m: Mesh&) {
    let base = s.positions.len;
    m.first_vertex = base;
    m.first_index = s.indices.len;
    decode_positions(blob, h, s.positions);
    let v = s.positions.len - base;
    m.vertex_count = v;

    var invalid: i64[>..] = [];
    let ns = find_section(h, 2);
    if ns && ns.format == 0x21 && ns.offset + 4 * v <= blob.len {
        m.has_normals = true;
        for i in v {
            let w = bytes::u32le(blob, ns.offset + 4 * i);
            if w >> 31 == 0 {
                invalid.push(i);
                s.normals.push(float3_0);
            } else {
                s.normals.push(octa(w));
            }
        }
    } else {
        for i in v { s.normals.push(float3_0); }
    }

    for slot in UV_SLOTS {
        let st = find_section(h, slot);
        guard st else { continue; }
        let first = s.uvs.len;
        if st.format == 0x28 && st.offset + 4 * v <= blob.len {
            for i in v {
                let o = st.offset + 4 * i;
                s.uvs.push(float2 { bytes::i16le(blob, o) / 8192.0, bytes::i16le(blob, o + 2) / 8192.0 });
            }
        } else if st.format == 0x42 && st.offset + 8 * v <= blob.len {
            for i in v {
                let o = st.offset + 8 * i;
                s.uvs.push(float2 { bytes::f32le(blob, o), bytes::f32le(blob, o + 4) });
            }
        } else {
            continue;
        }
        m.uv_slots.push(slot);
        m.uv_first.push(first);
    }

    let cs = find_section(h, 1);
    if cs && cs.format == 0x26 && cs.offset + 4 * v <= blob.len {
        m.color_first = s.colors.len;
        s.colors.append(blob[cs.offset..cs.offset + 4 * v]);
    }

    m.dropped = decode_meshlets(ib, v, s.indices);
    m.index_count = s.indices.len - m.first_index;

    let pos = s.positions[base..];
    let nrm = s.normals[base..];
    let idx = s.indices[m.first_index..];

    fn score(o: i64[3]) -> f32 {
        var sum: f32 = 0.0;
        var cnt = 0;
        let step = 1 + idx.len / 3 / 4000;
        var ti = 0;
        while ti + 2 < idx.len {
            let i0 = idx[ti]; let i1 = idx[ti + 1]; let i2 = idx[ti + 2];
            let f = face(permute(pos[i0], o), permute(pos[i1], o), permute(pos[i2], o));
            let nn = nrm[i0] + nrm[i1] + nrm[i2];
            let lf = sqrt(dot(f, f));
            let ln = sqrt(dot(nn, nn));
            if lf > 0.0 && ln > 0.0 { sum += abs(dot(f, nn) / (lf * ln)); cnt++; }
            ti += 3 * step;
        }
        return if cnt == 0 { 0.0 } else { sum / cnt };
    }

    let mode = if h.float_positions { 2 } else if 0x6c + 4 <= blob.len { bytes::i32le(blob, 0x6c) as i64 } else { 2 };
    let hinted = match mode { 1 => 1, 0 => 4, _ => 0 };
    var best = hinted;
    if m.has_normals {
        var bs = score(ORDERS[hinted]);
        for i in ORDERS.len {
            let sc = score(ORDERS[i]);
            if sc > bs + 0.05 { bs = sc; best = i; }
        }
    }
    let order = ORDERS[best];
    m.axis_order = order;
    if order[0] != 0 || order[1] != 1 || order[2] != 2 {
        for &p in pos { p = permute(p, order); }
    }

    if m.has_normals {
        var ti = 0;
        while ti + 2 < idx.len {
            let f = face(pos[idx[ti]], pos[idx[ti + 1]], pos[idx[ti + 2]]);
            if dot(f, nrm[idx[ti]] + nrm[idx[ti + 1]] + nrm[idx[ti + 2]]) < 0.0 {
                swap(idx[ti + 1], idx[ti + 2]);
                m.flipped++;
            }
            ti += 3;
        }
    }

    if m.has_normals && invalid.len > 0 {
        var is_invalid: bool[>..] = [];
        is_invalid.resize(v, false);
        for i in invalid { is_invalid[i] = true; }
        var acc = dictionary<Key3, float3> {};
        var ti = 0;
        while ti + 2 < idx.len {
            let f = face(pos[idx[ti]], pos[idx[ti + 1]], pos[idx[ti + 2]]);
            for k in 3 {
                let i = idx[ti + k];
                if is_invalid[i] { acc.update(key3(pos[i]), float3_0) { it += f; }; }
            }
            ti += 3;
        }
        for i in invalid {
            let g = acc.get(key3(pos[i]));
            if g {
                let l = sqrt(g.x * g.x + g.y * g.y + g.z * g.z);
                if l > 0.0 { nrm[i] = float3 { g.x / l, g.y / l, g.z / l }; m.rebuilt_normals++; }
            }
        }
    }
}
