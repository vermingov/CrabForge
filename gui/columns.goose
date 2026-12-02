// The Windows Explorer style columns every details list has (MainWindow's
// AttachWinTableColumns): a header of fixed-width columns laid left to
// right, a 6 px divider at each column's right edge to drag (double-click
// sizes the column to fit), a right-click menu with Size Column to Fit,
// Size All Columns to Fit and a toggle per column, and the rows scrolled
// sideways with the header when the columns are wider than the list.
// The widths and toggles are gui/stores/column_layout.goose's tables.
//
// A page draws its list as:
//   let k = cols::header(ctx, id, header_rect, sort_key, sort_desc, rows.len) { c, row, out => <cell text> };
//   ... each row: let xs = cols::lefts(id, r); cols::text_cell(ctx, id, c, xs, r, text, color);
//   cols::hscroll(ctx, id, list_rect);   // after the list
//   cols::header_menu(ctx, id, header_rect, rows.len) { c, row, out => <cell text> };

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.stores.column_layout;
namespace cols;

let HANDLE_W: f32 = 6.0;
let RESIZE_TIP = "Drag to resize \xc2\xb7 Double-click to auto-fit";

// The divider being dragged: its table and column, where the drag began.
var drag_id: i64 = -1;
var drag_col: i64 = -1;
var drag_x: f32 = 0.0;
var drag_w: f64 = 0.0;
// The column the last right-click in a table's header was over (-1: none).
var menu_col: i64[7] = [-1; 7];
// How far each table's rows are scrolled sideways, and how wide its rows were drawn.
var scroll_x: f32[7] = [0.0; 7];
var view_w: f32[7] = [0.0; 7];
// The scroll bar's thumb being dragged: its table, where the drag began.
var bar_id: i64 = -1;
var bar_x: f32 = 0.0;
var bar_scroll: f32 = 0.0;
// The table whose header set the resize cursor.
var cursor_id: i64 = -1;
// The left button went down on a divider and is not up yet: its release
// is no click on the header button that may lie under it by then (a
// double-click's fit moves the next column under the pointer).
var divider_press = false;

fn shown(id: i64, c: i64) -> bool { stores::column_tables[id].cols[c].shown }

// A drag of a divider or of the scroll bar is under way: rows take no clicks.
fn dragging() -> bool { drag_id >= 0 || bar_id >= 0 }

fn width(id: i64, c: i64) -> f32 {
    // A stored width's fraction of a pixel is of no use on screen.
    return stores::column_tables[id].cols[c].width as! f32;
}

// Each column's left edge in a row starting at `r.x`, moved by the
// sideways scroll; a hidden column takes no room.
fn lefts(id: i64, r: ui::Rect) -> f32[7] {
    view_w[id] = r.w;
    return lefts_at(id, r.x);
}

fn lefts_at(id: i64, x0: f32) -> f32[7] {
    var xs: f32[7] = [0.0; 7];
    var x = x0 - scroll_x[id];
    let t = stores::column_tables[id];
    for i in t.n {
        xs[i] = x;
        if t.cols[i].shown { x += width(id, i); }
    }
    return xs;
}

// The sideways scroll kept between 0 and where the last column's edge
// meets the right of a view `view` wide; how far that is.
fn clamp_scroll(id: i64, view: f32) -> f32 {
    let most = max(0.0, (stores::table_width(stores::column_tables[id]) as! f32) - view);
    scroll_x[id] = clamp(scroll_x[id], 0.0, most);
    return most;
}

// Column `c`'s place in row `r`.
fn rect(id: i64, c: i64, xs: const f32[7], r: ui::Rect) -> ui::Rect { ui::rect(xs[c], r.y, width(id, c), r.h) }

fn font_of(c: const stores::Column&) -> ui::Font { if c.mono { theme::fonts.mono } else { theme::fonts.text } }

// A cell's TextBlock: Padding 6,0, its column's font and alignment, cut
// with an ellipsis; nothing when the column is hidden.
fn text_cell(ctx: ui::Context, id: i64, c: i64, xs: const f32[7], r: ui::Rect, text: const u8[:], color: ui::Color) {
    let col = stores::column_tables[id].cols[c];
    guard col.shown else { return; }
    padded_cell(ctx, rect(id, c, xs, r), 6.0, 6.0, text, font_of(col), color, col.right);
}

// Text in `cell` between `left` and `right` px of padding.
fn padded_cell(ctx: ui::Context, cell: ui::Rect, left: f32, right: f32, text: const u8[:], f: ui::Font, color: ui::Color, align_right: bool) {
    let w = cell.w - left - right;
    guard w > 0.0 && text.len > 0 else { return; }
    var s: u8[>..] = [];
    fitted(f, text, w, s);
    let tw = ui::text_width(f, s);
    theme::text_at(ctx, if align_right { cell.x + cell.w - right - tw } else { cell.x + left }, cell, s, f, color);
}

// A Name cell's Grid (Auto,Auto,*, clipped to the column): the favorite
// star (FontSize 12, Margin 6,0,6,0) when `favorite`, the file glyph
// (13, `glyph_left` px in, 7 after), the name with 6 px of padding after it.
fn name_cell(ctx: ui::Context, cell: ui::Rect, favorite: bool, glyph_left: f32, glyph: const u8[:], name: const u8[:], color: ui::Color) {
    var x = cell.x;
    if favorite {
        theme::icon_at(ctx, x + 6.0 - 0.5, cell, icons::STAR, theme::hex(0xf59e0b));
        x += 6.0 + 12.0 + 6.0;
    }
    x += glyph_left;
    if x + theme::ICON_BOX <= cell.x + cell.w { theme::icon_at(ctx, x, cell, glyph, theme::pal.file_glyph); }
    x += theme::ICON_BOX + 7.0;
    padded_cell(ctx, ui::rect(x, cell.y, cell.x + cell.w - x, cell.h), 0.0, 6.0, name, theme::fonts.text, color, false);
}

// A TextBlock with no trimming: the whole text, which runs past its
// padding when the column is narrower (the header clips it at its edge).
fn overflowing_text(ctx: ui::Context, cell: ui::Rect, left: f32, right: f32, text: const u8[:], f: ui::Font, color: ui::Color, align_right: bool) {
    let tw = ui::text_width(f, text);
    let x = if align_right { max(cell.x + left, cell.x + cell.w - right - tw) } else { cell.x + left };
    theme::text_at(ctx, x, cell, text, f, color);
}

let ELLIPSIS = "\xe2\x80\xa6";

// The longest prefix of `s` that fits `w` with an ellipsis after it.
fn fitted(f: ui::Font, s: const u8[:], w: f32, out: u8[>..]&) {
    out.clear();
    // The half point of slack keeps text measured to exactly `w` whole.
    if ui::text_width(f, s) <= w + 0.5 { out.append(s); return; }
    let ew = ui::text_width(f, ELLIPSIS);
    var n = s.len;
    while n > 0 {
        n--;
        while n > 0 && (s[n] & 0xc0) == 0x80 { n--; }
        if ui::text_width(f, s[..n]) + ew <= w { break; }
    }
    out.append(s[..n]);
    out.append(ELLIPSIS);
}

// --- size to fit ---

// UTF-16 code units, as .NET's string.Length counts them.
fn utf16_len(s: const u8[:]) -> i64 {
    var n = 0;
    for b in s {
        if (b & 0xc0) != 0x80 { n += 1; }
        if (b & 0xf8) == 0xf0 { n += 1; }
    }
    return n;
}

// The C# measured fit widths with a 12.5 px TextBlock (11 px mono); ours draws at 12.
let FIT_SCALE: f32 = 12.5 / 12.0;

fn measure(c: const stores::Column&, text: const u8[:], bold: bool) -> f64 {
    if c.mono { return ui::text_width(theme::fonts.mono, text); }
    let f = if bold { theme::fonts.bold } else { theme::fonts.text };
    return ui::text_width(f, text) * FIT_SCALE;
}

// FitWidthToLongest: the text with the most characters among `rows`
// cells of column `c` (TEXT(c, row, out) gives one), measured; then the
// store's rule. No rows, no change.
fn fit<TEXT>(id: i64, c: i64, rows: i64) {
    guard rows > 0 else { return; }
    let col = stores::column_tables[id].cols[c];
    var longest: u8[>..] = [];
    var best = -1;
    var s: u8[>..] = [];
    for k in rows {
        s.clear();
        TEXT(c, k, s);
        if s.len == 0 { continue; }
        let n = utf16_len(s);
        if n > best { best = n; longest.clear(); longest.append(s); }
    }
    let w = stores::fit_width(col, measure(col, col.label, true), measure(col, longest, false), best >= 0);
    stores::column_tables[id].cols[c].width = w;
}

// --- the header ---

// The header over a list, in `r` (its last pixel row the border under it):
// each shown column's label in its width less the 6 px divider, then the
// divider. A sortable column is a Button.header; the result is the sort
// key of the one clicked, or -1. TEXT gives a cell's text for fitting.
fn header<TEXT>(ctx: ui::Context, id: i64, r: ui::Rect, sort_key: i64, sort_desc: bool, rows: i64) -> i64 {
    // The release ending a drag is no click on the header button now under it.
    let quiet = follow_drag(ctx, id) || dragging() || divider_press;
    if !ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) { divider_press = false; }
    ui::fill_rect(ctx, r, 0.0, theme::pal.surface);
    ui::fill_rect(ctx, ui::rect(r.x, r.y + r.h - 1.0, r.w, 1.0), 0.0, theme::pal.border);
    let bar = ui::rect(r.x, r.y, r.w, r.h - 1.0);
    let clip = ui::window_get_content_region(ctx);
    ui::push_scissor(ctx, bar);
    // The rows' width from the last frame, which the scroll bar measured against.
    clamp_scroll(id, if view_w[id] > 0.0 { view_w[id] } else { bar.w });
    let xs = lefts_at(id, bar.x);
    view_w[id] = 0.0;
    let t = stores::column_tables[id];
    var clicked = -1;
    var over_handle = drag_id == id;
    for i in t.n {
        let col = t.cols[i];
        if !col.shown { continue; }
        let w = width(id, i);
        let label = ui::rect(xs[i], bar.y, w - HANDLE_W, bar.h);
        if col.head == stores::HEAD_BUTTON {
            if header_button(ctx, id, label, col, sort_key == col.sort, sort_desc, !quiet && !divider_press) { clicked = col.sort; }
        } else if col.head == stores::HEAD_NUMBER {
            // TextBlock Padding 0,0,8,0, right-aligned, subtle 11 px mono.
            padded_cell(ctx, label, 0.0, 8.0, col.label, theme::fonts.mono, theme::pal.subtle, true);
        } else {
            // SemiBold, Padding 10,6 for a Name column and 6,6 for the rest.
            let left: f32 = if col.key == "Name" { 10.0 } else { 6.0 };
            if col.head_trim { padded_cell(ctx, label, left, 6.0, col.label, theme::fonts.bold, theme::pal.text, col.right); }
            else { overflowing_text(ctx, label, left, 6.0, col.label, theme::fonts.bold, theme::pal.text, col.right); }
        }
        let handle = ui::rect(xs[i] + w - HANDLE_W, bar.y, HANDLE_W, bar.h);
        // Its 1 px RfBorder line, centred, 4 px short of the top and bottom.
        ui::fill_rect(ctx, ui::rect(handle.x + 2.0, bar.y + 4.0, 1.0, bar.h - 8.0), 0.0, theme::pal.border);
        if !quiet && gate::hovering(ctx, handle) {
            over_handle = true;
            theme::show_tip(ctx, RESIZE_TIP);
            if gate::click_down_in(ctx, ui::BUTTON_DOUBLE, handle) || gate::click_in(ctx, ui::BUTTON_DOUBLE, handle) {
                divider_press = true;
                fit(id, i, rows, TEXT);
                stores::save_column_layout();
            } else if gate::pressed(ctx, ui::BUTTON_LEFT) {
                drag_id = id;
                drag_col = i;
                drag_x = ui::input_mouse(ctx).pos.x;
                drag_w = col.width;
            }
        }
    }
    ui::push_scissor(ctx, clip);
    resize_cursor(id, over_handle);
    if gate::hovering(ctx, bar) && (gate::pressed(ctx, ui::BUTTON_RIGHT) || gate::click_in(ctx, ui::BUTTON_RIGHT, bar)) {
        menu_col[id] = column_at(id, ui::input_mouse(ctx).pos.x - (bar.x - scroll_x[id]));
    }
    return clicked;
}

// The column under content x `x` (0 at the first column's left), or -1.
fn column_at(id: i64, x: f32) -> i64 {
    let t = stores::column_tables[id];
    var acc: f32 = 0.0;
    for i in t.n {
        if !t.cols[i].shown { continue; }
        let w = width(id, i);
        if x >= acc && x < acc + w { return i; }
        acc += w;
    }
    return -1;
}

// The divider drag: the column follows the pointer (dragging right widens)
// until the button is let go, and the layout is saved then. True on that frame.
fn follow_drag(ctx: ui::Context, id: i64) -> bool {
    guard drag_id == id else { return false; }
    if !ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) {
        drag_id = -1;
        stores::save_column_layout();
        return true;
    }
    let col = stores::column_tables[id].cols[drag_col];
    let w = drag_w + (ui::input_mouse(ctx).pos.x - drag_x);
    stores::column_tables[id].cols[drag_col].width = stores::clamp_f(w, col.min_w, col.max_w);
    return false;
}

// The SizeWestEast cursor over a divider and through its drag.
fn resize_cursor(id: i64, want: bool) {
    if want && cursor_id != id {
        gfx::set_cursor(gfx::CURSOR_EW_RESIZE);
        cursor_id = id;
    } else if !want && cursor_id == id {
        gfx::set_cursor(gfx::CURSOR_DEFAULT);
        cursor_id = -1;
    }
}

// Button.header: transparent, ListLow under the pointer and BaseMediumLow
// pressed, a 1 px RfBorder edge on its right, the label 6 px in (right
// against the edge for a right-aligned column) with the sort mark after it.
fn header_button(ctx: ui::Context, id: i64, r: ui::Rect, col: const stores::Column&, sorted: bool, desc: bool, live: bool) -> bool {
    let p = theme::press(ctx, r, live);
    if p.down { ui::fill_rect(ctx, r, 0.0, theme::base(theme::BASE_MEDIUM_LOW)); }
    else if p.over { ui::fill_rect(ctx, r, 0.0, theme::base(theme::LIST_LOW)); }
    ui::fill_rect(ctx, ui::rect(r.x + r.w - 1.0, r.y, 1.0, r.h), 0.0, theme::pal.border);
    let f = theme::fonts.text;
    // The station playlist writes " ▲" / " ▼" after its label; the Explorer
    // two spaces and a small ▴ / ▾, drawn here as the font has no such glyph.
    let big_mark = id == stores::COLS_RADIO_TRACKS;
    var label: u8[>..] = [];
    label.append(col.label);
    if sorted && big_mark { label.append(if desc { " \xe2\x96\xbc" } else { " \xe2\x96\xb2" }); }
    let mark_w: f32 = if sorted && !big_mark { ui::text_width(f, "  ") + 7.0 } else { 0.0 };
    var s: u8[>..] = [];
    fitted(f, label, max(0.0, r.w - 13.0 - mark_w), s);
    let lw = ui::text_width(f, s);
    let lx = if col.right { r.x + r.w - 7.0 - mark_w - lw } else { r.x + 6.0 };
    theme::text_at(ctx, lx, r, s, f, theme::pal.text);
    if sorted && !big_mark {
        let tx = lx + lw + ui::text_width(f, "  ");
        let ty = r.y + r.h * 0.5;
        if desc { ui::fill_triangle(ctx, tx, ty - 2.0, tx + 7.0, ty - 2.0, tx + 3.5, ty + 2.5, theme::pal.text); }
        else { ui::fill_triangle(ctx, tx, ty + 2.5, tx + 7.0, ty + 2.5, tx + 3.5, ty - 2.0, theme::pal.text); }
    }
    return p.click;
}

// The header's ContextMenu, opened by a right-click in `r`: Size "<column>"
// to Fit (only over a column), Size All Columns to Fit, and a check item
// per column that can be hidden. Call it after the list, as the other
// context menus are.
fn header_menu<TEXT>(ctx: ui::Context, id: i64, r: ui::Rect, rows: i64) {
    let t = stores::column_tables[id];
    let at = menu_col[id];
    var fit_one: u8[>..] = [];
    if at >= 0 { fit_one.append(str("Size \"", t.cols[at].label, "\" to Fit")); }
    let f = theme::fonts.menu;
    var label_w = max(ui::text_width(f, fit_one), ui::text_width(f, "Size All Columns to Fit"));
    var items = if at >= 0 { 2 } else { 1 };
    for i in t.n {
        if t.cols[i].hideable { label_w = max(label_w, ui::text_width(f, t.cols[i].label)); items++; }
    }
    let size = float2 { theme::menu_w(label_w, 0.0, true, false), theme::menu_h(items * theme::CONTEXT_ITEM_H + theme::MENU_SEPARATOR_H) };
    guard theme::context_menu(ctx, size, r, false) else { return; }
    var changed = false;
    if at >= 0 && theme::menu_item(ctx, fit_one, "", true) {
        fit(id, at, rows, TEXT);
        changed = true;
    }
    if theme::menu_item(ctx, "Size All Columns to Fit", "", true) {
        for i in t.n { if t.cols[i].shown { fit(id, i, rows, TEXT); } }
        changed = true;
    }
    theme::menu_separator(ctx);
    for i in t.n {
        let col = t.cols[i];
        if col.hideable && theme::menu_check(ctx, col.label, col.shown) {
            stores::column_tables[id].cols[i].shown = !col.shown;
            changed = true;
        }
    }
    theme::context_menu_end(ctx);
    if changed { stores::save_column_layout(); }
}

// --- sideways scrolling ---

let BAR_H: f32 = 12.0;

// After the list in `list`: keeps the sideways scroll in range and, while
// the columns are wider than the rows, draws the scroll bar over the
// list's bottom edge (Fluent's overlay bar: thin, wider under the pointer)
// and follows its thumb, a click on its track and a sideways wheel.
fn hscroll(ctx: ui::Context, id: i64, list: ui::Rect) {
    let view = if view_w[id] > 0.0 { view_w[id] } else { list.w };
    let content = stores::table_width(stores::column_tables[id]) as! f32;
    let most = clamp_scroll(id, view);
    if most <= 0.0 {
        if bar_id == id { bar_id = -1; }
        return;
    }
    let track = ui::rect(list.x, list.y + list.h - BAR_H, view, BAR_H);
    let thumb_w = max(24.0, view * view / content);
    let travel = view - thumb_w;
    let thumb_x = track.x + travel * scroll_x[id] / most;
    let thumb = ui::rect(thumb_x, track.y, thumb_w, BAR_H);
    let mouse = ui::input_mouse(ctx);
    if bar_id == id {
        if ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) && travel > 0.0 {
            scroll_x[id] = clamp(bar_scroll + (mouse.pos.x - bar_x) * most / travel, 0.0, most);
        } else {
            bar_id = -1;
        }
    } else if drag_id < 0 && gate::hovering(ctx, track) && gate::pressed(ctx, ui::BUTTON_LEFT) {
        if gate::hovering(ctx, thumb) {
            bar_id = id;
            bar_x = mouse.pos.x;
            bar_scroll = scroll_x[id];
        } else {
            // A click on the track pages by the view's width toward it.
            let step = if mouse.pos.x < thumb.x { -view } else { view };
            scroll_x[id] = clamp(scroll_x[id] + step, 0.0, most);
        }
    }
    if mouse.scroll_delta.x != 0.0 && gate::hovering(ctx, list) {
        scroll_x[id] = clamp(scroll_x[id] - mouse.scroll_delta.x * 40.0, 0.0, most);
    }
    let wide = bar_id == id || gate::hovering(ctx, track);
    let h: f32 = if wide { 6.0 } else { 3.0 };
    let shown_x = track.x + travel * scroll_x[id] / most;
    if wide { ui::fill_rect(ctx, track, 0.0, theme::with_alpha(theme::pal.chrome, 0xe0)); }
    ui::fill_rect(ctx, ui::rect(shown_x, track.y + BAR_H - 3.0 - h, thumb_w, h), h * 0.5, theme::base(if wide { theme::BASE_MEDIUM } else { theme::BASE_MEDIUM_LOW }));
}
