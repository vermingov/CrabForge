// The main window's right-hand preview column (MainContentGrid column 2 and
// UpdateAudioPaneColumnWidth): the model sidebar's width, the audio pane's,
// and the GridSplitter before them that resizes either. Each keeps its own
// width, as the C# kept _modelPaneWidth and _audioPaneWidth.

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.audio.rows;
import gui.audio.widgets;
namespace preview;

let SPLITTER: f32 = 6.0;
let MIN_W: f32 = 280.0;

// _modelPaneWidth: 0 until the sidebar first opens.
var width: f32 = 0.0;
// _audioPaneWidth.
var audio_width: f32 = 360.0;

// Which width a splitter drag moves: 0 none, 1 the sidebar's, 2 the audio pane's.
let DRAG_NONE = 0;
let DRAG_MODEL = 1;
let DRAG_AUDIO = 2;
var dragging = DRAG_NONE;
var drag_x: f32 = 0.0;
var drag_w: f32 = 0.0;

// The model pane's width: about 4:3 of the viewport the window leaves (its
// height less 230), at least 420 and at most 48% of a window wider than 900
// (560 otherwise); later, what the user dragged.
fn pane_width(win_w: f32, win_h: f32) -> f32 {
    if width < MIN_W {
        let viewport_h = max(300.0, win_h - 230.0);
        let most = if win_w > 900.0 { win_w * 0.48 } else { 560.0 };
        width = clamp(audioplay::round_even(viewport_h * 4.0 / 3.0), 420.0, max(420.0, most));
    }
    return width;
}

// A GridSplitter in the next place of the row, 6 px of RfBorder: dragging
// it left widens the column after it (`which`), down to 280.
fn drag_splitter(ctx: ui::Context, which: i64) {
    let state, r = ui::widget(ctx);
    if state == ui::WIDGET_INVALID { return; }
    ui::fill_rect(ctx, r, 0.0, theme::pal.border);
    let over = gate::hovering(ctx, r);
    if over || dragging == which { gfx::set_cursor(gfx::CURSOR_EW_RESIZE); }
    if over && dragging == DRAG_NONE && gate::pressed(ctx, ui::BUTTON_LEFT) {
        dragging = which;
        drag_x = ui::input_mouse(ctx).pos.x;
        drag_w = if which == DRAG_MODEL { width } else { audio_width };
    }
    if dragging != which { return; }
    if !ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) {
        dragging = DRAG_NONE;
        gfx::set_cursor(gfx::CURSOR_DEFAULT);
        return;
    }
    let w = max(MIN_W, drag_w - (ui::input_mouse(ctx).pos.x - drag_x));
    if which == DRAG_MODEL { width = w; } else { audio_width = w; }
}

fn splitter(ctx: ui::Context) { drag_splitter(ctx, DRAG_MODEL); }

// The splitter before the audio pane, its own 6 px place pushed in the current row.
fn audio_splitter(ctx: ui::Context) {
    ui::layout_row_push(ctx, SPLITTER);
    drag_splitter(ctx, DRAG_AUDIO);
}

// The same at `r` of the layout space `o` (the Audio and Radio pages).
fn audio_splitter_at(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    audioplay::put(ctx, o, r);
    drag_splitter(ctx, DRAG_AUDIO);
}
