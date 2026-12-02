// A map placement made drawable: each archetype's model loaded once into a
// MeshSet, every entity an instance of one, then baked into batches by
// the scene batcher.
//
// Matrices are System.Numerics': m[i] is row i, a point is a row vector
// (p * M), and a * b applies a first.

import std;
import math;
import vec;
import mat;
import dictionary;
import binary;
import core.carve.kind;
import core.carve.carver;
import core.carve.resource;
import core.fsutil;
import core.model.mesh;
import core.model.drawable;
import core.model.tint_palette;
import core.model.texture_catalog;
import core.world.map_placement;
import core.index.game_index;
import core.index.model_lookup;
namespace world;

// .NET 10 builds these on Vector4.MultiplyAddEstimate, a fused multiply-add
// on x64 with FMA and on arm64; libm's fmaf rounds once on every build,
// where Goose's mul_add fuses only when built for x86-64-v3.
extern fn fmaf(x: f32, y: f32, z: f32) -> f32;

fn mad(a: float4, s: f32, c: float4) -> float4 {
    float4 { fmaf(a.x, s, c.x), fmaf(a.y, s, c.y), fmaf(a.z, s, c.z), fmaf(a.w, s, c.w) }
}

// C# a * b.
fn net_mul(a: float4x4, b: float4x4) -> float4x4 {
    var r = float4x4_identity;
    for i in 4 { r[i] = mad(b[3], a[i].w, mad(b[2], a[i].z, mad(b[1], a[i].y, b[0] * a[i].x))); }
    return r;
}

fn xyz(v: float4) -> float3 { float3 { v.x, v.y, v.z } }

// mad without the w lane, which a point or normal transform drops: the
// batcher runs these per vertex, and each lane is a libm call.
fn mad3(a: float4, s: f32, c: float3) -> float3 { float3 { fmaf(a.x, s, c.x), fmaf(a.y, s, c.y), fmaf(a.z, s, c.z) } }

// Vector3.Transform(p, m): the translation is added unfused.
fn net_transform(p: float3, m: float4x4) -> float3 { mad3(m[2], p.z, mad3(m[1], p.y, xyz(m[0] * p.x))) + xyz(m[3]) }

// Vector3.TransformNormal(n, m).
fn net_transform_normal(n: float3, m: float4x4) -> float3 { mad3(m[2], n.z, mad3(m[1], n.y, xyz(m[0] * n.x))) }

fn translation(p: float3) -> float4x4 {
    var m = float4x4_identity;
    m[3] = float4 { p.x, p.y, p.z, 1.0 };
    return m;
}

// Matrix4x4.CreateFromQuaternion, q as (x, y, z, w).
fn from_quaternion(q: float4) -> float4x4 {
    let xx = q.x * q.x; let yy = q.y * q.y; let zz = q.z * q.z;
    let xy = q.x * q.y; let wz = q.z * q.w; let xz = q.z * q.x;
    let wy = q.y * q.w; let yz = q.y * q.z; let wx = q.x * q.w;
    return [float4 { 1.0 - 2.0 * (yy + zz), 2.0 * (xy + wz), 2.0 * (xz - wy), 0.0 },
            float4 { 2.0 * (xy - wz), 1.0 - 2.0 * (zz + xx), 2.0 * (yz + wx), 0.0 },
            float4 { 2.0 * (xz + wy), 2.0 * (yz - wx), 1.0 - 2.0 * (yy + xx), 0.0 },
            float4 { 0.0, 0.0, 0.0, 1.0 }];
}

// The entity's scale, then its rotation (stored inverted), then its position.
fn entity_transform(e: MapEntity) -> float4x4 {
    let q = e.rotation;
    // Quaternion.LengthSquared sums in pairs.
    let ls = (q.x * q.x + q.y * q.y) + (q.z * q.z + q.w * q.w);
    var rot = float4 { 0.0, 0.0, 0.0, 1.0 };
    let identity = q.x == 0.0 && q.y == 0.0 && q.z == 0.0 && q.w == 1.0;
    if !identity && !(ls < 1e-6) {
        let conj = float4 { -q.x, -q.y, -q.z, q.w };
        rot = conj / sqrt(ls);
    }
    var scale = float4x4_identity;
    scale[0].x = e.scale_xy;
    scale[1].y = e.scale_xy;
    scale[2].z = e.scale_z;
    return net_mul(net_mul(scale, from_quaternion(rot)), translation(e.position));
}

fn is_finite_entity(e: MapEntity) -> bool {
    let p = e.position;
    let q = e.rotation;
    return is_finite(p.x) && is_finite(p.y) && is_finite(p.z)
        && is_finite(q.x) && is_finite(q.y) && is_finite(q.z) && is_finite(q.w)
        && is_finite(e.scale_xy) && is_finite(e.scale_z) && e.scale_xy != 0.0 && e.scale_z != 0.0
        && abs(p.x) < 100000.0 && abs(p.y) < 100000.0 && abs(p.z) < 100000.0;
}

// Its meshes are `set.meshes[first_mesh..first_mesh + mesh_count]`, each
// with `group` set to this model's index; its name is Scene.names text.
struct SceneModel {
    archetype: u32,
    name_at: i64,
    name_len: i64,
    first_mesh: i64,
    mesh_count: i64,
    center: float3,
    radius: f32,
    tint_rows: i64 = 0,
}

fn row_of(m: SceneModel, tint: u32) -> i64 { if m.tint_rows > 0 { min(tint as i64, m.tint_rows - 1) } else { 0 } }

struct SceneInstance { model: i64, entity: i64, transform: float4x4, tint: i64 = 0 }

// Baked geometry: vertex_count vertices of STRIDE float bit patterns at
// Scene.vertices[first_vertex * STRIDE..] and indices (relative to the
// batch) at Scene.indices[first_index..]. Textures are Scene.textures
// indices, -1 for none.
struct SceneBatch {
    first_vertex: i64 = 0,
    vertex_count: i64 = 0,
    first_index: i64 = 0,
    index_count: i64 = 0,
    texture: i64 = -1,
    normal: i64 = -1,
    mask: i64 = -1,
    layers: i64[..4] = [],
    cutout: bool = false,
    blend: bool = false,
    decal: bool = false,
    small: bool = false,
    center: float3 = float3_0,
    radius: f32 = 0.0,
    triangles: i64 = 0,
}

// Instances of one costly model drawn instanced: Scene.transforms run.
struct InstanceGroup { model: i64, first_transform: i64, transform_count: i64, center: float3, radius: f32, small: bool, tint: i64 = 0 }

struct ModelTint { model: i64, tint: i64 }

fn hash(v: ModelTint) -> u64 { hash_combine(::hash(v.model), ::hash(v.tint)) }

// The merged batches of one (model, tint) variant: Scene.merged run.
struct ModelBatches { model: i64, tint: i64, first_batch: i64, batch_count: i64 }

// Everything a renderer needs once the scene is built: the MeshSet it was
// built from can go (its models' mesh ranges then name nothing).
root struct Scene {
    models: SceneModel[>..] = [],
    names: u8[>..] = [],
    instances: SceneInstance[>..] = [],
    missing_models: i64 = 0,
    batches: SceneBatch[>..] = [],
    merged: SceneBatch[>..] = [],
    vertices: u32[>..] = [],
    indices: u32[>..] = [],
    groups: InstanceGroup[>..] = [],
    transforms: float4x4[>..] = [],
    model_batches: ModelBatches[>..] = [],
    textures: model::Texture[>..] = [],     // rgba at pixels[first..first + bytes], then any chain (model::Texture)
    pixels: u8[>..] = [],
    texture_of: dictionary<i64, i64> = dictionary<i64, i64> {},    // MeshSet texture -> textures row
}

fn model_name(sc: Scene&, m: SceneModel) -> const u8[:] { sc.names[m.name_at..m.name_at + m.name_len] }

fn meshes_of(set: model::MeshSet&, m: SceneModel) -> const model::Mesh[:] { set.meshes[m.first_mesh..m.first_mesh + m.mesh_count] }

fn texture_rgba(sc: Scene&, t: model::Texture) -> const u8[:] { sc.pixels[t.first..t.first + t.bytes] }
fn texture_chain(sc: Scene&, t: model::Texture) -> const u8[:] { sc.pixels[t.first + t.bytes..t.first + t.bytes + model::chain_bytes(t)] }

// The scene's copy of a set texture, made on first use; -1 for none.
fn scene_texture(sc: Scene&, set: model::MeshSet&, t: i64) -> i64 {
    if t < 0 || t >= set.textures.len { return -1; }
    let known = sc.texture_of.get(t);
    if known { return known; }
    var own = set.textures[t];
    own.first = sc.pixels.len;
    sc.pixels.append(model::rgba_of(set, set.textures[t]));
    sc.pixels.append(model::chain_of(set, set.textures[t]));
    sc.textures.push(own);
    let row = sc.textures.len - 1;
    sc.texture_of.insert(t, row);
    return row;
}

fn clear_scene(sc: Scene&) {
    sc.models.clear();
    sc.names.clear();
    sc.instances.clear();
    sc.missing_models = 0;
    sc.batches.clear();
    sc.merged.clear();
    sc.vertices.clear();
    sc.indices.clear();
    sc.groups.clear();
    sc.transforms.clear();
    sc.model_batches.clear();
    sc.textures.clear();
    sc.pixels.clear();
    sc.texture_of.clear();
}

// How long every array of a MeshSet was, to drop a model again.
struct SetMark {
    meshes: i64, positions: i64, normals: i64, uvs: i64, colors: i64, indices: i64, textures: i64,
    pixels: i64, palettes: i64, palette_rgba: i64, hashes: i64, params: i64,
}

fn set_mark(s: model::MeshSet&) -> SetMark {
    SetMark { meshes: s.meshes.len, positions: s.positions.len, normals: s.normals.len, uvs: s.uvs.len,
              colors: s.colors.len, indices: s.indices.len, textures: s.textures.len, pixels: s.pixels.len,
              palettes: s.palettes.len, palette_rgba: s.palette_rgba.len, hashes: s.hashes.len, params: s.params.len }
}

// Also forgets the streamed textures decoded after the mark, so a later
// model decodes them again instead of naming a dropped row.
fn set_rollback(s: model::MeshSet&, m: SetMark) {
    s.meshes.resize(m.meshes);
    s.positions.resize(m.positions);
    s.normals.resize(m.normals);
    s.uvs.resize(m.uvs);
    s.colors.resize(m.colors);
    s.indices.resize(m.indices);
    s.textures.resize(m.textures);
    s.pixels.resize(m.pixels);
    s.palettes.resize(m.palettes);
    s.palette_rgba.resize(m.palette_rgba);
    s.hashes.resize(m.hashes);
    s.params.resize(m.params);
    var stale: u64[>..] = [];
    s.streamed.each() { h, t => if t >= m.textures { stale.push(h); } };
    for h in stale { s.streamed.remove(h); }
}

fn clear_set(s: model::MeshSet&) {
    s.streamed.clear();
    set_rollback(s, SetMark { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
}

// Where one archetype's model is, resolved against the index so that a
// thread without the index (a worker cannot receive one) can load it.
struct SceneSource {
    hash: u32,
    found: bool = false,               // false: the lookup has no such model
    source: i64 = -1,                  // index row of the resource, so each loads once
    drawable: i64 = -1,                // dictionary child; -1 for the whole resource
    path_at: i64 = 0,                  // SceneSources.text: the archive's full path
    path_len: i64 = 0,
    name_at: i64 = 0,                  // SceneSources.text: the model's name
    name_len: i64 = 0,
    first_stream: i64 = 0,             // SceneSources.streams
    stream_count: i64 = 0,
}

// Flat arrays only: a worker can be sent copies and rebuild one.
root struct SceneSources {
    rows: SceneSource[>..] = [],
    text: u8[>..] = [],
    streams: carve::ZStream[>..] = [],
}

fn source_text(src: SceneSources&, at: i64, len: i64) -> const u8[:] { src.text[at..at + len] }

// One row per distinct archetype of the finite entities, in order of
// first appearance.
fn resolve_sources(src: SceneSources&, entities: const MapEntity[:], ml: index::ModelLookup&, ix: index::Index&,
                   game_root: const u8[:]) {
    src.rows.clear();
    src.text.clear();
    src.streams.clear();
    var seen = dictionary<u32, bool> {};
    for e in entities {
        if !is_finite_entity(e) || !seen.insert(e.archetype, true) { continue; }
        var row = SceneSource { hash: e.archetype, .. };
        let m = ml.models.get(e.archetype);
        if m {
            let x = ix.entries[m.entry];
            row.found = true;
            row.source = m.entry;
            row.drawable = if m.has_drawable { m.drawable } else { -1 };
            row.path_at = src.text.len;
            fsutil::join(src.text, game_root, index::archive_path(ix, x));
            row.path_len = src.text.len - row.path_at;
            row.name_at = src.text.len;
            index::model_ref_name(src.text, ix, m);
            row.name_len = src.text.len - row.name_at;
            row.first_stream = src.streams.len;
            src.streams.append(index::streams_of(ix, x));
            row.stream_count = src.streams.len - row.first_stream;
        }
        src.rows.push(row);
    }
}

// One archetype's model (row `row` of the sources), loaded into the set.
struct LoadedModel { row: i64, hash: u32, first_mesh: i64, mesh_count: i64 }

struct SourceRow { group: i64, row: i64 }

// Where a cached archetype's meshes are in the set; mesh_count 0 when its
// model had none.
struct CachedModel { first_mesh: i64, mesh_count: i64 }

// Models a worker keeps in its MeshSet between scene builds, by archetype,
// so one that many chunks place is read, inflated, parsed and has its
// textures decoded once. A model KEEP refuses stays for the next build.
// Valid for one index, one catalog size and drop_decals; clear_model_cache
// when any changes or the set grows past its budget.
root struct ModelCache {
    models: dictionary<u32, CachedModel> = dictionary<u32, CachedModel> {},
    max_dimension: u32 = 0,
}

fn clear_model_cache(c: ModelCache&, set: model::MeshSet&) {
    c.models.clear();
    clear_set(set);
}

// The bytes a set's arrays hold.
fn set_bytes(s: model::MeshSet&) -> i64 {
    s.positions.len * 12 + s.normals.len * 12 + s.uvs.len * 8 + s.colors.len + s.indices.len * 4 + s.pixels.len
        + s.palette_rgba.len + s.meshes.len * 512
}

// Loads the model of every source row that was found, reading each
// resource once, and with a `cache` only the models it does not hold.
// `KEEP(hash, first, count)` sees a model's meshes (in the set) and says
// whether to keep them; with `drop_decals`, untextured decals go first.
// `P(done, total)` reports progress. Returns how many models are missing.
fn load_models<KEEP, P>(set: model::MeshSet&, src: SceneSources&, catalog: const model::TextureCatalog?, drop_decals: bool,
                        loaded: LoadedModel[>..]&, cache: ModelCache?) -> i64 {
    var missing = 0;
    var group_of = dictionary<i64, i64> {};
    var pairs: SourceRow[>..] = [];
    for r, k in src.rows {
        if !r.found { missing++; continue; }
        let next = group_of.count;
        let g = group_of.get_or_insert(r.source, next);
        pairs.push(SourceRow { group: g, row: k });
    }
    stable_sort(pairs) { a, b => a.group < b.group };

    fn cached(hash: u32) -> CachedModel, bool {
        if !cache { return CachedModel { 0, 0 }, false; }
        let c = cache.models.get(hash);
        if c { return c, true; }
        return CachedModel { 0, 0 }, false;
    }

    let total = src.rows.len;
    var done = 0;
    // Whether the model of pairs[k] is kept.
    fn take(k: i64, first_mesh: i64, count: i64) -> bool {
        let row = src.rows[pairs[k].row];
        var kept = false;
        if count == 0 {
            missing++;
        } else if KEEP(row.hash, first_mesh, count) {
            loaded.push(LoadedModel { row: pairs[k].row, hash: row.hash, first_mesh: first_mesh, mesh_count: count });
            kept = true;
        }
        done++;
        if done % 8 == 0 || done == total { P(done, total); }
        return kept;
    }

    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    var at = 0;
    while at < pairs.len {
        var end = at + 1;
        while end < pairs.len && pairs[end].group == pairs[at].group { end++; }
        defer at = end;
        var uncached = 0;
        for k in at..end {
            let c, hit = cached(src.rows[pairs[k].row].hash);
            if !hit { uncached++; }
        }
        var readable = uncached == 0;
        if !readable {
            let first = src.rows[pairs[at].row];
            let streams = src.streams[first.first_stream..first.first_stream + first.stream_count];
            readable = carve::load(source_text(src, first.path_at, first.path_len), streams, sys, gfx, true);
            if !readable { missing += uncached; }
        }
        let r = carve::Res { sys: sys, gfx: gfx };
        for k in at..end {
            let row = src.rows[pairs[k].row];
            let c, hit = cached(row.hash);
            if hit {
                take(k, c.first_mesh, c.mesh_count);
                continue;
            }
            if !readable { continue; }
            let mark = set_mark(set);
            model::extract_meshes(r, set, catalog, row.drawable, 0);
            var kept = mark.meshes;
            for j in mark.meshes..set.meshes.len {
                let m = set.meshes[j];
                if drop_decals && m.pass == model::MaterialPass.Decal && m.texture < 0 && !m.has_terrain { continue; }
                set.meshes[kept] = m;
                kept++;
            }
            set.meshes.resize(kept);
            let count = kept - mark.meshes;
            if cache { cache.models.insert(row.hash, CachedModel { first_mesh: mark.meshes, mesh_count: count }); }
            let kept = take(k, mark.meshes, count);
            if count == 0 || !kept && !cache { set_rollback(set, mark); }
        }
    }
    return missing;
}

// Centre and half-extent of the meshes' finite positions.
fn mesh_bounds(set: model::MeshSet&, first: i64, count: i64) -> float3, f32 {
    var lo = float3 { 3.4028235e38, 3.4028235e38, 3.4028235e38 };
    var hi = float3 { -3.4028235e38, -3.4028235e38, -3.4028235e38 };
    for m in set.meshes[first..first + count] {
        for p in model::positions_of(set, m) {
            if !is_finite(p.x) || !is_finite(p.y) || !is_finite(p.z) { continue; }
            lo = float3 { min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z) };
            hi = float3 { max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z) };
        }
    }
    if lo.x > hi.x { return float3_0, 0.0; }
    return (lo + hi) * 0.5, length(hi - lo) * 0.5;
}

fn keep_every_model(hash: u32, radius: f32) -> bool { true }

// C# Scene.Build over resolved sources, so it can run in a worker: fills
// `sc` (and `set`, the meshes it is baked from) from the entities. With a
// `cache`, `set` keeps the models it holds and gains the ones loaded now.
// `KEEP(hash, radius)` may refuse a model by its bounding radius;
// `P(done, total)` reports models loaded.
fn build_scene_from<KEEP, P>(sc: Scene&, set: model::MeshSet&, entities: const MapEntity[:], src: SceneSources&,
                             catalog: const model::TextureCatalog?, batch_cell: f32, cache: ModelCache?) {
    clear_scene(sc);
    if !cache { clear_set(set); }
    var ents: MapEntity[>..] = [];
    for e in entities { if is_finite_entity(e) { ents.push(e); } }

    var bounds_of = dictionary<u32, float4> {};
    fn keep(hash: u32, first: i64, count: i64) -> bool {
        let c, r = mesh_bounds(set, first, count);
        if !KEEP(hash, r) { return false; }
        bounds_of.insert(hash, float4 { c.x, c.y, c.z, r });
        return true;
    }
    var loaded: LoadedModel[>..] = [];
    let missing = load_models(set, src, catalog, true, loaded, cache, keep, P);

    for l in loaded {
        let row = src.rows[l.row];
        let at = sc.names.len;
        sc.names.append(source_text(src, row.name_at, row.name_len));
        let b = bounds_of.get(l.hash);
        var rows = 0;
        for m in set.meshes[l.first_mesh..l.first_mesh + l.mesh_count] { rows = max(rows, model::tint_rows(set, m)); }
        sc.models.push(SceneModel { archetype: l.hash, name_at: at, name_len: sc.names.len - at,
                                    first_mesh: l.first_mesh, mesh_count: l.mesh_count,
                                    center: if b { float3 { b.x, b.y, b.z } } else { float3_0 },
                                    radius: if b { b.w } else { 0.0 }, tint_rows: rows });
    }
    stable_sort(sc.models) { a, b => compare(sc.names[a.name_at..a.name_at + a.name_len], sc.names[b.name_at..b.name_at + b.name_len]) < 0 };

    var index_of = dictionary<u32, i64> {};
    for m, i in sc.models {
        index_of.insert(m.archetype, i);
        for &mesh in set.meshes[m.first_mesh..m.first_mesh + m.mesh_count] { mesh.group = i; }
    }
    for e, i in ents {
        let m = index_of.get(e.archetype);
        if m { sc.instances.push(SceneInstance { model: m, entity: i, transform: entity_transform(e), tint: row_of(sc.models[m], e.tint) }); }
    }
    sc.missing_models = missing;

    scene_batches(sc, set, batch_cell);
    scene_groups(sc, set, max(150.0, batch_cell));
    var variants: ModelTint[>..] = [];
    var seen = dictionary<ModelTint, bool> {};
    for g in sc.groups {
        let v = ModelTint { model: g.model, tint: g.tint };
        if seen.insert(v, true) { variants.push(v); }
    }
    merge_models(sc, set, variants);
}

fn build_scene_keeping<KEEP, P>(sc: Scene&, set: model::MeshSet&, entities: const MapEntity[:], ml: index::ModelLookup&,
                                ix: index::Index&, game_root: const u8[:], catalog: const model::TextureCatalog?,
                                batch_cell: f32) {
    var src = SceneSources { .. };
    resolve_sources(src, entities, ml, ix, game_root);
    build_scene_from(sc, set, entities, src, catalog, batch_cell, null, KEEP, P);
}

fn build_scene<P>(sc: Scene&, set: model::MeshSet&, entities: const MapEntity[:], ml: index::ModelLookup&,
                  ix: index::Index&, game_root: const u8[:], catalog: const model::TextureCatalog?, batch_cell: f32 = 200.0) {
    build_scene_keeping(sc, set, entities, ml, ix, game_root, catalog, batch_cell, keep_every_model, P);
}
