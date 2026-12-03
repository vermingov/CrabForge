// The World page (WorldViewModel.cs and the World part of MainWindow.axaml):
// a searchable list of interiors and map blocks on the left, the 3D view
// on the right. Map blocks stream: the map is cut into grid cells per LOD
// level (HD cells of 200 m, LOD cells doubling up to SLOD3), the cells near
// the camera are built into scenes by workers, and cells far away or
// replaced by finer ones are dropped. Interiors load as one scene.

import std;
import vec;
import math;
import dictionary;
import gfx;
import ui;
import gui.theme;
import gui.icons;
import gui.game;
import core.index.game_index;
import core.index.model_lookup;
import core.netfmt;
import core.platform;
import core.world.map_grid;
import core.world.map_placement;
import core.world.scene;
import gui.render.camera;
import gui.render.gpu;
import gui.render.view;
import gui.render.mesh_data;
import gui.render.jobs;
import gui.render.streaming;
import gui.render.overlay;
import gui.pages.world_index;
import gui.pages.world_links;
import gui.gate;
namespace worldview;

let MAX_LISTED = 5000;
let GEOMETRY_BUDGET: i64 = 2048 << 20;
// Load entire map: every detail band reaches this many times as far, and
// the geometry may take a quarter of the RAM, until the GPU shows it is
// full (render::stalls): then the budget shrinks under what was loaded.
// Only what reaches past the game's own distances is held to it.
let ENTIRE_DETAIL: f32 = 2.5;
let ENTIRE_BUDGET_MAX: i64 = 6144 << 20;
let ENTIRE_BUDGET_MIN: i64 = 1024 << 20;
var entire_cap: i64 = ENTIRE_BUDGET_MAX;
var seen_stalls: i64 = 0;
let HYSTERESIS: f32 = 120.0;
let RETIRE_GRACE: f64 = 4.0;
let WHOLE_MAP_RADIUS = 16000;
let WORLD_START_RADIUS: f32 = 180.0;
let SEARCH_DEBOUNCE: f64 = 0.18;

let DAWN_HOUR: f64 = 6.75;
let DAY_HOUR: f64 = 13.0;
let SUNSET_HOUR: f64 = 18.25;
let NIGHT_HOUR: f64 = 23.0;

let FILTERS = ["All", "Interiors", "Map"];
let RADII = [700, 1500, 3000, 6000, 16000];
let RADIUS_LABELS = ["700", "1500", "3000", "6000", "16000"];
let HELP = "Left drag: look · Right drag: pan · Wheel: zoom · WASD/ZQSD: move · E/Space: up · C: down · Shift: faster · Ctrl: slower · Speed: move speed · F: First Person";
let FP_HELP = "FPS Mode · Click viewport for mouse look · WASD: move · Space: up · Ctrl: down · Shift: faster · Wheel: speed · Esc: release mouse · F: Orbit";
let FP_LABEL = "First Person (F)";
let FP_TIP = "Toggle First-Person fly camera (F) · WASD move · Space up · Ctrl down · Shift faster · Wheel speed · Esc release mouse";

let V = render::VIEW_WORLD;

// --- the place list -------------------------------------------------------------

var search: u8[..256] = "";
var filter = 0;
var radius_index = 2;
var places: i64[>..] = [];            // index rows shown
var selected: i64 = -1;               // index row
var list_info: u8[>..] = [];
var listed_search: u8[..256] = "";
var listed_filter = -1;
var listed_generation = -1;
var search_changed_at: f64 = 0.0;

fn radius() -> f32 { RADII[radius_index] }

// WorldViewModel.RefreshAsync.
fn refresh() {
    sorted_places();
    let ix .= game::ix;
    let q = trim(search);
    var all: i64[>..] = [];
    for i in place_rows {
        let e = ix.entries[i];
        if filter == 1 && e.tag != "it" { continue; }
        if filter == 2 && e.tag != "mp" { continue; }
        if q.len > 0 && !contains_ci(index::name(ix, e), q) { continue; }
        all.push(i);
    }
    places.clear();
    places.append(all[..min(all.len, MAX_LISTED)]);
    list_info.clear();
    index::format_n0(list_info, all.len);
    list_info.append(" places");
    if all.len > places.len {
        list_info.append(" (");
        index::format_n0(list_info, places.len);
        list_info.append(" shown)");
    }
    listed_search.clear();
    listed_search.append(search);
    listed_filter = filter;
    listed_generation = game::generation;
}

fn refresh_if_needed() {
    let now = gfx::time();
    if listed_search != search && listed_filter == filter && listed_generation == game::generation {
        if now - search_changed_at < SEARCH_DEBOUNCE { return; }
    }
    if listed_search != search || listed_filter != filter || listed_generation != game::generation { refresh(); }
    // The LOD links take a parse of every block: start it as the page opens,
    // so they are usually in before streaming starts and nothing restreams.
    if game::ix.entries.len > 0 { worldview::request_links(); }
}

// --- the 3D view's scene ----------------------------------------------------------

var scene_info: u8[>..] = [];
var loading_place = false;
var place_name: u8[..256] = "";
var place_interior = false;
var place_blocks = 0;
var info_set = false;

fn set_info(text: const u8[:]) {
    scene_info.clear();
    scene_info.append(text);
}

fn view() -> render::View& { render::views[V] }

// --- streaming --------------------------------------------------------------------

var streaming = false;
var generation: i64 = 0;
var failed_cells = 0;
var camera = float2 { 0.0, 0.0 };
var height: f32 = 0.0;
var loaded = dictionary<i64, i64> {};       // chunk key -> geometry bytes
var loading = dictionary<i64, bool> {};     // chunk key, parsing or building -> cancelled
var retiring = dictionary<i64, f64> {};     // chunk key -> since
var pumped_at: f64 = 0.0;

// The camera as streaming sees it.
fn pos() -> render::StreamPos {
    render::StreamPos { camera: camera, height: height, radius: radius(), detail: if entire_map { ENTIRE_DETAIL } else { 1.0 } }
}

fn geometry_budget() -> i64 {
    if !entire_map { return GEOMETRY_BUDGET; }
    return min(clamp(platform::physical_memory() / 4, GEOMETRY_BUDGET, ENTIRE_BUDGET_MAX), entire_cap);
}

// Shrinks the entire map's budget to 85% of what is loaded each time the
// GPU stalled since the last look.
fn learn_gpu_limit() {
    if render::stalls == seen_stalls { return; }
    seen_stalls = render::stalls;
    if !entire_map { return; }
    entire_cap = max(ENTIRE_BUDGET_MIN, min(entire_cap, total_bytes() * 85 / 100));
}

// What the budget may drop: the small-model tiers, and on the entire map
// whatever the game's own distances would not show.
fn budgeted(key: i64) -> bool {
    if is_optional(chunk_of(key).tier) { return true; }
    if !entire_map { return false; }
    var plain = pos();
    plain.detail = 1.0;
    return !render::rendered(plain, key, 0.0);
}

fn key_of(c: render::Chunk) -> i64 { render::chunk_key(c) }
fn chunk_of(key: i64) -> render::Chunk { render::chunk_at(key) }
fn is_lod_tier(tier: i64) -> bool { tier >= render::TIER_LOD }
fn is_optional(tier: i64) -> bool { tier == render::TIER_NEAR || tier == render::TIER_DETAIL }
fn size_of(level: i64) -> f32 { render::cell_size_of(level) }
fn chunk_distance(key: i64) -> f32 { render::chunk_distance(pos(), key) }
fn rendered(key: i64, slack: f32) -> bool { render::rendered(pos(), key, slack) }
fn overlaps(a: i64, b: i64) -> bool { render::overlaps(a, b) }

fn drop_chunk(key: i64) {
    loaded.remove(key);
    retiring.remove(key);
    render::remove_chunk(V, key);
}

// WorldViewModel.Retire: chunks no longer wanted go once what replaces them
// has loaded, or after a grace period.
fn retire(want: const i64[:]) {
    let now = gfx::time();
    var keys: i64[>..] = [];
    loaded.each() { k, b => keys.push(k); };
    var missing: i64[>..] = [];
    var have_missing = false;
    for k in keys {
        if rendered(k, HYSTERESIS) { continue; }
        var since = now;
        let s = retiring.get(k);
        if s { since = s; } else { retiring.insert(k, now); }
        let gone = now - since > RETIRE_GRACE || chunk_distance(k) > radius() + HYSTERESIS * 2.0;
        if !gone {
            if !have_missing {
                for w in want { if !loaded.contains(w) { missing.push(w); } }
                have_missing = true;
            }
            var covered = false;
            for m in missing { if overlaps(m, k) { covered = true; break; } }
            if covered { continue; }
        }
        drop_chunk(k);
    }
    var stale: i64[>..] = [];
    retiring.each() { k, s => if !loaded.contains(k) || rendered(k, HYSTERESIS) { stale.push(k); } };
    for k in stale { retiring.remove(k); }
}

fn evict() {
    var gone: i64[>..] = [];
    loading.each() { k, cancelled => if !cancelled && !rendered(k, HYSTERESIS) { gone.push(k); } };
    for k in gone { loading.insert(k, true); }
}

fn total_bytes() -> i64 {
    var total: i64 = 0;
    loaded.each() { k, b => total += b; };
    return total;
}

// A chunk loads in two steps: a worker reads its cell's map blocks, then the
// entities this tier draws, classified here against the model lookup, go
// back to a worker with their resolved sources to be built.
fn load_chunk(key: i64) {
    let c = chunk_of(key);
    let level = render::level_of(c.tier);
    var rows = rows_of(level, c.cell);
    skip_hd_rows(level, rows);
    var j = worldview::chunk_parse_job(rows);
    j.generation = generation;
    j.key = key;
    j.tier = c.tier;
    j.cell_x = c.cell.x;
    j.cell_y = c.cell.y;
    j.cell_size = size_of(level);
    render::send_job(j);
    loading.insert(key, false);
}

fn in_flight() -> i64 { loading.count }

// One chunk per worker: more would only queue, and a queued chunk the
// camera leaves is still built.
fn max_in_flight() -> i64 { render::worker_count() }

// WorldViewModel.Pump: starts the nearest missing chunks, within the
// in-flight limit and the geometry budget, then retires what is not wanted.
var waiting_for_links = false;

fn pump() {
    if !streaming || grids_generation != game::generation { return; }
    waiting_for_links = worldview::links_pending();
    if waiting_for_links { stream_info(); return; }
    pumped_at = gfx::time();
    learn_gpu_limit();
    let want = wanted(pos());
    var total = total_bytes();
    let budget = geometry_budget();
    var evictable: i64[>..<] = [];
    var have_evictable = false;
    for key in want {
        if in_flight() >= max_in_flight() { break; }
        if loaded.contains(key) || loading.contains(key) { continue; }
        if total >= budget && budgeted(key) {
            let d = chunk_distance(key);
            if !have_evictable {
                var keys: i64[>..] = [];
                loaded.each() { k, b => if budgeted(k) || !rendered(k, HYSTERESIS) { keys.push(k); } };
                stable_sort(keys) { a, b => chunk_distance(a) < chunk_distance(b) };
                for k in keys { evictable.push(k); }
                have_evictable = true;
            }
            while total >= budget && evictable.len > 0 && chunk_distance(evictable[evictable.len - 1]) > d {
                let farthest = evictable.pop();
                let b = loaded.get(farthest);
                if b { total -= b; }
                drop_chunk(farthest);
            }
            if total >= budget { continue; }
        }
        load_chunk(key);
    }
    retire(want);
    stream_info();
}

fn stream_info() {
    if !streaming { return; }
    let total = total_bytes();
    var hd = 0;
    var lod = 0;
    loaded.each() { k, b => if is_lod_tier(chunk_of(k).tier) { lod++; } else { hd++; } };
    var s: u8[>..] = [];
    s.append(if entire_map { "Entire map" } else { "Map streaming" });
    s.append(if waiting_for_links { " (preparing LOD links)    " } else { "    " });
    netfmt::fixed(s, camera.x, 0);
    s.append(", ");
    netfmt::fixed(s, camera.y, 0);
    s.append("    ");
    index::format_n0(s, hd);
    s.append(" detail + ");
    index::format_n0(s, lod);
    s.append(" LOD chunks");
    if loading.count > 0 { format(s, ", ", loading.count, " loading"); }
    s.append("    ");
    index::format_n0(s, total >> 20);
    s.append(" MB geometry");
    if total >= geometry_budget() { s.append(" (memory budget reached)"); }
    if failed_cells > 0 { format(s, "    ", failed_cells, " failed"); }
    set_info(s);
}

// Drops every chunk and every result still on its way.
fn stop_streaming() {
    generation = render::begin_generation(V);
    render::clear_view(V);
    loading.clear();
    loaded.clear();
    retiring.clear();
    streaming = false;
}

fn start_streaming(center: float3, label: const u8[:], camera_radius: f32) {
    stop_streaming();
    loading_place = false;
    worldview::request_links();
    build_grids();
    ensure_lookup();
    failed_cells = 0;
    streaming = true;
    camera = float2 { center.x, center.y };
    height = camera_radius * 1.5;
    let v .= view();
    v.world = true;
    v.cam.scene = false;
    v.reported = false;
    render::begin_streaming(v.cam, center, radius(), camera_radius);
    pump();
    game::set_status(str("World: streaming ", label));
}

fn update_camera(eye: float3, h: f32) {
    if !streaming { return; }
    camera = float2 { eye.x, eye.y };
    height = h;
    evict();
    pump();
}

// --- loading ----------------------------------------------------------------------

// WorldViewModel.LoadWorldAsync: the whole map, starting over its densest
// square kilometre. `entire`: Load entire map, with every interior and
// every prop, and the detail bands stretched (world_index's entire_map).
fn load_world(entire: bool) {
    let start, any = world_start();
    if !any {
        stop_streaming();
        set_info("No map blocks indexed.");
        return;
    }
    set_entire(entire);
    radius_index = RADII.len - 1;
    start_streaming(start, if entire { "the entire map" } else { "the whole map" }, WORLD_START_RADIUS);
}

// The HD grid differs between the modes, so it is built again.
fn set_entire(entire: bool) {
    if entire_map == entire { return; }
    entire_map = entire;
    worldview::grids_generation = -1;
}

// WorldViewModel.LoadAsync: a map block streams around itself, and so does
// an interior after Load entire map; otherwise an interior (or a block
// without bounds) loads as one scene. False for other rows.
fn load_place(row: i64) -> bool {
    let ix .= game::ix;
    if row < 0 || row >= ix.entries.len || !is_place(ix.entries[row]) { return false; }
    let e = ix.entries[row];
    let name = index::name(ix, e);
    let in_world = e.tag == "mp" || (e.tag == "it" && entire_map);
    if in_world && index::has_bounds(e) {
        start_streaming(float3 { e.bounds.x, e.bounds.y, e.bounds.z }, name, if e.tag == "it" { e.bounds.w } else { 0.0 });
        return true;
    }
    stop_streaming();
    loading_place = true;
    place_name.clear();
    place_name.append(name[..min(name.len, place_name.cap)]);
    place_interior = e.tag == "it";
    place_blocks = 1;
    let v .= view();
    v.world = true;
    v.cam.streaming = false;
    set_info(str("Loading ", name, "..."));
    ensure_lookup();
    let rows: i64[1] = [row];
    var j = render::resource_job(render::JOB_PARSE, rows);
    j.generation = generation;
    j.key = render::SINGLE_KEY;
    render::send_job(j);
    return true;
}

// Loads the indexed place of that name ("*" for the whole map).
fn load_by_name(name: const u8[:]) -> bool {
    if name == "*" { load_world(false); return true; }
    for e, i in game::ix.entries {
        if is_place(e) && index::name(game::ix, e).len == name.len && contains_ci(index::name(game::ix, e), name) { return load_place(i); }
    }
    game::set_status(str("'", name, "' is not an indexed place."));
    return false;
}

fn cancel_load() {
    if !loading_place { return; }
    generation = render::begin_generation(V);
    loading_place = false;
    set_info("Loading cancelled.");
}

// --- building chunks ----------------------------------------------------------------

var src = world::SceneSources {};

// Resolves `picked` and sends it to be built under `key`.
fn send_build(picked: const world::MapEntity[:], key: i64, tier: i64, cell_size: f32, interior: bool) {
    world::resolve_sources(src, picked, game::ml, game::ix, game::root);
    var known: f32[>..] = [];
    for row in src.rows {
        let r, ok = index::model_radius(game::ml, row.hash);
        known.push(if ok { r } else { -1.0 });
    }
    var j = render::build_job(picked, src, known);
    j.generation = generation;
    j.key = key;
    j.tier = tier;
    j.cell_size = cell_size;
    j.interior = interior;
    render::send_job(j);
}

// A chunk's entities are back: the ones its tier draws go to be built.
fn chunk_parsed(m: const render::ParsedMsg&) {
    var cancelled = true;
    let state = loading.get(m.key);
    if state { cancelled = state; } else { return; }
    if cancelled {
        loading.remove(m.key);
        return;
    }
    let c = chunk_of(m.key);
    var picked: world::MapEntity[>..] = [];
    pick_chunk(m.entities, c.tier, picked);
    if picked.len == 0 {
        loading.remove(m.key);
        loaded.insert(m.key, 0);
        return;
    }
    send_build(picked, m.key, c.tier, size_of(render::level_of(c.tier)), false);
}

// The place's entities are back: all but LOD parents go to be built.
fn place_parsed(m: const render::ParsedMsg&) {
    place_skipped = m.skipped;
    var picked: world::MapEntity[>..] = [];
    pick_place(m.entities, picked);
    send_build(picked, render::SINGLE_KEY, 0, render::CELL_SIZE, place_interior);
}

var place_skipped = 0;

// Takes the workers' answers. Called only once the meshes they sent before
// them are uploaded, so a cancelled chunk can be dropped for good.
// The LOD links are in. Only chunks whose cell the anchors bin some entity
// into or out of are dropped and stream again; the rest stay as built.
fn links_arrived() {
    if !worldview::take_links() {
        if waiting_for_links && !worldview::links_pending() { pump(); }
        return;
    }
    var keys: i64[>..] = [];
    loaded.each() { k, b => keys.push(k); };
    loading.each() { k, cancelled => if !cancelled { keys.push(k); } };
    worldview::grids_generation = -1;
    build_grids();
    for k in keys {
        if !worldview::binning_changed(k) { continue; }
        if loading.contains(k) { loading.insert(k, true); }
        drop_chunk(k);
    }
    if streaming { pump(); }
}

fn poll_results() {
    if render::poll() { return; }
    links_arrived();
    loop {
        let p, got = qpoll<render::WorldProgress>();
        if !got { break; }
        if p.generation != generation || !loading_place { continue; }
        var s: u8[>..] = [];
        format(s, "Loading ", place_name, ": models ");
        index::format_n0(s, p.done);
        s.push('/');
        index::format_n0(s, p.total);
        s.append("...");
        set_info(s);
    }
    var changed = false;
    loop {
        let m, got = qpoll<render::ParsedMsg>();
        if !got { break; }
        if m.generation != generation { continue; }
        learn_hd_rows(m.hd_rows);
        if m.key == render::SINGLE_KEY {
            if loading_place { place_parsed(m); }
            continue;
        }
        chunk_parsed(m);
        changed = true;
    }
    loop {
        let d, got = qpoll<render::WorldDone>();
        if !got { break; }
        for l in d.learned { radii.insert(l.hash, l.radius); }
        if d.generation != generation {
            if !d.place { render::remove_chunk(V, d.key); }
            continue;
        }
        if d.place {
            loading_place = false;
            place_done(d);
            continue;
        }
        var was_cancelled = true;
        let c = loading.get(d.key);
        if c { was_cancelled = c; }
        loading.remove(d.key);
        changed = true;
        if was_cancelled { render::remove_chunk(V, d.key); continue; }
        if !d.ok { failed_cells++; }
        loaded.insert(d.key, d.bytes);
    }
    if changed { pump(); }
}

fn place_done(d: const render::WorldDone&) {
    var s: u8[>..] = [];
    format(s, place_name, "    ");
    if place_interior { s.append("interior"); } else { format(s, place_blocks, " map blocks within ", RADII[radius_index], " m"); }
    s.append("    ");
    index::format_n0(s, d.instances);
    s.append(" objects    ");
    index::format_n0(s, d.models);
    s.append(" models");
    if d.missing > 0 { s.append(" ("); index::format_n0(s, d.missing); s.append(" missing)"); }
    if place_skipped > 0 { s.append(", "); index::format_n0(s, place_skipped); s.append(" unreadable blocks skipped"); }
    set_info(s);
    game::set_status(str("World: ", s));
}

// --- View menu hooks --------------------------------------------------------------

fn time_of_day() -> f64 { render::views[V].time_of_day }
fn set_time_of_day(hours: f64) { render::views[V].time_of_day = hours; }
fn show_water() -> bool { render::views[V].show_water }
fn toggle_water() { render::views[V].show_water = !render::views[V].show_water; }
fn is_time(hours: f64) -> bool { abs(time_of_day() - hours) < 0.01 }

// The menu's names for the presets (WorldViewModel.SetTime / IsDawn...):
// "dawn", "day", "sunset", "night", or "" when the hour is none of them.
fn time_preset() -> const u8[:] {
    if is_time(DAWN_HOUR) { return "dawn"; }
    if is_time(DAY_HOUR) { return "day"; }
    if is_time(SUNSET_HOUR) { return "sunset"; }
    if is_time(NIGHT_HOUR) { return "night"; }
    return "";
}

fn set_time_preset(name: const u8[:]) {
    set_time_of_day(if name == "dawn" { DAWN_HOUR } else if name == "sunset" { SUNSET_HOUR } else if name == "night" { NIGHT_HOUR } else { DAY_HOUR });
}

// MainViewModel.OpenInWorld, after the caller switched to World mode.
fn open_in_world(entry: i64) -> bool {
    if load_place(entry) { return true; }
    game::set_status("Open in World works on interiors and map placements.");
    return false;
}

// --- drawing ----------------------------------------------------------------------

fn is_loading() -> bool { loading_place || (streaming && loading.count > 0) }

// The side panel as MainWindow.axaml stacks it: Load world, the search,
// the filter and radius, Load selected and Cancel, then the places.
fn side(ctx: ui::Context, h: f32) {
    let x = render::MARGIN;
    let w = render::SIDE_W - 2.0 * render::MARGIN;
    let half = (w - render::GAP) * 0.5;
    let cancel_w = ceil(ui::text_width(theme::fonts.text, "Cancel")) + 16.0;
    let y_search = render::MARGIN + render::BUTTON_H + render::GAP;
    let y_combos = y_search + render::BOX_H + render::GAP;
    let y_load = y_combos + render::BOX_H + render::GAP;
    let y_speed = y_load + render::BUTTON_H + render::GAP;
    let top_h = y_speed + render::BOX_H + render::MARGIN;
    ui::layout_space_begin(ctx, ui::STATIC, top_h, 8);

    ui::layout_space_push(ctx, ui::rect(x, render::MARGIN, half, render::BUTTON_H));
    if ui::widget_is_hovered(ctx) { theme::show_tip(ctx, "Fly over the whole map; detail loads as you get closer"); }
    if ui::button_label(ctx, "Load world") { load_world(false); }
    ui::layout_space_push(ctx, ui::rect(x + half + render::GAP, render::MARGIN, half, render::BUTTON_H));
    if ui::widget_is_hovered(ctx) { theme::show_tip(ctx, "Everything: every map block, interior and prop in place, full detail as far as memory allows"); }
    if render::accent_button(ctx, "Load entire map") { load_world(true); }

    ui::layout_space_push(ctx, ui::rect(x, y_search, w, render::BOX_H));
    if render::search_field(ctx, search, "Search places (house, gas, interior...)") { search_changed_at = gfx::time(); }

    ui::layout_space_push(ctx, ui::rect(x, y_combos, half, render::BOX_H));
    theme::combo_box(ctx, FILTERS, filter, "Show interiors, map blocks or both");
    ui::layout_space_push(ctx, ui::rect(x + half + render::GAP, y_combos, half, render::BOX_H));
    if theme::combo_box(ctx, RADIUS_LABELS, radius_index, "Map: view distance in metres (game LOD models beyond 300 m)") {
        if streaming { evict(); pump(); }
    }

    ui::layout_space_push(ctx, ui::rect(x, y_load, w - render::GAP - cancel_w, render::BUTTON_H));
    if ui::button_label(ctx, "Load selected") { load_place(selected); }
    ui::layout_space_push(ctx, ui::rect(x + w - cancel_w, y_load, cancel_w, render::BUTTON_H));
    let busy = loading_place;
    if !busy { theme::disable_begin(ctx); }
    if ui::button_label(ctx, "Cancel") { cancel_load(); }
    if !busy { theme::disable_end(ctx); }

    // Not in the C#: the movement speed every 3D view has here, under its controls.
    ui::layout_space_push(ctx, ui::rect(x, y_speed, w, render::BOX_H));
    render::speed_combo(ctx);
    ui::layout_space_end(ctx);

    let list_h = max(theme::ROW_H, h - top_h - render::FOOTER_H);
    ui::layout_row_dynamic(ctx, list_h, 1);
    let ix .= game::ix;
    let lv, open = theme::list_begin(ctx, "world_places", places.len);
    if open {
        for i in lv.begin..lv.end {
            let row = places[i];
            let e = ix.entries[row];
            let interior = e.tag == "it";
            let picked, twice = render::list_row(ctx, if interior { icons::HOUSE } else { icons::MAP }, index::name(ix, e),
                                                 if interior { "Interior" } else { "Map" }, row == selected);
            if picked { selected = row; }
            if twice { load_place(row); }
        }
        theme::list_end(ctx);
    }
    render::list_footer(ctx, list_info);
}

// The First Person toggle at the view's top right, 8 in. Its place is kept
// out of the view's mouse, so a click on it neither looks nor holds the mouse.
fn first_person_pill(ctx: ui::Context, r: ui::Rect) {
    let v .= view();
    let w = theme::button_w(theme::PILL, "", FP_LABEL);
    let at = ui::rect(r.x + r.w - 8.0 - w, r.y + 8.0, w, theme::PILL.h);
    v.pointer.keep_out = at;
    ui::layout_space_begin(ctx, ui::STATIC, 0.0, 1);
    let local = ui::layout_space_to_local(ctx, float2 { at.x, at.y });
    ui::layout_space_push(ctx, ui::rect(local.x, local.y, at.w, at.h));
    if theme::pill(ctx, "", FP_LABEL, v.cam.first_person, FP_TIP) {
        render::set_first_person(v, !v.cam.first_person);
        if v.cam.first_person { v.pointer.focused = true; }
    }
    ui::layout_space_end(ctx);
}

fn overlays(ctx: ui::Context, r: ui::Rect) {
    render::stats_box(ctx, r, render::views[V].stats);
    if is_loading() { render::busy_bar(ctx, r); }
    first_person_pill(ctx, r);
    render::info_bar(ctx, r, scene_info, if view().cam.first_person { FP_HELP } else { HELP });
}

fn draw(ctx: ui::Context, w: f32, h: f32) {
    if !info_set { set_info("Pick an interior or a map block, then Load."); info_set = true; }
    if listed_generation != game::generation && streaming { stop_streaming(); }
    refresh_if_needed();
    poll_results();
    let v .= view();
    v.world = streaming || v.has_single;
    if v.moved {
        v.moved = false;
        update_camera(v.eye, v.height);
    }
    if streaming && in_flight() < max_in_flight() && gfx::time() - pumped_at > 0.25 { pump(); }

    let page = render::page_style(ctx);
    ui::push_style(ctx, page);
    ui::layout_row_begin(ctx, ui::STATIC, h, 3);
    ui::layout_row_push(ctx, render::SIDE_W);
    if ui::group_begin(ctx, "world_side", ui::WINDOW_NO_SCROLLBAR) {
        side(ctx, h);
        ui::group_end(ctx);
    }
    ui::layout_row_push(ctx, render::SPLIT_W);
    render::splitter(ctx);
    ui::layout_row_push(ctx, max(1.0, w - render::SIDE_W - render::SPLIT_W));
    let r = render::view_widget(ctx, V);
    ui::layout_row_end(ctx);
    ui::pop_style(ctx);
    overlays(ctx, r);
}
