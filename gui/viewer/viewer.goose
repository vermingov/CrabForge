// The viewer (ViewerWindow and PreviewViewModel): one item of the current
// folder in full, with < and > through the folder. gfx has one OS window,
// so it is a large Nuklear window over the main one, drawn by draw() after
// the main window each frame.
//
// The Explorer hands over the folder's items (begin_items, add_entry,
// add_texture, show) or a single entry (open). What an item holds is read
// and decoded by loader.goose's worker; the views are view_*.goose.

import std;
import math;
import os;
import dictionary;
import gfx;
import ui;
import audio;
import core.platform;
import core.netfmt;
import core.carve.carver;
import core.index.game_index;
import core.index.asset_category;
import core.index.model_lookup;
import core.ttpf.texture;
import core.shaders.ps09;
import gui.theme;
import gui.icons;
import gui.game;
import gui.dialog;
import gui.gate;
import gui.dialogs.common;
import gui.dialogs.favorite;
import gui.stores.favorites;
import gui.stores.settings_stores;
import gui.audio.player;
import gui.audio.waveform;
import gui.audio.rows;
import gui.render.gpu;
import gui.render.view;
import gui.render.pointer;
import gui.render.camera;
import gui.render.overlay;
import gui.explorer.rows;
import gui.viewer.logic;
import gui.viewer.loader;
import gui.viewer.view_text;
import gui.viewer.view_image;
import gui.viewer.view_audio;
import gui.viewer.view_shader;
import gui.viewer.view_video;
import gui.viewer.exporting;
import gui.viewer.tools;
import gui.viewer.thumbs;
import gui.viewer.video_pane;
namespace viewer;

let ITEM_ENTRY = 1;
let ITEM_TEXTURE = 2;
let ITEM_TEXT = 3;

// One thing the viewer can show: a row of game::ix.entries (ITEM_ENTRY); a
// texture of the TTPF store whose path is item_text[path_at..][..path_len]
// (ITEM_TEXTURE); or show_text's text, called item_text[path_at..]
// [..path_len] (ITEM_TEXT).
struct Item { kind: i64, row: i64, path_at: i64, path_len: i64, tex: ttpf::TtpfTexture }

var items: Item[>..];
var item_text: u8[>..];
var given_info: u8[>..];            // what show_text was given
var given_text: u8[>..];
var current: i64 = 0;
var shown = false;
// Set when the window was closed with its X, so it is shown again on the next open.
var was_closed = false;

var gen: i64 = 0;
var mode = MODE_NONE;
var info: u8[>..];
var status: u8[>..];
var title: u8[>..];
var body: u8[>..];                  // text, hex dump, video metadata or placement listing
var data: u8[>..];                  // the entry's bytes, for export and later views
var is_placement = false;
var text_view = TextView { id: "viewer-text" };
var has_texture = false;            // a decoded texture (C# _texture), exported as PNG

struct DictTexture { name: u8[..128], width: u32, height: u32, format: u8[..32] }
var dict: DictTexture[>..];
var dict_selected: i64 = -1;
var dict_scroll_to = -1;

// MeshLayerItem: `textured` as loaded (its subtitle), `textured_now` after
// the texture slot chosen; `slot` is -1 for the mesh's own texture, k for
// texture slot k, `slots` for none.
struct MeshLayer { triangles: i64, vertices: i64, shader: u32, slots: i64, textured: bool, textured_now: bool,
                   visible: bool, slot: i64 }
var layers: MeshLayer[>..];
var textured_only = false;
var mesh_panel = false;
var model_view_gen: i64 = 0;
var model_worker_started = false;

struct Worker { gen: i64, id: i64 }
var workers: Worker[>..];

var lookup = index::ModelLookup {};
var lookup_generation: i64 = -1;

let WIN = "viewer";
// ViewerWindow's measures: a 1000 by 720 window, at least 480 by 320; the
// toolbar (Padding 4,3 round 28 px tools, 50 px where the volume slider
// is) over a 1 px rule; the info bar (Padding 8,3) under one; the
// StackPanels' Spacing 2 between tools.
let WIN_W: f32 = 1000.0;
let WIN_H: f32 = 720.0;
let WIN_MIN_W: f32 = 480.0;
let WIN_MIN_H: f32 = 320.0;
let BAR_PAD: f32 = 3.0;
let TOOLS_H: f32 = 28.0;
let SLIDER_TOOLS_H: f32 = 50.0;
let INFO_H: f32 = 22.0;
let TOOL_SPACING: f32 = 2.0;
let FAV_PURPOSE: i64 = 7701;
let RENAME_PURPOSE: i64 = 7702;

fn is_open() -> bool { shown }

fn item_path(it: Item) -> const u8[:] { item_text[it.path_at..it.path_at + it.path_len] }

fn begin_items() {
    items.clear();
    item_text.clear();
}

fn add_entry(row: i64) {
    guard row >= 0 && row < game::ix.entries.len else { return; }
    items.push(Item { kind: ITEM_ENTRY, row: row, path_at: 0, path_len: 0, tex: default<ttpf::TtpfTexture>() });
}

// A texture of the store at `store_path`, found there again by its hash.
fn add_texture(store_path: const u8[:], t: ttpf::TtpfTexture) {
    let at = item_text.len;
    item_text.append(store_path);
    items.push(Item { kind: ITEM_TEXTURE, row: -1, path_at: at, path_len: store_path.len, tex: t });
}

// Opens the window on item `i` of the list begun with begin_items.
fn show(i: i64) {
    guard i >= 0 && i < items.len else { return; }
    shown = true;
    current = i;
    reset_for_item();
    start_load();
}

// The viewer on one entry, with nothing to step to.
fn open(row: i64) {
    begin_items();
    add_entry(row);
    show(0);
}

// PreviewViewModel.ShowText: the window on a text of the caller's, titled
// `title` with `info` in the bottom bar (Properties: the archive's name and
// "Archive properties").
fn show_text(title: const u8[:], info_line: const u8[:], text: const u8[:]) {
    begin_items();
    item_text.append(title);
    items.push(Item { kind: ITEM_TEXT, row: -1, path_at: 0, path_len: title.len, tex: default<ttpf::TtpfTexture>() });
    given_info.clear();
    given_info.append(info_line);
    given_text.clear();
    given_text.append(text);
    show(0);
}

// Escape, from inside the window being built, leaves the closing of its
// Nuklear window until after ui::end, as the ui layer requires.
var building = false;
var close_after_end = false;

fn close_viewer(ctx: ui::Context) {
    render::set_first_person(render::views[render::VIEW_MODEL], false);
    shown = false;
    gen++;
    stop_viewer_audio();
    cleanup_video();
    if building { close_after_end = true; } else { ui::window_close(ctx, WIN); }
    was_closed = true;
}

fn item() -> Item { items[current] }
fn is_entry() -> bool { items.len > 0 && item().kind == ITEM_ENTRY }
fn entry() -> index::Entry { game::ix.entries[item().row] }

// IndexEntry.Name, as export names use it.
fn entry_name(out: u8[>..]&) { out.append(index::name(game::ix, entry())); }

// RowItem.Name: the entry's display name, or a texture's hash.
fn item_name(out: u8[>..]&) {
    let it = item();
    if it.kind == ITEM_ENTRY { out.append(index::display(game::ix, entry())); }
    else if it.kind == ITEM_TEXT { out.append(item_path(it)); }
    else { out.append(ttpf::hash_hex(it.tex)); }
}

fn favorite_key(out: u8[>..]&) {
    let it = item();
    if it.kind == ITEM_ENTRY {
        let e = entry();
        stores::key_of_entry(out, index::archive_path(game::ix, e), e.offset);
    } else if it.kind == ITEM_TEXTURE {
        stores::key_of_texture(out, item_path(it), it.tex.hash, game::root);
    }
}

fn can_favorite() -> bool { items.len > 0 && item().kind != ITEM_TEXT }

// UpdateFavoriteState: the title, with a favorite's or custom label.
fn refresh_title() {
    title.clear();
    var name: u8[>..] = [];
    item_name(name);
    var key: u8[>..] = [];
    favorite_key(key);
    let p, fav = stores::favorite(key);
    let label = if fav { stores::fav_field(p, stores::FAV_LABEL) } else { stores::label_of(key) };
    if label.len > 0 && label != name { format(title, label, " [", name, "]"); } else { title.append(name); }
}

fn favorite_label(out: u8[>..]&) {
    var key: u8[>..] = [];
    favorite_key(key);
    let p, fav = stores::favorite(key);
    out.append(if fav { stores::fav_field(p, stores::FAV_LABEL) } else { stores::label_of(key) });
}

fn is_favorite() -> bool {
    var key: u8[>..] = [];
    favorite_key(key);
    return stores::is_favorite(key);
}

// NavigateBy's reset of everything the last item left.
fn reset_for_item() {
    gen++;
    stop_viewer_audio();
    cleanup_video();
    clear_tracks();
    clear_picture();
    reset_channels();
    reset_zoom();
    clear_shaders();
    data.clear();
    body.clear();
    reset_text(text_view);
    dict.clear();
    dict_selected = -1;
    layers.clear();
    textured_only = false;
    has_texture = false;
    is_placement = false;
    status.clear();
    info.clear();
    info.append("Loading...");
    mode = MODE_NONE;
    refresh_title();
}

fn navigate_by(delta: i64) {
    guard items.len > 1 else { return; }
    let next = current + delta;
    guard next >= 0 && next < items.len else { return; }
    current = next;
    reset_for_item();
    start_load();
}

// Model jobs go to the one worker with the texture catalog, the rest to a
// worker of their own.
fn spawn_job(job: LoadJob) {
    if is_model_job(job) {
        if !model_worker_started {
            thread_spawn(model_worker);
            model_worker_started = true;
        }
        qput(copy(job));
        return;
    }
    let id = thread_spawn(load_worker, copy(job));
    workers.push(Worker { gen: job.gen, id: id });
}

// A job for the current entry, carrying the mesh panel's state for a model.
fn entry_job(kind: i64, pick: i64, out: const u8[:]) -> LoadJob {
    let e = entry();
    var path: u8[>..] = [];
    game::archive_file(e, path);
    var job_entry = e;
    job_entry.first_stream = 0;
    var show: u8[>..] = [];
    var slots: i64[>..] = [];
    for l in layers {
        show.push(if l.visible { 1 } else { 0 });
        slots.push(if l.slot >= 0 { l.slot } else { -1 });
    }
    return LoadJob { gen: gen, job: kind, path: path, out: out, entry: job_entry,
                     streams: index::streams_of(game::ix, e), pick: pick, hash: 0, root: copy(game::root),
                     index_generation: game::generation, show: copy(show), slots: copy(slots), textured_only: textured_only };
}

fn start_load() {
    let it = item();
    if it.kind == ITEM_TEXT {
        body.append(given_text);
        info.clear();
        info.append(given_info);
        mode = MODE_TEXT;
        return;
    }
    if it.kind == ITEM_TEXTURE {
        spawn_job(LoadJob { gen: gen, job: JOB_TTPF, path: item_path(it), out: [], entry: index::Entry { .. },
                            streams: [], pick: 0, hash: it.tex.hash, root: [], index_generation: 0, show: [], slots: [],
                            textured_only: false });
        return;
    }
    let e = entry();
    if index::is_model(e.category) {
        // NavigateBy cleared Meshes: the last model is not shown while this one loads.
        render::clear_view(render::VIEW_MODEL);
        model_view_gen = render::begin_generation(render::VIEW_MODEL);
    }
    spawn_job(entry_job(JOB_ENTRY, model_view_gen, ""));
}

fn show_dict_texture(i: i64) {
    guard i >= 0 && i < dict.len && is_entry() else { return; }
    dict_selected = i;
    info.clear();
    format(info, dict.len, " textures    ", dict[i].name, "    decoding...");
    spawn_job(entry_job(JOB_DICT, i, ""));
}

// A worker posts its Loaded last; the rest of a load is in by then.
fn reap(g: i64) {
    for w, i in workers {
        if w.gen == g {
            thread_wait(w.id);
            remove_at(workers, i);
            return;
        }
    }
}

fn ensure_lookup() {
    if lookup_generation == game::generation { return; }
    index::build_model_lookup(lookup, game::ix);
    lookup_generation = game::generation;
}

fn hash8(out: u8[>..]&, h: u32) { out.append("0x"); format_uint(out, h, 16, 8, '0'); }

fn pad_right(out: u8[>..]&, s: const u8[:], n: i64) { out.append(s); for i in max(0, n - s.len) { out.push(' '); } }

// "{v,width:F<decimals>}": right-aligned in `width`.
fn fixed(out: u8[>..]&, v: f32, width: i64, decimals: i64) {
    var s: u8[>..] = [];
    netfmt::fixed(s, v, decimals);
    for i in max(0, width - s.len) { out.push(' '); }
    out.append(s);
}

// DescribePlacement's summary line; a block with rooms is an interior.
fn placement_summary(out: u8[>..]&, entities: const world::MapEntity[:], rooms: i64, portals: i32, sets: i64) {
    ensure_lookup();
    var resolved = 0;
    for e in entities { if lookup.models.contains(e.archetype) { resolved++; } }
    let interior = rooms > 0;
    out.append(if interior { "Interior    " } else { "Map placement    " });
    index::format_n0(out, entities.len);
    out.append(" objects (");
    index::format_n0(out, resolved);
    out.append(" with a known model)");
    if interior { format(out, "    ", rooms, " rooms    ", portals, " portals    ", sets, " entity sets"); }
}

// DescribePlacement: the summary and the entity table, names from the index.
fn describe_placement(p: const LoadedPlacement&) {
    var summary: u8[>..] = [];
    placement_summary(summary, p.entities, p.rooms.len, p.portals, p.sets.len);
    let interior = p.rooms.len > 0;
    body.clear();
    format_replaced(body, summary, "    ", "\n");
    body.append("\n\n");
    if interior {
        body.append("Rooms:        ");
        for r, i in p.rooms { if i > 0 { body.append("  "); } hash8(body, r); }
        body.append("\nEntity sets:  ");
        for s, i in p.sets { if i > 0 { body.append("  "); } hash8(body, s); }
        body.append("\n\n");
    }
    body.append("    #  ");
    pad_right(body, "Model", 48);
    body.push(' ');
    pad_right(body, "Position (x, y, z)", 30);
    body.push(' ');
    pad_right(body, "Rotation (x, y, z, w)", 30);
    body.append(" Scale\n");
    var name: u8[>..] = [];
    for e, i in p.entities {
        var num: u8[>..] = [];
        format(num, i);
        for k in max(0, 5 - num.len) { body.push(' '); }
        body.append(num);
        body.append("  ");
        name.clear();
        let m = lookup.models.get(e.archetype);
        if m { index::model_ref_name(name, game::ix, m); } else { hash8(name, e.archetype); }
        pad_right(body, name, 48);
        body.push(' ');
        fixed(body, e.position.x, 9, 2);
        body.push(' ');
        fixed(body, e.position.y, 9, 2);
        body.push(' ');
        fixed(body, e.position.z, 9, 2);
        body.append("   ");
        fixed(body, e.rotation.x, 6, 2);
        body.push(' ');
        fixed(body, e.rotation.y, 6, 2);
        body.push(' ');
        fixed(body, e.rotation.z, 6, 2);
        body.push(' ');
        fixed(body, e.rotation.w, 6, 2);
        body.append("   ");
        netfmt::fixed(body, e.scale_xy, 2);
        body.push('/');
        netfmt::fixed(body, e.scale_z, 2);
        body.push('\n');
    }
    reset_text(text_view);
    is_placement = true;
    mode = MODE_TEXT;
    info.clear();
    info.append(summary);
}

// ApplyMeshFilter's info line.
fn mesh_info() {
    var visible = 0;
    var verts = 0;
    var tris = 0;
    var textured = 0;
    for l in layers {
        if !l.visible || (textured_only && !l.textured_now) { continue; }
        visible++;
        verts += l.vertices;
        tris += l.triangles;
        if l.textured_now { textured++; }
    }
    info.clear();
    format(info, index::label(entry().category), "    ");
    if visible == layers.len { format(info, visible); } else { format(info, visible, "/", layers.len); }
    format(info, " meshes (", textured, " textured)    ");
    index::format_n0(info, verts);
    info.append(" vertices    ");
    index::format_n0(info, tris);
    info.append(" triangles");
}

// ApplyMeshFilter: the model worker re-reads the meshes and sends the 3D
// view those the panel shows, textured as chosen.
fn apply_mesh_filter() {
    mesh_info();
    guard is_entry() else { return; }
    model_view_gen = render::begin_generation(render::VIEW_MODEL);
    spawn_job(entry_job(JOB_MESHES, model_view_gen, ""));
}

// CycleMeshTextureAsync: Default, each texture slot, None, Default again.
fn cycle_slot(l: MeshLayer&) {
    let current = l.slot;
    l.slot = if l.slots == 0 { if current == -1 { 0 } else { -1 } } else if current >= l.slots { -1 } else { current + 1 };
    apply_mesh_filter();
}

fn slot_text(out: u8[>..]&, l: MeshLayer) {
    if l.slot == -1 { out.append("Default"); return; }
    if l.slot >= l.slots { out.append("None"); return; }
    format(out, "#", l.slot + 1, "/", l.slots);
}

fn take_loaded(l: const Loaded&) {
    if l.job == JOB_GLB || l.job == JOB_MESHES {
        if l.text.len > 0 { status.clear(); status.append(l.text); }
        return;
    }
    if l.job == JOB_DICT {
        if l.width > 0 {
            set_picture(l.rgba, l.width, l.height);
            has_texture = true;
        } else {
            clear_picture();
            has_texture = false;
        }
        reset_zoom();
        info.clear();
        info.append(l.info);
        if mode == MODE_NONE { mode = MODE_IMAGE; }
        return;
    }
    info.clear();
    info.append(l.info);
    match l.mode {
        MODE_IMAGE => {
            set_picture(l.rgba, l.width, l.height);
            has_texture = l.job == JOB_TTPF;
            data.clear();
            data.append(l.data);
            reset_zoom();
        },
        MODE_TEXT => {
            body.clear();
            body.append(l.text);
            data.clear();
            data.append(l.data);
            reset_text(text_view);
        },
        MODE_VIDEO => {
            body.clear();
            body.append(l.text);
            data.clear();
            data.append(l.data);
            reset_text(text_view);
            video_loaded();
        },
        MODE_SHADER => {
            data.clear();
            data.append(l.data);
            if !open_shaders(data, info) {
                // Not a cache after all: the hex dump, as the C# fell through to.
                body.clear();
                hex_dump(data, body);
                info.clear();
                info.append("Binary Hex Dump (first ");
                index::format_n0(info, min(data.len, HEX_BYTES));
                info.append(" of ");
                index::format_n0(info, data.len);
                info.append(" bytes)");
                reset_text(text_view);
                mode = MODE_TEXT;
                return;
            }
        },
        MODE_MODEL => {
            mesh_info();
        },
        _ => {},
    }
    mode = l.mode;
}

// Once a frame: what the workers sent for the current load.
fn poll_loads() {
    loop {
        let t, got = qpoll<LoadedTrack>();
        if !got { break; }
        if t.gen == gen { add_track(copy(t)); }
    }
    loop {
        let d, got = qpoll<LoadedDictTexture>();
        if !got { break; }
        if d.gen != gen { continue; }
        dict.push(DictTexture { name: d.name, width: d.width, height: d.height, format: d.format });
        if dict_selected < 0 { dict_selected = 0; }
    }
    var retextured = false;
    loop {
        let m, got = qpoll<LoadedMesh>();
        if !got { break; }
        if m.gen != gen { continue; }
        if m.update {
            if m.index < layers.len { layers[m.index].textured_now = m.textured; }
            retextured = true;
            continue;
        }
        layers.push(MeshLayer { triangles: m.triangles, vertices: m.vertices, shader: m.shader, slots: m.slots,
                                textured: m.textured, textured_now: m.textured, visible: true, slot: -1 });
    }
    // A cycled texture slot changes the textured count once the worker has decoded it.
    if retextured && mode == MODE_MODEL { mesh_info(); }
    loop {
        let p, got = qpoll<LoadedPlacement>();
        if !got { break; }
        reap(p.gen);
        if p.gen == gen { describe_placement(p); }
    }
    loop {
        let l, got = qpoll<Loaded>();
        if !got { break; }
        reap(l.gen);
        if l.gen == gen { take_loaded(l); }
    }
}

// The key of a key-down event is the one bound to `slot` (keybindings.json).
fn bound(slot: i64, key: const u8[:]) -> bool { key == stores::binding_key(slot) }

fn has_sub_list() -> bool { (mode == MODE_IMAGE && dict.len > 0) || (mode == MODE_AUDIO && vt.tracks.len > 0) }

// StepSubItem: the next track or dictionary texture.
fn step_sub_item(delta: i64) {
    if mode == MODE_AUDIO && vt.tracks.len > 1 {
        let cur = max(0, vt_selected);
        let next = clamp(cur + delta, 0, vt.tracks.len - 1);
        if next != cur {
            let was = vt_playing;
            vt_selected = next;
            if was { play_vtrack(); } else { stop_viewer_audio(); }
        }
        dict_scroll_to = next;
        return;
    }
    if mode == MODE_IMAGE && dict.len > 1 {
        let cur = max(0, dict_selected);
        let next = clamp(cur + delta, 0, dict.len - 1);
        if next != cur { show_dict_texture(next); }
        dict_scroll_to = next;
    }
}

fn toggle_audio() { if vt_playing { stop_viewer_audio(); } else { play_vtrack(); } }

fn single_image() -> bool { mode == MODE_IMAGE && dict.len == 0 }

// OnWindowKeyDown, once for each key that went down this frame, in order.
// A held key's repeats come again, as Avalonia's KeyDown did, so holding
// a key goes on stepping through the files, textures or tracks.
fn keys(ctx: ui::Context) {
    if dialogs::is_open() || rad_open || gate::keys_blocked() { return; }
    let typing = ui::wants_keyboard(ctx);
    for e in gfx::events() {
        if e.kind != gfx::EVENT_KEY || !e.down { continue; }
        key_down(ctx, gfx::key_name(e.scancode), e.mods, typing);
        // Escape closed the viewer, or the key opened a dialog over it.
        if !shown || dialogs::is_open() { return; }
    }
}

fn key_down(ctx: ui::Context, key: const u8[:], mods: i32, typing: bool) {
    let ctrl = (mods & gfx::MOD_CTRL) != 0;
    let plain = (mods & (gfx::MOD_CTRL | gfx::MOD_ALT | gfx::MOD_GUI)) == 0;
    let model_view .= render::views[render::VIEW_MODEL];
    let first_person = mode == MODE_MODEL && model_view.cam.first_person;
    if key == "Escape" {
        if first_person { render::set_first_person(model_view, false); } else { close_viewer(ctx); }
        return;
    }
    if key == "F" && (mods & (gfx::MOD_SHIFT | gfx::MOD_CTRL | gfx::MOD_ALT | gfx::MOD_GUI)) == 0 && !typing && mode == MODE_MODEL {
        render::set_first_person(model_view, !first_person);
        if !first_person { model_view.pointer.focused = true; }
        return;
    }
    if ctrl && key == "S" { begin_export(); return; }
    if ctrl && key == "D" && can_favorite() { edit_favorite(); return; }
    if (key == "F2" || (key == "R" && mods == 0 && !typing)) && can_favorite() {
        rename_current();
        return;
    }
    if typing { return; }
    if plain {
        if bound(stores::BIND_TOGGLE_MUTE, key) && (mode == MODE_AUDIO || mode == MODE_VIDEO) { audioplay::toggle_mute(); return; }
        if bound(stores::BIND_PLAY_PAUSE, key) {
            if mode == MODE_VIDEO { play_video_button(); return; }
            if mode == MODE_AUDIO { toggle_audio(); return; }
        }
    }
    // In First Person the bound keys fly the camera; the arrows below still step.
    if plain && !first_person {
        let steps_files = mode == MODE_NONE || mode == MODE_MODEL || mode == MODE_VIDEO || mode == MODE_IMAGE;
        let prev_file = bound(stores::BIND_PREV_FILE, key);
        let next_file = bound(stores::BIND_NEXT_FILE, key);
        if prev_file || key == "Up" {
            if has_sub_list() { step_sub_item(-1); return; }
            if prev_file || steps_files { navigate_by(-1); return; }
        }
        if next_file || key == "Down" {
            if has_sub_list() { step_sub_item(1); return; }
            if next_file || steps_files { navigate_by(1); return; }
        }
        if bound(stores::BIND_PREV_SUB, key) || key == "Left" || key == "PageUp" { navigate_by(-1); return; }
        if bound(stores::BIND_NEXT_SUB, key) || key == "Right" || key == "PageDown" { navigate_by(1); return; }
    }
    if key == "Left" || key == "PageUp" { navigate_by(-1); return; }
    if key == "Right" || key == "PageDown" { navigate_by(1); return; }
    let up_down = mode == MODE_NONE || mode == MODE_MODEL || mode == MODE_VIDEO || single_image();
    if up_down && key == "Up" { navigate_by(-1); }
    if up_down && key == "Down" { navigate_by(1); }
}

fn edit_favorite() {
    var label: u8[>..] = [];
    favorite_label(label);
    var name: u8[>..] = [];
    item_name(name);
    dialogs::open_favorite(FAV_PURPOSE, label, name, is_favorite());
}

fn rename_current() {
    var label: u8[>..] = [];
    favorite_label(label);
    var name: u8[>..] = [];
    item_name(name);
    dialogs::open_rename(RENAME_PURPOSE, label, name, label.len > 0 && label != name);
}

// SetFavorite / RemoveFavorite / SetCustomLabel, from the dialog's answer.
fn take_dialog_answers() {
    let fa, fok = dialogs::take_favorite(FAV_PURPOSE);
    var key: u8[>..] = [];
    var name: u8[>..] = [];
    if fok {
        favorite_key(key);
        item_name(name);
        if fa == dialogs::FAV_SAVE {
            let label = if trim(dialogs::fav_label).len == 0 { name[..] } else { trim(dialogs::fav_label) };
            var kind: u8[>..] = [];
            var location: u8[>..] = [];
            var size: u64 = 0;
            if is_entry() {
                explorer::type_of(kind, entry());
                location.append(index::archive_path(game::ix, entry()));
                size = entry().size;
            } else {
                kind.append(ttpf::format_name(item().tex));
                location.append(item_path(item()));
                size = item().tex.size;
            }
            stores::set_favorite(key, label, name, kind, size, location);
            status.clear();
            format(status, "Saved favorite: ", label);
        } else if fa == dialogs::FAV_REMOVE {
            if stores::remove_favorite(key) { status.clear(); status.append("Removed from Favorites."); }
        }
        refresh_title();
    }
    let ra, rok = dialogs::take_favorite(RENAME_PURPOSE);
    if rok {
        key.clear();
        name.clear();
        favorite_key(key);
        item_name(name);
        let wanted = if ra == dialogs::FAV_SAVE { trim(dialogs::fav_label) } else { "" };
        let clean = if wanted.len == 0 || wanted == name { "" } else { wanted };
        if ra != dialogs::FAV_CANCEL {
            stores::set_label(key, clean);
            status.clear();
            if clean.len == 0 { format(status, "Cleared custom name for ", name); } else { format(status, "Renamed -> ", clean); }
        }
        refresh_title();
    }
}

// The toolbar's next place: its StackPanels lay tools TOOL_SPACING apart,
// each with its margins, as high as the bar's inside (or `h`, centred in it).
struct Bar { x: f32, h: f32, first: bool }

fn bar_slot(ctx: ui::Context, b: Bar&, margin_left: f32, w: f32, margin_right: f32, h: f32 = 0.0) {
    if !b.first { b.x += TOOL_SPACING; }
    b.first = false;
    b.x += margin_left;
    let sh = if h > 0.0 { h } else { b.h };
    ui::layout_space_push(ctx, ui::rect(b.x, BAR_PAD + (b.h - sh) * 0.5, w, sh));
    b.x += w + margin_right;
}

// The second StackPanel (Margin 8,0,0,0) starts its own spacing.
fn bar_group(b: Bar&) {
    b.x += 8.0;
    b.first = true;
}

fn bar_tool(ctx: ui::Context, b: Bar&, margin: f32, icon: const u8[:], label: const u8[:], tip: const u8[:],
            enabled: bool) -> bool {
    bar_slot(ctx, b, margin, theme::button_w(theme::TOOL, icon, label), 0.0);
    return theme::tool(ctx, icon, label, tip, enabled);
}

fn bar_check(ctx: ui::Context, b: Bar&, margin: f32, label: const u8[:], on: bool&, tip: const u8[:]) -> bool {
    bar_slot(ctx, b, margin, theme::checkbox_w(label), margin);
    return theme::checkbox(ctx, label, on, tip);
}

fn bar_pill(ctx: ui::Context, b: Bar&, margin_left: f32, w: f32, margin_right: f32, label: const u8[:], on: bool,
            tip: const u8[:]) -> bool {
    bar_slot(ctx, b, margin_left, if w > 0.0 { w } else { theme::button_w(theme::PILL, "", label) }, margin_right);
    return theme::pill(ctx, "", label, on, tip);
}

// A subtle 11 px monospace TextBlock, `w` wide when given (else its text's width).
fn bar_text(ctx: ui::Context, b: Bar&, margin_left: f32, text: const u8[:], w: f32, margin_right: f32) {
    let f = theme::fonts.mono;
    bar_slot(ctx, b, margin_left, if w > 0.0 { w } else { ui::text_width(f, text) }, margin_right);
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID { theme::text_at(ctx, r.x, r, text, f, theme::pal.subtle); }
}

// FavoriteButton: the amber star, then the favorite's name (at most 180
// px, cut with an ellipsis) when the item is one.
fn favorite_button(ctx: ui::Context, b: Bar&) {
    let fav = is_favorite();
    var label: u8[>..] = [];
    if fav { favorite_label(label); }
    let f = theme::fonts.text;
    var shown_label: u8[>..] = [];
    if fav { audioplay::fit(shown_label, f, label, 180.0); }
    let k = theme::TOOL;
    let text_w = if shown_label.len > 0 { 6.0 + ui::text_width(f, shown_label) } else { 0.0 };
    bar_slot(ctx, b, 0.0, 2.0 * k.side + theme::ICON_BOX + text_w, 0.0);
    let state, slot = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    let r = theme::place(slot, k);
    let p = theme::press(ctx, r, state == ui::WIDGET_VALID);
    if p.over { ui::fill_rect(ctx, r, k.radius, theme::base(if p.down { theme::BASE_MEDIUM_LOW } else { theme::LIST_LOW })); }
    theme::icon_at(ctx, r.x + k.side, r, icons::STAR, audioplay::color_of(audioplay::AMBER, if fav { 255 } else { 160 }));
    theme::text_at(ctx, r.x + k.side + theme::ICON_BOX + 6.0, r, shown_label, f, theme::pal.text);
    if p.over {
        if fav { theme::show_tip(ctx, str("Favorite: ", label, " (click or Ctrl+D to edit)")); }
        else { theme::show_tip(ctx, "Add to Favorites (Ctrl+D)"); }
    }
    if p.click { edit_favorite(); }
}

// The mute button, the 96 px volume slider and its percentage (Width 36).
fn volume_controls(ctx: ui::Context, b: Bar&) {
    let silent = audioplay::muted || audioplay::volume_percent < 0.5;
    if bar_tool(ctx, b, 8.0, if silent { icons::VOLUME_X } else { icons::VOLUME_2 }, "", "Mute / Unmute (M)", true) {
        audioplay::toggle_mute();
    }
    bar_slot(ctx, b, 4.0, 96.0, 4.0);
    var v = audioplay::volume_percent;
    if ui::widget_is_hovered(ctx) { theme::show_tip(ctx, "Volume"); }
    if ui::slider_float(ctx, 0.0, v, 100.0, 1.0) { audioplay::set_volume_percent(v); }
    var t: u8[>..] = [];
    audioplay::volume_text(t);
    bar_text(ctx, b, 0.0, t, 36.0, 0.0);
}

fn toolbar(ctx: ui::Context, w: f32) {
    let inner = if mode == MODE_AUDIO || mode == MODE_VIDEO { SLIDER_TOOLS_H } else { TOOLS_H };
    let h = inner + 2.0 * BAR_PAD;
    ui::layout_space_begin(ctx, ui::STATIC, h + 1.0, 64);
    defer ui::layout_space_end(ctx);
    ui::layout_space_push(ctx, ui::rect(0.0, 0.0, w, h + 1.0));
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID {
        ui::fill_rect(ctx, ui::rect(r.x, r.y, r.w, h), 0.0, theme::pal.chrome);
        ui::fill_rect(ctx, ui::rect(r.x, r.y + h, r.w, 1.0), 0.0, theme::pal.border);
    }
    var b = Bar { x: 4.0, h: inner, first: true };
    if bar_tool(ctx, b, 0.0, icons::DOWNLOAD, "Export...", "Export (Ctrl+S)", mode != MODE_NONE) { begin_export(); }
    if can_favorite() { favorite_button(ctx, b); }
    if items.len > 1 {
        if bar_tool(ctx, b, 0.0, icons::CHEVRON_LEFT, "", "Previous file (Left / PageUp)", current > 0) { navigate_by(-1); }
        var pos: u8[>..] = [];
        index::format_n0(pos, current + 1);
        pos.append(" / ");
        index::format_n0(pos, items.len);
        bar_text(ctx, b, 4.0, pos, 0.0, 4.0);
        if bar_tool(ctx, b, 0.0, icons::CHEVRON_RIGHT, "", "Next file (Right / PageDown)", current < items.len - 1) {
            navigate_by(1);
        }
    }
    bar_group(b);
    match mode {
        MODE_MODEL => {
            let v .= render::views[render::VIEW_MODEL];
            if bar_tool(ctx, b, 0.0, icons::ROTATE_CCW, "Reset View", "Reset camera to default (double-click)", true) {
                render::reset_view(v.cam, true);
                status.clear();
                status.append("Reset 3D camera to default.");
            }
            bar_check(ctx, b, 6.0, "Lock Camera", v.cam.lock_camera, "Keep current camera rotation & zoom when switching 3D assets");
            bar_check(ctx, b, 4.0, "Wireframe", v.wireframe, "Toggle wireframe mesh view");
            var meshes: u8[>..] = [];
            if layers.len > 0 { format(meshes, "Meshes (", layers.len, ")"); } else { meshes.append("Meshes"); }
            if bar_pill(ctx, b, 4.0, 0.0, 4.0, meshes, mesh_panel, "Filter sub-meshes and cycle texture slots") {
                mesh_panel = !mesh_panel;
            }
            // Not in the C#: the movement speed every 3D view has here (0c3f579),
            // a Fluent ComboBox, 24 high: its 12 px padding, the widest
            // speed, and the 32 px drop-down glyph column.
            var widest: f32 = 0.0;
            for l in render::SPEED_LABELS { widest = max(widest, ui::text_width(theme::fonts.text, l)); }
            bar_slot(ctx, b, 4.0, ceil(12.0 + widest + 32.0), 0.0, 24.0);
            render::speed_combo(ctx);
        },
        MODE_IMAGE => {
            var z: u8[>..] = [];
            zoom_text(z, zoomed, zoom);
            if bar_tool(ctx, b, 0.0, icons::MAXIMIZE_2, z, "Reset zoom (double-click)", true) { reset_zoom(); }
            let names = ["R", "G", "B", "A"];
            let tips = ["Toggle Red Channel", "Toggle Green Channel", "Toggle Blue Channel", "Toggle Alpha Channel"];
            for n, i in names {
                if bar_pill(ctx, b, if i == 0 { 6.0 } else { 0.0 }, 28.0, 0.0, n, chan[i], tips[i]) {
                    chan[i] = !chan[i];
                    upload_view();
                }
            }
            bar_slot(ctx, b, 4.0, theme::button_w(theme::COMPACT, "", "Reset"), 0.0);
            if theme::compact(ctx, "", "Reset", "Reset all RGBA channels", has_channel_filter()) {
                reset_channels();
                upload_view();
            }
        },
        MODE_AUDIO => {
            if bar_tool(ctx, b, 0.0, icons::PLAY, "Play", "", true) { play_vtrack(); }
            if bar_tool(ctx, b, 0.0, icons::SQUARE, "Stop", "", vt_playing) { stop_viewer_audio(); }
            volume_controls(ctx, b);
        },
        MODE_VIDEO => {
            video_toolbar(ctx, b);
            volume_controls(ctx, b);
        },
        MODE_SHADER => {
            if bar_check(ctx, b, 6.0, "Pseudo-HLSL", show_hlsl, "") { update_shader_text(); }
        },
        _ => {},
    }
}

// The info line and, at the right, the status (Grid "*,Auto", Margin
// 12,0,0,0 between them); the info is cut with an ellipsis. Its chrome
// reaches the window's bottom over Nuklear's footer, `footer` px of it.
fn bottom_bar(ctx: ui::Context, w: f32, footer: f32) {
    ui::layout_space_begin(ctx, ui::STATIC, INFO_H - footer, 1);
    ui::layout_space_push(ctx, ui::rect(0.0, 0.0, w, INFO_H));
    let state, r = ui::widget(ctx);
    ui::layout_space_end(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    ui::push_scissor(ctx, ui::window_get_bounds(ctx));
    ui::fill_rect(ctx, ui::rect(r.x, r.y, r.w, 1.0), 0.0, theme::pal.border);
    let bar = ui::rect(r.x, r.y + 1.0, r.w, INFO_H - 1.0);
    ui::fill_rect(ctx, bar, 0.0, theme::pal.chrome);
    let f = theme::fonts.text;
    let sw = min(ui::text_width(f, status), max(0.0, bar.w - 28.0));
    var s: u8[>..] = [];
    audioplay::fit(s, f, info, bar.w - 16.0 - (if status.len > 0 { sw + 12.0 } else { 0.0 }));
    theme::text_at(ctx, bar.x + 8.0, bar, s, f, theme::pal.text);
    if status.len > 0 {
        var st: u8[>..] = [];
        audioplay::fit(st, f, status, sw + 1.0);
        theme::text_at(ctx, bar.x + bar.w - 8.0 - sw, bar, st, f, theme::pal.subtle);
    }
}

var spinner: f32 = 0.0;

// The C# indeterminate ProgressBar, 200 by 4, while an item loads.
fn loading_view(ctx: ui::Context, h: f32) {
    ui::layout_row_dynamic(ctx, h, 1);
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    spinner = (spinner + 0.012) % 1.0;
    let x = r.x + (r.w - 200.0) * 0.5;
    let y = r.y + r.h * 0.5 - 2.0;
    ui::fill_rect(ctx, ui::rect(x, y, 200.0, 4.0), 2.0, theme::base(theme::BASE_LOW));
    ui::fill_rect(ctx, ui::rect(x + spinner * 150.0, y, 50.0, 4.0), 2.0, theme::hex(theme::SYSTEM_ACCENT));
}

// A blank row `h` high: the gaps StackPanel spacing and margins leave.
fn gap_row(ctx: ui::Context, h: f32) {
    ui::layout_row_dynamic(ctx, h, 1);
    ui::spacer(ctx);
}

// A group with `inset` inside and no gaps between its rows; end with group_end.
fn padded_group(ctx: ui::Context, id: const u8[:], inset: float2, flags: i64) -> bool {
    var st = ui::style(ctx);
    st.window.group_padding = inset;
    st.window.spacing = float2 { 0.0, 0.0 };
    ui::push_style(ctx, st);
    let open = ui::group_begin(ctx, id, flags);
    ui::pop_style(ctx);
    return open;
}

// MeshLayerItem: a card (RfCard, 4 px corners, Padding 6,4) holding the
// check box with the label and the subtitle under it, and the texture slot
// button at the right.
fn mesh_card(ctx: ui::Context, l: MeshLayer&, i: i64, w: f32) -> bool, bool {
    var label: u8[>..] = [];
    format(label, "#", i + 1, " \xc2\xb7 ");
    index::format_n0(label, l.triangles);
    label.append(" tris");
    var sub: u8[>..] = [];
    if l.shader != 0 { sub.append("0x"); let at = sub.len; format_uint(sub, l.shader, 16, 8, '0'); to_upper(sub[at..]); } else { sub.append("default"); }
    sub.append(if l.textured { " \xc2\xb7 textured" } else { " \xc2\xb7 untextured" });
    var st: u8[>..] = [];
    slot_text(st, l);
    let bw = theme::button_w(theme::COMPACT, "", st);
    let h: f32 = 38.0;
    ui::layout_space_begin(ctx, ui::STATIC, h, 3);
    defer ui::layout_space_end(ctx);
    ui::layout_space_push(ctx, ui::rect(0.0, 0.0, w, h));
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID {
        theme::edged(ctx, r, 4.0, theme::pal.card, theme::pal.border);
    }
    // The check box's 24 px top row holds the box; its two lines start at the top.
    ui::layout_space_push(ctx, ui::rect(7.0, 5.0, w - 18.0 - bw, 24.0));
    let box = ui::widget_bounds(ctx);
    let toggled = theme::checkbox(ctx, "", l.visible, "");
    if state != ui::WIDGET_INVALID {
        let x = box.x + 28.0;
        let tw = box.w - 28.0;
        let bold = theme::fonts.bold;
        let small = theme::fonts.small;
        let top = box.y;
        let lh = ui::info(bold).height;
        ui::draw_text(ctx, ui::rect(theme::snap(ctx, x), theme::snap(ctx, top), tw, lh), label, bold, theme::CLEAR, theme::pal.text);
        var s: u8[>..] = [];
        audioplay::fit(s, small, sub, tw);
        ui::draw_text(ctx, ui::rect(theme::snap(ctx, x), theme::snap(ctx, top + lh), tw, ui::info(small).height), s, small, theme::CLEAR, theme::pal.subtle);
    }
    ui::layout_space_push(ctx, ui::rect(w - 7.0 - bw, 6.0, bw, 26.0));
    let cycled = theme::compact(ctx, "", st, "Cycle texture slots / maps for this sub-mesh", true);
    return toggled, cycled;
}

// The Sub-Meshes panel (Width 265 with its 1 px right rule, Padding 8):
// the heading with All and None, Textured meshes only, then the cards.
let MESH_PANEL_W: f32 = 264.0;

fn mesh_panel_view(ctx: ui::Context, h: f32) {
    guard padded_group(ctx, "viewer-meshes", float2 { 8.0, 8.0 }, ui::WINDOW_NO_SCROLLBAR) else { return; }
    let cw = MESH_PANEL_W - 16.0;
    var changed = false;
    ui::layout_space_begin(ctx, ui::STATIC, 26.0, 3);
    ui::layout_space_push(ctx, ui::rect(0.0, 0.0, cw, 26.0));
    let hs, hr = ui::widget(ctx);
    if hs != ui::WIDGET_INVALID { theme::text_at(ctx, hr.x, hr, "Sub-Meshes", theme::fonts.bold, theme::pal.text); }
    let none_w = theme::button_w(theme::COMPACT, "", "None");
    let all_w = theme::button_w(theme::COMPACT, "", "All");
    ui::layout_space_push(ctx, ui::rect(cw - none_w - 4.0 - all_w, 0.0, all_w, 26.0));
    if theme::compact(ctx, "", "All", "", true) {
        textured_only = false;
        for &l in layers { l.visible = true; }
        changed = true;
    }
    ui::layout_space_push(ctx, ui::rect(cw - none_w, 0.0, none_w, 26.0));
    if theme::compact(ctx, "", "None", "", true) {
        for &l in layers { l.visible = false; }
        changed = true;
    }
    ui::layout_space_end(ctx);
    gap_row(ctx, 6.0);
    ui::layout_row_begin(ctx, ui::STATIC, 24.0, 1);
    ui::layout_row_push(ctx, theme::checkbox_w("Textured meshes only"));
    if theme::checkbox(ctx, "Textured meshes only", textured_only, "") { changed = true; }
    ui::layout_row_end(ctx);
    gap_row(ctx, 8.0);
    let list_h = max(20.0, h - 8.0 - 26.0 - 6.0 - 24.0 - 8.0 - 8.0);
    ui::layout_row_dynamic(ctx, list_h, 1);
    var cycled = -1;
    // Margin 0,0,0,4 under each card.
    let fits = layers.len * 42.0 <= list_h;
    var st = ui::style(ctx);
    st.window.group_padding = float2 { 0.0, 0.0 };
    st.window.spacing = float2 { 0.0, 4.0 };
    ui::push_style(ctx, st);
    if ui::group_begin(ctx, "viewer-mesh-cards", if fits { ui::WINDOW_NO_SCROLLBAR } else { 0 }) {
        let card_w = ui::window_get_content_region(ctx).w;
        for &l, i in layers {
            let toggled, cycle = mesh_card(ctx, l, i, card_w);
            if toggled { changed = true; }
            if cycle { cycled = i; }
        }
        ui::group_end(ctx);
    }
    ui::pop_style(ctx);
    ui::group_end(ctx);
    if cycled >= 0 { cycle_slot(layers[cycled]); } else if changed { apply_mesh_filter(); }
}

// The movement keys the viewer steps with in a model: its four bound
// slots and the arrows. The C# window handled them before its viewport saw
// them, so they step files and only the rest (Z, Q, E, C, Space) fly. In
// First Person only the arrows step, and WASD fly.
fn model_taken_keys() -> u32 {
    var bits: u32 = 0;
    if !render::views[render::VIEW_MODEL].cam.first_person {
        for slot in [stores::BIND_PREV_FILE, stores::BIND_NEXT_FILE, stores::BIND_PREV_SUB, stores::BIND_NEXT_SUB] {
            bits |= render::taken_bit(stores::binding_key(slot));
        }
    }
    for k in ["Up", "Down", "Left", "Right"] { bits |= render::taken_bit(k); }
    return bits;
}

// A 1 px RfBorder rule in the next place of the row.
fn rule(ctx: ui::Context) {
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID { ui::fill_rect(ctx, r, 0.0, theme::pal.border); }
}

fn model_view(ctx: ui::Context, w: f32, h: f32) {
    ui::layout_row_begin(ctx, ui::STATIC, h, 3);
    var left: f32 = 0.0;
    if mesh_panel {
        ui::layout_row_push(ctx, MESH_PANEL_W);
        mesh_panel_view(ctx, h);
        ui::layout_row_push(ctx, 1.0);
        rule(ctx);
        left = MESH_PANEL_W + 1.0;
    }
    ui::layout_row_push(ctx, w - left);
    render::views[render::VIEW_MODEL].taken_keys = model_taken_keys();
    render::views[render::VIEW_MODEL].window_keys = true;
    let r = render::view_widget(ctx, render::VIEW_MODEL);
    ui::layout_row_end(ctx);
    if r.w > 0.0 {
        hint_text(ctx, r, "Left drag: rotate \xc2\xb7 Right drag: pan \xc2\xb7 Wheel: zoom \xc2\xb7 WASD: move \xc2\xb7 Shift/Ctrl: faster/slower \xc2\xb7 Speed: move speed \xc2\xb7 Double-click: reset");
    }
}

// A ListBox's rows: `row_h` apart, no gaps or padding; a scroll bar only
// when they overflow `h`. End with list_end.
fn list_begin(ctx: ui::Context, id: const u8[:], count: i64, row_h: f32, h: f32) -> ui::ListView, bool {
    var st = ui::style(ctx);
    st.window.spacing = float2 { 0.0, 0.0 };
    st.window.group_padding = float2 { 0.0, 0.0 };
    ui::push_style(ctx, st);
    let view, open = ui::list_view_begin(ctx, id, if count * row_h <= h { ui::WINDOW_NO_SCROLLBAR } else { 0 }, row_h as! i64, count);
    if !open { ui::pop_style(ctx); }
    return view, open;
}

fn list_end(ctx: ui::Context) {
    ui::list_view_end(ctx);
    ui::pop_style(ctx);
}

// Scrolls list `id` just enough to show row `index` (ListBox.ScrollIntoView).
fn scroll_to_row(ctx: ui::Context, id: const u8[:], index: i64, row_h: f32, h: f32) {
    let s = ui::group_get_scroll(ctx, id);
    let top = index * row_h;
    if top < s.y { ui::group_set_scroll(ctx, id, 0, top as! i64); }
    else if top + row_h > s.y + h { ui::group_set_scroll(ctx, id, 0, max(0.0, top + row_h - h) as! i64); }
}

// A list row's place: its fill when selected or under the pointer, and
// whether it was clicked.
fn list_row(ctx: ui::Context, row_h: f32, selected: bool) -> ui::Rect, bool {
    ui::layout_row_dynamic(ctx, row_h, 1);
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return r, false; }
    let live = state == ui::WIDGET_VALID;
    theme::row_fill(ctx, r, selected, live && gate::hovering(ctx, r), false);
    return r, live && gate::click_in(ctx, ui::BUTTON_LEFT, r);
}

// DictList: Width 320, its rows the texture's name, size and format in 11 px mono.
let DICT_W: f32 = 320.0;
let DICT_ROW_H: f32 = 21.0;
// The GridSplitter beside it, as Fluent draws one: 6 px.
let SPLITTER_W: f32 = 6.0;

fn dict_list(ctx: ui::Context, h: f32) {
    if dict_scroll_to >= 0 {
        scroll_to_row(ctx, "viewer-dict", dict_scroll_to, DICT_ROW_H, h);
        dict_scroll_to = -1;
    }
    let view, open = list_begin(ctx, "viewer-dict", dict.len, DICT_ROW_H, h);
    guard open else { return; }
    let f = theme::fonts.mono;
    for i in view.begin..view.end {
        let d = dict[i];
        let r, clicked = list_row(ctx, DICT_ROW_H, i == dict_selected);
        var s: u8[>..] = [];
        format(s, d.name, "    ", d.width, "x", d.height, "    ", d.format);
        theme::text_at(ctx, r.x + 6.0, r, s, f, theme::pal.text);
        if clicked && i != dict_selected { show_dict_texture(i); }
    }
    list_end(ctx);
}

fn image_view(ctx: ui::Context, w: f32, h: f32) {
    let has_dict = dict.len > 0;
    ui::layout_row_begin(ctx, ui::STATIC, h, 3);
    if has_dict {
        ui::layout_row_push(ctx, DICT_W);
        dict_list(ctx, h);
        ui::layout_row_push(ctx, SPLITTER_W);
        rule(ctx);
    }
    ui::layout_row_push(ctx, w - (if has_dict { DICT_W + SPLITTER_W } else { 0.0 }));
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID {
        image_host(ctx, r, state == ui::WIDGET_VALID, "Wheel: zoom \xc2\xb7 Drag: pan \xc2\xb7 Double-click: fit");
    }
    ui::layout_row_end(ctx);
}

fn audio_view(ctx: ui::Context, w: f32, h: f32) {
    let dur = if has_vtrack() { vtrack_seconds(vt.tracks[vt_selected]) } else { 0.0 };
    let pos = viewer_position();
    let progress = if dur > 0.0 && pos >= 0.0 { pos / dur } else { 0.0 };
    // WaveformControl: 88 high, Margin 8,8,8,4.
    ui::layout_space_begin(ctx, ui::STATIC, 100.0, 1);
    ui::layout_space_push(ctx, ui::rect(8.0, 8.0, w - 16.0, 88.0));
    let ratio, ended = audioplay::waveform_here(ctx, vtrack_bins(), progress, audioplay::SCRUB_VIEWER_WAVE);
    ui::layout_space_end(ctx);
    if ratio >= 0.0 && ended && dur > 0.0 && has_vtrack() {
        if !vt_playing { play_vtrack(); }
        if v_voice.id != 0 { audio::seek(v_voice, ratio * dur); }
    }
    let list_h = max(20.0, h - 100.0);
    ui::layout_row_dynamic(ctx, list_h, 1);
    if dict_scroll_to >= 0 && mode == MODE_AUDIO {
        scroll_to_row(ctx, "viewer-tracks", dict_scroll_to, audioplay::TRACK_ROW_H, list_h);
        dict_scroll_to = -1;
    }
    let view, open = list_begin(ctx, "viewer-tracks", vt.tracks.len, audioplay::TRACK_ROW_H, list_h);
    guard open else { return; }
    let f = theme::fonts.mono;
    for i in view.begin..view.end {
        let t = vt.tracks[i];
        ui::layout_row_dynamic(ctx, audioplay::TRACK_ROW_H, 1);
        let state, r = ui::widget(ctx);
        if state == ui::WIDGET_INVALID { continue; }
        theme::row_fill(ctx, r, i == vt_selected, state == ui::WIDGET_VALID && gate::hovering(ctx, r), false);
        // ListBoxItem padding 4, Margin 4,2, Spacing 8: the glyph, then the track.
        theme::icon_at(ctx, r.x + 8.0, r, icons::FILE_AUDIO, theme::pal.file_glyph);
        var s: u8[>..] = [];
        track_display(s, t.index, "", "", t.channels, t.rate, vtrack_seconds(t));
        theme::text_at(ctx, r.x + 8.0 + theme::ICON_BOX + 8.0, r, s, f, theme::pal.text);
        let k = audioplay::hit(ctx, state, r);
        if k.clicked && i != vt_selected {
            vt_selected = i;
            if vt_playing { play_vtrack(); }
        }
        if k.double { vt_selected = i; play_vtrack(); }
    }
    list_end(ctx);
}

// The TextBox the C# showed text and hex dumps in: Padding 10,8, on
// Fluent's text box fill (the alt colour at 40% over the window).
fn text_view_box(ctx: ui::Context, w: f32, h: f32) {
    text_box(ctx, text_view, body, w, h, 10.0, 8.0, theme::alt(theme::ALT_MEDIUM_LOW));
}

fn body_view(ctx: ui::Context, w: f32, h: f32) {
    match mode {
        MODE_NONE => loading_view(ctx, h),
        MODE_MODEL => model_view(ctx, w, h),
        MODE_IMAGE => image_view(ctx, w, h),
        MODE_AUDIO => audio_view(ctx, w, h),
        MODE_VIDEO => video_view(ctx, w, h),
        MODE_SHADER => shader_view(ctx, w, h),
        _ => text_view_box(ctx, w, h),
    }
}

// The window's place: WindowStartupLocation CenterOwner, 1000 by 720
// inside its frame, kept on the screen.
fn window_rect(frame: float2, sw: f32, sh: f32) -> ui::Rect {
    let w = min(sw, WIN_W + frame.x);
    let h = min(sh, WIN_H + frame.y);
    return ui::rect(max(0.0, (sw - w) * 0.5), max(0.0, (sh - h) * 0.5), w, h);
}

// Once a frame, after the main window: the viewer when it is open, the
// RAD Video Tools setup over it, and the work that goes on while neither
// is (thumbnails, exports).
fn draw(ctx: ui::Context) {
    poll_loads();
    poll_exports();
    tick_viewer_audio();
    tick_video();
    poll_thumbs();
    if shown {
        let outer = gate::enter(gate::FLOATING);
        draw_window(ctx);
        gate::leave(outer);
    }
    draw_rad_setup(ctx);
}

// The viewer window: a floating window over the main one, covering its
// place at the gate's FLOATING layer. While a modal dialog is open it takes
// no input, as the C# viewer could not while one of its dialogs was up.
// Its parts meet edge to edge, as the C#'s DockPanel laid them: no window
// padding or spacing, and Nuklear's resize grip kept but not drawn.
fn draw_window(ctx: ui::Context) {
    take_dialog_answers();
    let px = gfx::screen_size();
    let scale = ui::scale(ctx);
    let sw = px.x / scale;
    let sh = px.y / scale;
    let frame = dialogs::window_frame(ctx);
    let place = window_rect(frame, sw, sh);
    if was_closed {
        ui::window_show(ctx, WIN, ui::SHOWN);
        ui::window_set_bounds(ctx, WIN, place);
        was_closed = false;
    }
    var wt: u8[>..] = [];
    format(wt, title, " - CrabForge");
    let modal = dialogs::is_open() || rad_open;
    let flags = ui::WINDOW_BORDER | ui::WINDOW_MOVABLE | ui::WINDOW_SCALABLE | ui::WINDOW_CLOSABLE | ui::WINDOW_TITLE |
                ui::WINDOW_NO_SCROLLBAR | (if modal { ui::WINDOW_NO_INPUT } else { 0 });
    var st = ui::style(ctx);
    st.window.padding = float2 { 0.0, 0.0 };
    st.window.spacing = float2 { 0.0, 0.0 };
    st.window.scaler = ui::style_item_hide();
    st.window.min_size = float2 { WIN_MIN_W + frame.x, WIN_MIN_H + frame.y };
    // A scalable window keeps a strip this high under its rows for the grip.
    let footer = min(st.window.scrollbar_size.y, INFO_H - 1.0);
    st.window.scrollbar_size.y = footer;
    ui::push_style(ctx, st);
    defer ui::pop_style(ctx);
    if !ui::begin_titled(ctx, WIN, wt, place, flags) {
        ui::end(ctx);
        shown = false;
        gen++;
        stop_viewer_audio();
        cleanup_video();
        was_closed = true;
        return;
    }
    gate::cover(ui::window_get_bounds(ctx));
    let region = ui::window_get_content_region(ctx);
    let w = region.w;
    let bar_h = BAR_PAD * 2.0 + 1.0 + (if mode == MODE_AUDIO || mode == MODE_VIDEO { SLIDER_TOOLS_H } else { TOOLS_H });
    let body_h = max(40.0, region.h + footer - bar_h - INFO_H);
    building = true;
    keys(ctx);
    if shown {
        toolbar(ctx, w);
        body_view(ctx, w, body_h);
        bottom_bar(ctx, w, footer);
    }
    building = false;
    ui::end(ctx);
    if close_after_end {
        close_after_end = false;
        ui::window_close(ctx, WIN);
    }
}

// At exit: the video decoder stopped and its temp folder removed, as the
// C# viewer's Dispose did when its window closed.
fn shutdown() {
    stop_viewer_audio();
    cleanup_video();
}

