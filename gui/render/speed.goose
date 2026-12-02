// How fast the movement keys fly the camera, in every 3D view: a preset
// factor on the original's speed, kept in viewspeed.txt. Shift and Ctrl
// still multiply it by 4 and 0.25. The C#'s First-Person speed, which its
// wheel changed 1.25 times a notch from 0.1 to 30, is this same setting:
// there the wheel steps through the presets, so one speed serves both.

import std;
import math;
import gui.stores.view_speed;
namespace render;

let SPEEDS: f32[9] = [0.1, 0.25, 0.5, 1.0, 2.0, 4.0, 8.0, 16.0, 32.0];
let SPEED_LABELS = ["Speed 0.1x", "Speed 0.25x", "Speed 0.5x", "Speed 1x", "Speed 2x", "Speed 4x", "Speed 8x",
                    "Speed 16x", "Speed 32x"];
let DEFAULT_SPEED = 3;

var speed_index: i64 = 3;
var speed_loaded = false;

// The preset nearest to `v` by ratio, so a hand-edited file still lands on one.
fn nearest_speed(v: f64) -> i64 {
    if !is_finite(v) || v <= 0.0 { return DEFAULT_SPEED; }
    var best = DEFAULT_SPEED;
    var best_d = INF;
    for s, i in SPEEDS {
        let d = abs(log(v / s));
        if d < best_d {
            best_d = d;
            best = i;
        }
    }
    return best;
}

fn current_speed() -> i64 {
    if !speed_loaded {
        speed_index = nearest_speed(stores::load_view_speed());
        speed_loaded = true;
    }
    return speed_index;
}

// The factor apply_movement takes.
fn speed_scale() -> f32 { SPEEDS[current_speed()] }

fn set_speed(i: i64) {
    let k = clamp(i, 0, SPEEDS.len - 1);
    if k == current_speed() { return; }
    speed_index = k;
    stores::save_view_speed(SPEEDS[k]);
}

// The wheel over a view in First Person, `wheel` notches this frame: each
// whole notch steps one preset; a touchpad's fractions of a notch add up in
// `rest` until they make one.
fn wheel_speed(rest: f32&, wheel: f32) {
    rest += wheel;
    let notches = rest as! i64;
    if notches == 0 { return; }
    rest -= notches;
    set_speed(current_speed() + notches);
}
