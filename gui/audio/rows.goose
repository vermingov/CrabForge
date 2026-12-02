// The "details" list rows the audio and radio views draw: one widget per
// row, painted by hand so a row can carry a tag color and columns, and its
// clicks read from the input (select, Ctrl/Shift extend, double-click,
// right-click for the context menu).

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
namespace audioplay;

// The C#'s metrics: Fluent's Compact density, Window FontSize 12.
// ListBox.details rows: ListBoxItem MinHeight 22, cells with Padding 6,0.
let ROW_H: f32 = 22.0;
let CELL_PAD: f32 = 6.0;
// The group lists' rows: Grid Margin 6,3 around the line of a 13 px icon,
// 24 px apart in the C#. The preview's tracks: StackPanel Margin 4,2 in a
// ListBoxItem padded 4,2, 26 px apart.
let GROUP_ROW_H: f32 = 24.0;
let TRACK_ROW_H: f32 = 26.0;
// A TextBlock.icon's advance: Segoe Fluent Icons is square, FontSize 13
// (the favorite star is 12). Icons sit in that slot, text after it.
let ICON_W: f32 = 13.0;
let STAR_W: f32 = 12.0;
let AMBER: u32 = 0xf59e0b;

struct RowHit { clicked: bool, double: bool, right: bool }

// MainWindow's ActivePaneBrush: the side of the page that has the keys
// while the audio preview is open.
let FOCUS_BAR_COLOR: u32 = 0x3b82f6;

fn color_of(v: u32, a: i64) -> ui::Color { ui::rgba((v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff, a) }

// "#RRGGBB" or "#AARRGGBB" (Avalonia's Color.Parse forms the stores keep).
fn parse_hex_color(text: const u8[:]) -> u32, bool {
    guard text.len > 1 && text[0] == '#' else { return 0, false; }
    let v, ok = parse_int(text[1..], 16);
    guard ok && (text.len == 7 || text.len == 9) else { return 0, false; }
    return ((v as! u64) & 0xffffff) as u32, true;
}

// The text cut to `w` points, with an ellipsis when it had to be cut.
fn fit(out: u8[>..]&, font: ui::Font, text: const u8[:], w: f32) {
    // The half point of slack keeps text measured to exactly `w` whole.
    if ui::text_width(font, text) <= w + 0.5 { out.append(text); return; }
    let dots = "\xe2\x80\xa6";
    var n = text.len;
    while n > 0 {
        n--;
        while n > 0 && (text[n] & 0xc0) == 0x80 { n--; }
        if ui::text_width(font, text[..n]) + ui::text_width(font, dots) <= w { break; }
    }
    out.append(text[..n]);
    out.append(dots);
}

// The C#'s RfMono and SemiBold, once main has loaded theme::fonts.
fn mono(ctx: ui::Context) -> ui::Font { if theme::fonts.mono.id != 0 { theme::fonts.mono } else { ui::font(ctx) } }
fn bold(ctx: ui::Context) -> ui::Font { if theme::fonts.bold.id != 0 { theme::fonts.bold } else { ui::font(ctx) } }
// FontSize="11" text that is not monospace.
fn small(ctx: ui::Context) -> ui::Font { if theme::fonts.small.id != 0 { theme::fonts.small } else { ui::font(ctx) } }

fn cell(ctx: ui::Context, r: ui::Rect, x: f32, w: f32, text: const u8[:], color: ui::Color, right: bool) {
    cell_in(ctx, ui::font(ctx), r, x, w, text, color, right);
}

fn cell_in(ctx: ui::Context, font: ui::Font, r: ui::Rect, x: f32, w: f32, text: const u8[:], color: ui::Color, right: bool) {
    guard w > 2.0 * CELL_PAD else { return; }
    var s: u8[>..] = [];
    fit(s, font, text, w - 2.0 * CELL_PAD);
    let tw = ui::text_width(font, s);
    let tx = if right { x + w - CELL_PAD - tw } else { x + CELL_PAD };
    text_at(ctx, font, tx, centred_top(r.y, r.h, font), s, color);
}

// Avalonia's layout rounding: to the nearest pixel, halves to the even one.
fn round_even(v: f32) -> f32 {
    let f = floor(v);
    if v - f != 0.5 { return floor(v + 0.5); }
    return if floor(f * 0.5) * 2.0 == f { f } else { f + 1.0 };
}

// A TextBlock's height: its font's line, rounded up to whole pixels.
fn line_box(font: ui::Font) -> f32 { ceil(ui::info(font).height - 0.01) }

// The top of a text line centred in `y`..`y + h`, as VerticalAlignment
// Center places it.
fn centred_top(y: f32, h: f32, font: ui::Font) -> f32 { y + round_even((h - line_box(font)) * 0.5) }

// One line of text with its line box's top-left at (x, y).
fn text_at(ctx: ui::Context, font: ui::Font, x: f32, y: f32, text: const u8[:], color: ui::Color) {
    // On whole pixels, where the glyphs were baked (theme::snap).
    ui::draw_text(ctx, ui::rect(theme::snap(ctx, x), theme::snap(ctx, y), ui::text_width(font, text) + 1.0, line_box(font)), text, font,
                  ui::rgba(0, 0, 0, 0), color);
}

// A glyph centred in a slot `w` wide starting at x: icons are drawn from the
// text font, whose advance is not the C#'s.
fn icon_at(ctx: ui::Context, x: f32, w: f32, r: ui::Rect, glyph: const u8[:], color: ui::Color) {
    let font = ui::font(ctx);
    text_at(ctx, font, x + round_even((w - ui::text_width(font, glyph)) * 0.5), centred_top(r.y, r.h, font), glyph, color);
}

fn dark_theme() -> bool { theme::pal.surface.r < 128 }

// Fluent's ListBoxItem backgrounds: the system accent at 60% selected and
// 80% selected under the pointer (40% and 60% in the light theme), the base
// colour at 10% under the pointer.
fn row_fill(selected: bool, hovered: bool) -> ui::Color {
    let dark = dark_theme();
    if selected {
        let a = if hovered { if dark { 204 } else { 153 } } else { if dark { 153 } else { 102 } };
        return theme::sys_accent(a);
    }
    return if dark { ui::rgba(255, 255, 255, 25) } else { ui::rgba(0, 0, 0, 25) };
}

// Takes a full-width row: its state and rectangle.
fn row(ctx: ui::Context) -> i64, ui::Rect {
    ui::layout_row_dynamic(ctx, ROW_H, 1);
    return ui::widget(ctx);
}

// The row's background: selection, hover, and its tag color (the C#
// TagRowBrush at 0x2E alpha, and the 3 px TagAccentBrush bar).
fn paint_row(ctx: ui::Context, state: i64, r: ui::Rect, selected: bool, tag: u32, has_tag: bool) {
    let hovered = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    if selected || hovered { ui::fill_rect(ctx, r, 0.0, row_fill(selected, hovered)); }
    if has_tag {
        ui::fill_rect(ctx, r, 0.0, color_of(tag, 0x2e));
        ui::fill_rect(ctx, ui::rect(r.x, r.y, 3.0, r.h), 0.0, color_of(tag, 255));
    }
}

// A details list over `bounds` (already placed): its rows ROW_H apart,
// with no scroll bar while they all fit, so they span the whole width as
// the C#'s do under its overlay scroll bar.
fn list_begin(ctx: ui::Context, id: const u8[:], bounds: ui::Rect, count: i64) -> ui::ListView, bool {
    return list_begin_rows(ctx, id, bounds, count, ROW_H);
}

fn list_begin_rows(ctx: ui::Context, id: const u8[:], bounds: ui::Rect, count: i64, row_h: f32) -> ui::ListView, bool {
    let fits = count * row_h <= bounds.h;
    return ui::list_view_begin(ctx, id, if fits { ui::WINDOW_NO_SCROLLBAR } else { 0 }, row_h as! i64, count);
}

fn hit(ctx: ui::Context, state: i64, r: ui::Rect) -> RowHit {
    guard state == ui::WIDGET_VALID else { return RowHit { clicked: false, double: false, right: false }; }
    return RowHit {
        clicked: gate::click_in(ctx, ui::BUTTON_LEFT, r),
        double: gate::click_in(ctx, ui::BUTTON_DOUBLE, r),
        right: gate::click_in(ctx, ui::BUTTON_RIGHT, r),
    };
}

// A press of either button in `area`: the C#'s PointerPressed on a whole
// list or pane, scroll bar and empty space included.
fn pressed_in(ctx: ui::Context, area: ui::Rect) -> bool {
    gate::click_down_in(ctx, ui::BUTTON_LEFT, area) || gate::click_down_in(ctx, ui::BUTTON_RIGHT, area)
}

// The 2 px focus bar (the C# *FocusBar borders) along the top of `r`.
fn focus_bar(ctx: ui::Context, r: ui::Rect) {
    ui::fill_rect(ctx, ui::rect(r.x, r.y, r.w, 2.0), 0.0, color_of(FOCUS_BAR_COLOR, 255));
}

// ListBox.ScrollIntoView: list view `id`, `area_h` high, scrolls just enough
// to show row `index`. Called before the list view begins.
fn scroll_into_view(ctx: ui::Context, id: const u8[:], area_h: f32, index: i64) {
    guard index >= 0 else { return; }
    let pitch = ROW_H + ui::style(ctx).window.spacing.y;
    let s = ui::group_get_scroll(ctx, id);
    let top = index * pitch;
    let view_h = area_h - 8.0;
    // Scroll offsets are whole units; the fraction of a pixel is dropped.
    if top < s.y { ui::group_set_scroll(ctx, id, 0, top as! i64); }
    else if top + pitch > s.y + view_h { ui::group_set_scroll(ctx, id, 0, max(0.0, top + pitch - view_h) as! i64); }
}

// One-line strip in the chrome color with a bottom border, for tool rows.
fn strip(ctx: ui::Context, r: ui::Rect) {
    ui::fill_rect(ctx, r, 0.0, theme::pal.chrome);
    ui::fill_rect(ctx, ui::rect(r.x, r.y + r.h - 1.0, r.w, 1.0), 0.0, theme::pal.border);
}

fn ctrl_down() -> bool { gfx::key_down("Left Ctrl") || gfx::key_down("Right Ctrl") }
fn shift_down() -> bool { gfx::key_down("Left Shift") || gfx::key_down("Right Shift") }

// Multi-selection over a list of `n` rows: `marks[i]` says whether row i is
// selected, `anchor` is the row a Shift-click extends from, and the result
// the row that is now the current one.
fn click_select(marks: bool[>..]&, anchor: i64&, i: i64, right: bool) -> i64 {
    if right {
        if !marks[i] { for &m in marks { m = false; } marks[i] = true; anchor = i; }
        return i;
    }
    if ctrl_down() {
        marks[i] = !marks[i];
        anchor = i;
        return i;
    }
    if shift_down() && anchor >= 0 && anchor < marks.len {
        for &m in marks { m = false; }
        let lo = min(anchor, i);
        let hi = max(anchor, i);
        for k in lo..hi + 1 { marks[k] = true; }
        return i;
    }
    for &m in marks { m = false; }
    marks[i] = true;
    anchor = i;
    return i;
}

// A flat glyph button in the next widget slot (the C# "tool" buttons).
fn icon_button(ctx: ui::Context, glyph: const u8[:], color: ui::Color, tip: const u8[:]) -> bool {
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    let live = state == ui::WIDGET_VALID;
    let over = live && gate::hovering(ctx, r);
    if over {
        ui::fill_rect(ctx, r, 3.0, theme::pal.hover);
        if tip.len > 0 { theme::show_tip(ctx, tip); }
    }
    let font = ui::font(ctx);
    let tw = ui::text_width(font, glyph);
    ui::draw_text(ctx, ui::rect(theme::snap(ctx, r.x + (r.w - tw) * 0.5), theme::snap(ctx, r.y), tw + 1.0, r.h), glyph, font, ui::rgba(0, 0, 0, 0), color);
    return live && gate::click_in(ctx, ui::BUTTON_LEFT, r);
}

// A text label in the next widget slot, cut to fit with an ellipsis.
fn fitted_label(ctx: ui::Context, text: const u8[:], color: ui::Color, right: bool) {
    fitted_label_in(ctx, ui::font(ctx), text, color, right);
}

fn fitted_label_in(ctx: ui::Context, font: ui::Font, text: const u8[:], color: ui::Color, right: bool) {
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    cell_in(ctx, font, r, r.x - CELL_PAD, r.w + 2.0 * CELL_PAD, text, color, right);
}
