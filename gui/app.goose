// The main window: menu bar, mode strip (with the Explorer's toolbar in
// Explorer mode), the current mode's page, status bar, and the dialog on
// top when one is open. One full-screen Nuklear window drawn each frame.

import std;
import vec;
import os;
import gfx;
import ui;
import core.update.updater;
import gui.theme;
import gui.icons;
import gui.game;
import gui.update_ui;
import gui.app_hooks;
import gui.gate;
import gui.viewer.viewer;
import gui.stores.textmap;
import gui.stores.favorites;
import gui.stores.presets;
import gui.stores.changelog;
import gui.stores.settings_stores;
import gui.stores.column_layout;
import gui.stores.hashnames;
import gui.dialogs.common;
import gui.dialogs.all;
import gui.dialogs.favorite;
import gui.dialogs.presets;
import gui.dialogs.tagpack;
import gui.dialogs.index_prompt;
import gui.dialogs.folder;
import gui.explorer.widgets;
import gui.explorer.tree;
import gui.explorer.rows;
import gui.explorer.state;
import gui.explorer.actions;
import gui.pages.explorer;
import gui.pages.world;
import gui.pages.peds;
import gui.pages.audio;
import gui.pages.radio;
import gui.pages.favorites;
import gui.pages.models;
import gui.preview.sidebar;
import gui.preview.pane;
import gui.render.view;
import gui.main_keys;
import gui.splash;
namespace app;

let MODE_EXPLORER = 0;
let MODE_WORLD = 1;
let MODE_PEDS = 2;
let MODE_MODELS = 3;
let MODE_AUDIO = 4;
let MODE_RADIO = 5;
let MODE_FAVORITES = 6;

let MODE_LABELS = ["Explorer", "World", "Peds", "Models", "Audio", "Radio", "Favorites"];
let MODE_TIPS = ["Browse files (Ctrl+1)", "Walk the map and interiors in 3D (Ctrl+2)",
                 "Characters and animals assembled in 3D (Ctrl+3)",
                 "Browse props, vehicles, weapons and other 3D models by category (Ctrl+4)",
                 "Automatically grouped audio browser (Ctrl+5)", "Radio stations, banks, and tracks (Ctrl+6)",
                 "Saved favorites (Ctrl+7)"];

// The C#'s bars: the menu bar; the toolbar row (28 px controls between
// 3 px paddings, then a 1 px border); the status bar (a 1 px border, then
// its text between 3 px paddings).
let MENU_H: f32 = 32.0;
let TOOLBAR_H: f32 = 35.0;
let STATUS_H: f32 = 22.0;

root struct State {
    mode: i64 = 0,
    dark: bool = true,
    quit: bool = false,
    started: bool = false,
    // The splash has been on screen for a frame, and start-up is still loading under it.
    splash_shown: bool = false,
    loading: bool = false,
}

fn mode_icon(m: i64) -> const u8[:] {
    match m {
        0 => icons::FOLDER,
        1 => icons::GLOBE,
        2 => icons::USERS,
        3 => icons::MODELS,
        4 => icons::HEADPHONES,
        5 => icons::RADIO,
        _ => icons::STAR,
    }
}

var first_prompt_answered = false;

// What MainWindow and MainViewModel did on start: the stores, the theme,
// the last game folder or the first-launch prompt, the changelog after an update.
fn start(s: State&) {
    s.started = true;
    stores::load_favorites();
    stores::load_presets();
    stores::load_bindings();
    stores::load_visibility();
    stores::clean_legacy_files();
    s.dark = stores::load_dark_theme();
    if game::root.len == 0 {
        let last = stores::last_folder();
        if last.len > 0 && is_dir(last) { game::open_folder(last); }
        else { game::set_status("Use File > Open game folder to start."); dialogs::open_first_launch(); }
    }
    let v, ok = stores::parse_version(update::VERSION);
    if ok && stores::changelog_due(v) && !dialogs::is_open() {
        stores::mark_changelog_seen(v);
        dialogs::open(dialogs::CHANGELOG);
    }
}

fn set_dark(s: State&, dark: bool) {
    s.dark = dark;
    stores::save_dark_theme(dark);
}

// The first-launch and unindexed-folder prompts, and their answers.
fn prompts() {
    let choice, got = dialogs::take_index_prompt();
    if got {
        if choice == dialogs::PROMPT_SELECT_FOLDER_AND_SCAN { dialogs::pick_game_folder(true); }
        else if choice == dialogs::PROMPT_SELECT_FOLDER_ONLY { explorer::index_prompted = true; dialogs::pick_game_folder(false); }
        else if choice == dialogs::PROMPT_BUILD_INDEX_NOW { explorer::build_index(); }
    }
    if !dialogs::is_open() && !explorer::index_prompted && game::root.len > 0 && !game::busy && !explorer::has_index()
       && explorer::archive_count() > 0 {
        explorer::index_prompted = true;
        dialogs::open_unindexed(explorer::archive_count());
    }
}

// --- the rows the Edit menu, R and preset keys act on (SelectedActionRows):
// the current page's selection ---

fn edit_rows(s: State&) -> explorer::Row[>..] {
    var out: explorer::Row[>..] = [];
    if s.mode == MODE_FAVORITES {
        var r = explorer::Row { kind: -1, ref: -1 };
        if favview::current(r) { out.push(r); }
        return out;
    }
    if s.mode == MODE_AUDIO { audioview::action_rows(out); return out; }
    if s.mode == MODE_RADIO { radioview::bank_action_rows(out); return out; }
    if s.mode == MODE_MODELS { modelsview::action_rows(out); return out; }
    return explorer::selected_rows();
}

fn edit_row(s: State&, out: explorer::Row&) -> bool {
    if s.mode == MODE_FAVORITES { return favview::current(out); }
    if s.mode == MODE_AUDIO || s.mode == MODE_RADIO || s.mode == MODE_MODELS {
        let rows = edit_rows(s);
        if rows.len == 0 { return false; }
        out = rows[0];
        return true;
    }
    return explorer::current_row(out);
}

// Window keys (OnWindowKeyDown), when no dialog is open.
// A modal window is open: a dialog, or the RAD Video Tools setup.
fn modal_open() -> bool { dialogs::is_open() || viewer::rad_open }

fn shortcuts(s: State&, ctx: ui::Context) {
    if modal_open() || viewer::is_open() || gate::keys_blocked() { return; }
    let typing = ui::wants_keyboard(ctx);
    // The 3D preview sidebar's F and Escape come first, and while it flies
    // the window's keys (presets, Ctrl+1..7, stepping) leave it WASD.
    if !typing && preview::shown(preview_page(s.mode)) && render::window_first_person_keys(render::VIEW_PREVIEW) { return; }
    let tag_mode = s.mode == MODE_EXPLORER || s.mode == MODE_MODELS || s.mode == MODE_AUDIO || s.mode == MODE_RADIO ||
                   s.mode == MODE_FAVORITES;
    if !typing && tag_mode {
        for p in stores::presets {
            let kb = stores::parse_keybind(p.keybind);
            if kb.ok && gfx::key_pressed(kb.sdl) && kb.ctrl == explorer::ctrl_down() && kb.alt == explorer::alt_down()
               && kb.shift == explorer::shift_down() {
                explorer::apply_preset(edit_rows(s), p);
                return;
            }
        }
    }
    if explorer::ctrl_down() {
        let keys = ["1", "2", "3", "4", "5", "6", "7"];
        for k, i in keys { if gfx::key_pressed(k) { s.mode = i; return; } }
        if gfx::key_pressed("O") { dialogs::pick_game_folder(false); return; }
        if s.mode == MODE_MODELS && gfx::key_pressed("F") { modelsview::focus_search_box(); return; }
    }
    if s.mode == MODE_EXPLORER { explorer::keys(ctx, typing); }
    else if s.mode == MODE_FAVORITES { favview::keys(ctx, typing); }
    else if (s.mode == MODE_AUDIO || s.mode == MODE_RADIO) && !typing && explorer::no_mods() && gfx::key_pressed("R") {
        explorer::rename_selected(edit_rows(s));
    }
    // The C# window's navigation keys came after the preset, Ctrl and R keys.
    mainkeys::keys(ctx, s.mode);
}

// --- the menus (the C#'s Menu: each item its text and 5 px either side,
// from 2 px in; their drop-downs are Fluent's, gui/menu.goose) ---

// A menu of the menu bar, `size` big; open, its drop-down covers what is
// under it (theme::menu_begin), so the page's widgets leave its clicks alone.
// Its header stays lit (ListLow) while it is open, as Fluent's does.
fn open_menu(ctx: ui::Context, label: const u8[:], size: float2, icons_or_chevrons: bool) -> bool {
    theme::popup_style_begin(ctx);
    if was_open == label {
        var st = ui::style(ctx);
        st.menu_button.normal = ui::style_item_color(theme::base(theme::LIST_LOW));
        st.menu_button.hover = st.menu_button.normal;
        st.menu_button.active = st.menu_button.normal;
        ui::pop_style(ctx);
        ui::push_style(ctx, st);
    }
    if !ui::menu_begin_label(ctx, label, ui::TEXT_CENTERED, size) {
        ui::pop_style(ctx);
        return false;
    }
    now_open.clear();
    now_open.append(label);
    theme::menu_begin(ctx, false, icons_or_chevrons);
    return true;
}

fn close_menu(ctx: ui::Context) {
    theme::menu_end(ctx);
    ui::menu_end(ctx);
    ui::pop_style(ctx);
}

// The menu bar's open menu, last frame's and this one's.
var was_open: u8[>..];
var now_open: u8[>..];
// Where the last header ended, unrounded.
var bar_end: f32 = 0.0;

// The menu bar's place for `label`: its text and 5 px either side, its
// edges on the pixel after where they fall, as Avalonia's layout rounds them.
fn header(ctx: ui::Context, label: const u8[:]) {
    let start = ceil(bar_end);
    bar_end += ui::text_width(theme::fonts.text, label) + 10.0;
    ui::layout_row_push(ctx, ceil(bar_end) - start);
}

// Submenus (gui/menu.goose ids 1-9), drawn after the main window.
let SUB_COLUMNS = 1;
let SUB_TAGS = 2;
let SUB_TIME = 3;
let SUB_COLOR = 4;
let SUB_PRESET = 5;

let ITEM = theme::MENU_ITEM_H;
let TALL = theme::MENU_TALL_H;
let SEP = theme::MENU_SEPARATOR_H;

let FILE_ITEMS = ["Open Game Folder...", "Type a Folder Path...", "Exit"];

fn file_menu(s: State&, ctx: ui::Context) {
    header(ctx, "File");
    let size = float2 { theme::menu_w(theme::widest(FILE_ITEMS, false), ui::text_width(theme::fonts.text, "Ctrl+O"), false, false),
                        theme::menu_h(3.0 * ITEM + SEP) };
    if !open_menu(ctx, "File", size, false) { return; }
    if theme::menu_item(ctx, "Open Game Folder...", "Ctrl+O", false) { dialogs::pick_game_folder(false); }
    // The system picker cannot be typed into, so a path can be given here, with the recent folders.
    if theme::menu_item(ctx, "Type a Folder Path...", "", false) { dialogs::open_folder_dialog(false); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Exit", "", false) { s.quit = true; }
    close_menu(ctx);
}

let EDIT_ITEMS = ["Open", "Reveal in Archive", "Find in List (Jump)...", "Extract to Folder...", "Batch Export Converted...", "Rename...",
                  "Set Color", "Apply Preset", "Add / Rename Favorite...", "Remove from Favorites", "Copy Name", "Copy Path", "Properties"];
let EDIT_KEYS = ["Return", "Ctrl+G", "Ctrl+E", "R", "Ctrl+D"];

fn edit_menu(s: State&, ctx: ui::Context) {
    header(ctx, "Edit");
    let size = float2 { theme::menu_w(theme::widest(EDIT_ITEMS, false), theme::widest(EDIT_KEYS, false), false, true),
                        theme::menu_h(11.0 * ITEM + 2.0 * TALL + 3.0 * SEP) };
    if !open_menu(ctx, "Edit", size, true) { return; }
    let rows = edit_rows(s);
    var one = explorer::Row { kind: -1, ref: -1 };
    let has_one = edit_row(s, one);
    // Avalonia shows the Enter gesture by its key's name.
    if theme::menu_item(ctx, "Open", "Return", false) && has_one { explorer::open_row(one); }
    if theme::menu_item(ctx, "Reveal in Archive", "", false) && has_one { explorer::reveal(one); }
    if theme::menu_item(ctx, "Find in List (Jump)...", "Ctrl+G", false) {
        s.mode = MODE_EXPLORER;
        explorer::open_find();
        explorer::focus_find = true;
    }
    if theme::menu_item(ctx, "Extract to Folder...", "Ctrl+E", false) { explorer::extract(rows); }
    if theme::menu_item(ctx, "Batch Export Converted...", "", false) { explorer::batch_export(rows); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Rename...", "R", false) { explorer::rename_selected(rows); }
    theme::submenu_item(ctx, SUB_COLOR, "Set Color", false);
    theme::submenu_item(ctx, SUB_PRESET, "Apply Preset", false);
    if theme::menu_item(ctx, "Add / Rename Favorite...", "Ctrl+D", false) && has_one { explorer::favorite_row(one); }
    if theme::menu_item(ctx, "Remove from Favorites", "", false) && has_one { explorer::remove_favorite(one); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Copy Name", "", false) { explorer::copy_rows(false); }
    if theme::menu_item(ctx, "Copy Path", "", false) { explorer::copy_rows(true); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Properties", "", false) { explorer::properties(); }
    close_menu(ctx);
}

let VIEW_ITEMS = ["Dark Theme", "Columns", "Custom Tags", "Time of Day", "Show Water", "Refresh"];

fn view_menu(s: State&, ctx: ui::Context) {
    header(ctx, "View");
    let size = float2 { theme::menu_w(theme::widest(VIEW_ITEMS, false), ui::text_width(theme::fonts.text, "F5"), true, true),
                        theme::menu_h(5.0 * TALL + ITEM + 2.0 * SEP) };
    if !open_menu(ctx, "View", size, true) { return; }
    if theme::menu_check(ctx, "Dark Theme", s.dark) { set_dark(s, !s.dark); }
    theme::submenu_item(ctx, SUB_COLUMNS, "Columns", true);
    theme::submenu_item(ctx, SUB_TAGS, "Custom Tags", true);
    theme::menu_separator(ctx);
    theme::submenu_item(ctx, SUB_TIME, "Time of Day", true);
    if theme::menu_check(ctx, "Show Water", hooks::show_water()) { hooks::toggle_water(); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Refresh", "F5", true) { explorer::refresh(); }
    close_menu(ctx);
}

let INDEX_ITEMS = ["Load Index", "Build / Update Index", "Cancel Indexing"];

fn index_menu(ctx: ui::Context) {
    header(ctx, "Index");
    let size = float2 { theme::menu_w(theme::widest(INDEX_ITEMS, false), 0.0, false, false), theme::menu_h(3.0 * ITEM) };
    if !open_menu(ctx, "Index", size, false) { return; }
    if theme::menu_item(ctx, "Load Index", "", false) { explorer::load_index(); }
    if theme::menu_item(ctx, "Build / Update Index", "", false) { explorer::build_index(); }
    if theme::menu_item(ctx, "Cancel Indexing", "", false) { hooks::cancel_indexing(); }
    close_menu(ctx);
}

let TOOLS_ITEMS = ["Export All Textures...", "Load Hash Names...", "Setup RAD Video Tools (Bink)...", "Export Labels & Colors...",
                   "Import Labels & Colors...", "Clear Thumbnail Cache"];

fn tools_menu(ctx: ui::Context) {
    header(ctx, "Tools");
    let size = float2 { theme::menu_w(theme::widest(TOOLS_ITEMS, false), 0.0, false, false), theme::menu_h(6.0 * ITEM + 2.0 * SEP) };
    if !open_menu(ctx, "Tools", size, false) { return; }
    if theme::menu_item(ctx, "Export All Textures...", "", false) { explorer::export_all_textures(); }
    if theme::menu_item(ctx, "Load Hash Names...", "", false) { explorer::load_hash_names(); }
    if theme::menu_item(ctx, "Setup RAD Video Tools (Bink)...", "", false) { hooks::setup_rad_video(); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Export Labels & Colors...", "", false) { dialogs::open_tag_export(); }
    if theme::menu_item(ctx, "Import Labels & Colors...", "", false) { explorer::start_tag_import(); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Clear Thumbnail Cache", "", false) { hooks::clear_thumbnail_cache(); }
    close_menu(ctx);
}

fn settings_menu(ctx: ui::Context) {
    header(ctx, "Settings");
    let check = hooks::check_menu_text();
    let install = hooks::install_menu_text();
    let labels = ["Keybindings...", "Rename & Color Presets...", "Changelog...", check[..], install[..]];
    let size = float2 { theme::menu_w(theme::widest(labels, false), 0.0, false, false), theme::menu_h(5.0 * ITEM + SEP) };
    if !open_menu(ctx, "Settings", size, false) { return; }
    if theme::menu_item(ctx, "Keybindings...", "", false) { dialogs::open(dialogs::KEYBINDINGS); }
    if theme::menu_item(ctx, "Rename & Color Presets...", "", false) { dialogs::open_presets(); }
    if theme::menu_item(ctx, "Changelog...", "", false) { dialogs::open(dialogs::CHANGELOG); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, check, "", false) { hooks::check_for_updates(); }
    // Disabled while there is nothing to install.
    if !hooks::update_found() { theme::menu_disabled(ctx, install, false); }
    else if theme::menu_item(ctx, install, "", false) { hooks::install_update(); }
    close_menu(ctx);
}

// The C#'s Menu: on the chrome, 32 high, its items from 2 px in.
fn menubar(s: State&, ctx: ui::Context) {
    was_open.clear();
    was_open.append(now_open);
    now_open.clear();
    bar_end = 2.0;
    ui::menubar_begin(ctx);
    ui::layout_row_begin(ctx, ui::STATIC, MENU_H, 7);
    ui::layout_row_push(ctx, 2.0);
    ui::spacing(ctx, 1);
    file_menu(s, ctx);
    edit_menu(s, ctx);
    view_menu(s, ctx);
    index_menu(ctx);
    tools_menu(ctx);
    settings_menu(ctx);
    ui::layout_row_end(ctx);
    ui::menubar_end(ctx);
}

let COLUMN_ITEMS = ["Auto-fit Columns", "#", "Type", "Size", "Location", "Reset Columns"];
let TAG_ITEMS = ["Show Custom Names", "Show Color Tags", "Enable All Categories", "Disable All Categories"];
let TIME_NAMES = ["dawn", "day", "sunset", "night"];
let TIME_LABELS = ["Dawn", "Day", "Sunset", "Night"];

// The menu bar's submenus, after the main window (gui/menu.goose).
fn submenus(s: State&, ctx: ui::Context) {
    var size = float2 { theme::menu_w(theme::widest(COLUMN_ITEMS, false), 0.0, true, false), theme::menu_h(5.0 * TALL + 2.0 * SEP + ITEM) };
    if theme::flyout_begin(ctx, SUB_COLUMNS, size.x, size.y) {
        // The Explorer's table: its AutoFit flag is kept and saved, as the C#'s, and changes nothing shown.
        let t = stores::column_tables[stores::COLS_EXPLORER];
        if theme::menu_check(ctx, "Auto-fit Columns", t.auto_fit) {
            stores::column_tables[stores::COLS_EXPLORER].auto_fit = !t.auto_fit;
            stores::save_column_layout();
        }
        theme::menu_separator(ctx);
        for c in t.n {
            if t.cols[c].hideable && theme::menu_check(ctx, t.cols[c].label, t.cols[c].shown) {
                stores::column_tables[stores::COLS_EXPLORER].cols[c].shown = !t.cols[c].shown;
                stores::save_column_layout();
            }
        }
        theme::menu_separator(ctx);
        if theme::menu_item(ctx, "Reset Columns", "", true) { explorer::reset_columns(); }
        theme::flyout_end(ctx);
    }
    let tags_w = max(theme::widest(TAG_ITEMS, false), theme::widest(stores::CATEGORY_LABELS, false));
    size = float2 { theme::menu_w(tags_w, 0.0, true, false), theme::menu_h((2.0 + stores::CATEGORY_KEYS.len) * TALL + 2.0 * ITEM + 2.0 * SEP) };
    if theme::flyout_begin(ctx, SUB_TAGS, size.x, size.y) {
        if theme::menu_check(ctx, "Show Custom Names", stores::show_custom_names) { stores::set_show_custom_names(!stores::show_custom_names); }
        if theme::menu_check(ctx, "Show Color Tags", stores::show_color_tags) { stores::set_show_color_tags(!stores::show_color_tags); }
        theme::menu_separator(ctx);
        if theme::menu_item(ctx, "Enable All Categories", "", true) { stores::set_all_categories_enabled(true); }
        if theme::menu_item(ctx, "Disable All Categories", "", true) { stores::set_all_categories_enabled(false); }
        theme::menu_separator(ctx);
        for key, i in stores::CATEGORY_KEYS {
            let on = stores::category_enabled(key);
            if theme::menu_check(ctx, stores::CATEGORY_LABELS[i], on) { stores::set_category_enabled(key, !on); }
        }
        theme::flyout_end(ctx);
    }
    size = float2 { theme::menu_w(theme::widest(TIME_LABELS, false), 0.0, true, false), theme::menu_h(4.0 * TALL) };
    if theme::flyout_begin(ctx, SUB_TIME, size.x, size.y) {
        let now = hooks::time_of_day();
        for name, i in TIME_NAMES {
            if theme::menu_radio(ctx, TIME_LABELS[i], now == name) && now != name { hooks::set_time_of_day(name); }
        }
        theme::flyout_end(ctx);
    }
    let rows = edit_rows(s);
    size = explorer::color_menu_size(false);
    if theme::flyout_begin(ctx, SUB_COLOR, size.x, size.y) {
        explorer::color_menu(ctx, rows);
        theme::flyout_end(ctx);
    }
    size = explorer::preset_menu_size(false);
    if theme::flyout_begin(ctx, SUB_PRESET, size.x, size.y) {
        explorer::preset_menu(ctx, rows);
        theme::flyout_end(ctx);
    }
    explorer::submenus(ctx);
    audioview::submenus(ctx);
    radioview::submenus(ctx);
}

// --- the toolbar row (the C#'s Border under the menu) ---

// The mode tabs from 4 px in, 2 apart; in Explorer mode its toolbar after a
// 10 px gap; the update badge and the theme button at the right end.
fn toolbar_row(s: State&, ctx: ui::Context, width: f32) {
    let b = theme::space_row(ctx, TOOLBAR_H, 24);
    ui::fill_rect(ctx, ui::rect(b.x, b.y, b.w, TOOLBAR_H - 1.0), 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(b.x, b.y + TOOLBAR_H - 1.0, b.w, 1.0), 0.0, theme::pal.border);
    var x: f32 = 4.0;
    for label, i in MODE_LABELS {
        let w = theme::button_w(theme::MODE, mode_icon(i), label);
        ui::layout_space_push(ctx, ui::rect(x, 3.0, w, 28.0));
        if theme::mode(ctx, mode_icon(i), label, s.mode == i, MODE_TIPS[i]) { s.mode = i; }
        x += w + 2.0;
    }
    x += 8.0;
    // From the right: the theme button, then the update badge.
    var right = width - 4.0 - theme::button_w(theme::TOOL, theme_glyph(s), "");
    let theme_x = right;
    let badge = update_ui::badge();
    var badge_w: f32 = 0.0;
    if badge.len > 0 {
        badge_w = theme::button_w(theme::COMPACT, icons::DOWNLOAD, badge);
        right -= (if s.mode == MODE_EXPLORER { 2.0 } else { 4.0 }) + badge_w;
    }
    if s.mode == MODE_EXPLORER { explorer::toolbar(ctx, x, right - (if badge_w > 0.0 { 6.0 } else { 2.0 })); }
    if badge_w > 0.0 {
        ui::layout_space_push(ctx, ui::rect(right, 3.0, badge_w, 28.0));
        if update_badge(ctx, badge) { hooks::install_update(); }
    }
    ui::layout_space_push(ctx, ui::rect(theme_x, 3.0, theme::button_w(theme::TOOL, theme_glyph(s), ""), 28.0));
    if theme::tool(ctx, theme_glyph(s), "", if s.dark { "Switch to light theme" } else { "Switch to dark theme" }, true) {
        set_dark(s, !s.dark);
    }
    ui::layout_space_end(ctx);
}

fn theme_glyph(s: State&) -> const u8[:] { if s.dark { icons::SUN } else { icons::MOON } }

// The update button: Button.compact in the original's green, white
// semibold text after the download icon (5 px apart).
fn update_badge(ctx: ui::Context, badge: const u8[:]) -> bool {
    let state, slot = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return false; }
    let r = theme::place(slot, theme::COMPACT);
    let p = theme::press(ctx, r, state == ui::WIDGET_VALID);
    let green = theme::hex(theme::UPDATE_GREEN);
    let fill = if p.down { theme::with_alpha(green, 0xb0) } else if p.over { theme::with_alpha(green, 0xd8) } else { green };
    ui::fill_rect(ctx, ui::rect(r.x + 1.0, r.y + 1.0, r.w - 2.0, r.h - 2.0), 3.0, fill);
    theme::icon_at(ctx, r.x + theme::COMPACT.side, r, icons::DOWNLOAD, theme::WHITE);
    theme::text_at(ctx, r.x + theme::COMPACT.side + theme::ICON_BOX + theme::COMPACT.gap, r, badge, theme::fonts.bold, theme::WHITE);
    if gate::hovering(ctx, r) { theme::show_tip(ctx, update_ui::tip()); }
    return p.click;
}

fn status_bar(s: State&, ctx: ui::Context, width: f32) {
    let items = if s.mode == MODE_EXPLORER { explorer::items_text[..] } else { "" };
    let b = theme::space_row(ctx, STATUS_H, 1);
    ui::fill_rect(ctx, b, 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(b.x, b.y, b.w, 1.0), 0.0, theme::pal.border);
    let text_r = ui::rect(b.x, b.y + 1.0, b.w, STATUS_H - 1.0);
    let items_w = ui::text_width(theme::fonts.text, items);
    explorer::text_in(ctx, ui::rect(b.x + 8.0, text_r.y, b.w - 16.0 - items_w - 12.0, text_r.h), game::status, theme::fonts.text,
                      theme::pal.text, false);
    theme::text_at(ctx, b.x + b.w - 8.0 - items_w, text_r, items, theme::fonts.text, theme::pal.subtle);
    ui::layout_space_end(ctx);
}

// A button let go in the frame it went down in (a slow frame) is let go a
// frame later, so every click spans two frames: Nuklear's buttons, menu
// items and check boxes act on a press they see still down.
struct HeldRelease { button: i64, x: i64, y: i64 }
var held_releases: HeldRelease[>..];

// The frame's input, as ui::input_from_gfx gives it, but with the release
// of a click inside one frame held over to the next.
// shortcut: a copy of ui::input_from_gfx's body, internals included; follow
// that function when the ui package changes it, or drop this for a hook it gains.
fn input(ctx: ui::Context) {
    if ui::renderer.opened != gfx::open_count() { ui::make_renderer(); }
    if !ui::renderer.text_input {
        gfx::text_input(true);
        ui::renderer.text_input = true;
    }
    // What a text edit copied last frame goes to the system clipboard.
    let text, copied_some = ui::copied(ctx);
    if copied_some { gfx::set_clipboard(text); }
    ui::input_begin(ctx);
    for h in held_releases { ui::input_button(ctx, h.button, h.x, h.y, false); }
    held_releases.clear();
    var went_down: bool[6] = [false; 6];
    for e in gfx::events() {
        let x = floor(e.x) as! i64;
        let y = floor(e.y) as! i64;
        if e.kind == gfx::EVENT_MOUSE_MOTION {
            ui::input_motion(ctx, x, y);
        } else if e.kind == gfx::EVENT_MOUSE_BUTTON {
            let b = match e.button {
                1 => ui::BUTTON_LEFT,
                2 => ui::BUTTON_MIDDLE,
                3 => ui::BUTTON_RIGHT,
                4 => ui::BUTTON_X1,
                5 => ui::BUTTON_X2,
                _ => -1,
            };
            if b == ui::BUTTON_LEFT && e.clicks > 1 { input_button(ctx, ui::BUTTON_DOUBLE, x, y, e.down, went_down); }
            if b >= 0 { input_button(ctx, b, x, y, e.down, went_down); }
        } else if e.kind == gfx::EVENT_MOUSE_WHEEL {
            ui::input_scroll(ctx, float2 { e.x, e.y });
        } else if e.kind == gfx::EVENT_TEXT {
            ui::input_unicode(ctx, e.codepoint);
        } else if e.kind == gfx::EVENT_KEY {
            ui::input_gfx_key(ctx, e);
        }
    }
    ui::input_end(ctx);
    ui::set_delta_time(ctx, gfx::delta_time() as f32);
}

fn input_button(ctx: ui::Context, b: i64, x: i64, y: i64, down: bool, went_down: bool[6]&) {
    if down { went_down[b] = true; }
    else if went_down[b] { held_releases.push(HeldRelease { button: b, x: x, y: y }); return; }
    ui::input_button(ctx, b, x, y, down);
}

// App.OnFrameworkInitializationCompleted: the splash first, then start(),
// which loads the index, and the splash stays until the tree and the
// texture stores have loaded too. True while the splash is the frame.
fn splash_frame(s: State&, ctx: ui::Context) -> bool {
    if s.started && !s.loading { return false; }
    if !s.started && s.splash_shown {
        start(s);
        s.loading = true;
    }
    if s.loading {
        explorer::sync(false);
        s.loading = explorer::tex_worker >= 0;
        if !s.loading { return false; }
    }
    let px = gfx::screen_size();
    let scale = ui::scale(ctx);
    splash::draw(ctx, px.x / scale, px.y / scale);
    s.splash_shown = true;
    return true;
}

// The page as the 3D preview sidebar knows it (ShowModelPreviewPane's modes).
fn preview_page(mode: i64) -> i64 {
    if mode == MODE_EXPLORER { return preview::PAGE_EXPLORER; }
    if mode == MODE_MODELS { return preview::PAGE_MODELS; }
    if mode == MODE_FAVORITES { return preview::PAGE_FAVORITES; }
    return preview::PAGE_OTHER;
}

// Draws one frame: the main window over the whole screen, then the viewer
// and the dialog over it.
fn frame(s: State&, ctx: ui::Context) {
    gate::begin_frame(ctx);
    theme::tips_frame();
    game::poll();
    if splash_frame(s, ctx) { return; }
    shortcuts(s, ctx);
    explorer::sync(s.mode == MODE_EXPLORER);
    explorer::poll_actions();
    if explorer::want_mode >= 0 { s.mode = explorer::want_mode; explorer::want_mode = -1; }
    preview::sync(preview_page(s.mode));
    let px = gfx::screen_size();
    let scale = ui::scale(ctx);
    let w = px.x / scale;
    let h = px.y / scale;
    // While a modal window is open the main window takes no input at all,
    // so Nuklear's own widgets in it stay still too.
    let flags = ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_BACKGROUND | (if modal_open() { ui::WINDOW_NO_INPUT } else { 0 });
    // The bars and the page sit flush, as the C#'s DockPanel put them: no
    // padding or gaps in the main window; the page keeps the usual style.
    var flat = ui::style(ctx);
    flat.window.padding = float2 { 0.0, 0.0 };
    flat.window.spacing = float2 { 0.0, 0.0 };
    flat.window.group_padding = float2 { 0.0, 0.0 };
    ui::push_style(ctx, flat);
    theme::flyouts_begin(ctx);
    if ui::begin(ctx, "CrabForge", ui::rect(0.0, 0.0, w, h), flags) {
        ui::fill_rect(ctx, ui::rect(0.0, 0.0, w, MENU_H), 0.0, theme::pal.chrome);
        menubar(s, ctx);
        toolbar_row(s, ctx, w);
        let page_h = max(1.0, h - MENU_H - TOOLBAR_H - STATUS_H);
        // The 3D preview sidebar, when it shows, is the page's right-hand column.
        let page = preview_page(s.mode);
        let side = if preview::shown(page) { preview::pane_width(w, h) } else { 0.0 };
        let page_w = if side > 0.0 { max(1.0, w - side - preview::SPLITTER) } else { w };
        if side > 0.0 {
            ui::layout_row_begin(ctx, ui::STATIC, page_h, 3);
            ui::layout_row_push(ctx, page_w);
        } else {
            ui::layout_row_dynamic(ctx, page_h, 1);
        }
        if ui::group_begin(ctx, "page", ui::WINDOW_NO_SCROLLBAR) {
            ui::pop_style(ctx);
            match s.mode {
                0 => explorer::draw(ctx, page_w, page_h),
                1 => worldview::draw(ctx, page_w, page_h),
                2 => pedsview::draw(ctx, page_w, page_h),
                3 => modelsview::draw(ctx, page_w, page_h),
                4 => audioview::draw(ctx, page_w, page_h),
                5 => radioview::draw(ctx, page_w, page_h),
                _ => favview::draw(ctx, page_w, page_h),
            }
            ui::push_style(ctx, flat);
            ui::group_end(ctx);
        }
        if side > 0.0 {
            preview::column(ctx, page, side, page_h);
            ui::layout_row_end(ctx);
        }
        status_bar(s, ctx, w);
        prompts();
        explorer::flush_status();
    }
    ui::end(ctx);
    ui::pop_style(ctx);
    submenus(s, ctx);
    theme::flyouts_end(ctx);
    dialogs::poll_folder_picker();
    // The viewer overlay, over the main window; it also runs its thumbnail,
    // export and video polling, so it is called on every frame.
    viewer::draw(ctx);
    // The dialog last, over the viewer too: it may be the viewer's.
    dialogs::draw(ctx, w, h);
    // A First-Person view no longer drawn lets go of the mouse.
    render::end_frame();
}
