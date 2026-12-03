// The World page's work on the index, without gfx or ui, so the world
// benchmark (tools/bench/world.goose) runs the page's own code: the place
// list, the map grids per LOD level, the chunks a camera wants, where Load
// world starts, and which entities a chunk draws (the index side of
// WorldViewModel.BuildChunk).

import std;
import vec;
import math;
import dictionary;
import gui.game;
import core.index.game_index;
import core.index.model_lookup;
import core.world.map_grid;
import core.world.map_placement;
import gui.render.streaming;
import gui.pages.world_bounds;
namespace worldview;

let MAX_BLOCK_RADIUS: f32 = 1500.0;
let MAX_ENTITIES = 120000;

fn is_place(e: index::Entry) -> bool { e.tag == "it" || e.tag == "mp" }

fn upper(c: u8) -> u8 { if c >= 'a' && c <= 'z' { c - 32 } else { c } }

fn contains_ci(hay: const u8[:], needle: const u8[:]) -> bool {
    if needle.len == 0 { return true; }
    if needle.len > hay.len { return false; }
    for i in hay.len - needle.len + 1 {
        var j = 0;
        while j < needle.len && upper(hay[i + j]) == upper(needle[j]) { j++; }
        if j == needle.len { return true; }
    }
    return false;
}

fn less_ci(a: const u8[:], b: const u8[:]) -> bool {
    for i in min(a.len, b.len) {
        let x = upper(a[i]);
        let y = upper(b[i]);
        if x != y { return x < y; }
    }
    return a.len < b.len;
}

// --- the place list ---------------------------------------------------------------

var place_rows: i64[>..] = [];        // every place, in list order
var place_rows_generation = -1;

// A place to sort: its row, whether it is an interior, its name upper-cased
// (in the sort's text) and that name's first 8 bytes big-endian and
// zero-padded, which order the names whenever they differ.
struct PlaceKey { row: i64, interior: bool, prefix: u64, at: i64, len: i64 }

fn name_prefix(upper_name: const u8[:]) -> u64 {
    var k: u64 = 0;
    for i in 8 { k = k << 8 | (if i < upper_name.len { upper_name[i] } else { 0 }); }
    return k;
}

// Every interior and map block, interiors first, then by name (less_ci's
// order: names compared upper-cased): sorted once per index, so a search
// only filters.
fn sorted_places() {
    if place_rows_generation == game::generation { return; }
    let ix .= game::ix;
    var text: u8[>..] = [];
    var keys: PlaceKey[>..] = [];
    for e, i in ix.entries {
        if !is_place(e) { continue; }
        let at = text.len;
        for c in index::name(ix, e) { text.push(upper(c)); }
        keys.push(PlaceKey { row: i, interior: e.tag == "it", prefix: name_prefix(text[at..]), at: at, len: text.len - at });
    }
    stable_sort(keys) { a, b =>
        if a.interior != b.interior { a.interior }
        else if a.prefix != b.prefix { a.prefix < b.prefix }
        else { compare(text[a.at..a.at + a.len], text[b.at..b.at + b.len]) < 0 }
    };
    place_rows.clear();
    for k in keys { place_rows.push(k.row); }
    place_rows_generation = game::generation;
}

// --- the map grids ------------------------------------------------------------------

var grid0 = world::MapGrid<i64> {};
var grid1 = world::MapGrid<i64> {};
var grid2 = world::MapGrid<i64> {};
var grid3 = world::MapGrid<i64> {};
var grid4 = world::MapGrid<i64> {};
var grids_generation = -1;

fn cells_near(level: i64, camera: float2, r: f32) -> world::GridCell[>..] {
    match level {
        0 => world::cells_within(grid0, camera, r),
        1 => world::cells_within(grid1, camera, r),
        2 => world::cells_within(grid2, camera, r),
        3 => world::cells_within(grid3, camera, r),
        _ => world::cells_within(grid4, camera, r),
    }
}

fn rows_of(level: i64, cell: world::GridCell) -> i64[>..] {
    var out: i64[>..] = [];
    match level {
        0 => out.append(world::items_of(grid0, cell)),
        1 => out.append(world::items_of(grid1, cell)),
        2 => out.append(world::items_of(grid2, cell)),
        3 => out.append(world::items_of(grid3, cell)),
        _ => out.append(world::items_of(grid4, cell)),
    }
    return out;
}

// HD cells hold the blocks small enough to be HD; the LOD levels hold all.
// Blocks a parse found to hold only HD entities (world::hd_only): LOD
// chunks skip them, so a LOD cell reads its LOD blocks rather than every
// block under it. A block not parsed yet is read.
var hd_only_rows = dictionary<i64, bool> {};
var hd_only_generation: i64 = -1;

fn learn_hd_rows(rows: const i64[:]) {
    if hd_only_generation != game::generation {
        hd_only_rows.clear();
        hd_only_generation = game::generation;
    }
    for r in rows { hd_only_rows.insert(r, true); }
}

// Drops the blocks known to be HD-only from a level > 0 chunk's rows.
fn skip_hd_rows(level: i64, rows: i64[>..]&) {
    if level == 0 || hd_only_generation != game::generation { return; }
    var w = 0;
    for r in rows { if !hd_only_rows.contains(r) { rows[w] = r; w++; } }
    rows.resize(w);
}

// Load entire map: every interior joins the HD cells at its place, and so
// does every map block however large (normally a block over
// MAX_BLOCK_RADIUS gives only its LOD models), so no prop is left out. An
// interior's props are HD models: it never joins the LOD cells.
var entire_map = false;

fn build_grids() {
    if grids_generation == game::generation { return; }
    let ix .= game::ix;
    var hd: i64[>..] = [];
    var all: i64[>..] = [];
    for e, i in ix.entries {
        if !index::has_bounds(e) { continue; }
        if e.tag == "it" && entire_map { hd.push(i); }
        if e.tag != "mp" { continue; }
        all.push(i);
        if e.bounds.w <= MAX_BLOCK_RADIUS || entire_map { hd.push(i); }
    }
    // Grown over the blocks' LOD anchors once the links are in (world_links).
    world::build(grid0, hd, render::CELL_SIZE) { r => block_bounds(r) };
    world::build(grid1, all, render::cell_size_of(1)) { r => block_bounds(r) };
    world::build(grid2, all, render::cell_size_of(2)) { r => block_bounds(r) };
    world::build(grid3, all, render::cell_size_of(3)) { r => block_bounds(r) };
    world::build(grid4, all, render::cell_size_of(4)) { r => block_bounds(r) };
    grids_generation = game::generation;
}

// Whether the LOD links bin some entity into or out of this chunk's cell
// differently than its position did: only such chunks stream again when
// the links arrive.
fn binning_changed(key: i64) -> bool {
    let c = render::chunk_at(key);
    return has_links() && changed.contains(world::cell_key(render::level_of(c.tier), c.cell.x, c.cell.y));
}

struct Want { key: i64, priority: f32 }

// WorldViewModel.Wanted: every chunk that should be shown from `p`, nearest first.
fn wanted(p: render::StreamPos) -> i64[>..] {
    var w: Want[>..] = [];
    for level in 0..render::MAX_LEVEL + 1 {
        for cell in cells_near(level, p.camera, render::reach_of(p, level)) {
            let d = render::near_of(p, cell, level);
            let first = if level == 0 { render::TIER_FAR } else { render::TIER_LOD + level - 1 };
            let last = if level == 0 { render::TIER_DETAIL } else { first };
            for tier in first..last + 1 {
                let key = render::chunk_key(render::Chunk { cell: cell, tier: tier });
                if !render::rendered(p, key, 0.0) { continue; }
                let priority: f32 = if level > 0 { 40.0 + d * 0.2 } else { d + tier * render::CELL_SIZE * 0.4 };
                w.push(Want { key: key, priority: priority });
            }
        }
    }
    stable_sort(w) { a, b => a.priority < b.priority };
    var out: i64[>..] = [];
    for x in w { out.push(x.key); }
    return out;
}

// --- where Load world starts ------------------------------------------------------

fn median(v: f32[>..]&) -> f32 {
    sort(v) { a, b => a < b };
    return v[clamp((0.5 * (v.len - 1)) as! i64, 0, v.len - 1)];   // truncates, as the C# (int) did
}

struct CellCount { x: i64, y: i64 }
fn ::hash(c: worldview::CellCount) -> u64 { hash_combine(hash(c.x), hash(c.y)) }

fn is_hd_block(e: index::Entry) -> bool { e.tag == "mp" && index::has_bounds(e) && e.bounds.w <= MAX_BLOCK_RADIUS }

// WorldViewModel.LoadWorldAsync's start: the median block of the densest
// square kilometre; false when no map block is indexed.
fn world_start() -> float3, bool {
    let ix .= game::ix;
    var counts = dictionary<CellCount, i64> {};
    for e in ix.entries {
        if !is_hd_block(e) { continue; }
        counts.update(CellCount { world::cell_coord(e.bounds.x / 1000.0), world::cell_coord(e.bounds.y / 1000.0) }, 0) { it += 1; };
    }
    if counts.count == 0 { return float3_0, false; }
    var best = CellCount { 0, 0 };
    var most: i64 = -1;
    counts.each() { k, n => if n > most { most = n; best = k; } };
    var xs: f32[>..] = [];
    var ys: f32[>..] = [];
    var zs: f32[>..] = [];
    for e in ix.entries {
        if !is_hd_block(e) { continue; }
        if world::cell_coord(e.bounds.x / 1000.0) != best.x || world::cell_coord(e.bounds.y / 1000.0) != best.y { continue; }
        xs.push(e.bounds.x);
        ys.push(e.bounds.y);
        zs.push(e.bounds.z);
    }
    return float3 { median(xs), median(ys), median(zs) }, true;
}

// --- classification (the index side of BuildChunk) -------------------------------

var cache_generation = -1;
var radii = dictionary<u32, f32> {};        // model radii the builds measured
var names = dictionary<u32, NameInfo> {};   // per archetype, from its model's name

// What an archetype's model name says: whether it has a model, whether
// that is named as a LOD, and the tier its name gives.
struct NameInfo { has_model: bool, lod_name: bool, tier: i64 }

// The model lookup comes with the index (game::ml, from its snapshot); what
// this page learned about the old one is dropped when it changes.
fn ensure_lookup() {
    if cache_generation == game::generation { return; }
    cache_generation = game::generation;
    radii.clear();
    names.clear();
}

fn name_info(archetype: u32) -> NameInfo {
    let have = names.get(archetype);
    if have { return have; }
    var info = NameInfo { has_model: false, lod_name: false, tier: render::TIER_LOD };
    let m = game::ml.models.get(archetype);
    if m {
        info.has_model = true;
        var n: u8[>..] = [];
        n.append(index::name(game::ix, game::ix.entries[m.entry]));
        info.lod_name = index::is_lod_name(n);
        to_lower(n);
        if find(n, "slod3") >= 0 || find(n, "slod4") >= 0 { info.tier = render::TIER_SLOD3; }
        else if find(n, "slod2") >= 0 { info.tier = render::TIER_SLOD2; }
        else if find(n, "slod") >= 0 { info.tier = render::TIER_SLOD1; }
    }
    names.insert(archetype, info);
    return info;
}

// ModelLookup.IsLodParent, with the name test remembered per archetype.
fn is_lod_parent(e: world::MapEntity) -> bool {
    if world::has_lod_level(e) { return world::is_lod(e); }
    if e.child_lod_distance > 0.0 { return true; }
    let info = name_info(e.archetype);
    return info.has_model && info.lod_name;
}

// WorldViewModel.LodTierOf: the LOD tier an entity streams in, NO_TIER for
// an HD model.
fn lod_tier_of(e: world::MapEntity) -> i64 {
    if world::has_lod_level(e) {
        return match e.level {
            Lod => render::TIER_LOD,
            Slod1 => render::TIER_SLOD1,
            Slod2 => render::TIER_SLOD2,
            Slod3, Slod4 => render::TIER_SLOD3,
            _ => render::NO_TIER,
        };
    }
    if !is_lod_parent(e) { return render::NO_TIER; }
    let lod = index::lod_distance(game::ml, e);
    let info = name_info(e.archetype);
    if lod <= 0.0 && info.has_model { return info.tier; }
    if lod <= 750.0 { return render::TIER_LOD; }
    if lod <= 1600.0 { return render::TIER_SLOD1; }
    if lod <= 3200.0 { return render::TIER_SLOD2; }
    return render::TIER_SLOD3;
}

// A model's radius: its archetype's, else what a build measured.
fn known_radius(archetype: u32) -> f32, bool {
    let r, ok = index::model_radius(game::ml, archetype);
    if ok { return r, true; }
    let learned = radii.get(archetype);
    if learned { return learned, true; }
    return 0.0, false;
}

// The entities of a chunk's cell that chunk `tier` draws: a LOD tier its
// own LOD entities, an HD tier the HD models of its size (or of unknown size).
fn pick_chunk(entities: const world::MapEntity[:], tier: i64, picked: world::MapEntity[>..]&) {
    let lod = tier >= render::TIER_LOD;
    for e in entities {
        let t = lod_tier_of(e);
        if lod {
            if t == tier { picked.push(e); }
            continue;
        }
        if t != render::NO_TIER { continue; }
        let r, known = known_radius(e.archetype);
        if known && render::hd_tier_of(r) != tier { continue; }
        picked.push(e);
    }
}

// A single place's entities: all but LOD parents, at most MAX_ENTITIES.
fn pick_place(entities: const world::MapEntity[:], picked: world::MapEntity[>..]&) {
    for e in entities {
        if is_lod_parent(e) { continue; }
        picked.push(e);
        if picked.len >= MAX_ENTITIES { break; }
    }
}
