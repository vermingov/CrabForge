// The 3D Model Preview Sidebar's background work (ModelPreviewViewModel's
// PreviewViewModel.LoadAsync): a model read and sent to the sidebar's 3D
// view, one of its meshes shown alone, a map block or interior parsed, and
// its entities built into a scene (Scene.Build). The main thread owns the
// index, so a scene goes in two steps: the block's entities come back here,
// the main thread resolves their models, and a second job builds them.
// One worker with its own texture catalog, made again when the game or
// index changes; jobs it finds queued behind a newer load are dropped.

import std;
import dictionary;
import core.carve.carver;
import core.carve.resource;
import core.model.mesh;
import core.model.drawable;
import core.model.texture_catalog;
import core.world.map_placement;
import core.world.scene;
import gui.render.mesh_data;
import gui.render.gpu;
namespace preview;

let JOB_MODEL = 0;      // the entry's meshes, all of them
let JOB_LAYER = 1;      // the same meshes again, `layer` alone (-1: all)
let JOB_PLACEMENT = 2;  // the entry's map block parsed
let JOB_SCENE = 3;      // `entities` built from `sources`

// The catalog sizes the C# preview used: its default for a model, and
// TextureCatalog.Resized(256) for a scene.
let MODEL_TEXTURE_SIZE: u32 = 2048;
let SCENE_TEXTURE_SIZE: u32 = 256;
let SCENE_BATCH_CELL: f32 = 200.0;

// `path` is the archive's full path and `streams` the entry's own for a
// model or block; for a scene, `text` and `streams` are the resolved
// sources' (world::SceneSources).
struct Job {
    kind: i64,
    load: i64,                  // the sidebar's load, for the results
    generation: i64,            // the view's, for the meshes
    root: u8[],
    index_generation: i64,
    path: u8[],
    streams: carve::ZStream[],
    layer: i64,
    text: u8[],
    entities: world::MapEntity[],
    sources: world::SceneSource[],
}

// A model's meshes, or the ones a layer job shows: UpdateStats' counts of
// what is shown, and every mesh's triangles for the layer list. `failed`
// is the C#'s "Failed: ..." info when the resource could not be read.
struct ModelDone {
    load: i64,
    shown: i64,
    vertices: i64,
    triangles: i64,
    textured: i64,
    materials: i64,
    failed: u8[],
    mesh_triangles: i64[],
}

struct PlacementDone {
    load: i64,
    ok: bool,
    portals: i32,
    rooms: i64,
    sets: i64,
    entities: world::MapEntity[],
}

struct SceneDone { load: i64, models: i64, missing: i64 }

var worker_started = false;

fn send(j: const Job&) {
    if !worker_started {
        thread_spawn(preview_worker);
        worker_started = true;
    }
    qput(j);
}

// UpdateStats over the meshes shown.
fn model_done(load: i64, set: const model::MeshSet&, all: const i64[:]) -> ModelDone {
    var d = ModelDone { load: load, shown: set.meshes.len, vertices: 0, triangles: 0, textured: 0, materials: 0, failed: [],
                        mesh_triangles: all };
    var shaders = dictionary<u32, bool> {};
    for m in set.meshes {
        d.vertices += m.vertex_count;
        d.triangles += m.index_count / 3;
        if m.texture >= 0 { d.textured++; }
        shaders.insert(m.shader, true);
    }
    d.materials = shaders.count;
    return d;
}

thread_fn preview_worker() {
    var catalog = model::TextureCatalog { keep_blocks: true };
    var catalog_root: u8[>..] = [];
    var catalog_generation: i64 = -1;
    var set = model::MeshSet {};
    var set_load: i64 = -1;
    var all: model::Mesh[>..] = [];
    var scene_set = model::MeshSet {};
    var triangles: i64[>..] = [];
    var sc = world::Scene {};
    var src = world::SceneSources {};
    var mp = world::MapPlacement {};
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    var queued: Job[>..] = [];

    fn ensure_catalog(j: const Job&) {
        if j.root.len == 0 || (j.index_generation == catalog_generation && catalog_root == j.root) { return; }
        catalog_root.clear();
        catalog_root.append(j.root);
        model::build_catalog(catalog, catalog_root);
        catalog_generation = j.index_generation;
    }

    fn read(j: const Job&, with_gfx: bool) -> bool { carve::load(j.path, j.streams, sys, gfx, with_gfx) }

    // The set's meshes, `layer` alone or all, to the view; their stats back.
    // The shown ones stand in for the set's list while it is sent.
    fn show(j: const Job&, layer: i64) {
        all.clear();
        all.append(set.meshes);
        if layer >= 0 && layer < all.len {
            set.meshes.clear();
            set.meshes.push(all[layer]);
        }
        var d = render::MeshData {};
        render::add_mesh_set(d, set);
        render::send_pieces(d, render::VIEW_PREVIEW, render::SINGLE_KEY, 0, j.generation, false) { m => qput(m); };
        qput(model_done(j.load, set, triangles));
        set.meshes.clear();
        set.meshes.append(all);
    }

    fn load_model(j: const Job&) {
        world::clear_set(set);
        set_load = j.load;
        triangles.clear();
        if !read(j, true) {
            qput(ModelDone { load: j.load, shown: 0, vertices: 0, triangles: 0, textured: 0, materials: 0,
                             failed: "Failed: cannot read the resource", mesh_triangles: [] });
            return;
        }
        ensure_catalog(j);
        catalog.max_dimension = MODEL_TEXTURE_SIZE;
        model::extract_meshes(carve::Res { sys: sys, gfx: gfx }, set, catalog);
        for m in set.meshes { triangles.push(m.index_count / 3); }
        show(j, -1);
    }

    fn load_layer(j: const Job&) {
        if set_load != j.load { load_model(j); }
        if set_load == j.load && set.meshes.len > 0 { show(j, j.layer); }
    }

    fn load_placement(j: const Job&) {
        world::clear_placement(mp);
        let ok = read(j, false) && world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp);
        qput(PlacementDone { load: j.load, ok: ok, portals: mp.portal_count, rooms: mp.rooms.len, sets: mp.entity_sets.len,
                             entities: if ok { copy(mp.entities) } else { [] } });
    }

    fn build(j: const Job&) {
        ensure_catalog(j);
        src.rows.clear();
        src.rows.append(j.sources);
        src.text.clear();
        src.text.append(j.text);
        src.streams.clear();
        src.streams.append(j.streams);
        fn keep(hash: u32, radius: f32) -> bool { true }
        fn progress(done: i64, total: i64) {}
        catalog.max_dimension = SCENE_TEXTURE_SIZE;
        world::build_scene_from(sc, scene_set, j.entities, src, catalog, SCENE_BATCH_CELL, null, keep, progress);
        var d = render::MeshData {};
        render::send_scene(d, sc, render::VIEW_PREVIEW, render::SINGLE_KEY, 0, j.generation, true) { m => qput(m); };
        qput(SceneDone { load: j.load, models: sc.models.len, missing: sc.missing_models });
    }

    loop {
        queued.clear();
        let first = qget<Job>();
        queued.push(copy(first));
        loop {
            let more, got = qpoll<Job>();
            if !got { break; }
            queued.push(copy(more));
        }
        var newest: i64 = -1;
        for j in queued { newest = max(newest, j.load); }
        // Of the newest load's layer jobs only the last matters.
        var last_layer = -1;
        for j, k in queued { if j.load == newest && j.kind == JOB_LAYER { last_layer = k; } }
        for j, k in queued {
            if j.load != newest || (j.kind == JOB_LAYER && k != last_layer) { continue; }
            match j.kind {
                JOB_MODEL => load_model(j),
                JOB_LAYER => load_layer(j),
                JOB_PLACEMENT => load_placement(j),
                _ => build(j),
            }
        }
    }
}
