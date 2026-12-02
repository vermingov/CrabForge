// The Explorer page: the tree on the left (Expand / Collapse, a filter),
// the file list on the right (extension chips, Find in List, the sortable
// and resizable columns of gui/columns.goose, only the rows in view drawn),
// their context menus and keys. The toolbar row sits in the main window's
// mode strip (toolbar below).

import std;
import vec;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.game;
import gui.app_hooks;
import gui.stores.textmap;
import gui.stores.presets;
import gui.stores.settings_stores;
import gui.stores.column_layout;
import gui.columns;
import gui.dialogs.common;
import gui.dialogs.presets;
import gui.explorer.widgets;
import gui.explorer.tree;
import gui.explorer.textures;
import gui.explorer.rows;
import gui.explorer.state;
import gui.explorer.actions;
import gui.explorer.gallery;
import gui.explorer.export_all;
import gui.viewer.viewer;
import gui.viewer.video_pane;
import gui.audio.rows;
import gui.audio.player;
import gui.audio.pane;
import gui.audio.actions;
import gui.preview.column;
namespace explorer;

let TREE_W: f32 = 260.0;
let ROW_H: f32 = 22.0;
let PANE_LIST = 0;
let PANE_TREE = 1;

var focus_pane: i64 = 0;
var focus_search = false;
var focus_find = false;
var last_find: u8[..256];
var tree_scroll_to: i64 = -1;
// The audio row the preview pane last showed: it stays while the pane is
// open, whatever is selected (ShowAudioPreviewPane).
var last_pane_row: i64 = -1;

fn row_pitch(ctx: ui::Context) -> f32 { theme::ROW_H }

// --- the toolbar row (in the mode strip) ---

// --- the toolbar row (in the main window's toolbar row, from `x0` to `right`) ---

// Back, Forward, Up, Refresh (Button.tool), the location box filling the
// rest 6 px in from each side, the search icon 4 px either side, the 260 px
// filter box, Search All 6 px after it (Button.compact): the C#'s Grid.
fn toolbar(ctx: ui::Context, x0: f32, right: f32) {
    var x = x0;
    let tw = theme::button_w(theme::TOOL, icons::ARROW_LEFT, "");
    ui::layout_space_push(ctx, ui::rect(x, 3.0, tw, 28.0));
    if theme::tool(ctx, icons::ARROW_LEFT, "", "Back (Alt+Left)", can_back()) { go_back(); }
    x += tw;
    ui::layout_space_push(ctx, ui::rect(x, 3.0, tw, 28.0));
    if theme::tool(ctx, icons::ARROW_RIGHT, "", "Forward (Alt+Right)", can_forward()) { go_forward(); }
    x += tw;
    ui::layout_space_push(ctx, ui::rect(x, 3.0, tw, 28.0));
    if theme::tool(ctx, icons::ARROW_UP, "", "Up (Alt+Up)", current >= 0 && nodes[current].parent >= 0) { go_up(); }
    x += tw;
    ui::layout_space_push(ctx, ui::rect(x, 3.0, tw, 28.0));
    if theme::tool(ctx, icons::REFRESH_CW, "", "Refresh (F5)", true) { refresh(); }
    x += tw;
    let search_all_w = theme::button_w(theme::COMPACT, "", "Search All");
    let box_right = right - search_all_w - 6.0 - 260.0 - 4.0 - theme::ICON_BOX - 4.0;
    // The location: a read-only TextBox.
    ui::layout_space_push(ctx, ui::rect(x + 6.0, 3.0, max(40.0, box_right - 6.0 - x - 6.0), 28.0));
    var location: u8[>..] = [];
    if current >= 0 { node_path(location, current); }
    let lr = ui::widget_bounds(ctx);
    ui::spacing(ctx, 1);
    let over = gate::hovering(ctx, lr);
    ui::fill_rect(ctx, ui::rect(lr.x + 1.0, lr.y + 1.0, lr.w - 2.0, lr.h - 2.0), 2.0,
                  theme::alt(if over { theme::ALT_MEDIUM } else { theme::ALT_MEDIUM_LOW }));
    theme::edged(ctx, lr, 3.0, theme::CLEAR, theme::base(if over { theme::BASE_MEDIUM_HIGH } else { theme::BASE_MEDIUM }));
    text_in(ctx, ui::rect(lr.x + 5.0, lr.y, lr.w - 10.0, lr.h), location, theme::fonts.text, theme::pal.text, false);
    x = box_right;
    ui::layout_space_push(ctx, ui::rect(x + 4.0, 3.0, theme::ICON_BOX, 28.0));
    let ir = ui::widget_bounds(ctx);
    ui::spacing(ctx, 1);
    theme::icon_at(ctx, ir.x, ir, icons::SEARCH, theme::pal.subtle);
    x += 4.0 + theme::ICON_BOX + 4.0;
    ui::layout_space_push(ctx, ui::rect(x, 3.0, 260.0, 28.0));
    let flags = ui::EDIT_FIELD | ui::EDIT_SIG_ENTER;
    let before = str(search);
    let state = theme::field(ctx, search, "Filter folder, Enter = search all", focus_search, flags);
    focus_search = false;
    if before != search { search_changed(); }
    if (state & ui::EDIT_COMMITTED) != 0 { search_all(); }
    if (state & ui::EDIT_ACTIVE) != 0 && gfx::key_pressed("Down") && rows.len > 0 {
        if cur_row < 0 { select_only(0); }
        ui::edit_unfocus(ctx);
        focus_pane = PANE_LIST;
    }
    x += 260.0 + 6.0;
    ui::layout_space_push(ctx, ui::rect(x, 3.0, search_all_w, 28.0));
    if theme::compact(ctx, "", "Search All", "Search every indexed file by name", true) { search_all(); }
}

// --- the tree ---

// --- the tree ---

// The C#'s left pane: a chrome header (Expand / Collapse, the filter box)
// 6 px in, a 1 px border, then the TreeView, 2 px in and 4 down.
fn draw_tree(ctx: ui::Context, w: f32, h: f32) {
    let b = theme::space_row(ctx, 69.0, 3);
    ui::fill_rect(ctx, ui::rect(b.x, b.y, b.w, 68.0), 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(b.x, b.y + 68.0, b.w, 1.0), 0.0, theme::pal.border);
    let ew = theme::button_w(theme::COMPACT, icons::CHEVRON_DOWN, "Expand");
    ui::layout_space_push(ctx, ui::rect(6.0, 6.0, ew, 26.0));
    if theme::compact(ctx, icons::CHEVRON_DOWN, "Expand", "Expand all folders", true) { set_all_expanded(true); }
    ui::layout_space_push(ctx, ui::rect(6.0 + ew + 6.0, 6.0, theme::button_w(theme::COMPACT, icons::CHEVRON_UP, "Collapse"), 26.0));
    if theme::compact(ctx, icons::CHEVRON_UP, "Collapse", "Collapse all folders", true) { set_all_expanded(false); }
    ui::layout_space_push(ctx, ui::rect(6.0, 38.0, w - 12.0, 24.0));
    let before = str(tree_filter);
    theme::field(ctx, tree_filter, "Filter files...", false, ui::EDIT_FIELD);
    if before != tree_filter { apply_tree_filter(); }
    ui::layout_space_end(ctx);
    if tree_dirty { flatten(); }

    ui::layout_row_dynamic(ctx, max(40.0, h - 69.0), 1);
    let area = ui::widget_bounds(ctx);
    if tree_scroll_to >= 0 {
        let s = ui::group_get_scroll(ctx, "explorer_tree");
        let top = tree_scroll_to * theme::ROW_H;
        let view_h = area.h - 4.0;
        if top < s.y || top + theme::ROW_H > s.y + view_h {
            // Scroll offsets are whole units; the fraction of a pixel is dropped.
            ui::group_set_scroll(ctx, "explorer_tree", 0, max(0.0, top - view_h / 2.0) as! i64);
        }
        tree_scroll_to = -1;
    }
    let view, open = theme::list_begin_padded(ctx, "explorer_tree", flat.len, float2 { 2.0, 4.0 });
    if open {
        for k in view.begin..view.end {
            ui::layout_row_dynamic(ctx, theme::ROW_H, 1);
            tree_row(ctx, flat[k], k);
        }
        theme::list_end(ctx);
    }
    tree_context_menu(ctx, area);
}

// A TreeViewItem: the chevron 18 px in (16 more per level), the glyph 37 in,
// the label after it, the file size right-aligned 6 px from the end.
fn tree_row(ctx: ui::Context, i: i64, k: i64) {
    let state, r = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return; }
    let n = nodes[i];
    let hovered = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    theme::row_fill(ctx, r, i == tree_selected, hovered, true);
    let indent = n.depth * 16.0;
    let chevron = ui::rect(r.x + indent + 10.0, r.y, 18.0, r.h);
    if n.first_child >= 0 { draw_chevron(ctx, r.x + indent + 18.5, r.y + r.h * 0.5, n.expanded, theme::pal.text); }
    let gx = r.x + indent + 37.0;
    theme::icon_at(ctx, gx, r, node_glyph(n.kind), theme::pal.glyph);
    let x = gx + theme::ICON_BOX + 6.0;
    var size_w: f32 = 0.0;
    if n.file_size > 0 {
        var size: u8[>..] = [];
        format_size(size, n.file_size);
        size_w = ui::text_width(theme::fonts.mono, size) + 8.0;
        text_in(ctx, ui::rect(r.x + r.w - size_w - 6.0, r.y, size_w, r.h), size, theme::fonts.mono, theme::pal.subtle, true);
    }
    var label: u8[>..] = [];
    node_label(label, i);
    text_in(ctx, ui::rect(x, r.y, r.x + r.w - 6.0 - size_w - x, r.h), label, theme::fonts.text, theme::pal.text, false);
    if state != ui::WIDGET_VALID { return; }
    if gate::pressed(ctx, ui::BUTTON_LEFT) && hovered {
        focus_pane = PANE_TREE;
        if n.first_child >= 0 && gate::hovering(ctx, chevron) {
            nodes[i].expanded = !n.expanded;
            tree_dirty = true;
        } else if i != tree_selected {
            tree_selected = i;
            if i != current { navigate(i, true); }
        }
    }
    if gate::click_in(ctx, ui::BUTTON_DOUBLE, r) && n.first_child >= 0 && !gate::hovering(ctx, chevron) {
        nodes[i].expanded = !nodes[i].expanded;
        tree_dirty = true;
    }
    if gate::pressed(ctx, ui::BUTTON_RIGHT) && hovered {
        focus_pane = PANE_TREE;
        tree_selected = i;
    }
}

// The TreeViewItem's expander: a chevron pointing down (open) or right.
fn draw_chevron(ctx: ui::Context, cx: f32, cy: f32, open: bool, color: ui::Color) {
    if open {
        let pts: float2[3] = [float2 { cx - 5.5, cy - 2.5 }, float2 { cx, cy + 3.0 }, float2 { cx + 5.5, cy - 2.5 }];
        ui::stroke_polyline(ctx, pts, 1.0, color);
    } else {
        let pts: float2[3] = [float2 { cx - 2.5, cy - 5.5 }, float2 { cx + 3.0, cy }, float2 { cx - 2.5, cy + 5.5 }];
        ui::stroke_polyline(ctx, pts, 1.0, color);
    }
}

let TREE_MENU = ["Add / Edit Note...", "Clear Note", "Export All Audio from This Archive...", "Export All Textures from This Archive..."];

// The tree's ContextMenu.
fn tree_context_menu(ctx: ui::Context, area: ui::Rect) {
    let size = float2 { theme::menu_w(theme::widest(TREE_MENU, true), 0.0, false, false),
                        theme::menu_h(TREE_MENU.len * theme::CONTEXT_ITEM_H + theme::MENU_SEPARATOR_H) };
    if !theme::context_menu(ctx, size, area, false) { return; }
    if theme::menu_item(ctx, "Add / Edit Note...", "", false) { edit_note(tree_selected); }
    if theme::menu_item(ctx, "Clear Note", "", false) && tree_selected >= 0 { set_node_note(tree_selected, ""); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Export All Audio from This Archive...", "", false) { exportall::export_all_audio(false); }
    if theme::menu_item(ctx, "Export All Textures from This Archive...", "", false) { exportall::export_all_textures(); }
    theme::context_menu_end(ctx);
}

// --- the list ---

// --- the list ---

// The header row: 26 high on the surface with a 1 px border under it, the
// columns of gui/columns.goose; Name, Type, Size and Location sort.
fn draw_headers(ctx: ui::Context) {
    ui::layout_row_dynamic(ctx, 27.0, 1);
    let state, r = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return; }
    header_rect = r;
    let k = cols::header(ctx, stores::COLS_EXPLORER, r, sort_column, sort_desc, rows.len, cell_text);
    if k >= 0 { sort_by(k); }
}

// Where the header was drawn, for its menu after the list.
var header_rect = ui::rect(0.0, 0.0, 0.0, 0.0);

// Row `k`'s text in column `c`, for Size to Fit.
fn cell_text(c: i64, k: i64, out: u8[>..]&) { row_text(c, rows[k], out); }

// A row's text in column `c` (the C#'s RowItem bindings).
fn row_text(c: i64, row: Row, out: u8[>..]&) {
    match c {
        0 => { if row.number > 0 { out.append(str(row.number)); } },
        1 => { let t = row_tags(row); row_display(out, row, t); },
        2 => { row_type(out, row); },
        3 => { row_size_text(out, row); },
        _ => { row_location(out, row); },
    }
}

// One list row (RowItem's template): the selection under the tag colour's
// tint, the columns left to right (the number right-aligned 8 px from its
// edge in subtle mono; the star, glyph and name; Type, Size and Location),
// and the tag's 3 px bar over the row's left edge.
fn draw_row(ctx: ui::Context, r: ui::Rect, row: Row, is_selected: bool, hovered: bool) {
    let t = row_tags(row);
    theme::row_fill(ctx, r, is_selected, hovered, false);
    if t.color.len > 0 { ui::fill_rect(ctx, r, 0.0, hex_color(t.color, 0x2e)); }
    let id = stores::COLS_EXPLORER;
    let xs = cols::lefts(id, r);
    if cols::shown(id, 0) && row.number > 0 {
        cols::padded_cell(ctx, cols::rect(id, 0, xs, r), 0.0, 8.0, str(row.number), theme::fonts.mono, theme::pal.subtle, true);
    }
    var name: u8[>..] = [];
    row_display(name, row, t);
    cols::name_cell(ctx, cols::rect(id, 1, xs, r), t.favorite, 6.0, row_glyph(row), name, theme::pal.text);
    for c in 2..5 {
        var s: u8[>..] = [];
        row_text(c, row, s);
        cols::text_cell(ctx, id, c, xs, r, s, theme::pal.subtle);
    }
    if t.color.len > 0 { ui::fill_rect(ctx, ui::rect(r.x, r.y, 3.0, r.h), 0.0, hex_color(t.color, 255)); }
}

fn list_row(ctx: ui::Context, k: i64) {
    let state, r = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return; }
    let hovered = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    draw_row(ctx, r, rows[k], k < selected.len && selected[k], hovered);
    if state != ui::WIDGET_VALID || cols::dragging() { return; }
    if hovered && gate::pressed(ctx, ui::BUTTON_LEFT) {
        focus_pane = PANE_LIST;
        click_row(k, ctrl_down(), shift_down());
    }
    if gate::click_in(ctx, ui::BUTTON_DOUBLE, r) { open_later(rows[k]); }
    if hovered && gate::pressed(ctx, ui::BUTTON_RIGHT) {
        focus_pane = PANE_LIST;
        if !(k < selected.len && selected[k]) { select_only(k); }
    }
}

fn scroll_list_to(ctx: ui::Context, area: ui::Rect) {
    if scroll_to < 0 { return; }
    let s = ui::group_get_scroll(ctx, "explorer_rows");
    let top = scroll_to * theme::ROW_H;
    let view_h = area.h;
    // Scroll offsets are whole units; the fraction of a pixel is dropped.
    if top < s.y { ui::group_set_scroll(ctx, "explorer_rows", 0, top as! i64); }
    else if top + theme::ROW_H > s.y + view_h { ui::group_set_scroll(ctx, "explorer_rows", 0, (top + theme::ROW_H - view_h) as! i64); }
    scroll_to = -1;
}


// The extension chips (ToggleButton.chip), in a chrome strip 8 px in and
// 4 down, 4 apart, with a 1 px border under it.
fn draw_chips(ctx: ui::Context) {
    if chips.len == 0 { return; }
    let b = theme::space_row(ctx, 33.0, chips.len);
    ui::fill_rect(ctx, ui::rect(b.x, b.y, b.w, 32.0), 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(b.x, b.y + 32.0, b.w, 1.0), 0.0, theme::pal.border);
    var x: f32 = 8.0;
    for c in chips {
        var text: u8[>..] = [];
        text.append(if c.key.len == 0 { "All" } else { c.key[..] });
        text.append(" (");
        index::format_n0(text, c.count);
        text.push(')');
        let cw = theme::button_w(theme::CHIP, "", text);
        ui::layout_space_push(ctx, ui::rect(x, 4.0, cw, 24.0));
        if theme::chip(ctx, text, ext_filter == c.key) && ext_filter != c.key { select_extension(c.key); }
        x += cw + 4.0;
    }
    ui::layout_space_end(ctx);
}

// The strip's height with its border: Fluent's Slider (50 high) makes it
// taller in the gallery.
fn strip_h() -> f32 { if gallery { 59.0 } else { 35.0 } }

// The strip over the list, under the 2 px of the focus bar's room (chrome,
// 8 px in, 4 down, a 1 px border under it): the Gallery and List pills 4 apart, the item count 8 after them,
// Find 8 after that; in the gallery, Size, its slider and Alpha at the right.
fn draw_view_strip(ctx: ui::Context, w: f32) {
    let sh = strip_h();
    let b = theme::space_row(ctx, 2.0 + sh, 8);
    ui::fill_rect(ctx, ui::rect(b.x, b.y + 2.0, b.w, sh - 1.0), 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(b.x, b.y + 1.0 + sh, b.w, 1.0), 0.0, theme::pal.border);
    // Its controls centred in the strip, under the room for the focus bar.
    let y = 2.0 + (sh - 1.0 - 26.0) / 2.0;
    var x: f32 = 8.0;
    let gw = theme::button_w(theme::PILL, icons::GALLERY, "Gallery");
    ui::layout_space_push(ctx, ui::rect(x, y, gw, 26.0));
    if theme::pill(ctx, icons::GALLERY, "Gallery", gallery, "Visual thumbnail gallery") { gallery = true; }
    x += gw + 4.0;
    let lw = theme::button_w(theme::PILL, icons::LIST, "List");
    ui::layout_space_push(ctx, ui::rect(x, y, lw, 26.0));
    if theme::pill(ctx, icons::LIST, "List", !gallery, "Detailed file list") { gallery = false; }
    x += lw + 4.0 + 8.0;
    let iw = ui::text_width(theme::fonts.text, items_text);
    ui::layout_space_push(ctx, ui::rect(x, y, iw + 1.0, 26.0));
    let ir = ui::widget_bounds(ctx);
    ui::spacing(ctx, 1);
    theme::text_at(ctx, ir.x, ir, items_text, theme::fonts.text, theme::pal.subtle);
    x += iw + 8.0;
    let fw = theme::button_w(theme::COMPACT, "", "Find (Ctrl+G)");
    ui::layout_space_push(ctx, ui::rect(x, y, fw, 26.0));
    if theme::compact(ctx, "", "Find (Ctrl+G)", "Jump to matching files without hiding surrounding items (Ctrl+G, F3 / Shift+F3)", true) {
        open_find();
        focus_find = true;
    }
    x += fw + 8.0;
    let ew = theme::button_w(theme::COMPACT, "", "Export All (Archive)");
    ui::layout_space_push(ctx, ui::rect(x, y, ew, 26.0));
    exportall::place_button(ui::widget_bounds(ctx));
    if theme::compact(ctx, "", "Export All (Archive)", "Export all audio or textures from the selected archive", true) {
        exportall::flyout_open = !exportall::flyout_open;
    }
    if gallery {
        let aw = theme::checkbox_w("Alpha");
        var rx = w - 8.0 - aw;
        ui::layout_space_push(ctx, ui::rect(rx, y, aw, 26.0));
        theme::checkbox(ctx, "Alpha", show_alpha, "Show checkerboard behind transparent textures");
        rx -= 8.0 + 100.0;
        ui::layout_space_push(ctx, ui::rect(rx, y, 100.0, 26.0));
        let over_slider = ui::widget_is_hovered(ctx);
        ui::slider_float(ctx, 96.0, tile_size, 220.0, 1.0);
        if over_slider { theme::show_tip(ctx, "Thumbnail tile size"); }
        let sw = ui::text_width(theme::fonts.text, "Size");
        rx -= 8.0 + sw;
        ui::layout_space_push(ctx, ui::rect(rx, y, sw + 1.0, 26.0));
        let sr = ui::widget_bounds(ctx);
        ui::spacing(ctx, 1);
        theme::text_at(ctx, sr.x, sr, "Size", theme::fonts.text, theme::pal.subtle);
    }
    ui::layout_space_end(ctx);
}

// Find in List (the C#'s FindInListBar): chrome, 8 px in and 5 down, the
// search icon, a 280 px box, the match count, Prev / Next / Close, 6 apart.
fn draw_find_bar(ctx: ui::Context) {
    if !find_open { return; }
    let b = theme::space_row(ctx, 37.0, 6);
    ui::fill_rect(ctx, ui::rect(b.x, b.y, b.w, 36.0), 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(b.x, b.y + 36.0, b.w, 1.0), 0.0, theme::pal.border);
    var x: f32 = 8.0;
    ui::layout_space_push(ctx, ui::rect(x, 5.0, theme::ICON_BOX, 26.0));
    let ir = ui::widget_bounds(ctx);
    ui::spacing(ctx, 1);
    theme::icon_at(ctx, ir.x, ir, icons::SEARCH, theme::pal.subtle);
    x += theme::ICON_BOX + 6.0;
    ui::layout_space_push(ctx, ui::rect(x, 6.0, 280.0, 24.0));
    let flags = ui::EDIT_FIELD | ui::EDIT_SIG_ENTER;
    let state = theme::field(ctx, find_text, "Jump to name, label or offset (keeps all rows)...", focus_find, flags);
    focus_find = false;
    if last_find != find_text { last_find.clear(); last_find.append(find_text); update_find(true); }
    if (state & ui::EDIT_COMMITTED) != 0 { jump_find(if shift_down() { -1 } else { 1 }); }
    x += 280.0 + 6.0 + 2.0;
    let status_w = max(74.0, ui::text_width(theme::fonts.mono, find_status));
    ui::layout_space_push(ctx, ui::rect(x, 5.0, status_w, 26.0));
    let sr = ui::widget_bounds(ctx);
    ui::spacing(ctx, 1);
    theme::text_at(ctx, sr.x, sr, find_status, theme::fonts.mono, theme::pal.subtle);
    x += status_w + 2.0 + 6.0;
    let labels = ["Prev", "Next", "Close"];
    let tips = ["Previous match (Shift+F3)", "Next match (F3)", "Close (Esc)"];
    for label, i in labels {
        let bw = theme::button_w(theme::COMPACT, "", label);
        ui::layout_space_push(ctx, ui::rect(x, 5.0, bw, 26.0));
        if theme::compact(ctx, "", label, tips[i], true) {
            if i == 0 { jump_find(-1); } else if i == 1 { jump_find(1); } else { close_find(); }
        }
        x += bw + 6.0;
    }
    ui::layout_space_end(ctx);
}

// The list column: the view strip (with the 2 px focus bar's room over it),
// chips and find bar, then the header and rows (or the gallery).
fn draw_list(ctx: ui::Context, w: f32, h: f32) {
    draw_view_strip(ctx, w);
    draw_chips(ctx);
    draw_find_bar(ctx);
    let strips = 2.0 + strip_h() + (if chips.len > 0 { 33.0 } else { 0.0 }) + (if find_open { 37.0 } else { 0.0 });
    if gallery {
        draw_gallery(ctx, max(40.0, h - strips));
        open_pending();
        return;
    }
    draw_headers(ctx);
    ui::layout_row_dynamic(ctx, max(40.0, h - strips - 27.0), 1);
    let area = ui::widget_bounds(ctx);
    take_keys_on_press(ctx, area);
    scroll_list_to(ctx, area);
    let view, open = theme::list_begin(ctx, "explorer_rows", rows.len);
    if open {
        for k in view.begin..view.end {
            ui::layout_row_dynamic(ctx, theme::ROW_H, 1);
            list_row(ctx, k);
        }
        theme::list_end(ctx);
    }
    cols::hscroll(ctx, stores::COLS_EXPLORER, area);
    open_pending();
    list_context_menu(ctx, area);
    cols::header_menu(ctx, stores::COLS_EXPLORER, header_rect, rows.len, cell_text);
}

// --- Set Color and Apply Preset (the Edit menu's and the list's submenus) ---

let SUB_COLOR = 10;
let SUB_PRESET = 11;

// PopulateColorMenu: a swatch and name for each colour, then Clear Color.
fn color_menu(ctx: ui::Context, sel: const Row[:]) {
    for hex, i in stores::COLOR_HEXES {
        if theme::menu_swatch(ctx, stores::COLOR_NAMES[i], ui::rgb_hex(hex)) { set_color(sel, hex); }
    }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Clear Color", "", true) { set_color(sel, ""); }
}

fn color_menu_size(big: bool) -> float2 {
    let w = max(theme::widest(stores::COLOR_NAMES, big), theme::widest(["Clear Color"], big));
    let n = stores::COLOR_HEXES.len;
    return float2 { theme::menu_w(w, 0.0, true, false),
                    theme::menu_h(n * theme::row_h(big, true) + theme::MENU_SEPARATOR_H + theme::row_h(big, false)) };
}

// PopulatePresetsMenu: each preset (its keybind after it, its colour's
// swatch when it sets one), or a disabled "(No presets yet)"; then Manage
// Presets. A swatch gives every label the column of icons.
fn preset_menu(ctx: ui::Context, sel: const Row[:]) {
    let icons = presets_have_swatches();
    if stores::presets.len == 0 { theme::menu_disabled(ctx, "(No presets yet)", icons); }
    for p in stores::presets {
        let label = preset_label(p);
        let swatch = stores::color_swatch_hex(p);
        let chosen = if swatch.len > 0 { theme::menu_swatch(ctx, label, ui::rgb_hex(swatch)) } else { theme::menu_item(ctx, label, "", icons) };
        if chosen { apply_preset(sel, p); }
    }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Manage Presets...", "", icons) { dialogs::open_presets(); }
}

fn preset_label(p: const stores::Preset&) -> u8[>..] {
    if p.keybind.len == 0 { return str(p.name); }
    return str(p.name, "  [", p.keybind, "]");
}

fn presets_have_swatches() -> bool {
    for p in stores::presets { if stores::color_swatch_hex(p).len > 0 { return true; } }
    return false;
}

fn preset_menu_size(big: bool) -> float2 {
    var w = theme::widest(["(No presets yet)", "Manage Presets..."], big);
    var h = theme::MENU_SEPARATOR_H + theme::row_h(big, false);
    if stores::presets.len == 0 { h += theme::row_h(big, false); }
    let f = if big { theme::fonts.menu } else { theme::fonts.text };
    for p in stores::presets {
        w = max(w, ui::text_width(f, preset_label(p)));
        h += theme::row_h(big, stores::color_swatch_hex(p).len > 0);
    }
    return float2 { theme::menu_w(w, 0.0, presets_have_swatches(), false), theme::menu_h(h) };
}

// The list's submenus, after the main window.
fn submenus(ctx: ui::Context) {
    let sel = selected_rows();
    var size = color_menu_size(true);
    if theme::flyout_begin(ctx, SUB_COLOR, size.x, size.y) {
        color_menu(ctx, sel);
        theme::flyout_end(ctx);
    }
    size = preset_menu_size(true);
    if theme::flyout_begin(ctx, SUB_PRESET, size.x, size.y) {
        preset_menu(ctx, sel);
        theme::flyout_end(ctx);
    }
    exportall::frame(ctx);
}

let LIST_MENU = ["Open", "Reveal in Archive", "Extract to Folder...", "Batch Export Converted...", "Rename...", "Set Color", "Apply Preset",
                 "Add / Rename Favorite...", "Remove from Favorites", "Copy Name", "Copy Path", "Properties", "Open in World"];

// The list's ContextMenu (Fluent's 14 px text, Open semibold).
fn list_context_menu(ctx: ui::Context, area: ui::Rect) {
    let size = float2 { theme::menu_w(theme::widest(LIST_MENU, true), 0.0, false, true),
                        theme::menu_h(LIST_MENU.len * theme::CONTEXT_ITEM_H + 4.0 * theme::MENU_SEPARATOR_H) };
    if !theme::context_menu(ctx, size, area, true) { return; }
    let sel = selected_rows();
    var one = Row { kind: -1, ref: -1 };
    let has_one = current_row(one);
    if theme::menu_item_in(ctx, "Open", "", false, theme::fonts.menu_bold) && has_one { open_row(one); }
    if theme::menu_item(ctx, "Reveal in Archive", "", false) && has_one { reveal(one); }
    if theme::menu_item(ctx, "Extract to Folder...", "", false) { extract(sel); }
    if theme::menu_item(ctx, "Batch Export Converted...", "", false) { batch_export(sel); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Rename...", "", false) { rename_selected(sel); }
    theme::submenu_item(ctx, SUB_COLOR, "Set Color", false);
    theme::submenu_item(ctx, SUB_PRESET, "Apply Preset", false);
    if theme::menu_item(ctx, "Add / Rename Favorite...", "", false) && has_one { favorite_row(one); }
    if theme::menu_item(ctx, "Remove from Favorites", "", false) && has_one { remove_favorite(one); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Copy Name", "", false) { copy_rows(false); }
    if theme::menu_item(ctx, "Copy Path", "", false) { copy_rows(true); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Properties", "", false) { properties(); }
    theme::menu_separator(ctx);
    if theme::menu_item(ctx, "Open in World", "", false) { open_in_world(); }
    theme::context_menu_end(ctx);
}

// OpenInWorld: interiors and map placements only.
fn open_in_world() {
    var r = Row { kind: -1, ref: -1 };
    if current_row(r) && r.kind == RK_ENTRY {
        let e = entry(r.ref);
        if e.tag == "it" || e.tag == "mp" {
            if hooks::open_in_world(r.ref) { want_mode = 1; }
            return;
        }
    }
    status("Open in World works on interiors and map placements.");
}

// --- keys ---

fn key(name: const u8[:]) -> bool { gfx::key_pressed(name) }

fn tree_step(delta: i64) {
    // A key repeat in the same frame as a Left or Right sees the folder opened or closed.
    if tree_dirty { flatten(); }
    if flat.len == 0 { return; }
    var at = -1;
    for n, k in flat { if n == tree_selected { at = k; break; } }
    let next = if at < 0 { 0 } else { clamp(at + delta, 0, flat.len - 1) };
    tree_selected = flat[next];
    tree_scroll_to = next;
    if tree_selected != current { navigate(tree_selected, true); }
}

// The window's keys while the Explorer shows, no dialog is open and no
// text field has the keyboard (find-bar keys work from its field too).
fn keys(ctx: ui::Context, typing: bool) {
    if ctrl_down() && key("G") { open_find(); focus_find = true; return; }
    if key("F3") && trim(find_text).len > 0 {
        if !find_open { open_find(); }
        jump_find(if shift_down() { -1 } else { 1 });
        return;
    }
    if find_open && key("Escape") { close_find(); ui::edit_unfocus(ctx); return; }
    if ctrl_down() && key("F") { focus_search = true; return; }
    if typing { return; }
    if alt_down() && key("Left") { go_back(); return; }
    if alt_down() && key("Right") { go_forward(); return; }
    if alt_down() && key("Up") { go_up(); return; }
    if key("F5") { refresh(); return; }
    if ctrl_down() && key("D") { var r = Row { kind: -1, ref: -1 }; if current_row(r) { favorite_row(r); } return; }
    if ctrl_down() && key("E") { extract(selected_rows()); return; }
    // With the audio pane's track list focused (D, Right or a press in the
    // pane), the tree and the list do not see the keys, as in the C#.
    let pane = audioplay::pane_has_focus();
    let in_tree = focus_pane == PANE_TREE && !pane;
    // R was the C# window's and renames outside the tree; F2 was the tree's and the list's.
    if (no_mods() && key("R")) || (key("F2") && !pane) {
        if in_tree { edit_note(tree_selected); } else { rename_selected(selected_rows()); }
        return;
    }
    if pane { return; }
    // Each key-down acts, a held key's repeats too, as the C#'s TreeView and
    // list took them. W/S and the list's Up/Down step files in
    // gui/main_keys.goose, with the audio pane's keys.
    let mods = gfx::MOD_SHIFT | gfx::MOD_CTRL | gfx::MOD_ALT | gfx::MOD_GUI;
    for e in gfx::events() {
        if e.kind != gfx::EVENT_KEY || !e.down || (e.mods & mods) != 0 { continue; }
        let k = gfx::key_name(e.scancode);
        if in_tree { tree_key(k); }
        else if k == "Return" || k == "Keypad Enter" { open_current(); }
        if k == "Backspace" { go_back(); }
    }
}

// The tree's arrows, as the TreeView took them: Up and Down move, Left
// closes an open folder or goes to the parent, Right opens a folder or,
// open already, goes to its first child.
fn tree_key(k: const u8[:]) {
    if k == "Up" { tree_step(-1); }
    else if k == "Down" { tree_step(1); }
    else if k == "Left" && tree_selected >= 0 {
        if nodes[tree_selected].expanded && has_children(tree_selected) { nodes[tree_selected].expanded = false; tree_dirty = true; }
        else if nodes[tree_selected].parent >= 0 { tree_selected = nodes[tree_selected].parent; navigate(tree_selected, true); }
    } else if k == "Right" && tree_selected >= 0 && shown_child(tree_selected) >= 0 {
        // An open folder's first shown child comes right after it in the flattened tree.
        if nodes[tree_selected].expanded { tree_step(1); }
        else { nodes[tree_selected].expanded = true; tree_dirty = true; }
    }
}

// The first child of `i` the tree filter leaves shown, or -1.
fn shown_child(i: i64) -> i64 {
    var c = nodes[i].first_child;
    while c >= 0 && !nodes[c].visible { c = nodes[c].next; }
    return c;
}

// --- the page ---

// The entry the preview column shows: the selected audio or video row
// when the viewer wants a pane for it, else the audio row still playing
// in an open pane; -1 for no column.
fn preview_row() -> i64 {
    if last_pane_row >= game::ix.entries.len { last_pane_row = -1; }
    var r = Row { kind: -1, ref: -1 };
    if current_row(r) && r.kind == RK_ENTRY && viewer::wants_pane(r.ref) {
        if viewer::is_audio_row(r.ref) { last_pane_row = r.ref; }
        return r.ref;
    }
    if last_pane_row >= 0 && audioplay::is_open() { return last_pane_row; }
    return -1;
}

// --- the page ---

// The C#'s ExplorerGrid: the 260 px tree pane, a 6 px splitter, the list,
// and with audio or video selected another splitter and the pane (360 px, resizable: gui/preview/column.goose).
// Its panes sit flush: no padding or gaps.
fn draw(ctx: ui::Context, w: f32, h: f32) {
    audioplay::actions_tick(ctx);
    let pane_row = preview_row();
    let with_pane = pane_row >= 0;
    let pane_w = preview::audio_width;
    let list_w = max(200.0, w - TREE_W - 6.0 - (if with_pane { preview::SPLITTER + pane_w } else { 0.0 }));
    var flat_style = ui::style(ctx);
    flat_style.window.spacing = float2 { 0.0, 0.0 };
    flat_style.window.group_padding = float2 { 0.0, 0.0 };
    ui::push_style(ctx, flat_style);
    ui::layout_row_begin(ctx, ui::STATIC, h, if with_pane { 5 } else { 3 });
    ui::layout_row_push(ctx, TREE_W);
    if ui::group_begin(ctx, "explorer_tree_pane", ui::WINDOW_NO_SCROLLBAR) {
        draw_tree(ctx, TREE_W, h);
        ui::group_end(ctx);
    }
    splitter(ctx);
    ui::layout_row_push(ctx, list_w);
    if ui::group_begin(ctx, "explorer_list_pane", ui::WINDOW_NO_SCROLLBAR) {
        let area = ui::window_get_content_region(ctx);
        draw_list(ctx, list_w, h);
        // ExplorerListFocusBar, over the list's top edge: the list has the keys while the pane plays audio.
        if with_pane && viewer::is_audio_row(pane_row) && !audioplay::pane_active { audioplay::focus_bar(ctx, area); }
        ui::group_end(ctx);
    }
    if with_pane {
        preview::audio_splitter(ctx);
        ui::layout_row_push(ctx, pane_w);
        ui::pop_style(ctx);
        if ui::group_begin(ctx, "explorer_preview_pane", ui::WINDOW_NO_SCROLLBAR) {
            viewer::preview(ctx, pane_row, pane_w - 8.0, h - 8.0);
            ui::group_end(ctx);
        }
        ui::push_style(ctx, flat_style);
    }
    ui::layout_row_end(ctx);
    ui::pop_style(ctx);
    // The pane's star and WAV export buttons, handled on the frame they were clicked.
    audioplay::pane_requests();
}

// Avalonia's GridSplitter: 6 px of RfBorder.
fn splitter(ctx: ui::Context) {
    ui::layout_row_push(ctx, 6.0);
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID { ui::fill_rect(ctx, r, 0.0, theme::pal.border); }
}
