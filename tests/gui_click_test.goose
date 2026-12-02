// Clicks over the main window's list: one inside a dialog and one inside
// the viewer select nothing behind them, and the same click with neither
// open selects the row under it; a click pressed and released in one frame
// selects too (Nuklear's own widgets included), a double-click on a folder
// row opens it, and the combo boxes with a tooltip open on a click. Runs
// the whole GUI headless on a synthetic index (no files behind it), so it
// is AOT only.

import std;
import vec;
import os;
import gfx;
import ui;
import core.index.asset_category;
import core.index.game_index;
import gui.theme;
import gui.gate;
import gui.game;
import gui.app;
import gui.dialogs.common;
import gui.explorer.tree;
import gui.explorer.state;
import gui.explorer.rows;
import gui.viewer.viewer;
import gui.preview.sidebar;
import gui.radio.model;
import gui.pages.favorites;
import gui.audio.pane;
import gui.stores.column_layout;
import gui.columns;
import tests.check;
namespace gui_click_test;

let W = 1400;
let H = 860;
// Inside the dialog and the viewer, and over a row of the list behind them.
let CX: f32 = 700.0;
let CY: f32 = 400.0;

fn draw(s: app::State&, ctx: ui::Context) {
    app::frame(s, ctx);
    gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
    gfx::end_pass();
    ui::render(ctx);
}

fn frame(s: app::State&, ctx: ui::Context) {
    gfx::frame();
    app::input(ctx);
    draw(s, ctx);
}

fn frames(s: app::State&, ctx: ui::Context, n: i64) { for i in n { frame(s, ctx); } }

// The second click of a double click at (x, y). gfx injects every click
// as a first one, so Nuklear is given what app::input gives it for a real
// one: the press and release of the double click and of the button.
fn second_click_at(s: app::State&, ctx: ui::Context, x: f32, y: f32) {
    let px = x as! i64;
    let py = y as! i64;
    for down in [true, false] {
        gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, down);
        gfx::frame();
        ui::input_begin(ctx);
        ui::input_motion(ctx, px, py);
        ui::input_button(ctx, ui::BUTTON_DOUBLE, px, py, down);
        ui::input_button(ctx, ui::BUTTON_LEFT, px, py, down);
        ui::input_end(ctx);
        draw(s, ctx);
    }
    frames(s, ctx, 2);
}

// A key pressed in one frame and let go in the next.
fn tap(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key(key, true);
    frame(s, ctx);
    gfx::inject_key(key, false);
    frames(s, ctx, 2);
}

// A left click whose press and release come in one frame, as they do in a
// slow frame (indexing, a big model loading).
fn quick_click_at(s: app::State&, ctx: ui::Context, x: f32, y: f32) {
    gfx::inject_mouse(x, y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, true);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
}

// A left click at (x, y): the mouse moves there, goes down, comes up.
fn click_at(s: app::State&, ctx: ui::Context, x: f32, y: f32) {
    gfx::inject_mouse(x, y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
}

fn click(s: app::State&, ctx: ui::Context) { click_at(s, ctx, CX, CY); }

// A right click at (x, y).
fn right_click_at(s: app::State&, ctx: ui::Context, x: f32, y: f32) {
    gfx::inject_mouse(x, y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_RIGHT, true);
    frame(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_RIGHT, false);
    frames(s, ctx, 2);
}

// Ctrl and a key, pressed and let go.
fn ctrl_key(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key("Left Ctrl", true);
    gfx::inject_key(key, true);
    frame(s, ctx);
    gfx::inject_key(key, false);
    gfx::inject_key("Left Ctrl", false);
    frames(s, ctx, 2);
}

// The middle of the viewer window's close button, which ends its title bar
// (Nuklear puts it header padding in from the right, as high as the bar
// less that padding), on the window centred on the screen.
fn close_button(ctx: ui::Context) -> float2 {
    let frame = dialogs::window_frame(ctx);
    let r = viewer::window_rect(frame, W, H);
    let hs = ui::style(ctx).window.header;
    let b = ui::style(ctx).window.border;
    let head = frame.y - 2.0 * b;
    let bw = head - 2.0 * hs.padding.y;
    return float2 { r.x + r.w - b - hs.padding.x - bw * 0.5, r.y + b + head * 0.5 };
}

// The middle of the Favorites mode button of the mode strip, a Nuklear
// widget of the main window: the tabs from 4 px in, 2 apart.
fn fav_x() -> f32 {
    var x: f32 = 4.0;
    for i in app::MODE_FAVORITES { x += theme::button_w(theme::MODE, app::mode_icon(i), app::MODE_LABELS[i]) + 2.0; }
    return x + 0.5 * theme::button_w(theme::MODE, app::mode_icon(app::MODE_FAVORITES), app::MODE_LABELS[app::MODE_FAVORITES]);
}
let FAV_Y: f32 = 49.0;

// The middle of the list's first row and of the tree's; the rows below
// follow a row pitch apart.
let LIST_X: f32 = 600.0;
let LIST_Y0: f32 = 138.0;
let TREE_X: f32 = 120.0;
let TREE_Y0: f32 = 140.0;

fn list_y(ctx: ui::Context, k: i64) -> f32 { LIST_Y0 + k * explorer::row_pitch(ctx) }
fn tree_y(ctx: ui::Context, k: i64) -> f32 { TREE_Y0 + k * explorer::row_pitch(ctx) }

// The combo boxes that have a tooltip: Audio's sort, Radio's bank sort and
// its playlist filter.
let AUDIO_SORT_X: f32 = 825.0;
let AUDIO_SORT_Y: f32 = 78.0;
let RADIO_SORT_X: f32 = 1000.0;
let RADIO_SORT_Y: f32 = 78.0;
let PLAYLIST_KIND_X: f32 = 1290.0;
let PLAYLIST_KIND_Y: f32 = 87.0;
// Where Audio's context menu is opened: over its list, low enough for the
// submenu to open beside it.
let MENU_X: f32 = 700.0;
let MENU_Y: f32 = 300.0;

// Nuklear's own widgets: the theme button at the end of the mode strip, the
// Settings menu and its Keybindings item.
let THEME_X: f32 = 1381.0;
let THEME_Y: f32 = 49.0;
let SETTINGS_X: f32 = 212.0;
let SETTINGS_Y: f32 = 16.0;
let KEYBINDINGS_X: f32 = 240.0;
let KEYBINDINGS_Y: f32 = 48.0;

// The divider at the Type header's right edge: the list starts after the
// 260 px tree and its 6 px splitter; #, Name and Type are 48, 340 and 140.
let TYPE_EDGE_X: f32 = 791.0;
let TYPE_HEADER_X: f32 = 700.0;
let HEADER_Y: f32 = 107.0;

// Before Props in the Categories list, one entry each.
let SMALL_CATEGORIES = [index::Category.Animals, index::Category.Audio, index::Category.Characters, index::Category.Clothing];

fn add_entry(name: const u8[:], category: index::Category) {
    var e = default<index::Entry>();
    e.archive = 0;
    e.offset = (0x400 + game::ix.entries.len * 0x1000) as u64;
    e.size = 1024;
    e.category = category;
    e.tag.append("dr");
    let n_at, n_len = index::add_text(game::ix, name);
    e.name_at = n_at;
    e.name_len = n_len;
    game::ix.entries.push(e);
}

// Forty props in one archive, enough rows to fill the list under the
// dialog, and four small categories.
fn synthetic_index(root: const u8[:]) {
    index::clear_index(game::ix);
    let at, len = index::add_text(game::ix, "x64/props.rpf");
    let count = 40 + SMALL_CATEGORIES.len;
    game::ix.archives.push(index::Archive { path_at: at, path_len: len, length: 0, stamp: 0, first_entry: 0, entry_count: count });
    for i in 40 { add_entry(str("prop_box_", i), index::Category.Props); }
    for c, i in SMALL_CATEGORIES { add_entry(str("small_", i), c); }
    game::root.clear();
    game::root.append(root);
    game::generation++;
}

fn category_node(name: const u8[:]) -> i64 {
    for n, i in explorer::nodes { if n.kind == explorer::NK_CATEGORY && explorer::node_name(n) == name { return i; } }
    return -1;
}

fn props_node() -> i64 { category_node("Props") }

// A click pressed and released within one frame still selects, in the list
// and in the tree.
fn quick_clicks(s: app::State&, ctx: ui::Context) {
    explorer::navigate(props_node(), true);
    frames(s, ctx, 2);
    quick_click_at(s, ctx, LIST_X, list_y(ctx, 3));
    check::eq(explorer::cur_row, 3, "a click pressed and released in one frame selects its list row");
    let audio = category_node("Audio");
    var at = -1;
    for n, k in explorer::flat { if n == audio { at = k; } }
    check::that(at >= 0, "the tree shows the Audio category");
    quick_click_at(s, ctx, TREE_X, tree_y(ctx, at));
    check::eq(explorer::tree_selected, audio, "and its tree item");
    check::eq(explorer::current, audio, "which opens that folder");
}

// Nuklear's buttons and menu items act on a press they see still down, so
// app::input holds the release of a click inside one frame over to the next.
fn quick_nuklear_clicks(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_EXPLORER;
    frames(s, ctx, 2);
    let dark = s.dark;
    quick_click_at(s, ctx, THEME_X, THEME_Y);
    check::eq(s.dark, !dark, "a Nuklear button takes a click pressed and released in one frame");
    quick_click_at(s, ctx, THEME_X, THEME_Y);
    check::eq(s.dark, dark, "and the next one");
    quick_click_at(s, ctx, SETTINGS_X, SETTINGS_Y);
    quick_click_at(s, ctx, KEYBINDINGS_X, KEYBINDINGS_Y);
    check::eq(dialogs::active, dialogs::KEYBINDINGS, "so do a menu and its item: Settings > Keybindings opens its dialog");
    dialogs::close(ctx);
    frames(s, ctx, 2);
}

fn type_width() -> f64 { stores::column_tables[stores::COLS_EXPLORER].cols[2].width }

// A held drag is untouched by the held-over releases: the Type column's
// divider, dragged 40 right over four frames, widens the column by 40.
fn held_drag(s: app::State&, ctx: ui::Context) {
    explorer::reset_columns();
    let before = type_width();
    let sort = explorer::sort_column;
    let desc = explorer::sort_desc;
    gfx::inject_mouse(TYPE_EDGE_X, HEADER_Y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(TYPE_EDGE_X, HEADER_Y, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    for k in 1..5 {
        gfx::inject_mouse(TYPE_EDGE_X + 10.0 * k, HEADER_Y, 0, false);
        frame(s, ctx);
    }
    gfx::inject_mouse(TYPE_EDGE_X + 40.0, HEADER_Y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
    check::eq(type_width(), before + 40.0, "a held drag on a column divider still resizes the column");
    check::that(explorer::sort_column == sort && explorer::sort_desc == desc,
                "and its release, over the widened Type header, sorts nothing");
    explorer::reset_columns();
}

// A double-click on the Type divider sizes the column to its longest
// type text, and a right-click on the header picks the column its menu's
// Size "Type" to Fit acts on.
fn column_fit(s: app::State&, ctx: ui::Context) {
    explorer::reset_columns();
    frames(s, ctx, 2);
    check::that(explorer::rows.len > 0, "the list has rows to fit");
    var longest: u8[>..] = [];
    var best = -1;
    for k in explorer::rows.len {
        var t: u8[>..] = [];
        explorer::row_text(2, explorer::rows[k], t);
        if t.len > best { best = t.len; longest.clear(); longest.append(t); }
    }
    let col = stores::column_tables[stores::COLS_EXPLORER].cols[2];
    let want = stores::fit_width(col, cols::measure(col, "Type", true), cols::measure(col, longest, false), true);
    let sort = explorer::sort_column;
    let desc = explorer::sort_desc;
    click_at(s, ctx, TYPE_EDGE_X, HEADER_Y);
    second_click_at(s, ctx, TYPE_EDGE_X, HEADER_Y);
    check::eq(type_width(), want, "a double-click on a divider sizes its column to fit");
    check::that(explorer::sort_column == sort && explorer::sort_desc == desc,
                "and its release, over the Size header the fit moved under it, sorts nothing");
    right_click_at(s, ctx, TYPE_HEADER_X, HEADER_Y);
    check::eq(cols::menu_col[stores::COLS_EXPLORER], 2, "a right-click on the Type header aims the menu's fit at Type");
    // The menu opens at the pointer: its edge (5), Size "Type" to Fit and Size
    // All Columns to Fit (25 each), the separator (9), then the toggles #,
    // Type, Size: Size's row is 114 to 139 px down.
    click_at(s, ctx, TYPE_HEADER_X + 40.0, HEADER_Y + 126.0);
    check::that(!stores::column_tables[stores::COLS_EXPLORER].cols[3].shown, "the header menu's Size item hides the Size column");
    explorer::reset_columns();

    // Columns wider than the list scroll sideways, the header with the rows,
    // never past the last column's edge.
    let ex = stores::COLS_EXPLORER;
    stores::column_tables[ex].cols[1].width = 1400.0;
    cols::scroll_x[ex] = 100000.0;
    frames(s, ctx, 2);
    let most = stores::table_width(stores::column_tables[ex]) - cols::view_w[ex];
    check::that(most > 0.0 && cols::scroll_x[ex] == most, "the sideways scroll stops at the last column's edge");
    cols::scroll_x[ex] = 0.0;
    explorer::reset_columns();
    frames(s, ctx, 2);
    check::eq(cols::scroll_x[ex], 0.0, "and columns that fit do not scroll");
}

// The tree's arrows as the C#'s TreeView took them: Left closes an open
// folder, Right opens a closed one and, again, goes into its first child,
// Left on a child goes to its parent, and a held arrow moves once per
// key-down, its repeats too; a click on a list row then takes the keys
// back from the audio pane.
fn held_tree_arrow(s: app::State&, ctx: ui::Context) {
    explorer::navigate(explorer::CATEGORIES, true);
    frames(s, ctx, 2);
    click_at(s, ctx, TREE_X, tree_y(ctx, 0));
    check::eq(explorer::tree_selected, explorer::CATEGORIES, "a click selects the tree's first item");
    tap(s, ctx, "Left");
    check::that(!explorer::nodes[explorer::CATEGORIES].expanded, "Left on an open folder closes it");
    tap(s, ctx, "Right");
    check::that(explorer::nodes[explorer::CATEGORIES].expanded && explorer::tree_selected == explorer::CATEGORIES,
                "Right on a closed folder opens it and stays on it");
    check::that(explorer::flat.len > 3, "the open tree shows four items or more");
    guard explorer::flat.len > 3 else { return; }
    tap(s, ctx, "Right");
    check::eq(explorer::tree_selected, explorer::flat[1], "Right again, on the open folder, goes into its first child");
    check::eq(explorer::nodes[explorer::flat[1]].parent, explorer::CATEGORIES, "which is the folder's child");
    check::eq(explorer::current, explorer::flat[1], "and opens it");
    tap(s, ctx, "Left");
    check::eq(explorer::tree_selected, explorer::CATEGORIES, "Left on a child goes to its parent");
    // Had Left closed the folder instead, the tree would be too short for what follows.
    guard explorer::flat.len > 3 else { check::that(false, "the folder stays open"); return; }
    for i in 3 {
        gfx::inject_key("Down", true);
        frame(s, ctx);
    }
    gfx::inject_key("Down", false);
    frames(s, ctx, 2);
    check::eq(explorer::tree_selected, explorer::flat[3], "a held Down moves three items: its press and two repeats");
    check::eq(explorer::current, explorer::flat[3], "and opens that folder");

    audioplay::pane_active = true;
    click_at(s, ctx, LIST_X, list_y(ctx, 0));
    check::that(!audioplay::pane_active, "a click on a list row takes the keys back from the audio pane");
}

// A combo box opens on a click while the mouse is on it and its tooltip
// shows: Nuklear opens none while a tooltip of its window is up, so the
// tooltip is drawn after the box. Open, its drop-down covers the place
// under the box at the gate.
fn combo_opens(s: app::State&, ctx: ui::Context, x: f32, y: f32, what: const u8[:]) {
    gfx::inject_mouse(x, y, 0, false);
    frames(s, ctx, 2);
    let below = float2 { x, y + 40.0 };
    check::that(!gate::blocked(below), str(what, " is closed to begin with"));
    click_at(s, ctx, x, y);
    check::that(gate::blocked(below), str(what, " opens on a click while its tooltip shows"));
    click_at(s, ctx, 700.0, 600.0);
    check::that(!gate::blocked(below), str(what, " closes on a click outside it"));
}

// Audio's context menu opens its Set Color submenu (a flyout drawn after
// the main window, gui/menu.goose) while the pointer is on its item, and
// the flyout shows its items: its place is drawn and covered at the gate.
fn audio_submenu(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_AUDIO;
    frames(s, ctx, 3);
    right_click_at(s, ctx, MENU_X, MENU_Y);
    // Open, Reveal, the two exports, a separator, Rename, then Set Color; 5 px in from the top.
    let item_y = MENU_Y + theme::MENU_EDGE + 5.0 * theme::CONTEXT_ITEM_H + theme::MENU_SEPARATOR_H + theme::CONTEXT_ITEM_H * 0.5;
    gfx::inject_mouse(MENU_X + 40.0, item_y, 0, false);
    frames(s, ctx, 3);
    check::eq(theme::sub_id, 20, "Audio's right-click menu opens its Set Color submenu under the pointer");
    let b = theme::sub_bounds;
    check::that(b.w > 0.0 && b.h > 0.0 && gate::blocked(float2 { b.x + b.w * 0.5, b.y + 10.0 }),
                "and the submenu shows its items over the page");
    click_at(s, ctx, MENU_X, 840.0);
    check::eq(theme::sub_id, 0, "a click outside closes the menu and its submenu");
    s.mode = app::MODE_EXPLORER;
    frames(s, ctx, 2);
}

// Escape closes an open Fluent combo box (theme::combo_box: Favorites'
// type filter), and the page under it keeps its mode.
fn combo_escape(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_FAVORITES;
    frames(s, ctx, 3);
    let b = favview::filter_box;
    let below = float2 { b.x + b.w * 0.5, b.y + b.h + 30.0 };
    click_at(s, ctx, b.x + b.w * 0.5, b.y + b.h * 0.5);
    check::that(gate::blocked(below), "Favorites' type filter opens on a click");
    tap(s, ctx, "Escape");
    check::that(!gate::blocked(below), "Escape closes the open combo box");
    check::eq(s.mode, app::MODE_FAVORITES, "and the page under it stays");
    s.mode = app::MODE_EXPLORER;
    frames(s, ctx, 2);
}

fn combos_open(s: app::State&, ctx: ui::Context) {
    s.mode = app::MODE_AUDIO;
    frames(s, ctx, 3);
    combo_opens(s, ctx, AUDIO_SORT_X, AUDIO_SORT_Y, "Audio's sort box");
    s.mode = app::MODE_RADIO;
    frames(s, ctx, 3);
    combo_opens(s, ctx, RADIO_SORT_X, RADIO_SORT_Y, "Radio's bank sort box");
    // The playlist shows for a station with one; the box is the same without.
    radio::playlist_mode = true;
    frames(s, ctx, 2);
    combo_opens(s, ctx, PLAYLIST_KIND_X, PLAYLIST_KIND_Y, "Radio's playlist filter");
    radio::playlist_mode = false;
    s.mode = app::MODE_EXPLORER;
    frames(s, ctx, 2);
}

// A double-click on a folder row opens it once the list is drawn: the
// folder holds fewer rows than the list does past that row, which the loop
// drawing the list went on to read after the open had replaced them.
fn double_click_folder(s: app::State&, ctx: ui::Context) {
    explorer::navigate(explorer::CATEGORIES, true);
    frames(s, ctx, 2);
    check::eq(explorer::rows.len, 1 + SMALL_CATEGORIES.len, "the Categories list has a folder per category");
    let target = category_node("Characters");
    var k = -1;
    for r, i in explorer::rows { if r.kind == explorer::RK_FOLDER && r.ref == target { k = i; } }
    check::that(k >= 0 && k + 1 < explorer::rows.len, "Characters is a folder row with rows after it");
    guard k >= 0 else { return; }
    click_at(s, ctx, LIST_X, list_y(ctx, k));
    check::eq(explorer::cur_row, k, "a click on its row selects it");
    second_click_at(s, ctx, LIST_X, list_y(ctx, k));
    check::eq(explorer::current, target, "a double-click on the row opens the folder");
    check::eq(explorer::rows.len, 1, "whose one entry the list then shows");
}

fn run() {
    let root = check::tmp("crabforge_click_game");
    make_dir(root);
    guard gfx::open_headless(W, H) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    theme::fonts = theme::load_fonts(1.0);
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    var s = app::State { started: true, .. };
    synthetic_index(root);
    frames(s, ctx, 3);
    let props = props_node();
    check::that(props >= 0, "the synthetic index has a Props category");
    guard props >= 0 else { return; }
    explorer::navigate(props, true);
    frames(s, ctx, 2);
    check::eq(explorer::rows.len, 40, "the list shows the forty props");

    // A click inside a dialog lands on the dialog, not on the row under it.
    dialogs::open(dialogs::CHANGELOG);
    frames(s, ctx, 3);
    click(s, ctx);
    check::eq(explorer::cur_row, -1, "a click inside a dialog selects no row behind it");
    check::that(dialogs::is_open(), "and leaves the dialog open");
    click_at(s, ctx, fav_x(), FAV_Y);
    check::eq(s.mode, app::MODE_EXPLORER, "while a dialog is open the main window's own Nuklear widgets take no click");
    ctrl_key(s, ctx, "6");
    check::eq(s.mode, app::MODE_EXPLORER, "nor do its keyboard shortcuts fire");
    dialogs::close(ctx);
    frames(s, ctx, 2);
    click(s, ctx);
    check::that(explorer::cur_row >= 0, "with no dialog, the same click selects the row under it");
    click_at(s, ctx, fav_x(), FAV_Y);
    check::eq(s.mode, app::MODE_FAVORITES, "and the mode button takes its click");
    ctrl_key(s, ctx, "1");
    check::eq(s.mode, app::MODE_EXPLORER, "and the shortcuts fire");

    // A click inside the viewer lands on the viewer.
    explorer::clear_selection();
    viewer::open(explorer::rows[0].ref);
    frames(s, ctx, 3);
    click(s, ctx);
    check::eq(explorer::cur_row, -1, "a click inside the viewer selects no row behind it");
    check::that(viewer::is_open(), "and leaves the viewer open");

    // The viewer's own Nuklear widgets wait while a dialog is over it: its
    // close button (the right end of its title bar) does nothing then.
    viewer::edit_favorite();
    frames(s, ctx, 3);
    check::that(dialogs::is_open(), "the viewer opens its favorite dialog");
    let close = close_button(ctx);
    click_at(s, ctx, close.x, close.y);
    check::that(viewer::is_open(), "while its dialog is open the viewer's close button does nothing");
    dialogs::close(ctx);
    frames(s, ctx, 2);
    click_at(s, ctx, close.x, close.y);
    check::that(!viewer::is_open(), "with the dialog closed the same click closes the viewer");
    frames(s, ctx, 2);
    click(s, ctx);
    check::that(explorer::cur_row >= 0, "with the viewer closed, the same click selects the row under it");
    viewer::shutdown();
    // The sidebar's meshes go with this gfx session: the next test opens another.
    preview::close();

    quick_clicks(s, ctx);
    double_click_folder(s, ctx);
    combos_open(s, ctx);
    audio_submenu(s, ctx);
    combo_escape(s, ctx);
    quick_nuklear_clicks(s, ctx);
    held_drag(s, ctx);
    column_fit(s, ctx);
    held_tree_arrow(s, ctx);
}

fn ::test_gui_click() { gui_click_test::run(); }
