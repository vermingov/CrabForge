// Shaders and the textures they name. A drawable's shader group holds an
// array of shaders ("atem"-tagged structs); each shader's parameter list
// points at texture structs, either embedded in this resource or naming a
// streamed texture by hash. The base colour texture is picked by parameter
// name rank, then any sRGB texture as a fallback; every candidate is kept
// in rank order so a mesh whose pick will not decode can try the next.

import std;
import dictionary;
import core.carve.resource;
import core.ttpf.format;
import core.ttpf.texture;
import core.ttpf.decoder;
import core.imaging.alpha_analysis;
import core.model.mesh;
import core.model.geometry;
import core.model.tint_palette;
import core.model.embedded_textures;
import core.model.texture_catalog;
namespace model;

let DIFFUSE_TEX: u32 = 0xc8e8c282;
let DIFFUSE_TEX2: u32 = 0x0df47048;
let BODY_TEX: u32 = 0x346394ea;
let EMISSIVE_TEX: u32 = 0x8e0d63ee;
let STREAMED_REF: u64 = 0x980;
let MIN_SIZE: u32 = 8;
let SRGB_RANK = 4;
let NORMAL_SLOTS: u32[5] = [0x1e77bf4c, 0x84c69350, 0x58b6e707, 0x4d56d7fe, 0x2bb2ede8];
let BLEND_MASK_FORMAT: u32 = 28;
let BLEND_MASK_PARAM: u32 = 0x0cd6179f;
let MAX_TERRAIN_LAYERS = 4;

fn is_color_format(dxgi: u32) -> bool { !(dxgi == 65 || dxgi == 80 || dxgi == 81 || dxgi == 83 || dxgi == 84) }
fn is_normal_format(dxgi: u32) -> bool { dxgi == 82 || dxgi == 83 || dxgi == 84 }
fn is_srgb_format(dxgi: u32) -> bool { match dxgi { 29, 72, 75, 78, 91, 93, 99 => true, _ => false } }

// C# MeshMaterial. Textures are indices into the MeshSet being filled.
struct Material {
    texture: i64 = -1,
    cutout: bool = false,
    has_stream_hash: bool = false,
    stream_hash: u64 = 0,
    embedded_name: u8[..128] = "",
    hashes_first: i64 = 0,
    hashes_count: i64 = 0,
    pass: MaterialPass = MaterialPass.Opaque,
    normal: i64 = -1,
    has_normal_hash: bool = false,
    normal_hash: u64 = 0,
    has_terrain: bool = false,
    terrain_mask: u64 = 0,
    terrain_layers: u64[..4] = [],
    shader: u32 = 0,
    fallback: bool = false,
    params_first: i64 = 0,
    params_count: i64 = 0,
    candidates_first: i64 = 0,          // into TextureCache.candidates
    candidates_count: i64 = 0,
    has_tint_key: bool = false,
    tint_key: u64 = 0,
}

fn is_cutout(pass: MaterialPass, rgba: const u8[:]) -> bool {
    pass == MaterialPass.Cutout || ((pass == MaterialPass.Alpha || pass == MaterialPass.Decal) && imaging::is_cutout(rgba))
}

fn is_shader(r: carve::Res, p: u64) -> bool {
    let o = r.sys_off(p);
    return o >= 0 && o + 8 <= r.sys.len && r.sys[o + 4..o + 8] == "atem";
}

// The longest run of pointers to shaders: offset and count.
fn find_shader_array(r: carve::Res) -> i64, i64 {
    var best_off = 0;
    var best_count = 0;
    var off = 0;
    while off + 8 <= r.sys.len {
        var n = 0;
        while off + 8 * (n + 1) <= r.sys.len && is_shader(r, r.u64at(off + 8 * n)) { n++; }
        if n > best_count { best_count = n; best_off = off; }
        off += 8 * max(n, 1);
    }
    return best_off, best_count;
}

// The texture dictionary of the shader group holding this shader array, or -1.
fn find_embedded_dictionary(r: carve::Res, shader_array: i64, count: i64) -> i64 {
    var sg = 0;
    while sg + 0x20 <= r.sys.len {
        if r.sys_off(r.u64at(sg + 0x10)) == shader_array && r.u16at(sg + 0x18) == count {
            return r.sys_off(r.u64at(sg + 8));
        }
        sg += 8;
    }
    return -1;
}

// A base colour texture a shader names: streamed by hash, or embedded at
// the texture struct offset `embedded`.
struct ColorCandidate { rank: i64, has_hash: bool = false, hash: u64 = 0, embedded: i64 = -1 }

// Embedded textures decoded into the set once each, by texture struct
// offset, and every shader's colour candidates.
root struct TextureCache {
    embedded: dictionary<i64, EmbeddedTexture> = dictionary<i64, EmbeddedTexture> {},
    decoded: dictionary<i64, i64> = dictionary<i64, i64> {},
    max_dim: u32 = 0,
    keep_blocks: bool = false,          // the catalog's: embedded textures keep their compressed mips too
    candidates: ColorCandidate[>..] = [],
}

fn embedded_texture(r: carve::Res, cache: TextureCache&, s: MeshSet&, tp: i64) -> i64 {
    let known = cache.decoded.get(tp);
    if known { return known; }
    var index = -1;
    let e = cache.embedded.get(tp);
    if e {
        let first = s.pixels.len;
        var chain = ttpf::MipChain { .. };
        let w, h, mip, ok = decode_embedded_blocks(r, e, cache.max_dim, cache.keep_blocks, s.pixels, chain);
        if ok {
            var t = Texture { width: w, height: h, mip: mip, key: 0, first: first, bytes: s.pixels.len - first };
            if ttpf::level_count(chain) > 0 {
                t.format = chain.format;
                t.chain_levels = ttpf::level_count(chain);
                s.pixels.append(chain.data);
            }
            s.textures.push(t);
            index = s.textures.len - 1;
        }
    }
    cache.decoded.insert(tp, index);
    return index;
}

struct Streamed { param: u32, hash: u64, dxgi: u32, width: u32 }

fn terrain_of(streamed: const Streamed[:], m: Material&) -> bool {
    var mask = streamed.find_index() { it.param == BLEND_MASK_PARAM && it.width >= 64 };
    if mask < 0 { mask = streamed.find_index() { it.dxgi == BLEND_MASK_FORMAT && it.width >= 64 }; }
    if mask < 0 { return false; }
    var layers: u64[..4] = [];
    for t in streamed {
        if layers.len < MAX_TERRAIN_LAYERS && is_srgb_format(t.dxgi) && !contains(layers, t.hash) { layers.push(t.hash); }
    }
    if layers.len < 2 { return false; }
    m.has_terrain = true;
    m.terrain_mask = streamed[mask].hash;
    m.terrain_layers = layers;
    return true;
}

fn resolve_shader(r: carve::Res, sh: i64, cache: TextureCache&, catalog: const TextureCatalog?, s: MeshSet&) -> Material {
    let pass_byte = if sh + 0x3c < r.sys.len { r.sys[sh + 0x3c] } else { 0 };
    let pass = match pass_byte { 2 => MaterialPass.Alpha, 4 => MaterialPass.Decal, 8 => MaterialPass.Cutout, _ => MaterialPass.Opaque };
    let pars = r.sys_off(r.u64at(sh + 0x20));
    let slots = r.sys_off(r.u64at(sh + 0x10));
    if pars < 0 || slots < 0 || pars + 8 > r.sys.len { return Material { pass: pass, .. }; }

    var m = Material { pass: pass, hashes_first: s.hashes.len, candidates_first: cache.candidates.len, .. };
    var normal_tp = -1;
    var normal_by_slot = false;
    var declares_color = false;
    var streamed: Streamed[>..] = [];
    let n = if pars + 1 < r.sys.len { r.sys[pars + 1] as i64 } else { 0 };
    for k in n {
        let ent = pars + 8 + 8 * k;
        if ent + 8 > r.sys.len { break; }
        let name = r.u32at(ent);
        var rank = match name { DIFFUSE_TEX => 0, BODY_TEX => 1, DIFFUSE_TEX2 => 2, EMISSIVE_TEX => 3, _ => -1 };
        declares_color = declares_color || rank >= 0;
        let code = r.u32at(ent + 4);
        let slot = slots + (code as i64) * 2;
        if code % 4 != 0 || slot + 8 > r.sys.len { continue; }
        let tp = r.sys_off(r.u64at(slot));
        if tp < 0 { continue; }

        let emb = cache.embedded.get(tp);
        if emb {
            let emb_slot = contains(NORMAL_SLOTS, name) && !is_srgb_format(emb.dxgi);
            if emb.width > MIN_SIZE && emb.height > MIN_SIZE
                && (emb_slot && !normal_by_slot || normal_tp < 0 && !m.has_normal_hash && is_normal_format(emb.dxgi)) {
                normal_tp = tp;
                m.has_normal_hash = false;
                normal_by_slot = normal_by_slot || emb_slot;
            }
            if rank < 0 && is_srgb_format(emb.dxgi) { rank = SRGB_RANK; }
            if rank >= 0 && is_color_format(emb.dxgi) && emb.width > MIN_SIZE && emb.height > MIN_SIZE {
                cache.candidates.push(ColorCandidate { rank: rank, embedded: tp, .. });
            }
            continue;
        }
        if tp + 0x38 > r.sys.len { continue; }
        let reference = r.sys_off(r.u64at(tp + 0x30));
        if reference < 0 || reference + 0x14 > r.sys.len { continue; }
        if r.u64at(tp + 0x10) != STREAMED_REF && r.u32at(reference + 0x10) != 6 { continue; }
        let hash = r.u64at(reference + 8);
        s.hashes.push(hash);
        if name == TINT_PARAM && !m.has_tint_key { m.has_tint_key = true; m.tint_key = hash; }
        let info = catalog_find(catalog, hash);
        if !info || info.width <= MIN_SIZE || info.height <= MIN_SIZE {
            if rank >= 0 { cache.candidates.push(ColorCandidate { rank: rank, has_hash: true, hash: hash, .. }); }
            continue;
        }
        streamed.push(Streamed { param: name, hash: hash, dxgi: info.dxgi_format, width: info.width });
        let hash_slot = contains(NORMAL_SLOTS, name) && !is_srgb_format(info.dxgi_format);
        if hash_slot && !normal_by_slot || normal_tp < 0 && !m.has_normal_hash && is_normal_format(info.dxgi_format) {
            m.has_normal_hash = true;
            m.normal_hash = hash;
            normal_tp = -1;
            normal_by_slot = normal_by_slot || hash_slot;
        }
        if rank < 0 && is_srgb_format(info.dxgi_format) { rank = SRGB_RANK; }
        if rank >= 0 && is_color_format(info.dxgi_format) {
            cache.candidates.push(ColorCandidate { rank: rank, has_hash: true, hash: hash, .. });
        }
    }
    m.hashes_count = s.hashes.len - m.hashes_first;
    stable_sort(cache.candidates[m.candidates_first..]) { a, b => a.rank < b.rank };
    // A shader that names its colour slots never borrows another sRGB slot
    // (dirt, wear, decal) as base colour: C# 0.9 cleared the sRGB rank here,
    // 0.10.0 dropped that and painted such meshes with their dirt maps.
    // (Sorted, so the sRGB ones are a tail left out of the count.)
    m.candidates_count = cache.candidates.len - m.candidates_first;
    if declares_color {
        m.candidates_count = cache.candidates[m.candidates_first..].count() { it.rank < SRGB_RANK };
    }

    if normal_tp >= 0 { m.normal = embedded_texture(r, cache, s, normal_tp); }
    m.shader = r.u32at(sh);
    m.params_first = s.params.len;
    for t in streamed { s.params.push(TexParam { param: t.param, hash: t.hash }); }
    m.params_count = streamed.len;
    if !declares_color && terrain_of(streamed, m) { return m; }
    // A streamed candidate the catalog lacks stays for the retry, unpicked.
    for k in m.candidates_first..m.candidates_first + m.candidates_count {
        let c = cache.candidates[k];
        if c.embedded >= 0 {
            let t = embedded_texture(r, cache, s, c.embedded);
            if t < 0 { continue; }
            m.texture = t;
            m.cutout = is_cutout(pass, rgba_of(s, s.textures[t]));
            let e = cache.embedded.get(c.embedded);
            if e { m.embedded_name = e.name; }
            m.fallback = c.rank == SRGB_RANK;
            return m;
        }
        if c.has_hash && (!catalog || catalog_find(catalog, c.hash)) {
            m.has_stream_hash = true;
            m.stream_hash = c.hash;
            m.fallback = c.rank == SRGB_RANK;
            return m;
        }
    }
    return m;
}

// For each geometry, the index of the shader drawing it, or -1: from
// the model records pairing geometry pointers with shader indices.
fn geometry_shader_index(r: carve::Res, geoms: const Geometry[:], shader_count: i64, out: i64[>..]&) {
    let start = out.len;
    out.resize(start + geoms.len, -1);
    let result = out[start..];
    var by_rec = dictionary<i64, i64> {};
    for g, i in geoms { by_rec.insert(g.record_off - 8, i); }

    var o = 0;
    while o + 0x30 <= r.sys.len {
        defer o += 8;
        let n = r.u16at(o + 8) as i64;
        if n == 0 || n != r.u16at(o + 10) { continue; }
        let a = r.sys_off(r.u64at(o));
        let m = r.sys_off(r.u64at(o + 0x18));
        if a < 0 || m < 0 { continue; }
        for k in n {
            let rec = r.sys_off(r.u64at(a + 8 * k));
            if rec < 0 { continue; }
            let gi = by_rec.get(rec);
            if !gi || result[gi] >= 0 { continue; }
            let si = r.u16at(m + 2 * k) as i64;
            if si < shader_count { result[gi] = si; }
        }
    }
    if shader_count == 1 { for &x in result { if x < 0 { x = 0; } } }
}

// C# Materials.Resolve: one material per geometry, appended to `out`.
// `cache` keeps the embedded textures and colour candidates the materials name.
fn resolve_materials(r: carve::Res, geoms: const Geometry[:], catalog: const TextureCatalog?, shader_group: i64,
                     s: MeshSet&, out: Material[>..]&, cache: TextureCache&) {
    let start = out.len;
    for g in geoms { out.push(Material { .. }); }
    var array_off = 0;
    var count = 0;
    let array = if shader_group >= 0 && shader_group + 0x20 <= r.sys.len { r.sys_off(r.u64at(shader_group + 0x10)) } else { -1 };
    if array >= 0 {
        array_off = array;
        count = r.u16at(shader_group + 0x18);
    } else {
        array_off, count = find_shader_array(r);
    }
    if count == 0 { return; }

    cache.max_dim = if catalog { catalog.max_dimension } else { 0 };
    cache.keep_blocks = if catalog { catalog.keep_blocks } else { false };
    read_embedded(r, find_embedded_dictionary(r, array_off, count), cache.embedded);

    var shaders: Material[>..] = [];
    for k in count {
        let sh = r.sys_off(r.u64at(array_off + 8 * k));
        if sh >= 0 { shaders.push(resolve_shader(r, sh, cache, catalog, s)); } else { shaders.push(Material { .. }); }
    }
    var shader_of: i64[>..] = [];
    geometry_shader_index(r, geoms, count, shader_of);
    for si, gi in shader_of { if si >= 0 { out[start + gi] = shaders[si]; } }
}

// Text for C#'s "{x:0.####}" on a float: 7 significant digits (ties to
// even), then at most 4 decimals rounded half up, trailing zeros dropped.
fn format_net_4dp(out: u8[>..]&, v: f32) {
    if is_nan(v) { out.append("NaN"); return; }
    if is_inf(v) { out.append(if v > 0.0 { "Infinity" } else { "-Infinity" }); return; }
    var text: u8[>..] = [];
    format_flt(text, abs(v as f64), 30);
    let dot = position(text, '.');
    var digits: u8[>..] = [];
    for c in text { if c != '.' { digits.push(c - '0'); } }
    var point = dot;                        // digits before the decimal point
    while digits.len > 1 && digits[0] == 0 && point > 1 { remove_at(digits, 0); point--; }

    fn round_at(keep: i64, half_even: bool) {
        if keep < 0 || keep >= digits.len { return; }
        let d = digits[keep];
        var up = d > 5 || (d == 5 && !half_even);
        if d == 5 && half_even {
            var rest = false;
            for x in digits[keep + 1..] { if x != 0 { rest = true; } }
            up = rest || (keep > 0 && digits[keep - 1] % 2 == 1);
        }
        for &x in digits[keep..] { x = 0; }
        var i = keep - 1;
        while up && i >= 0 {
            if digits[i] == 9 { digits[i] = 0; i--; } else { digits[i] += 1; up = false; }
        }
        if up { insert_at(digits, 0, 1 as u8); point++; }
    }

    var lead = 0;
    while lead < digits.len && digits[lead] == 0 { lead++; }
    if lead < digits.len { round_at(lead + 7, true); }
    round_at(point + 4, false);

    var body: u8[>..] = [];
    for i in point { body.push('0' + digits[i]); }
    var frac_end = min(point + 4, digits.len);
    while frac_end > point && digits[frac_end - 1] == 0 { frac_end--; }
    if frac_end > point {
        body.push('.');
        for i in point..frac_end { body.push('0' + digits[i]); }
    }
    if v < 0.0 || (v == 0.0 && copysign(1.0 as f32, v) < 0.0) { out.push('-'); }
    out.append(body);
}

fn hex(out: u8[>..]&, v: u64, width: i64 = 0) { format_uint(out, v, 16, width, '0'); }

// C# Materials.Describe: one line per shader and per parameter, each
// ended with a newline.
fn describe_materials(r: carve::Res, catalog: const TextureCatalog?, out: u8[>..]&) {
    let array_off, count = find_shader_array(r);
    let txd = if count > 0 { find_embedded_dictionary(r, array_off, count) } else { -1 };
    var embedded = dictionary<i64, EmbeddedTexture> {};
    if txd >= 0 { read_embedded(r, txd, embedded); }
    format(out, "shaders ", count, ", embedded dictionary ");
    if txd < 0 { out.append("none"); } else { out.append("0x"); hex(out, txd as u64); }
    format(out, " (", embedded.count, " textures)\n");
    for k in count {
        let sh = r.sys_off(r.u64at(array_off + 8 * k));
        if sh < 0 { continue; }
        format(out, "shader ", k, " name 0x");
        hex(out, r.u32at(sh), 8);
        format(out, " pass ", if sh + 0x3c < r.sys.len { r.sys[sh + 0x3c] } else { 0 }, "\n");
        let pars = r.sys_off(r.u64at(sh + 0x20));
        let slots = r.sys_off(r.u64at(sh + 0x10));
        if pars < 0 || slots < 0 { continue; }
        let n = if pars + 1 < r.sys.len { r.sys[pars + 1] as i64 } else { 0 };
        for i in n {
            let ent = pars + 8 + 8 * i;
            let name = r.u32at(ent);
            let code = r.u32at(ent + 4);
            let at = slots + (code as i64) * 2;
            out.append("  param 0x");
            hex(out, name, 8);
            format(out, " code ", code, ": ");
            let tp = if code % 4 == 0 && at + 8 <= r.sys.len { r.sys_off(r.u64at(at)) } else { -1 };
            if tp >= 0 {
                let e = embedded.get(tp);
                let rf = if tp + 0x38 <= r.sys.len { r.sys_off(r.u64at(tp + 0x30)) } else { -1 };
                if e {
                    format(out, "embedded '", e.name, "' dxgi ", e.dxgi, " ", e.width, "x", e.height);
                } else if rf >= 0 && rf + 0x14 <= r.sys.len {
                    let h = r.u64at(rf + 8);
                    out.append("ref tag 0x");
                    hex(out, r.u64at(tp + 0x10));
                    format(out, " kind ", r.u32at(rf + 0x10), " hash ");
                    hex(out, h, 16);
                    out.append(" -> ");
                    let info = catalog_find(catalog, h);
                    if info { format(out, ttpf::format_name(info), " ", info.width, "x", info.height); } else { out.append("missing"); }
                } else {
                    out.append("ptr 0x");
                    hex(out, tp as u64);
                }
            } else if at + 16 <= r.sys.len {
                out.append("value (");
                for c in 4 {
                    if c > 0 { out.append(", "); }
                    format_net_4dp(out, r.f32at(at + 4 * c));
                }
                out.push(')');
            } else {
                out.append("value");
            }
            out.push('\n');
        }
    }
}
