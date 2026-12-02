// The viewport's camera (the camera half of Controls/ModelViewport.cs): an
// orbit around a target for models, an aerial orbit for scenes, a fly
// camera for map streaming, the matrices of a frame, frustum culling and
// the texture detail a distance asks for. Kept free of the GPU so the
// tests can drive it. World space here is y-up; the game's z-up positions
// go through to_y_up and MODEL_Z_UP.

import std;
import vec;
import mat;
import math;
import gui.render.camera_store;
namespace render;

let SMALL_DISTANCE: f32 = 120.0;
let DETAIL_RANGE: f32 = 400.0;
let DETAIL_SCALE: f32 = 128.0 * 512.0;
let DETAIL_MAX: u32 = 1024;
let FOV: f32 = 0.8;
let PITCH_LIMIT: f32 = 1.55;

// Game space (z up) into view space (y up): x stays, y = z, z = -y.
let MODEL_Z_UP: float4x4 = [float4 { 1.0, 0.0, 0.0, 0.0 }, float4 { 0.0, 0.0, -1.0, 0.0 },
                            float4 { 0.0, 1.0, 0.0, 0.0 }, float4 { 0.0, 0.0, 0.0, 1.0 }];

fn to_y_up(z_up: float3) -> float3 { float3 { z_up.x, z_up.z, -z_up.y } }
fn to_z_up(y_up: float3) -> float3 { float3 { y_up.x, -y_up.z, y_up.y } }

struct Camera {
    center: float3 = float3 { 0.0, 0.0, 0.0 },
    radius: f32 = 1.0,
    yaw: f32 = 0.7,
    pitch: f32 = 0.45,
    distance: f32 = 3.0,
    pan: float3 = float3 { 0.0, 0.0, 0.0 },
    scene: bool = false,            // a whole scene is shown, not one model
    aerial: bool = false,
    streaming: bool = false,
    has_model_camera: bool = false,
    lock_camera: bool = false,
    use_saved_camera: bool = false,
    view_radius: f32 = 3000.0,
    ground_y: f32 = 0.0,
    // The First-Person fly camera: the eye itself moves, looking along yaw
    // and pitch, and the orbit's distance waits for it to end.
    first_person: bool = false,
    fp_pos: float3 = float3 { 0.0, 0.0, 0.0 },
}

// One frame's matrices and what culling needs.
struct Frame {
    eye: float3,
    target: float3,
    view_proj: float4x4,
    mvp: float4x4,
    far: f32,
    planes: float4[6],
}

// From the target towards the eye.
fn back_of(c: Camera) -> float3 { float3 { cos(c.pitch) * sin(c.yaw), sin(c.pitch), cos(c.pitch) * cos(c.yaw) } }

fn target_of(c: Camera) -> float3 { if c.first_person { c.fp_pos - back_of(c) } else { c.center + c.pan } }

fn eye_of(c: Camera) -> float3 { if c.first_person { c.fp_pos } else { c.center + c.pan + back_of(c) * c.distance } }

// Into First Person the eye stays where the orbit had it; out of it, the
// orbit's target goes to the point the eye looks at, the orbit's distance
// ahead, so the view does not jump either way.
fn set_first_person(c: Camera&, on: bool) {
    if c.first_person == on { return; }
    if on {
        c.fp_pos = eye_of(c);
    } else {
        c.pan = c.fp_pos - back_of(c) * c.distance - c.center;
    }
    c.first_person = on;
}

fn reset_view(c: Camera&) {
    c.yaw = 0.7;
    c.pan = float3_0;
    if (c.scene || c.streaming) && c.aerial {
        c.pitch = 0.75;
        c.distance = c.radius * 2.2;
    } else if c.scene {
        c.pitch = 0.15;
        c.distance = min(3.0, c.radius * 0.5);
    } else {
        c.pitch = 0.45;
        c.distance = c.radius * 2.6;
        c.has_model_camera = true;
    }
}

fn begin_streaming(c: Camera&, z_up_target: float3, view_radius: f32, camera_radius: f32 = 0.0) {
    c.streaming = true;
    c.aerial = true;
    c.view_radius = view_radius;
    c.ground_y = z_up_target.z;
    c.center = to_y_up(z_up_target);
    c.radius = if camera_radius > 0.0 { camera_radius } else { clamp(view_radius * 0.25, 40.0, 140.0) };
    reset_view(c);
}

// A scene with a focus (x, y, z, radius in game space): an aerial orbit of it.
fn fit_focus(c: Camera&, focus: float4) {
    c.scene = true;
    c.streaming = false;
    c.center = to_y_up(float3 { focus.x, focus.y, focus.z });
    c.radius = focus.w;
    c.aerial = true;
    reset_view(c);
}

// Fits the camera to bounds already in y-up space (FitCamera without a
// focus). `scene` is whether a scene, not a single model, is shown.
fn fit_bounds(c: Camera&, lo: float3, hi: float3, scene: bool) {
    c.scene = scene;
    c.aerial = false;
    if lo.x > hi.x { return; }
    let old_radius = c.radius;
    c.center = (lo + hi) * 0.5;
    c.radius = max(0.01, length(hi - lo) * 0.5);
    if !scene && !c.streaming {
        if c.lock_camera && c.has_model_camera {
            let zoom_factor = if old_radius > 1e-4 { c.distance / old_radius } else { 2.6 };
            let s = if old_radius > 1e-4 { c.radius / old_radius } else { 1.0 };
            c.distance = max(0.05, c.radius * zoom_factor);
            c.pan = c.pan * s;
            return;
        }
        if c.use_saved_camera {
            let saved, ok = load_camera();
            if ok {
                c.yaw = saved.yaw;
                c.pitch = clamp(saved.pitch, -PITCH_LIMIT, PITCH_LIMIT);
                c.distance = max(0.05, c.radius * clamp(saved.zoom_factor, 0.05, 40.0));
                c.pan = float3 { saved.pan_x, saved.pan_y, saved.pan_z } * c.radius;
                c.has_model_camera = true;
                return;
            }
        }
    }
    reset_view(c);
}

fn save_current_camera(c: Camera) {
    let zoom_factor = if c.radius > 1e-4 { c.distance / c.radius } else { 2.6 };
    let rel = if c.radius > 1e-4 { c.pan / c.radius } else { float3_0 };
    save_camera(SavedCamera { yaw: c.yaw, pitch: c.pitch, zoom_factor: zoom_factor,
                              pan_x: rel.x, pan_y: rel.y, pan_z: rel.z });
}

fn reset_view(c: Camera&, clear_saved: bool) {
    if clear_saved { clear_camera(); }
    reset_view(c);
}

// A drag of dx, dy pixels: turns the camera, or pans it with the right or
// middle button.
fn drag(c: Camera&, dx: f32, dy: f32, panning: bool) {
    if panning {
        let right = float3 { cos(c.yaw), 0.0, -sin(c.yaw) };
        let k = c.distance * 0.0015;
        if c.streaming {
            let ahead = -float3 { sin(c.yaw), 0.0, cos(c.yaw) };
            c.pan = c.pan + (-right * dx + ahead * dy) * k;
        } else {
            c.pan = c.pan + (-right * dx + float3 { 0.0, 1.0, 0.0 } * dy) * k;
        }
    } else {
        look(c, dx, dy, 0.008);
    }
}

// Turns the camera by dx, dy pixels at `k` radians a pixel.
fn look(c: Camera&, dx: f32, dy: f32, k: f32) {
    c.yaw -= dx * k;
    c.pitch = clamp(c.pitch + dy * k, -PITCH_LIMIT, PITCH_LIMIT);
}

// The wheel turned by `wheel` notches this frame (positive: away from the
// user, zooming in): 1.1 times nearer per notch, as the original's one step
// per wheel event, and a fraction of a step for a touchpad's fraction of a
// notch, so a scroll gesture zooms in proportion to its length.
fn zoom(c: Camera&, wheel: f32) {
    let most = if c.streaming { max(4000.0, c.view_radius * 0.8) } else { c.radius * 40.0 };
    c.distance = clamp(c.distance * pow(1.1 as f32, -wheel), min(c.radius * 0.05, 1.0), most);
}

// The movement keys held this frame, as ModelViewport's key set has them.
struct Keys {
    forward: bool, back: bool, right: bool, left: bool, up: bool, down: bool, fast: bool, slow: bool,
}

fn any_move(k: Keys) -> bool { k.forward || k.back || k.right || k.left || k.up || k.down }

// Flies the target, or in First Person the eye; false when no movement key
// is held. `scale` is the views' speed setting, a factor on the original's
// speed. In First Person, Ctrl goes down rather than slower and Shift is
// 3.5 times faster rather than 4.
fn apply_movement(c: Camera&, k: Keys, dt: f32, scale: f32 = 1.0) -> bool {
    let forward = -back_of(c);
    let up = float3 { 0.0, 1.0, 0.0 };
    let right = normalize(cross(forward, up));
    var move = float3_0;
    if k.forward { move = move + forward; }
    if k.back { move = move - forward; }
    if k.right { move = move + right; }
    if k.left { move = move - right; }
    if k.up { move = move + up; }
    if k.down || (c.first_person && k.slow) { move = move - up; }
    if move.x == 0.0 && move.y == 0.0 && move.z == 0.0 { return false; }
    if c.first_person {
        let base_speed = if c.streaming { 10.0 } else { max(c.radius * 0.25, 2.5) };
        let speed = base_speed * scale * (if k.fast { 3.5 } else { 1.0 });
        c.fp_pos = c.fp_pos + normalize(move) * (speed * dt);
        return true;
    }
    let base_speed = if c.streaming { 2.5 * clamp(c.distance, 2.0, 40.0) } else { max(c.radius * 0.35, 2.0) };
    let speed = base_speed * scale * (if k.fast { 4.0 } else { 1.0 }) * (if k.slow { 0.25 } else { 1.0 });
    c.pan = c.pan + normalize(move) * (speed * dt);
    return true;
}

fn frame_of(c: Camera, w: i64, h: i64) -> Frame {
    let target = target_of(c);
    let eye = eye_of(c);
    let view = look_at(eye, target, float3 { 0.0, 1.0, 0.0 });
    let near = if c.first_person { 0.05 } else { max(c.distance * 0.005, 0.05) };
    let far = if c.streaming { c.distance + max(7000.0, c.view_radius * 1.2) } else { c.distance + c.radius * 4.0 };
    let proj = perspective(FOV, w as f32 / max(h, 1), near, far);
    let vp = mul(proj, view);
    return Frame { eye: eye, target: target, view_proj: vp, mvp: mul(vp, MODEL_Z_UP), far: far,
                   planes: frustum_planes(vp) };
}

// The six planes (left, right, bottom, top, near, far) of a view-projection
// into clip depth 0..1, normalized so a dot gives a distance.
fn frustum_planes(m: float4x4) -> float4[6] {
    let r0 = row(m, 0);
    let r1 = row(m, 1);
    let r2 = row(m, 2);
    let r3 = row(m, 3);
    var planes: float4[6] = [r3 + r0, r3 - r0, r3 + r1, r3 - r1, r2, r3 - r2];
    for &p in planes {
        let len = length(xyz(p));
        if len > 0.0 { p = p / len; }
    }
    return planes;
}

fn in_view(planes: float4[6], eye: float3, c: float3, radius: f32, small: bool) -> bool {
    if is_inf(radius) { return true; }
    if small && distance(c, eye) - radius > SMALL_DISTANCE { return false; }
    for p in planes {
        if p.x * c.x + p.y * c.y + p.z * c.z + p.w < -radius { return false; }
    }
    return true;
}

// The texture size worth streaming for something this far from the eye: 0
// when out of the detail range, else a power of two up to DETAIL_MAX.
fn detail_for(eye: float3, center: float3, radius: f32) -> u32 {
    if !is_finite(radius) { return 0; }
    let d = max(distance(eye, center) - radius, 1.0);
    if d > DETAIL_RANGE { return 0; }
    let texels = min(DETAIL_SCALE / d, DETAIL_MAX);
    if texels < 1.0 { return 0; }
    return (1 as u32) << (log2(texels) as! u32);   // truncates, as the C# (int)Math.Log2 does
}

// What the world page hears of the camera while streaming: where the eye is
// in game space and how high the eye is over the start point's ground.
fn eye_z_up(f: Frame) -> float3 { to_z_up(f.eye) }
fn eye_height(c: Camera, f: Frame) -> f32 { max(0.0, f.eye.y - c.ground_y) }
