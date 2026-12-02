// The Models tab and the 3D Model Preview Sidebar through the whole GUI:
// Ctrl+4..7 reach Models, Audio, Radio and Favorites; the Models list
// groups, searches and sorts the model categories; a model picked there,
// in the Explorer or in Favorites opens the sidebar with its stats; Lock
// Cam keeps the camera across models; a map block loads as a scene; an
// audio row, another Explorer folder or Close close the sidebar. Runs the
// GUI headless on a synthetic game folder, so it is AOT only.

import std;
import vec;
import os;
import gfx;
import ui;
import core.deflate;
import core.carve.carver;
import core.carve.kind;
import core.index.game_index;
import core.index.asset_category;
import core.index.model_lookup;
import core.awc.file;
import gui.theme;
import gui.game;
import gui.app;
import gui.explorer.tree;
import gui.explorer.state;
import gui.explorer.rows;
import gui.explorer.actions;
import gui.audio.player;
import gui.pages.favorites;
import gui.pages.models;
import gui.models.list;
import gui.render.gpu;
import gui.preview.sidebar;
import gui.preview.pane;
import gui.stores.settings_stores;
import gui.viewer.viewer;
import tests.check;
import tests.fixtures;
import tests.awc_test;
import tests.world_test;
namespace gui_models_test;

let W = 1400;
let H = 860;

// The synthetic archive's entries, in index order.
let E_PROP_SMALL = 0;
let E_PROP_TOWER = 1;       // the map block's model
let E_VEHICLE = 2;
let E_WORLD = 3;            // a World / Map model: previewable, not in Models
let E_BLOCK = 4;
let E_AUDIO = 5;

var file: u8[>..];

// A resource: its system and graphics pages as two zlib streams.
fn add_pages(cat: index::Category, tag: const u8[:], name: const u8[:], sys: const u8[:], gfx_page: const u8[:]) {
    var e = default<index::Entry>();
    e.archive = 0;
    e.offset = file.len as u64;
    e.kind = carve::Kind.Resource;
    e.category = cat;
    e.tag.append(tag);
    e.first_stream = game::ix.streams.len;
    e.stream_count = 2;
    let at, len = index::add_text(game::ix, name);
    e.name_at = at;
    e.name_len = len;
    for page in [sys, gfx_page] {
        var z: u8[>..] = [];
        zlib::compress(page, z);
        game::ix.streams.push(carve::ZStream { offset: file.len as u64, csize: z.len as u64, usize: page.len as u64 });
        file.append(z);
        while file.len % 16 != 0 { file.push(0); }
    }
    e.size = file.len as u64 - e.offset;
    game::ix.entries.push(e);
}

fn add_model(cat: index::Category, name: const u8[:]) {
    var sys: u8[>..] = [];
    var gfx_page: u8[>..] = [];
    fixtures::synthetic_drawable(sys, gfx_page);
    add_pages(cat, "dr", name, sys, gfx_page);
}

fn add_awc(name: const u8[:]) {
    var packets: u8[][>..] = [];
    var tone: i16[>..] = [];
    encode_tone(10, packets, tone);
    var body: u8[>..] = [];
    pack_blocks(packets, body);
    let doff = 16 + 4 + 16;
    var buf = zeros(doff);
    buf[..4].copy_from("ADAT");
    put(buf, 6, 0xFF00, 2);
    put(buf, 8, 1, 4);
    put(buf, 12, doff as u64, 4);
    put(buf, 16, (2 << 29) | 0x700, 4);
    put(buf, 20, chunk_word(awc::TAG_FORMAT, 10, doff as u64), 8);
    put(buf, 28, chunk_word(awc::TAG_DATA, body.len as u64, (doff + 10) as u64), 8);
    let fmt = buf.len;
    buf.push_n(0, 10);
    put(buf, fmt, 10 * 960, 4);
    put(buf, fmt + 8, 48000, 2);
    buf.append(body);
    var e = default<index::Entry>();
    e.archive = 0;
    e.offset = file.len as u64;
    e.size = buf.len as u64;
    e.kind = carve::Kind.Audio;
    e.category = index::Category.Audio;
    let at, len = index::add_text(game::ix, name);
    e.name_at = at;
    e.name_len = len;
    file.append(buf);
    while file.len % 16 != 0 { file.push(0); }
    game::ix.entries.push(e);
}

fn synthetic_game(root: const u8[:]) {
    index::clear_index(game::ix);
    file.clear();
    let at, len = index::add_text(game::ix, "models.rpf");
    add_model(index::Category.Props, "prop_small");
    add_model(index::Category.Props, "xa_tower_big_01");
    add_model(index::Category.Vehicles, "veh_test");
    add_model(index::Category.World, "world_rock");
    add_pages(index::Category.MapPlacements, "mp", "test_block", world_test::placement_sys("xa_tower_big_01"), zeros(16));
    add_awc("tone.awc");
    game::ix.archives.push(index::Archive { path_at: at, path_len: len, length: file.len, stamp: 0, first_entry: 0,
                                            entry_count: game::ix.entries.len });
    write_file(str(root, "/models.rpf"), file);
    index::build_model_lookup(game::ml, game::ix);
    game::root.clear();
    game::root.append(root);
    game::generation++;
}

fn frame(s: app::State&, ctx: ui::Context) {
    gfx::frame();
    app::input(ctx);
    app::frame(s, ctx);
    audioplay::poll();
    gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
    gfx::end_pass();
    ui::render(ctx);
}

fn frames(s: app::State&, ctx: ui::Context, n: i64) { for i in n { frame(s, ctx); } }

// A left-button drag from (x, y) by dx, over a few frames.
fn drag(s: app::State&, ctx: ui::Context, x: f32, y: f32, dx: f32) {
    gfx::inject_mouse(x, y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    for k in 1..5 {
        gfx::inject_mouse(x + dx * k / 4, y, 0, false);
        frame(s, ctx);
    }
    gfx::inject_mouse(x + dx, y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
    gfx::inject_mouse(1.0, H - 1.0, 0, false);
    frame(s, ctx);
}

fn ctrl_key(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key("Left Ctrl", true);
    gfx::inject_key(key, true);
    frame(s, ctx);
    gfx::inject_key(key, false);
    gfx::inject_key("Left Ctrl", false);
    frames(s, ctx, 2);
}

// Frames until the sidebar's load is done, a few seconds at most.
fn loaded(s: app::State&, ctx: ui::Context) {
    for i in 600 {
        frame(s, ctx);
        if i > 2 && !preview::loading { break; }
        sleep_ms(5);
    }
    frames(s, ctx, 2);
}

fn starts(text: const u8[:], prefix: const u8[:]) -> bool { text.len >= prefix.len && text[..prefix.len] == prefix }
fn ends(text: const u8[:], suffix: const u8[:]) -> bool { text.len >= suffix.len && text[text.len - suffix.len..] == suffix }

// The Models list's row of index row `row`, -1 when not listed.
fn models_pos(row: i64) -> i64 {
    for f, k in modelsview::filtered { if modelsview::items[f].row == row { return k; } }
    return -1;
}

fn mode_keys(s: app::State&, ctx: ui::Context) {
    ctrl_key(s, ctx, "4");
    check::eq(s.mode, app::MODE_MODELS, "Ctrl+4 shows Models");
    ctrl_key(s, ctx, "5");
    check::eq(s.mode, app::MODE_AUDIO, "Ctrl+5 shows Audio");
    ctrl_key(s, ctx, "6");
    check::eq(s.mode, app::MODE_RADIO, "Ctrl+6 shows Radio");
    ctrl_key(s, ctx, "7");
    check::eq(s.mode, app::MODE_FAVORITES, "Ctrl+7 shows Favorites");
    ctrl_key(s, ctx, "3");
    check::eq(s.mode, app::MODE_PEDS, "Ctrl+3 still shows Peds");
    ctrl_key(s, ctx, "1");
    check::eq(s.mode, app::MODE_EXPLORER, "Ctrl+1 shows the Explorer");
    check::that(app::MODE_LABELS[app::MODE_MODELS] == "Models", "the mode strip's fourth tab is Models");
    check::that(ends(app::MODE_TIPS[app::MODE_MODELS], "(Ctrl+4)") && ends(app::MODE_TIPS[app::MODE_FAVORITES], "(Ctrl+7)"),
                "the tips name the moved shortcuts");
}

fn categories() {
    check::that(modelsview::is_model_category(index::Category.Props), "Props is a model category");
    check::that(modelsview::is_model_category(index::Category.OtherModels), "Other models is one");
    check::that(!modelsview::is_model_category(index::Category.World), "World / Map is not one for the Models tab");
    check::that(preview::is_previewable(index::Category.World), "but the sidebar previews World / Map");
    check::that(preview::is_previewable(index::Category.MapPlacements) && preview::is_previewable(index::Category.Interiors),
                "and map placements and interiors");
    check::that(!preview::is_previewable(index::Category.Audio), "not audio");
    check::that(preview::is_scene_category(index::Category.Interiors) && !preview::is_scene_category(index::Category.World),
                "Time and Water show for blocks and interiors only");
}

fn texts() {
    var t: u8[>..] = [];
    preview::time_text(t, 13.0);
    check::that(t == "13:00", str("13 h is 13:00: ", t));
    t.clear();
    preview::time_text(t, 6.75);
    check::that(t == "06:45", str("6.75 h is 06:45: ", t));
    t.clear();
    preview::time_text(t, 24.5);
    check::that(t == "00:30", str("24.5 h wraps to 00:30: ", t));
    t.clear();
    preview::time_text(t, -1.0);
    check::that(t == "23:00", str("-1 h wraps to 23:00: ", t));
    preview::layer_triangles.clear();
    preview::layer_triangles.append([1234, 2]);
    t.clear();
    preview::layer_label(t, 1);
    check::that(t == "#1 \xc2\xb7 1,234 tris", str("a layer's label: ", t));
    t.clear();
    preview::layer_label(t, 0);
    check::that(t == "All", "the first layer is All");
    preview::layer_triangles.clear();
    var tip: u8[>..] = [];
    modelsview::group_tip(tip, 2);
    check::that(tip == "Indexed vehicles resources", str("a group's tip: ", tip));

    // About 4:3 of what the window leaves, within 420 and 48% of a wide window.
    preview::width = 0.0;
    check::eq(preview::pane_width(1400.0, 860.0), 672.0, "a 1400 x 860 window opens the sidebar at 48%");
    preview::width = 0.0;
    check::eq(preview::pane_width(800.0, 600.0), 493.0, "an 800 x 600 one at 4:3 of 370");
    check::eq(preview::pane_width(1400.0, 860.0), 493.0, "and the width stays once set");
    preview::width = 0.0;
}

fn models_list(s: app::State&, ctx: ui::Context) {
    ctrl_key(s, ctx, "4");
    check::eq(modelsview::counts[0], 3, "All Models counts the props and the vehicle");
    check::eq(modelsview::counts[1], 2, "Props has two");
    check::eq(modelsview::counts[2], 1, "Vehicles has one");
    check::eq(modelsview::counts[3], 0, "Weapons none");
    check::eq(models_pos(E_WORLD), -1, "a World / Map model is not listed");
    check::that(modelsview::list_info == "3 model resource(s)", str("the count: ", modelsview::list_info));
    check::that(models_pos(E_PROP_SMALL) == 0 && models_pos(E_VEHICLE) == 1 && models_pos(E_PROP_TOWER) == 2,
                "sorted by display name (prop_small, veh_test, xa_tower_big_01)");

    modelsview::set_group(2);
    check::eq(modelsview::filtered.len, 1, "the Vehicles group lists one");
    modelsview::set_group(0);
    modelsview::search.clear();
    modelsview::search.append("TOWER");
    modelsview::search_edited();
    sleep_ms(150);
    frames(s, ctx, 2);
    check::eq(modelsview::filtered.len, 1, "the search ignores case");
    modelsview::search.clear();
    var off: u8[>..] = [];
    explorer::hex_offset(off, game::ix.entries[E_VEHICLE].offset);
    modelsview::search.append(off);
    modelsview::search_edited();
    sleep_ms(150);
    frames(s, ctx, 2);
    check::that(models_pos(E_VEHICLE) >= 0, str("the search finds an offset: ", off));
    modelsview::search.clear();
    modelsview::search_edited();
    sleep_ms(150);
    frames(s, ctx, 2);
    check::eq(modelsview::filtered.len, 3, "an empty search lists them all");
    modelsview::set_sort(modelsview::SORT_TYPE);
    check::eq(modelsview::filtered.len, 3, "a sort keeps them all");
    modelsview::set_sort(modelsview::SORT_NAME);
}

fn sidebar_from_models(s: app::State&, ctx: ui::Context) {
    check::that(!preview::open, "the sidebar is closed until a model is picked");
    modelsview::select_only(models_pos(E_PROP_SMALL));
    loaded(s, ctx);
    check::that(preview::open && preview::row == E_PROP_SMALL, "a model picked in Models opens the sidebar on it");
    check::that(preview::title == "prop_small.#dr", str("its title is the display name: ", preview::title));
    check::that(starts(preview::mesh_stats, "1 meshes \xc2\xb7 ") && ends(preview::mesh_stats, " tris"),
                str("its mesh stats: ", preview::mesh_stats));
    check::that(preview::texture_stats == "1 textured \xc2\xb7 1 materials", str("its texture stats: ", preview::texture_stats));
    check::that(starts(preview::archive_info, "models.rpf \xc2\xb7 ") && ends(preview::archive_info, " B"),
                str("its archive line: ", preview::archive_info));
    check::that(render::views[render::VIEW_PREVIEW].has_single, "its meshes are in the sidebar's view");
    check::that(!preview::scene_mode, "a model shows no Time or Water");
    let side = preview::width;
    drag(s, ctx, W - side - 3.0, 500.0, -50.0);
    check::eq(preview::width, side + 50.0, "dragging its splitter widens the sidebar");
    check::eq(preview::audio_width, 360.0, "and leaves the audio pane's width alone");
    preview::width = side;

    // Lock Cam: the next model keeps the angle the camera had.
    let v .= render::views[render::VIEW_PREVIEW];
    v.cam.lock_camera = true;
    v.cam.yaw = 2.0;
    modelsview::select_only(models_pos(E_VEHICLE));
    loaded(s, ctx);
    check::that(preview::row == E_VEHICLE, "picking another model loads it");
    check::eq(render::views[render::VIEW_PREVIEW].cam.yaw, 2.0, "Lock Cam keeps the camera's angle");
    render::views[render::VIEW_PREVIEW].cam.lock_camera = false;
    modelsview::select_only(models_pos(E_PROP_TOWER));
    loaded(s, ctx);
    check::that(abs(render::views[render::VIEW_PREVIEW].cam.yaw - 0.7) < 1e-4, "without it the camera resets");

    preview::close();
    frames(s, ctx, 2);
    check::that(!preview::open && preview::title == "No model selected" && preview::mesh_stats == "No model loaded",
                "Close empties the sidebar");
}

fn row_of(ref: i64) -> i64 {
    for r, k in explorer::rows { if r.kind == explorer::RK_ENTRY && r.ref == ref { return k; } }
    return -1;
}

fn show_category(s: app::State&, ctx: ui::Context, name: const u8[:]) -> bool {
    var node = -1;
    for n, i in explorer::nodes { if n.kind == explorer::NK_CATEGORY && explorer::node_name(n) == name { node = i; } }
    check::that(node >= 0, str("the tree has the ", name, " category"));
    guard node >= 0 else { return false; }
    explorer::navigate(node, true);
    frames(s, ctx, 3);
    return true;
}

fn select_entry(s: app::State&, ctx: ui::Context, ref: i64) {
    let k = row_of(ref);
    check::that(k >= 0, str("the list shows entry ", ref));
    if k >= 0 { explorer::select_only(k); }
    frames(s, ctx, 2);
}

fn sidebar_from_explorer(s: app::State&, ctx: ui::Context) {
    ctrl_key(s, ctx, "1");
    guard show_category(s, ctx, "Props") else { return; }
    select_entry(s, ctx, E_PROP_SMALL);
    loaded(s, ctx);
    check::that(preview::open && preview::row == E_PROP_SMALL, "a model picked in the Explorer opens the sidebar");
    check::that(preview::shown(preview::PAGE_EXPLORER), "beside the Explorer");
    check::that(!preview::shown(preview::PAGE_OTHER), "but not beside World, Peds, Audio or Radio");

    guard show_category(s, ctx, "Audio") else { return; }
    check::that(!preview::open, "another folder closes the sidebar");
    select_entry(s, ctx, E_AUDIO);
    check::that(!preview::open, "an audio row leaves it closed");
    frames(s, ctx, 3);
    check::that(audioplay::is_open(), "the audio pane shows the AWC");
    check::eq(preview::audio_width, 360.0, "the audio pane opens 360 wide");
    // Its splitter, just left of it: dragged 40 left, the pane is 40 wider.
    drag(s, ctx, W - 360.0 - 3.0, 500.0, -40.0);
    check::eq(preview::audio_width, 400.0, "dragging its splitter widens the audio pane");
    drag(s, ctx, W - 400.0 - 3.0, 500.0, 300.0);
    check::eq(preview::audio_width, 280.0, "down to 280 at most narrow");
    preview::audio_width = 360.0;

    guard show_category(s, ctx, "World / Map") else { return; }
    select_entry(s, ctx, E_WORLD);
    loaded(s, ctx);
    check::that(preview::open && preview::row == E_WORLD && !preview::scene_mode, "a World / Map model previews as a model");

    guard show_category(s, ctx, "Map placements") else { return; }
    select_entry(s, ctx, E_BLOCK);
    // The worker may finish within the frame that selected it, so the block's own stats count too.
    check::that(preview::mesh_stats == "Loading world block..." || starts_with(preview::mesh_stats, "Map placement"),
                str("a map block loads as a world block: ", preview::mesh_stats));
    loaded(s, ctx);
    check::that(preview::scene_mode, "with Time and Water");
    check::that(render::views[render::VIEW_PREVIEW].world, "under the sky");
    check::that(starts(preview::mesh_stats, "Map placement    2 objects (2 with a known model)    1 models loaded    WASD"),
                str("its scene stats: ", preview::mesh_stats));

    // An audio row picked in the Explorer closes the sidebar for the audio pane.
    guard show_category(s, ctx, "Props") else { return; }
    select_entry(s, ctx, E_PROP_TOWER);
    loaded(s, ctx);
    check::that(preview::open, "the sidebar is open again");
    audioplay::open_entry(game::ix.entries[E_AUDIO]);
    frames(s, ctx, 2);
    check::that(!preview::open, "the audio preview opening closes it");
    audioplay::close();
    frames(s, ctx, 2);
}

fn sidebar_from_favorites(s: app::State&, ctx: ui::Context) {
    explorer::set_favorite(explorer::Row { kind: explorer::RK_ENTRY, ref: E_VEHICLE }, "");
    explorer::set_favorite(explorer::Row { kind: explorer::RK_ENTRY, ref: E_WORLD }, "");
    ctrl_key(s, ctx, "7");
    var vehicle = -1;
    var world = -1;
    for r, k in favview::items {
        if r.kind == explorer::RK_ENTRY && r.ref == E_VEHICLE { vehicle = k; }
        if r.kind == explorer::RK_ENTRY && r.ref == E_WORLD { world = k; }
    }
    check::that(vehicle >= 0 && world >= 0, "Favorites lists both");
    guard vehicle >= 0 && world >= 0 else { return; }
    favview::selected = world;
    frames(s, ctx, 2);
    check::that(!preview::open, "a World / Map favorite does not open the sidebar");
    favview::selected = vehicle;
    loaded(s, ctx);
    check::that(preview::open && preview::row == E_VEHICLE, "a model favorite does");
    check::that(preview::is_favorite(), "and its star is lit");
    preview::toggle_favorite();
    check::that(!preview::is_favorite(), "the star removes the favorite");
    preview::toggle_favorite();
    check::that(preview::is_favorite(), "and adds it back");
    preview::close();
    frames(s, ctx, 2);
}

fn run() {
    let root = check::tmp("crabforge_models_game");
    make_dir(root);
    guard gfx::open_headless(W, H) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    theme::fonts = theme::load_fonts(1.0);
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    audioplay::use_offline();
    var s = app::State { started: true, .. };
    synthetic_game(root);
    stores::reset_bindings();
    frames(s, ctx, 3);
    categories();
    texts();
    mode_keys(s, ctx);
    models_list(s, ctx);
    sidebar_from_models(s, ctx);
    sidebar_from_explorer(s, ctx);
    sidebar_from_favorites(s, ctx);
    ctrl_key(s, ctx, "1");
    audioplay::close();
    viewer::shutdown();
    // The sidebar's meshes go with this gfx session: the next test opens another.
    preview::close();
}

fn ::test_gui_models() { gui_models_test::run(); }
