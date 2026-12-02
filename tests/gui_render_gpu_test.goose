// The 3D views on the GPU, under the headless device: every pipeline they
// have is created, bound and drawn with, the World scene's instanced path
// included, so a shader one backend cannot build (Direct3D's FXC compiles
// the HLSL when the pipeline is made) fails the run on that platform; and
// a model drawn instanced looks as its batched copy does.

import std;
import vec;
import mat;
import math;
import gfx;
import tests.check;
import core.world.scene_batcher;
import gui.render.camera;
import gui.render.gpu;
import gui.render.mesh_data;
import gui.render.spin;
import core.ttpf.format;
namespace gui_render_gpu_test;

let SIZE = 128;
let SCENE = 4;          // views no page uses
let WIRE = 5;
let BATCHED = 6;
let INSTANCED = 7;
let EMPTY = 8;

// A cube of side 2 as one part, each corner moved by `basis` and `at`, its
// normals by the basis's inverse transpose, as the scene batcher bakes them.
fn add_cube(d: render::MeshData&, basis: float3x3, at: float3, blend: bool, instanced: bool) -> i64 {
    let axes: float3[3] = [float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }];
    let corners: float2[4] = [float2 { -1.0, -1.0 }, float2 { 1.0, -1.0 }, float2 { 1.0, 1.0 }, float2 { -1.0, 1.0 }];
    let normal_matrix = transpose(inverse(basis));
    var p = render::Part { first_vertex: d.vertices.len / render::STRIDE, vertex_count: 24, first_index: d.indices.len,
                           index_count: 36, blend: blend, instanced: instanced, center: float3_0, radius: INF,
                           triangles: 12 };
    for f in 6 {
        let sign: f32 = if f % 2 == 0 { 1.0 } else { -1.0 };
        let n = axes[f / 2] * sign;
        let u = axes[(f / 2 + 1) % 3] * sign;
        let v = cross(n, u);
        let base = (d.vertices.len / render::STRIDE - p.first_vertex) as u32;
        for c in corners {
            let local = n + u * c.x + v * c.y;
            let normal = normalize(mul(normal_matrix, n));
            render::put_vertex(d.vertices, mul(basis, local) + at, world::pack_normal(normal, 255), float2_0, float2_0,
                               render::WHITE);
        }
        d.indices.append([base, base + 1, base + 2, base, base + 2, base + 3]);
    }
    d.parts.push(p);
    return d.parts.len - 1;
}

// Instances of part `part`, one per transform: the basis's columns and the
// offset as the rows of the C#'s row-vector matrix, as Scene.transforms holds them.
fn add_group(d: render::MeshData&, part: i64, bases: const float3x3[:], ats: const float3[:]) {
    d.groups.push(render::Group { first_part: part, part_count: 1, first_transform: d.transforms.len, count: bases.len,
                                  center: float3_0, radius: INF, small: false });
    for b, i in bases {
        d.transforms.push([float4 { b[0].x, b[0].y, b[0].z, 0.0 }, float4 { b[1].x, b[1].y, b[1].z, 0.0 },
                           float4 { b[2].x, b[2].y, b[2].z, 0.0 }, float4 { ats[i].x, ats[i].y, ats[i].z, 1.0 }]);
    }
}

fn show(view: i64, d: const render::MeshData&) {
    let m = render::message(d, view, render::SINGLE_KEY);
    render::upload(m);
}

fn camera() -> render::Camera { render::Camera { radius: 3.0, distance: 9.0, yaw: 0.7, pitch: 0.45, .. } }

// A mirrored, turned, stretched basis: what an instance's transform can be.
fn odd_basis() -> float3x3 {
    let turn = to3x3(rotate(normalize(float3 { 1.0, 2.0, 0.5 }), 0.6));
    return mul(turn, to3x3(scale(float3 { 0.8, -1.1, 0.6 })));
}

fn pipelines() {
    let id = float3x3_identity;
    var scene = render::MeshData {};
    add_cube(scene, id, float3 { -3.0, 0.0, 0.0 }, false, false);
    add_cube(scene, id, float3 { 3.0, 0.0, 0.0 }, true, false);
    let solid = add_cube(scene, id, float3_0, false, true);
    let glass = add_cube(scene, id, float3_0, true, true);
    let bases: float3x3[2] = [odd_basis(), id];
    let ats: float3[2] = [float3 { 0.0, 3.0, 0.0 }, float3 { 0.0, -3.0, 0.0 }];
    add_group(scene, solid, bases, ats);
    add_group(scene, glass, bases, ats);
    show(SCENE, scene);
    let v .= render::views[SCENE];
    v.world = true;
    v.show_water = true;
    v.cam = camera();
    v.cam.aerial = true;
    render::render_view(SCENE, SIZE, SIZE);
    check::eq(v.draws, 4, "the World scene: two batches and two instanced groups drawn");
    check::eq(v.triangles, 12 + 12 + 2 * 12 + 2 * 12, "the groups drew every instance");

    var wire = render::MeshData {};
    add_cube(wire, id, float3_0, false, false);
    add_cube(wire, id, float3 { 0.0, 0.0, 3.0 }, true, false);
    show(WIRE, wire);
    render::views[WIRE].wireframe = true;
    render::views[WIRE].cam = camera();
    render::render_view(WIRE, SIZE, SIZE);
    gfx::flush();

    let p = render::pipes;
    let made = p.mesh[0].id != 0 && p.mesh[1].id != 0 && p.instanced[0].id != 0 && p.instanced[1].id != 0 &&
               p.solid[0].id != 0 && p.solid[1].id != 0 &&
               p.wire[0].id != 0 && p.wire[1].id != 0 && p.sky.id != 0 && p.water.id != 0 && p.grid.id != 0;
    check::that(made, str("every pipeline made: ", gfx::error()));
}

fn pixels(view: i64) -> u8[>..] {
    render::render_view(view, SIZE, SIZE);
    return gfx::read_pixels(render::views[view].resolve);
}

// How many pixels of a and b differ by more than `by` in some channel.
fn differing(a: const u8[:], b: const u8[:], by: i64) -> i64 {
    var n = 0;
    var i = 0;
    while i + 3 < min(a.len, b.len) {
        var off = false;
        for k in 3 { if abs(a[i + k] as i64 - b[i + k]) > by { off = true; } }
        if off { n++; }
        i += 4;
    }
    return n;
}

fn instanced_matches_batched() {
    let basis = odd_basis();
    let at = float3 { 0.3, -0.2, 0.1 };
    var batched = render::MeshData {};
    add_cube(batched, basis, at, false, false);
    var instanced = render::MeshData {};
    let part = add_cube(instanced, float3x3_identity, float3_0, false, true);
    let bases: float3x3[1] = [basis];
    let ats: float3[1] = [at];
    add_group(instanced, part, bases, ats);
    let nothing = render::MeshData {};
    show(BATCHED, batched);
    show(INSTANCED, instanced);
    show(EMPTY, nothing);
    for view in [BATCHED, INSTANCED, EMPTY] { render::views[view].cam = camera(); }
    let a = pixels(BATCHED);
    let b = pixels(INSTANCED);
    let empty = pixels(EMPTY);
    let all = SIZE * SIZE;
    check::that(differing(a, empty, 30) > all / 20, "the batched cube is drawn");
    check::that(differing(b, empty, 30) > all / 20, "the instanced cube is drawn");
    let off = differing(a, b, 12);
    check::that(off * 100 < all, str("the instanced cube looks as the batched one: ", off, " of ", all, " pixels differ"));
}

// How many pixels are much redder than they are green.
fn red_pixels(px: const u8[:]) -> i64 {
    var n = 0;
    var i = 0;
    while i + 3 < px.len {
        if px[i] > px[i + 1] as i64 + 60 { n++; }
        i += 4;
    }
    return n;
}

// A keyed texture swapped for a worker's sharper copy (apply_detail): the
// texture's own BC1 mips where the device samples BC1, else decoded here;
// a copy whose bytes are not its levels is refused; an RGBA8 copy is taken.
fn detail_copies() {
    var d = render::MeshData {};
    let part = add_cube(d, float3x3_identity, float3_0, false, false);
    d.parts[part].texture = 0;
    d.textures.push(render::TexRef { key: 77, width: 4, height: 4, first: 0, bytes: 64 });
    push_n(d.pixels, 255 as u8, 64);
    show(BATCHED, d);
    render::views[BATCHED].cam = camera();
    let have = render::pool.tex_of.get(render::TexKey { key: 77, width: 4 });
    guard have else { check::that(false, "the keyed texture is pooled"); return; }
    let slot = have;
    check::that(red_pixels(pixels(BATCHED)) == 0, "the white cube has no red");

    // 8 x 8 of pure red BC1: four blocks for mip 0, one each for 4 x 4, 2 x 2 and 1 x 1.
    var red: u8[>..] = [];
    for i in 7 { red.append([0x00, 0xf8, 0x00, 0xf8, 0, 0, 0, 0]); }
    let bad = render::TexMsg { key: 77, width: 4, size: 8, w: 8, h: 8, ok: true, format: ttpf::TtpfFormat.Bc1,
                               levels: 3, data: copy(red) };
    render::apply_detail(bad);
    check::eq(render::pool.textures[slot].size, 4, "a BC1 copy whose bytes are not its levels is refused");
    let bc1 = render::TexMsg { key: 77, width: 4, size: 8, w: 8, h: 8, ok: true, format: ttpf::TtpfFormat.Bc1,
                               levels: 4, data: copy(red) };
    render::apply_detail(bc1);
    if (render::pool.native & render::native_bit(ttpf::TtpfFormat.Bc1)) != 0 {
        check::eq(render::pool.textures[slot].size, 8, "a BC1 copy is uploaded as it is");
        check::eq(render::pool.textures[slot].bytes, 56, "a BC1 copy counts its blocks");
        check::that(red_pixels(pixels(BATCHED)) > SIZE * SIZE / 20, "the BC1 copy is drawn");
    } else {
        check::eq(render::pool.textures[slot].size, 8, "no BC1 on this device: the copy is decoded");
    }

    var blue: u8[>..] = [];
    for i in 16 * 16 { blue.append([0, 0, 255, 255]); }
    let rgba = render::TexMsg { key: 77, width: 4, size: 16, w: 16, h: 16, ok: true, format: ttpf::TtpfFormat.Rgba8,
                                levels: 1, data: copy(blue) };
    render::apply_detail(rgba);
    check::eq(render::pool.textures[slot].size, 16, "an RGBA8 copy is uploaded");
    check::that(red_pixels(pixels(BATCHED)) == 0, "the RGBA8 copy replaced the red one");
    let nothing = render::MeshData {};
    show(BATCHED, nothing);
}

// A message's parts share its buffers: a part of more than 65536 vertices
// takes 32-bit indices beside the others' 16-bit ones and looks the same,
// and an instance group past the first one's transforms is drawn by its
// own (first_instance), as its batched copy.
fn shared_buffers() {
    let basis = odd_basis();
    let a = float3 { -1.6, 0.0, 0.0 };
    let b = float3 { 1.6, 0.3, 0.0 };
    var narrow = render::MeshData {};
    add_cube(narrow, float3x3_identity, a, false, false);
    add_cube(narrow, basis, b, false, false);
    var wide = render::MeshData {};
    add_cube(wide, float3x3_identity, a, false, false);
    let big = add_cube(wide, basis, b, false, false);
    for i in 65536 { render::put_vertex(wide.vertices, float3_0, 0, float2_0, float2_0, render::WHITE); }
    wide.parts[big].vertex_count += 65536;
    var grouped = render::MeshData {};
    add_cube(grouped, float3x3_identity, a, false, false);
    let part = add_cube(grouped, float3x3_identity, float3_0, false, true);
    let away: float3x3[1] = [float3x3_identity];
    let far: float3[1] = [float3 { 0.0, 0.0, 500.0 }];
    add_group(grouped, part, away, far);
    let bases: float3x3[1] = [basis];
    let ats: float3[1] = [b];
    add_group(grouped, part, bases, ats);
    show(BATCHED, narrow);
    show(INSTANCED, grouped);
    show(EMPTY, wide);
    for view in [BATCHED, INSTANCED, EMPTY] { render::views[view].cam = camera(); }
    let want = pixels(BATCHED);
    check::that(differing(pixels(EMPTY), want, 0) == 0, "a part with 32-bit indices looks as with 16-bit ones");
    let off = differing(pixels(INSTANCED), want, 12);
    check::that(off * 100 < SIZE * SIZE, str("the second group's instance is drawn where it is placed: ", off, " pixels differ"));
}

// A view drawn again from the same state keeps its image without drawing;
// a draw coming or going anywhere, or a turn of the camera, draws it again.
fn idle_frames() {
    var d = render::MeshData {};
    add_cube(d, float3x3_identity, float3_0, false, false);
    show(BATCHED, d);
    let v .= render::views[BATCHED];
    v.cam = camera();
    let first = pixels(BATCHED);
    check::that(!render::render_view(BATCHED, SIZE, SIZE), "an unchanged view is not drawn again");
    check::that(differing(gfx::read_pixels(v.resolve), first, 0) == 0, "and keeps its image");
    show(EMPTY, d);
    check::that(render::render_view(BATCHED, SIZE, SIZE), "an upload to another view draws it again");
    v.cam.yaw += 0.1;
    check::that(render::render_view(BATCHED, SIZE, SIZE), "so does a turn of its camera");
    check::that(render::render_view(BATCHED, SIZE + 2, SIZE), "and a new size");
    let nothing = render::MeshData {};
    show(BATCHED, nothing);
    show(EMPTY, nothing);
}

// Whatever moves a view on its own draws it again, in each view by itself:
// auto-rotate, First Person flying while a key is held, the time of day,
// water, wireframe and the Textures toggle, World or studio; another view
// left as it was is not drawn. (The shaders read no clock: water and sky
// move only with the camera and the hour. Texture swaps: detail_copies.)
fn views_that_move() {
    var d = render::MeshData {};
    add_cube(d, float3x3_identity, float3_0, false, false);
    show(BATCHED, d);
    show(INSTANCED, d);
    let v .= render::views[BATCHED];
    let other .= render::views[INSTANCED];
    v.cam = camera();
    other.cam = camera();
    render::render_view(BATCHED, SIZE, SIZE);
    render::render_view(INSTANCED, SIZE, SIZE);
    fn redraws(what: const u8[:]) {
        check::that(render::render_view(BATCHED, SIZE, SIZE), str(what, " draws the view again"));
        check::that(!render::render_view(BATCHED, SIZE, SIZE), str("and once drawn, ", what, " left alone does not"));
        check::that(!render::render_view(INSTANCED, SIZE, SIZE), str(what, " in another view does not draw this one"));
    }
    render::set_spin(v.spin, true, 0.0);
    render::spin_step(v.spin, v.cam, 5.0, 0.016, false);
    redraws("an auto-rotate step");
    render::set_spin(v.spin, false, 5.0);
    render::set_first_person(v.cam, true);
    redraws("First Person on");
    render::apply_movement(v.cam, render::Keys { forward: true, back: false, right: false, left: false, up: false, down: false,
                                                 fast: false, slow: false }, 0.016);
    redraws("a held movement key");
    render::set_first_person(v.cam, false);
    redraws("First Person off");
    v.world = true;
    redraws("the World look");
    v.time_of_day = 20.5;
    redraws("another hour");
    v.show_water = !v.show_water;
    redraws("the water toggle");
    v.wireframe = true;
    redraws("wireframe");
    v.wireframe = false;
    v.show_textures = false;
    redraws("the Textures toggle");
    v.show_textures = true;
    v.world = false;
    redraws("the studio look");
    let nothing = render::MeshData {};
    show(BATCHED, nothing);
    show(INSTANCED, nothing);
}

// Auto-rotate on and no input, in each page's view (World and map scenes,
// Peds, the viewer, the Models sidebar): every frame turns the camera, so
// every frame is drawn. The view is put back as the page left it.
fn spinning_views() {
    var d = render::MeshData {};
    add_cube(d, float3x3_identity, float3_0, false, false);
    let names = ["World", "Peds", "viewer", "sidebar"];
    for id, k in [render::VIEW_WORLD, render::VIEW_PEDS, render::VIEW_MODEL, render::VIEW_PREVIEW] {
        let saved = render::views[id];
        show(id, d);
        let v .= render::views[id];
        v.cam = camera();
        v.world = k == 0;
        render::set_spin(v.spin, true, 0.0);
        var drawn = 0;
        for f in 10 {
            render::spin_step(v.spin, v.cam, 5.0 + f * 0.016, 0.016, false);
            if render::render_view(id, SIZE, SIZE) { drawn++; }
        }
        check::eq(drawn, 10, str("the ", names[k], " view auto-rotating is drawn every frame"));
        let nothing = render::MeshData {};
        show(id, nothing);
        // Targets of another size were made anew and the page's released.
        let kept = v.color.id == saved.color.id;
        if !kept { for t in [v.color, v.depth, v.resolve] { if t.id != 0 { gfx::release(t); } } }
        render::views[id] = saved;
        if !kept {
            let r .= render::views[id];
            r.color = gfx::Texture { 0 };
            r.depth = gfx::Texture { 0 };
            r.resolve = gfx::Texture { 0 };
            r.w = 0;
        }
    }
}

fn ::test_gui_render_gpu() {
    guard gfx::open_headless(gui_render_gpu_test::SIZE, gui_render_gpu_test::SIZE) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    gui_render_gpu_test::pipelines();
    gui_render_gpu_test::instanced_matches_batched();
    gui_render_gpu_test::detail_copies();
    gui_render_gpu_test::shared_buffers();
    gui_render_gpu_test::idle_frames();
    gui_render_gpu_test::views_that_move();
    gui_render_gpu_test::spinning_views();
    gfx::check();
}
