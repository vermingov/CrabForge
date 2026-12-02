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

fn ::test_gui_render_gpu() {
    guard gfx::open_headless(gui_render_gpu_test::SIZE, gui_render_gpu_test::SIZE) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    gui_render_gpu_test::pipelines();
    gui_render_gpu_test::instanced_matches_batched();
    gfx::check();
}
