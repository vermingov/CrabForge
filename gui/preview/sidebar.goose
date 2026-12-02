// The 3D Model Preview Sidebar's state (ModelPreviewViewModel.cs and the
// MainViewModel parts that drive it): what it shows, the loads it starts and
// their results, and when it opens and closes. Its drawing is
// gui/preview/pane.goose, its background work gui/preview/worker.goose.
//
// It opens on a 3D row picked in the Explorer, the Models tab or Favorites
// (UpdatePreviewForRow), closing the audio preview; the audio preview
// opening, or the Explorer going to another folder, closes it. It shows
// beside those three pages only, and keeps its toggles between loads.

import std;
import vec;
import core.index.game_index;
import core.index.model_lookup;
import core.index.asset_category;
import core.world.ordinal;
import core.world.scene;
import gui.game;
import gui.audio.player;
import gui.render.gpu;
import gui.explorer.rows;
import gui.explorer.state;
import gui.pages.favorites;
import gui.pages.models;
import gui.viewer.viewer;
import gui.preview.worker;
namespace preview;

// The pages the sidebar shows beside (ShowModelPreviewPane).
let PAGE_OTHER = 0;
let PAGE_EXPLORER = 1;
let PAGE_MODELS = 2;
let PAGE_FAVORITES = 3;

let NO_MODEL_TITLE = "No model selected";
let NO_MODEL_STATS = "No model loaded";
let SCENE_KEYS = "    WASD/ZQSD move, E/Space up, C down, Shift faster, Ctrl slower";

var open = false;
var loading = false;
var row: i64 = -1;                  // the index row shown (CurrentRow)
var scene_mode = false;             // IsSceneMode: Time and Water instead of nothing
var title: u8[>..];
var mesh_stats: u8[>..];
var texture_stats: u8[>..];
var archive_info: u8[>..];
var layer_triangles: i64[>..];      // per mesh, for the Layer list
var layer: i64 = 0;                 // the Layer list's choice: 0 All, k mesh k - 1
var load: i64 = 0;
var view_generation: i64 = 0;
var placement_summary: u8[>..];     // DescribePlacement's, while the scene builds

// What each page had selected when last looked at, and the Explorer's
// folder, so only a change acts.
var seen_rows: i64[4] = [-1; 4];
var seen_node: i64 = -1;
var seen_generation: i64 = -1;
var audio_was_open = false;

fn view() -> render::View& { render::views[render::VIEW_PREVIEW] }

fn is_model_category(c: index::Category) -> bool { modelsview::is_model_category(c) }

// ModelPreviewViewModel.IsPreviewable3D.
fn is_previewable(c: index::Category) -> bool {
    match c {
        World, MapPlacements, Interiors => true,
        _ => is_model_category(c),
    }
}

fn is_scene_category(c: index::Category) -> bool { match c { MapPlacements, Interiors => true, _ => false } }

fn reset_text() {
    title.clear();
    title.append(NO_MODEL_TITLE);
    mesh_stats.clear();
    mesh_stats.append(NO_MODEL_STATS);
    texture_stats.clear();
    archive_info.clear();
    layer_triangles.clear();
    layer = 0;
}

// ModelPreviewViewModel.Load: the row's model or scene into the view.
fn load_row(r: i64) {
    guard r >= 0 && r < game::ix.entries.len else { return; }
    let e = game::ix.entries[r];
    guard is_previewable(e.category) else { return; }
    load++;
    open = true;
    loading = true;
    row = r;
    scene_mode = is_scene_category(e.category);
    reset_text();
    title.clear();
    let er = explorer::Row { kind: explorer::RK_ENTRY, ref: r };
    let tags = explorer::row_tags(er);
    explorer::row_display(title, er, tags);
    mesh_stats.clear();
    mesh_stats.append(if scene_mode { "Loading world block..." } else { "Loading model..." });
    format(archive_info, index::archive_path(game::ix, e), " \xc2\xb7 ");
    explorer::format_size(archive_info, e.size);
    placement_summary.clear();

    // A new preview has no meshes until they load.
    render::clear_view(render::VIEW_PREVIEW);
    view_generation = render::begin_generation(render::VIEW_PREVIEW);
    view().world = scene_mode;
    let j = job(if e.tag == "it" || e.tag == "mp" { JOB_PLACEMENT } else { JOB_MODEL }, e);
    send(j);
}

fn job(kind: i64, e: index::Entry) -> Job {
    var path: u8[>..] = [];
    game::archive_file(e, path);
    return Job { kind: kind, load: load, generation: view_generation, root: copy(game::root),
                 index_generation: game::generation, path: copy(path), streams: index::streams_of(game::ix, e),
                 layer: -1, text: [], entities: [], sources: [] };
}

// A scene of `entities` built from their resolved sources.
fn scene_job(entities: const world::MapEntity[:], src: world::SceneSources&) -> Job {
    return Job { kind: JOB_SCENE, load: load, generation: view_generation, root: copy(game::root),
                 index_generation: game::generation, path: [], streams: copy(src.streams), layer: -1, text: copy(src.text),
                 entities: entities, sources: copy(src.rows) };
}

// Close: nothing shown, the view emptied, a load on its way dropped.
fn close() {
    load++;
    open = false;
    loading = false;
    row = -1;
    reset_text();
    render::clear_view(render::VIEW_PREVIEW);
    view_generation = render::begin_generation(render::VIEW_PREVIEW);
}

// OnSelectedGeometryChanged: the Layer list's choice k (0 for All).
fn set_layer(k: i64) {
    guard open && row >= 0 && k >= 0 && k <= layer_triangles.len && k != layer else { return; }
    layer = k;
    var j = job(JOB_LAYER, game::ix.entries[row]);
    j.layer = k - 1;
    send(j);
}

// A layer's label (MeshLayerItem.Label): "#1 · 1,234 tris".
fn layer_label(out: u8[>..]&, k: i64) {
    if k == 0 { out.append("All"); return; }
    format(out, "#", k, " \xc2\xb7 ");
    index::format_n0(out, layer_triangles[k - 1]);
    out.append(" tris");
}

// TimeOfDayText: hh:mm of the hour, wrapped into a day.
fn time_text(out: u8[>..]&, hours: f64) {
    let t = ((hours % 24.0) + 24.0) % 24.0;
    let h = t as! i64;
    let m = ((t - h) * 60.0) as! i64;
    format_uint(out, h as u64, 10, 2, '0');
    out.push(':');
    format_uint(out, m as u64, 10, 2, '0');
}

// --- results ---

// UpdateStats: "3 meshes · 1,200 verts · 400 tris", "2 textured · 3 materials".
fn take_model(d: const ModelDone&) {
    loading = false;
    mesh_stats.clear();
    texture_stats.clear();
    if d.failed.len > 0 { mesh_stats.append(d.failed); return; }
    if d.shown == 0 { mesh_stats.append("No displayable meshes"); return; }
    index::format_n0(mesh_stats, d.shown);
    mesh_stats.append(" meshes \xc2\xb7 ");
    index::format_n0(mesh_stats, d.vertices);
    mesh_stats.append(" verts \xc2\xb7 ");
    index::format_n0(mesh_stats, d.triangles);
    mesh_stats.append(" tris");
    index::format_n0(texture_stats, d.textured);
    texture_stats.append(" textured \xc2\xb7 ");
    index::format_n0(texture_stats, d.materials);
    texture_stats.append(" materials");
    // The layer list is the model's, kept while one layer shows.
    if layer_triangles.len == 0 { layer_triangles.append(d.mesh_triangles); }
}

// A block's entities are back: their models are resolved here, where the
// index is, and go back to be built. A block that did not parse shows
// nothing, as the C#'s preview fell through to the raw bytes.
fn take_placement(d: const PlacementDone&) {
    if !d.ok {
        loading = false;
        mesh_stats.clear();
        mesh_stats.append("No displayable meshes");
        return;
    }
    viewer::placement_summary(placement_summary, d.entities, d.rooms, d.portals, d.sets);
    var shown: world::MapEntity[>..] = [];
    index::finest_entities(game::ml, game::ix, d.entities, shown);
    var src = world::SceneSources {};
    world::resolve_sources(src, shown, game::ml, game::ix, game::root);
    let j = scene_job(shown, src);
    send(j);
}

// The scene's info line becomes MeshStats.
fn take_scene(d: const SceneDone&) {
    loading = false;
    mesh_stats.clear();
    mesh_stats.append(placement_summary);
    mesh_stats.append("    ");
    index::format_n0(mesh_stats, d.models);
    mesh_stats.append(" models loaded");
    if d.missing > 0 { mesh_stats.append(", "); index::format_n0(mesh_stats, d.missing); mesh_stats.append(" missing"); }
    mesh_stats.append(SCENE_KEYS);
}

fn poll_results() {
    loop {
        let d, got = qpoll<ModelDone>();
        if !got { break; }
        if d.load == load { take_model(d); }
    }
    loop {
        let d, got = qpoll<PlacementDone>();
        if !got { break; }
        if d.load == load { take_placement(d); }
    }
    loop {
        let d, got = qpoll<SceneDone>();
        if !got { break; }
        if d.load == load { take_scene(d); }
    }
}

// --- following the pages ---

// The entry a page has selected, -1 for none or for something else.
fn selected_row(page: i64) -> i64 {
    if page == PAGE_MODELS { return modelsview::selected_row(); }
    var r = explorer::Row { kind: -1, ref: -1 };
    let got = if page == PAGE_EXPLORER { explorer::current_row(r) } else if page == PAGE_FAVORITES { favview::current(r) } else { false };
    return if got && r.kind == explorer::RK_ENTRY { r.ref } else { -1 };
}

// UpdatePreviewForRow for a row a page just selected: a 3D row loads here
// and closes the audio preview; an audio or video row closes this (the
// Explorer's own pane shows it). Favorites act on model rows only.
fn row_selected(page: i64, r: i64) {
    guard r >= 0 && r < game::ix.entries.len else { return; }
    let e = game::ix.entries[r];
    if page == PAGE_FAVORITES && !is_model_category(e.category) { return; }
    if is_previewable(e.category) {
        load_row(r);
        if audioplay::is_open() { audioplay::close(); }
        return;
    }
    match e.kind {
        Audio, Video => { if open { close(); } },
        _ => {},
    }
}

fn page_index(page: i64) -> i64 { clamp(page, 0, 3) }

// Once a frame, before the page draws: the worker's results, the index
// changing, the page's selection and folder, the audio preview opening.
fn sync(page: i64) {
    poll_results();
    if seen_generation != game::generation {
        seen_generation = game::generation;
        for &s in seen_rows { s = -1; }
        seen_node = explorer::current;
        if open { close(); }
    }
    // Navigate: another folder closes both previews.
    if page == PAGE_EXPLORER && explorer::current != seen_node {
        if seen_node >= 0 {
            if open { close(); }
            if audioplay::is_open() { audioplay::close(); }
        }
        seen_node = explorer::current;
    }
    let audio = audioplay::is_open();
    if audio && !audio_was_open && open { close(); }
    audio_was_open = audio;

    let r = selected_row(page);
    let k = page_index(page);
    if r != seen_rows[k] {
        seen_rows[k] = r;
        row_selected(page, r);
    }
}

// ShowModelPreviewPane.
fn shown(page: i64) -> bool { open && page != PAGE_OTHER }

fn is_favorite() -> bool {
    guard row >= 0 else { return false; }
    let r = explorer::Row { kind: explorer::RK_ENTRY, ref: row };
    return explorer::row_tags(r).favorite;
}

// ToggleFavorite: a favorite is removed, anything else becomes one under its
// name (CurrentOriginalName, the display name).
fn toggle_favorite() {
    guard row >= 0 else { return; }
    let r = explorer::Row { kind: explorer::RK_ENTRY, ref: row };
    if is_favorite() { explorer::remove_favorite(r); }
    else { explorer::set_favorite(r, index::display(game::ix, game::ix.entries[row])); }
}
