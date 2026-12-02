// The dialogs are modal windows over everything else, one open at a time,
// as the C# dialogs were: drawn last each frame, they cover their place at
// the gate's DIALOG layer and make it modal, and the main window and the
// viewer are begun taking no input while one is open (app.goose). Each
// dialog file draws its own; a dialog that answers its opener leaves the
// answer in its namespace for the opener to take.
//
// They are laid out as their axaml was: a window as wide as its Width,
// as high as its content (SizeToContent) or its Height, and inside it a
// StackPanel of rows with the C#'s margins and spacing (Stack below).

import std;
import vec;
import gfx;
import ui;
import gui.theme;
import gui.gate;
namespace dialogs;

let NONE = 0;
let FAVORITE = 1;
let KEYBINDINGS = 2;
let PRESETS = 3;
let TAG_PACK = 4;
let CHANGELOG = 5;
let INDEX_PROMPT = 6;
let OPEN_FOLDER = 7;

var active: i64 = 0;
// The first frame a dialog draws, so it can focus its text field.
var fresh = false;
// The dialog was just opened: its window goes to its starting place.
var placing = false;
// Its first layout is still to come: once it knows its height, it is centred again.
var centring = false;

fn open(which: i64) {
    active = which;
    fresh = true;
    placing = true;
    centring = true;
}

// The dialog stops being drawn; its window goes with the next frame.
fn close(ctx: ui::Context) { active = NONE; }

fn is_open() -> bool { active != NONE }

// The layer to go back to when the dialog ends.
var outer_layer: i64 = 0;
// A window name per dialog: one dialog closing as another opens in the
// next frame must not hand its window, and so its size, to the other.
var window_name: u8[..40];
// Each dialog's content height as last laid out, and this frame's.
var fit_h: f32[16] = [0.0; 16];
var laid_h: f32 = 0.0;
var sizing = false;
var screen = float2 { 0.0, 0.0 };

// The frame round a window's inside: Nuklear's border, and its title bar
// where the C#'s windows had the system's.
fn window_frame(ctx: ui::Context) -> float2 {
    let st = ui::style(ctx);
    let b = st.window.border;
    let head = ui::info(ui::font(ctx)).height + 2.0 * (st.window.header.padding.y + st.window.header.label_padding.y);
    return float2 { 2.0 * b, 2.0 * b + head };
}

// A window `inside` big, centred on the screen (`w` by `h`, ui units) as
// WindowStartupLocation CenterOwner put it over the main window.
fn centred(ctx: ui::Context, w: f32, h: f32, inside: float2) -> ui::Rect {
    let f = window_frame(ctx);
    let ow = min(w, inside.x + f.x);
    let oh = min(h, inside.y + f.y);
    return ui::rect(max(0.0, (w - ow) * 0.5), max(0.0, (h - oh) * 0.5), ow, oh);
}

// Begins the active dialog's window, `dw` wide inside and as high as its
// content (SizeToContent: `dh` until it has been laid out once); it can be
// moved by its title, as a window. end() follows whether it opened or not.
fn begin(ctx: ui::Context, title: const u8[:], w: f32, h: f32, dw: f32, dh: f32) -> bool {
    sizing = true;
    return open_window(ctx, title, w, h, dw, if fit_h[active] > 0.0 { fit_h[active] } else { dh });
}

// A dialog with a fixed Width and Height inside.
fn begin_fixed(ctx: ui::Context, title: const u8[:], w: f32, h: f32, dw: f32, dh: f32) -> bool {
    sizing = false;
    return open_window(ctx, title, w, h, dw, dh);
}

fn open_window(ctx: ui::Context, title: const u8[:], w: f32, h: f32, dw: f32, dh: f32) -> bool {
    screen = float2 { w, h };
    laid_h = 0.0;
    outer_layer = gate::enter(gate::DIALOG);
    gate::modal();
    window_name.clear();
    format(window_name, "crabforge-dialog-", active);
    let place = centred(ctx, w, h, float2 { dw, dh });
    if placing { ui::window_set_bounds(ctx, window_name, place); placing = false; }
    return begin_window(ctx, window_name, title, place, 0);
}

// A dialog's window, `name` at `place` (where it starts), with `flags`
// besides a title, a border and moving: its rows meet edge to edge, as the
// Stack's margins and spacing want; end_window() follows either way.
fn begin_window(ctx: ui::Context, name: const u8[:], title: const u8[:], place: ui::Rect, flags: i64) -> bool {
    var st = ui::style(ctx);
    st.window.padding = float2 { 0.0, 0.0 };
    st.window.spacing = float2 { 0.0, 0.0 };
    ui::push_style(ctx, st);
    let all = flags | ui::WINDOW_TITLE | ui::WINDOW_BORDER | ui::WINDOW_MOVABLE | ui::WINDOW_NO_SCROLLBAR;
    let open = ui::begin_titled(ctx, name, title, place, all);
    if open {
        ui::window_set_focus(ctx, name);
        gate::cover(ui::window_get_bounds(ctx));
    }
    return open;
}

fn end_window(ctx: ui::Context) {
    ui::end(ctx);
    ui::pop_style(ctx);
}

// After a window sized to its content ended, its height for `laid` inside:
// centred again on the screen `scr` when `recentre`, else growing from its
// top as the C#'s did.
fn fit_window(ctx: ui::Context, name: const u8[:], b: ui::Rect, laid: f32, recentre: bool, scr: float2) {
    let f = window_frame(ctx);
    let want = laid + f.y;
    guard abs(b.h - want) > 0.5 else { return; }
    let y = if recentre { centred(ctx, scr.x, scr.y, float2 { b.w - f.x, laid }).y } else { b.y };
    ui::window_set_bounds(ctx, name, ui::rect(b.x, y, b.w, want));
}

// Ends the dialog's window; a dialog sized to its content takes the height
// it was laid out at, centred again after its first layout.
fn end(ctx: ui::Context) {
    fresh = false;
    let fit = sizing && laid_h > 0.0 && active != NONE;
    let b = ui::window_get_bounds(ctx);
    end_window(ctx);
    gate::leave(outer_layer);
    guard fit else { return; }
    fit_window(ctx, window_name, b, laid_h, centring, screen);
    fit_h[active] = laid_h;
    centring = false;
}

// A dialog whose window did not open: ended, and no longer active.
fn end_closed(ctx: ui::Context) {
    active = NONE;
    end(ctx);
}

// A dialog's Escape and Enter, unless a drop-down open over it (a higher
// layer last frame) takes them: Escape then closes only the drop-down.
fn escape() -> bool { gfx::key_pressed("Escape") && !gate::keys_blocked() }
fn enter() -> bool { (gfx::key_pressed("Return") || gfx::key_pressed("Keypad Enter")) && !gate::keys_blocked() }

// --- the StackPanel ---

// A column of rows down a dialog, `x` from its left and `w` wide, `spacing`
// between its rows; `y` is how far down it has come. A row's items go
// where at() puts them, relative to the column's left edge.
struct Stack { x: f32, w: f32, spacing: f32, y: f32, first: bool }

// A blank row `h` high.
fn gap(ctx: ui::Context, h: f32) {
    guard h > 0.0 else { return; }
    ui::layout_row_dynamic(ctx, h, 1);
    ui::spacer(ctx);
}

// The window's StackPanel: Margin (or Border Padding) `mx`,`my`, `w` the
// window's inside width.
fn stack(ctx: ui::Context, mx: f32, my: f32, w: f32, spacing: f32) -> Stack {
    gap(ctx, my);
    return Stack { x: mx, w: w - 2.0 * mx, spacing: spacing, y: my, first: true };
}

// The next row, `h` high, `extra` lower than the spacing puts it (a
// Margin's top); its items follow with at(), then row_end().
fn row(ctx: ui::Context, s: Stack&, h: f32, extra: f32 = 0.0) {
    let g = (if s.first { 0.0 } else { s.spacing }) + extra;
    gap(ctx, g);
    s.y += g + h;
    s.first = false;
    ui::layout_space_begin(ctx, ui::STATIC, h, 16);
}

fn at(ctx: ui::Context, s: const Stack&, x: f32, y: f32, w: f32, h: f32) {
    ui::layout_space_push(ctx, ui::rect(s.x + x, y, w, h));
}

fn row_end(ctx: ui::Context) { ui::layout_space_end(ctx); }

// The stack is done, `my` above the window's bottom: the content height.
fn stack_end(s: const Stack&, my: f32) { laid_h = s.y + my; }

// --- text ---

let LINE_H: f32 = 0.0;        // a line as high as its font's (no LineHeight)
let RED: u32 = 0xef4444;      // the C#'s error text, #FFEF4444

fn line_h(f: ui::Font, lh: f32) -> f32 { if lh > 0.0 { lh } else { ui::info(f).height } }

// A TextBlock's height in a layout: Avalonia rounds a text's measured
// height up to whole pixels (a 12 px Inter line, 14.52, takes 15).
fn text_h(f: ui::Font) -> f32 { ceil(ui::info(f).height) }

// A TextBlock in the next place, its text at the top (cut with an ellipsis
// to the place's width, as TextTrimming did where it was set).
fn text(ctx: ui::Context, t: const u8[:], f: ui::Font, color: ui::Color) {
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID && t.len > 0 else { return; }
    var s: u8[>..] = [];
    fit_text(s, f, t, r.w);
    ui::draw_text(ctx, ui::rect(theme::snap(ctx, r.x), theme::snap(ctx, r.y), r.w + 2.0, ui::info(f).height), s, f, theme::CLEAR, color);
}

// `t` cut with "..." to fit `w`.
fn fit_text(out: u8[>..]&, f: ui::Font, t: const u8[:], w: f32) {
    if ui::text_width(f, t) <= w + 0.5 { out.append(t); return; }
    var n = t.len;
    while n > 0 {
        n--;
        while n > 0 && (t[n] & 0xc0) == 0x80 { n--; }
        if ui::text_width(f, t[..n]) + ui::text_width(f, "...") <= w { break; }
    }
    out.append(t[..n]);
    out.append("...");
}

// TextWrapping="Wrap": where each line of `t` ends at width `w`, breaking
// after spaces (a word longer than the line is broken where it must) and
// at each newline; an empty line for each blank one.
fn wrap(f: ui::Font, t: const u8[:], w: f32) -> i64[>..] {
    var ends: i64[>..] = [];
    var start = 0;
    while start <= t.len {
        var nl = start;
        while nl < t.len && t[nl] != '\n' { nl++; }
        // The paragraph t[start..nl], into lines.
        var at = start;
        loop {
            var end = nl;
            if ui::text_width(f, t[at..nl]) > w {
                // The first character that no longer fits, by bisection over
                // the character ends (a longer prefix is never narrower):
                // measuring every prefix made wrapping quadratic per line.
                var ends_at: i64[>..] = [];
                var j = at;
                while j < nl {
                    j++;
                    while j < nl && (t[j] & 0xc0) == 0x80 { j++; }
                    ends_at.push(j);
                }
                var lo = 0;
                var hi = ends_at.len - 1;
                while lo < hi {
                    let mid = (lo + hi) / 2;
                    if ui::text_width(f, t[at..ends_at[mid]]) > w { hi = mid; } else { lo = mid + 1; }
                }
                let i = if lo == 0 { at } else { ends_at[lo - 1] };
                var last_space = -1;
                for p in at..i { if t[p] == ' ' { last_space = p + 1; } }
                end = if last_space > at { last_space } else { max(i, at + 1) };
            }
            ends.push(end);
            at = end;
            while at < nl && t[at] == ' ' { at++; }
            if at >= nl { break; }
        }
        start = nl + 1;
    }
    return ends;
}

fn wrapped_h(f: ui::Font, t: const u8[:], w: f32, lh: f32) -> f32 { ceil(wrap(f, t, w).len * line_h(f, lh)) }

// The wrapped text in the next place, `lh` apart (LineHeight; the extra
// space goes above each line, as Avalonia put it).
fn wrapped(ctx: ui::Context, t: const u8[:], f: ui::Font, color: ui::Color, lh: f32) {
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    let fh = ui::info(f).height;
    let step = line_h(f, lh);
    var y = r.y + step - fh;
    var at = 0;
    for end in wrap(f, t, r.w) {
        var a = at;
        while a < end && t[a] == '\n' { a++; }
        var e = end;
        while e > a && t[e - 1] == ' ' { e--; }
        if e > a { ui::draw_text(ctx, ui::rect(theme::snap(ctx, r.x), theme::snap(ctx, y), r.w + 2.0, fh), t[a..e], f, theme::CLEAR, color); }
        y += step;
        at = end;
        while at < t.len && (t[at] == ' ' || t[at] == '\n') { at++; if t[at - 1] == '\n' { break; } }
    }
}

// --- controls ---

// A Border card (Background, 1 px RfBorder, CornerRadius) in the next place.
fn card(ctx: ui::Context, fill: ui::Color, radius: f32) {
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    theme::edged(ctx, r, radius, fill, theme::pal.border);
}

// A ListBox's 1 px RfBorder edge round the next place, drawn after its rows.
fn outline(ctx: ui::Context) {
    let state, r = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    theme::edged(ctx, r, 0.0, theme::CLEAR, theme::pal.border);
}

// Button.dialog's width for `label` (at least 84).
fn dialog_w(label: const u8[:]) -> f32 { theme::button_w(theme::DIALOG, "", label) }

// Classes="accent dialog": the system accent with white text, darker under
// the pointer and pressed, as Fluent's accent button.
fn accent_button(ctx: ui::Context, label: const u8[:]) -> bool {
    let state, slot = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return false; }
    let k = theme::DIALOG;
    let r = theme::place(slot, k);
    let p = theme::press(ctx, r, state == ui::WIDGET_VALID);
    let fill = theme::hex(if p.down { theme::SYSTEM_ACCENT_DARK2 } else if p.over { theme::SYSTEM_ACCENT_DARK1 } else { theme::SYSTEM_ACCENT });
    theme::face(ctx, r, k, "", label, fill, theme::CLEAR, theme::WHITE, true);
    return p.click;
}

// A dialog's button row at the right of the stack (Spacing 8), the last
// the accent one when `accent`; and at its left `left` when given. The
// index clicked, 100 for the left one, or -1.
fn button_row(ctx: ui::Context, s: Stack&, extra: f32, left: const u8[:], labels: const u8[:][:], accent: bool) -> i64 {
    let h = theme::DIALOG.h;
    row(ctx, s, h, extra);
    var clicked = -1;
    if left.len > 0 {
        at(ctx, s, 0.0, 0.0, dialog_w(left), h);
        if theme::dialog_button(ctx, left, true) { clicked = 100; }
    }
    var x = s.w;
    for l, i in labels { x -= dialog_w(l) + (if i > 0 { 8.0 } else { 0.0 }); }
    for l, i in labels {
        let bw = dialog_w(l);
        at(ctx, s, x, 0.0, bw, h);
        let hit = if accent && i == labels.len - 1 { accent_button(ctx, l) } else { theme::dialog_button(ctx, l, true) };
        if hit { clicked = i; }
        x += bw + 8.0;
    }
    row_end(ctx);
    return clicked;
}

// A Fluent TextBox (24 high, Compact) in the next place; the first frame
// its dialog shows, it has the keys with its text selected (SelectAll).
fn field(ctx: ui::Context, t: u8[..256]&, placeholder: const u8[:]) -> i64 {
    return theme::field(ctx, t, placeholder, fresh, ui::EDIT_FIELD | ui::EDIT_SIG_ENTER);
}

fn committed(state: i64) -> bool { (state & ui::EDIT_COMMITTED) != 0 }

// A 10 by 10 square of the color (CornerRadius 2) centred down the next place; nothing for no color.
fn swatch_dot(ctx: ui::Context, hex: const u8[:]) {
    let state, r = ui::widget(ctx);
    if hex.len == 0 || state == ui::WIDGET_INVALID { return; }
    ui::fill_rect(ctx, ui::rect(r.x, r.y + (r.h - 10.0) * 0.5, 10.0, 10.0), 2.0, ui::rgb_hex(hex));
}

// A row of one TextBlock, as high as its font's line.
fn text_row(ctx: ui::Context, s: Stack&, t: const u8[:], f: ui::Font, color: ui::Color, extra: f32 = 0.0) {
    let h = text_h(f);
    row(ctx, s, h, extra);
    at(ctx, s, 0.0, 0.0, s.w, h);
    text(ctx, t, f, color);
    row_end(ctx);
}

// A row of wrapped text, `lh` apart (LINE_H: the font's own line).
fn wrapped_row(ctx: ui::Context, s: Stack&, t: const u8[:], f: ui::Font, color: ui::Color, lh: f32) {
    let h = wrapped_h(f, t, s.w, lh);
    row(ctx, s, h);
    at(ctx, s, 0.0, 0.0, s.w, h);
    wrapped(ctx, t, f, color, lh);
    row_end(ctx);
}

// A Button with no class: Fluent's, 25 high in Compact, its content centred.
let PLAIN = theme::ButtonKind { h: 25.0, side: 8.0, gap: 5.0, radius: 4.0, edge: 1.0 };

fn plain_button(ctx: ui::Context, label: const u8[:], enabled: bool) -> bool {
    let state, slot = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return false; }
    let r = theme::place(slot, PLAIN);
    let p = theme::press(ctx, r, enabled && state == ui::WIDGET_VALID);
    let fill = theme::base(if !enabled { theme::BASE_LOW } else if p.down { theme::BASE_MEDIUM_LOW }
                           else if p.over { theme::LIST_LOW } else { theme::BASE_LOW });
    theme::face(ctx, r, PLAIN, "", label, fill, theme::CLEAR, if enabled { theme::pal.text } else { theme::base(theme::BASE_MEDIUM_LOW) }, true);
    return p.click;
}

// Fluent's RadioButton in the next place: a 20 px ring in BaseMedium, or
// the accent with a white dot when checked, its label 8 px after it.
fn radio(ctx: ui::Context, label: const u8[:], on: bool) -> bool {
    let state, slot = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return false; }
    let p = theme::press(ctx, slot, state == ui::WIDGET_VALID);
    let b = ui::rect(slot.x, slot.y + (slot.h - 20.0) * 0.5, 20.0, 20.0);
    if on {
        ui::fill_circle(ctx, b, theme::hex(if p.over { theme::SYSTEM_ACCENT_DARK1 } else { theme::SYSTEM_ACCENT }));
        ui::fill_circle(ctx, ui::rect(b.x + 6.0, b.y + 6.0, 8.0, 8.0), theme::WHITE);
    } else {
        ui::stroke_circle(ctx, ui::rect(b.x + 0.5, b.y + 0.5, 19.0, 19.0), 1.0, theme::base(if p.over { 0xff } else { theme::BASE_MEDIUM }));
    }
    theme::text_at(ctx, b.x + 28.0, slot, label, theme::fonts.text, theme::pal.text);
    return p.click;
}

fn radio_w(label: const u8[:]) -> f32 { 28.0 + ui::text_width(theme::fonts.text, label) }

// A ComboBox's items, ComboBoxItem high, and its look: the closed box
// shows the selection as an item does, the swatch (10 px, Spacing 8) first
// when it has one; ui::combo_begin_label draws the box, these its text.
let COMBO_ITEM_H: f32 = 26.0;

fn swatch_text(ctx: ui::Context, r: ui::Rect, x: f32, label: const u8[:], hex: const u8[:]) {
    var tx = x;
    if hex.len > 0 {
        ui::fill_rect(ctx, ui::rect(tx, r.y + (r.h - 10.0) * 0.5, 10.0, 10.0), 2.0, ui::rgb_hex(hex));
        tx += 18.0;
    }
    theme::text_at(ctx, tx, r, label, theme::fonts.text, theme::pal.text);
}

// Opens the drop-down of the ComboBox in the next place, `count` items
// long; between a true and combo_close() come combo_entry()s, and
// combo_face() follows either way. The box is theme::combo_box's: its
// fill, a crisp edge, no Nuklear symbol (combo_face draws the chevron).
// Where the last of these boxes was drawn (a GUI test clicks it).
var last_combo = default<ui::Rect>();

fn combo_open(ctx: ui::Context, count: i64) -> bool, ui::Rect {
    let r = ui::widget_bounds(ctx);
    last_combo = r;
    let hot = gate::hovering(ctx, r);
    ui::fill_rect(ctx, ui::rect(r.x + 1.0, r.y + 1.0, r.w - 2.0, r.h - 2.0), 2.0,
                  theme::alt(if hot { theme::ALT_MEDIUM } else { theme::ALT_MEDIUM_LOW }));
    theme::edged(ctx, r, 3.0, theme::CLEAR, theme::base(if hot { theme::BASE_MEDIUM_HIGH } else { theme::BASE_MEDIUM }));
    var st = ui::style(ctx);
    st.combo.normal = ui::style_item_color(theme::CLEAR);
    st.combo.hover = ui::style_item_color(theme::CLEAR);
    st.combo.active = ui::style_item_color(theme::CLEAR);
    st.combo.border = 0.0;
    st.combo.sym_normal = ui::SYMBOL_NONE;
    st.combo.sym_hover = ui::SYMBOL_NONE;
    st.combo.sym_active = ui::SYMBOL_NONE;
    ui::push_style(ctx, st);
    let open = ui::combo_begin_label(ctx, "", float2 { r.w, count * COMBO_ITEM_H + 8.0 });
    return open, r;
}

fn combo_entry(ctx: ui::Context, label: const u8[:], hex: const u8[:]) -> bool {
    let r = ui::widget_bounds(ctx);
    let hit = ui::combo_item_label(ctx, "", ui::TEXT_LEFT);
    swatch_text(ctx, r, r.x + 11.0, label, hex);
    return hit;
}

fn combo_items_begin(ctx: ui::Context) -> i64 {
    let outer = gate::enter_popup(ctx);
    // Escape closes the drop-down; the dialog under it sees no key this frame.
    if gfx::key_pressed("Escape") { ui::combo_close(ctx); }
    ui::layout_row_dynamic(ctx, COMBO_ITEM_H, 1);
    return outer;
}

fn combo_close(ctx: ui::Context, outer: i64) {
    gate::leave(outer);
    ui::combo_end(ctx);
}

// The closed box's text, after the popup (if open) has ended.
fn combo_face(ctx: ui::Context, r: ui::Rect, label: const u8[:], hex: const u8[:]) {
    ui::pop_style(ctx);
    swatch_text(ctx, r, r.x + 12.0, label, hex);
    let x = r.x + r.w - 22.0;
    let y = r.y + floor(r.h * 0.5) - 3.0;
    let pts: float2[3] = [float2 { x + 0.5, y + 0.5 }, float2 { x + 6.0, y + 6.0 }, float2 { x + 11.5, y + 0.5 }];
    ui::stroke_polyline(ctx, pts, 1.0, theme::base(theme::BASE_MEDIUM_HIGH));
}

// A ScrollViewer: group `id` over `area`, `content_h` of rows in it, with
// Fluent's overlay scroll bar instead of Nuklear's, which would take its
// width from the rows. Call scroll_wheel before the group begins and
// scroll_thumb after it ends.
fn scroll_wheel(ctx: ui::Context, id: const u8[:], area: ui::Rect, content_h: f32) {
    let s = ui::group_get_scroll(ctx, id);
    let room = max(0.0, content_h - area.h);
    var y: f32 = s.y;
    let m = ui::input_mouse(ctx);
    if gate::hovering(ctx, area) && m.scroll_delta.y != 0.0 { y -= m.scroll_delta.y * 48.0; }
    y = clamp(y, 0.0, room);
    if abs(y - s.y) >= 1.0 || (room == 0.0 && s.y != 0) { ui::group_set_scroll(ctx, id, 0, y as! i64); }
}

// The bar at rest: a 2 px thumb near the right edge (#858585, or #7a7a7a
// in the light theme), 16 px in from each end.
fn scroll_thumb(ctx: ui::Context, id: const u8[:], area: ui::Rect, content_h: f32) {
    guard content_h > area.h + 0.5 else { return; }
    let s = ui::group_get_scroll(ctx, id);
    let track = max(16.0, area.h - 32.0);
    let len = max(16.0, track * area.h / content_h);
    let y = area.y + 16.0 + (track - len) * min(1.0, s.y / (content_h - area.h));
    let dark = theme::pal.surface.r < 128;
    ui::fill_rect(ctx, ui::rect(area.x + area.w - 4.0, y, 2.0, len), 0.0, theme::hex(if dark { 0x858585 } else { 0x7a7a7a }));
}
