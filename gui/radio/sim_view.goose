// The simulator's controls under the station list (MainWindow.axaml,
// 0.10.0): Simulate Radio, Export Mix (.wav), the volume row shared with the
// audio preview, and while there is something to say the now / next /
// status lines with the export's progress. The state is gui/radio/sim.goose.

import std;
import gfx;
import ui;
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

// The status lines' text, wrapped as TextWrapping Wrap does it.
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
    if exporting { hh += 2.0 + 4.0 + 2.0 + 24.0; }
    return hh;
}

// The height of the controls below the Rename and Label buttons, from the
// 4 px gap after Label as Host Lines.
fn controls_height(ctx: ui::Context, cw: f32) -> f32 {
    let sh = status_height(ctx, cw);
    return 4.0 + 26.0 + 4.0 + 26.0 + 4.0 + 2.0 + VOLUME_ROW_H + (if sh > 0.0 { 4.0 + sh } else { 0.0 });
}

// Draws them from `y`, the top of the Simulate Radio button.
fn draw_controls(ctx: ui::Context, o: ui::Rect, x: f32, y0: f32, cw: f32) {
    var y = y0;
    let bg = theme::pal.surface;
    if audioplay::button_at(ctx, o, ui::rect(x, y, cw, 26.0), bg, button_text(), can_simulate(),
                            "Play a continuous simulated radio mix for the selected station", true) {
        toggle();
    }
    y += 30.0;
    if audioplay::button_at(ctx, o, ui::rect(x, y, cw, 26.0), bg, "Export Mix (.wav)", can_export(),
                            "Render a 15 minute simulated station broadcast to a WAV file", true) {
        ask_export();
    }
    y += 26.0 + 4.0 + 2.0;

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

    guard has_status() else { return; }
    y += 4.0;
    let sf = audioplay::small(ctx);
    let lh = audioplay::line_box(sf);
    var line: u8[>..] = [];
    audioplay::fit(line, sf, now_text, cw);
    audioplay::text_at(ctx, sf, x, y, line, theme::pal.subtle);
    y += lh + 2.0;
    line.clear();
    audioplay::fit(line, sf, next_text, cw);
    audioplay::text_at(ctx, sf, x, y, line, theme::pal.subtle);
    y += lh + 2.0;
    let lines = status_lines(ctx, cw);
    if lines.len == 0 { y += lh; }
    for l in lines {
        audioplay::text_at(ctx, sf, x, y, l, theme::pal.subtle);
        y += lh;
    }
    guard exporting else { return; }
    y += 2.0;
    audioplay::progress_bar(ctx, ui::rect(x, y, cw, 4.0), bg, (progress / 100.0) as f32);
    y += 6.0;
    let label = "Cancel Export";
    let bw = audioplay::compact_width(ctx, label);
    if audioplay::button_at(ctx, o, ui::rect(x + cw - bw, y, bw, 24.0), bg, label, true, "", false) { cancel_export(); }
}
