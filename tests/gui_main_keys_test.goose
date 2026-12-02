// The main window's navigation keys (MainWindow.OnWindowKeyDown's block for
// Explorer, Audio and Radio, gui/main_keys.goose) through the whole GUI:
// W/S and the arrows step files, entries, banks and songs; D/Right take the
// keys into the preview pane and A/Left back out; Space plays and M mutes
// there; held keys repeat; a dialog takes them all. Runs the GUI headless
// on a synthetic game folder, so it is AOT only.

import std;
import vec;
import os;
import gfx;
import ui;
import core.carve.kind;
import core.index.game_index;
import core.index.asset_category;
import core.awc.file;
import gui.theme;
import gui.game;
import gui.app;
import gui.dialogs.common;
import gui.dialogs.favorite;
import gui.explorer.tree;
import gui.explorer.state;
import gui.explorer.rows;
import gui.pages.explorer;
import gui.audio.player;
import gui.audio.pane;
import gui.audio.meta_cache;
import gui.audio.library;
import gui.radio.types;
import gui.radio.model;
import gui.pages.audio;
import gui.pages.radio;
import gui.viewer.viewer;
import gui.stores.settings_stores;
import tests.check;
import tests.awc_test;
namespace gui_main_keys_test;

let W = 1400;
let H = 860;
// Over a row of the Explorer list (the Configs category's forty files) or
// below the rows of the Audio and Radio lists, and over the empty end of
// the preview pane's track list.
let LIST_X: f32 = 600.0;
let LIST_Y: f32 = 400.0;
let PANE_X: f32 = 1230.0;
let PANE_Y: f32 = 600.0;

// The synthetic archive's entries, in index order.
let E_ALPHA = 0;        // three tracks
let E_BETA = 1;         // two tracks
let E_GAMMA = 2;        // one track
let E_VIDEO = 3;

var file: u8[>..];

fn add_raw(kind: carve::Kind, cat: index::Category, name: const u8[:], blob: const u8[:]) {
    var e = default<index::Entry>();
    e.archive = 0;
    e.offset = file.len as u64;
    e.size = blob.len as u64;
    e.kind = kind;
    e.category = cat;
    let at, len = index::add_text(game::ix, name);
    e.name_at = at;
    e.name_len = len;
    file.append(blob);
    while file.len % 16 != 0 { file.push(0); }
    game::ix.entries.push(e);
}

// An AWC of `streams` Opus streams, a short tone each.
fn add_awc(name: const u8[:], streams: i64) {
    var packets: u8[][>..] = [];
    var tone: i16[>..] = [];
    encode_tone(10, packets, tone);
    var body: u8[>..] = [];
    pack_blocks(packets, body);
    let doff = 16 + 4 * streams + 2 * 8 * streams;
    var buf = zeros(doff);
    buf[..4].copy_from("ADAT");
    put(buf, 6, 0xFF00, 2);
    put(buf, 8, streams as u64, 4);
    put(buf, 12, doff as u64, 4);
    var payload = doff;
    for s in streams {
        put(buf, 16 + 4 * s, (2 << 29) | (0x700 + s) as u64, 4);
        let chunks = 16 + 4 * streams + 16 * s;
        put(buf, chunks, chunk_word(awc::TAG_FORMAT, 10, payload as u64), 8);
        put(buf, chunks + 8, chunk_word(awc::TAG_DATA, body.len as u64, (payload + 10) as u64), 8);
        payload += 10 + body.len;
    }
    for s in streams {
        let fmt = buf.len;
        buf.push_n(0, 10);
        put(buf, fmt, 10 * 960, 4);
        put(buf, fmt + 8, 48000, 2);
        buf.append(body);
    }
    add_raw(carve::Kind.Audio, index::Category.Audio, name, buf);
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
    add_awc("alpha.awc", 3);
    add_awc("beta.awc", 2);
    add_awc("gamma.awc", 1);
    add_raw(carve::Kind.Video, index::Category.Video, "intro.bk2", bk2_header());
    for i in 40 { add_raw(carve::Kind.Text, index::Category.Configs, str("notes_", i, ".txt"), "text"); }
    game::ix.archives.push(index::Archive { path_at: at, path_len: len, length: file.len, stamp: 0, first_entry: 0,
                                            entry_count: game::ix.entries.len });
    write_file(str(root, "/keys.rpf"), file);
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

// A left click at (x, y): the mouse moves there, goes down, comes up.
fn click_at(s: app::State&, ctx: ui::Context, x: f32, y: f32) {
    gfx::inject_mouse(x, y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
}

// A key pressed in one frame and let go in the next, as a user taps it.
fn tap(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key(key, true);
    frame(s, ctx);
    gfx::inject_key(key, false);
    frames(s, ctx, 2);
}

// A key held through `n` key-down events: the press and n - 1 repeats.
fn hold(s: app::State&, ctx: ui::Context, key: const u8[:], n: i64) {
    for i in n {
        gfx::inject_key(key, true);
        frame(s, ctx);
    }
    gfx::inject_key(key, false);
    frames(s, ctx, 2);
}

// Frames until the preview has decoded what it opened, a few seconds at most.
fn decoded(s: app::State&, ctx: ui::Context) {
    for i in 400 {
        frame(s, ctx);
        if i > 8 && !audioplay::loading && audioplay::decode_thread < 0 && audioplay::decode_due < 0.0 { break; }
        sleep_ms(5);
    }
    frames(s, ctx, 2);
}

fn current_ref() -> i64 {
    if explorer::cur_row < 0 || explorer::cur_row >= explorer::rows.len { return -1; }
    return explorer::rows[explorer::cur_row].ref;
}

fn row_of(ref: i64) -> i64 {
    for r, k in explorer::rows { if r.kind == explorer::RK_ENTRY && r.ref == ref { return k; } }
    return -1;
}

// Shows the category node `name` in the Explorer list.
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
    explorer::focus_pane = explorer::PANE_LIST;
    audioplay::pane_active = false;
    audioplay::pane_focus = false;
    frames(s, ctx, 2);
}

fn explorer_keys(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_EXPLORER;
    frames(s, ctx, 3);
    guard show_category(s, ctx, "Audio") else { return; }
    select_entry(s, ctx, E_ALPHA);
    decoded(s, ctx);
    check::that(audioplay::is_open() && audioplay::tracks.len == 3, "explorer: the selected AWC fills the pane");

    tap(s, ctx, "S");
    check::eq(current_ref(), E_BETA, "explorer: S steps to the next file");
    tap(s, ctx, "W");
    check::eq(current_ref(), E_ALPHA, "explorer: W steps back");
    tap(s, ctx, "Down");
    check::eq(current_ref(), E_BETA, "explorer: Down steps on, the list not being a tree");
    tap(s, ctx, "Up");
    check::eq(current_ref(), E_ALPHA, "explorer: Up steps back");
    hold(s, ctx, "S", 3);
    check::eq(current_ref(), E_GAMMA, "explorer: held S steps with each repeat, to the last file");
    hold(s, ctx, "W", 2);
    check::eq(current_ref(), E_ALPHA, "explorer: held W steps back twice");

    decoded(s, ctx);
    check::eq(audioplay::tracks.len, 3, "explorer: the pane shows the first file's three tracks");
    tap(s, ctx, "D");
    check::that(audioplay::pane_active && audioplay::pane_focus, "explorer: D takes the keys into the pane");
    check::eq(audioplay::selected, 0, "explorer: the pane's first track is selected");
    tap(s, ctx, "S");
    check::eq(audioplay::selected, 1, "explorer: S in the pane steps its track");
    tap(s, ctx, "Down");
    check::eq(audioplay::selected, 2, "explorer: Down in the pane too");
    tap(s, ctx, "W");
    check::eq(audioplay::selected, 1, "explorer: W in the pane steps back");
    check::eq(current_ref(), E_ALPHA, "explorer: the pane's keys keep the file");
    tap(s, ctx, "A");
    check::that(!audioplay::pane_active, "explorer: A gives the keys back to the list");
    tap(s, ctx, "Right");
    check::that(audioplay::pane_active, "explorer: Right takes them into the pane");
    tap(s, ctx, "Left");
    check::that(!audioplay::pane_active, "explorer: Left back out");
    tap(s, ctx, "S");
    check::eq(current_ref(), E_BETA, "explorer: out of the pane, S steps the file again");

    decoded(s, ctx);
    check::that(!audioplay::playing, "explorer: nothing plays yet");
    tap(s, ctx, "Space");
    check::that(audioplay::playing, "explorer: Space plays the pane's track");
    tap(s, ctx, "Space");
    check::that(!audioplay::playing, "explorer: Space again stops it");
    let muted = audioplay::muted;
    tap(s, ctx, "M");
    check::that(audioplay::muted != muted, "explorer: M mutes the pane");
    tap(s, ctx, "M");
    check::that(audioplay::muted == muted, "explorer: M again unmutes");

    // In the tree the arrows are the tree's; D still enters the pane.
    explorer::focus_pane = explorer::PANE_TREE;
    tap(s, ctx, "Right");
    check::that(!audioplay::pane_active, "explorer tree: Right is the tree's own");
    tap(s, ctx, "D");
    check::that(audioplay::pane_active, "explorer tree: D takes the keys into the pane");
    // The focus went with them: Down is the pane's, no longer the tree's.
    let tree_before = explorer::tree_selected;
    let track_before = audioplay::selected;
    tap(s, ctx, "Down");
    check::eq(audioplay::selected, track_before + 1, "explorer tree: in the pane, Down steps the track");
    check::eq(explorer::tree_selected, tree_before, "explorer tree: and leaves the tree alone");
    tap(s, ctx, "A");
    check::that(!audioplay::pane_active && explorer::focus_pane == explorer::PANE_LIST, "explorer: A back out to the list");

    // Another folder closes the preview pane (Navigate, since 0.9.2).
    guard show_category(s, ctx, "Configs (XML/PSO)") else { return; }
    check::that(!audioplay::is_open(), "explorer: another folder closes the preview pane");

    // The mouse: a press on a list row takes the keys back (List's
    // PointerPressed), one in the pane gives them to it. The pane opened
    // again on the AWC it showed, over the Configs rows.
    audioplay::open_entry(game::ix.entries[E_ALPHA]);
    decoded(s, ctx);
    tap(s, ctx, "D");
    check::that(audioplay::pane_active, "explorer: D, the pane's keys before the clicks");
    click_at(s, ctx, LIST_X, LIST_Y);
    check::that(current_ref() > E_VIDEO, "explorer: the click selects a row of the list");
    check::that(!audioplay::pane_active && explorer::focus_pane == explorer::PANE_LIST,
                "explorer: a click on a list row gives the list the keys");
    click_at(s, ctx, PANE_X, PANE_Y);
    check::that(audioplay::pane_active, "explorer: a click in the pane gives it the keys");

    // A video's pane: the audio pane's keys go (IsVideoMode), Space opens the viewer on it.
    tap(s, ctx, "D");
    check::that(audioplay::pane_active, "explorer: D, the pane's keys before the video");
    guard show_category(s, ctx, "Video") else { return; }
    let k = row_of(E_VIDEO);
    check::that(k >= 0, "the list shows the video");
    if k >= 0 { explorer::select_only(k); }
    frames(s, ctx, 3);
    check::eq(explorer::preview_row(), E_VIDEO, "explorer: the video gets the preview column");
    check::that(!audioplay::pane_active, "explorer: a video in the pane takes the keys out of it");
    tap(s, ctx, "Space");
    check::that(viewer::is_open(), "explorer: Space on a video's pane opens the viewer");
    viewer::close_viewer(ctx);
    frames(s, ctx, 2);
}

fn audio_keys(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_AUDIO;
    frames(s, ctx, 3);
    check::eq(audiolib::filtered.len, 3, "audio: the page lists the three AWCs");
    guard audiolib::filtered.len == 3 else { return; }
    audiolib::selected = -1;
    audioview::focus = audioview::FOCUS_NONE;
    audioplay::pane_active = false;
    tap(s, ctx, "S");
    check::eq(audiolib::selected, audiolib::filtered[0], "audio: S with nothing selected takes the first entry");
    decoded(s, ctx);
    check::that(audioplay::is_open(), "audio: and opens it in the pane");
    tap(s, ctx, "S");
    check::eq(audiolib::selected, audiolib::filtered[1], "audio: S steps on");
    tap(s, ctx, "W");
    check::eq(audiolib::selected, audiolib::filtered[0], "audio: W steps back");
    tap(s, ctx, "Down");
    check::eq(audiolib::selected, audiolib::filtered[1], "audio: Down is the window's step too");
    hold(s, ctx, "W", 3);
    check::eq(audiolib::selected, audiolib::filtered[0], "audio: held W stops at the first entry");

    // The groups list: its arrows move the group; W/S step the entries.
    audioview::focus = audioview::FOCUS_GROUPS;
    tap(s, ctx, "Down");
    check::eq(audiolib::group, 1, "audio groups: Down selects the next group");
    tap(s, ctx, "Up");
    check::eq(audiolib::group, 0, "audio groups: Up the one before");
    frames(s, ctx, 2);
    // The empty group dropped the selection, as the ListBox's did: S takes the first entry.
    check::eq(audiolib::selected, -1, "audio groups: a group without the entry drops the selection");
    tap(s, ctx, "S");
    check::that(audiolib::selected == audiolib::filtered[0] && audioview::focus == audioview::FOCUS_LIST,
                "audio groups: S steps the entry and gives the list the keys");
    tap(s, ctx, "S");
    check::eq(audiolib::selected, audiolib::filtered[1], "audio: and S on");

    decoded(s, ctx);
    check::eq(audioplay::tracks.len, 2, "audio: the second entry's two tracks");
    tap(s, ctx, "Right");
    check::that(audioplay::pane_active, "audio: Right takes the keys into the pane");
    tap(s, ctx, "S");
    check::eq(audioplay::selected, 1, "audio: S steps the pane's track");
    check::eq(audiolib::selected, audiolib::filtered[1], "audio: and keeps the entry");
    tap(s, ctx, "A");
    check::that(!audioplay::pane_active, "audio: A back out");
    tap(s, ctx, "Space");
    check::that(audioplay::playing, "audio: Space plays");
    tap(s, ctx, "Space");
    check::that(!audioplay::playing, "audio: Space stops");

    // Closing the pane while it has the keys gives them back (IsOpen's change).
    tap(s, ctx, "D");
    check::that(audioplay::pane_active, "audio: D, the pane's keys before closing it");
    audioplay::close();
    frames(s, ctx, 2);
    check::that(!audioplay::pane_active, "audio: closing the pane takes the keys out of it");
    tap(s, ctx, "W");
    check::eq(audiolib::selected, audiolib::filtered[0], "audio: W steps the entry, reopening the pane");
    decoded(s, ctx);
    tap(s, ctx, "S");
    check::eq(audiolib::selected, audiolib::filtered[1], "audio: S steps the entry, not the reopened pane's track");

    // The mouse: a press in the pane gives it the keys; one anywhere in the
    // list, below its rows too, takes them back and selects nothing else.
    decoded(s, ctx);
    click_at(s, ctx, PANE_X, PANE_Y);
    check::that(audioplay::pane_active, "audio: a click in the pane gives it the keys");
    click_at(s, ctx, LIST_X, LIST_Y);
    check::that(!audioplay::pane_active && audioview::focus == audioview::FOCUS_LIST,
                "audio: a click below the list's rows takes them back");
    check::eq(audiolib::selected, audiolib::filtered[1], "audio: and leaves the selection");

    // Rebound: K steps on, S no longer does.
    stores::set_binding(stores::BIND_NEXT_FILE, "K");
    tap(s, ctx, "K");
    check::eq(audiolib::selected, audiolib::filtered[2], "audio rebound: K steps on");
    tap(s, ctx, "S");
    check::eq(audiolib::selected, audiolib::filtered[2], "audio rebound: S no longer steps");
    stores::reset_bindings();
    stores::save_bindings();
}

fn radio_keys(s: app::State&, ctx: ui::Context) {
    // Radio banks from the header cache: alpha a music bank, beta a mix.
    for i in 200 {
        if !audioplay::scanning { break; }
        frame(s, ctx);
        sleep_ms(5);
    }
    var key: u8[>..] = [];
    for r in 2 {
        let e = game::ix.entries[r];
        key.clear();
        audioplay::entry_key(key, e);
        audioplay::meta_put(key, audioplay::Meta { size: e.size, group: awc::AudioGroup.MusicAndStreams, flags: 0,
                                                   stream_count: (3 - r) as i32, sample_rate: 48000, max_track_seconds: 60.0,
                                                   total_duration_seconds: 120.0, features: 0 });
    }
    audioplay::meta_version++;
    s.mode = app::MODE_RADIO;
    frames(s, ctx, 3);
    // The station scan runs on a thread and replaces the station list when it
    // lands: let it land before stations are set by hand below.
    for i in 2000 {
        if radio::stations_loaded { break; }
        frame(s, ctx);
        sleep_ms(5);
    }
    check::that(radio::stations_loaded, "radio: the station scan finished");
    check::eq(radio::bank_view.len, 2, "radio: two banks");
    guard radio::bank_view.len == 2 else { return; }
    radio::selected_bank = -1;
    radioview::focus = radioview::FOCUS_NONE;
    audioplay::pane_active = false;
    tap(s, ctx, "S");
    check::eq(radio::selected_bank, radio::bank_view[0], "radio: S takes the first bank");
    tap(s, ctx, "S");
    check::eq(radio::selected_bank, radio::bank_view[1], "radio: S steps on");
    tap(s, ctx, "W");
    check::eq(radio::selected_bank, radio::bank_view[0], "radio: W steps back");
    radioview::focus = radioview::FOCUS_BANKS;
    tap(s, ctx, "Down");
    check::eq(radio::selected_bank, radio::bank_view[1], "radio banks: Down is the list's own");
    tap(s, ctx, "Up");
    check::eq(radio::selected_bank, radio::bank_view[0], "radio banks: Up too");

    // The station list's arrows move the station.
    radio::stations.push(radio::Station { key: radio::keep("Core.RadioStation.ONE"), name: radio::keep("One"), bank_count: 0,
                                          song_count: 0, track_count: 0 });
    radio::stations.push(radio::Station { key: radio::keep("Core.RadioStation.TWO"), name: radio::keep("Two"), bank_count: 0,
                                          song_count: 0, track_count: 0 });
    radio::clear_station_runs();
    radio::apply_station_filter();
    radioview::focus = radioview::FOCUS_STATIONS;
    tap(s, ctx, "Down");
    check::eq(radio::selected_station, radio::station_view[0], "radio stations: Down selects the first station");
    tap(s, ctx, "Down");
    check::eq(radio::selected_station, radio::station_view[1], "radio stations: Down the next");
    // A scan that lands after a station was picked (as one did on Windows
    // CI): the new list drops the pick instead of reading past its end.
    var no_stations: u8[>..] = [];
    qput(radio::StationsDone { gen: radio::stations_gen, packed: copy(no_stations) });
    frames(s, ctx, 1);
    check::eq(radio::selected_station, -1, "radio stations: a reloaded list drops the pick");
    radio::set_station(-1);
    frames(s, ctx, 2);

    // Songs: W/S step the song list.
    radio::songs.push(radio::Song { name: radio::keep("SONG_A"), display: radio::keep("Song A"), artist: radio::keep(""),
                                    hash_b: 1, stream_id: 0x700, duration_ms: 1000, size_bytes: 10, archive: radio::keep("keys.rpf"),
                                    bank_key: radio::keep("keys.rpf@0x0"), bank: radio::ref_of_row(E_ALPHA), stream_index: 0,
                                    bank_streams: 3 });
    radio::songs.push(radio::Song { name: radio::keep("SONG_B"), display: radio::keep("Song B"), artist: radio::keep(""),
                                    hash_b: 2, stream_id: 0x701, duration_ms: 1000, size_bytes: 10, archive: radio::keep("keys.rpf"),
                                    bank_key: radio::keep("keys.rpf@0x0"), bank: radio::ref_of_row(E_ALPHA), stream_index: 1,
                                    bank_streams: 3 });
    radio::songs_loaded = true;
    radio::selected_song = -1;
    radio::set_group(radio::GROUP_SONGS);
    radioview::focus = radioview::FOCUS_NONE;
    frames(s, ctx, 2);
    check::eq(radio::song_view.len, 2, "radio: the Songs view lists two songs");
    tap(s, ctx, "S");
    check::eq(radio::selected_song, radio::song_view[0], "radio songs: S takes the first song");
    tap(s, ctx, "S");
    check::eq(radio::selected_song, radio::song_view[1], "radio songs: S the next");
    radioview::focus = radioview::FOCUS_SONGS;
    tap(s, ctx, "Up");
    check::eq(radio::selected_song, radio::song_view[0], "radio songs: Up is the list's own");

    // As the C#: with Radio left in its Songs view, W/S in the Audio page step the songs.
    s.mode = app::MODE_AUDIO;
    frames(s, ctx, 3);
    let entry = audiolib::selected;
    tap(s, ctx, "S");
    check::eq(radio::selected_song, radio::song_view[1], "audio, Radio in Songs: S steps the radio song");
    check::eq(audiolib::selected, entry, "audio, Radio in Songs: the entry stays");
    s.mode = app::MODE_RADIO;
    frames(s, ctx, 2);
    radio::set_group(radio::GROUP_ALL);
    frames(s, ctx, 2);

    // The pane: D in, S a track, A out.
    radioview::focus = radioview::FOCUS_BANKS;
    tap(s, ctx, "S");
    decoded(s, ctx);
    check::that(audioplay::is_open() && audioplay::tracks.len > 1, "radio: the bank fills the pane");
    tap(s, ctx, "D");
    check::that(audioplay::pane_active, "radio: D takes the keys into the pane");
    let before = audioplay::selected;
    tap(s, ctx, "S");
    check::eq(audioplay::selected, before + 1, "radio: S in the pane steps its track");
    tap(s, ctx, "A");
    check::that(!audioplay::pane_active && radioview::focus == radioview::FOCUS_BANKS, "radio: A gives the bank list the keys");
    radioview::focus = radioview::FOCUS_NONE;
    click_at(s, ctx, PANE_X, PANE_Y);
    check::that(audioplay::pane_active, "radio: a click in the pane gives it the keys");
    click_at(s, ctx, LIST_X, LIST_Y);
    check::that(!audioplay::pane_active && radioview::focus == radioview::FOCUS_BANKS,
                "radio: a click below the bank list's rows takes them back");
}

// An open dialog takes every key: nothing steps under it.
fn dialog_blocks(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_AUDIO;
    frames(s, ctx, 3);
    audioplay::pane_active = false;
    audioview::focus = audioview::FOCUS_LIST;
    let entry = audiolib::selected;
    let playing = audioplay::playing;
    dialogs::open_favorite(9901, "label", "name", false);
    frames(s, ctx, 2);
    tap(s, ctx, "S");
    tap(s, ctx, "W");
    tap(s, ctx, "D");
    tap(s, ctx, "Space");
    check::eq(audiolib::selected, entry, "dialog: S and W step nothing under it");
    check::that(!audioplay::pane_active, "dialog: D does not enter the pane");
    check::that(audioplay::playing == playing, "dialog: Space plays nothing");
    dialogs::close(ctx);
    frames(s, ctx, 2);
    // The entry is the list's last: W steps.
    tap(s, ctx, "W");
    check::that(audiolib::selected != entry, "dialog closed: W steps again");
}

fn run() {
    let root = check::tmp("crabforge_main_keys_game");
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
    explorer_keys(s, ctx);
    audio_keys(s, ctx);
    radio_keys(s, ctx);
    dialog_blocks(s, ctx);
    audioplay::close();
    viewer::shutdown();
}

fn ::test_gui_main_keys() { gui_main_keys_test::run(); }
