// The Models page (MainWindow.axaml's IsModelsMode panel): the model groups
// on the left, then the filtered list of model resources with its search,
// sort and count. The 3D Model Preview Sidebar beside it is the main
// window's (gui/preview). The data is gui/models/list.goose.

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.game;
import core.index.game_index;
import gui.audio.text;
import gui.audio.rows;
import gui.audio.widgets;
import gui.explorer.rows;
import gui.explorer.actions;
import gui.stores.column_layout;
import gui.columns;
import gui.models.list;
import gui.render.gpu;
namespace modelsview;

let GROUPS_W: f32 = 260.0;
let COLS = stores::COLS_MODELS;

let FOCUS_NONE = 0;
let FOCUS_GROUPS = 1;
let FOCUS_LIST = 2;
var focus = FOCUS_NONE;
var scroll_to: i64 = -1;
var focus_search = false;
// Where the entry list and its header were drawn, for their context menus after the page.
var menu_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);
var header_bounds = ui::rect(0.0, 0.0, 0.0, 0.0);

fn draw(ctx: ui::Context, w: f32, h: f32) {
    activate();
    tick();
    let page = ui::window_get_content_region(ctx);
    audioplay::flat_begin(ctx);
    let o = audioplay::space_begin(ctx, page.h);
    let list_x = o.x + GROUPS_W + audioplay::SPLITTER;
    audioplay::splitter(ctx, ui::rect(o.x + GROUPS_W, o.y, audioplay::SPLITTER, o.h));
    audioplay::put(ctx, o, ui::rect(o.x, o.y, GROUPS_W, o.h));
    if ui::group_begin(ctx, "models-groups", ui::WINDOW_NO_SCROLLBAR) {
        groups(ctx, o.h);
        ui::group_end(ctx);
    }
    audioplay::put(ctx, o, ui::rect(list_x, o.y, max(1.0, o.x + o.w - list_x), o.h));
    if ui::group_begin(ctx, "models-list", ui::WINDOW_NO_SCROLLBAR) {
        entries(ctx, o.h);
        ui::group_end(ctx);
    }
    ui::layout_space_end(ctx);
    audioplay::flat_end(ctx);
    context_menu(ctx, menu_bounds);
    cols::header_menu(ctx, COLS, header_bounds, filtered.len, cell_text);
}

// The chrome header (Padding 8,7, "Model Groups") and the groups (ListBox
// Padding 2,4).
fn groups(ctx: ui::Context, h: f32) {
    let o = audioplay::space_begin(ctx, h);
    ui::fill_rect(ctx, o, 0.0, theme::pal.surface);
    let font = audioplay::bold(ctx);
    let hh = 7.0 + audioplay::line_box(font) + 7.0;
    ui::fill_rect(ctx, ui::rect(o.x, o.y, o.w, hh), 0.0, theme::pal.chrome);
    audioplay::hline(ctx, o.x, o.y + hh, o.w);
    audioplay::text_at(ctx, font, o.x + 8.0, o.y + 7.0, "Model Groups", theme::pal.text);
    var y = o.y + hh + 1.0 + 4.0;
    for g in GROUP_COUNT {
        let r = ui::rect(o.x + 2.0, y, o.w - 4.0, audioplay::GROUP_ROW_H);
        var tip: u8[>..] = [];
        group_tip(tip, g);
        if audioplay::group_row_at(ctx, o, r, group_glyph(g), group_name(g), counts[g], g == group, tip) {
            focus = FOCUS_GROUPS;
            set_group(g);
        }
        y += audioplay::GROUP_ROW_H;
    }
    ui::layout_space_end(ctx);
}

// The entries' column: the tool strip, the column header, the list.
fn entries(ctx: ui::Context, h: f32) {
    let o = audioplay::space_begin(ctx, h);
    toolbar(ctx, o, ui::rect(o.x, o.y, o.w, audioplay::STRIP_H));
    let hy = o.y + audioplay::STRIP_H;
    header_bounds = ui::rect(o.x, hy, o.w, audioplay::HEADER_H);
    cols::header(ctx, COLS, header_bounds, -1, false, filtered.len, cell_text);
    let bounds = ui::rect(o.x, hy + audioplay::HEADER_H, o.w, max(0.0, o.y + h - hy - audioplay::HEADER_H));
    ui::fill_rect(ctx, bounds, 0.0, theme::pal.surface);
    menu_bounds = bounds;
    if audioplay::pressed_in(ctx, bounds) { focus = FOCUS_LIST; }
    if scroll_to >= 0 {
        audioplay::scroll_into_view(ctx, "models-entries", bounds.h, scroll_to);
        scroll_to = -1;
    }
    audioplay::put(ctx, o, bounds);
    let view, open = audioplay::list_begin(ctx, "models-entries", bounds, filtered.len);
    if open {
        for k in view.begin..view.end { entry_row(ctx, k); }
        ui::list_view_end(ctx);
    }
    cols::hscroll(ctx, COLS, bounds);
    ui::layout_space_end(ctx);
    keys(ctx);
}

// The tool strip (Grid *,150,Auto in Padding 8,6): the search box, the sort
// combo with Margin 8,0 and the 11 px count.
fn toolbar(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    audioplay::strip(ctx, r);
    let y = r.y + 6.0;
    let sf = audioplay::small(ctx);
    let info_w = ceil(ui::text_width(sf, list_info));
    let info_x = r.x + r.w - 8.0 - info_w;
    audioplay::text_at(ctx, sf, info_x, audioplay::centred_top(y, 24.0, sf), list_info, theme::pal.subtle);
    let combo_x = info_x - 150.0;
    var sort = sort_by;
    if audioplay::combo_at(ctx, o, ui::rect(combo_x + 8.0, y, 134.0, 24.0), theme::pal.chrome, SORT_OPTIONS, sort, "Sort model resources") {
        set_sort(sort);
    }
    let box = ui::rect(r.x + 8.0, y, max(40.0, combo_x - r.x - 8.0), 24.0);
    // Ctrl+F: the box takes the keys with its text selected.
    if focus_search {
        focus_search = false;
        ui::edit_focus(ctx, ui::EDIT_FIELD);
    }
    if audioplay::search_box_at(ctx, o, box, theme::pal.chrome, search, "Filter models by name, type, archive, or offset (0x...)...") {
        search_edited();
    }
    // ModelSearchBox's Down: into the list, its first entry selected when none is.
    if audioplay::search_typing_here(box) && gfx::key_pressed("Down") && filtered.len > 0 && !gate::keys_blocked() {
        if selected < 0 { select_only(0); }
        ui::edit_unfocus(ctx);
        focus = FOCUS_LIST;
    }
}

// A row's text in column `c` (Name, Type, Size, Archive), for Size to Fit and the row.
fn item_text(c: i64, i: i64, out: u8[>..]&) {
    let it = items[i];
    match c {
        0 => { out.append(display(it)); },
        1 => { out.append(type_text(it)); },
        2 => { out.append(audioplay::size_text(entry(it).size)); },
        _ => { out.append(location(it)); },
    }
}

fn cell_text(c: i64, k: i64, out: u8[>..]&) { item_text(c, filtered[k], out); }

// RowItem's template in the Models list: the columns left to right
// (Padding 6,0; the favorite star, the glyph and the name in Name) over
// the tag's tint and 3 px bar.
fn entry_row(ctx: ui::Context, k: i64) {
    let i = filtered[k];
    let it = items[i];
    let state, r = audioplay::row(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    audioplay::paint_row(ctx, state, r, it.mark || i == selected, it.color, it.has_color);
    let xs = cols::lefts(COLS, r);
    cols::name_cell(ctx, cols::rect(COLS, 0, xs, r), it.favorite, 6.0, icons::BOX, display(it), theme::pal.text);
    for c in 1..4 {
        var s: u8[>..] = [];
        item_text(c, i, s);
        cols::text_cell(ctx, COLS, c, xs, r, s, theme::pal.subtle);
    }

    let hit = audioplay::hit(ctx, state, r);
    if hit.clicked || hit.right { click(i, hit.right); }
    if hit.double { open_item(i); }
}

// A click: the multi-selection changes and the clicked row is the current one.
fn click(i: i64, right: bool) {
    var marks: bool[>..] = [];
    for f in filtered { marks.push(items[f].mark); }
    var pos = -1;
    var anchor_pos = -1;
    for f, k in filtered {
        if f == i { pos = k; }
        if f == anchor { anchor_pos = k; }
    }
    guard pos >= 0 else { return; }
    let cur = audioplay::click_select(marks, anchor_pos, pos, right);
    for f, k in filtered { items[f].mark = marks[k]; }
    anchor = if anchor_pos >= 0 { filtered[anchor_pos] } else { -1 };
    selected = filtered[cur];
}

// Row k of the list alone in the selection, scrolled into view.
fn select_only(k: i64) {
    guard k >= 0 && k < filtered.len else { return; }
    for f in filtered { items[f].mark = false; }
    let i = filtered[k];
    items[i].mark = true;
    anchor = i;
    selected = i;
    scroll_to = k;
}

fn position_of_selected() -> i64 {
    for f, k in filtered { if f == selected { return k; } }
    return -1;
}

// ModelsList's keys while it has them: Up and Down step (a ListBox's), Enter
// opens. A click in the preview's 3D view, or its First Person, takes them.
fn keys(ctx: ui::Context) {
    guard focus == FOCUS_LIST && !render::views[render::VIEW_PREVIEW].pointer.focused && !ui::wants_keyboard(ctx) && !gate::keys_blocked() && filtered.len > 0 else { return; }
    if ui::input_is_key_pressed(ctx, ui::KEY_ENTER) && selected >= 0 { open_item(selected); }
    let k = position_of_selected();
    if gfx::key_pressed("Up") { select_only(if k < 0 { filtered.len - 1 } else { max(0, k - 1) }); }
    if gfx::key_pressed("Down") { select_only(if k < 0 { 0 } else { min(filtered.len - 1, k + 1) }); }
}

// The window's Ctrl+F in Models mode (OnWindowKeyDown).
fn focus_search_box() { focus_search = true; }

fn row_of(i: i64) -> explorer::Row { explorer::Row { kind: explorer::RK_ENTRY, ref: items[i].row } }

// MainViewModel.Open(row): the viewer on the row.
fn open_item(i: i64) { explorer::open_row(row_of(i)); }

// The rows the Edit menu and the preset keys act on (SelectedActionRows).
fn action_rows(out: explorer::Row[>..]&) {
    var sel: i64[>..] = [];
    selected_items(sel);
    for i in sel { out.push(row_of(i)); }
}

let MENU = ["Open", "Reveal in Archive", "Export .glb...", "Copy Name"];

// ModelsList's ContextMenu (Fluent's, Open semibold).
fn context_menu(ctx: ui::Context, bounds: ui::Rect) {
    let size = float2 { theme::menu_w(theme::widest(MENU, true), 0.0, false, false),
                        theme::menu_h(MENU.len * theme::CONTEXT_ITEM_H + theme::MENU_SEPARATOR_H) };
    if !theme::context_menu(ctx, size, bounds, false) { return; }
    if theme::menu_item_in(ctx, "Open", "", false, theme::fonts.menu_bold) && selected >= 0 { open_item(selected); }
    if theme::menu_item(ctx, "Reveal in Archive", "", false) && selected >= 0 { explorer::reveal(row_of(selected)); }
    if theme::menu_item(ctx, "Export .glb...", "", false) {
        var rows: explorer::Row[>..] = [];
        action_rows(rows);
        if rows.len > 0 { explorer::batch_export(rows); }
    }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Copy Name", "", false) && selected >= 0 { gfx::set_clipboard(display(items[selected])); }
    theme::context_menu_end(ctx);
}
