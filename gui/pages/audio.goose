// The Audio page (MainWindow.axaml's IsAudioMode panel): the audio groups
// on the left, the filtered list of .awc entries, and the shared audio
// preview on the right while it is open. The data is gui/audio/library.goose.

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.game;
import gui.dialog;
import core.index.game_index;
import gui.audio.text;
import gui.audio.rows;
import gui.audio.widgets;
import gui.audio.meta_cache;
import gui.audio.player;
import gui.audio.pane;
import gui.explorer.rows;
import gui.pages.explorer;
import gui.audio.actions;
import gui.audio.library;
import gui.stores.column_layout;
import gui.columns;
import gui.explorer.export_all;
import gui.preview.column;
namespace audioview;

let GROUPS_W: f32 = 260.0;
let COLS = stores::COLS_AUDIO;

var shown_generation = -1;
var last_frame: i64 = -10;
// Which list has the keys (the C# keyboard focus): FOCUS_* by the last click.
let FOCUS_NONE = 0;
let FOCUS_GROUPS = 1;
let FOCUS_LIST = 2;
var focus = FOCUS_NONE;
// The entry list's row to scroll into view on the next draw, or -1.
var scroll_to: i64 = -1;

fn draw(ctx: ui::Context, w: f32, h: f32) {
    // Not drawn last frame: the mode was just switched to.
    if last_frame < audioplay::frame_no - 1 || shown_generation != game::generation { activate(); }
    last_frame = audioplay::frame_no;
    audiolib::tick();
    audioplay::actions_tick(ctx);

    // MainWindow's grid: the groups (260), a splitter, the entries, and the
    // shared preview (360, resizable) after another splitter while it is open.
    let pane = audioplay::is_open();
    let page = ui::window_get_content_region(ctx);
    audioplay::flat_begin(ctx);
    let o = audioplay::space_begin(ctx, page.h);
    let pane_w = preview::audio_width;
    let pane_x = if pane { o.x + o.w - pane_w } else { o.x + o.w };
    let list_x = o.x + GROUPS_W + audioplay::SPLITTER;
    audioplay::splitter(ctx, ui::rect(o.x + GROUPS_W, o.y, audioplay::SPLITTER, o.h));
    if pane { preview::audio_splitter_at(ctx, o, ui::rect(pane_x - audioplay::SPLITTER, o.y, audioplay::SPLITTER, o.h)); }
    audioplay::put(ctx, o, ui::rect(o.x, o.y, GROUPS_W, o.h));
    if ui::group_begin(ctx, "audio-groups", ui::WINDOW_NO_SCROLLBAR) {
        groups(ctx, o.h);
        ui::group_end(ctx);
    }
    let list_w = (if pane { pane_x - audioplay::SPLITTER } else { pane_x }) - list_x;
    audioplay::put(ctx, o, ui::rect(list_x, o.y, list_w, o.h));
    if ui::group_begin(ctx, "audio-list", ui::WINDOW_NO_SCROLLBAR) {
        entries(ctx, o.h, pane);
        ui::group_end(ctx);
    }
    if pane {
        audioplay::put(ctx, o, ui::rect(pane_x, o.y, pane_w, o.h));
        if ui::group_begin(ctx, "audio-pane", ui::WINDOW_NO_SCROLLBAR) {
            audioplay::draw_pane(ctx, pane_w, o.h);
            audioplay::pane_requests();
            ui::group_end(ctx);
        }
    }
    ui::layout_space_end(ctx);
    audioplay::flat_end(ctx);
    context_menu(ctx, menu_bounds);
    cols::header_menu(ctx, COLS, header_bounds, audiolib::filtered.len, cell_text);
}

// The mode was switched to: AudioLibrary.Activate, and the preview loads
// the selected entry again (OnIsAudioModeChanged).
fn activate() {
    shown_generation = game::generation;
    audiolib::activate();
    if audiolib::selected >= 0 { open_preview(audiolib::selected); }
}

fn open_preview(i: i64) { audioplay::open_entry(audiolib::entry(audiolib::items[i])); }

fn groups(ctx: ui::Context, h: f32) {
    let o = audioplay::space_begin(ctx, h);
    let act, hh = audioplay::panel_header(ctx, o, o.x, o.y, o.w, "Audio Groups", "Re-inspect all AWC headers from disk",
                                          audioplay::SCAN_AUDIO, audiolib::scan_status);
    if act == 1 { audiolib::rescan(); }
    if act == 2 { audioplay::scan_cancel(); }
    // AudioGroupList: Padding 2,4.
    var y = o.y + hh + 4.0;
    for node in audiolib::GROUP_NODES {
        let r = ui::rect(o.x + 2.0, y, o.w - 4.0, audioplay::GROUP_ROW_H);
        if audioplay::group_row_at(ctx, o, r, audiolib::group_glyph(node), audiolib::group_name(node), audiolib::counts[node],
                                   node == audiolib::group, audiolib::group_tip(node)) {
            focus = FOCUS_GROUPS;
            audiolib::set_group(node);
        }
        y += audioplay::GROUP_ROW_H;
    }
    ui::layout_space_end(ctx);
}

// The group list's own Up/Down (a ListBox's): the group above or below.
fn group_arrow(delta: i64) { audiolib::set_group(clamp(audiolib::group + delta, 0, audiolib::GROUP_NODES - 1)); }

// The entry list has the keys: the last click went to it, not the pane.
fn list_has_keys() -> bool { focus == FOCUS_LIST && !audioplay::pane_has_focus() }

// StepAudioFile: the entry above or below the current one (the first or
// last when none is), alone in the selection, scrolled into view.
fn step_file(delta: i64) {
    let n = audiolib::filtered.len;
    guard n > 0 else { return; }
    var cur = -1;
    for f, k in audiolib::filtered { if f == audiolib::selected { cur = k; } }
    let next = if cur < 0 { if delta > 0 { 0 } else { n - 1 } } else { clamp(cur + delta, 0, n - 1) };
    let target = audiolib::filtered[next];
    for f in audiolib::filtered { audiolib::items[f].mark = false; }
    audiolib::items[target].mark = true;
    audiolib::anchor = target;
    set_current(target);
    scroll_to = next;
}

// The entries' column: the 2 px focus bar, the tool strip, the column
// header and the list under them.
fn entries(ctx: ui::Context, h: f32, pane: bool) {
    let o = audioplay::space_begin(ctx, h);
    // AudioListFocusBar: the list has the keys while the preview is open.
    if pane && !audioplay::pane_active { audioplay::focus_bar(ctx, o); }
    // The 26 px compact button makes the row two pixels taller than the 24 px controls.
    toolbar(ctx, o, ui::rect(o.x, o.y + 2.0, o.w, audioplay::STRIP_H + 2.0));
    let hy = o.y + 2.0 + audioplay::STRIP_H + 2.0;
    header_bounds = ui::rect(o.x, hy, o.w, audioplay::HEADER_H);
    cols::header(ctx, COLS, header_bounds, -1, false, audiolib::filtered.len, cell_text);
    let bounds = ui::rect(o.x, hy + audioplay::HEADER_H, o.w, max(0.0, o.y + h - hy - audioplay::HEADER_H));
    menu_bounds = bounds;
    // AudioLibraryList's PointerPressed: a press anywhere in it takes the keys from the pane.
    if audioplay::pressed_in(ctx, bounds) {
        focus = FOCUS_LIST;
        audioplay::pane_active = false;
    }
    if scroll_to >= 0 {
        audioplay::scroll_into_view(ctx, "audio-entries", bounds.h, scroll_to);
        scroll_to = -1;
    }
    audioplay::put(ctx, o, bounds);
    let view, open = audioplay::list_begin(ctx, "audio-entries", bounds, audiolib::filtered.len);
    if open {
        for k in view.begin..view.end { entry_row(ctx, k); }
        ui::list_view_end(ctx);
    }
    cols::hscroll(ctx, COLS, bounds);
    ui::layout_space_end(ctx);
    keys(ctx);
}

// Where the entry list and its header were drawn, for their context menus after the page.
var menu_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);
var header_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);

// AudioRowItem's text in column `c` (Name, Group, Tracks, Length, Format,
// Size, Archive), for Size to Fit and the row.
fn item_text(c: i64, i: i64, out: u8[>..]&) {
    let it = audiolib::items[i];
    match c {
        0 => { out.append(audiolib::display(it)); },
        1 => { out.append(audiolib::group_label(it.meta)); },
        2 => { out.append(audiolib::tracks_text(it.meta)); },
        3 => { out.append(audioplay::duration_text(it.meta.max_track_seconds)); },
        4 => { out.append(audiolib::format_text(it.meta)); },
        5 => { out.append(audioplay::size_text(audiolib::entry(it).size)); },
        _ => { out.append(index::archive_path(game::ix, audiolib::entry(it))); },
    }
}

fn cell_text(c: i64, k: i64, out: u8[>..]&) { item_text(c, audiolib::filtered[k], out); }

// The tool strip (Grid *,155,Auto,Auto,Auto,Auto in Padding 8,6): the
// search box stretched to the 26 px row, the 24 px sort combo at its top
// with Margin 8,0, the two check boxes centred and the Export All button,
// each with Margin 0,0,10,0, and the 11 px count.
fn toolbar(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    audioplay::strip(ctx, r);
    let y = r.y + 6.0;
    let sf = audioplay::small(ctx);
    let info_w = ceil(ui::text_width(sf, audiolib::list_info));
    let info_x = r.x + r.w - 8.0 - info_w;
    audioplay::text_at(ctx, sf, info_x, audioplay::centred_top(y, 26.0, sf), audiolib::list_info, theme::pal.subtle);
    let export_w = audioplay::compact_width(ctx, "Export All (Archive)");
    let export_x = info_x - 10.0 - export_w;
    if audioplay::compact_button(ctx, o, ui::rect(export_x, y, export_w, 26.0), theme::pal.chrome, "Export All (Archive)", true,
                                 "Decode every audio bank in the selected entry's archive to WAV") {
        exportall::export_all_audio(true);
    }
    let untagged_x = export_x - 10.0 - audioplay::checkbox_width(ctx, "Untagged only");
    let streams_x = untagged_x - 10.0 - audioplay::checkbox_width(ctx, "Streams only");
    if audioplay::checkbox_at(ctx, o, untagged_x, y + 1.0, theme::pal.chrome, "Untagged only", audiolib::only_untagged,
                              "Hide entries that already have a label, color, or favorite") {
        audiolib::apply_filter();
    }
    if audioplay::checkbox_at(ctx, o, streams_x, y + 1.0, theme::pal.chrome, "Streams only", audiolib::only_streams, "Show multichannel streaming AWCs only") {
        audiolib::apply_filter();
    }
    let combo_x = streams_x - 155.0;
    var sort = audiolib::sort_by;
    if audioplay::combo_at(ctx, o, ui::rect(combo_x + 8.0, y, 139.0, 24.0), theme::pal.chrome, audiolib::SORT_OPTIONS, sort, "Sort audio entries") {
        audiolib::set_sort(sort);
    }
    if audioplay::search_box_at(ctx, o, ui::rect(r.x + 8.0, y, max(40.0, combo_x - r.x - 8.0), 26.0), theme::pal.chrome, audiolib::search,
                                "Filter by name, custom label, archive, or offset (0x...)...") {
        audiolib::search_edited();
    }
    // AudioSearchBox's Down: into the list, its first entry selected when none is.
    if audioplay::search_typing && gfx::key_pressed("Down") && audiolib::filtered.len > 0 && !gate::keys_blocked() {
        if audiolib::selected < 0 { step_file(1); }
        ui::edit_unfocus(ctx);
        focus = FOCUS_LIST;
        audioplay::pane_active = false;
    }
}

// AudioRowItem's template: the columns left to right (Padding 6,0; the
// favorite star, file glyph and name in the Name column) over the tag's
// tint and 3 px bar.
fn entry_row(ctx: ui::Context, k: i64) {
    let i = audiolib::filtered[k];
    let it = audiolib::items[i];
    let state, r = audioplay::row(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    audioplay::paint_row(ctx, state, r, it.mark || i == audiolib::selected, it.tags.color, it.tags.has_color);
    let xs = cols::lefts(COLS, r);
    cols::name_cell(ctx, cols::rect(COLS, 0, xs, r), it.tags.favorite, 6.0, icons::FILE_AUDIO, audiolib::display(it), theme::pal.text);
    for c in 1..7 {
        var s: u8[>..] = [];
        item_text(c, i, s);
        cols::text_cell(ctx, COLS, c, xs, r, s, theme::pal.subtle);
    }

    let hit = audioplay::hit(ctx, state, r);
    if hit.clicked || hit.right { select(i, hit.right); }
    if hit.double { open_item(i); }
}

fn marks_of(out: bool[>..]&) { for i in audiolib::filtered { out.push(audiolib::items[i].mark); } }

// A click: the multi-selection changes, and the current item opens in the
// preview when it changed (MainViewModel's SelectedItem handler).
fn select(i: i64, right: bool) {
    var marks: bool[>..] = [];
    marks_of(marks);
    var pos = -1;
    for f, k in audiolib::filtered { if f == i { pos = k; } }
    guard pos >= 0 else { return; }
    var anchor_pos = -1;
    for f, k in audiolib::filtered { if f == audiolib::anchor { anchor_pos = k; } }
    let cur = audioplay::click_select(marks, anchor_pos, pos, right);
    for f, k in audiolib::filtered { audiolib::items[f].mark = marks[k]; }
    audiolib::anchor = if anchor_pos >= 0 { audiolib::filtered[anchor_pos] } else { -1 };
    set_current(audiolib::filtered[cur]);
}

fn set_current(i: i64) {
    if i == audiolib::selected { return; }
    audiolib::selected = i;
    open_preview(i);
}

// AudioLibraryList's KeyDown: Enter opens, F2 renames, while the list has
// the keys. Its arrows and W/S are the window's (gui/main_keys.goose).
fn keys(ctx: ui::Context) {
    guard list_has_keys() && !ui::wants_keyboard(ctx) && !gate::keys_blocked() && audiolib::filtered.len > 0 else { return; }
    if ui::input_is_key_pressed(ctx, ui::KEY_ENTER) && audiolib::selected >= 0 { open_item(audiolib::selected); }
    if gfx::key_pressed("F2") { rename_selected(); }
}

fn open_item(i: i64) { audioplay::open_row(audiolib::items[i].row); }

fn action_rows(out: explorer::Row[>..]&) {
    var sel: i64[>..] = [];
    audiolib::selected_items(sel);
    for i in sel { audioplay::push_action_row(out, audiolib::items[i].row); }
}

fn rename_selected() {
    var rows: explorer::Row[>..] = [];
    action_rows(rows);
    audioplay::open_rename(rows);
}

let MENU = ["Open", "Reveal in Archive", "Export Selected WAV...", "Export All Audio from This Archive...", "Rename...", "Set Color", "Apply Preset",
            "Add / Rename Favorite...", "Remove from Favorites", "Copy Name"];
// The context menu's submenus (gui/menu.goose's ids for Audio).
let SUB_COLOR = 20;
let SUB_PRESET = 21;

// AudioLibraryList's ContextMenu (Fluent's, Open semibold).
fn context_menu(ctx: ui::Context, bounds: ui::Rect) {
    let size = float2 { theme::menu_w(theme::widest(MENU, true), 0.0, false, true),
                        theme::menu_h(MENU.len * theme::CONTEXT_ITEM_H + 2.0 * theme::MENU_SEPARATOR_H) };
    if !theme::context_menu(ctx, size, bounds, true) { return; }
    let cur = audiolib::selected;
    if theme::menu_item_in(ctx, "Open", "", false, theme::fonts.menu_bold) && cur >= 0 { open_item(cur); }
    if theme::menu_item(ctx, "Reveal in Archive", "", false) && cur >= 0 { audioplay::reveal_row(audiolib::items[cur].row); }
    if theme::menu_item(ctx, "Export Selected WAV...", "", false) { audioplay::ask_export_wav(); }
    if theme::menu_item(ctx, "Export All Audio from This Archive...", "", false) { exportall::export_all_audio(true); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Rename...", "", false) { rename_selected(); }
    theme::submenu_item(ctx, SUB_COLOR, "Set Color", false);
    theme::submenu_item(ctx, SUB_PRESET, "Apply Preset", false);
    var rows: explorer::Row[>..] = [];
    action_rows(rows);
    if theme::menu_item(ctx, "Add / Rename Favorite...", "", false) && rows.len > 0 { audioplay::open_favorite(rows[0]); }
    if theme::menu_item(ctx, "Remove from Favorites", "", false) && rows.len > 0 { audioplay::unfavorite(rows[0]); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Copy Name", "", false) {
        var sel: i64[>..] = [];
        audiolib::selected_items(sel);
        var names: u8[>..] = [];
        for i, k in sel {
            if k > 0 { names.push('\n'); }
            names.append(audiolib::display(audiolib::items[i]));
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
        action_rows(rows);
        explorer::color_menu(ctx, rows);
        theme::flyout_end(ctx);
    }
    size = explorer::preset_menu_size(true);
    if theme::flyout_begin(ctx, SUB_PRESET, size.x, size.y) {
        var rows: explorer::Row[>..] = [];
        action_rows(rows);
        explorer::preset_menu(ctx, rows);
        theme::flyout_end(ctx);
    }
}
