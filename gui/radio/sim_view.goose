// Live Radio's controls under the station list (MainWindow.axaml, 0.11.0):
// Tune In / Stop Radio, the < Prev / Skip / Next > row, the volume row
// shared with the audio preview, while there is something to say the now /
// next / status lines with the track's and the export's progress, and the
// Radio Settings & Export expander. The state is gui/radio/sim.goose.

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.audio.text;
import gui.audio.rows;
import gui.audio.widgets;
import gui.audio.player;
import gui.radio.sim;
namespace radiosim;

// The volume row (Grid Auto,*,Auto under Margin 0,2,0,0) is as tall as
// Fluent's compact slider.
let VOLUME_ROW_H: f32 = 50.0;
// Fluent's Expander: a 48 px header; open, its content under Padding 0,4,0,0
// (two 24 px check boxes and the 26 px export row, 4 apart) above the edge.
let EXPANDER_HEADER_H: f32 = 48.0;
let EXPANDER_CONTENT_H: f32 = 4.0 + 24.0 + 4.0 + 24.0 + 4.0 + 26.0 + 1.0;
// The expander keeps its header's width, not the column's.
let EXPANDER_W: f32 = 212.0;

// The status line's text, wrapped as TextWrapping Wrap does it.
fn status_lines(ctx: ui::Context, cw: f32) -> u8[][>..] {
    var lines: u8[][>..] = [];
    audioplay::wrap_lines(lines, audioplay::small(ctx), status, cw);
    return lines;
}

fn status_height(ctx: ui::Context, cw: f32) -> f32 {
    guard has_status() else { return 0.0; }
    let lh = audioplay::line_box(audioplay::small(ctx));
    // An empty TextBlock still takes a line.
    let n = max(1, status_lines(ctx, cw).len);
    var hh = lh + 2.0 + lh + 2.0 + n * lh;
    if simulating { hh += 3.0 + 2.0; }
    if exporting { hh += 2.0 + 4.0 + 2.0 + 24.0; }
    return hh;
}

fn expander_height() -> f32 { EXPANDER_HEADER_H + (if settings_open { EXPANDER_CONTENT_H } else { 0.0 }) }

// The height of the controls below the Rename and Label buttons, from the
// 4 px gap after Label as Host Lines.
fn controls_height(ctx: ui::Context, cw: f32) -> f32 {
    let sh = status_height(ctx, cw);
    return 4.0 + 26.0 + 4.0 + 24.0 + 4.0 + 2.0 + VOLUME_ROW_H + (if sh > 0.0 { 4.0 + sh } else { 0.0 }) + 4.0 + expander_height();
}

// Button Classes="accent" with its label centred; disabled it looks as any
// disabled button.
fn accent_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect, bg: ui::Color, label: const u8[:], enabled: bool, tip: const u8[:]) -> bool {
    guard enabled else { return audioplay::button_at(ctx, o, r, bg, label, false, tip, true); }
    let clicked = audioplay::accent_button(ctx, o, r, bg, "", tip);
    let font = ui::font(ctx);
    let tw = ui::text_width(font, label);
    audioplay::text_at(ctx, font, r.x + audioplay::round_even((r.w - tw) * 0.5), audioplay::centred_top(r.y, r.h, font), label,
                       ui::rgb(255, 255, 255));
    return clicked;
}

// The expander's chevron as Fluent draws it: 1 px arms, 16 wide and 9
// high with their soft edges, from (x, top); pointing up when open.
fn expander_chevron(ctx: ui::Context, x: f32, top: f32, up: bool, color: ui::Color) {
    let strong = color;
    let light = ui::rgba(color.r, color.g, color.b, 110);
    for r in 9 {
        let y = if up { top + r } else { top + 8.0 - r };
        if r == 0 || r == 8 {
            let d: f32 = if r == 0 { 0.0 } else { 7.0 };
            ui::fill_rect(ctx, ui::rect(x + 7.0 - d, y, 1.0, 1.0), 0.0, light);
            ui::fill_rect(ctx, ui::rect(x + 8.0 + d, y, 1.0, 1.0), 0.0, light);
            continue;
        }
        let l = x + 8.0 - r;
        let rr = x + 7.0 + r;
        ui::fill_rect(ctx, ui::rect(l, y, 1.0, 1.0), 0.0, strong);
        ui::fill_rect(ctx, ui::rect(rr, y, 1.0, 1.0), 0.0, strong);
        ui::fill_rect(ctx, ui::rect(l - 1.0, y, 1.0, 1.0), 0.0, light);
        ui::fill_rect(ctx, ui::rect(rr + 1.0, y, 1.0, 1.0), 0.0, light);
        if r >= 2 {
            ui::fill_rect(ctx, ui::rect(l + 1.0, y, 1.0, 1.0), 0.0, light);
            ui::fill_rect(ctx, ui::rect(rr - 1.0, y, 1.0, 1.0), 0.0, light);
        }
    }
}

// A CheckBox with FontSize 11: the box from checkbox_at (its glyph is in
// the text font only), the label in the small font, the whole row clickable.
fn small_checkbox(ctx: ui::Context, o: ui::Rect, x: f32, y: f32, bg: ui::Color, label: const u8[:], value: bool&) -> bool {
    var toggled = audioplay::checkbox_at(ctx, o, x, y, bg, "", value, "");
    let sf = audioplay::small(ctx);
    let lr = ui::rect(x + 28.0, y, ceil(ui::text_width(sf, label)), 24.0);
    audioplay::text_at(ctx, sf, lr.x, audioplay::centred_top(y, 24.0, sf), label, theme::pal.text);
    if !toggled && gate::click_in(ctx, ui::BUTTON_LEFT, lr) {
        value = !value;
        toggled = true;
    }
    return toggled;
}

// The Radio Settings & Export expander at (x, y).
fn settings_expander(ctx: ui::Context, o: ui::Rect, x: f32, y: f32) {
    let bg = theme::pal.surface;
    let w = EXPANDER_W;
    // Measured from the C# in both themes: the base colour at these alphas.
    let dark = audioplay::dark_theme();
    let edge = audioplay::over(bg, if dark { 42 } else { 51 });
    let content = audioplay::over(bg, if dark { 21 } else { 13 });
    let h = expander_height();
    if settings_open {
        // The content's fill and edge under the header.
        audioplay::boxed(ctx, ui::rect(x, y, w, h), 4.0, audioplay::over(bg, if dark { 59 } else { 57 }), content);
    }
    let head = ui::rect(x, y, w, EXPANDER_HEADER_H);
    audioplay::boxed(ctx, head, 4.0, edge, audioplay::under(bg, 202));
    audioplay::put(ctx, o, head);
    let state, wr = ui::widget(ctx);
    let font = ui::font(ctx);
    audioplay::text_at(ctx, font, x + 17.0, audioplay::centred_top(head.y, head.h, font), "Radio Settings & Export", theme::pal.text);
    expander_chevron(ctx, x + w - 33.0, head.y + audioplay::round_even(head.h * 0.5) - 5.0, settings_open, theme::pal.text);
    if state == ui::WIDGET_VALID && gate::click_in(ctx, ui::BUTTON_LEFT, head) { settings_open = !settings_open; }
    guard settings_open else { return; }

    // FontSize 11 check boxes, then the length combo (76) and Export Mix.
    let cx = x + 1.0;
    var cyy = head.y + EXPANDER_HEADER_H + 4.0;
    var ads = include_ads;
    if small_checkbox(ctx, o, cx, cyy, content, "Shared global ads & news", ads) { set_include_ads(ads); }
    cyy += 28.0;
    small_checkbox(ctx, o, cx, cyy, content, "Tuning static on zap", tuning_static);
    cyy += 28.0;
    var len = export_length;
    if audioplay::combo_at(ctx, o, ui::rect(cx, cyy, 76.0, 26.0), content, EXPORT_LENGTHS, len, "Offline mix export length") {
        export_length = len;
    }
    if audioplay::button_at(ctx, o, ui::rect(cx + 82.0, cyy, w - 2.0 - 82.0, 26.0), content, "Export Mix (.wav)", can_export(),
                            "Render a simulated station broadcast to a WAV file", true) {
        ask_export();
    }
}

// Draws them from `y`, the top of the Tune In button.
fn draw_controls(ctx: ui::Context, o: ui::Rect, x: f32, y0: f32, cw: f32) {
    var y = y0;
    let bg = theme::pal.surface;
    if accent_at(ctx, o, ui::rect(x, y, cw, 26.0), bg, button_text(), can_simulate(), "Tune into live synchronized radio for the selected station") {
        toggle();
    }
    y += 30.0;
    // Grid *,*,*, ColumnSpacing 4.
    let zw = (cw - 8.0) / 3.0;
    let zap_ok = can_zap();
    if audioplay::button_at(ctx, o, ui::rect(x, y, zw, 24.0), bg, "< Prev", zap_ok, "Zap to previous station", true) { zap(-1); }
    if audioplay::button_at(ctx, o, ui::rect(x + zw + 4.0, y, zw, 24.0), bg, "Skip", simulating, "Skip to next song on this station", true) {
        skip();
    }
    if audioplay::button_at(ctx, o, ui::rect(x + 2.0 * (zw + 4.0), y, zw, 24.0), bg, "Next >", zap_ok, "Zap to next station", true) { zap(1); }
    y += 24.0 + 4.0 + 2.0;

    // Grid Auto,*,Auto, ColumnSpacing 6: the 28x24 mute button, the slider, the 34 px level.
    let mute = ui::rect(x, y + (VOLUME_ROW_H - 24.0) * 0.5, 28.0, 24.0);
    let silent = audioplay::muted || audioplay::volume_percent < 0.5;
    if audioplay::button_at(ctx, o, mute, bg, "", true, "Mute / Unmute", false) { audioplay::toggle_mute(); }
    audioplay::icon_at(ctx, mute.x, mute.w, mute, if silent { icons::VOLUME_X } else { icons::VOLUME_2 }, theme::pal.text);
    var v = audioplay::volume_percent;
    if audioplay::slider_at(ctx, o, ui::rect(x + 34.0, y, cw - 28.0 - 34.0 - 12.0, VOLUME_ROW_H), bg, 0.0, v, 100.0, "Radio volume") {
        audioplay::set_volume_percent(v);
    }
    let mf = audioplay::mono(ctx);
    var vt: u8[>..] = [];
    audioplay::volume_text(vt);
    audioplay::text_at(ctx, mf, x + cw - ui::text_width(mf, vt), audioplay::centred_top(y, VOLUME_ROW_H, mf), vt, theme::pal.subtle);
    y += VOLUME_ROW_H;

    if has_status() {
        y += 4.0;
        let sf = audioplay::small(ctx);
        let lh = audioplay::line_box(sf);
        var line: u8[>..] = [];
        audioplay::fit(line, sf, now_text, cw);
        audioplay::text_at(ctx, sf, x, y, line, theme::pal.text);
        y += lh + 2.0;
        line.clear();
        audioplay::fit(line, sf, next_text, cw);
        audioplay::text_at(ctx, sf, x, y, line, theme::pal.subtle);
        y += lh + 2.0;
        if simulating {
            audioplay::progress_bar(ctx, ui::rect(x, y, cw, 3.0), bg, (track_progress / 100.0) as f32);
            y += 3.0 + 2.0;
        }
        let lines = status_lines(ctx, cw);
        if lines.len == 0 { y += lh; }
        for l in lines {
            audioplay::text_at(ctx, sf, x, y, l, theme::pal.subtle);
            y += lh;
        }
        if exporting {
            y += 2.0;
            audioplay::progress_bar(ctx, ui::rect(x, y, cw, 4.0), bg, (progress / 100.0) as f32);
            y += 6.0;
            let label = "Cancel Export";
            let bw = audioplay::compact_width(ctx, label);
            if audioplay::button_at(ctx, o, ui::rect(x + cw - bw, y, bw, 24.0), bg, label, true, "", false) { cancel_export(); }
            y += 24.0;
        }
    }
    settings_expander(ctx, o, x, y + 4.0);
}
