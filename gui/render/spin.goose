// Auto-rotate (ModelViewport's AutoRotate): the camera turns slowly about
// its target. Orbiting, panning or flying pauses it; 1.5 s after the last of
// that it eases back in along a cubic bezier. The wheel and losing the
// window's focus do not pause it. Free of gfx so the tests can drive it.

import std;
import math;
import gui.render.camera;
namespace render;

let SPIN_SPEED: f32 = 0.35;             // radians a second
let SPIN_RESUME_DELAY: f64 = 1.5;
let SPIN_RAMP: f64 = 1.6;               // the ease back in after a pause
let SPIN_TOGGLE_RAMP: f64 = 0.9;        // the ease in when switched on

struct Spin {
    on: bool = false,
    resume_at: f64 = 0.0,
    ramp: f64 = SPIN_TOGGLE_RAMP,
}

fn set_spin(s: Spin&, on: bool, now: f64) {
    if s.on == on { return; }
    s.on = on;
    if on {
        s.resume_at = now;
        s.ramp = SPIN_TOGGLE_RAMP;
    }
}

// CSS's cubic-bezier(x1, y1, x2, y2) at x: Newton steps find the curve's
// parameter for x, which then gives y.
fn cubic_bezier_ease(x: f32, x1: f32, y1: f32, x2: f32, y2: f32) -> f32 {
    if x <= 0.0 { return 0.0; }
    if x >= 1.0 { return 1.0; }
    var u = x;
    for i in 5 {
        let inv = 1.0 - u;
        let bx = 3.0 * inv * inv * u * x1 + 3.0 * inv * u * u * x2 + u * u * u;
        let dbx = 3.0 * inv * inv * x1 + 6.0 * inv * u * (x2 - x1) + 3.0 * u * u * (1.0 - x2);
        if abs(dbx) < 1e-5 { break; }
        u = clamp(u - (bx - x) / dbx, 0.0, 1.0);
    }
    let inv = 1.0 - u;
    return 3.0 * inv * inv * u * y1 + 3.0 * inv * u * u * y2 + u * u * u;
}

// One frame of dt seconds at `now`. `interacting` is a drag, a held
// movement key or First Person this frame: it holds the spin off and puts
// the resume 1.5 s ahead. True when the camera turned.
fn spin_step(s: Spin&, cam: Camera&, now: f64, dt: f32, interacting: bool) -> bool {
    if !s.on { return false; }
    if interacting {
        s.resume_at = now + SPIN_RESUME_DELAY;
        s.ramp = SPIN_RAMP;
        return false;
    }
    if now < s.resume_at { return false; }
    let t = if s.ramp > 0.0 { clamp((now - s.resume_at) / s.ramp, 0.0, 1.0) as f32 } else { 1.0 };
    cam.yaw += dt * SPIN_SPEED * cubic_bezier_ease(t, 0.42, 0.0, 0.58, 1.0);
    return true;
}
