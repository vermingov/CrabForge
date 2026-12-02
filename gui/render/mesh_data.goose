// What the viewport draws, in the form the GPU takes it, built off the main
// thread: vertices of the C# SceneBatcher.Stride layout (36 bytes), u32
// indices per part, textures as RGBA8 with their pixels, and instance
// groups. A MeshMsg is the flat copy a worker sends through the queue;
// render::poll uploads it into the view it names.

import std;
import vec;
import mat;
import math;
import dictionary;
import binary;
import core.ttpf.format;
import core.model.mesh;
import core.model.mesh_normals;
import core.model.tint_palette;
import core.world.scene;
import core.world.scene_batcher;
namespace render;

// A vertex is STRIDE 32-bit words, as the scene batcher bakes them: pos
// xyz, normal (snorm bytes, alpha * 127 / 255 in the top byte), uv,
// terrain layer uv, tint (rgba bytes). Floats are kept as their bits.
let STRIDE = 9;

// Pixels in MeshMsg.pixels[first..first + bytes]: RGBA8, or with levels > 0
// the texture's own mips in a compressed format (model::Texture's chain).
// A key of 0 is a texture of its own; others are shared between chunks by
// key and width.
struct TexRef {
    key: u64,
    width: u32,
    height: u32,
    first: i64,
    bytes: i64,
    format: ttpf::TtpfFormat = ttpf::TtpfFormat.Rgba8,
    levels: i64 = 0,
}

// One GPU mesh: a C# SceneBatch, or one mesh of an instanced model. Its
// vertices are vertices[first_vertex * STRIDE..], its indices relative to
// first_vertex. Texture fields index textures, -1
// for none. center is in game space (z up); an infinite radius is never
// culled.
struct Part {
    first_vertex: i64 = 0,
    vertex_count: i64 = 0,
    first_index: i64 = 0,
    index_count: i64 = 0,
    texture: i32 = -1,
    normal: i32 = -1,
    mask: i32 = -1,
    layers: i32[4] = [-1, -1, -1, -1],
    layer_count: i32 = 0,
    cutout: bool = false,
    blend: bool = false,
    small: bool = false,
    instanced: bool = false,        // drawn only through the groups naming it
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    radius: f32 = 0.0,
    triangles: i64 = 0,
}

// Instances of the parts first_part..first_part + part_count, each placed by
// one of transforms[first_transform..][..count] (column-major, game space).
struct Group {
    first_part: i64,
    part_count: i64,
    first_transform: i64,
    count: i64,
    center: float3,
    radius: f32,
    small: bool,
}

root struct MeshData {
    parts: Part[>..] = [],
    groups: Group[>..] = [],
    transforms: float4x4[>..] = [],
    vertices: u32[>..] = [],
    indices: u32[>..] = [],
    textures: TexRef[>..] = [],
    pixels: u8[>..] = [],
}

// Replaces everything the view shows, and fits the camera to it.
let SINGLE_KEY: i64 = -1;

struct MeshMsg {
    view: i64,
    key: i64,               // SINGLE_KEY, or a chunk of a streamed scene
    level: i64,             // LOD level 0..4: finer levels draw first
    generation: i64,        // older than the view's are dropped
    scene: bool,            // a SINGLE_KEY scene: the camera fits it as a scene, not a model
    piece: i64 = 0,         // a scene sent in pieces (send_pieces): 0 replaces what the key had, later ones add
    lo: float3,             // the bounds of every vertex of all the pieces, game space
    hi: float3,
    parts: Part[],
    groups: Group[],
    transforms: float4x4[],
    vertices: u32[],
    indices: u32[],
    textures: TexRef[],
    pixels: u8[],
}

// A streamed texture at another size, for the texture keyed key and width
// (TexKey); ok is false when the catalog has no copy. Its pixels are
// RGBA8, or `levels` mips of the texture's own chain in a compressed
// format, from w x h down.
struct TexMsg {
    key: u64,
    width: u32,
    size: u32,
    w: u32,
    h: u32,
    ok: bool,
    format: ttpf::TtpfFormat,
    levels: i64,
    data: u8[],
}

// The compressed formats the GPU takes as they are, as bits of a mask
// (Job.native); 0 for a format that is decoded to RGBA8 first.
fn native_bit(f: ttpf::TtpfFormat) -> u32 {
    match f {
        Bc1 => 1,
        Bc3 => 2,
        Bc7 => 4,
        _ => 0,
    }
}

let WHITE: u32 = 0xffffffff;

fn put_vertex(out: u32[>..]&, p: float3, normal: u32, uv: float2, uv1: float2, tint: u32) {
    out.append([binary::bits_of_f32(p.x), binary::bits_of_f32(p.y), binary::bits_of_f32(p.z), normal,
                binary::bits_of_f32(uv.x), binary::bits_of_f32(uv.y), binary::bits_of_f32(uv1.x),
                binary::bits_of_f32(uv1.y), tint]);
}

// Widens lo..hi to the finite positions of vertex words `v`.
fn widen(v: const u32[:], lo: float3&, hi: float3&) {
    var i = 0;
    while i + 2 < v.len {
        let p = float3 { binary::f32_of_bits(v[i]), binary::f32_of_bits(v[i + 1]), binary::f32_of_bits(v[i + 2]) };
        i += STRIDE;
        if !is_finite(p.x) || !is_finite(p.y) || !is_finite(p.z) { continue; }
        lo = float3 { min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z) };
        hi = float3 { max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z) };
    }
}

fn bounds_of(d: const MeshData&) -> float3, float3 {
    var lo = float3 { INF, INF, INF };
    var hi = float3 { -INF, -INF, -INF };
    widen(d.vertices, lo, hi);
    return lo, hi;
}

fn message(d: const MeshData&, view: i64, key: i64, level: i64 = 0, generation: i64 = 0, scene: bool = false) -> MeshMsg {
    let lo, hi = bounds_of(d);
    return piece_of(d, view, key, level, generation, scene, 0, lo, hi);
}

// d as piece `piece` of a message whose vertices all lie in lo..hi.
fn piece_of(d: const MeshData&, view: i64, key: i64, level: i64, generation: i64, scene: bool, piece: i64,
            lo: float3, hi: float3) -> MeshMsg {
    return MeshMsg {
        view: view, key: key, level: level, generation: generation, scene: scene, piece: piece, lo: lo, hi: hi,
        parts: copy(d.parts), groups: copy(d.groups), transforms: copy(d.transforms),
        vertices: copy(d.vertices), indices: copy(d.indices), textures: copy(d.textures),
        pixels: copy(d.pixels),
    };
}

fn clear_mesh_data(d: MeshData&) {
    d.parts.clear();
    d.groups.clear();
    d.transforms.clear();
    d.vertices.clear();
    d.indices.clear();
    d.textures.clear();
    d.pixels.clear();
}

// A scene goes to the main thread in pieces of at most this many bytes of
// vertices and of indices, which it uploads over as many frames as its
// budget needs; gfx also copies an upload this small through the staging
// buffer it keeps, where a larger one gets a buffer made for it, at a
// tenth of the speed.
let PIECE_BYTES: i64 = 4 << 20;

// Parts first..end of d as one message, with their vertices, indices and
// textures, and with `groups` all of d's groups and transforms (whose
// parts must lie in the range).
fn piece_message(d: const MeshData&, first: i64, end: i64, groups: bool, view: i64, key: i64, level: i64,
                 generation: i64, scene: bool, piece: i64, lo: float3, hi: float3) -> MeshMsg {
    var parts: Part[>..] = [];
    var vertices: u32[>..] = [];
    var indices: u32[>..] = [];
    var textures: TexRef[>..] = [];
    var pixels: u8[>..] = [];
    var texture_of = dictionary<i32, i32> {};
    fn texture(t: i32) -> i32 {
        if t < 0 || t >= d.textures.len { return -1; }
        let have = texture_of.get(t);
        if have { return have; }
        var r = d.textures[t];
        let at = pixels.len;
        pixels.append(d.pixels[r.first..r.first + r.bytes]);
        r.first = at;
        textures.push(r);
        let i = (textures.len - 1) as i32;
        texture_of.insert(t, i);
        return i;
    }
    for p in d.parts[first..end] {
        var q = p;
        q.first_vertex = vertices.len / STRIDE;
        q.first_index = indices.len;
        vertices.append(d.vertices[p.first_vertex * STRIDE..(p.first_vertex + p.vertex_count) * STRIDE]);
        indices.append(d.indices[p.first_index..p.first_index + p.index_count]);
        q.texture = texture(p.texture);
        q.normal = texture(p.normal);
        q.mask = texture(p.mask);
        for k in p.layer_count { q.layers[k] = texture(p.layers[k]); }
        parts.push(q);
    }
    var gs: Group[>..] = [];
    var ts: float4x4[>..] = [];
    if groups {
        for g in d.groups {
            var h = g;
            h.first_part -= first;
            gs.push(h);
        }
        ts.append(d.transforms);
    }
    return MeshMsg {
        view: view, key: key, level: level, generation: generation, scene: scene, piece: piece, lo: lo, hi: hi,
        parts: copy(parts), groups: copy(gs), transforms: copy(ts), vertices: copy(vertices), indices: copy(indices),
        textures: copy(textures), pixels: copy(pixels),
    };
}

// d as messages of at most PIECE_BYTES of vertices and of indices each (a
// part larger than that alone), handed to SEND in order: runs of the cell
// batches, then the instanced parts with every group. A texture that parts
// in several pieces use travels in each. Always at least one message.
fn send_pieces<SEND>(d: const MeshData&, view: i64, key: i64, level: i64, generation: i64, scene: bool) {
    let lo, hi = bounds_of(d);
    var instanced = d.parts.len;
    for p, i in d.parts { if p.instanced { instanced = i; break; } }
    for g in d.groups { instanced = min(instanced, g.first_part); }
    var piece = 0;
    var first = 0;
    var vertex_bytes: i64 = 0;
    var index_bytes: i64 = 0;
    for p, i in d.parts[..instanced] {
        let v = p.vertex_count * STRIDE * 4;
        let x = p.index_count * 4;
        if i > first && (vertex_bytes + v > PIECE_BYTES || index_bytes + x > PIECE_BYTES) {
            SEND(piece_message(d, first, i, false, view, key, level, generation, scene, piece, lo, hi));
            piece++;
            first = i;
            vertex_bytes = 0;
            index_bytes = 0;
        }
        vertex_bytes += v;
        index_bytes += x;
    }
    if instanced > first && instanced < d.parts.len {
        SEND(piece_message(d, first, instanced, false, view, key, level, generation, scene, piece, lo, hi));
        piece++;
        first = instanced;
    }
    SEND(piece_message(d, first, d.parts.len, true, view, key, level, generation, scene, piece, lo, hi));
}

// The texture `t` of `s` in d, added once per set texture.
fn add_texture(d: MeshData&, s: const model::MeshSet&, seen: dictionary<i64, i32>&, t: i64) -> i32 {
    if t < 0 || t >= s.textures.len { return -1; }
    let have = seen.get(t);
    if have { return have; }
    let tex = s.textures[t];
    let rgba = model::rgba_of(s, tex);
    guard rgba.len == 4 * (tex.width as i64) * tex.height && rgba.len > 0 else { return -1; }
    let i = push_tex_ref(d, tex, rgba, model::chain_of(s, tex));
    seen.insert(t, i);
    return i;
}

// The texture as the GPU takes it: its compressed mips when it has them,
// else its RGBA8 pixels.
fn push_tex_ref(d: MeshData&, tex: model::Texture, rgba: const u8[:], chain: const u8[:]) -> i32 {
    var r = TexRef { key: tex.key, width: tex.width, height: tex.height, first: d.pixels.len, bytes: rgba.len };
    if tex.chain_levels > 0 {
        r.format = tex.format;
        r.levels = tex.chain_levels;
        r.bytes = chain.len;
        d.pixels.append(chain);
    } else {
        d.pixels.append(rgba);
    }
    d.textures.push(r);
    return (d.textures.len - 1) as i32;
}

// C# ModelViewport.UploadMeshes: one part per mesh, in the mesh's own space,
// with vertex alpha, the first tint row and the terrain layers.
fn add_mesh_set(d: MeshData&, s: const model::MeshSet&) {
    var seen = dictionary<i64, i32> {};
    var normals: float3[>..] = [];
    var alpha: u8[>..] = [];
    var tints: u8[>..] = [];
    for m in s.meshes {
        let vc = m.vertex_count;
        if vc == 0 || m.index_count < 3 { continue; }
        let has_uv = m.uv_first.len > 0;
        let terrain = has_uv && m.has_terrain && m.terrain_uv >= 0 && m.terrain_uv < m.uv_first.len;
        if m.pass == model::MaterialPass.Decal && m.texture < 0 && !terrain { continue; }
        normals.clear();
        alpha.clear();
        tints.clear();
        model::mesh_normals(s, m, normals);
        let has_alpha = model::vertex_alpha(s, m, alpha) && alpha.len == vc;
        let has_tint = model::vertex_tint(s, m, 0, tints) && tints.len == 4 * vc;
        let pos = model::positions_of(s, m);
        let first = d.vertices.len / STRIDE;
        let uv = if has_uv { model::uv_of(s, m, 0) } else { s.uvs[0..0] };
        let uv1 = if terrain { model::uv_of(s, m, m.terrain_uv) } else { s.uvs[0..0] };
        for i in vc {
            let r: u32 = if has_tint { tints[4 * i] } else { 0 };
            let tint = if has_tint { r | (tints[4 * i + 1] as u32) << 8 | (tints[4 * i + 2] as u32) << 16 | (tints[4 * i + 3] as u32) << 24 } else { WHITE };
            put_vertex(d.vertices, pos[i], world::pack_normal(normals[i], if has_alpha { alpha[i] } else { 255 }),
                       if has_uv { uv[i] } else { float2_0 }, if terrain { uv1[i] } else { float2_0 }, tint);
        }
        var p = Part { first_vertex: first, vertex_count: vc, first_index: d.indices.len,
                       cutout: m.texture_cutout, center: float3_0, radius: INF };
        for ix in model::indices_of(s, m) { if ix < vc as u32 { d.indices.push(ix); } }
        p.index_count = d.indices.len - p.first_index;
        p.index_count -= p.index_count % 3;
        d.indices.resize(p.first_index + p.index_count);
        p.triangles = p.index_count / 3;
        if has_uv && !terrain { p.texture = add_texture(d, s, seen, m.texture); }
        if has_uv { p.normal = add_texture(d, s, seen, m.normal_map); }
        p.blend = p.texture >= 0 && !m.texture_cutout && model::is_translucent(m);
        if terrain {
            p.mask = add_texture(d, s, seen, m.terrain_mask);
            if p.mask >= 0 {
                for t in m.terrain_layers {
                    let li = add_texture(d, s, seen, t);
                    if li >= 0 && p.layer_count < 4 { p.layers[p.layer_count] = li; p.layer_count += 1; }
                }
            }
        }
        if p.index_count > 0 { d.parts.push(p); }
    }
}

// A single model, as the viewer shows it.
fn mesh_set_message(s: const model::MeshSet&, view: i64) -> MeshMsg {
    var d = MeshData {};
    add_mesh_set(d, s);
    return message(d, view, SINGLE_KEY);
}

// Texture `t` of the scene's own copies in d, added once.
fn add_scene_texture(d: MeshData&, sc: world::Scene&, seen: dictionary<i64, i32>&, t: i64) -> i32 {
    if t < 0 || t >= sc.textures.len { return -1; }
    let have = seen.get(t);
    if have { return have; }
    let tex = sc.textures[t];
    let rgba = world::texture_rgba(sc, tex);
    guard rgba.len == 4 * (tex.width as i64) * tex.height && rgba.len > 0 else { return -1; }
    let i = push_tex_ref(d, tex, rgba, world::texture_chain(sc, tex));
    seen.insert(t, i);
    return i;
}

fn add_batch(d: MeshData&, sc: world::Scene&, seen: dictionary<i64, i32>&,
             b: world::SceneBatch, instanced: bool) {
    if b.index_count < 3 || b.vertex_count <= 0 { return; }
    var p = Part { first_vertex: d.vertices.len / STRIDE, vertex_count: b.vertex_count, first_index: d.indices.len,
                   index_count: b.index_count, cutout: b.cutout, blend: b.blend, small: b.small,
                   instanced: instanced, center: b.center, radius: b.radius, triangles: b.triangles };
    d.vertices.append(world::batch_vertices(sc, b));
    d.indices.append(world::batch_indices(sc, b));
    p.texture = add_scene_texture(d, sc, seen, b.texture);
    p.normal = add_scene_texture(d, sc, seen, b.normal);
    if b.layers.len > 0 {
        p.mask = add_scene_texture(d, sc, seen, b.mask);
        if p.mask >= 0 {
            for t in b.layers {
                let li = add_scene_texture(d, sc, seen, t);
                if li >= 0 && p.layer_count < 4 { p.layers[p.layer_count] = li; p.layer_count += 1; }
            }
        }
    }
    d.parts.push(p);
}

// A built scene, as ModelViewport.UploadScene took it: the cell batches,
// then each instance group with its variant's merged batches, which groups
// of the same model and tint share.
fn add_scene(d: MeshData&, sc: world::Scene&) {
    var seen = dictionary<i64, i32> {};
    for b in sc.batches { add_batch(d, sc, seen, b, false); }
    add_groups(d, sc, seen);
}

fn add_groups(d: MeshData&, sc: world::Scene&, seen: dictionary<i64, i32>&) {
    var variant = dictionary<i64, int2> {};
    for g in sc.groups {
        let id = g.model << 20 | g.tint;
        var parts = int2 { 0, 0 };
        let have = variant.get(id);
        if have {
            parts = have;
        } else {
            let first = d.parts.len;
            for b in world::merged_batches(sc, g.model, g.tint) { add_batch(d, sc, seen, b, true); }
            parts = int2 { first as i32, (d.parts.len - first) as i32 };
            variant.insert(id, parts);
        }
        if parts.y == 0 || g.transform_count <= 0 { continue; }
        d.groups.push(Group { first_part: parts.x, part_count: parts.y, first_transform: d.transforms.len,
                              count: g.transform_count, center: g.center, radius: g.radius, small: g.small });
        d.transforms.append(sc.transforms[g.first_transform..g.first_transform + g.transform_count]);
    }
}

// The bounds of the vertices add_scene takes from the scene.
fn scene_bounds(sc: world::Scene&) -> float3, float3 {
    var lo = float3 { INF, INF, INF };
    var hi = float3 { -INF, -INF, -INF };
    fn take(b: world::SceneBatch) { if b.index_count >= 3 && b.vertex_count > 0 { widen(world::batch_vertices(sc, b), lo, hi); } }
    for b in sc.batches { take(b); }
    var seen = dictionary<i64, bool> {};
    for g in sc.groups {
        if !seen.insert(g.model << 20 | g.tint, true) { continue; }
        for b in world::merged_batches(sc, g.model, g.tint) { take(b); }
    }
    return lo, hi;
}

// add_scene through `d` in pieces of at most PIECE_BYTES of vertices and of
// indices (a batch larger than that alone), each handed to SEND as it
// fills, the instanced parts and their groups in the last: no copy of the
// whole scene is made. Returns geometry_bytes of them all.
fn send_scene<SEND>(d: MeshData&, sc: world::Scene&, view: i64, key: i64, level: i64, generation: i64, scene: bool) -> i64 {
    clear_mesh_data(d);
    let lo, hi = scene_bounds(sc);
    var seen = dictionary<i64, i32> {};
    var piece = 0;
    var bytes: i64 = 0;
    fn flush() {
        bytes += geometry_bytes(d);
        SEND(piece_of(d, view, key, level, generation, scene, piece, lo, hi));
        piece++;
        clear_mesh_data(d);
        seen.clear();
    }
    for b in sc.batches {
        let full = d.vertices.len * 4 + b.vertex_count * STRIDE * 4 > PIECE_BYTES || (d.indices.len + b.index_count) * 4 > PIECE_BYTES;
        if d.parts.len > 0 && full { flush(); }
        add_batch(d, sc, seen, b, false);
    }
    if d.parts.len > 0 && sc.groups.len > 0 { flush(); }
    add_groups(d, sc, seen);
    flush();
    return bytes;
}

// What the chunk costs the GPU, as WorldViewModel.BuildChunk counted it.
fn geometry_bytes(d: const MeshData&) -> i64 {
    var bytes = d.vertices.len * 4 + d.transforms.len * 64;
    for p in d.parts { bytes += p.index_count * (if p.vertex_count <= 65536 { 2 } else { 4 }); }
    return bytes;
}
