// The 3D viewport's GPU-free logic: camera, culling, texture detail,
// atmosphere.
import std;
import vec;
import mat;
import math;
import tests.check;
import gui.render.camera;
import gui.render.atmosphere;
import gui.render.streaming;
import gui.render.mesh_data;
import core.model.mesh;
import core.ttpf.format;
import core.ttpf.decoder;
import core.world.map_grid;
import ui;
import gui.theme;
import gui.icons;
import gui.render.overlay;
import os;
import gui.render.speed;
import gui.render.pointer;
import gui.render.spin;
import gui.render.shaders;
import core.bytes;
import gui.stores.textmap;
import gui.stores.view_speed;
namespace gui_render_test;

fn near(a: f32, b: f32, eps: f32 = 1e-3) -> bool { abs(a - b) <= eps }

fn camera() {
    var c = render::Camera { .. };
    render::fit_bounds(c, float3 { -1.0, -1.0, -1.0 }, float3 { 1.0, 1.0, 1.0 }, false);
    check::that(near(c.radius, sqrt(3.0 as f32)), "fit: radius is half the diagonal");
    check::that(near(c.distance, c.radius * 2.6), "fit: model orbit at 2.6 radii");
    check::that(c.has_model_camera, "fit: a model camera");

    let f = render::frame_of(c, 800, 600);
    check::that(near(distance(f.eye, f.target), c.distance), "eye at the orbit distance");
    check::that(render::in_view(f.planes, f.eye, float3_0, 0.5, false), "the target is in view");
    check::that(!render::in_view(f.planes, f.eye, f.eye - (f.target - f.eye) * 10.0, 0.5, false),
                "behind the eye is culled");
    check::that(render::in_view(f.planes, f.eye, f.eye - (f.target - f.eye) * 10.0, INF, false),
                "an infinite radius is never culled");
    let far_small = f.target + normalize(f.target - f.eye) * 500.0;
    check::that(!render::in_view(f.planes, f.eye, far_small, 1.0, true), "small things past 120 m are culled");

    let before = c.distance;
    render::zoom(c, 1.0);
    check::that(near(c.distance, before / 1.1), "wheel up zooms in by 1.1");
    render::drag(c, 0.0, 10000.0, false);
    check::that(near(c.pitch, 1.55), "pitch is clamped");

    var w = render::Camera { .. };
    render::begin_streaming(w, float3 { 100.0, 200.0, 30.0 }, 3000.0);
    check::that(near(w.radius, 140.0) && w.streaming && w.aerial, "streaming: radius clamped to 140");
    check::that(near(w.center.x, 100.0) && near(w.center.y, 30.0) && near(w.center.z, -200.0), "streaming: z-up target in y-up");
    let wf = render::frame_of(w, 640, 480);
    check::that(near(wf.far, w.distance + 7000.0), "streaming far plane");
    let back = render::to_z_up(render::to_y_up(float3 { 1.0, 2.0, 3.0 }));
    check::that(near(back.x, 1.0) && near(back.y, 2.0) && near(back.z, 3.0), "z-up round trip");

    let keys = render::Keys { forward: true, .. };
    let at = w.pan;
    check::that(render::apply_movement(w, keys, 0.5), "a held key moves");
    check::that(distance(at, w.pan) > 1.0, "the fly camera moved");
    check::that(!render::apply_movement(w, render::Keys { .. }, 0.5), "no key, no move");
}

fn detail() {
    let eye = float3_0;
    check::eq(render::detail_for(eye, float3 { 500.0, 0.0, 0.0 }, 1.0), 0, "out of range: no detail");
    check::eq(render::detail_for(eye, float3 { 65.0, 0.0, 0.0 }, 1.0), 1024, "close: the cap");
    check::eq(render::detail_for(eye, float3 { 257.0, 0.0, 0.0 }, 1.0), 256, "256 m: 256 texels");
    check::eq(render::detail_for(eye, float3 { 301.0, 0.0, 0.0 }, 1.0), 128, "300 m: 128 texels");
}

fn atmosphere() {
    let noon = render::atmosphere_at(13.0);
    check::that(noon.sun.y > 0.5 && noon.night < 0.01, "noon: sun high, no night");
    let night = render::atmosphere_at(23.0);
    check::that(night.sun.y < 0.0 && night.night > 0.9, "23:00: sun down, night");
    check::that(night.light.y > 0.2, "night light is the moon");
    let dusk = render::atmosphere_at(18.25);
    check::that(dusk.horizon.x > dusk.horizon.z, "sunset horizon is warm");
}

fn streaming() {
    let cells: i32[4] = [0, -1, 523, -80000];
    var round_trip = true;
    for x in cells {
        for y in cells {
            for t in 7 {
                let c = render::Chunk { cell: world::GridCell { x: x, y: y }, tier: t };
                let back = render::chunk_at(render::chunk_key(c));
                if back.cell.x != x || back.cell.y != y || back.tier != t { round_trip = false; }
            }
        }
    }
    check::that(round_trip, "chunk keys round-trip, negative cells included");

    let p = render::StreamPos { camera: float2 { 100.0, 100.0 }, height: 10.0, radius: 3000.0 };
    let here = world::GridCell { x: 0, y: 0 };
    fn key(cell: world::GridCell, tier: i64) -> i64 { render::chunk_key(render::Chunk { cell: cell, tier: tier }) }
    check::that(render::rendered(p, key(here, render::TIER_DETAIL), 0.0), "the camera's own cell shows small models");
    check::that(render::rendered(p, key(here, render::TIER_FAR), 0.0), "and big ones");
    check::that(!render::rendered(p, key(world::GridCell { x: 0, y: 0 }, render::TIER_LOD), 0.0), "LOD is not drawn under the camera");
    check::that(!render::rendered(p, key(world::GridCell { x: 3, y: 0 }, render::TIER_DETAIL), 0.0), "small models stop at 120 m");
    check::that(render::rendered(p, key(world::GridCell { x: 1, y: 0 }, render::TIER_NEAR), 0.0), "medium models reach 220 m");
    check::that(render::rendered(p, key(world::GridCell { x: 1, y: 0 }, render::TIER_LOD), 0.0), "LOD cells past 300 m");
    check::that(!render::rendered(p, key(world::GridCell { x: 2, y: 0 }, render::TIER_LOD), 0.0), "LOD hands over to SLOD1 past 700 m");
    check::that(!render::rendered(p, key(world::GridCell { x: 6, y: 0 }, render::TIER_FAR), 0.0), "HD hands over to LOD");
    check::that(!render::rendered(p, key(world::GridCell { x: 20, y: 0 }, render::TIER_SLOD3), 0.0), "nothing past the view radius");
    check::that(render::rendered(render::StreamPos { camera: float2_0, height: 10.0, radius: 3000.0 },
                                 key(world::GridCell { x: 0, y: 0 }, render::TIER_FAR), render::HD_RADIUS),
                "hysteresis keeps a chunk a little longer");
    check::eq(render::level_of(render::TIER_SLOD2), 3, "SLOD2 is level 3");
    check::eq(render::hd_tier_of(2.0), render::TIER_DETAIL, "a 2 m model is detail");
    check::eq(render::hd_tier_of(30.0), render::TIER_FAR, "a 30 m model is far");
    check::that(render::overlaps(key(world::GridCell { x: 1, y: 1 }, render::TIER_FAR), key(world::GridCell { x: 0, y: 0 }, render::TIER_LOD)),
                "an HD cell lies in its LOD parent");
    check::that(!render::overlaps(key(world::GridCell { x: 2, y: 0 }, render::TIER_FAR), key(world::GridCell { x: 0, y: 0 }, render::TIER_LOD)),
                "and not in its neighbour");
    check::eq(render::reach_of(p, 0), 900.0, "HD cells are looked for up to the LOD band plus a cell and a half");
}

fn mesh_data() {
    var s = model::MeshSet {};
    var m = model::Mesh { vertex_count: 3, index_count: 6 };
    m.uv_slots.push(3);
    m.uv_first.push(0);
    s.positions.append([float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 2.0, 0.0 }]);
    s.normals.append([float3_0, float3_0, float3_0]);
    s.uvs.append([float2_0, float2 { 1.0, 0.0 }, float2 { 0.0, 1.0 }]);
    s.indices.append([0, 1, 2, 0, 1, 9]);
    s.meshes.push(m);
    let msg = render::mesh_set_message(s, 3);
    check::eq(msg.parts.len, 1, "one part per mesh");
    check::eq(msg.vertices.len, 3 * render::STRIDE, "nine words a vertex");
    check::eq(msg.indices.len, 3, "a triangle naming a missing vertex is dropped");
    check::that(msg.key == render::SINGLE_KEY && msg.view == 3, "a single model for view 3");
    check::that(msg.hi == float3 { 1.0, 2.0, 0.0 } && msg.lo == float3_0, "bounds of the vertices");
    check::eq(msg.vertices[3], 0x7f0000 | 0x7f000000, "the face normal (+z) packed with full alpha");
    check::that(msg.parts.len == 1 && msg.parts[0].texture == -1 && !msg.parts[0].blend, "untextured, opaque");

    // A texture with its own compressed mips goes as those, one without as its pixels.
    var d = ttpf::DecodedTexture { width: 8, height: 4, key: 5, .. };
    push_n(d.rgba, 200 as u8, 8 * 4 * 4);
    var chain = ttpf::MipChain { format: ttpf::TtpfFormat.Bc1, width: 8, height: 4, .. };
    push_n(chain.data, 1 as u8, 16);
    chain.level_ends.push(16);
    push_n(chain.data, 2 as u8, 8);
    chain.level_ends.push(24);
    s.meshes[0].texture = model::push_texture(s, d, chain);
    let none = ttpf::MipChain { .. };
    d.key = 6;
    s.meshes[0].normal_map = model::push_texture(s, d, none);
    let tex = render::mesh_set_message(s, 3);
    check::eq(tex.textures.len, 2, "both textures sent");
    if tex.textures.len == 2 {
        let a = tex.textures[0];
        check::that(a.format == ttpf::TtpfFormat.Bc1 && a.levels == 2 && a.bytes == 24, "the chained texture goes as its two BC1 levels");
        check::that(tex.pixels[a.first] == 1 && tex.pixels[a.first + 23] == 2, "the chain's bytes are sent");
        let b = tex.textures[1];
        check::that(b.format == ttpf::TtpfFormat.Rgba8 && b.bytes == 8 * 4 * 4 && tex.pixels[b.first] == 200, "the other goes as RGBA8");
    }
}

fn fitting() {
    if theme::fonts.atlas.id == 0 { theme::fonts = theme::load_fonts(1.0); }
    let f = theme::fonts.text;
    check::that(render::fit_text(f, "short", 200.0) == "short", "text that fits is kept whole");
    let long = str(icons::MAP, "  xa_some_very_long_map_block_name_that_does_not_fit_01");
    let cut = render::fit_text(f, long, 120.0);
    check::that(ends_with(cut, render::ELLIPSIS), "a long name ends in an ellipsis");
    check::that(ui::text_width(f, cut) <= 120.0, "and fits its width");
    check::that(starts_with(cut, icons::MAP), "its icon is kept whole");
    let tiny = render::fit_text(f, long, 2.0);
    check::that(tiny == render::ELLIPSIS, "no room leaves the ellipsis alone");
}

fn zoom_steps() {
    var c = render::Camera { radius: 10.0, distance: 20.0, .. };
    render::zoom(c, 1.0);
    check::that(near(c.distance, 20.0 / 1.1), "a wheel notch away zooms in 1.1 times");
    render::zoom(c, -1.0);
    check::that(near(c.distance, 20.0), "a notch back zooms out again");
    render::zoom(c, 0.5);
    check::that(near(c.distance, 20.0 / sqrt(1.1 as f32)), "half a notch is half a step");
    c.distance = 20.0;
    for i in 10 { render::zoom(c, 0.1); }
    check::that(near(c.distance, 20.0 / 1.1), "ten tenths of a notch make one notch");
    render::zoom(c, 0.0);
    check::that(near(c.distance, 20.0 / 1.1), "no scroll, no zoom");
    render::zoom(c, 500.0);
    check::that(near(c.distance, 0.5), "zooming in stops at a twentieth of the radius");
    render::zoom(c, -500.0);
    check::that(near(c.distance, 400.0), "zooming out stops at 40 radii");
    var w = render::Camera { streaming: true, view_radius: 3000.0, radius: 140.0, distance: 300.0, .. };
    render::zoom(w, -500.0);
    check::that(near(w.distance, 4000.0), "streaming zooms out to 4 km");
}

fn speeds() {
    let dir = check::tmp("crabforge_view_speed_test");
    make_dir(dir);
    delete_file(str(dir, "/viewspeed.txt"));
    stores::test_dir.clear();
    stores::test_dir.append(dir);
    check::that(near(stores::load_view_speed() as f32, 1.0), "no file: the original speed");
    render::speed_loaded = false;
    check::eq(render::current_speed(), render::DEFAULT_SPEED, "the default preset is 1x");
    render::set_speed(1);
    var text: u8[>..] = [];
    check::that(read_file(str(dir, "/viewspeed.txt"), text) && text == "0.25", str("the speed is saved as 0.25: ", text));
    render::speed_loaded = false;
    render::speed_index = render::DEFAULT_SPEED;
    check::eq(render::current_speed(), 1, "and read back");
    check::that(near(render::speed_scale(), 0.25), "0.25 times the original");
    assert(write_file(str(dir, "/viewspeed.txt"), "fast"));
    check::that(near(stores::load_view_speed() as f32, 1.0), "a file that holds no number gives 1x");
    check::eq(render::nearest_speed(0.3), 1, "a hand-written 0.3 lands on 0.25x");
    check::eq(render::nearest_speed(3.0), 5, "3 lands on 4x");
    check::eq(render::nearest_speed(-2.0), render::DEFAULT_SPEED, "a negative factor is ignored");
    render::set_speed(render::DEFAULT_SPEED);
    stores::test_dir.clear();

    var a = render::Camera { radius: 10.0, distance: 26.0, .. };
    var b = render::Camera { radius: 10.0, distance: 26.0, .. };
    let keys = render::Keys { forward: true, .. };
    render::apply_movement(a, keys, 0.5, 1.0);
    render::apply_movement(b, keys, 0.5, 0.25);
    check::that(near(length(b.pan), length(a.pan) * 0.25), "0.25x moves a quarter as far");
    var s = render::Camera { radius: 10.0, distance: 26.0, .. };
    render::apply_movement(s, render::Keys { forward: true, fast: true, .. }, 0.5, 0.25);
    check::that(near(length(s.pan), length(a.pan)), "Shift still multiplies by 4 on top");
}

fn pointer() {
    let r = ui::rect(100.0, 100.0, 400.0, 300.0);
    var s = render::PointerState {};
    var cam = render::Camera { radius: 10.0, distance: 26.0, .. };
    var m = render::Pointer { p: float2 { 300.0, 250.0 }, in_window: true, pressed: [true, false, false], down: true,
                              double_click: false, wheel: 1.0, blocked: true };
    render::pointer_input(s, cam, r, m);
    check::that(!s.dragging && !s.focused, "a press on something above the view starts no drag");
    check::that(near(cam.distance, 26.0), "nor does its wheel zoom");
    cam.yaw = 2.0;
    m.pressed = [false, false, false];
    m.double_click = true;
    render::pointer_input(s, cam, r, m);
    check::that(near(cam.yaw, 2.0), "nor does its double click reset");
    m.blocked = false;
    m.double_click = false;
    m.pressed = [true, false, false];
    render::pointer_input(s, cam, r, m);
    check::that(s.dragging && s.focused && !s.panning, "the same press on the view starts a turn");
    check::that(near(cam.distance, 26.0 / 1.1), "and the wheel zooms");
    m.p = float2 { 320.0, 250.0 };
    m.pressed = [false, false, false];
    m.wheel = 0.0;
    m.blocked = true;
    render::pointer_input(s, cam, r, m);
    check::that(s.dragging && near(cam.yaw, 2.0 - 20.0 * 0.008), "a drag begun in the view goes on over a menu");
    m.down = false;
    render::pointer_input(s, cam, r, m);
    check::that(!s.dragging, "and ends when the button is let go");
    m.p = float2 { 50.0, 50.0 };
    m.pressed = [true, false, false];
    m.blocked = false;
    render::pointer_input(s, cam, r, m);
    check::that(!s.focused && !s.dragging, "a press beside the view takes its keyboard away");

    var down: bool[13] = [false; 13];
    down[0] = true;
    check::that(render::moves_from(down, 0).forward, "W flies forward");
    let taken = render::taken_bit("W") | render::taken_bit("S") | render::taken_bit("A") | render::taken_bit("D") |
                render::taken_bit("Up") | render::taken_bit("Down") | render::taken_bit("Left") | render::taken_bit("Right");
    check::that(!render::moves_from(down, taken).forward, "a W the viewer takes flies nothing");
    down[1] = true;
    check::that(render::moves_from(down, taken).forward, "Z still flies forward");
    check::eq(render::taken_bit("PageUp"), 0, "PageUp is no movement key");
    check::eq(render::taken_bit("Space"), 1 << 11, "Space is bit 11");
}

// The HLSL a shader blob holds (src/gfx_blob.h: its offset and size at 48
// and 52). Direct3D compiles it only when a pipeline is made, on Windows.
fn hlsl_of(blob: const u8[:]) -> const u8[:] {
    let at = bytes::u32le(blob, 48) as i64;
    let size = bytes::u32le(blob, 52) as i64;
    return if bytes::fits(blob, at, size) { blob[at..at + size] } else { blob[0..0] };
}

// GLSL built-ins HLSL does not have: the transpiler maps most of them
// (mix to lerp, fract to frac), and leaves a few, inverse() among them, as
// they were, which FXC then refuses.
let GLSL_ONLY = ["inverse", "inversesqrt", "fract", "mix", "dFdx", "dFdy", "texture", "textureLod", "texelFetch", "mod",
                 "vec2", "vec3", "vec4", "mat2", "mat3", "mat4", "ivec2", "ivec3", "ivec4", "uvec2", "uvec3", "uvec4",
                 "lessThan", "lessThanEqual", "greaterThan", "greaterThanEqual", "equal", "notEqual", "bitfieldExtract",
                 "findLSB", "findMSB", "bitCount", "roundEven", "modf", "outerProduct", "matrixCompMult"];

fn ident(c: u8) -> bool { ascii::is_alnum(c) || c == '_' }

// The GLSL-only built-ins `hlsl` calls, by name.
fn glsl_calls(hlsl: const u8[:]) -> u8[>..] {
    var found: u8[>..] = [];
    var i = 0;
    while i < hlsl.len {
        if !ident(hlsl[i]) || (i > 0 && ident(hlsl[i - 1])) { i++; continue; }
        var j = i;
        while j < hlsl.len && ident(hlsl[j]) { j++; }
        if j < hlsl.len && hlsl[j] == '(' {
            let name = hlsl[i..j];
            for g in GLSL_ONLY { if name == g { format(found, name, " "); } }
        }
        i = j;
    }
    return found;
}

fn hlsl() {
    let names = ["mesh vs", "instanced vs", "mesh fs", "mesh solid fs", "sky vs", "sky fs", "water vs", "water fs", "grid vs",
                 "grid fs"];
    let blobs = [render::MESH_VS, render::MESH_INSTANCED_VS, render::MESH_FS, render::MESH_SOLID_FS, render::SKY_VS, render::SKY_FS,
                 render::WATER_VS, render::WATER_FS, render::GRID_VS, render::GRID_FS];
    for b, i in blobs {
        let text = hlsl_of(b);
        check::that(text.len > 0 && find(text, "main(") >= 0, str("the ", names[i], " shader has HLSL"));
        let calls = glsl_calls(text);
        check::that(calls.len == 0, str("the ", names[i], " HLSL calls no GLSL-only built-in: ", calls));
    }
}

// First Person (ModelViewport's FirstPersonMode): entering keeps the eye,
// leaving keeps the view; the eye flies with Space up, Ctrl down, Shift
// 3.5 times; the near plane comes in to 5 cm.
fn first_person() {
    var c = render::Camera { radius: 10.0, distance: 26.0, yaw: 0.7, pitch: 0.45, pan: float3 { 1.0, 2.0, 3.0 }, .. };
    let eye = render::eye_of(c);
    let look = normalize(render::target_of(c) - eye);
    render::set_first_person(c, true);
    check::that(c.first_person && distance(render::eye_of(c), eye) < 1e-3, "entering First Person keeps the eye");
    check::that(distance(normalize(render::target_of(c) - render::eye_of(c)), look) < 1e-3, "and the direction");
    check::that(near(render::frame_of(c, 800, 600).eye.x, eye.x), "the frame is seen from the eye");

    let start = c.fp_pos;
    check::that(render::apply_movement(c, render::Keys { up: true, .. }, 0.5, 1.0), "Space flies");
    check::that(near(c.fp_pos.y - start.y, 2.5 * 0.5), "up at a quarter radius a second, 2.5 at least");
    check::that(c.pan == float3 { 1.0, 2.0, 3.0 }, "the orbit's pan is left alone");
    let mid = c.fp_pos;
    render::apply_movement(c, render::Keys { slow: true, .. }, 0.5, 1.0);
    check::that(near(c.fp_pos.y, start.y), "Ctrl flies down rather than slower");
    var big = render::Camera { radius: 40.0, .. };
    render::set_first_person(big, true);
    let b0 = big.fp_pos;
    render::apply_movement(big, render::Keys { forward: true, fast: true, .. }, 1.0, 2.0);
    check::that(near(distance(big.fp_pos, b0), 10.0 * 2.0 * 3.5), "base 10 for a 40 m model, the speed preset, Shift 3.5x");
    var world = render::Camera { streaming: true, radius: 140.0, .. };
    render::set_first_person(world, true);
    let w0 = world.fp_pos;
    render::apply_movement(world, render::Keys { left: true, .. }, 1.0, 1.0);
    check::that(near(distance(world.fp_pos, w0), 10.0), "10 m a second over the streamed map");

    render::look(c, 100.0, 1000.0, render::DRAG_LOOK);
    check::that(near(c.pitch, 1.55), "looking up stops at the pitch limit");
    let fp = c.fp_pos;
    let ahead = normalize(render::target_of(c) - fp);
    render::set_first_person(c, false);
    check::that(!c.first_person, "leaving First Person");
    check::that(distance(render::eye_of(c), fp) < 1e-2, "the orbit's eye is where the flying eye was");
    check::that(distance(render::target_of(c), fp + ahead * c.distance) < 1e-2, "the target its distance ahead");
    check::that(mid != start, "moved meanwhile");
}

fn first_person_pointer() {
    let dir = check::tmp("crabforge_fp_speed_test");
    make_dir(dir);
    delete_file(str(dir, "/viewspeed.txt"));
    stores::test_dir.clear();
    stores::test_dir.append(dir);
    render::speed_loaded = false;

    let r = ui::rect(100.0, 100.0, 400.0, 300.0);
    var s = render::PointerState {};
    var cam = render::Camera { radius: 10.0, distance: 26.0, .. };
    render::set_first_person(cam, true);
    var m = render::Pointer { p: float2 { 300.0, 250.0 }, in_window: true, pressed: [false, true, false], down: true,
                              double_click: true, wheel: 0.0, blocked: false };
    check::that(!render::pointer_input(s, cam, r, m), "a right press asks for no mouse");
    check::that(s.focused && !s.dragging && near(cam.distance, 26.0), "but takes the keys, and resets nothing");
    m.pressed = [true, false, false];
    m.double_click = false;
    check::that(render::pointer_input(s, cam, r, m), "a left press over the view asks to hold the mouse");
    m.pressed = [false, false, false];
    m.p = float2 { 310.0, 250.0 };
    let yaw = cam.yaw;
    render::pointer_input(s, cam, r, m);
    check::that(near(cam.yaw, yaw - 10.0 * 0.004), "held refused, a left drag looks at 0.004 a pixel");
    check::that(near(length(cam.pan), 0.0), "and never pans");
    m.locked = true;
    m.delta = float2 { -20.0, 0.0 };
    render::pointer_input(s, cam, r, m);
    check::that(near(cam.yaw, yaw - 10.0 * 0.004 + 20.0 * 0.0025) && !s.dragging, "held, the mouse looks at 0.0025 a pixel");

    m.locked = false;
    m.down = false;
    m.wheel = 1.0;
    render::pointer_input(s, cam, r, m);
    check::eq(render::current_speed(), render::DEFAULT_SPEED + 1, "a notch up steps the speed preset");
    check::that(near(cam.distance, 26.0), "rather than zooming");
    m.wheel = -0.5;
    render::pointer_input(s, cam, r, m);
    check::eq(render::current_speed(), render::DEFAULT_SPEED + 1, "half a notch does not step yet");
    render::pointer_input(s, cam, r, m);
    check::eq(render::current_speed(), render::DEFAULT_SPEED, "two halves do");
    m.wheel = 30.0;
    render::pointer_input(s, cam, r, m);
    check::eq(render::current_speed(), render::SPEEDS.len - 1, "and stop at the fastest");
    check::that(near(render::SPEEDS[render::SPEEDS.len - 1], 32.0), "32x, near the C#'s 30x ceiling");
    m.wheel = 0.0;

    s.keep_out = ui::rect(400.0, 108.0, 92.0, 26.0);
    m.p = float2 { 420.0, 120.0 };
    m.pressed = [true, false, false];
    check::that(!render::pointer_input(s, cam, r, m) && !s.focused, "a press on the page's control over the view is not the view's");

    render::set_speed(render::DEFAULT_SPEED);
    stores::test_dir.clear();
}

// Auto-rotate: the C#'s cubic-bezier(0.42, 0, 0.58, 1) ease, a pause while
// the user moves the camera, the resume 1.5 s after it.
fn spin() {
    check::that(near(render::cubic_bezier_ease(0.5, 0.42, 0.0, 0.58, 1.0), 0.5), "ease-in-out is half way at half time");
    check::that(render::cubic_bezier_ease(0.1, 0.42, 0.0, 0.58, 1.0) < 0.05, "and starts slowly");
    check::that(near(render::cubic_bezier_ease(0.0, 0.42, 0.0, 0.58, 1.0), 0.0) &&
                near(render::cubic_bezier_ease(1.2, 0.42, 0.0, 0.58, 1.0), 1.0), "clamped at both ends");
    var last: f32 = 0.0;
    var rising = true;
    for i in 21 {
        let e = render::cubic_bezier_ease(i / 20.0, 0.42, 0.0, 0.58, 1.0);
        if e < last { rising = false; }
        last = e;
    }
    check::that(rising, "never turns back");

    var cam = render::Camera { .. };
    var s = render::Spin {};
    check::that(!render::spin_step(s, cam, 10.0, 0.1, false), "off, nothing turns");
    render::set_spin(s, true, 10.0);
    check::that(render::spin_step(s, cam, 10.45, 0.1, false), "switched on, it turns");
    let half = cam.yaw - 0.7;
    check::that(near(half, 0.1 * 0.35 * 0.5), "half way through the 0.9 s ease in, at half speed");
    let before = cam.yaw;
    check::that(!render::spin_step(s, cam, 11.0, 0.1, true), "a drag or a held key pauses it");
    check::that(cam.yaw == before, "and the camera stays");
    check::that(!render::spin_step(s, cam, 12.4, 0.1, false), "still paused 1.4 s after");
    check::that(render::spin_step(s, cam, 12.6, 0.1, false), "turning again after 1.5 s");
    let slow = cam.yaw - before;
    check::that(slow > 0.0 && slow < 0.1 * 0.35 * 0.01, "easing back in from nearly still");
    let full_from = cam.yaw;
    render::spin_step(s, cam, 14.2, 0.1, false);
    check::that(near(cam.yaw - full_from, 0.1 * 0.35), "full speed once the 1.6 s ramp is done");
    render::set_spin(s, false, 15.0);
    check::that(!render::spin_step(s, cam, 15.1, 0.1, false), "switched off, it stops");
}

fn ::test_gui_render() {
    gui_render_test::camera();
    gui_render_test::detail();
    gui_render_test::atmosphere();
    gui_render_test::streaming();
    gui_render_test::mesh_data();
    gui_render_test::fitting();
    gui_render_test::zoom_steps();
    gui_render_test::speeds();
    gui_render_test::pointer();
    gui_render_test::first_person();
    gui_render_test::first_person_pointer();
    gui_render_test::spin();
    gui_render_test::hlsl();
}
