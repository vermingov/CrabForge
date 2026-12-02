// The viewport as a widget: takes the next place in the current ui row,
// takes mouse and keys over it as ModelViewport's pointer and key handlers
// did, draws its view into its target and shows that as an image.

import std;
import vec;
import math;
import gfx;
import ui;
import gui.render.camera;
import gui.render.mesh_data;
import gui.render.gpu;
import gui.render.speed;
import gui.render.pointer;
import gui.render.spin;
import gui.gate;
import core.model.mesh;
namespace render;


fn ctrl_held() -> bool { gfx::key_down("Left Ctrl") || gfx::key_down("Right Ctrl") }
fn alt_held() -> bool { gfx::key_down("Left Alt") || gfx::key_down("Right Alt") }

fn held_keys(v: View) -> Keys {
    if alt_held() || (ctrl_held() && (gfx::key_down("S") || gfx::key_down("E"))) { return Keys { slow: ctrl_held(), .. }; }
    var down: bool[13] = [false; 13];
    for k, i in MOVE_KEYS { down[i] = gfx::key_down(k); }
    var keys = moves_from(down, v.taken_keys);
    keys.fast = gfx::key_down("Left Shift") || gfx::key_down("Right Shift");
    keys.slow = ctrl_held();
    return keys;
}

fn pointer_now(scale: f32, id: i64) -> Pointer {
    let px = gfx::mouse_pos();
    let p = float2 { px.x / scale, px.y / scale };
    let locked = mouse_holder == id;
    var double_click = false;
    for e in gfx::events() {
        if e.kind == gfx::EVENT_MOUSE_BUTTON && e.down && e.clicks == 2 { double_click = true; }
    }
    return Pointer {
        p: p,
        in_window: gfx::mouse_in_window(),
        pressed: [gfx::mouse_pressed(gfx::MOUSE_LEFT), gfx::mouse_pressed(gfx::MOUSE_RIGHT), gfx::mouse_pressed(gfx::MOUSE_MIDDLE)],
        down: gfx::mouse_down(gfx::MOUSE_LEFT) || gfx::mouse_down(gfx::MOUSE_RIGHT) || gfx::mouse_down(gfx::MOUSE_MIDDLE),
        double_click: double_click,
        wheel: gfx::mouse_wheel(),
        blocked: !locked && gate::blocked(p),
        locked: locked,
        delta: if locked { gfx::mouse_delta() } else { float2 { 0.0, 0.0 } },
    };
}

// The view holding the mouse for First Person, -1 for none, and whether it
// was drawn this frame: a view no longer drawn (another page, the viewer
// closed) lets go of it at the end of the frame.
var mouse_holder: i64 = -1;
var holder_seen = false;

fn hold_mouse(id: i64) {
    if gfx::set_mouse_relative(true) { mouse_holder = id; holder_seen = true; }
}

fn release_mouse() {
    if mouse_holder < 0 { return; }
    mouse_holder = -1;
    gfx::set_mouse_relative(false);
}

// Once a frame after every view is drawn.
fn end_frame() {
    if mouse_holder >= 0 && !holder_seen { release_mouse(); }
    holder_seen = false;
}

// First Person on or off in view `v`; off lets go of the mouse too.
fn set_first_person(v: View&, on: bool) {
    set_first_person(v.cam, on);
    if !on && mouse_holder >= 0 && !views[mouse_holder].cam.first_person { release_mouse(); }
}

fn auto_rotate(v: View) -> bool { v.spin.on }
fn set_auto_rotate(v: View&, on: bool) { set_spin(v.spin, on, gfx::time()); }

// F and Escape over a view with the keyboard, as ModelViewport's OnKeyDown:
// F toggles First Person and holds the mouse for it, Escape lets go of the
// mouse (First Person stays).
fn view_keys(v: View&, id: i64) {
    if v.window_keys { return; }
    for e in gfx::events() {
        if e.kind != gfx::EVENT_KEY || !e.down { continue; }
        let key = gfx::key_name(e.scancode);
        if key == "Escape" && mouse_holder == id {
            release_mouse();
        } else if key == "F" && (e.mods & (gfx::MOD_SHIFT | gfx::MOD_CTRL | gfx::MOD_ALT | gfx::MOD_GUI)) == 0 {
            set_first_person(v, !v.cam.first_person);
            if v.cam.first_person { hold_mouse(id); }
        }
    }
}

// F and Escape for view `id` from the window holding it, which takes them
// whatever has the keys (MainWindow's tunnelling handler, C# 0.11.0): F
// toggles First Person and gives the view the keys; in First Person,
// Escape leaves it. True when a key was taken or the view still flies:
// then the window's other keys stand back and leave the rest to the view.
fn window_first_person_keys(id: i64) -> bool {
    let v .= views[id];
    var took = false;
    for e in gfx::events() {
        if e.kind != gfx::EVENT_KEY || !e.down { continue; }
        let key = gfx::key_name(e.scancode);
        if key == "F" && (e.mods & (gfx::MOD_SHIFT | gfx::MOD_CTRL | gfx::MOD_ALT | gfx::MOD_GUI)) == 0 {
            set_first_person(v, !v.cam.first_person);
            if v.cam.first_person { v.pointer.focused = true; }
            took = true;
        } else if key == "Escape" && v.cam.first_person {
            set_first_person(v, false);
            took = true;
        }
    }
    return took || v.cam.first_person;
}

// Mouse and keys for view `id`, whose image is at r (ui units). True when
// the user moved the camera this frame, which holds off auto-rotate.
fn take_input(ctx: ui::Context, v: View&, id: i64, r: ui::Rect, scale: f32, dt: f32) -> bool {
    let keys_free = !ui::wants_keyboard(ctx) && !gate::keys_blocked() && gfx::focused();
    // A dialog or menu opened over the view needs the pointer back; gfx
    // itself lets go of it when the window loses focus.
    if mouse_holder == id && (!keys_free || !gfx::mouse_relative()) { release_mouse(); }
    if mouse_holder == id { holder_seen = true; }
    if pointer_input(v.pointer, v.cam, r, pointer_now(scale, id)) && keys_free { hold_mouse(id); }
    var moved = false;
    if v.pointer.focused && keys_free {
        view_keys(v, id);
        moved = apply_movement(v.cam, held_keys(v), dt, speed_scale());
    }
    return moved || v.pointer.dragging || v.cam.first_person;
}

// The view `id` in the next place of the current row: polled uploads,
// input, its frame, and its image. Returns where it is, for overlays.
fn view_widget(ctx: ui::Context, id: i64) -> ui::Rect {
    let start = gfx::time();
    poll();
    let state, r = ui::widget(ctx);
    if state == ui::WIDGET_INVALID || r.w < 1.0 || r.h < 1.0 { return r; }
    let v .= views[id];
    let dt = clamp(start - v.last_frame, 0.0, 0.1) as f32;
    v.last_frame = start;
    let scale = ui::scale(ctx);
    let interacting = take_input(ctx, v, id, r, scale, dt);
    spin_step(v.spin, v.cam, start, dt, interacting);
    // Truncated, as the original's (int)(Bounds.Width * scale).
    let w = max(1, (r.w * scale) as! i64);
    let h = max(1, (r.h * scale) as! i64);
    let drawn = render_view(id, w, h);
    ui::draw_image(ctx, r, ui::texture_image(v.resolve), ui::rgb(255, 255, 255));
    update_stats(v, gfx::time(), (gfx::time() - start) * 1000.0, drawn);
    return r;
}

// A model the viewer decoded on the main thread: shown in view `id`, the
// camera fitted to it.
fn show_mesh_set(id: i64, s: const model::MeshSet&) {
    let m = mesh_set_message(s, id);
    upload(m);
}

// Starts a new generation in view `id`: messages sent for older ones are
// ignored when they arrive. What the view shows stays until replaced.
fn begin_generation(id: i64) -> i64 {
    views[id].generation += 1;
    return views[id].generation;
}
