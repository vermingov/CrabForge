// The 3D pages' background work, done without the index: the main thread
// owns the index and the model lookup and sends each job the few things it
// needs from them as flat arrays. Workers keep only their own texture
// catalog, made again when the game or index changes.
//
//   JOB_PARSE    map blocks read and parsed: their entities (in one cell)
//   JOB_BUILD    entities and resolved sources built into a scene
//                (WorldViewModel.BuildChunk / LoadAsync, Scene.Build)
//   JOB_FACES    face preset resources parsed (FacePresets.Load)
//   JOB_PED      a character's pieces assembled (PedAssembler.Assemble)
//   JOB_EXPORT   the same, written as .glb (GltfExport.WriteGlb)
//   JOB_TEXTURE  a streamed texture at another size (ModelViewport.DetailWorker)
//
// Results go back as render::MeshMsg / TexMsg plus a small message per job.

import std;
import vec;
import mat;
import math;
import dictionary;
import core.fsutil;
import core.platform;
import core.carve.carver;
import core.carve.resource;
import core.hashing.joaat;
import core.index.game_index;
import core.model.mesh;
import core.model.texture_catalog;
import core.model.gltf_export;
import core.world.map_placement;
import core.world.ordinal;
import core.world.map_grid;
import core.world.scene;
import core.peds.ped_library;
import core.peds.face_presets;
import core.peds.ped_assembler;
import core.ttpf.decoder;
import gui.game;
import gui.render.mesh_data;
import gui.render.streaming;
namespace render;

let JOB_PARSE = 0;
let JOB_BUILD = 1;
let JOB_FACES = 2;
let JOB_PED = 3;
let JOB_EXPORT = 4;
let JOB_TEXTURE = 5;

// Parsed block entities a worker keeps (WorldViewModel's placement cache,
// counted in entities rather than blocks, which vary 1 to thousands).
let PLACEMENT_ENTITIES = 1 << 18;
// What the model caches of all workers may hold together (each worker's
// MeshSet keeps models between chunk builds): a share of the machine's
// memory, within MODEL_CACHE_MIN..MODEL_CACHE_MAX.
let MODEL_CACHE_SHARE = 40;
let MODEL_CACHE_MIN: i64 = 256 << 20;
let MODEL_CACHE_MAX: i64 = 768 << 20;
// A build whose scene took more than this gives its pages back at once,
// so a worker does not keep its largest chunk's high-water mark (paging
// it in again costs more than reusing it, so small builds keep theirs).
let TRIM_ABOVE: i64 = 48 << 20;
// A worker with no job for this long gives its scratch memory back, and
// after IDLE_DROP such waits its cached models too.
let IDLE_MS = 1000;
let IDLE_DROP = 30;

// Workers for the 3D pages. Each keeps its own catalog, model cache and
// scratch (hundreds of MB while building), and the main thread uploads
// what they build, so more than four only cost memory.
fn worker_count() -> i64 { clamp(hardware_threads() / 2 - 1, 2, 4) }

fn model_cache_bytes() -> i64 {
    clamp(platform::physical_memory() / MODEL_CACHE_SHARE, MODEL_CACHE_MIN, MODEL_CACHE_MAX) / worker_count()
}

// A resource in an archive: the archive's path relative to the game root
// (text[path_at..][..path_len]), its streams (streams[first_stream..]
// [..stream_count]), its name (text[name_at..][..name_len]), the main
// thread's index row (a cache key, nothing more) and a slot (a ped piece's
// PedSlot ordinal).
struct ResRef {
    row: i64,
    path_at: i64,
    path_len: i64,
    name_at: i64,
    name_len: i64,
    first_stream: i64,
    stream_count: i64,
    slot: i64,
    first_anchor: i64 = -1,     // JOB_PARSE: the block's entity anchors, Job.anchors[first_anchor..][..anchor_count]
    anchor_count: i64 = 0,
}

struct Job {
    kind: i64,
    generation: i64,            // the view's, for the results
    index_generation: i64,      // game::generation: caches keyed by rows are dropped when it changes
    root: u8[..1024],
    key: i64,
    tier: i64,                  // JOB_PARSE / JOB_BUILD: the chunk's tier; JOB_TEXTURE: the size wanted
    cell_x: i32,
    cell_y: i32,
    cell_size: f32,             // JOB_PARSE: 0 keeps every entity; JOB_BUILD: the batch cell
    interior: bool,
    path: u8[..1024],           // JOB_EXPORT: where the .glb goes
    name: u8[..256],            // JOB_PED, JOB_EXPORT: the character
    head: u8[..256],            // JOB_PED, JOB_EXPORT: its head piece's name, when it has a face
    face: peds::FaceTextures,
    has_face: bool,
    width: u32,                 // JOB_TEXTURE: the texture's width when uploaded (its TexKey)
    native: u32,                // JOB_TEXTURE: native_bit()s of the formats the GPU takes compressed
    refs: ResRef[],             // map blocks, face preset resources, ped pieces
    text: u8[],                 // ResRef text, or the resolved sources' text
    streams: carve::ZStream[],  // ResRef streams, or the resolved sources' streams
    entities: world::MapEntity[],
    sources: world::SceneSource[],
    radii: f32[],               // per source: the archetype's known radius, or -1
    anchors: float2[],          // JOB_PARSE: entity anchors (gui/render/lod_links), runs named by the refs
}

let NO_REFS: ResRef[0] = [];
let NO_TEXT: u8[0] = [];
let NO_STREAMS: carve::ZStream[0] = [];
let NO_ENTITIES: world::MapEntity[0] = [];
let NO_SOURCES: world::SceneSource[0] = [];
let NO_RADII: f32[0] = [];
let NO_ANCHORS: float2[0] = [];

fn job_of(kind: i64, refs: const ResRef[:], text: const u8[:], streams: const carve::ZStream[:],
          entities: const world::MapEntity[:], sources: const world::SceneSource[:], radii: const f32[:],
          anchors: const float2[:] = NO_ANCHORS) -> Job {
    var j = Job { kind: kind, generation: 0, index_generation: game::generation, root: "", key: 0, tier: 0, cell_x: 0,
                  cell_y: 0, cell_size: 0.0, interior: false, path: "", name: "", head: "",
                  face: peds::FaceTextures { albedo: 0, normal: 0 }, has_face: false, width: 0, native: 0,
                  refs: refs, text: text, streams: streams, entities: entities, sources: sources, radii: radii,
                  anchors: anchors };
    j.root.append(game::root[..min(game::root.len, j.root.cap)]);
    return j;
}

fn plain_job(kind: i64) -> Job { job_of(kind, NO_REFS, NO_TEXT, NO_STREAMS, NO_ENTITIES, NO_SOURCES, NO_RADII) }

// The ResRef of index row `row`, its text and streams appended.
fn add_ref(refs: ResRef[>..]&, text: u8[>..]&, streams: carve::ZStream[>..]&, row: i64, slot: i64) {
    let ix .= game::ix;
    if row < 0 || row >= ix.entries.len { return; }
    let e = ix.entries[row];
    var r = ResRef { row: row, path_at: text.len, path_len: 0, name_at: 0, name_len: 0, first_stream: streams.len,
                     stream_count: 0, slot: slot };
    text.append(index::archive_path(ix, e));
    r.path_len = text.len - r.path_at;
    r.name_at = text.len;
    text.append(index::name(ix, e));
    r.name_len = text.len - r.name_at;
    streams.append(index::streams_of(ix, e));
    r.stream_count = streams.len - r.first_stream;
    refs.push(r);
}

// A job reading the resources at these rows of game::ix.
fn resource_job(kind: i64, rows: const i64[:]) -> Job {
    var refs: ResRef[>..] = [];
    var text: u8[>..] = [];
    var streams: carve::ZStream[>..] = [];
    for row in rows { add_ref(refs, text, streams, row, 0); }
    return job_of(kind, refs, text, streams, NO_ENTITIES, NO_SOURCES, NO_RADII);
}

// A parse job over these rows binning by anchor: row k's anchors start at
// anchors[firsts[k]] (-1: none, bin by position).
fn anchored_parse_job(rows: const i64[:], firsts: const i64[:], anchors: const float2[:], counts: const i64[:]) -> Job {
    var refs: ResRef[>..] = [];
    var text: u8[>..] = [];
    var streams: carve::ZStream[>..] = [];
    for row, k in rows {
        let before = refs.len;
        add_ref(refs, text, streams, row, 0);
        if refs.len > before && firsts[k] >= 0 {
            refs[before].first_anchor = firsts[k];
            refs[before].anchor_count = counts[k];
        }
    }
    return job_of(JOB_PARSE, refs, text, streams, NO_ENTITIES, NO_SOURCES, NO_RADII, anchors);
}

// A job building `entities` from their resolved sources; `radii` per source.
fn build_job(entities: const world::MapEntity[:], src: world::SceneSources&, radii: const f32[:]) -> Job {
    job_of(JOB_BUILD, NO_REFS, src.text, src.streams, entities, src.rows, radii)
}

// A job assembling character `c` of `lib` (rows of game::ix).
fn ped_job(kind: i64, lib: peds::PedLibrary&, c: peds::PedCharacter) -> Job {
    var refs: ResRef[>..] = [];
    var text: u8[>..] = [];
    var streams: carve::ZStream[>..] = [];
    for p in peds::pieces_of(lib, c) { add_ref(refs, text, streams, p.entry, world::ord(p.slot)); }
    var j = job_of(kind, refs, text, streams, NO_ENTITIES, NO_SOURCES, NO_RADII);
    let name = peds::character_name(lib, c);
    j.name.append(name[..min(name.len, j.name.cap)]);
    return j;
}

// hd_rows: the job's blocks that hold only HD entities (Span.hd_only).
struct ParsedMsg { generation: i64, key: i64, skipped: i64, entities: world::MapEntity[], hd_rows: i64[] }

// A model's bounding radius the build measured, for later classification.
struct Learned { hash: u32, radius: f32 }

struct WorldDone {
    generation: i64,
    key: i64,
    place: bool,
    ok: bool,
    bytes: i64,
    instances: i64,
    models: i64,
    missing: i64,
    learned: Learned[],
}

struct WorldProgress { generation: i64, done: i64, total: i64 }

struct FacesMsg { index_generation: i64, links: peds::FaceLink[] }

struct PedDone {
    generation: i64,
    exported: bool,
    ok: bool,
    meshes: i64,
    textured: i64,
    vertices: i64,
    error: u8[..256],
}

// A block's entities in the placement cache; hd_only when every one is
// marked HD, so no LOD chunk can take any.
struct Span { first: i64, count: i64, hd_only: bool }

fn text_into<B>(out: B&, s: const u8[:]) { out.append(s[..min(s.len, out.cap - out.len)]); }

var workers_started = false;

fn start_workers() {
    if workers_started { return; }
    workers_started = true;
    for i in worker_count() { thread_spawn(job_worker); }
}

fn send_job(j: const Job&) {
    start_workers();
    qput(j);
}

thread_fn job_worker() {
    var catalog = model::TextureCatalog { keep_blocks: true };
    var catalog_root: u8[>..] = [];
    var catalog_generation: i64 = -1;
    var cache_generation: i64 = -1;
    var mp = world::MapPlacement {};
    var cached: world::MapEntity[>..] = [];
    var spans = dictionary<i64, Span> {};
    var sc = world::Scene {};
    var set = model::MeshSet {};
    var models = world::ModelCache {};
    let cache_budget = model_cache_bytes();
    var src = world::SceneSources {};
    var ped = model::MeshSet {};
    var ped_name: u8[>..] = [];
    var mini = index::Index {};
    var lib = peds::PedLibrary {};
    var faces = peds::FacePresets {};
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    var path: u8[>..] = [];
    var picked: world::MapEntity[>..] = [];
    var hd_rows: i64[>..] = [];
    var links: peds::FaceLink[>..] = [];

    fn ensure_catalog(j: const Job&) {
        if j.index_generation == catalog_generation && catalog_root == j.root { return; }
        catalog_root.clear();
        catalog_root.append(j.root);
        model::build_catalog(catalog, catalog_root);
        catalog_generation = j.index_generation;
        ped_name.clear();
        world::clear_model_cache(models, set);
    }

    fn ref_text(j: const Job&, at: i64, len: i64) -> const u8[:] {
        if at < 0 || len < 0 || at + len > j.text.len { return j.text[0..0]; }
        return j.text[at..at + len];
    }

    // Reads resource `r` of `j` into sys (and gfx); false when it cannot be read.
    fn load(j: const Job&, r: ResRef, with_gfx: bool) -> bool {
        if r.first_stream < 0 || r.stream_count < 0 || r.first_stream + r.stream_count > j.streams.len { return false; }
        path.clear();
        fsutil::join(path, j.root, ref_text(j, r.path_at, r.path_len));
        return carve::load(path, j.streams[r.first_stream..r.first_stream + r.stream_count], sys, gfx, with_gfx);
    }

    // A block's entities, parsed once (WorldViewModel.Placement's cache);
    // false when it cannot be read.
    fn placement(j: const Job&, r: ResRef) -> Span, bool {
        if cache_generation != j.index_generation {
            spans.clear();
            cached.clear();
            cache_generation = j.index_generation;
        }
        let have = spans.get(r.row);
        if have { return have, true; }
        if cached.len >= PLACEMENT_ENTITIES {
            spans.clear();
            cached.clear();
        }
        world::clear_placement(mp);
        let ok = load(j, r, false) && world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp);
        let first = cached.len;
        var hd_only = ok;
        if ok {
            cached.append(mp.entities);
            hd_only = world::hd_only(mp.entities);
        }
        let s = Span { first: first, count: cached.len - first, hd_only: hd_only };
        spans.insert(r.row, s);
        return s, ok;
    }

    fn parse(j: const Job&) {
        picked.clear();
        hd_rows.clear();
        var skipped = 0;
        for r in j.refs {
            let s, ok = placement(j, r);
            if !ok { skipped++; }
            if s.hd_only { hd_rows.push(r.row); }
            // Anchored blocks bin by their LOD family's anchor (core/world/lod_anchor).
            let anchored = r.first_anchor >= 0 && r.anchor_count == s.count && r.first_anchor + s.count <= j.anchors.len;
            for e, i in cached[s.first..s.first + s.count] {
                let at = if anchored { j.anchors[r.first_anchor + i] } else { float2 { e.position.x, e.position.y } };
                if j.cell_size > 0.0 && (world::cell_coord(at.x / j.cell_size) != j.cell_x || world::cell_coord(at.y / j.cell_size) != j.cell_y) { continue; }
                picked.push(e);
            }
        }
        let m = ParsedMsg { generation: j.generation, key: j.key, skipped: skipped, entities: copy(picked), hd_rows: copy(hd_rows) };
        qput(m);
    }

    fn build(j: const Job&) {
        ensure_catalog(j);
        src.rows.clear();
        src.rows.append(j.sources);
        src.text.clear();
        src.text.append(j.text);
        src.streams.clear();
        src.streams.append(j.streams);
        var known = dictionary<u32, f32> {};
        for s, i in j.sources { if i < j.radii.len && j.radii[i] > 0.0 { known.insert(s.hash, j.radii[i]); } }
        var learned: Learned[>..] = [];
        let place = j.key == SINGLE_KEY;
        let lod = j.tier >= TIER_LOD;
        fn keep(hash: u32, radius: f32) -> bool {
            if place || lod { return true; }
            learned.push(Learned { hash: hash, radius: radius });
            let k = known.get(hash);
            return hd_tier_of(if k { k } else { radius }) == j.tier;
        }
        fn progress(done_models: i64, total: i64) {
            if place { qput(WorldProgress { generation: j.generation, done: done_models, total: total }); }
        }
        catalog.max_dimension = if j.interior { 256 } else { 128 };
        if models.max_dimension != catalog.max_dimension || world::set_bytes(set) > cache_budget {
            world::clear_model_cache(models, set);
            models.max_dimension = catalog.max_dimension;
        }
        world::build_scene_from(sc, set, j.entities, src, catalog, j.cell_size, models, keep, progress);
        var d = MeshData {};
        var bytes: i64 = 0;
        if sc.instances.len > 0 || place {
            bytes = send_scene(d, sc, VIEW_WORLD, j.key, level_of(j.tier), j.generation, place) { m => qput(m); };
        }
        let done = WorldDone { generation: j.generation, key: j.key, place: place, ok: true, bytes: bytes,
                               instances: sc.instances.len, models: sc.models.len, missing: sc.missing_models,
                               learned: copy(learned) };
        qput(done);
        if sc.vertices.len * 4 + sc.indices.len * 4 + sc.pixels.len > TRIM_ABOVE {
            world::clear_scene(sc);
            trim_memory();
        }
    }

    // FacePresets.Load's reading half: every link of every resource, in order.
    fn faces_job(j: const Job&) {
        links.clear();
        for r in j.refs {
            if !load(j, r, false) { continue; }
            peds::parse_face_presets(sys, links);
        }
        let m = FacesMsg { index_generation: j.index_generation, links: copy(links) };
        qput(m);
    }

    // The job's character as a one-character library over a small index of
    // its pieces, and the face its head wears, so assemble_ped runs as is.
    fn assemble(j: const Job&) -> bool {
        ensure_catalog(j);
        index::clear_index(mini);
        lib.characters.clear();
        lib.pieces.clear();
        lib.names.clear();
        for r, k in j.refs {
            if r.first_stream < 0 || r.stream_count < 0 || r.first_stream + r.stream_count > j.streams.len { continue; }
            let archive = mini.archives.len as i32;
            let path_at, path_len = index::add_text(mini, ref_text(j, r.path_at, r.path_len));
            mini.archives.push(index::Archive { path_at: path_at, path_len: path_len, length: 0, stamp: 0,
                                                first_entry: mini.entries.len, entry_count: 1 });
            let name_at, name_len = index::add_text(mini, ref_text(j, r.name_at, r.name_len));
            let first = mini.streams.len;
            mini.streams.append(j.streams[r.first_stream..r.first_stream + r.stream_count]);
            let slot, known = world::from_ord<peds::PedSlot>(r.slot as! u8);
            lib.pieces.push(peds::PedPiece { entry: mini.entries.len, slot: if known { slot } else { peds::PedSlot.Part } });
            mini.entries.push(index::Entry { archive: archive, name_at: name_at, name_len: name_len, first_stream: first,
                                             stream_count: r.stream_count as i32, .. });
        }
        lib.names.append(j.name);
        lib.characters.push(peds::PedCharacter { name_at: 0, name_len: j.name.len, kind: peds::PedKind.World, body: "",
                                                 first_piece: 0, piece_count: lib.pieces.len });
        faces.by_drawable.clear();
        faces.donors.clear();
        faces.text.clear();
        if j.has_face { faces.by_drawable.insert(hashing::joaat(j.head), j.face); }
        var source: u8[>..] = [];
        catalog.max_dimension = 2048;
        peds::assemble_ped(ped, lib, lib.characters[0], mini, j.root, catalog, faces, source);
        ped_name.clear();
        ped_name.append(j.name);
        return true;
    }

    fn assemble_job(j: const Job&) {
        var done = PedDone { generation: j.generation, exported: false, ok: assemble(j), meshes: 0, textured: 0,
                             vertices: 0, error: "" };
        var d = MeshData {};
        add_mesh_set(d, ped);
        let m = message(d, VIEW_PEDS, SINGLE_KEY, 0, j.generation);
        qput(m);
        done.meshes = ped.meshes.len;
        done.textured = peds::textured(ped);
        done.vertices = ped.positions.len;
        qput(done);
    }

    fn export_job(j: const Job&) {
        var done = PedDone { generation: j.generation, exported: true, ok: false, meshes: 0, textured: 0, vertices: 0,
                             error: "" };
        if ped_name.len == 0 || ped_name != j.name { assemble(j); }
        let err = model::write_glb(ped, j.path);
        done.ok = err.len == 0;
        text_into(done.error, err);
        qput(done);
    }

    // The texture's own block mips where the GPU takes its format, else RGBA8.
    fn texture(j: const Job&) {
        ensure_catalog(j);
        var chain = ttpf::MipChain { .. };
        let ok = model::catalog_mips(catalog, j.key as! u64, j.tier as u32, chain) { f => (native_bit(f) & j.native) != 0 };
        let m = TexMsg { key: j.key as! u64, width: j.width, size: j.tier as u32, w: chain.width, h: chain.height, ok: ok,
                         format: chain.format, levels: ttpf::level_count(chain), data: copy(chain.data) };
        qput(m);
    }

    // Clears the scratch every job type refills, and with `models` the
    // model cache, then returns the freed pages to the system.
    fn release_memory(models_too: bool) {
        world::clear_scene(sc);
        src.rows.clear();
        src.text.clear();
        src.streams.clear();
        ped_name.clear();
        world::clear_set(ped);
        sys.clear();
        gfx.clear();
        picked.clear();
        links.clear();
        if models_too { world::clear_model_cache(models, set); }
        trim_memory();
    }

    var idle = 0;
    loop {
        let j, got = qget<Job>(IDLE_MS);
        if !got {
            idle++;
            if idle == 1 || idle == IDLE_DROP { release_memory(idle == IDLE_DROP); }
            continue;
        }
        idle = 0;
        match j.kind {
            JOB_PARSE => parse(j),
            JOB_BUILD => build(j),
            JOB_FACES => faces_job(j),
            JOB_PED => assemble_job(j),
            JOB_TEXTURE => texture(j),
            _ => export_job(j),
        }
    }
}
