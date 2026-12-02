// The Radio page (MainWindow.axaml's IsRadioMode panel): bank groups and
// stations on the left; banks, songs or a station's playlist on the right;
// the shared audio preview beside them while it is open. The data is
// gui/radio/model.goose.

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.game;
import core.index.game_index;
import gui.explorer.rows;
import gui.pages.explorer;
import gui.audio.text;
import gui.audio.rows;
import gui.audio.widgets;
import gui.audio.meta_cache;
import gui.audio.player;
import gui.audio.pane;
import gui.audio.actions;
import gui.radio.types;
import gui.radio.model;
import gui.radio.sim;
import gui.radio.sim_view;
import gui.stores.column_layout;
import gui.columns;
import gui.preview.column;
namespace radioview;

let LEFT_W: f32 = 260.0;
let BANK_COLS = stores::COLS_RADIO_BANKS;
let SONG_COLS = stores::COLS_RADIO_SONGS;
let TRACK_COLS = stores::COLS_RADIO_TRACKS;

var shown_generation = -1;
var last_frame: i64 = -10;
// Which list has the keys (the C# keyboard focus): FOCUS_* by the last click.
let FOCUS_NONE = 0;
let FOCUS_BANKS = 1;
let FOCUS_SONGS = 2;
let FOCUS_TRACKS = 3;
let FOCUS_STATIONS = 4;
let FOCUS_GROUPS = 5;
var focus = FOCUS_NONE;
// Rows to scroll into view on the next draw, or -1.
var bank_scroll_to: i64 = -1;
var song_scroll_to: i64 = -1;
var track_scroll_to: i64 = -1;
var station_scroll_to: i64 = -1;

// `f` has the keys: the last click went to that list, not the pane.
fn has_keys(f: i64) -> bool { focus == f && !audioplay::pane_has_focus() }

// SetAudioPaneActive(false, focusControl: true): the list on show takes the keys.
fn focus_active_list() {
    focus = if radio::songs_mode { FOCUS_SONGS } else if radio::playlist_mode { FOCUS_TRACKS } else { FOCUS_BANKS };
}

// The position of `row` in `view`, or -1.
fn position(view: const i64[:], row: i64) -> i64 {
    for f, k in view { if f == row { return k; } }
    return -1;
}

// StepRadioBank / StepRadioSong: the next one (the first or last when none
// is) in the list as shown.
fn stepped(view: const i64[:], current: i64, delta: i64) -> i64 {
    let cur = position(view, current);
    return if cur < 0 { if delta > 0 { 0 } else { view.len - 1 } } else { clamp(cur + delta, 0, view.len - 1) };
}

// The bank at position `k` of the bank list selected alone, and shown.
fn take_bank(k: i64) {
    let target = radio::bank_view[k];
    for f in radio::bank_view { radio::banks[f].mark = false; }
    radio::banks[target].mark = true;
    radio::bank_anchor = target;
    radio::set_bank(target);
    bank_scroll_to = k;
}

fn step_bank(delta: i64) {
    guard radio::bank_view.len > 0 else { return; }
    take_bank(stepped(radio::bank_view, radio::selected_bank, delta));
}

// In Radio mode the song's bank loads in the preview (MainViewModel's
// SelectedSong handler); elsewhere only the selection moves.
fn step_song(delta: i64, in_radio: bool) {
    guard radio::song_view.len > 0 else { return; }
    let k = stepped(radio::song_view, radio::selected_song, delta);
    if in_radio { radio::set_song(radio::song_view[k]); } else { radio::selected_song = radio::song_view[k]; }
    song_scroll_to = k;
}

// Avalonia's ListBox Up/Down: the neighbour of the selected row, the
// first row when none is.
fn arrowed(view: const i64[:], current: i64, delta: i64) -> i64 {
    let cur = position(view, current);
    return if cur < 0 { 0 } else { clamp(cur + delta, 0, view.len - 1) };
}

// The arrows of the list that has the keys.
fn list_arrow(delta: i64) {
    if focus == FOCUS_BANKS && radio::bank_view.len > 0 {
        take_bank(arrowed(radio::bank_view, radio::selected_bank, delta));
    } else if focus == FOCUS_SONGS && radio::song_view.len > 0 {
        song_scroll_to = arrowed(radio::song_view, radio::selected_song, delta);
        radio::set_song(radio::song_view[song_scroll_to]);
    } else if focus == FOCUS_TRACKS && radio::playlist_view.len > 0 {
        track_scroll_to = arrowed(radio::playlist_view, radio::selected_track, delta);
        radio::set_track(radio::playlist_view[track_scroll_to]);
    } else if focus == FOCUS_STATIONS && radio::station_view.len > 0 {
        radio::set_station(radio::station_view[arrowed(radio::station_view, radio::selected_station, delta)]);
        station_scroll_to = position(radio::station_view, radio::selected_station);
    }
}

fn draw(ctx: ui::Context, w: f32, h: f32) {
    if last_frame < audioplay::frame_no - 1 || shown_generation != game::generation { activate(); }
    last_frame = audioplay::frame_no;
    radio::tick();
    audioplay::actions_tick(ctx);
    if audioplay::station_folder_ready {
        audioplay::station_folder_ready = false;
        radio::export_station(audioplay::station_folder);
    }

    // MainWindow's grid: the banks, groups and stations (260), a splitter,
    // the banks, songs or a station's playlist, and the shared preview (360, resizable)
    // after another splitter while it is open.
    let pane = audioplay::is_open();
    let page = ui::window_get_content_region(ctx);
    audioplay::flat_begin(ctx);
    let o = audioplay::space_begin(ctx, page.h);
    let pane_w = preview::audio_width;
    let pane_x = if pane { o.x + o.w - pane_w } else { o.x + o.w };
    let right_x = o.x + LEFT_W + audioplay::SPLITTER;
    audioplay::splitter(ctx, ui::rect(o.x + LEFT_W, o.y, audioplay::SPLITTER, o.h));
    if pane { preview::audio_splitter_at(ctx, o, ui::rect(pane_x - audioplay::SPLITTER, o.y, audioplay::SPLITTER, o.h)); }
    audioplay::put(ctx, o, ui::rect(o.x, o.y, LEFT_W, o.h));
    if ui::group_begin(ctx, "radio-left", ui::WINDOW_NO_SCROLLBAR) {
        left(ctx, o.h);
        ui::group_end(ctx);
    }
    let right_w = (if pane { pane_x - audioplay::SPLITTER } else { pane_x }) - right_x;
    audioplay::put(ctx, o, ui::rect(right_x, o.y, right_w, o.h));
    menu_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);
    if ui::group_begin(ctx, "radio-right", ui::WINDOW_NO_SCROLLBAR) {
        let ro = audioplay::space_begin(ctx, o.h);
        // RadioListFocusBar / RadioSongFocusBar: the banks or songs have the keys
        // while the preview is open (the playlist view has neither the bar nor its row).
        if radio::playlist_mode { playlist(ctx, ro); }
        else {
            if pane && !audioplay::pane_active { audioplay::focus_bar(ctx, ro); }
            if radio::songs_mode { songs(ctx, ro); } else { banks(ctx, ro); }
        }
        ui::layout_space_end(ctx);
        ui::group_end(ctx);
    }
    if pane {
        audioplay::put(ctx, o, ui::rect(pane_x, o.y, pane_w, o.h));
        if ui::group_begin(ctx, "radio-pane", ui::WINDOW_NO_SCROLLBAR) {
            audioplay::draw_pane(ctx, pane_w, o.h);
            audioplay::pane_requests();
            ui::group_end(ctx);
        }
    }
    ui::layout_space_end(ctx);
    audioplay::flat_end(ctx);
    if !radio::playlist_mode {
        if radio::songs_mode { song_menu(ctx, menu_bounds); } else { bank_menu(ctx, menu_bounds); }
    }
    if header_table == BANK_COLS { cols::header_menu(ctx, BANK_COLS, header_bounds, radio::bank_view.len, bank_cell); }
    else if header_table == SONG_COLS { cols::header_menu(ctx, SONG_COLS, header_bounds, radio::song_view.len, song_cell); }
    else { cols::header_menu(ctx, TRACK_COLS, header_bounds, radio::playlist_view.len, track_cell); }
}

// Where the bank or song list was drawn, for its context menu after the page;
// the header on show and its table, for the header's menu.
var menu_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);
var header_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);
var header_table = BANK_COLS;

// OnIsRadioModeChanged: Radio.Activate, and the selected bank loads again.
fn activate() {
    shown_generation = game::generation;
    radio::activate();
    if radio::selected_bank >= 0 { radio::open_ref(radio::ref_of_row(radio::banks[radio::selected_bank].row)); }
}

// --- left column ---------------------------------------------------------------

// The left column: the chrome header, the group list (Padding 2,4), a
// 6 px splitter, then in Margin 8,6,8,8 the Stations title and count, the
// station search, the station list and the two compact buttons.
fn left(ctx: ui::Context, h: f32) {
    let o = audioplay::space_begin(ctx, h);
    let act, hh = audioplay::panel_header(ctx, o, o.x, o.y, o.w, "Radio Banks",
                                          "Clear the song cache and re-scan radio headers, songs, and nested AWC data",
                                          audioplay::SCAN_RADIO, radio::scan_status);
    if act == 1 { radio::rescan(); }
    if act == 2 { audioplay::scan_cancel(); }
    var y = o.y + hh + 4.0;
    for node in radio::GROUP_NAMES.len {
        let r = ui::rect(o.x + 2.0, y, o.w - 4.0, audioplay::GROUP_ROW_H);
        if audioplay::group_row_at(ctx, o, r, radio::group_glyph(node), radio::GROUP_NAMES[node], radio::counts[node],
                                   node == radio::group, radio::group_tip(node)) {
            focus = FOCUS_GROUPS;
            audioplay::pane_active = false;
            radio::click_group(node);
        }
        y += audioplay::GROUP_ROW_H;
    }
    y += 4.0;
    audioplay::splitter(ctx, ui::rect(o.x, y, o.w, audioplay::SPLITTER));
    y += audioplay::SPLITTER + 6.0;

    let x = o.x + 8.0;
    let cw = o.w - 16.0;
    let bf = audioplay::bold(ctx);
    let title_h = audioplay::line_box(bf);
    audioplay::text_at(ctx, bf, x, y, "Stations", theme::pal.text);
    let sf = audioplay::small(ctx);
    let count = audioplay::n0(radio::stations.len);
    audioplay::text_at(ctx, sf, x + cw - ui::text_width(sf, count), audioplay::centred_top(y, title_h, sf), count, theme::pal.subtle);
    y += title_h + 6.0;
    if audioplay::search_box_at(ctx, o, ui::rect(x, y, cw, 24.0), theme::pal.surface, radio::station_search, "Search stations...") {
        radio::apply_station_filter();
    }
    y += 30.0;

    let buttons_y = o.y + h - 8.0 - 56.0 - radiosim::controls_height(ctx, cw);
    let b = ui::rect(x, y, cw, max(0.0, buttons_y - 6.0 - y));
    // RadioStationList's PointerPressed: a press anywhere in it takes the keys from the pane.
    if audioplay::pressed_in(ctx, b) {
        focus = FOCUS_STATIONS;
        audioplay::pane_active = false;
    }
    var clicked = -1;
    var twice = false;
    if station_scroll_to >= 0 {
        audioplay::scroll_into_view(ctx, "radio-stations", b.h, station_scroll_to);
        station_scroll_to = -1;
    }
    audioplay::put(ctx, o, b);
    let view, open = audioplay::list_begin(ctx, "radio-stations", b, radio::station_view.len);
    if open {
        for k in view.begin..view.end {
            let i = radio::station_view[k];
            let hit = station_row(ctx, i);
            if hit.clicked { clicked = i; }
            if hit.double { twice = true; }
        }
        ui::list_view_end(ctx);
    }
    // Acted on once the loop is done: renaming a bank sorts station_view again.
    if clicked >= 0 {
        radio::set_station(clicked);
        // The station list's Tapped handler: a station without its playlist on show gets it.
        if radio::selected_station >= 0 && !radio::playlist_mode { radio::show_station_playlist(); }
    }
    if twice && radio::can_rename_bank() { radio::rename_bank_to_station(); }
    if gate::hovering(ctx, b) && radio::station_view.len > 0 {
        theme::show_tip(ctx, "Click a station to show its labeled-bank songs or filter banks. Double-click to rename the selected bank.");
    }

    if audioplay::compact_button(ctx, o, ui::rect(x, buttons_y, cw, 26.0), theme::pal.surface, "Rename Selected Bank", radio::can_rename_bank(),
                                 "Rename the selected bank to the selected station name") {
        radio::rename_bank_to_station();
    }
    if audioplay::compact_button(ctx, o, ui::rect(x, buttons_y + 30.0, cw, 26.0), theme::pal.surface, "Label as Host Lines", radio::can_label_bank_as_host(),
                                 "Label the selected bank as host lines for the selected station and add it to that station's Host Lines") {
        radio::label_bank_as_host();
    }
    radiosim::draw_controls(ctx, o, x, buttons_y + 60.0, cw);
    ui::layout_space_end(ctx);
}

// RadioStationItem's template (Grid Margin 6,2): the name, and while the
// station has links a badge (CornerRadius 8, Padding 6,0, Margin 6,0,0,0)
// with its count in 10 px mono.
fn station_row(ctx: ui::Context, i: i64) -> audioplay::RowHit {
    let s = radio::stations[i];
    let state, r = audioplay::row(ctx);
    guard state != ui::WIDGET_INVALID else { return audioplay::RowHit { .. }; }
    audioplay::paint_row(ctx, state, r, i == radio::selected_station, 0, false);
    var badge: u8[>..] = [];
    var tip: u8[>..] = [];
    if s.track_count > 0 {
        badge.append(audioplay::n0(s.track_count));
        format(tip, audioplay::n0(s.track_count), " station playlist entry/entries");
    } else if s.song_count > 0 {
        badge.append(audioplay::n0(s.song_count));
        format(tip, audioplay::n0(s.song_count), " resolved song(s) in labeled bank(s)");
    } else if s.bank_count > 0 {
        badge.append(audioplay::n0(s.bank_count));
        format(tip, audioplay::n0(s.bank_count), " labeled bank(s)");
    }
    var bw: f32 = 0.0;
    if badge.len > 0 {
        let mf = audioplay::mono(ctx);
        bw = ceil(ui::text_width(mf, badge)) + 12.0;
        let bh = audioplay::line_box(mf);
        let pill = ui::rect(r.x + r.w - 6.0 - bw, audioplay::centred_top(r.y, r.h, mf), bw, bh);
        ui::fill_rect(ctx, pill, 8.0, theme::pal.border);
        audioplay::text_at(ctx, mf, pill.x + 6.0, pill.y, badge, theme::pal.subtle);
        if gate::hovering(ctx, pill) { theme::show_tip(ctx, tip); }
        else if state == ui::WIDGET_VALID && gate::hovering(ctx, r) { theme::show_tip(ctx, radio::txt(s.key)); }
    } else if state == ui::WIDGET_VALID && gate::hovering(ctx, r) {
        theme::show_tip(ctx, radio::txt(s.key));
    }
    // The playing indicator (Margin 0,0,6,0) before the name while the station's mix plays.
    var nx = r.x + 6.0;
    if i == radiosim::playing_station {
        audioplay::icon_at(ctx, nx, audioplay::ICON_W, r, icons::MUSIC, theme::pal.accent);
        let ir = ui::rect(nx, r.y, audioplay::ICON_W, r.h);
        if gate::hovering(ctx, ir) { theme::show_tip(ctx, "Currently playing"); }
        nx += audioplay::ICON_W + 6.0;
    }
    let font = ui::font(ctx);
    var name: u8[>..] = [];
    audioplay::fit(name, font, radio::txt(s.name), r.x + r.w - 6.0 - nx - (if bw > 0.0 { bw + 6.0 } else { 0.0 }));
    audioplay::text_at(ctx, font, nx, audioplay::centred_top(r.y, r.h, font), name, theme::pal.text);
    return audioplay::hit(ctx, state, r);
}

// --- banks ---------------------------------------------------------------------

// Bank mode: the tool strip (Grid *,145,Auto,Auto,Auto), the column
// header and the bank list, or the hint when a station filter left none.
fn banks(ctx: ui::Context, o: ui::Rect) {
    // The 25 px accent button makes the row a pixel taller than Audio's; the
    // search box stretches to it, the combo box stays 24 at its top.
    let r = ui::rect(o.x, o.y + 2.0, o.w, audioplay::STRIP_H + 1.0);
    audioplay::strip(ctx, r);
    let y = r.y + 6.0;
    let sf = audioplay::small(ctx);
    let info_w = ceil(ui::text_width(sf, radio::list_info));
    let info_x = r.x + r.w - 8.0 - info_w;
    audioplay::text_at(ctx, sf, info_x, audioplay::centred_top(y, 25.0, sf), radio::list_info, theme::pal.subtle);
    // Classes="accent": the system accent with white text, 25 px high.
    let ew = audioplay::accent_width(ctx, "Export WAVs...");
    let export_x = info_x - 10.0 - ew;
    if audioplay::accent_button(ctx, o, ui::rect(export_x, y, ew, 25.0), theme::pal.chrome, "Export WAVs...",
                                "Decode every track of the selected bank to ordered WAV files") {
        export_station();
    }
    let untagged_x = export_x - 10.0 - audioplay::checkbox_width(ctx, "Untagged only");
    if audioplay::checkbox_at(ctx, o, untagged_x, y, theme::pal.chrome, "Untagged only", radio::only_untagged,
                              "Hide banks that already have a label, color, or favorite") {
        radio::apply_filter();
    }
    let combo_x = untagged_x - 145.0;
    var sort = radio::sort_by;
    if audioplay::combo_at(ctx, o, ui::rect(combo_x + 8.0, y, 129.0, 24.0), theme::pal.chrome, radio::SORT_OPTIONS, sort, "Sort radio banks") {
        radio::set_sort(sort);
    }
    if audioplay::search_box_at(ctx, o, ui::rect(r.x + 8.0, y, max(40.0, combo_x - r.x - 8.0), 25.0), theme::pal.chrome, radio::search, "Filter banks...") {
        radio::search_edited();
    }
    // RadioBankSearchBox's Down: into the list, its first bank selected when none is.
    if audioplay::search_typing && gfx::key_pressed("Down") && radio::bank_view.len > 0 && !gate::keys_blocked() {
        if radio::selected_bank < 0 { take_bank(0); }
        ui::edit_unfocus(ctx);
        focus = FOCUS_BANKS;
        audioplay::pane_active = false;
    }

    let hy = r.y + r.h;
    header_bounds = ui::rect(o.x, hy, o.w, audioplay::HEADER_H);
    header_table = BANK_COLS;
    cols::header(ctx, BANK_COLS, header_bounds, -1, false, radio::bank_view.len, bank_cell);
    let bounds = ui::rect(o.x, hy + audioplay::HEADER_H, o.w, max(0.0, o.y + o.h - hy - audioplay::HEADER_H));
    menu_bounds = bounds;
    // RadioBankList's PointerPressed.
    if audioplay::pressed_in(ctx, bounds) {
        focus = FOCUS_BANKS;
        audioplay::pane_active = false;
    }
    if radio::station_filter_empty {
        empty_station_hint(ctx, o, bounds);
        return;
    }
    if bank_scroll_to >= 0 {
        audioplay::scroll_into_view(ctx, "radio-banks", bounds.h, bank_scroll_to);
        bank_scroll_to = -1;
    }
    audioplay::put(ctx, o, bounds);
    let view, open = audioplay::list_begin(ctx, "radio-banks", bounds, radio::bank_view.len);
    if open {
        for k in view.begin..view.end { bank_row(ctx, radio::bank_view[k]); }
        ui::list_view_end(ctx);
    }
    cols::hscroll(ctx, BANK_COLS, bounds);
    if has_keys(FOCUS_BANKS) { bank_keys(ctx); }
}

// StationFilterEmpty: the hint (FontSize 14, centred, wrapped at 420) and a
// compact Show All Banks, spacing 10, in the middle of the list.
fn empty_station_hint(ctx: ui::Context, o: ui::Rect, b: ui::Rect) {
    let font = ui::font(ctx);
    var lines: u8[][>..] = [];
    audioplay::wrap_lines(lines, font, radio::station_filter_hint, min(420.0, b.w - 48.0));
    let lh = audioplay::line_box(font);
    let bw = audioplay::compact_width(ctx, "Show All Banks");
    let total = lines.len * lh + 10.0 + 26.0;
    var y = b.y + audioplay::round_even((b.h - total) * 0.5);
    for line in lines {
        audioplay::text_at(ctx, font, b.x + audioplay::round_even((b.w - ui::text_width(font, line)) * 0.5), y, line, theme::pal.subtle);
        y += lh;
    }
    if audioplay::compact_button(ctx, o, ui::rect(b.x + audioplay::round_even((b.w - bw) * 0.5), y + 10.0, bw, 26.0), theme::pal.surface, "Show All Banks",
                                 true, "") {
        radio::set_station(-1);
    }
}

// RadioBankItem's text in column `c` (Name, Type, Tracks, Length, Size, Archive).
fn bank_text(c: i64, i: i64, out: u8[>..]&) {
    let b = radio::banks[i];
    match c {
        0 => { out.append(radio::txt(b.display)); },
        1 => { out.append(radio::type_text(b)); },
        2 => { out.append(radio::tracks_text(b.meta)); },
        3 => { out.append(audioplay::duration_text(b.meta.max_track_seconds)); },
        4 => { out.append(audioplay::size_text(radio::bank_entry(b).size)); },
        _ => { out.append(index::archive_path(game::ix, radio::bank_entry(b))); },
    }
}

fn bank_cell(c: i64, k: i64, out: u8[>..]&) { bank_text(c, radio::bank_view[k], out); }

// RadioBankItem's template: as AudioRowItem's.
fn bank_row(ctx: ui::Context, i: i64) {
    let b = radio::banks[i];
    let state, r = audioplay::row(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    audioplay::paint_row(ctx, state, r, b.mark || i == radio::selected_bank, b.tags.color, b.tags.has_color);
    let xs = cols::lefts(BANK_COLS, r);
    cols::name_cell(ctx, cols::rect(BANK_COLS, 0, xs, r), b.tags.favorite, 6.0, icons::FILE_AUDIO, radio::txt(b.display), theme::pal.text);
    for c in 1..6 {
        var s: u8[>..] = [];
        bank_text(c, i, s);
        cols::text_cell(ctx, BANK_COLS, c, xs, r, s, theme::pal.subtle);
    }
    let hit = audioplay::hit(ctx, state, r);
    if hit.clicked || hit.right { select_bank(i, hit.right); }
    if hit.double { audioplay::open_row(b.row); }
}

fn select_bank(i: i64, right: bool) {
    var marks: bool[>..] = [];
    for k in radio::bank_view { marks.push(radio::banks[k].mark); }
    var pos = -1;
    var anchor_pos = -1;
    for f, k in radio::bank_view {
        if f == i { pos = k; }
        if f == radio::bank_anchor { anchor_pos = k; }
    }
    guard pos >= 0 else { return; }
    let cur = audioplay::click_select(marks, anchor_pos, pos, right);
    for f, k in radio::bank_view { radio::banks[f].mark = marks[k]; }
    radio::bank_anchor = if anchor_pos >= 0 { radio::bank_view[anchor_pos] } else { -1 };
    radio::set_bank(radio::bank_view[cur]);
}

// RadioBankList's KeyDown: F2 renames. Its arrows are list_arrow's.
fn bank_keys(ctx: ui::Context) {
    guard !ui::wants_keyboard(ctx) && !gate::keys_blocked() && radio::bank_view.len > 0 else { return; }
    if gfx::key_pressed("F2") { rename_banks(); }
}

// SelectedActionRows in Radio mode: the selected banks, or in Songs mode the
// selected song's bank. A bank nested in a raw radio bank is no index row,
// so it has no row here.
fn bank_action_rows(out: explorer::Row[>..]&) {
    if radio::songs_mode {
        if radio::selected_song >= 0 { audioplay::push_action_row(out, radio::songs[radio::selected_song].bank.row); }
        return;
    }
    var sel: i64[>..] = [];
    radio::selected_banks(sel);
    for i in sel { audioplay::push_action_row(out, radio::banks[i].row); }
}

fn rename_banks() {
    var rows: explorer::Row[>..] = [];
    bank_action_rows(rows);
    audioplay::open_rename(rows);
}

fn export_station() {
    if radio::selected_bank < 0 { game::set_status("Select a radio bank first."); return; }
    audioplay::ask_station_folder();
}

let BANK_MENU = ["Open", "Reveal in Archive", "Export Station WAVs...", "Rename...", "Label as Host Lines", "Set Color", "Apply Preset",
                 "Add / Rename Favorite...", "Remove from Favorites", "Copy Name"];
// The bank menu's submenus (gui/menu.goose's ids for Radio).
let SUB_COLOR = 30;
let SUB_PRESET = 31;

// RadioBankList's ContextMenu (Fluent's, Open semibold).
fn bank_menu(ctx: ui::Context, bounds: ui::Rect) {
    let size = float2 { theme::menu_w(theme::widest(BANK_MENU, true), 0.0, false, true),
                        theme::menu_h(BANK_MENU.len * theme::CONTEXT_ITEM_H + 2.0 * theme::MENU_SEPARATOR_H) };
    if !theme::context_menu(ctx, size, bounds, true) { return; }
    let cur = radio::selected_bank;
    if theme::menu_item_in(ctx, "Open", "", false, theme::fonts.menu_bold) && cur >= 0 { audioplay::open_row(radio::banks[cur].row); }
    if theme::menu_item(ctx, "Reveal in Archive", "", false) && cur >= 0 { audioplay::reveal_row(radio::banks[cur].row); }
    if theme::menu_item(ctx, "Export Station WAVs...", "", false) { export_station(); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Rename...", "", false) { rename_banks(); }
    if theme::menu_item(ctx, "Label as Host Lines", "", false) { radio::label_bank_as_host(); }
    theme::submenu_item(ctx, SUB_COLOR, "Set Color", false);
    theme::submenu_item(ctx, SUB_PRESET, "Apply Preset", false);
    var rows: explorer::Row[>..] = [];
    bank_action_rows(rows);
    if theme::menu_item(ctx, "Add / Rename Favorite...", "", false) && rows.len > 0 { audioplay::open_favorite(rows[0]); }
    if theme::menu_item(ctx, "Remove from Favorites", "", false) && rows.len > 0 { audioplay::unfavorite(rows[0]); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Copy Name", "", false) {
        var sel: i64[>..] = [];
        radio::selected_banks(sel);
        var names: u8[>..] = [];
        for i, k in sel {
            if k > 0 { names.push('\n'); }
            names.append(radio::txt(radio::banks[i].display));
        }
        if names.len > 0 { gfx::set_clipboard(names); }
    }
    theme::context_menu_end(ctx);
}

// Set Color and Apply Preset, after the main window (app.goose).
fn submenus(ctx: ui::Context) {
    var size = explorer::color_menu_size(true);
    if theme::flyout_begin(ctx, SUB_COLOR, size.x, size.y) {
        var rows: explorer::Row[>..] = [];
        bank_action_rows(rows);
        explorer::color_menu(ctx, rows);
        theme::flyout_end(ctx);
    }
    size = explorer::preset_menu_size(true);
    if theme::flyout_begin(ctx, SUB_PRESET, size.x, size.y) {
        var rows: explorer::Row[>..] = [];
        bank_action_rows(rows);
        explorer::preset_menu(ctx, rows);
        theme::flyout_end(ctx);
    }
}

// --- songs ---------------------------------------------------------------------

// Songs mode: the tool strip (Grid *,Auto: the search and the 11 px info
// with Margin 12,0,0,0), the loading strip while songs load, the column
// header and the song list.
fn songs(ctx: ui::Context, o: ui::Rect) {
    let r = ui::rect(o.x, o.y + 2.0, o.w, audioplay::STRIP_H);
    audioplay::strip(ctx, r);
    let y = r.y + 6.0;
    let sf = audioplay::small(ctx);
    let info_w = ceil(ui::text_width(sf, radio::song_info));
    let info_x = r.x + r.w - 8.0 - info_w;
    audioplay::text_at(ctx, sf, info_x, audioplay::centred_top(y, 24.0, sf), radio::song_info, theme::pal.subtle);
    if audioplay::search_box_at(ctx, o, ui::rect(r.x + 8.0, y, max(40.0, info_x - 12.0 - r.x - 8.0), 24.0), theme::pal.chrome, radio::song_search,
                                "Filter songs by name, artist, archive, or 0xHASH...") {
        radio::apply_song_filter();
    }
    // RadioSongSearchBox's Down: into the list, its first song selected when none is.
    if audioplay::search_typing && gfx::key_pressed("Down") && radio::song_view.len > 0 && !gate::keys_blocked() {
        if radio::selected_song < 0 { radio::set_song(radio::song_view[0]); }
        song_scroll_to = position(radio::song_view, radio::selected_song);
        ui::edit_unfocus(ctx);
        focus = FOCUS_SONGS;
        audioplay::pane_active = false;
    }
    var hy = r.y + r.h;
    if radio::loading_songs {
        // Padding 8,4: the 11 px status and a 4 px bar, spacing 4, and the edge.
        let lh = audioplay::line_box(sf);
        let strip = ui::rect(o.x, hy, o.w, 4.0 + lh + 4.0 + 4.0 + 4.0 + 1.0);
        audioplay::strip(ctx, strip);
        var st: u8[>..] = [];
        audioplay::fit(st, sf, radio::song_scan_status, o.w - 16.0);
        audioplay::text_at(ctx, sf, o.x + 8.0, hy + 4.0, st, theme::pal.subtle);
        audioplay::progress_bar(ctx, ui::rect(o.x + 8.0, hy + 4.0 + lh + 4.0, o.w - 16.0, 4.0), theme::pal.chrome, (radio::song_scan_progress / 100.0) as f32);
        hy += strip.h;
    }
    header_bounds = ui::rect(o.x, hy, o.w, audioplay::HEADER_H);
    header_table = SONG_COLS;
    cols::header(ctx, SONG_COLS, header_bounds, -1, false, radio::song_view.len, song_cell);
    let bounds = ui::rect(o.x, hy + audioplay::HEADER_H, o.w, max(0.0, o.y + o.h - hy - audioplay::HEADER_H));
    menu_bounds = bounds;
    // RadioSongList's PointerPressed.
    if audioplay::pressed_in(ctx, bounds) {
        focus = FOCUS_SONGS;
        audioplay::pane_active = false;
    }
    if song_scroll_to >= 0 {
        audioplay::scroll_into_view(ctx, "radio-songs", bounds.h, song_scroll_to);
        song_scroll_to = -1;
    }
    audioplay::put(ctx, o, bounds);
    let view, open = audioplay::list_begin(ctx, "radio-songs", bounds, radio::song_view.len);
    if open {
        for k in view.begin..view.end { song_row(ctx, radio::song_view[k]); }
        ui::list_view_end(ctx);
    }
    cols::hscroll(ctx, SONG_COLS, bounds);
    if has_keys(FOCUS_SONGS) { song_keys(ctx); }
}

// RadioSongItem's text in column `c` (Song, Artist, Duration, Size, Archive).
fn song_text(c: i64, i: i64, out: u8[>..]&) {
    let s = radio::songs[i];
    match c {
        0 => { out.append(radio::txt(s.display)); },
        1 => { out.append(radio::dash_or(radio::txt(s.artist))); },
        2 => { out.append(audioplay::ms_text(s.duration_ms)); },
        3 => { out.append(radio::song_size_text(s.size_bytes)); },
        _ => { out.append(radio::txt(s.archive)); },
    }
}

fn song_cell(c: i64, k: i64, out: u8[>..]&) { song_text(c, radio::song_view[k], out); }

// RadioSongItem's template: the file glyph and name, then the columns.
fn song_row(ctx: ui::Context, i: i64) {
    let s = radio::songs[i];
    let state, r = audioplay::row(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    audioplay::paint_row(ctx, state, r, i == radio::selected_song, 0, false);
    let xs = cols::lefts(SONG_COLS, r);
    cols::name_cell(ctx, cols::rect(SONG_COLS, 0, xs, r), false, 6.0, icons::FILE_AUDIO, radio::txt(s.display), theme::pal.text);
    for c in 1..5 {
        var t: u8[>..] = [];
        song_text(c, i, t);
        cols::text_cell(ctx, SONG_COLS, c, xs, r, t, theme::pal.subtle);
    }
    if state == ui::WIDGET_VALID && gate::hovering(ctx, r) {
        var st: u8[>..] = [];
        radio::stream_text(st, s.stream_id);
        theme::show_tip(ctx, st);
    }
    let hit = audioplay::hit(ctx, state, r);
    if hit.clicked || hit.right { radio::set_song(i); }
    if hit.double { audioplay::play(); }
}

// RadioSongList's KeyDown: Enter plays. Its arrows are list_arrow's.
fn song_keys(ctx: ui::Context) {
    guard !ui::wants_keyboard(ctx) && !gate::keys_blocked() && radio::song_view.len > 0 else { return; }
    if ui::input_is_key_pressed(ctx, ui::KEY_ENTER) { audioplay::play(); }
}

let SONG_MENU = ["Play", "Export WAV...", "Copy Name"];

// RadioSongList's ContextMenu (Play semibold).
fn song_menu(ctx: ui::Context, bounds: ui::Rect) {
    let size = float2 { theme::menu_w(theme::widest(SONG_MENU, true), 0.0, false, false),
                        theme::menu_h(SONG_MENU.len * theme::CONTEXT_ITEM_H + theme::MENU_SEPARATOR_H) };
    if !theme::context_menu(ctx, size, bounds, false) { return; }
    if theme::menu_item_in(ctx, "Play", "", false, theme::fonts.menu_bold) { audioplay::play(); }
    if theme::menu_item(ctx, "Export WAV...", "", false) { audioplay::ask_export_wav(); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Copy Name", "", false) && radio::selected_song >= 0 {
        gfx::set_clipboard(radio::txt(radio::songs[radio::selected_song].display));
    }
    theme::context_menu_end(ctx);
}

// --- station playlist ------------------------------------------------------------

// A station's playlist: the strip (Grid *,150: the SemiBold station name
// over its 11 px info, spacing 2, and the kind combo), the header buttons
// (Button.header: 26 px, Padding 6,0, a right edge, the sort mark in the
// label) over columns 40,*,170,64,70,82,155 kept 14 px short, and the list.
fn playlist(ctx: ui::Context, o: ui::Rect) {
    let bf = audioplay::bold(ctx);
    let sf = audioplay::small(ctx);
    let stack_h = audioplay::line_box(bf) + 2.0 + audioplay::line_box(sf);
    let content_h = max(stack_h, 24.0);
    let r = ui::rect(o.x, o.y, o.w, 6.0 + content_h + 6.0 + 1.0);
    audioplay::strip(ctx, r);
    let combo_x = r.x + r.w - 8.0 - 150.0;
    let sy = r.y + 6.0 + audioplay::round_even((content_h - stack_h) * 0.5);
    var s: u8[>..] = [];
    audioplay::fit(s, bf, radio::selected_station_name(), combo_x - r.x - 8.0);
    audioplay::text_at(ctx, bf, r.x + 8.0, sy, s, theme::pal.text);
    var info: u8[>..] = [];
    audioplay::fit(info, sf, radio::station_playlist_info, combo_x - r.x - 8.0);
    audioplay::text_at(ctx, sf, r.x + 8.0, sy + audioplay::line_box(bf) + 2.0, info, theme::pal.subtle);
    var kind = radio::station_kind;
    let cy = r.y + 6.0 + audioplay::round_even((content_h - 24.0) * 0.5);
    if audioplay::combo_at(ctx, o, ui::rect(combo_x, cy, 150.0, 24.0), theme::pal.chrome, radio::KIND_OPTIONS, kind, "Filter station playlist entries") {
        radio::set_station_kind(kind);
    }

    let hr = ui::rect(o.x, r.y + r.h, o.w, 27.0);
    header_bounds = hr;
    header_table = TRACK_COLS;
    let k = cols::header(ctx, TRACK_COLS, hr, radio::station_sort, radio::station_desc, radio::playlist_view.len, track_cell);
    if k >= 0 { radio::sort_station_by(k); }

    let bounds = ui::rect(o.x, hr.y + 27.0, o.w, max(0.0, o.y + o.h - hr.y - 27.0));
    // RadioStationTrackList's PointerPressed.
    if audioplay::pressed_in(ctx, bounds) {
        focus = FOCUS_TRACKS;
        audioplay::pane_active = false;
    }
    if track_scroll_to >= 0 {
        audioplay::scroll_into_view(ctx, "radio-playlist", bounds.h, track_scroll_to);
        track_scroll_to = -1;
    }
    audioplay::put(ctx, o, bounds);
    let view, open = audioplay::list_begin(ctx, "radio-playlist", bounds, radio::playlist_view.len);
    if open {
        for k in view.begin..view.end { track_row(ctx, radio::playlist_view[k]); }
        ui::list_view_end(ctx);
    }
    cols::hscroll(ctx, TRACK_COLS, bounds);
    if has_keys(FOCUS_TRACKS) { track_keys(ctx); }
}

// RadioStationTrack's text in column `c` (#, Title, Artist, Kind, Duration, Size, Archive).
fn track_text(c: i64, i: i64, out: u8[>..]&) {
    let t = radio::playlist[i];
    match c {
        0 => { out.append(str(t.number)); },
        1 => { out.append(radio::txt(t.title)); },
        2 => { out.append(radio::dash_or(radio::txt(t.artist))); },
        3 => { out.append(radio::txt(t.kind)); },
        4 => { out.append(audioplay::ms_text(t.duration_ms)); },
        5 => { out.append(radio::song_size_text(t.size_bytes)); },
        _ => { out.append(radio::txt(t.archive)); },
    }
}

fn track_cell(c: i64, k: i64, out: u8[>..]&) { track_text(c, radio::playlist_view[k], out); }

// RadioStationTrack's template: the number with Padding 10,0 in 11 px
// mono, the title in the text colour, the rest subtle, Padding 6,0.
fn track_row(ctx: ui::Context, i: i64) {
    let state, r = audioplay::row(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    audioplay::paint_row(ctx, state, r, i == radio::selected_track, 0, false);
    let xs = cols::lefts(TRACK_COLS, r);
    for c in 7 {
        var s: u8[>..] = [];
        track_text(c, i, s);
        if c == 0 {
            if cols::shown(TRACK_COLS, 0) {
                cols::padded_cell(ctx, cols::rect(TRACK_COLS, 0, xs, r), 10.0, 10.0, s, theme::fonts.mono, theme::pal.subtle, false);
            }
        } else {
            cols::text_cell(ctx, TRACK_COLS, c, xs, r, s, if c == 1 { theme::pal.text } else { theme::pal.subtle });
        }
    }
    let hit = audioplay::hit(ctx, state, r);
    if hit.clicked || hit.right { radio::set_track(i); }
    if hit.double { audioplay::play(); }
}

// RadioStationTrackList's KeyDown: Enter plays. Its arrows are list_arrow's.
fn track_keys(ctx: ui::Context) {
    guard !ui::wants_keyboard(ctx) && !gate::keys_blocked() && radio::playlist_view.len > 0 else { return; }
    if ui::input_is_key_pressed(ctx, ui::KEY_ENTER) { audioplay::play(); }
}
