// How a 3D view takes the mouse (ModelViewport's pointer handlers), apart
// from gfx so the tests can drive it.

import std;
import vec;
import ui;
import gui.render.camera;
import gui.render.speed;
namespace render;

// Radians a pixel in First Person: with the mouse held by the view, and
// with a drag where it could not be held (ModelViewport's 0.0025, 0.004).
let LOCKED_LOOK: f32 = 0.0025;
let DRAG_LOOK: f32 = 0.004;

// What the view keeps between frames: a drag in progress, where it was
// last, and whether the view has the keyboard.
struct PointerState {
    dragging: bool = false,
    panning: bool = false,
    last: float2 = float2 { 0.0, 0.0 },
    focused: bool = false,
    wheel_rest: f32 = 0.0,          // fractions of a notch toward the next speed step
    // A control the page draws over the view: presses there are its own.
    keep_out: ui::Rect = ui::Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 },
}

fn over_view(s: PointerState, r: ui::Rect, m: Pointer) -> bool {
    inside(r, m.p) && !inside(s.keep_out, m.p) && m.in_window && !m.blocked
}

// One frame's mouse: where the pointer is (ui units), which buttons went
// down (left, right, middle), whether one is held, whether a double click
// came, the wheel's notches, whether a window, dialog or menu drawn above
// the view owns that point, and, for First Person, whether the view holds
// the mouse and how far it moved (pixels).
struct Pointer {
    p: float2,
    in_window: bool,
    pressed: bool[3],
    down: bool,
    double_click: bool,
    wheel: f32,
    blocked: bool,
    locked: bool = false,
    delta: float2 = float2 { 0.0, 0.0 },
}

// The keys that fly the camera, by gfx's names (ModelViewport's set).
let MOVE_KEYS = ["W", "Z", "Up", "S", "Down", "D", "Right", "A", "Q", "Left", "E", "Space", "C"];

// A key's bit in a view's taken_keys, 0 for one that does not fly it.
fn taken_bit(name: const u8[:]) -> u32 {
    for k, i in MOVE_KEYS { if k == name { return (1 as u32) << i; } }
    return 0;
}

// The movement from the keys held (down[i] for MOVE_KEYS[i]), less the ones
// `taken` claims for something else: the viewer steps files with its bound
// keys, which in the C# never reached the viewport.
fn moves_from(down: const bool[:], taken: u32) -> Keys {
    fn held(i: i64) -> bool { i < down.len && down[i] && ((taken >> i) & 1) == 0 }
    return Keys { forward: held(0) || held(1) || held(2), back: held(3) || held(4), right: held(5) || held(6),
                  left: held(7) || held(8) || held(9), up: held(10) || held(11), down: held(12), fast: false, slow: false };
}

fn inside(r: ui::Rect, p: float2) -> bool { p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h }

// A press over the view (at r) starts a drag and gives it the keyboard; a
// press elsewhere, or on something above it, takes the keyboard away. The
// wheel zooms and a double click resets over the view only. A drag that
// began in the view goes on wherever the pointer goes. True when the view
// asks to hold the mouse (First Person).
fn pointer_input(s: PointerState&, cam: Camera&, r: ui::Rect, m: Pointer) -> bool {
    if cam.first_person { return first_person_input(s, cam, r, m); }
    let over = over_view(s, r, m);
    for pressed, b in m.pressed {
        if !pressed { continue; }
        s.focused = over;
        if over {
            s.dragging = true;
            s.panning = b != 0;
            s.last = m.p;
        }
    }
    if over {
        if m.double_click { reset_view(cam); }
        if m.wheel != 0.0 { zoom(cam, m.wheel); }
    }
    if s.dragging {
        if !m.down {
            s.dragging = false;
        } else {
            drag(cam, m.p.x - s.last.x, m.p.y - s.last.y, s.panning);
            s.last = m.p;
        }
    }
    return false;
}

// First Person: the mouse held by the view looks around. Until it is held,
// a left press over the view asks for it and, should holding fail, a left
// drag looks instead; no button pans or orbits. The wheel steps the speed.
fn first_person_input(s: PointerState&, cam: Camera&, r: ui::Rect, m: Pointer) -> bool {
    if m.locked {
        s.dragging = false;
        s.focused = true;
        look(cam, m.delta.x, m.delta.y, LOCKED_LOOK);
        if m.wheel != 0.0 { wheel_speed(s.wheel_rest, m.wheel); }
        return false;
    }
    let over = over_view(s, r, m);
    var lock = false;
    for pressed, b in m.pressed {
        if !pressed { continue; }
        s.focused = over;
        if over && b == 0 {
            lock = true;
            s.dragging = true;
            s.panning = false;
            s.last = m.p;
        }
    }
    if over && m.wheel != 0.0 { wheel_speed(s.wheel_rest, m.wheel); }
    if s.dragging {
        if !m.down {
            s.dragging = false;
        } else {
            look(cam, m.p.x - s.last.x, m.p.y - s.last.y, DRAG_LOOK);
            s.last = m.p;
        }
    }
    return lock;
}
