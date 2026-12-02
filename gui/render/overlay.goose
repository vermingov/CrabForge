// What the 3D pages draw over and beside their view, as MainWindow.axaml
// had it in Fluent's Compact density: the side panel's metrics, search box
// and list rows, the splitter, the stats box, the busy bar, the info bar
// with its help line, and the accent button.

import std;
import vec;
import math;
import gfx;
import ui;
import gui.theme;
import gui.render.speed;
import gui.gate;
namespace render;

let CLEAR = ui::Color { 0, 0, 0, 0 };
let ELLIPSIS = "\xe2\x80\xa6";

// The side panel: 300 wide, its controls 8 in from its edges and 6 apart,
// buttons 25 high, text and combo boxes 24, the list (rows theme::ROW_H
// apart) 8 under the last control, its info line under it; then the
// splitter, 6 wide.
let SIDE_W: f32 = 300.0;
let SPLIT_W: f32 = 6.0;
let MARGIN: f32 = 8.0;
let GAP: f32 = 6.0;
let BUTTON_H: f32 = 25.0;
let BOX_H: f32 = 24.0;
let FOOTER_H: f32 = 23.0;
// Where the original's text sits in a list row (22 high) and in the list's
// info line (23 high), for text_top.
let ROW_BASELINE: f32 = 16.0;
let FOOTER_BASELINE: f32 = 16.0;

fn line_height(f: ui::Font) -> f32 { ceil(ui::info(f).height) }

// `text` cut to `w` with an ellipsis, as TextTrimming="CharacterEllipsis"
// does; whole when it fits. Cut between UTF-8 characters.
fn fit_text(f: ui::Font, text: const u8[:], w: f32) -> u8[>..] {
    var out: u8[>..] = [];
    if ui::text_width(f, text) <= w {
        out.append(text);
        return out;
    }
    let room = w - ui::text_width(f, ELLIPSIS);
    var lo = 0;
    var hi = text.len;
    while lo < hi {
        let mid = (lo + hi + 1) / 2;
        if ui::text_width(f, text[..mid]) <= room { lo = mid; } else { hi = mid - 1; }
    }
    while lo > 0 && lo < text.len && (text[lo] & 0xc0) == 0x80 { lo--; }
    out.append(text[..lo]);
    out.append(ELLIPSIS);
    return out;
}

// Text cut to fit its box, drawn at the box's top.
fn draw_fitted(ctx: ui::Context, r: ui::Rect, text: const u8[:], f: ui::Font, color: ui::Color) {
    ui::draw_text(ctx, ui::rect(theme::snap(ctx, r.x), theme::snap(ctx, r.y), r.w, r.h), fit_text(f, text, r.w), f, CLEAR, color);
}

// The original's stats readout: monospace on a dark box, top left.
fn stats_box(ctx: ui::Context, r: ui::Rect, text: const u8[:]) {
    if text.len == 0 { return; }
    let mono = theme::fonts.mono;
    let h = line_height(mono);
    let box = ui::rect(r.x + 8.0, r.y + 8.0, min(ui::text_width(mono, text) + 16.0, r.w - 16.0), h + 6.0);
    ui::fill_rect(ctx, box, 3.0, ui::rgba(0, 0, 0, 128));
    draw_fitted(ctx, ui::rect(box.x + 8.0, box.y + 3.0, box.w - 16.0, h), text, mono, ui::rgba(255, 255, 255, 224));
}

// The original's indeterminate progress bar, 220 by 4 at the top centre,
// in Fluent's colours: the accent sliding over BaseLow.
fn busy_bar(ctx: ui::Context, r: ui::Rect) {
    let track = ui::rect(r.x + (r.w - 220.0) * 0.5, r.y + 12.0, 220.0, 4.0);
    ui::fill_rect(ctx, track, 2.0, theme::base(theme::BASE_LOW));
    let t = fract(gfx::time() * 0.8) as f32;
    let x0 = track.x + max(0.0, (t * 1.4 - 0.4) * track.w);
    let x1 = track.x + min(track.w, t * 1.4 * track.w);
    if x1 > x0 { ui::fill_rect(ctx, ui::rect(x0, track.y, x1 - x0, track.h), 2.0, theme::hex(theme::SYSTEM_ACCENT)); }
}

// The bottom bar: the scene's info line (12 px) over the controls' help
// (11 px), padded 10 by 5.
fn info_bar(ctx: ui::Context, r: ui::Rect, info: const u8[:], help: const u8[:]) {
    let text = theme::fonts.text;
    let small = theme::fonts.small;
    let ht = line_height(text);
    let hs = line_height(small);
    let h = 5.0 + ht + hs + 5.0;
    let bar = ui::rect(r.x, r.y + r.h - h, r.w, h);
    ui::fill_rect(ctx, bar, 0.0, ui::rgba(0, 0, 0, 153));
    draw_fitted(ctx, ui::rect(bar.x + 10.0, bar.y + 5.0, bar.w - 20.0, ht), info, text, ui::rgb(255, 255, 255));
    draw_fitted(ctx, ui::rect(bar.x + 10.0, bar.y + 5.0 + ht, bar.w - 20.0, hs), help, small, ui::rgba(255, 255, 255, 176));
}

// The original's Classes="accent" button: Fluent's accent, white text.
fn accent_button(ctx: ui::Context, text: const u8[:]) -> bool {
    var b = ui::style(ctx).button;
    let white = ui::rgb(255, 255, 255);
    b.normal = ui::style_item_color(theme::hex(theme::SYSTEM_ACCENT));
    b.hover = ui::style_item_color(theme::hex(theme::SYSTEM_ACCENT_LIGHT1));
    b.active = ui::style_item_color(theme::hex(theme::SYSTEM_ACCENT_DARK1));
    b.border_color = CLEAR;
    b.text_normal = white;
    b.text_hover = white;
    b.text_active = white;
    return ui::button_label_styled(ctx, b, text);
}

// A text box over `text`, `placeholder` shown while it is empty; true when
// the text changed.
fn search_field(ctx: ui::Context, text: u8[..256]&, placeholder: const u8[:]) -> bool {
    let before = text;
    theme::field(ctx, text, placeholder, false, ui::EDIT_FIELD);
    return text != before;
}

// The movement speed as a Fluent ComboBox, as theme::combo_box draws the
// others. One setting for every view.
fn speed_combo(ctx: ui::Context) {
    var i = current_speed();
    if theme::combo_box(ctx, SPEED_LABELS, i, "Movement speed for WASD; Shift goes 4 times faster, Ctrl 4 times slower; in First Person the wheel steps it") { set_speed(i); }
}

// The style a 3D page is drawn in: none of Nuklear's own padding or
// spacing, so the panel, the splitter and the view meet edge to edge and
// the panel places its controls itself; list rows' selectables clear, as
// theme::row_fill paints them.
fn page_style(ctx: ui::Context) -> ui::Style {
    var st = ui::style(ctx);
    st.window.spacing = float2 { 0.0, 0.0 };
    st.window.group_padding = float2 { 0.0, 0.0 };
    let clear = ui::style_item_hide();
    st.selectable.normal = clear;
    st.selectable.hover = clear;
    st.selectable.pressed = clear;
    st.selectable.normal_active = clear;
    st.selectable.hover_active = clear;
    st.selectable.pressed_active = clear;
    st.selectable.padding = float2 { 0.0, 0.0 };
    return st;
}

// The splitter between the panel and the view: a bar in the border colour.
fn splitter(ctx: ui::Context) {
    let state, r = ui::widget(ctx);
    if state != ui::WIDGET_INVALID { ui::fill_rect(ctx, r, 0.0, theme::pal.border); }
}

// The top of text of `f` whose baseline falls `baseline` below a box's top.
fn text_top(f: ui::Font, baseline: f32) -> f32 { baseline - ui::info(f).ascent }

// A row of a details list, `on` when selected, in a theme::list_begin list
// under page_style: the row's fill across the list, the
// icon in the glyph colour, the name cut with an ellipsis and its kind on
// the right, as the original's ListBox.details rows. Picked on a click; a
// double click gives both.
fn list_row(ctx: ui::Context, icon: const u8[:], name: const u8[:], kind: const u8[:], on: bool) -> bool, bool {
    ui::layout_row_dynamic(ctx, theme::ROW_H, 1);
    let r = ui::widget_bounds(ctx);
    theme::row_fill(ctx, r, on, gate::hovering(ctx, r), false);
    var value = on;
    // Nuklear's selectable only for its clicks: a space, as it asserts on an empty label.
    let picked = ui::selectable_label(ctx, " ", ui::TEXT_LEFT, value);
    let twice = gate::click_in(ctx, ui::BUTTON_DOUBLE, r);
    let f = theme::fonts.text;
    let h = line_height(f);
    let y = r.y + text_top(f, ROW_BASELINE);
    let kind_w = ui::text_width(f, kind);
    let kind_x = r.x + r.w - MARGIN - kind_w;
    let name_x = r.x + MARGIN + theme::ICON_BOX + MARGIN;
    theme::icon_at(ctx, r.x + MARGIN, r, icon, theme::pal.glyph);
    draw_fitted(ctx, ui::rect(name_x, y, max(0.0, kind_x - MARGIN - name_x), h), name, f, theme::pal.text);
    ui::draw_text(ctx, ui::rect(theme::snap(ctx, kind_x), theme::snap(ctx, y), kind_w + 1.0, h), kind, f, CLEAR, theme::pal.subtle);
    return picked || twice, twice;
}

// The list's info line under it, 8 in, in the subtle colour.
fn list_footer(ctx: ui::Context, info: const u8[:]) {
    ui::layout_row_dynamic(ctx, FOOTER_H, 1);
    let state, r = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return; }
    let f = theme::fonts.text;
    let y = r.y + text_top(f, FOOTER_BASELINE);
    draw_fitted(ctx, ui::rect(r.x + MARGIN, y, r.w - 2.0 * MARGIN, line_height(f)), info, f, theme::pal.subtle);
}
