// Pieces the Audio and Radio pages draw the same way: a search box with
// its placeholder, the scan header over the group list, group rows, thin
// separators, and column headers laid out from the right as the C#
// DockPanel.Dock="Right" columns are.

import std;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.audio.rows;
import gui.audio.meta_cache;
namespace audioplay;

// Whether the search_box drawn last was being typed in, for its page's
// Down key (the C# search boxes' KeyDown handlers).
var search_typing = false;

// --- exact placement -----------------------------------------------------
// The pages lay out at the C#'s pixels: their groups have none of Nuklear's
// padding, spacing or border, and a layout space over each group places
// every widget at a rectangle given in screen coordinates.

fn flat_begin(ctx: ui::Context) {
    var st = ui::style(ctx);
    st.window.group_padding = float2 { 0.0, 0.0 };
    st.window.spacing = float2 { 0.0, 0.0 };
    st.window.group_border = 0.0;
    st.window.min_row_height_padding = 0.0;
    ui::push_style(ctx, st);
}

fn flat_end(ctx: ui::Context) { ui::pop_style(ctx); }

// A layout space over the current group from its top, `h` high; its
// screen rectangle, for `put`.
fn space_begin(ctx: ui::Context, h: f32) -> ui::Rect {
    ui::layout_space_begin(ctx, ui::STATIC, h, 512);
    return ui::layout_space_bounds(ctx);
}

// The next widget at screen rectangle `r` of the space `o`.
fn put(ctx: ui::Context, o: ui::Rect, r: ui::Rect) { ui::layout_space_push(ctx, ui::rect(r.x - o.x, r.y - o.y, r.w, r.h)); }

// --- the C#'s pieces ------------------------------------------------------

// A GridSplitter between columns: Width="1" in the axaml, 6 px as Fluent draws it.
let SPLITTER: f32 = 6.0;

fn splitter(ctx: ui::Context, r: ui::Rect) { ui::fill_rect(ctx, r, 0.0, theme::pal.border); }

// A 1 px line, the C#'s Border edges.
fn hline(ctx: ui::Context, x: f32, y: f32, w: f32) { ui::fill_rect(ctx, ui::rect(x, y, w, 1.0), 0.0, theme::pal.border); }

// Fluent draws its control fills and borders in the theme's base colour
// (white in the dark theme, black in the light one) or its inverse at fixed
// alphas; `over` and `under` give them opaque over the background `bg`.
fn over(bg: ui::Color, a: i64) -> ui::Color { mix(bg, if dark_theme() { 255 } else { 0 }, a) }
fn under(bg: ui::Color, a: i64) -> ui::Color { mix(bg, if dark_theme() { 0 } else { 255 }, a) }

fn mix(bg: ui::Color, v: i64, a: i64) -> ui::Color {
    let r = bg.r as i64;
    let g = bg.g as i64;
    let b = bg.b as i64;
    return ui::rgb(r + (v - r) * a / 255, g + (v - g) * a / 255, b + (v - b) * a / 255);
}

// Halfway between two colours: a pixel half covered.
fn mid(a: ui::Color, b: ui::Color) -> ui::Color {
    ui::rgb(((a.r as i64) + b.r) / 2, ((a.g as i64) + b.g) / 2, ((a.b as i64) + b.b) / 2)
}

// A rounded box with a 1 px border, both filled: Nuklear strokes lines on
// whole-pixel edges, so a stroked 1 px border would smear over two pixels.
fn boxed(ctx: ui::Context, r: ui::Rect, radius: f32, border: ui::Color, fill: ui::Color) {
    ui::fill_rect(ctx, r, radius, border);
    ui::fill_rect(ctx, ui::rect(r.x + 1.0, r.y + 1.0, r.w - 2.0, r.h - 2.0), max(0.0, radius - 1.0), fill);
}

// A Border with Padding 8,6 and a bottom edge, in the chrome colour: the
// pages' tool strips. 37 px with the edge.
let STRIP_H: f32 = 37.0;

// The column header strip: SemiBold names with Margin 6,6 (27 px) and a
// bottom edge. 28 px with the edge.
let HEADER_H: f32 = 28.0;

// The text box (Fluent's TextBox, 24 px): the base colour's inverse at 40%
// over its background, a 1 px border at 60%, the placeholder while it is
// empty and not being typed in. True when the text changed.
fn search_box_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, text: u8[..256]&, placeholder: const u8[:]) -> bool {
    // Fluent's TextBox: BaseMedium edge on 40% of the alt colour, BaseMediumHigh
    // on 60% under the pointer, and with the keys the alt colour solid inside
    // an accent edge that is 2 px along the bottom.
    let focused = search_typing_here(r);
    let hot = gate::hovering(ctx, r);
    if focused {
        let accent = theme::sys_accent(255);
        boxed(ctx, r, 4.0, accent, under(bg, 255));
        ui::fill_rect(ctx, ui::rect(r.x + 1.0, r.y + r.h - 2.0, r.w - 2.0, 1.0), 0.0, accent);
    } else {
        boxed(ctx, r, 4.0, over(bg, if hot { 204 } else { 153 }), under(bg, if hot { 153 } else { 102 }));
    }
    var st = ui::style(ctx);
    let clear = ui::style_item_color(ui::rgba(0, 0, 0, 0));
    st.edit.normal = clear;
    st.edit.hover = clear;
    st.edit.active = clear;
    st.edit.border = 0.0;
    st.edit.padding = float2 { 5.0, 0.0 };
    ui::push_style(ctx, st);
    put(ctx, o, r);
    var before: u8[..256] = [];
    before.append(text);
    let state = ui::edit_string(ctx, ui::EDIT_FIELD, text, ui::FILTER_DEFAULT);
    ui::pop_style(ctx);
    let typing = (state & ui::EDIT_ACTIVE) != 0;
    search_typing = typing;
    note_typing(r, typing);
    if text.len == 0 && !typing {
        var s: u8[>..] = [];
        fit(s, ui::font(ctx), placeholder, r.w - 12.0);
        text_at(ctx, ui::font(ctx), r.x + 5.0, centred_top(r.y, r.h, ui::font(ctx)), s, over(under(bg, if hot { 153 } else { 102 }), 153));
    }
    return text != before;
}

// The box being typed in, by its place: its border takes the accent.
var typing_box = ui::rect(0.0, 0.0, 0.0, 0.0);

fn note_typing(r: ui::Rect, typing: bool) {
    if typing { typing_box = r; } else if same_rect(typing_box, r) { typing_box = ui::rect(0.0, 0.0, 0.0, 0.0); }
}

fn search_typing_here(r: ui::Rect) -> bool { same_rect(typing_box, r) }

fn same_rect(a: ui::Rect, b: ui::Rect) -> bool { a.x == b.x && a.y == b.y && a.w == b.w && a.h == b.h }

// The chrome header over a group list (Border Padding 8,7 and a bottom
// edge): a SemiBold title and a compact Rescan, and while this owner's scan
// runs, its status with Cancel and a 4 px progress bar under them (the
// StackPanels' spacing 6 and 4). Returns the action (1 Rescan, 2 Cancel)
// and the header's height with its edge.
fn panel_header(ctx: ui::Context, o: ui::Rect, x: f32, y: f32, w: f32, title: const u8[:], tip: const u8[:], owner: i64,
                status: const u8[:]) -> i64, f32 {
    let mine = scanning && scan_owner == owner;
    let h: f32 = if mine { 80.0 } else { 40.0 };
    ui::fill_rect(ctx, ui::rect(x, y, w, h), 0.0, theme::pal.chrome);
    hline(ctx, x, y + h, w);
    var action = 0;
    let bw = compact_width(ctx, "Rescan");
    let row = ui::rect(x + 8.0, y + 7.0, w - 16.0, 26.0);
    var s: u8[>..] = [];
    fit(s, bold(ctx), title, row.w - bw - 8.0);
    text_at(ctx, bold(ctx), row.x, centred_top(row.y, row.h, bold(ctx)), s, theme::pal.text);
    if compact_button(ctx, o, ui::rect(row.x + row.w - bw, row.y, bw, 26.0), theme::pal.chrome, "Rescan", !scanning, tip) { action = 1; }
    if mine {
        let row2 = ui::rect(row.x, row.y + 32.0, row.w, 26.0);
        let cw = compact_width(ctx, "Cancel");
        if compact_button(ctx, o, ui::rect(row2.x + row2.w - cw, row2.y, cw, 26.0), theme::pal.chrome, "Cancel", true, "") { action = 2; }
        let sf = small(ctx);
        var st: u8[>..] = [];
        fit(st, sf, status, row2.w - cw - 6.0);
        text_at(ctx, sf, row2.x, centred_top(row2.y, row2.h, sf), st, theme::pal.subtle);
        progress_bar(ctx, ui::rect(row.x, row2.y + 30.0, row.w, 4.0), theme::pal.chrome, scan_percent() / 100.0);
    }
    return action, h + 1.0;
}

// A group list row (ListBox Padding 2,4; Grid Margin 6,3): the glyph in its
// slot, the name, the count in 11 px mono. True when clicked.
fn group_row_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect, glyph: const u8[:], name: const u8[:], count: i64, selected: bool,
                tip: const u8[:]) -> bool {
    put(ctx, o, r);
    let state, wr = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    paint_row(ctx, state, r, selected, 0, false);
    // Centred inside the Grid's margin: a line 1 px lower than in the whole row.
    let g = ui::rect(r.x, r.y + 3.0, r.w, r.h - 6.0);
    icon_at(ctx, r.x + 6.0, ICON_W, g, glyph, theme::pal.glyph);
    let c = n0(count);
    let mf = mono(ctx);
    let cw = ui::text_width(mf, c);
    text_at(ctx, mf, r.x + r.w - 6.0 - cw, centred_top(g.y, g.h, mf), c, theme::pal.subtle);
    let nx = r.x + 6.0 + ICON_W + 8.0;
    var s: u8[>..] = [];
    fit(s, ui::font(ctx), name, r.x + r.w - 6.0 - cw - 8.0 - nx);
    text_at(ctx, ui::font(ctx), nx, centred_top(g.y, g.h, ui::font(ctx)), s, theme::pal.text);
    if state == ui::WIDGET_VALID && gate::hovering(ctx, r) { theme::show_tip(ctx, tip); }
    return hit(ctx, state, r).clicked;
}

// --- controls (Fluent's look, Compact density) -----------------------------

// A Button's width for `label`: its 1 px border and Padding 8,0 around it.
fn compact_width(ctx: ui::Context, label: const u8[:]) -> f32 { ceil(ui::text_width(ui::font(ctx), label)) + 18.0 }

// A Button: the base colour at 20%, 10% under the pointer, 40% pressed, the
// label dimmed to 40% when disabled. `centre` puts the
// label in the middle (HorizontalContentAlignment Center), else it sits at
// the padding. True when clicked.
fn button_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, label: const u8[:], enabled: bool, tip: const u8[:],
             centre: bool) -> bool {
    put(ctx, o, r);
    let state, wr = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    let live = enabled && state == ui::WIDGET_VALID;
    let hot = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    let pressed = live && hot && ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT);
    // BaseLow at rest, ListLow under the pointer, BaseMediumLow pressed. The
    // fill stops half a pixel inside the transparent 1 px edge.
    let fill = over(bg, if pressed { 102 } else if live && hot { 25 } else { 51 });
    boxed(ctx, r, 4.0, mid(bg, fill), fill);
    let font = ui::font(ctx);
    var s: u8[>..] = [];
    fit(s, font, label, r.w - 18.0);
    let tw = ui::text_width(font, s);
    let tx = if centre { r.x + round_even((r.w - tw) * 0.5) } else { r.x + 9.0 };
    text_at(ctx, font, tx, centred_top(r.y, r.h, font), s, if enabled { theme::pal.text } else { over(fill, 102) });
    if hot && tip.len > 0 { theme::show_tip(ctx, tip); }
    return live && gate::click_in(ctx, ui::BUTTON_LEFT, r);
}

fn compact_button(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, label: const u8[:], enabled: bool, tip: const u8[:]) -> bool {
    button_at(ctx, o, r, bg, label, enabled, tip, false)
}

// Classes="accent": the system accent with white text, lighter under the
// pointer and darker pressed; Fluent's own Button padding, 6 px a side.
fn accent_width(ctx: ui::Context, label: const u8[:]) -> f32 { ceil(ui::text_width(ui::font(ctx), label)) + 14.0 }

fn accent_button(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, label: const u8[:], tip: const u8[:]) -> bool {
    put(ctx, o, r);
    let state, wr = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    let hot = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    // Pressed SystemAccentColorDark1; under the pointer the accent a tenth of the way to white.
    let accent = theme::hex(theme::SYSTEM_ACCENT);
    let fill = if !hot { accent } else if ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) { theme::hex(theme::SYSTEM_ACCENT_DARK1) } else { mix(accent, 255, 26) };
    // Its transparent 1 px edge, as button_at's.
    boxed(ctx, r, 4.0, mid(bg, fill), fill);
    let font = ui::font(ctx);
    var s: u8[>..] = [];
    fit(s, font, label, r.w - 14.0);
    text_at(ctx, font, r.x + 7.0, centred_top(r.y, r.h, font), s, ui::rgb(255, 255, 255));
    if hot && tip.len > 0 { theme::show_tip(ctx, tip); }
    return state == ui::WIDGET_VALID && gate::click_in(ctx, ui::BUTTON_LEFT, r);
}

// `text` broken at spaces into lines no wider than `w` (TextWrapping Wrap).
fn wrap_lines(out: u8[][>..]&, font: ui::Font, text: const u8[:], w: f32) {
    var line: u8[>..] = [];
    var word_start = 0;
    var i = 0;
    while i <= text.len {
        if i == text.len || text[i] == ' ' {
            let word = text[word_start..i];
            var trial: u8[>..] = [];
            trial.append(line);
            if trial.len > 0 { trial.push(' '); }
            trial.append(word);
            if line.len > 0 && ui::text_width(font, trial) > w {
                out.push(copy(line));
                line.clear();
                line.append(word);
            } else {
                line.clear();
                line.append(trial);
            }
            word_start = i + 1;
        }
        i++;
    }
    if line.len > 0 { out.push(copy(line)); }
}

// A CheckBox (Compact: 24 px high): a 20 px box with a 1 px border at 60%
// of the base colour, the system accent with a white check when checked,
// the label 8 px after it. Its width, and whether it was toggled.
fn checkbox_width(ctx: ui::Context, label: const u8[:]) -> f32 { 28.0 + ceil(ui::text_width(ui::font(ctx), label)) }

fn checkbox_at(ctx: ui::Context, o: ui::Rect, x: f32, y: f32, bg: ui::Color, label: const u8[:], value: bool&, tip: const u8[:]) -> bool {
    let r = ui::rect(x, y, checkbox_width(ctx, label), 24.0);
    put(ctx, o, r);
    let state, wr = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    let hot = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    let bx = ui::rect(x, y + 2.0, 20.0, 20.0);
    if value {
        ui::fill_rect(ctx, bx, 4.0, theme::sys_accent(255));
        icon_at(ctx, bx.x, bx.w, bx, icons::CHECK, ui::rgb(255, 255, 255));
    } else {
        let down = hot && ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT);
        boxed(ctx, bx, 4.0, over(bg, if hot { 204 } else { 153 }), if down { over(bg, 102) } else { bg });
    }
    let font = ui::font(ctx);
    text_at(ctx, font, x + 28.0, centred_top(r.y, r.h, font), label, theme::pal.text);
    if hot && tip.len > 0 { theme::show_tip(ctx, tip); }
    guard state == ui::WIDGET_VALID && gate::click_in(ctx, ui::BUTTON_LEFT, r) else { return false; }
    value = !value;
    return true;
}

// A ComboBox (24 px): the text box's fill and border, the item at 12 px in,
// a chevron centred in the last 32 px. Its drop-down opens under it as
// wide: a 1 px edge with 4 px corners around 4 px of padding and 27 px
// items, the selected one in the list selection's colour.
fn combo_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, items: const u8[:][:], selected: i64&, tip: const u8[:]) -> bool {
    let hot = gate::hovering(ctx, r);
    boxed(ctx, r, 4.0, over(bg, if hot { 204 } else { 153 }), under(bg, if hot { 153 } else { 102 }));
    var st = ui::style(ctx);
    let clear = ui::style_item_color(ui::rgba(0, 0, 0, 0));
    st.combo.normal = clear;
    st.combo.hover = clear;
    st.combo.active = clear;
    st.combo.border = 0.0;
    st.combo.content_padding = float2 { 12.0, 0.0 };
    st.combo.label_normal = theme::pal.text;
    st.combo.label_hover = theme::pal.text;
    st.combo.label_active = theme::pal.text;
    st.combo.sym_normal = ui::SYMBOL_NONE;
    st.combo.sym_hover = ui::SYMBOL_NONE;
    st.combo.sym_active = ui::SYMBOL_NONE;
    st.window.combo_border = 0.0;
    st.window.combo_padding = float2 { 0.0, 5.0 };
    st.window.spacing = float2 { 0.0, 0.0 };
    // The drop-down draws its own fill: Nuklear's would repaint each row
    // from a pixel above it.
    st.window.fixed_background = clear;
    st.window.background = ui::rgba(0, 0, 0, 0);
    st.contextual_button.normal = clear;
    st.contextual_button.hover = clear;
    st.contextual_button.active = clear;
    st.contextual_button.text_normal = ui::rgba(0, 0, 0, 0);
    st.contextual_button.text_hover = ui::rgba(0, 0, 0, 0);
    st.contextual_button.text_active = ui::rgba(0, 0, 0, 0);
    ui::push_style(ctx, st);
    // Fluent pads the item 5 px above and 7 below: Nuklear centres it, so its
    // place reaches 4 px higher; the drop-down still opens at the box's bottom.
    put(ctx, o, ui::rect(r.x, r.y - 4.0, r.w, r.h + 4.0));
    let before = selected;
    if items.len > 0 && ui::combo_begin_label(ctx, items[clamp(before, 0, items.len - 1)], float2 { r.w, 10.0 + ITEM_H * items.len }) {
        let outer = gate::enter_popup(ctx);
        // The edge lies in the padding, outside the clip Nuklear gives the items.
        let drop = ui::rect(r.x, r.y + r.h, r.w, 10.0 + ITEM_H * items.len);
        ui::push_scissor(ctx, drop);
        // ComboBox's drop-down edge: black at about 49% in the dark theme, 12% in the light.
        theme::edged(ctx, drop, 4.0, theme::pal.popup, mix(theme::pal.popup, 0, if dark_theme() { 125 } else { 30 }));
        ui::push_scissor(ctx, ui::rect(drop.x + 1.0, drop.y + 1.0, drop.w - 2.0, drop.h - 2.0));
        let font = ui::font(ctx);
        for it, i in items {
            // A row each: widget_bounds looks ahead only within the row.
            ui::layout_row_dynamic(ctx, ITEM_H, 1);
            // Across the whole drop-down: Nuklear keeps room for a scroll bar.
            let b = ui::widget_bounds(ctx);
            let item = ui::rect(r.x + 1.0, b.y, r.w - 2.0, ITEM_H);
            let lit = gate::hovering(ctx, item);
            if i == before || lit { ui::fill_rect(ctx, item, 0.0, row_fill(i == before, lit)); }
            // Padding 11,5,11,7: the line a pixel above the middle.
            text_at(ctx, font, item.x + 11.0, item.y + 5.0, it, theme::pal.text);
            if ui::combo_item_label(ctx, it, ui::TEXT_LEFT) { selected = i; }
        }
        gate::leave(outer);
        ui::combo_end(ctx);
    }
    ui::pop_style(ctx);
    chevron(ctx, r.x + r.w - 22.0, r.y + round_even(r.h * 0.5) - 4.0, theme::pal.text);
    if hot && tip.len > 0 { theme::show_tip(ctx, tip); }
    return selected != before;
}

// A drop-down item: ComboBoxItem's Padding 11,5,11,7 around a 15 px line.
let ITEM_H: f32 = 27.0;

// Fluent's drop-down glyph as it lands on the pixels: a 1 px chevron 12
// wide and 7 high, its tip at the bottom, top-left corner at (x, y). Each
// arm covers about half of one pixel a row and a quarter of the next.
fn chevron(ctx: ui::Context, x: f32, y: f32, color: ui::Color) {
    let strong = ui::rgba(color.r, color.g, color.b, 135);
    let light = ui::rgba(color.r, color.g, color.b, 67);
    for i in 6 {
        let l = x + i;
        let r = x + 11.0 - i;
        let row = y + 1.0 + i;
        ui::fill_rect(ctx, ui::rect(l, row, 1.0, 1.0), 0.0, strong);
        ui::fill_rect(ctx, ui::rect(r, row, 1.0, 1.0), 0.0, strong);
        if i < 5 {
            ui::fill_rect(ctx, ui::rect(l + 1.0, row, 1.0, 1.0), 0.0, light);
            ui::fill_rect(ctx, ui::rect(r - 1.0, row, 1.0, 1.0), 0.0, light);
        }
    }
    ui::fill_rect(ctx, ui::rect(x, y, 1.0, 1.0), 0.0, light);
    ui::fill_rect(ctx, ui::rect(x + 11.0, y, 1.0, 1.0), 0.0, light);
}

// Button.tool: transparent, 28 px high, Padding 8,0 around a 13 px icon;
// Fluent fills it at 10% under the pointer, 40% pressed.
let TOOL_W: f32 = 8.0 + ICON_W + 8.0;

fn tool_button(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, glyph: const u8[:], color: ui::Color, tip: const u8[:]) -> bool {
    put(ctx, o, r);
    let state, wr = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    let hot = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    if hot {
        ui::fill_rect(ctx, r, 4.0, over(bg, if ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) { 102 } else { 25 }));
        if tip.len > 0 { theme::show_tip(ctx, tip); }
    }
    icon_at(ctx, r.x + round_even((r.w - ICON_W) * 0.5), ICON_W, r, glyph, color);
    return state == ui::WIDGET_VALID && gate::click_in(ctx, ui::BUTTON_LEFT, r);
}

// A compact button holding a 13 px icon and a label 6 px after it.
fn glyph_button_width(ctx: ui::Context, label: const u8[:]) -> f32 { 18.0 + ICON_W + 6.0 + ceil(ui::text_width(ui::font(ctx), label)) }

fn glyph_button(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, glyph: const u8[:], label: const u8[:], enabled: bool) -> bool {
    let clicked = button_at(ctx, o, r, bg, "", enabled, "", false);
    let color = if enabled { theme::pal.text } else { over(over(bg, 51), 102) };
    icon_at(ctx, r.x + 9.0, ICON_W, r, glyph, color);
    let font = ui::font(ctx);
    text_at(ctx, font, r.x + 9.0 + ICON_W + 6.0, centred_top(r.y, r.h, font), label, color);
    return clicked;
}

// Fluent's Slider: a 2 px track, the system accent up to a 20 px thumb and
// the base colour at 40% after it; the thumb's centre runs 10 px in from
// the ends. Nuklear's slider drags the thumb. True when the value changed.
fn slider_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, lo: f32, value: f32&, hi: f32, tip: const u8[:]) -> bool {
    let mid = r.y + round_even(r.h * 0.5) - 1.0;
    let t = clamp((value - lo) / (hi - lo), 0.0, 1.0);
    let cx = r.x + 10.0 + t * (r.w - 20.0);
    ui::fill_rect(ctx, ui::rect(r.x, mid, r.w, 2.0), 0.0, over(bg, 102));
    ui::fill_rect(ctx, ui::rect(r.x, mid, cx - r.x, 2.0), 0.0, theme::sys_accent(255));
    var st = ui::style(ctx);
    let clear = ui::rgba(0, 0, 0, 0);
    st.slider.normal = ui::style_item_color(clear);
    st.slider.hover = ui::style_item_color(clear);
    st.slider.active = ui::style_item_color(clear);
    st.slider.bar_normal = clear;
    st.slider.bar_hover = clear;
    st.slider.bar_active = clear;
    st.slider.bar_filled = clear;
    let thumb = ui::style_item_color(theme::sys_accent(255));
    st.slider.cursor_normal = thumb;
    st.slider.cursor_hover = thumb;
    st.slider.cursor_active = thumb;
    st.slider.cursor_size = float2 { 20.0, 20.0 };
    st.slider.padding = float2 { 0.0, 0.0 };
    st.slider.border = 0.0;
    ui::push_style(ctx, st);
    // Nuklear runs the thumb's centre over its whole place: give it the span
    // Fluent's thumb runs over.
    put(ctx, o, ui::rect(r.x + 10.0, r.y, r.w - 20.0, r.h));
    let hot = gate::hovering(ctx, r);
    var v = value;
    let changed = ui::slider_float(ctx, lo, v, hi, 1.0);
    ui::pop_style(ctx);
    if hot && tip.len > 0 { theme::show_tip(ctx, tip); }
    if changed { value = v; }
    return changed;
}

// A ProgressBar: the base colour at 20% under the system accent.
fn progress_bar(ctx: ui::Context, r: ui::Rect, bg: ui::Color, ratio: f32) {
    ui::fill_rect(ctx, r, 2.0, over(bg, 51));
    let fw = r.w * clamp(ratio, 0.0, 1.0);
    if fw > 0.5 { ui::fill_rect(ctx, ui::rect(r.x, r.y, fw, r.h), 2.0, theme::sys_accent(255)); }
}

// A one-line text field over `text`; the placeholder shows while it is
// empty and not being typed in. True when the text changed.
fn search_box(ctx: ui::Context, text: u8[..256]&, placeholder: const u8[:]) -> bool {
    let b = ui::widget_bounds(ctx);
    var before: u8[..256] = [];
    before.append(text);
    let st = ui::edit_string(ctx, ui::EDIT_FIELD, text, ui::FILTER_DEFAULT);
    search_typing = (st & ui::EDIT_ACTIVE) != 0;
    if text.len == 0 && (st & ui::EDIT_ACTIVE) == 0 {
        cell(ctx, b, b.x + 2.0, b.w - 4.0, placeholder, theme::pal.subtle, false);
    }
    return text != before;
}

// The chrome header over a group list: title and Rescan, and while this
// owner's scan runs, its status, Cancel and a progress bar. Returns
// 1 for Rescan, 2 for Cancel, else 0.
fn scan_header(ctx: ui::Context, w: f32, title: const u8[:], rescan_tip: const u8[:], owner: i64, status: const u8[:]) -> i64 {
    let mine = scanning && scan_owner == owner;
    var action = 0;
    let h: f32 = if mine { 64.0 } else { 32.0 };
    ui::layout_space_begin(ctx, ui::STATIC, h, 5);
    let b = ui::layout_space_bounds(ctx);
    strip(ctx, b);
    ui::layout_space_push(ctx, ui::rect(4.0, 4.0, b.w - 80.0, 24.0));
    fitted_label_in(ctx, bold(ctx), title, theme::pal.text, false);
    ui::layout_space_push(ctx, ui::rect(b.w - 72.0, 4.0, 68.0, 24.0));
    let busy = scanning;
    if busy { theme::disable_begin(ctx); }
    if ui::widget_is_hovered(ctx) { theme::show_tip(ctx, rescan_tip); }
    if ui::button_label(ctx, "Rescan") { action = 1; }
    if busy { theme::disable_end(ctx); }
    if mine {
        ui::layout_space_push(ctx, ui::rect(4.0, 32.0, b.w - 80.0, 20.0));
        fitted_label_in(ctx, small(ctx), status, theme::pal.subtle, false);
        ui::layout_space_push(ctx, ui::rect(b.w - 72.0, 31.0, 68.0, 22.0));
        if ui::button_label(ctx, "Cancel") { action = 2; }
        ui::layout_space_push(ctx, ui::rect(4.0, 56.0, b.w - 8.0, 4.0));
        var pct = scan_percent();
        ui::progress(ctx, pct, 100, false);
    }
    ui::layout_space_end(ctx);
    return action;
}

// The page's three columns (a fixed left one, the middle, and the preview
// pane when it is open), sized to what the page group really has inside so
// that it never needs scrollbars: the middle column's width and the row's
// height.
fn page_columns(ctx: ui::Context, w: f32, h: f32, left: f32, pane: f32) -> f32, f32 {
    let region = ui::window_get_content_region(ctx);
    let avail_w = min(w, region.w);
    let avail_h = min(h, region.h);
    let spacing: f32 = 4.0;
    let gaps: f32 = if pane > 0.0 { 2.0 * spacing } else { spacing };
    return max(100.0, avail_w - left - pane - gaps - 2.0), max(100.0, avail_h - spacing - 2.0);
}

// A group list row: glyph, name, count. True when clicked.
fn group_row(ctx: ui::Context, glyph: const u8[:], name: const u8[:], count: i64, selected: bool, tip: const u8[:]) -> bool {
    let state, r = row(ctx);
    guard state != ui::WIDGET_INVALID else { return false; }
    paint_row(ctx, state, r, selected, 0, false);
    cell(ctx, r, r.x, 30.0, glyph, theme::pal.glyph, false);
    let c = n0(count);
    let cw = ui::text_width(mono(ctx), c) + 2.0 * CELL_PAD + 2.0;
    cell(ctx, r, r.x + 22.0, r.w - 22.0 - cw, name, theme::pal.text, false);
    cell_in(ctx, mono(ctx), r, r.x + r.w - cw, cw, c, theme::pal.subtle, true);
    if state == ui::WIDGET_VALID && gate::hovering(ctx, r) { theme::show_tip(ctx, tip); }
    return hit(ctx, state, r).clicked;
}
