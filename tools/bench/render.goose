// The World view's frame cost on a synthetic map: the chunks the streamer
// would keep at a start point (HD tiers and the LOD levels, as
// render::rendered picks them), each with material batches and instanced
// archetypes sharing a pool of textures, uploaded into the World view of a
// headless device (Vulkan on the real GPU), then frames timed:
//   cpu  render_view, recording the frame;
//   gpu  the gfx::flush after it, submitting and waiting for the GPU.
// A turning camera and a still one; `pixels` writes one frame's RGBA8 for
// comparing builds byte for byte. `world` draws Load world's settled
// chunks of cli/fixture.py's world instead, built by tools/bench/world.goose.

import std;
import os;
import vec;
import mat;
import math;
import dictionary;
import gfx;
import core.world.map_grid;
import core.world.scene_batcher;
import gui.render.camera;
import gui.render.gpu;
import gui.render.mesh_data;
import gui.render.streaming;
import tools.bench.world;
namespace render_bench;

let VIEW = 0;                     // render::VIEW_WORLD
let TEXTURES = 160;               // distinct shared textures in the map
let TEX_SIZE = 128;
let VIEW_RADIUS: f32 = 3000.0;

// What one chunk of a tier holds: material batches of `batch_tris`
// triangles, and instanced archetypes of `parts` meshes placed `copies`
// times each (the game's props: trees, lamps, bins).
struct TierShape { batches: i64, batch_tris: i64, patch: f32, groups: i64, parts: i64, part_tris: i64, copies: i64, size: f32 }

fn shape_of(tier: i64) -> TierShape {
    match tier {
        render::TIER_FAR => TierShape { batches: 36, batch_tris: 2400, patch: 60.0, groups: 14, parts: 3, part_tris: 900, copies: 6, size: 12.0 },
        render::TIER_NEAR => TierShape { batches: 30, batch_tris: 1200, patch: 30.0, groups: 22, parts: 2, part_tris: 500, copies: 8, size: 5.0 },
        render::TIER_DETAIL => TierShape { batches: 24, batch_tris: 600, patch: 10.0, groups: 30, parts: 1, part_tris: 200, copies: 12, size: 1.5 },
        _ => TierShape { batches: 24, batch_tris: 3000, patch: 0.0, groups: 0, parts: 0, part_tris: 0, copies: 0, size: 0.0 },
    }
}

fn height_at(x: f32, y: f32) -> f32 { 18.0 * sin(x * 0.004) * cos(y * 0.003) + 6.0 * sin(x * 0.021 + y * 0.017) }

// A grid patch of about `tris` triangles over [x0, x0 + w] x [y0, y0 + h],
// on the ground or `lift` over it, as one part.
fn add_patch(d: render::MeshData&, x0: f32, y0: f32, w: f32, h: f32, lift: f32, tris: i64, texture: i32, normal: i32,
             small: bool) {
    let n = max(1, sqrt(tris / 2.0) as! i64);
    let first = d.vertices.len / render::STRIDE;
    var lo: f32 = 1e30;
    var hi: f32 = -1e30;
    for j in n + 1 {
        for i in n + 1 {
            let x = x0 + w * i / n;
            let y = y0 + h * j / n;
            let z = height_at(x, y) + lift;
            lo = min(lo, z);
            hi = max(hi, z);
            let dx = height_at(x + 1.0, y) - height_at(x - 1.0, y);
            let dy = height_at(x, y + 1.0) - height_at(x, y - 1.0);
            let nrm = normalize(float3 { -dx * 0.5, -dy * 0.5, 1.0 });
            render::put_vertex(d.vertices, float3 { x, y, z }, world::pack_normal(nrm, 255), float2 { x * 0.05, y * 0.05 },
                               float2_0, render::WHITE);
        }
    }
    let at = d.indices.len;
    for j in n {
        for i in n {
            let a = (j * (n + 1) + i) as u32;
            let b = a + (n + 1) as u32;
            d.indices.append([a, b, a + 1, a + 1, b, b + 1]);
        }
    }
    let c = float3 { x0 + w * 0.5, y0 + h * 0.5, (lo + hi) * 0.5 };
    d.parts.push(render::Part { first_vertex: first, vertex_count: (n + 1) * (n + 1), first_index: at, index_count: d.indices.len - at,
                                texture: texture, normal: normal, small: small, center: c,
                                radius: length(float3 { w, h, hi - lo }) * 0.5, triangles: 2 * n * n });
}

// A box of side `size` standing on the origin, about `tris` triangles, as
// an instanced part.
fn add_box(d: render::MeshData&, size: f32, tris: i64, texture: i32) {
    let n = max(1, sqrt(tris / 10.0) as! i64);
    let first = d.vertices.len / render::STRIDE;
    let at = d.indices.len;
    let axes: float3[3] = [float3 { 1.0, 0.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }, float3 { 0.0, 0.0, 1.0 }];
    for f in 5 {        // four sides and the top
        let nrm = if f < 4 { axes[f / 2] * (if f % 2 == 0 { 1.0 } else { -1.0 }) } else { axes[2] };
        let u = if f < 4 { cross(axes[2], nrm) } else { axes[0] };
        let v = cross(nrm, u);
        let base = (d.vertices.len / render::STRIDE - first) as u32;
        for j in n + 1 {
            for i in n + 1 {
                let s: f32 = i / (n as f32) - 0.5;
                let t: f32 = j / (n as f32) - 0.5;
                let p = (nrm * 0.5 + u * s + v * t) * size + float3 { 0.0, 0.0, size * 0.5 };
                render::put_vertex(d.vertices, p, world::pack_normal(nrm, 255), float2 { s + 0.5, t + 0.5 }, float2_0, render::WHITE);
            }
        }
        for j in n {
            for i in n {
                let a = base + (j * (n + 1) + i) as u32;
                let b = a + (n + 1) as u32;
                d.indices.append([a, a + 1, b, a + 1, b + 1, b]);
            }
        }
    }
    d.parts.push(render::Part { first_vertex: first, vertex_count: d.vertices.len / render::STRIDE - first, first_index: at,
                                index_count: d.indices.len - at, texture: texture, normal: -1, instanced: true,
                                center: float3 { 0.0, 0.0, size * 0.5 }, radius: size * 0.87, triangles: (d.indices.len - at) / 3 });
}

struct Textures { pixels: u8[>..] }

fn texture_pixels(k: i64) -> u8[>..] {
    var px: u8[>..] = [];
    for y in TEX_SIZE {
        for x in TEX_SIZE {
            let check = ((x / 16 + y / 16) % 2) as u8;
            px.append([(40 + k * 37 % 160) as! u8 + check * 30, (60 + k * 53 % 140) as! u8, (50 + k * 29 % 150) as! u8 + check * 20, 255]);
        }
    }
    return px;
}

// Texture `k` of the shared pool in d, added once per chunk.
fn use_texture(d: render::MeshData&, seen: dictionary<i64, i32>&, k: i64) -> i32 {
    let have = seen.get(k);
    if have { return have; }
    let px = texture_pixels(k);
    let i = d.textures.len as i32;
    d.textures.push(render::TexRef { key: (k + 1) as u64 * 0x9E3779B97F4A7C15, width: TEX_SIZE, height: TEX_SIZE,
                                     first: d.pixels.len, bytes: px.len });
    d.pixels.append(px);
    seen.insert(k, i);
    return i;
}

fn build_chunk(d: render::MeshData&, key: i64, r: rng&) {
    var seen = dictionary<i64, i32> {};
    let c = render::chunk_at(key);
    let a = render::area_of(key);
    let s = shape_of(c.tier);
    let cell = a.z - a.x;
    let patch = if s.patch > 0.0 { s.patch } else { cell / 3.0 };
    let small = c.tier == render::TIER_DETAIL;
    let lift: f32 = if c.tier >= render::TIER_LOD { 0.0 } else { 1.0 + c.tier * 0.5 };
    for b in s.batches {
        let x = a.x + rand_f32(r) * (cell - patch);
        let y = a.y + rand_f32(r) * (cell - patch);
        let tex = use_texture(d, seen, rand_int(r, TEXTURES));
        let nrm = if rand_int(r, 10) < 3 { use_texture(d, seen, rand_int(r, TEXTURES)) } else { -1 };
        add_patch(d, x, y, patch, patch, lift + rand_f32(r) * 4.0, s.batch_tris, tex, nrm, small);
    }
    for g in s.groups {
        let first_part = d.parts.len;
        for p in s.parts { add_box(d, s.size * (1.0 - 0.25 * p), s.part_tris, use_texture(d, seen, rand_int(r, TEXTURES))); }
        let first = d.transforms.len;
        var lo = float3 { 1e30, 1e30, 1e30 };
        var hi = float3 { -1e30, -1e30, -1e30 };
        for k in s.copies {
            let x = a.x + rand_f32(r) * cell;
            let y = a.y + rand_f32(r) * cell;
            let at = float3 { x, y, height_at(x, y) };
            let turn = rand_f32(r) * 6.283;
            let sc = 0.8 + rand_f32(r) * 0.4;
            d.transforms.push([float4 { cos(turn) * sc, sin(turn) * sc, 0.0, 0.0 }, float4 { -sin(turn) * sc, cos(turn) * sc, 0.0, 0.0 },
                               float4 { 0.0, 0.0, sc, 0.0 }, float4 { at.x, at.y, at.z, 1.0 }]);
            lo = float3 { min(lo.x, at.x), min(lo.y, at.y), min(lo.z, at.z) };
            hi = float3 { max(hi.x, at.x), max(hi.y, at.y), max(hi.z, at.z) };
        }
        d.groups.push(render::Group { first_part: first_part, part_count: s.parts, first_transform: first, count: s.copies,
                                      center: (lo + hi) * 0.5, radius: length(hi - lo) * 0.5 + s.size * 1.2,
                                      small: s.size * 1.2 < 3.0 });
    }
}

// The chunks render::rendered keeps around the start point.
fn chunk_keys(p: render::StreamPos) -> i64[>..] {
    var keys: i64[>..] = [];
    for level in render::MAX_LEVEL + 1 {
        let size = render::cell_size_of(level);
        let reach = (VIEW_RADIUS / size) as! i32 + 1;
        for y in -reach..reach + 1 {
            for x in -reach..reach + 1 {
                let cell = world::GridCell { x: x, y: y };
                let tiers: i64[3] = if level == 0 { [render::TIER_FAR, render::TIER_NEAR, render::TIER_DETAIL] } else { [render::TIER_LOD + level - 1; 3] };
                let count = if level == 0 { 3 } else { 1 };
                for t in count {
                    let key = render::chunk_key(render::Chunk { cell: cell, tier: tiers[t] });
                    if render::rendered(p, key, 0.0) { keys.push(key); }
                }
            }
        }
    }
    return keys;
}

// This process's GPU time so far in seconds: the drm-engine-gfx lines of
// /proc/self/fdinfo (Linux DRM drivers), 0 where there are none. Other
// programs' work on the GPU does not count, as it does in the flush time.
fn gpu_time() -> f64 {
    var names: u8[>..] = [];
    if !list_dir("/proc/self/fdinfo", names) { return 0.0; }
    var ns = 0;
    each_split(names, '\n') {
        var text: u8[>..] = [];
        if it.len > 0 && read_file(str("/proc/self/fdinfo/", it), text) {
            let at = find(text, "drm-engine-gfx:");
            if at >= 0 {
                let rest = trim(text[at + 15..]);
                var end = 0;
                while end < rest.len && rest[end] >= '0' && rest[end] <= '9' { end++; }
                let n, ok = parse_int(rest[..end]);
                if ok { ns += n; }
            }
        }
    };
    return ns / 1e9;
}

fn median(xs: f64[>..]&) -> f64 { sort(xs); xs[xs.len / 2] }
fn p90(xs: f64[>..]&) -> f64 { sort(xs); xs[xs.len * 9 / 10] }
fn p10(xs: f64[>..]&) -> f64 { sort(xs); xs[xs.len / 10] }

extern fn cf_bench_thread_cpu_ns() -> i64;     // tools/bench/cputime.c

fn thread_cpu() -> f64 { cf_bench_thread_cpu_ns() / 1e9 }



fn fmt_ms(out: u8[>..]&, s: f64) { format_flt(out, s * 1000.0, 2); }

// Frames with the camera turning (`turn` radians a frame) or still.
fn time_frames(label: const u8[:], frames: i64, turn: f32, w: i64, h: i64) {
    let v .= render::views[VIEW];
    var cpu: f64[>..] = [];
    var gpu: f64[>..] = [];
    let cpu_start = thread_cpu();
    let gpu_start = gpu_time();
    for i in frames {
        v.cam.yaw += turn;
        let t0 = clock();
        render::render_view(VIEW, w, h);
        let t1 = clock();
        gfx::flush();
        let t2 = clock();
        cpu.push(t1 - t0);
        gpu.push(t2 - t1);
    }
    let cpu_frame = (thread_cpu() - cpu_start) / frames;
    let gpu_frame = (gpu_time() - gpu_start) / frames;
    var line: u8[>..] = [];
    format(line, label, ": thread cpu ");
    fmt_ms(line, cpu_frame);
    line.append(" ms/frame | gpu busy ");
    fmt_ms(line, gpu_frame);
    line.append(" ms/frame | render_view median ");
    fmt_ms(line, median(cpu));
    line.append(" ms p90 ");
    fmt_ms(line, p90(cpu));
    line.append(" ms | flush p10 ");
    fmt_ms(line, p10(gpu));
    line.append(" ms median ");
    fmt_ms(line, median(gpu));
    line.append(" ms p90 ");
    fmt_ms(line, p90(gpu));
    format(line, " ms | ", v.draws, " draws, ", v.triangles / 1000, "k triangles");
    print(line);
}

// The synthetic map's chunks into the World view, the eye over its middle.
fn load_synthetic() {
    let v .= render::views[VIEW];
    render::begin_streaming(v.cam, float3_0, VIEW_RADIUS);
    let pos = render::StreamPos { camera: float2 { 0.0, 0.0 }, height: 0.0, radius: VIEW_RADIUS };
    let keys = chunk_keys(pos);
    var r = rng { 12345 };
    let t = clock();
    var bytes = 0;
    var uploading = 0.0;
    for key in keys {
        var d = render::MeshData {};
        build_chunk(d, key, r);
        bytes += render::geometry_bytes(d);
        let m = render::message(d, VIEW, key, render::level_of(render::chunk_at(key).tier));
        let u = clock();
        render::upload(m);
        uploading += clock() - u;
    }
    print(keys.len, " chunks, ", bytes >> 20, " MB geometry, built and uploaded in ", ((clock() - t) * 1000.0) as! i64,
          " ms, of which render::upload ", (uploading * 1000.0) as! i64, " ms");
}

// The chunks Load world settles on in cli/fixture.py's world (built as
// tools/bench/world.goose builds them), the eye at Load world's start.
fn load_world(game: const u8[:], index_dir: const u8[:]) -> bool {
    let start, ok = worldbench::settled_chunks(game, index_dir);
    if !ok { print("no index for ", game, " in ", index_dir); return false; }
    let v .= render::views[VIEW];
    render::begin_streaming(v.cam, start, worldbench::RADIUS);
    let t = clock();
    for m in worldbench::kept { render::upload(m); }
    print(worldbench::kept.len, " chunks uploaded in ", ((clock() - t) * 1000.0) as! i64, " ms");
    return true;
}

fn arg_int(a: u8[:][>..]&, i: i64, default: i64) -> i64 {
    if a.len <= i { return default; }
    let n, ok = parse_int(a[i]);
    return if ok && n > 0 { n } else { default };
}

// render [frames] [pixels-out or -] [width height]
// world <game> <index dir> [frames] [pixels-out or -]
fn run(a: u8[:][>..]) -> i32 {
    let world = a.len >= 4 && a[1] == "world";
    let first = if world { 4 } else { 2 };
    let frames = arg_int(a, first, 200);
    let w = arg_int(a, first + 2, 1280);
    let h = arg_int(a, first + 3, 800);
    guard gfx::open_headless(w, h) else { print("gfx: ", gfx::error()); return 1; }
    defer gfx::close();
    print("driver ", gfx::driver(), ", ", w, "x", h, ", 4x MSAA");

    let v .= render::views[VIEW];
    v.world = true;
    v.show_water = true;
    if world { if !load_world(a[2], a[3]) { return 1; } } else { load_synthetic(); }
    // No workers here: textures stay at their uploaded size.
    for &g in render::pool.textures { g.ceiling = g.base; }
    print(render::pool.draws.len, " draws in the pool, ", render::pool.textures.len - render::pool.free_tex.len, " textures");

    for i in 10 { render::render_view(VIEW, w, h); }
    gfx::flush();
    time_frames("turning", frames, 0.02, w, h);
    time_frames("still", frames, 0.0, w, h);
    v.cam.yaw = 0.7;
    v.cam.pitch = 0.3;
    time_frames("low, turning", frames, 0.02, w, h);

    let out = first + 1;
    if a.len > out && a[out] != "-" {
        v.cam.yaw = 1.1;
        v.cam.pitch = 0.5;
        render::render_view(VIEW, w, h);
        let px = gfx::read_pixels(v.resolve);
        var hsh: u64 = 1469598103934665603;
        for b in px { hsh = (hsh ^ b) * 1099511628211; }
        write_file(a[out], px);
        print("pixels ", px.len, " bytes, fnv ", hsh, " -> ", a[out]);
    }
    gfx::check();
    return 0;
}
