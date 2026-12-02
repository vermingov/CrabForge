// What opening and streaming a world costs the CPU, phase by phase, on the
// benchmark world (cli/fixture.py world): the index and its snapshot, the
// World page's open work (gui/pages/world_index.goose, the page's own
// code), the texture catalog a worker builds, then the chunks Load world
// wants and a flight across the map, each chunk parsed, classified,
// resolved, built and packed the way the workers and the page do it, but
// one at a time on this thread with no window, so each phase's time is its
// own (one worker's model cache, where the GUI has render::WORKERS). GPU
// uploads and drawing are not here (see tools/bench/stream.goose).
//
// Prints `world <phase> wall_ms=.. cpu_ms=.. key=value...` lines.

import std;
import os;
import vec;
import dictionary;
import core.fsutil;
import core.carve.carver;
import core.carve.resource;
import core.index.game_index;
import core.index.indexer;
import core.index.snapshot;
import core.index.model_lookup;
import core.index.cache;
import core.peds.ped_library;
import core.model.texture_catalog;
import core.world.map_grid;
import core.world.map_placement;
import core.world.scene;
import gui.game;
import core.world.lod_anchor;
import gui.pages.world_index;
import gui.pages.world_bounds;
import gui.render.streaming;
import gui.render.mesh_data;
namespace worldbench;

extern fn cf_bench_thread_cpu_ns() -> i64;

// Load world's view: the largest radius, the eye over the start.
let RADIUS: f32 = 16000.0;
let START_HEIGHT: f32 = 270.0;
let FLY_HEIGHT: f32 = 60.0;
let FLY_STEP: f32 = 50.0;
let FLY_STEPS = 60;
// One worker's model cache budget, as jobs.goose model_cache_bytes() gives
// it on the 30 GB, 16-thread build machine (768 MB over 4 workers); jobs.goose
// needs gfx, so it is not imported here.
let MODEL_CACHE_BYTES: i64 = 192 << 20;

struct Stamp { wall: f64, cpu: i64 }

fn stamp() -> Stamp { Stamp { wall: clock(), cpu: cf_bench_thread_cpu_ns() } }

// Wall and CPU milliseconds, summed over the times a phase ran.
struct Phase { wall: f64 = 0.0, cpu: f64 = 0.0 }

fn add(p: Phase&, since: Stamp) {
    let n = stamp();
    p.wall += (n.wall - since.wall) * 1000.0;
    p.cpu += (n.cpu - since.cpu) / 1e6;
}

fn proc_mb(field: const u8[:]) -> f64 {
    var text: u8[>..] = [];
    if !read_file("/proc/self/status", text) { return 0.0; }
    var kb = 0;
    each_split(text, '\n') {
        if starts_with(it, field) {
            let v, ok = parse_int(trim(it[field.len..it.len - 2]));
            if ok { kb = v; }
        }
    };
    return kb / 1024.0;
}

fn report(name: const u8[:], p: Phase, extra: const u8[:]) {
    var s: u8[>..] = [];
    format(s, "world ", name, " wall_ms=");
    format_flt(s, p.wall, 2);
    s.append(" cpu_ms=");
    format_flt(s, p.cpu, 2);
    if extra.len > 0 { format(s, " ", extra); }
    print(s);
}

// What loading chunks did, phase by phase, and what it made.
struct Totals {
    parse: Phase = Phase {},
    classify: Phase = Phase {},
    resolve: Phase = Phase {},
    build: Phase = Phase {},
    pack: Phase = Phase {},
    chunks: i64 = 0,
    empty: i64 = 0,
    blocks: i64 = 0,
    entities: i64 = 0,
    picked: i64 = 0,
    instances: i64 = 0,
    models: i64 = 0,
    missing: i64 = 0,
    parts: i64 = 0,
    vertices: i64 = 0,
    triangles: i64 = 0,
    textures: i64 = 0,
    pixel_bytes: i64 = 0,
    geometry_bytes: i64 = 0,
}

fn counts(t: const Totals&) -> u8[>..] {
    var s: u8[>..] = [];
    format(s, "chunks=", t.chunks, " empty=", t.empty, " blocks_parsed=", t.blocks, " entities=", t.entities,
           " picked=", t.picked, " instances=", t.instances, " models=", t.models, " missing=", t.missing,
           " parts=", t.parts, " vertices=", t.vertices, " triangles=", t.triangles, " textures=", t.textures,
           " texture_mb=", t.pixel_bytes >> 20, " geometry_mb=", t.geometry_bytes >> 20);
    return s;
}

fn note(name: const u8[:], extra: const u8[:]) { print("world ", name, " ", extra); }

fn report_totals(prefix: const u8[:], t: const Totals&) {
    report(str(prefix, ".parse"), t.parse, "");
    report(str(prefix, ".classify"), t.classify, "");
    report(str(prefix, ".resolve"), t.resolve, "");
    report(str(prefix, ".build"), t.build, "");
    report(str(prefix, ".pack"), t.pack, "");
    let all = Phase { wall: t.parse.wall + t.classify.wall + t.resolve.wall + t.build.wall + t.pack.wall,
                      cpu: t.parse.cpu + t.classify.cpu + t.resolve.cpu + t.build.cpu + t.pack.cpu };
    report(prefix, all, counts(t));
}

struct Span { first: i64, count: i64 }
struct Learned { hash: u32, radius: f32 }

// The state the workers and the page keep between chunks.
var catalog = model::TextureCatalog {};
var spans = dictionary<i64, Span> {};
var hd_only = dictionary<i64, bool> {};       // blocks a parse found to hold only HD entities          // index row -> its entities in `parsed`
var parsed: world::MapEntity[>..] = [];
var mp = world::MapPlacement {};
var sc = world::Scene {};
var set = model::MeshSet {};
var models = world::ModelCache {};      // the worker's models kept between builds
var src = world::SceneSources {};
var sys: u8[>..] = [];
var gfx: u8[>..] = [];

// A block's entities, read and parsed once (the worker's placement cache).
fn placement(row: i64, t: Totals&) -> Span {
    let have = spans.get(row);
    if have { return have; }
    let e = game::ix.entries[row];
    var path: u8[>..] = [];
    fsutil::join(path, game::root, index::archive_path(game::ix, e));
    world::clear_placement(mp);
    let ok = carve::load(path, index::streams_of(game::ix, e), sys, gfx, false)
             && world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp);
    let first = parsed.len;
    if ok { parsed.append(mp.entities); }
    t.blocks++;
    let s = Span { first: first, count: parsed.len - first };
    spans.insert(row, s);
    // The page learns which blocks hold only HD entities and leaves them out of LOD chunks.
    var hd = ok;
    for x in mp.entities { hd = hd && world::has_lod_level(x) && !world::is_lod(x); }
    if hd { hd_only.insert(row, true); }
    return s;
}

// Builds `picked` as the workers do (jobs.goose build) and packs it the
// way it goes to the GPU; HD tiers keep only the models of their size and
// teach the page the radii they measured.
fn build(picked: const world::MapEntity[:], tier: i64, cell_size: f32, place: bool, t: Totals&) {
    var at = stamp();
    world::resolve_sources(src, picked, game::ml, game::ix, game::root);
    var known = dictionary<u32, f32> {};
    for row in src.rows {
        let r, ok = index::model_radius(game::ml, row.hash);
        if ok && r > 0.0 { known.insert(row.hash, r); }
    }
    add(t.resolve, at);

    at = stamp();
    let lod = tier >= render::TIER_LOD;
    var learned: Learned[>..] = [];
    fn keep(hash: u32, radius: f32) -> bool {
        if place || lod { return true; }
        learned.push(Learned { hash: hash, radius: radius });
        let k = known.get(hash);
        return render::hd_tier_of(if k { k } else { radius }) == tier;
    }
    fn progress(done: i64, total: i64) {}
    catalog.max_dimension = if place { 256 } else { 128 };
    if models.max_dimension != catalog.max_dimension || world::set_bytes(set) > MODEL_CACHE_BYTES {
        world::clear_model_cache(models, set);
        models.max_dimension = catalog.max_dimension;
    }
    world::build_scene_from(sc, set, picked, src, catalog, cell_size, models, keep, progress);
    add(t.build, at);
    for l in learned { worldview::radii.insert(l.hash, l.radius); }

    at = stamp();
    var d = render::MeshData {};
    if sc.instances.len > 0 { render::add_scene(d, sc); }
    t.geometry_bytes += render::geometry_bytes(d);
    add(t.pack, at);
    if keeping && d.parts.len > 0 { kept.push(render::message(d, 0, keep_key, render::level_of(tier))); }

    t.instances += sc.instances.len;
    t.models += sc.models.len;
    t.missing += sc.missing_models;
    t.parts += d.parts.len;
    t.vertices += d.vertices.len / render::STRIDE;
    for p in d.parts { t.triangles += p.triangles; }
    t.textures += d.textures.len;
    t.pixel_bytes += d.pixels.len;
}

// One chunk: its cell's blocks parsed (entities in the cell kept), the
// entities its tier draws picked, then built.
fn load_chunk(key: i64, t: Totals&) {
    let c = render::chunk_at(key);
    let level = render::level_of(c.tier);
    let size = render::cell_size_of(level);
    t.chunks++;

    var at = stamp();
    var entities: world::MapEntity[>..] = [];
    for row in worldview::rows_of(level, c.cell) {
        if level > 0 && hd_only.contains(row) { continue; }
        let s = placement(row, t);
        // With the LOD links in, entities bin by their anchors (jobs.goose parse).
        var a = AnchorSpan { first: -1, count: -1 };
        let have = anchor_spans.get(row);
        if have && worldview::has_links() { a = have; }
        for e, i in parsed[s.first..s.first + s.count] {
            let at = if a.count == s.count { anchors[a.first + i] } else { float2 { e.position.x, e.position.y } };
            if world::cell_coord(at.x / size) != c.cell.x || world::cell_coord(at.y / size) != c.cell.y { continue; }
            entities.push(e);
        }
    }
    add(t.parse, at);
    t.entities += entities.len;

    at = stamp();
    var picked: world::MapEntity[>..] = [];
    worldview::pick_chunk(entities, c.tier, picked);
    add(t.classify, at);
    t.picked += picked.len;
    if picked.len == 0 { t.empty++; return; }
    keep_key = key;
    build(picked, c.tier, size, false, t);
}

fn pos_at(p: float2, height: f32) -> render::StreamPos { render::StreamPos { camera: p, height: height, radius: RADIUS } }

// The index the GUI loads (game::load), the RFIX caches and the snapshot timed apart.
fn open_index(game_root: const u8[:], index_dir: const u8[:]) -> bool {
    game::root.clear();
    game::root.append(game_root);
    game::index_dir.clear();
    game::index_dir.append(index_dir);
    var p = Phase {};
    var at = stamp();
    index::load_cached(game::ix, game::root, game::index_dir);
    add(p, at);
    report("index.rfix", p, str("entries=", game::ix.entries.len, " archives=", game::ix.archives.len));
    if game::ix.entries.len == 0 { return false; }
    p = Phase {};
    at = stamp();
    let fresh = index::load_snapshot(game::ix, game::ml, game::peds_lib, game::root, game::index_dir);
    if !fresh {
        index::build_model_lookup(game::ml, game::ix);
        peds::build_peds(game::peds_lib, game::ix);
        index::save_snapshot(game::ix, game::ml, game::peds_lib, game::root, game::index_dir);
    }
    add(p, at);
    report("index.snapshot", p, str("models=", game::ml.models.count, " archetypes=", game::ml.archetypes.count,
                                     if fresh { " snapshot=loaded" } else { " snapshot=rebuilt" }));
    game::generation++;
    return true;
}

// The World page's open work: place list, grids, Load world's start.
fn open_page() -> float3 {
    var p = Phase {};
    var at = stamp();
    worldview::sorted_places();
    add(p, at);
    report("open.places", p, str("places=", worldview::place_rows.len));
    p = Phase {};
    at = stamp();
    worldview::build_grids();
    add(p, at);
    report("open.grids", p, str("hd_cells=", world::cell_count(worldview::grid0), " hd_cell_items=",
                                worldview::grid0.items.len, " lod_cells=", world::cell_count(worldview::grid1)));
    p = Phase {};
    at = stamp();
    let start, any = worldview::world_start();
    worldview::ensure_lookup();
    add(p, at);
    var where: u8[>..] = [];
    format(where, "x=", start.x as! i64, " y=", start.y as! i64, " found=", any);
    report("open.start", p, where);
    return start;
}

// Every chunk Load world wants from its start, nearest first.
fn settle(start: float3) -> dictionary<i64, bool> {
    var loaded = dictionary<i64, bool> {};
    var t = Totals {};
    var p = Phase {};
    let at = stamp();
    let want = worldview::wanted(pos_at(float2 { start.x, start.y }, START_HEIGHT));
    add(p, at);
    report("settle.wanted", p, str("chunks=", want.len));
    for key in want {
        load_chunk(key, t);
        loaded.insert(key, true);
    }
    report_totals("settle", t);
    return loaded;
}

// A straight flight east from the start at FLY_HEIGHT: per step, the
// chunks newly wanted are loaded and the ones no longer wanted dropped.
// Main-thread work per step is wanted() and classification; the rest is
// the workers'.
fn fly(start: float3, loaded: dictionary<i64, bool>&) {
    var t = Totals {};
    var steps: f64[>..] = [];
    var mains: f64[>..] = [];
    var wanted_phase = Phase {};
    for step in FLY_STEPS {
        let before = t.parse.cpu + t.classify.cpu + t.resolve.cpu + t.build.cpu + t.pack.cpu;
        let classify_before = t.classify.cpu;
        let camera = float2 { start.x + FLY_STEP * (step + 1), start.y };
        let w0 = stamp();
        let want = worldview::wanted(pos_at(camera, FLY_HEIGHT));
        let main0 = (cf_bench_thread_cpu_ns() - w0.cpu) / 1e6;
        add(wanted_phase, w0);
        var now = dictionary<i64, bool> {};
        for key in want {
            now.insert(key, true);
            if !loaded.contains(key) { load_chunk(key, t); loaded.insert(key, true); }
        }
        var gone: i64[>..] = [];
        loaded.each() { k, v => if !now.contains(k) { gone.push(k); } };
        for k in gone { loaded.remove(k); }
        steps.push(t.parse.cpu + t.classify.cpu + t.resolve.cpu + t.build.cpu + t.pack.cpu - before);
        mains.push(main0 + t.classify.cpu - classify_before);
    }
    report("fly.wanted", wanted_phase, str("steps=", FLY_STEPS));
    report_totals("fly", t);
    note("fly.step_cpu", spread(steps));
    note("fly.step_main_cpu", spread(mains));
}

fn spread(v: f64[>..]&) -> u8[>..] {
    sort(v) { a, b => a < b };
    var s: u8[>..] = [];
    if v.len == 0 { return s; }
    s.append("median_ms=");
    format_flt(s, v[v.len / 2], 2);
    s.append(" p95_ms=");
    format_flt(s, v[min(v.len - 1, (v.len * 95) / 100)], 2);
    s.append(" max_ms=");
    format_flt(s, v[v.len - 1], 2);
    return s;
}

// The first interior in the place list, loaded as one scene.
fn interior() {
    var row: i64 = -1;
    for r in worldview::place_rows { if game::ix.entries[r].tag == "it" { row = r; break; } }
    if row < 0 { return; }
    var t = Totals {};
    var at = stamp();
    let s = placement(row, t);
    var picked: world::MapEntity[>..] = [];
    add(t.parse, at);
    at = stamp();
    worldview::pick_place(parsed[s.first..s.first + s.count], picked);
    add(t.classify, at);
    t.chunks = 1;
    t.entities = s.count;
    t.picked = picked.len;
    build(picked, 0, render::CELL_SIZE, true, t);
    report_totals("interior", t);
}

// The chunks Load world settles on, as the messages the GPU takes
// (render::message, view 0), for tools/bench/render.goose to draw; and
// where the eye starts, in game space. False without an index.
var kept: render::MeshMsg[>..] = [];
var keeping = false;
var keep_key: i64 = 0;

fn settled_chunks(game_root: const u8[:], index_dir: const u8[:]) -> float3, bool {
    if !open_index(game_root, index_dir) { return float3_0, false; }
    let start = open_page();
    model::build_catalog(catalog, game::root);
    keeping = true;
    settle(start);
    keeping = false;
    return start, true;
}

struct AnchorSpan { first: i64, count: i64 }

var anchor_spans = dictionary<i64, AnchorSpan> {};
var anchors: float2[>..] = [];

// What World's LOD-links worker (gui/render/lod_links.goose) does when the
// page opens, on this thread: every map block read and parsed, each
// entity's anchor resolved, the blocks' bounds grown over their anchors;
// then the grids built again from those bounds, as the page does.
fn links() {
    let rss = proc_mb("VmRSS:");
    var l = world::LodLinks { .. };
    var lmp = world::MapPlacement { .. };
    var rows: i64[>..] = [];
    var slots: i64[>..] = [];
    var p = Phase {};
    var at = stamp();
    for e, i in game::ix.entries {
        if e.tag != "mp" || !index::has_bounds(e) { continue; }
        var path: u8[>..] = [];
        fsutil::join(path, game::root, index::archive_path(game::ix, e));
        world::clear_placement(lmp);
        let ok = carve::load(path, index::streams_of(game::ix, e), sys, gfx, false)
                 && world::parse_placement(carve::Res { sys: sys, gfx: gfx }, lmp);
        rows.push(i);
        slots.push(if ok { world::add_link_block(l, lmp) } else { -1 });
    }
    add(p, at);
    var grown = proc_mb("VmRSS:") - rss;
    report("links.parse", p, str("blocks=", rows.len, " entities=", l.entities.len, " rss_growth_mb=", grown as! i64));
    p = Phase {};
    at = stamp();
    world::resolve_anchors(l, render::CELL_SIZE);
    add(p, at);
    report("links.resolve", p, "");
    p = Phase {};
    at = stamp();
    var moved = 0;
    for row, k in rows {
        let slot = slots[k];
        if slot < 0 { continue; }
        let a = world::anchors_of(l, slot);
        anchor_spans.insert(row, AnchorSpan { first: anchors.len, count: a.len });
        anchors.append(a);
        let b = world::anchored_bounds(l, slot, game::ix.entries[row].bounds);
        if b.w > game::ix.entries[row].bounds.w + 1.0 { moved++; }
        worldview::anchored.insert(row, b);
        var cells: u64[>..] = [];
        world::changed_cells(l, slot, render::CELL_SIZE, cells);
        for c in cells { worldview::changed.insert(c, true); }
    }
    worldview::links_generation = game::generation;
    worldview::grids_generation = -1;
    add(p, at);
    var moved_entities = 0;
    for e, i in l.entities { if e.position != l.anchors[i] { moved_entities++; } }
    report("links.bounds", p, str("blocks_grown=", moved, " entities_moved=", moved_entities, " changed_cells=", worldview::changed.count));
    p = Phase {};
    at = stamp();
    worldview::build_grids();
    add(p, at);
    report("links.grids", p, str("hd_cells=", world::cell_count(worldview::grid0), " hd_cell_items=",
                                 worldview::grid0.items.len, " lod_cell_items=", worldview::grid1.items.len,
                                 " peak_mb=", proc_mb("VmHWM:") as! i64));
}

// `open_only`: the index and the page's open work, for an index without
// archives behind it (tools/bench's 1M-entry game). `with_links`: the LOD
// links first, so streaming bins by anchors.
fn run(game_root: const u8[:], index_dir: const u8[:], open_only: bool, with_links: bool = false) -> i32 {
    let all = stamp();
    if !open_index(game_root, index_dir) { print("world: no index for ", game_root, " in ", index_dir); return 1; }
    let start = open_page();
    if !open_only {
        var p = Phase {};
        let at = stamp();
        model::build_catalog(catalog, game::root);
        add(p, at);
        report("catalog", p, str("stores=", catalog.stores.len, " textures=", model::catalog_count(catalog)));
        if with_links { links(); }
        interior();
        var loaded = settle(start);
        if with_links {
            // What World would stream again had the links landed after this settle.
            var again = 0;
            loaded.each() { k, v => if worldview::binning_changed(k) { again++; } };
            print("world links.restream chunks=", again, " of=", loaded.count);
        }
        fly(start, loaded);
    }
    var total = Phase {};
    add(total, all);
    var s: u8[>..] = [];
    s.append("peak_mb=");
    format_flt(s, proc_mb("VmHWM:"), 0);
    report("total", total, s);
    return 0;
}
