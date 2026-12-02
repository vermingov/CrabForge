// The 3D Model Preview Sidebar as MainWindow.axaml draws ModelPreviewPane:
// the title strip with the star, Open in Viewer Window, Export .glb and
// Close; the live 3D view; under it the Rotate / Wire / Textures / Lock Cam
// pills and Reset, Time and Water for a map block or interior, the Layer
// list for a model of several meshes; the stats strip at the bottom. It is
// the main window's right-hand column (the C#'s MainContentGrid column 2),
// about 4:3 when it first opens and as wide as it was dragged after that
// (gui/preview/column.goose).

import std;
import gfx;
import ui;
import gui.gate;
import gui.theme;
import gui.icons;
import gui.stores.favorites;
import gui.audio.text;
import gui.audio.rows;
import gui.audio.widgets;
import gui.render.gpu;
import gui.render.view;
import gui.render.pointer;
import gui.stores.settings_stores;
import gui.explorer.rows;
import gui.explorer.actions;
import gui.preview.sidebar;
import gui.preview.column;
namespace preview;

let TITLE_H: f32 = 41.0;
let CONTROL_H: f32 = 26.0;
// Fluent's Slider is 50 high, so the Time row is too.
let SLIDER_ROW_H: f32 = 50.0;
let HINT = "Drag: orbit \xc2\xb7 Right-drag: pan \xc2\xb7 Wheel: zoom";

var time_dragging = false;

// The column in the current row: the splitter, then the sidebar `w` wide.
fn column(ctx: ui::Context, page: i64, w: f32, h: f32) {
    ui::layout_row_push(ctx, SPLITTER);
    splitter(ctx);
    ui::layout_row_push(ctx, w);
    if ui::group_begin(ctx, "model-preview", ui::WINDOW_NO_SCROLLBAR) {
        draw(ctx, page, h);
        ui::group_end(ctx);
    }
}

fn draw(ctx: ui::Context, page: i64, h: f32) {
    audioplay::flat_begin(ctx);
    let o = audioplay::space_begin(ctx, h);
    ui::fill_rect(ctx, o, 0.0, theme::pal.surface);
    // ModelPreviewFocusBar: 2 px, never lit.
    title_bar(ctx, o, ui::rect(o.x, o.y + 2.0, o.w, TITLE_H));
    let sh = stats_height(ctx);
    let stats_y = o.y + o.h - sh;
    let ch = controls_height();
    let controls_y = stats_y - ch;
    let top = o.y + 2.0 + TITLE_H;
    let vr = ui::rect(o.x, top, o.w, max(1.0, controls_y - top));
    audioplay::put(ctx, o, vr);
    // In the Explorer the window's keys step files first, as its tunnel
    // handler did; on the other pages, and in First Person, the view has
    // them all. The window also takes F and Escape (app::shortcuts).
    view().taken_keys = if page == PAGE_EXPLORER && !view().cam.first_person { window_keys() } else { 0 };
    view().window_keys = true;
    let r = render::view_widget(ctx, render::VIEW_PREVIEW);
    if r.w > 0.0 { hint(ctx, r); }
    controls(ctx, o, ui::rect(o.x, controls_y, o.w, ch));
    stats(ctx, ui::rect(o.x, stats_y, o.w, sh));
    ui::layout_space_end(ctx);
    audioplay::flat_end(ctx);
}

// The movement keys the Explorer's window handler takes: its four bound
// file and sub-item keys and the arrows.
fn window_keys() -> u32 {
    var bits: u32 = 0;
    for slot in [stores::BIND_PREV_FILE, stores::BIND_NEXT_FILE, stores::BIND_PREV_SUB, stores::BIND_NEXT_SUB] {
        bits |= render::taken_bit(stores::binding_key(slot));
    }
    for k in ["Up", "Down", "Left", "Right"] { bits |= render::taken_bit(k); }
    return bits;
}

fn favorite_tip(out: u8[>..]&) {
    guard is_favorite() else { out.append("Add to Favorites (Ctrl+D)"); return; }
    var key: u8[>..] = [];
    explorer::row_key(key, explorer::Row { kind: explorer::RK_ENTRY, ref: row });
    format(out, "Favorite: ", stores::favorite_label(key), " (click or Ctrl+D to edit)");
}

// The title strip (Padding 8,6): the SemiBold title, then the star, Open in
// Viewer Window, Export .glb and Close tool buttons with spacing 2.
fn title_bar(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    audioplay::strip(ctx, r);
    let by = r.y + 6.0;
    let tw = audioplay::TOOL_W;
    let close_x = r.x + r.w - 8.0 - tw;
    let export_x = close_x - 2.0 - tw;
    let open_x = export_x - 2.0 - tw;
    let star_x = open_x - 2.0 - tw;
    let font = audioplay::bold(ctx);
    var s: u8[>..] = [];
    audioplay::fit(s, font, title, star_x - 8.0 - (r.x + 8.0));
    audioplay::text_at(ctx, font, r.x + 8.0, audioplay::centred_top(by, 28.0, font), s, theme::pal.text);
    let bg = theme::pal.chrome;
    var tip: u8[>..] = [];
    favorite_tip(tip);
    // FavoriteGlyph: the filled star (U+E735) for a favorite, else the outline
    // (U+E734), both amber. Off Windows both are Lucide's outline, so the
    // outline is dimmed there to tell them apart.
    let fav = is_favorite();
    let star = audioplay::color_of(audioplay::AMBER, if fav || icons::segoe_used { 255 } else { 150 });
    if audioplay::tool_button(ctx, o, ui::rect(star_x, by, tw, 28.0), bg, if fav { icons::STAR } else { icons::STAR_OUTLINE }, star, tip) {
        toggle_favorite();
    }
    if audioplay::tool_button(ctx, o, ui::rect(open_x, by, tw, 28.0), bg, icons::EXTERNAL_LINK, theme::pal.text, "Open in Viewer Window")
       && row >= 0 {
        explorer::open_row(explorer::Row { kind: explorer::RK_ENTRY, ref: row });
    }
    if audioplay::tool_button(ctx, o, ui::rect(export_x, by, tw, 28.0), bg, icons::SAVE, theme::pal.text, "Export model as .glb")
       && row >= 0 {
        let one = [explorer::Row { kind: explorer::RK_ENTRY, ref: row }];
        explorer::batch_export(one);
    }
    if audioplay::tool_button(ctx, o, ui::rect(close_x, by, tw, 28.0), bg, icons::X, theme::pal.text, "Close preview") { close(); }
}

// The viewport's hint, bottom left (Margin 8,6): white at 85% on black at
// 40%, Padding 6,2, 4 px corners.
fn hint(ctx: ui::Context, r: ui::Rect) {
    let font = audioplay::small(ctx);
    var s: u8[>..] = [];
    audioplay::fit(s, font, HINT, r.w - 16.0 - 12.0);
    let lh = audioplay::line_box(font);
    let box = ui::rect(r.x + 8.0, r.y + r.h - 6.0 - lh - 4.0, ceil(ui::text_width(font, s)) + 12.0, lh + 4.0);
    ui::fill_rect(ctx, box, 4.0, ui::rgba(0, 0, 0, 0x66));
    audioplay::text_at(ctx, font, box.x + 6.0, box.y + 2.0, s, ui::rgba(255, 255, 255, 0xd9));
}

fn has_layers() -> bool { layer_triangles.len > 0 }

// The controls' Border: its top edge, Padding 8,6, rows of 26 spaced 6.
fn controls_height() -> f32 {
    var h = 1.0 + 6.0 + CONTROL_H + 6.0;
    if scene_mode { h += 6.0 + SLIDER_ROW_H; }
    if has_layers() { h += 6.0 + CONTROL_H; }
    return h;
}

fn controls(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    audioplay::hline(ctx, r.x, r.y, r.w);
    let x = r.x + 8.0;
    let w = r.w - 16.0;
    var y = r.y + 1.0 + 6.0;
    let v .= view();
    // Grid *,*,*,*,* with ColumnSpacing 4.
    let cell = (w - 4.0 * 4.0) / 5.0;
    fn slot(i: i64) -> ui::Rect { ui::rect(x + i * (cell + 4.0), y, cell, CONTROL_H) }
    audioplay::put(ctx, o, slot(0));
    if theme::pill(ctx, "", "Rotate", render::auto_rotate(v), "Toggle turntable auto-rotation") {
        render::set_auto_rotate(v, !render::auto_rotate(v));
    }
    audioplay::put(ctx, o, slot(1));
    if theme::pill(ctx, "", "Wire", v.wireframe, "Toggle mesh wireframe") { v.wireframe = !v.wireframe; }
    audioplay::put(ctx, o, slot(2));
    if theme::pill(ctx, "", "Textures", v.show_textures, "Toggle textures") { v.show_textures = !v.show_textures; }
    audioplay::put(ctx, o, slot(3));
    if theme::pill(ctx, "", "Lock Cam", v.cam.lock_camera, "Keep current camera angle when switching models") {
        v.cam.lock_camera = !v.cam.lock_camera;
    }
    if audioplay::button_at(ctx, o, slot(4), theme::pal.surface, "Reset", true, "Reset camera", true) { render::reset_view(v.cam, true); }
    y += CONTROL_H + 6.0;
    if scene_mode {
        scene_row(ctx, o, ui::rect(x, y, w, SLIDER_ROW_H));
        y += SLIDER_ROW_H + 6.0;
    }
    if has_layers() { layer_row(ctx, o, ui::rect(x, y, w, CONTROL_H)); }
}

// Grid Auto,*,Auto,Auto spacing 6, as high as its slider: "Time", the hour
// slider (0..24), its hh:mm in 38 px of mono, the Water pill (Padding 10,0).
fn scene_row(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    let v .= view();
    let sf = audioplay::small(ctx);
    let label_w = ceil(ui::text_width(sf, "Time"));
    audioplay::text_at(ctx, sf, r.x, audioplay::centred_top(r.y, r.h, sf), "Time", theme::pal.subtle);
    let water_w = theme::button_w(theme::PILL, "", "Water");
    let water_x = r.x + r.w - water_w;
    let clock_x = water_x - 6.0 - 38.0;
    var t: u8[>..] = [];
    time_text(t, v.time_of_day);
    let mf = audioplay::mono(ctx);
    audioplay::text_at(ctx, mf, clock_x + 38.0 - ui::text_width(mf, t), audioplay::centred_top(r.y, r.h, mf), t, theme::pal.subtle);
    let sx = r.x + label_w + 6.0;
    time_slider(ctx, o, ui::rect(sx, r.y, max(20.0, clock_x - 6.0 - sx), r.h));
    audioplay::put(ctx, o, ui::rect(water_x, r.y + audioplay::round_even((r.h - CONTROL_H) * 0.5), water_w, CONTROL_H));
    if theme::pill(ctx, "", "Water", v.show_water, "Toggle water rendering") { v.show_water = !v.show_water; }
}

// Fluent's Slider over the hours 0..24, continuous as the C#'s double: a
// 2 px track, the accent up to a 20 px thumb whose centre runs 10 px in
// from the ends; pressing or dragging anywhere on it sets the hour.
fn time_slider(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    let v .= view();
    audioplay::put(ctx, o, r);
    let state, wr = ui::widget(ctx);
    guard state != ui::WIDGET_INVALID else { return; }
    let span = max(1.0, r.w - 20.0);
    let hot = state == ui::WIDGET_VALID && gate::hovering(ctx, r);
    if hot && gate::pressed(ctx, ui::BUTTON_LEFT) { time_dragging = true; }
    if time_dragging {
        if ui::input_is_mouse_down(ctx, ui::BUTTON_LEFT) {
            v.time_of_day = clamp((ui::input_mouse(ctx).pos.x - r.x - 10.0) / span, 0.0, 1.0) * 24.0;
        } else {
            time_dragging = false;
        }
    }
    let t = clamp(v.time_of_day as f32 / 24.0, 0.0, 1.0);
    let cx = r.x + 10.0 + t * span;
    let mid = r.y + audioplay::round_even(r.h * 0.5) - 1.0;
    let bg = theme::pal.surface;
    ui::fill_rect(ctx, ui::rect(r.x, mid, r.w, 2.0), 0.0, audioplay::over(bg, 102));
    ui::fill_rect(ctx, ui::rect(r.x, mid, cx - r.x, 2.0), 0.0, theme::sys_accent(255));
    ui::fill_rect(ctx, ui::rect(cx - 10.0, mid + 1.0 - 10.0, 20.0, 20.0), 10.0, theme::sys_accent(255));
    if hot { theme::show_tip(ctx, "Time of day (hours)"); }
}

// Grid Auto,* spacing 8: "Layer" and the LOD / mesh layer list.
fn layer_row(ctx: ui::Context, o: ui::Rect, r: ui::Rect) {
    let sf = audioplay::small(ctx);
    let label_w = ceil(ui::text_width(sf, "Layer"));
    audioplay::text_at(ctx, sf, r.x, audioplay::centred_top(r.y, r.h, sf), "Layer", theme::pal.subtle);
    var labels: u8[][>..] = [];
    for k in layer_triangles.len + 1 {
        var s: u8[>..] = [];
        layer_label(s, k);
        labels.push(copy(s));
    }
    var names: const u8[:][>..] = [];
    for l in labels { names.push(l); }
    var pick = layer;
    let cx = r.x + label_w + 8.0;
    if audioplay::combo_at(ctx, o, ui::rect(cx, r.y, r.x + r.w - cx, r.h), theme::pal.surface, names, pick, "Select LOD / mesh layer") {
        set_layer(pick);
    }
}

// The stats strip: its top edge, chrome, Padding 8,5, the 11 px lines
// (MeshStats, TextureStats and ArchiveInfo when set) spaced 2, and while
// loading a 60 px indeterminate bar (Margin 8,0,0,0).
fn stat_lines() -> i64 { 1 + (if texture_stats.len > 0 { 1 } else { 0 }) + (if archive_info.len > 0 { 1 } else { 0 }) }

fn stats_height(ctx: ui::Context) -> f32 {
    let n = stat_lines();
    return 1.0 + 5.0 + n * audioplay::line_box(audioplay::small(ctx)) + (n - 1) * 2.0 + 5.0;
}

var spinner: f32 = 0.0;

fn stats(ctx: ui::Context, r: ui::Rect) {
    audioplay::hline(ctx, r.x, r.y, r.w);
    let c = ui::rect(r.x, r.y + 1.0, r.w, r.h - 1.0);
    ui::fill_rect(ctx, c, 0.0, theme::pal.chrome);
    let sf = audioplay::small(ctx);
    let lh = audioplay::line_box(sf);
    let bar_w: f32 = if loading { 68.0 } else { 0.0 };
    var y = c.y + 5.0;
    fn line(text: const u8[:]) {
        var s: u8[>..] = [];
        audioplay::fit(s, sf, text, c.w - 16.0 - bar_w);
        audioplay::text_at(ctx, sf, c.x + 8.0, y, s, theme::pal.subtle);
        y += lh + 2.0;
    }
    line(mesh_stats);
    if texture_stats.len > 0 { line(texture_stats); }
    if archive_info.len > 0 { line(archive_info); }
    if loading {
        // IsIndeterminate: a short block sliding along a 60 px track.
        spinner = (spinner + 0.02) % 1.0;
        let tx = c.x + c.w - 8.0 - 60.0;
        let ty = c.y + audioplay::round_even((c.h - 4.0) * 0.5);
        ui::fill_rect(ctx, ui::rect(tx, ty, 60.0, 4.0), 2.0, audioplay::over(theme::pal.chrome, 51));
        ui::fill_rect(ctx, ui::rect(tx + spinner * 40.0, ty, 20.0, 4.0), 2.0, theme::sys_accent(255));
    }
}
