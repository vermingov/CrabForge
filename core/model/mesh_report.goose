// What decoding made of each mesh of a model: its vertex streams, how its
// uv sets map onto the surface, its vertex colours, the texture it drew
// with and its tint. For checking a model that draws wrong against the
// game's own data (`crabforge meshes`), where no reference viewer exists.

import std;
import vec;
import math;
import dictionary;
import core.carve.resource;
import core.model.mesh_blob;
import core.model.mesh;
import core.model.drawable;
import core.model.materials;
import core.model.texture_catalog;
import core.ttpf.texture;
import core.ttpf.store;
namespace model;

fn pass_text(p: MaterialPass) -> const u8[:] {
    match p { Opaque => "opaque", Alpha => "alpha", Decal => "decal", Cutout => "cutout" }
}

fn fixed(out: u8[>..]&, v: f32, decimals: i64 = 3) { format_flt(out, v, decimals); }

// The uv set's range, and how its triangles map: the median uv area per
// unit of surface area, and how many triangles have almost none of it
// (at most 1% of the median: the texture is smeared across them).
fn describe_uv(out: u8[>..]&, s: const MeshSet&, m: const Mesh&, k: i64) {
    let uv = uv_of(s, m, k);
    let pos = positions_of(s, m);
    let idx = indices_of(s, m);
    var lo = float2 { INF, INF };
    var hi = float2 { -INF, -INF };
    for p in uv { lo = float2 { min(lo.x, p.x), min(lo.y, p.y) }; hi = float2 { max(hi.x, p.x), max(hi.y, p.y) }; }
    var ratios: f32[>..] = [];
    var t = 0;
    while t + 2 < idx.len {
        let a = idx[t]; let b = idx[t + 1]; let c = idx[t + 2];
        t += 3;
        let area = length(cross(pos[b] - pos[a], pos[c] - pos[a]));
        if !(area > 1e-12) { continue; }
        let d1 = uv[b] - uv[a];
        let d2 = uv[c] - uv[a];
        ratios.push(abs(d1.x * d2.y - d1.y * d2.x) / area);
    }
    format(out, "  uv slot ", m.uv_slots[k], ": u ");
    fixed(out, lo.x); out.append(".."); fixed(out, hi.x);
    out.append(" v ");
    fixed(out, lo.y); out.append(".."); fixed(out, hi.y);
    if ratios.len == 0 { out.append(", no triangles with area\n"); return; }
    var sorted = copy(ratios);
    sort(sorted);
    let median = sorted[sorted.len / 2];
    let flat = ratios.count() { it <= median * 0.01 };
    out.append(", uv area per m2 ");
    fixed(out, median, 4);
    format(out, ", smeared triangles ", flat, "/", ratios.len, "\n");
}

// Each colour channel's range and how many values it takes.
fn describe_colours(out: u8[>..]&, s: const MeshSet&, m: const Mesh&) {
    let c = colors_of(s, m);
    if c.len == 0 { out.append("  colours none\n"); return; }
    out.append("  colours");
    for name, ch in "rgba" {
        var seen: bool[256] = [false; 256];
        var lo = 255;
        var hi = 0;
        var distinct = 0;
        var i = ch;
        while i < c.len {
            let v = c[i] as i64;
            if !seen[v] { seen[v] = true; distinct++; }
            lo = min(lo, v);
            hi = max(hi, v);
            i += 4;
        }
        out.push(' ');
        out.push(name);
        format(out, " ", lo, "..", hi, " (", distinct, ")");
    }
    out.push('\n');
}

// A streamed texture's format and size as its store gives them, and which
// BCPack codecs (the Xbox's) hold any of its bytes.
fn describe_stored(out: u8[>..]&, c: const TextureCatalog&, hash: u64) {
    let e = c.map.get(hash);
    guard e else { out.append(" (not in the catalog)"); return; }
    let t = c.textures[e.texture];
    format(out, " stored ", ttpf::format_name(t), " ", t.width, "x", t.height, " tile mode ", ttpf::tile_mode(t));
    let store = c.stores[e.store];
    let chunks = c.chunks[store.chunks_first..store.chunks_first + store.chunks_count];
    var bc1 = false;
    var bc7 = false;
    var other = false;
    for ch, i in chunks {
        let v1 = if i + 1 < chunks.len { chunks[i + 1].virt_offset } else { store.virt_size };
        if v1 <= t.virt || ch.virt_offset >= t.virt + t.size || !ttpf::is_packed(ch.flags) { continue; }
        match ttpf::codec(ch.flags) { 0x04 => { bc1 = true; }, 0x1c => { bc7 = true; }, _ => { other = true; } }
    }
    if bc1 { out.append(" bcpack-bc1"); }
    if bc7 { out.append(" bcpack-bc7"); }
    if other { out.append(" bcpack-other"); }
}

fn describe_texture(out: u8[>..]&, s: const MeshSet&, m: const Mesh&, catalog: const TextureCatalog?) {
    out.append("  texture ");
    if m.has_texture_hash {
        out.append("hash ");
        hex(out, m.texture_hash, 16);
        let p = params_of(s, m).find_index() { it.hash == m.texture_hash };
        if p >= 0 { out.append(" param 0x"); hex(out, params_of(s, m)[p].param, 8); }
    } else if m.texture_name.len > 0 {
        format(out, "embedded '", m.texture_name, "'");
    } else {
        out.append("none");
    }
    if m.texture >= 0 {
        let t = s.textures[m.texture];
        let px = rgba_of(s, t);
        var sum: i64[4] = [0, 0, 0, 0];
        var i = 0;
        while i + 3 < px.len { for c in 4 { sum[c] += px[i + c]; } i += 4; }
        let n = max(px.len / 4, 1);
        format(out, " ", t.width, "x", t.height, " mean rgba ", sum[0] / n, " ", sum[1] / n, " ", sum[2] / n, " ", sum[3] / n);
    } else if m.has_texture_hash {
        out.append(" (not decoded)");
    }
    if m.has_texture_hash && catalog { describe_stored(out, catalog, m.texture_hash); }
    if m.texture_fallback { out.append(" fallback"); }
    if m.texture_cutout { out.append(" cutout"); }
    out.push('\n');
}

fn describe_tint(out: u8[>..]&, s: const MeshSet&, m: const Mesh&) {
    if m.tint < 0 { return; }
    let p = s.palettes[m.tint];
    format(out, "  tint palette ", p.width, " texels, ", p.rows, " rows of ", p.row_length);
    var seen: bool[256] = [false; 256];
    var distinct = 0;
    let c = colors_of(s, m);
    var i = 2;
    while i < c.len { if !seen[c[i]] { seen[c[i]] = true; distinct++; } i += 4; }
    format(out, ", ", distinct, " indices used\n");
}

// One block per mesh, each line ended with a newline. The C# has no such
// report.
fn describe_meshes(r: carve::Res, catalog: const TextureCatalog?, out: u8[>..]&) {
    var bufs: GfxBuffer[>..] = [];
    find_buffers(r, bufs);
    var s = MeshSet { .. };
    extract_meshes(r, s, catalog);
    format(out, "meshes ", s.meshes.len, "\n");
    for m, k in s.meshes {
        format(out, "mesh ", k, " shader 0x");
        hex(out, m.shader, 8);
        format(out, " pass ", pass_text(m.pass), " vertices ", m.vertex_count, " triangles ", m.index_count / 3);
        if m.dropped > 0 { format(out, " (", m.dropped, " dropped)"); }
        out.push('\n');
        if m.vertex_buffer >= 0 && m.vertex_buffer < bufs.len {
            out.append("  streams");
            for sec in bufs[m.vertex_buffer].blob.sections {
                if sec.slot == 0 { continue; }      // the blob's magic, not a stream
                format(out, " ", sec.slot, ":0x");
                hex(out, sec.format, 2);
            }
            out.push('\n');
        }
        for k2 in m.uv_slots.len { describe_uv(out, s, m, k2); }
        describe_colours(out, s, m);
        describe_texture(out, s, m, catalog);
        describe_tint(out, s, m);
    }
}
