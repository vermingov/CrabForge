// The viewer's keys (ViewerWindow.OnWindowKeyDown and the keybindings
// store) through the whole GUI: W/S, A/D, Space and M as bound, the arrows
// and Page Up/Down, in every mode the viewer has, opened from the Explorer
// list as a user opens it; rebinding in the store and a keybindings.json
// the C# wrote take effect. Runs the GUI headless on a synthetic game
// folder, so it is AOT only.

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
import core.imaging.png;
import gui.theme;
import gui.gate;
import gui.game;
import gui.app;
import gui.explorer.tree;
import gui.explorer.state;
import gui.explorer.rows;
import gui.audio.player;
import gui.stores.settings_stores;
import gui.render.gpu;
import gui.dialogs.common;
import gui.dialogs.presets;
import gui.viewer.loader;
import gui.viewer.viewer;
import gui.preview.sidebar;
import gui.viewer.view_audio;
import gui.viewer.view_video;
import tests.check;
import tests.fixtures;
import tests.awc_test;
import tests.shaders_test;
namespace gui_viewer_keys_test;

let W = 1400;
let H = 860;

// Whether something was open over the dialogs last frame: a drop-down.
fn dropdown_open() -> bool {
    for c in gate::last_covers { if c.layer == gate::MENU { return true; } }
    return false;
}

// Escape with a dialog's own drop-down open closes only the drop-down, as
// the C#'s ComboBox took it; the next Escape closes the dialog.
fn dialog_escape(s: app::State&, ctx: ui::Context) {
    dialogs::open_presets();
    frames(s, ctx, 3);
    check::that(dialogs::is_open(), "Settings > Presets opens its dialog");
    let r = dialogs::last_combo;
    let x = r.x + r.w * 0.5;
    let y = r.y + r.h * 0.5;
    gfx::inject_mouse(x, y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
    check::that(dropdown_open(), "a click on Color Tag opens its drop-down");
    tap(s, ctx, "Escape");
    check::that(!dropdown_open(), "Escape closes the drop-down");
    check::that(dialogs::is_open(), "and leaves the dialog open");
    tap(s, ctx, "Escape");
    check::that(!dialogs::is_open(), "the next Escape closes the dialog");
    // The mouse off the main window's widgets for the tests after this one.
    gfx::inject_mouse(1.0, H - 1.0, 0, false);
    frames(s, ctx, 2);
}

// The synthetic archive's entries, in index order.
let E_MODEL_A = 0;
let E_MODEL_B = 1;
let E_DICT = 2;
let E_PNG = 3;
let E_AUDIO_2 = 4;
let E_AUDIO_1 = 5;
let E_VIDEO = 6;
let E_XML = 7;
let E_BIN = 8;
let E_SHADER = 9;
let ENTRY_COUNT = 10;

let KEYS_1 = ["W", "A", "Up", "Left", "PageUp"];
let KEYS_2 = ["S", "D", "Down", "Right", "PageDown"];
let KEYS_3 = ["W", "A", "Up", "Left"];
let KEYS_4 = ["S", "D", "Down", "Right"];
let KEYS_5 = ["W", "A", "Left"];
let KEYS_6 = ["S", "D", "Right"];
let KEYS_7 = ["Up", "Down"];
let KEYS_8 = ["W", "A"];
let KEYS_9 = ["S", "D"];
let KEYS_10 = ["D", "Right"];
let KEYS_11 = ["A", "Left"];
let KEYS_12 = ["W", "S"];
let KEYS_13 = ["Space", "M"];

var file: u8[>..];

fn add_raw(kind: carve::Kind, cat: index::Category, tag: const u8[:], name: const u8[:], blob: const u8[:]) {
    var e = default<index::Entry>();
    e.archive = 0;
    e.offset = file.len as u64;
    e.size = blob.len as u64;
    e.kind = kind;
    e.category = cat;
    e.tag.append(tag);
    let at, len = index::add_text(game::ix, name);
    e.name_at = at;
    e.name_len = len;
    file.append(blob);
    game::ix.entries.push(e);
}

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

// One texture of a dictionary: its struct at `tp`, 64x32 BC1 texels at
// graphics offset `texels`, its name after 8 zero bytes at `name_at`.
fn put_texture(sys: u8[:], tp: i64, texels: i64, name_at: i64, name: const u8[:]) {
    fixtures::put64(sys, tp + 0x18, fixtures::gp(texels));
    fixtures::put64(sys, tp + 0x30, fixtures::sp(name_at));
    fixtures::put16(sys, tp + 0x38, 64);
    fixtures::put16(sys, tp + 0x3a, 32);
    sys[tp + 0x3f] = 71;
    for c, i in name { sys[name_at + 8 + i] = c; }
}

// A texture dictionary of two textures.
fn add_dictionary() {
    var sys = zeros(0x400);
    fixtures::put64(sys, 0x20, fixtures::sp(0x100));
    fixtures::put16(sys, 0x28, 2);
    fixtures::put64(sys, 0x100, 0xabcdef);
    fixtures::put64(sys, 0x108, 0xabcdf0);
    fixtures::put64(sys, 0x30, fixtures::sp(0x140));
    fixtures::put16(sys, 0x38, 2);
    fixtures::put16(sys, 0x3a, 2);
    fixtures::put64(sys, 0x140, fixtures::sp(0x180));
    fixtures::put64(sys, 0x148, fixtures::sp(0x280));
    put_texture(sys, 0x180, 0, 0x200, "tex_a");
    put_texture(sys, 0x280, 1024, 0x300, "tex_b");
    var texels = zeros(2048);
    for b in 256 { texels[b * 8] = 0x1f; texels[b * 8 + 1] = if b < 128 { 0xf8 } else { 0x07 }; }
    add_pages(index::Category.TextureDicts, "td", "two_textures", sys, texels);
}

// An AWC of `streams` Opus streams, a short tone each.
fn add_awc(name: const u8[:], streams: i64) {
    var packets: u8[][>..] = [];
    var tone: i16[>..] = [];
    encode_tone(10, packets, tone);
    var body: u8[>..] = [];
    pack_blocks(packets, body);
    let sc = streams;
    let doff = 16 + 4 * sc + 2 * 8 * sc;
    var buf = zeros(doff);
    buf[..4].copy_from("ADAT");
    put(buf, 6, 0xFF00, 2);
    put(buf, 8, sc as u64, 4);
    put(buf, 12, doff as u64, 4);
    var payload = doff;
    for s in sc {
        put(buf, 16 + 4 * s, (2 << 29) | (0x700 + s) as u64, 4);
        let chunks = 16 + 4 * sc + 16 * s;
        put(buf, chunks, chunk_word(awc::TAG_FORMAT, 10, payload as u64), 8);
        put(buf, chunks + 8, chunk_word(awc::TAG_DATA, body.len as u64, (payload + 10) as u64), 8);
        payload += 10 + body.len;
    }
    for s in sc {
        let fmt = buf.len;
        buf.push_n(0, 10);
        put(buf, fmt, 10 * 960, 4);
        put(buf, fmt + 8, 48000, 2);
        buf.append(body);
    }
    add_raw(carve::Kind.Audio, index::Category.Audio, "", name, buf);
}

fn bk2_header() -> u8[>..] {
    var b = zeros(4096);
    let h: u8[:] = b;
    h[0] = 'K'; h[1] = 'B'; h[2] = '2'; h[3] = 'j';
    check::put32(h, 4, 4096 - 8);
    check::put32(h, 8, 300);
    check::put32(h, 16, 300);
    check::put32(h, 20, 640);
    check::put32(h, 24, 360);
    check::put32(h, 28, 30);
    check::put32(h, 32, 1);
    return b;
}

fn synthetic_game(root: const u8[:]) {
    index::clear_index(game::ix);
    file.clear();
    let at, len = index::add_text(game::ix, "keys.rpf");
    var sys: u8[>..] = [];
    var gfx_page: u8[>..] = [];
    fixtures::synthetic_drawable(sys, gfx_page);
    add_pages(index::Category.Props, "dr", "prop_key_a", sys, gfx_page);
    add_pages(index::Category.Props, "dr", "prop_key_b", sys, gfx_page);
    add_dictionary();
    var px: u8[>..] = [];
    for i in 16 * 16 { px.append([(i * 3) as! u8, 90, 160, 255]); }
    var png: u8[>..] = [];
    imaging::png_write_to(png, px, 16, 16);
    add_raw(carve::Kind.Png, index::Category.UiText, "", "key_image.png", png);
    add_awc("two_tracks.awc", 2);
    add_awc("one_track.awc", 1);
    add_raw(carve::Kind.Video, index::Category.Video, "", "intro.bk2", bk2_header());
    var xml: u8[>..] = [];
    xml.append("<?xml version=\"1.0\"?>\n<Items>\n");
    for i in 200 { format(xml, "  <Item>", i, "</Item>\n"); }
    xml.append("</Items>\n");
    add_raw(carve::Kind.Xml, index::Category.Configs, "", "keys.meta", xml);
    var bin: u8[>..] = [];
    for i in 600 { bin.push(((i * 37) % 256) as! u8); }
    add_raw(carve::Kind.Bin, index::Category.Binary, "", "blob.bin", bin);
    var ps: u8[>..] = [];
    sample_cache(ps);
    add_raw(carve::Kind.Shader, index::Category.Shaders, "", "shaders.psocache", ps);
    game::ix.archives.push(index::Archive { path_at: at, path_len: len, length: file.len, stamp: 0, first_entry: 0,
                                            entry_count: game::ix.entries.len });
    write_file(str(root, "/keys.rpf"), file);
    game::root.clear();
    game::root.append(root);
    game::generation++;
}

fn draw(s: app::State&, ctx: ui::Context) {
    app::frame(s, ctx);
    gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
    gfx::end_pass();
    ui::render(ctx);
}

// One frame, its input fed as the app feeds it.
fn frame(s: app::State&, ctx: ui::Context) {
    gfx::frame();
    app::input(ctx);
    draw(s, ctx);
}

fn frames(s: app::State&, ctx: ui::Context, n: i64) { for i in n { frame(s, ctx); } }

// A key pressed in one frame and let go in the next, as a user taps it.
fn tap(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key(key, true);
    frame(s, ctx);
    gfx::inject_key(key, false);
    frames(s, ctx, 2);
}

// Frames until what the viewer shows has loaded (a model's meshes in its
// view too), at most a few seconds.
fn settle(s: app::State&, ctx: ui::Context) {
    for i in 400 {
        frame(s, ctx);
        if viewer::mode != viewer::MODE_NONE && i > 3 { break; }
        sleep_ms(5);
    }
    frames(s, ctx, 3);
}

fn at_entry() -> i64 { if viewer::items.len > 0 { viewer::items[viewer::current].row } else { -1 } }

// Opens the viewer on entry `row` with every entry as its list (the
// Explorer's file rows of the archive, in order).
fn open_on(s: app::State&, ctx: ui::Context, row: i64) {
    viewer::begin_items();
    for r in ENTRY_COUNT { viewer::add_entry(r); }
    viewer::show(row);
    settle(s, ctx);
}

// Taps `key` with the viewer on `row` and checks where it went.
fn moves(s: app::State&, ctx: ui::Context, row: i64, key: const u8[:], want: i64, what: const u8[:]) {
    open_on(s, ctx, row);
    tap(s, ctx, key);
    settle(s, ctx);
    check::eq(at_entry(), want, str(what, ": ", key));
}

// moves() for each key of `keys`; each is copied first, since a viewer
// step may shrink the data the list's strings could be read from.
fn moves_each(s: app::State&, ctx: ui::Context, keys: const u8[:][:], row: i64, want: i64, what: const u8[:]) {
    for i in keys.len {
        var key: u8[..16] = [];
        key.append(keys[i]);
        moves(s, ctx, row, key, want, what);
    }
}

fn mode_keys(s: app::State&, ctx: ui::Context) {
    // A model: W/S and A/D step files, as the arrows and Page Up/Down do.
    moves_each(s, ctx, KEYS_1, E_MODEL_B, E_MODEL_A, "model: back a file");
    moves_each(s, ctx, KEYS_2, E_MODEL_A, E_MODEL_B, "model: on a file");
    // A single image: the same.
    moves_each(s, ctx, KEYS_3, E_PNG, E_DICT, "image: back a file");
    moves_each(s, ctx, KEYS_4, E_PNG, E_AUDIO_2, "image: on a file");
    // A video: the same, and Space plays.
    moves_each(s, ctx, KEYS_3, E_VIDEO, E_AUDIO_1, "video: back a file");
    moves_each(s, ctx, KEYS_4, E_VIDEO, E_XML, "video: on a file");
    // Text and hex: W/S, A/D and Left/Right step files; Up/Down scroll the text instead.
    moves_each(s, ctx, KEYS_5, E_XML, E_VIDEO, "text: back a file");
    moves_each(s, ctx, KEYS_6, E_XML, E_BIN, "text: on a file");
    moves_each(s, ctx, KEYS_7, E_XML, E_XML, "text: the arrow keeps the file");
    moves_each(s, ctx, KEYS_8, E_BIN, E_XML, "hex: back a file");
    moves_each(s, ctx, KEYS_9, E_BIN, E_SHADER, "hex: on a file");
    moves_each(s, ctx, KEYS_7, E_BIN, E_BIN, "hex: the arrow keeps the file");
    // Shaders: W/S and A/D step files; the arrows are the list's.
    moves_each(s, ctx, KEYS_8, E_SHADER, E_BIN, "shaders: back a file");
    moves_each(s, ctx, KEYS_10, E_BIN, E_SHADER, "hex to shaders: on a file");

    // A dictionary: W/S and Up/Down step its textures, A/D and Left/Right files.
    open_on(s, ctx, E_DICT);
    check::eq(viewer::dict.len, 2, "the dictionary lists two textures");
    check::eq(viewer::dict_selected, 0, "and shows the first");
    tap(s, ctx, "S");
    settle(s, ctx);
    check::eq(viewer::dict_selected, 1, "dictionary: S shows the next texture");
    check::eq(at_entry(), E_DICT, "dictionary: and stays on the file");
    tap(s, ctx, "W");
    settle(s, ctx);
    check::eq(viewer::dict_selected, 0, "dictionary: W the previous texture");
    tap(s, ctx, "Down");
    settle(s, ctx);
    check::eq(viewer::dict_selected, 1, "dictionary: Down the next texture");
    tap(s, ctx, "Up");
    settle(s, ctx);
    check::eq(viewer::dict_selected, 0, "dictionary: Up the previous texture");
    moves_each(s, ctx, KEYS_11, E_DICT, E_MODEL_B, "dictionary: back a file");
    moves_each(s, ctx, KEYS_10, E_DICT, E_PNG, "dictionary: on a file");

    // Audio: W/S and Up/Down step tracks, A/D files, Space plays and stops, M mutes.
    open_on(s, ctx, E_AUDIO_2);
    check::eq(viewer::vt.tracks.len, 2, "the audio entry has two tracks");
    tap(s, ctx, "S");
    check::eq(viewer::vt_selected, 1, "audio: S selects the next track");
    tap(s, ctx, "W");
    check::eq(viewer::vt_selected, 0, "audio: W the previous one");
    tap(s, ctx, "Down");
    check::eq(viewer::vt_selected, 1, "audio: Down the next one");
    tap(s, ctx, "Up");
    check::eq(viewer::vt_selected, 0, "audio: Up the previous one");
    check::eq(at_entry(), E_AUDIO_2, "audio: track keys keep the file");
    check::that(!viewer::vt_playing, "audio: nothing plays yet");
    tap(s, ctx, "Space");
    check::that(viewer::vt_playing, "audio: Space plays the track");
    tap(s, ctx, "S");
    check::that(viewer::vt_selected == 1 && viewer::vt_playing, "audio: the next track plays on");
    tap(s, ctx, "Space");
    check::that(!viewer::vt_playing, "audio: Space stops it");
    let muted = audioplay::muted;
    tap(s, ctx, "M");
    check::that(audioplay::muted != muted, "audio: M mutes");
    tap(s, ctx, "M");
    check::that(audioplay::muted == muted, "audio: M again unmutes");
    moves_each(s, ctx, KEYS_11, E_AUDIO_2, E_PNG, "audio: back a file");
    moves_each(s, ctx, KEYS_10, E_AUDIO_2, E_AUDIO_1, "audio: on a file");
    // One track is a list too: W/S keep the file.
    moves_each(s, ctx, KEYS_12, E_AUDIO_1, E_AUDIO_1, "audio of one track: the key keeps the file");

    // A model and the image: Space and M do nothing there.
    moves_each(s, ctx, KEYS_13, E_MODEL_A, E_MODEL_A, "model: the key keeps the file");
    let before = audioplay::muted;
    moves(s, ctx, E_PNG, "M", E_PNG, "image: M keeps the file");
    check::that(audioplay::muted == before, "image: M mutes nothing");
}

// Held, a key comes again with each of the system's repeats, as Avalonia's
// KeyDown did; and two taps in one slow frame are two steps.
fn repeats(s: app::State&, ctx: ui::Context) {
    open_on(s, ctx, E_MODEL_A);
    gfx::inject_key("D", true);
    frame(s, ctx);
    gfx::inject_key("D", true);
    frame(s, ctx);
    gfx::inject_key("D", true);
    frame(s, ctx);
    gfx::inject_key("D", false);
    settle(s, ctx);
    check::eq(at_entry(), E_PNG, "held D: the press and each repeat step on a file");
    open_on(s, ctx, E_MODEL_A);
    for i in 2 {
        gfx::inject_key("S", true);
        gfx::inject_key("S", false);
    }
    frame(s, ctx);
    settle(s, ctx);
    check::eq(at_entry(), E_DICT, "two taps of S in one frame: two files on");
}

// The model view clicked: W/S still step files (the C# viewer took them
// before its viewport did), and the keys the viewer does not take fly.
fn model_view_keys(s: app::State&, ctx: ui::Context) {
    open_on(s, ctx, E_MODEL_B);
    gfx::inject_mouse(800.0, 450.0, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(800.0, 450.0, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    gfx::inject_mouse(800.0, 450.0, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
    check::that(render::views[render::VIEW_MODEL].pointer.focused, "a click gives the model view the keys");
    let pan = render::views[render::VIEW_MODEL].cam.pan;
    gfx::inject_key("W", true);
    frames(s, ctx, 6);
    gfx::inject_key("W", false);
    settle(s, ctx);
    check::eq(at_entry(), E_MODEL_A, "model view focused: W steps back a file");
    let moved = render::views[render::VIEW_MODEL].cam.pan;
    check::that(moved.x == pan.x && moved.y == pan.y && moved.z == pan.z, "and does not fly the camera");
    // E is no binding: it lifts the camera.
    gfx::inject_mouse(800.0, 450.0, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    gfx::inject_mouse(800.0, 450.0, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
    let start = render::views[render::VIEW_MODEL].cam.pan;
    gfx::inject_key("E", true);
    for i in 6 { frame(s, ctx); sleep_ms(10); }
    gfx::inject_key("E", false);
    frames(s, ctx, 2);
    check::that(render::views[render::VIEW_MODEL].cam.pan.y != start.y, "E flies the camera up");
    check::eq(at_entry(), E_MODEL_A, "and keeps the file");
}

// First Person in the viewer (v0.10.0): F turns it on and gives the view
// the keys, W then flies instead of stepping a file while the arrows still
// step, and Escape leaves First Person before it closes the window.
fn first_person_keys(s: app::State&, ctx: ui::Context) {
    open_on(s, ctx, E_MODEL_B);
    let v .= render::views[render::VIEW_MODEL];
    tap(s, ctx, "F");
    check::that(v.cam.first_person && v.pointer.focused, "F: First Person, the view has the keys");
    check::that(!gfx::mouse_relative(), "the viewer's F holds no mouse until the view is clicked");
    let eye = v.cam.fp_pos;
    gfx::inject_key("W", true);
    for i in 6 { frame(s, ctx); sleep_ms(10); }
    gfx::inject_key("W", false);
    settle(s, ctx);
    check::eq(at_entry(), E_MODEL_B, "W keeps the file in First Person");
    check::that(v.cam.fp_pos != eye, "and flies the eye");
    tap(s, ctx, "Up");
    settle(s, ctx);
    check::eq(at_entry(), E_MODEL_A, "Up still steps back a file");
    check::that(v.cam.first_person, "and First Person stays on");
    tap(s, ctx, "Escape");
    check::that(viewer::shown && !v.cam.first_person, "Escape leaves First Person and keeps the viewer open");
    tap(s, ctx, "F");
    check::that(v.cam.first_person, "F again");
    tap(s, ctx, "F");
    check::that(!v.cam.first_person, "and F once more turns it off");
    tap(s, ctx, "Escape");
    check::that(!viewer::shown, "Escape outside First Person closes the viewer");
}

// Rebinding: the new key steps, the old one no longer does; a C#
// keybindings.json is read as the C# wrote it.
fn rebound(s: app::State&, ctx: ui::Context) {
    stores::set_binding(stores::BIND_PREV_FILE, "I");
    stores::set_binding(stores::BIND_NEXT_FILE, "K");
    moves(s, ctx, E_MODEL_B, "I", E_MODEL_A, "rebound: I steps back");
    moves(s, ctx, E_MODEL_A, "K", E_MODEL_B, "rebound: K steps on");
    moves(s, ctx, E_PNG, "W", E_PNG, "rebound: W no longer steps an image");
    stores::reset_bindings();
    stores::save_bindings();
    write_file(settings::write_path("keybindings.json"),
               "{\n  \"PrevFile\": \"PageUp\",\n  \"NextFile\": \"Next\",\n  \"PrevSubItem\": \"J\",\n  \"NextSubItem\": \"L\",\n  \"PlayPause\": \"Enter\",\n  \"ToggleMute\": \"N\"\n}");
    stores::load_bindings();
    moves(s, ctx, E_PNG, "L", E_AUDIO_2, "C# keybindings.json: L steps on (NextSubItem)");
    moves(s, ctx, E_PNG, "J", E_DICT, "C# keybindings.json: J steps back (PrevSubItem)");
    open_on(s, ctx, E_AUDIO_2);
    tap(s, ctx, "Return");
    check::that(viewer::vt_playing, "C# keybindings.json: Enter plays (PlayPause)");
    tap(s, ctx, "Return");
    check::that(!viewer::vt_playing, "C# keybindings.json: Enter stops");
    let muted = audioplay::muted;
    tap(s, ctx, "N");
    check::that(audioplay::muted != muted, "C# keybindings.json: N mutes (ToggleMute)");
    tap(s, ctx, "N");
    stores::reset_bindings();
    stores::save_bindings();
}

// The viewer opened the way a user opens it: a row of the Explorer's list
// selected, Enter pressed; then S steps on.
fn from_the_explorer(s: app::State&, ctx: ui::Context) {
    viewer::close_viewer(ctx);
    frames(s, ctx, 2);
    var props = -1;
    for n, i in explorer::nodes { if n.kind == explorer::NK_CATEGORY && explorer::node_name(n) == "Props" { props = i; } }
    check::that(props >= 0, "the tree has the Props category");
    guard props >= 0 else { return; }
    explorer::navigate(props, true);
    frames(s, ctx, 3);
    var k = -1;
    for r, i in explorer::rows { if r.kind == explorer::RK_ENTRY && r.ref == E_MODEL_A { k = i; } }
    check::that(k >= 0, "Props lists the first model");
    guard k >= 0 else { return; }
    explorer::select_only(k);
    explorer::focus_pane = explorer::PANE_LIST;
    frames(s, ctx, 2);
    tap(s, ctx, "Return");
    settle(s, ctx);
    check::that(viewer::is_open(), "Enter on the row opens the viewer");
    check::eq(at_entry(), E_MODEL_A, "on that row's file");
    tap(s, ctx, "S");
    settle(s, ctx);
    check::eq(at_entry(), E_MODEL_B, "and S steps to the next file");
    tap(s, ctx, "W");
    settle(s, ctx);
    check::eq(at_entry(), E_MODEL_A, "and W back");
    // Escape comes in while the viewer's window is being built; closing it
    // there is a ui misuse, which aborts the program at the next frame.
    tap(s, ctx, "Escape");
    check::that(!viewer::is_open(), "Escape closes the viewer");
    frames(s, ctx, 2);
}

fn run() {
    let root = check::tmp("crabforge_viewer_keys_game");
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
    mode_keys(s, ctx);
    repeats(s, ctx);
    model_view_keys(s, ctx);
    first_person_keys(s, ctx);
    rebound(s, ctx);
    from_the_explorer(s, ctx);
    dialog_escape(s, ctx);
    // Leave no viewer open: the tests after this one need the main window's keys.
    viewer::close_viewer(ctx);
    viewer::shutdown();
    // The sidebar's meshes go with this gfx session: the next test opens another.
    preview::close();
}

fn ::test_gui_viewer_keys() { gui_viewer_keys_test::run(); }
