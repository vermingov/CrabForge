// The Peds page (PedsViewModel.cs and the Peds part of MainWindow.axaml):
// characters and animals found by name in the index, assembled in a worker
// from their pieces with face and skin textures, shown in 3D and exported
// as .glb.

import std;
import vec;
import math;
import dictionary;
import gfx;
import ui;
import gui.theme;
import gui.icons;
import gui.game;
import gui.dialog;
import core.carve.kind;
import core.index.game_index;
import core.peds.ped_library;
import core.peds.face_presets;
import gui.render.gpu;
import gui.render.view;
import gui.render.jobs;
import gui.render.overlay;
import gui.gate;
import gui.render.pointer;
import gui.stores.settings_stores;
namespace pedsview;

let V = render::VIEW_PEDS;
let FILTERS = ["All", "People", "Animals"];
let SEARCH_DEBOUNCE: f64 = 0.18;
let HELP = "Left drag: rotate · Right drag: pan · Wheel: zoom · WASD: move · Shift: faster · Ctrl: slower · Speed: move speed · Double-click: reset";

var lib_generation = -1;               // game::generation the list was shown for
var faces = peds::FacePresets {};
var faces_generation = -1;             // game::generation the face presets were read for
var faces_requested = -1;
var pending: i64 = -1;                 // a character waiting for the face presets
var shown_source: u8[>..] = [];        // the head lending the shown character its face
var search: u8[..256] = "";
var filter = 0;
var items: i64[>..] = [];              // character indices shown
var selected: i64 = -1;
var list_info: u8[>..] = [];
var listed_search: u8[..256] = "";
var listed_filter = -1;
var search_changed_at: f64 = 0.0;
var info: u8[>..] = [];
var info_set = false;
var loading = false;
var generation: i64 = 0;
var shown: i64 = -1;                   // the character the view shows
var has_meshes = false;
var exporting = false;                 // the save dialog is open

fn upper(c: u8) -> u8 { if c >= 'a' && c <= 'z' { c - 32 } else { c } }

fn contains_ci(hay: const u8[:], needle: const u8[:]) -> bool {
    if needle.len > hay.len { return false; }
    for i in hay.len - needle.len + 1 {
        var j = 0;
        while j < needle.len && upper(hay[i + j]) == upper(needle[j]) { j++; }
        if j == needle.len { return true; }
    }
    return false;
}

fn set_info(text: const u8[:]) {
    info.clear();
    info.append(text);
}

fn name_of(i: i64) -> const u8[:] { peds::character_name(game::peds_lib, game::peds_lib.characters[i]) }

// PedsViewModel.RefreshAsync over the character library that comes with
// the index (game::peds_lib, from its snapshot).
fn refresh() {
    if lib_generation != game::generation {
        lib_generation = game::generation;
        selected = -1;
        shown = -1;
        pending = -1;
    }
    let q = trim(search);
    items.clear();
    for c, i in game::peds_lib.characters {
        let animal = c.kind == peds::PedKind.Animal;
        if filter != 0 && (filter == 2) != animal { continue; }
        if q.len > 0 && !contains_ci(peds::character_name(game::peds_lib, c), q) { continue; }
        items.push(i);
    }
    list_info.clear();
    if game::ix.entries.len == 0 {
        list_info.append("Open a game folder and load its index first.");
    } else {
        index::format_n0(list_info, items.len);
        list_info.append(" characters");
    }
    listed_search.clear();
    listed_search.append(search);
    listed_filter = filter;
    listed_generation = game::generation;
    listed_library = lib_generation;
}

var listed_generation = -1;
var listed_library = -1;

fn refresh_if_needed() {
    let stale = listed_generation != game::generation || listed_library != lib_generation || listed_filter != filter;
    if !stale && listed_search == search { return; }
    if !stale && gfx::time() - search_changed_at < SEARCH_DEBOUNCE { return; }
    refresh();
}

// FacePresets.Load: a worker reads the face preset resources, in the order
// load_face_presets takes them (archive by archive, as they first appear);
// the links come back to be matched with the index's heads here.
fn request_faces() {
    if faces_requested == game::generation { return; }
    faces_requested = game::generation;
    let rows = face_rows(game::ix);
    var j = render::resource_job(render::JOB_FACES, rows);
    j.generation = generation;
    render::send_job(j);
}

fn is_face_resource(e: index::Entry) -> bool {
    e.tag.len == 0 && e.sub == peds::FACE_RESOURCE_SUB && e.kind == carve::Kind.Resource
}

struct FaceRow { group: i64, row: i64 }

// The face preset rows archive by archive, archives in the order they first
// hold one, rows in index order within each.
fn face_rows(ix: index::Index&) -> i64[>..] {
    var group_of = dictionary<i32, i64> {};
    var found: FaceRow[>..] = [];
    for e, i in ix.entries {
        if !is_face_resource(e) { continue; }
        let next = group_of.count;
        found.push(FaceRow { group: group_of.get_or_insert(e.archive, next), row: i });
    }
    stable_sort(found) { a, b => a.group < b.group };
    var rows: i64[>..] = [];
    for f in found { rows.push(f.row); }
    return rows;
}

fn take_faces() {
    loop {
        let m, got = qpoll<render::FacesMsg>();
        if !got { return; }
        if m.index_generation != game::generation { continue; }
        faces.by_drawable.clear();
        for l in m.links { if !faces.by_drawable.contains(l.drawable) { faces.by_drawable.insert(l.drawable, l.textures); } }
        peds::link_donors(faces, game::ix);
        faces_generation = m.index_generation;
        if pending >= 0 {
            let i = pending;
            pending = -1;
            assemble(i);
        }
    }
}

// The job for character i: its pieces, and the face its head wears.
fn job(kind: i64, i: i64) -> render::Job {
    let c = game::peds_lib.characters[i];
    var j = render::ped_job(kind, game::peds_lib, c);
    j.generation = generation;
    j.key = render::SINGLE_KEY;
    shown_source.clear();
    let head, has_head = peds::head_of(game::peds_lib, c);
    if has_head && head.entry >= 0 && head.entry < game::ix.entries.len && faces_generation == game::generation {
        let head_name = index::name(game::ix, game::ix.entries[head.entry]);
        let face, found = peds::face_for(faces, head_name, shown_source);
        if found {
            j.head.append(head_name[..min(head_name.len, j.head.cap)]);
            j.face = face;
            j.has_face = true;
        }
    }
    return j;
}

fn assemble(i: i64) {
    let j = job(render::JOB_PED, i);
    render::send_job(j);
}

// PedsViewModel.ShowAsync: a character with a head waits for the face
// presets; the worker assembles it; the view shows it when it arrives.
fn show(i: i64) {
    generation = render::begin_generation(V);
    shown = i;
    loading = true;
    let name = name_of(i);
    set_info(str("Assembling ", name, "..."));
    game::set_status(str("Peds: assembling ", name, " (", game::peds_lib.characters[i].piece_count, " pieces)..."));
    let head, has_head = peds::head_of(game::peds_lib, game::peds_lib.characters[i]);
    if has_head && faces_generation != game::generation {
        pending = i;
        request_faces();
        return;
    }
    pending = -1;
    assemble(i);
}

fn piece_names(c: peds::PedCharacter) -> u8[>..] {
    var out: u8[>..] = [];
    for p, k in peds::pieces_of(game::peds_lib, c) {
        if k > 0 { out.append(", "); }
        if p.entry >= 0 && p.entry < game::ix.entries.len { out.append(index::name(game::ix, game::ix.entries[p.entry])); }
    }
    return out;
}

fn assembled(d: render::PedDone) {
    loading = false;
    if shown < 0 || shown >= game::peds_lib.characters.len { return; }
    let c = game::peds_lib.characters[shown];
    let name = name_of(shown);
    if !d.ok {
        set_info(str(name, ": the character could not be assembled."));
        has_meshes = false;
        return;
    }
    has_meshes = d.meshes > 0;
    var s: u8[>..] = [];
    format(s, name, "    ", peds::kind_label(c.kind), "    ", c.piece_count, " pieces    ", d.meshes, " meshes (", d.textured,
           " textured)    ");
    index::format_n0(s, d.vertices);
    s.append(" vertices");
    let head, has_head = peds::head_of(game::peds_lib, c);
    if shown_source.len > 0 {
        let head_name = if has_head && head.entry >= 0 { index::name(game::ix, game::ix.entries[head.entry]) } else { "" };
        if shown_source != head_name { format(s, "    face borrowed from ", shown_source); }
    }
    set_info(s);
    game::set_status(str("Peds: ", name, ": ", piece_names(c)));
}

var export_path: u8[>..] = [];

fn exported(d: render::PedDone) {
    if d.ok { game::set_status(str("Peds: exported to ", export_path)); }
    else { game::set_status(str("Peds export failed: ", d.error)); }
}

fn poll_results() {
    take_faces();
    if render::poll() { return; }
    loop {
        let d, got = qpoll<render::PedDone>();
        if !got { break; }
        if d.exported { exported(d); continue; }
        if d.generation == generation { assembled(d); }
    }
}

// PedsViewModel.SuggestedExportName.
fn suggested_name() -> u8[>..] {
    var stem: u8[>..] = [];
    stem.append(if selected >= 0 && selected < game::peds_lib.characters.len { name_of(selected) } else { "ped" });
    for &c in stem { if c == '/' || c == '\\' || c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|' || c < 32 { c = '_'; } }
    stem.append(".glb");
    return stem;
}

fn poll_dialog() {
    if !exporting { return; }
    var path: u8[>..] = [];
    let r = dialog::poll(path);
    if r == 0 { return; }
    exporting = false;
    if r < 0 || shown < 0 || shown >= game::peds_lib.characters.len { return; }
    export_path.clear();
    export_path.append(path);
    var j = job(render::JOB_EXPORT, shown);
    j.path.append(path[..min(path.len, j.path.cap)]);
    render::send_job(j);
}

var scroll_to: i64 = -1;            // a list row to bring into view
var list_h: f32 = 0.0;

let STEP_SLOTS: i64[4] = [stores::BIND_PREV_FILE, stores::BIND_PREV_SUB, stores::BIND_NEXT_FILE, stores::BIND_NEXT_SUB];

fn modifier_held() -> bool {
    let names = ["Left Ctrl", "Right Ctrl", "Left Shift", "Right Shift", "Left Alt", "Right Alt", "Left GUI", "Right GUI"];
    for n in names { if gfx::key_down(n) { return true; } }
    return false;
}

// The C# window's tunnel key handler in Peds mode: with no modifier and no
// text field taking keys, the bound previous and next keys (W, A and S, D
// by default) step through the character list, clamped and scrolled into
// view, and never reach the 3D view, as each repeat of a held key steps again.
fn step_keys(ctx: ui::Context) {
    let v .= render::views[V];
    v.taken_keys = 0;
    if items.len == 0 || ui::wants_keyboard(ctx) || gate::keys_blocked() || modifier_held() { return; }
    for s in STEP_SLOTS { v.taken_keys |= render::taken_bit(stores::binding_key(s)); }
    var codes: i64[4] = [0; 4];
    for s, k in STEP_SLOTS { codes[k] = gfx::scancode(stores::binding_key(s)); }
    for e in gfx::events() {
        if e.kind != gfx::EVENT_KEY || !e.down || e.mods != 0 { continue; }
        var delta = 0;
        for c, k in codes { if c != 0 && e.scancode == c { delta = if k < 2 { -1 } else { 1 }; } }
        if delta == 0 { continue; }
        var cur = -1;
        for i, k in items { if i == selected { cur = k; } }
        let next = if cur < 0 { 0 } else { clamp(cur + delta, 0, items.len - 1) };
        scroll_to = next;
        if items[next] != selected {
            selected = items[next];
            show(selected);
        }
    }
}

// Scrolls the character list so row `k` shows, as ListBox.ScrollIntoView.
fn bring_into_view(ctx: ui::Context, k: i64) {
    let row = theme::ROW_H;
    let top = k * row;
    let now = ui::group_get_scroll(ctx, "ped_list");
    let view_h = list_h;
    if top < now.y { ui::group_set_scroll(ctx, "ped_list", 0, top as! i64); }
    else if top + row > now.y + view_h { ui::group_set_scroll(ctx, "ped_list", 0, (top + row - view_h) as! i64); }
}

// The side panel as MainWindow.axaml stacks it: the search, the filter,
// Export .glb, then the characters.
fn side(ctx: ui::Context, h: f32) {
    let x = render::MARGIN;
    let w = render::SIDE_W - 2.0 * render::MARGIN;
    let y_filter = render::MARGIN + render::BOX_H + render::GAP;
    let y_export = y_filter + render::BOX_H + render::GAP;
    let y_speed = y_export + render::BUTTON_H + render::GAP;
    let top_h = y_speed + render::BOX_H + render::MARGIN;
    ui::layout_space_begin(ctx, ui::STATIC, top_h, 4);

    ui::layout_space_push(ctx, ui::rect(x, render::MARGIN, w, render::BOX_H));
    if render::search_field(ctx, search, "Search characters by name...") { search_changed_at = gfx::time(); }

    ui::layout_space_push(ctx, ui::rect(x, y_filter, w, render::BOX_H));
    theme::combo_box(ctx, FILTERS, filter, "Show people, animals or both");

    ui::layout_space_push(ctx, ui::rect(x, y_export, w, render::BUTTON_H));
    let can_export = has_meshes && !exporting;
    if !can_export { theme::disable_begin(ctx); }
    if ui::button_label(ctx, "Export .glb") {
        exporting = dialog::save_file(suggested_name(), "glTF binary", "glb");
    }
    if !can_export { theme::disable_end(ctx); }

    // Not in the C#: the movement speed every 3D view has here, under its controls.
    ui::layout_space_push(ctx, ui::rect(x, y_speed, w, render::BOX_H));
    render::speed_combo(ctx);
    ui::layout_space_end(ctx);

    list_h = max(theme::ROW_H, h - top_h - render::FOOTER_H);
    if scroll_to >= 0 {
        bring_into_view(ctx, scroll_to);
        scroll_to = -1;
    }
    ui::layout_row_dynamic(ctx, list_h, 1);
    let lv, open = theme::list_begin(ctx, "ped_list", items.len);
    if open {
        for k in lv.begin..lv.end {
            let i = items[k];
            let c = game::peds_lib.characters[i];
            let animal = c.kind == peds::PedKind.Animal;
            let picked, twice = render::list_row(ctx, if animal { icons::DOG } else { icons::USERS },
                                                 peds::character_name(game::peds_lib, c), peds::kind_label(c.kind), i == selected);
            if picked && i != selected {
                selected = i;
                show(i);
            }
        }
        theme::list_end(ctx);
    }
    render::list_footer(ctx, list_info);
}

fn draw(ctx: ui::Context, w: f32, h: f32) {
    if !info_set { set_info("Pick a character to assemble it."); info_set = true; }
    refresh_if_needed();
    poll_results();
    poll_dialog();
    step_keys(ctx);
    render::views[V].world = false;

    let page = render::page_style(ctx);
    ui::push_style(ctx, page);
    ui::layout_row_begin(ctx, ui::STATIC, h, 3);
    ui::layout_row_push(ctx, render::SIDE_W);
    if ui::group_begin(ctx, "peds_side", ui::WINDOW_NO_SCROLLBAR) {
        side(ctx, h);
        ui::group_end(ctx);
    }
    ui::layout_row_push(ctx, render::SPLIT_W);
    render::splitter(ctx);
    ui::layout_row_push(ctx, max(1.0, w - render::SIDE_W - render::SPLIT_W));
    let r = render::view_widget(ctx, V);
    ui::layout_row_end(ctx);
    ui::pop_style(ctx);
    if loading { render::busy_bar(ctx, r); }
    render::info_bar(ctx, r, info, HELP);
}
