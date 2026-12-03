// The viewport's GPU half (Controls/ModelViewport.cs): pipelines, the
// meshes and textures every view has uploaded, uploads from the workers'
// queue within a frame budget, and drawing one view into its own
// multisampled target.
//
// All views share one pool of draws and textures, each draw tagged with its
// view and chunk, so a page owns nothing but its View. A chunk's draws are
// released together, with the vertex, index and instance buffers its draws
// share; textures are shared between chunks by key and counted.

import std;
import vec;
import mat;
import math;
import dictionary;
import gfx;
import gui.render.camera;
import gui.render.pointer;
import gui.render.spin;
import gui.render.atmosphere;
import gui.render.mesh_data;
import core.ttpf.format;
import core.ttpf.decoder;
import gui.render.shaders;
import core.netfmt;
import core.index.game_index;
import gui.render.jobs;
import gui.render.streaming;
namespace render;

let SAMPLES = 4;
let UPLOAD_BUDGET: f64 = 0.006;
// A mesh's buffers taking this long to make means the driver is moving
// memory around: the GPU is full. World's entire map counts these.
let STALL: f64 = 0.06;
let WATER_LEVEL: f32 = 0.0;
let MAX_VIEWS = 9;
let TEXTURE_SLOTS = 7;

// The views pages use; others are free for more.
let VIEW_WORLD = 0;
let VIEW_PEDS = 1;
let VIEW_MODEL = 2;
let VIEW_PREVIEW = 3;            // the 3D Model Preview Sidebar (gui/preview)

struct VertexUniforms { mvp: float4x4, model: float4x4 }
struct SceneUniforms { light: float4, light_color: float4, fill: float4, sky_ambient: float4,
                       ground_ambient: float4, fog: float4, eye: float4 }
struct DrawUniforms { flags: int4, layers: int4 }
struct SkyUniforms { inv_vp: float4x4, eye: float4, sun: float4, sun_color: float4, zenith: float4,
                     horizon: float4, night: float4 }
struct WaterUniforms { vp: float4x4, area: float4 }
struct WaterLightUniforms { eye: float4, light: float4, light_color: float4, zenith: float4,
                            horizon: float4, deep: float4, fog: float4 }

struct Draw {
    view: i64,
    key: i64,
    level: i64,
    vbuf: gfx::Buffer,              // the chunk's buffers (MeshBuffers)
    ibuf: gfx::Buffer,
    index_size: i64,
    first_index: i64,
    base_vertex: i64,
    count: i64,
    inst: gfx::Buffer,              // 0: drawn once
    first_instance: i64,
    instances: i64,
    tex: i64[7],                    // texture slots: base, normal, mask, layers 0-3; -1 none
    layer_count: i64,
    cutout: bool,
    blend: bool,
    small: bool,
    hidden: bool,                   // an instanced model's mesh, drawn through its groups
    center: float3,                 // y up
    radius: f32,
    triangles: i64,
    owns_tex: bool,                 // releases the texture references
}

// One chunk's buffers, which all its draws share: one buffer per kind
// rather than per draw, since SDL's Vulkan backend looks up every buffer a
// frame binds in a list of those bound before, so thousands cost O(n^2).
struct MeshBuffers {
    view: i64,
    key: i64,
    vbuf: gfx::Buffer,
    narrow: gfx::Buffer,            // the 16-bit indices of parts up to 65536 vertices
    wide: gfx::Buffer,              // the 32-bit indices of larger parts
    inst: gfx::Buffer,
}

// A texture and its detail streaming state (ModelViewport.GpuTexture):
// base is the size it was uploaded at, size what it has now; a streamed one
// (key != 0) may be swapped for a sharper copy up to its ceiling.
struct GpuTex {
    tex: gfx::Texture,
    key: u64,
    width: u32,
    refs: i64,
    bytes: i64,
    base: u32 = 0,
    size: u32 = 0,
    ceiling: u32 = 0xffffffff,
    wanted: u32 = 0,
    pending: u32 = 0,
    last_wanted: f64 = 0.0,
}
struct TexKey { key: u64, width: u32 }

fn ::hash(k: render::TexKey) -> u64 { hash_combine(hash(k.key), hash(k.width)) }

root struct Pool {
    draws: Draw[>..] = [],
    buffers: MeshBuffers[>..] = [],
    textures: GpuTex[>..] = [],
    tex_of: dictionary<TexKey, i64> = dictionary<TexKey, i64> {},
    free_tex: i64[>..<] = [],
    texture_bytes: i64 = 0,
    detail_bytes: i64 = 0,             // of textures sharper than they were uploaded
    native: u32 = 0,                   // native_bit()s of the compressed formats the device samples
    detail_in_flight: i64 = 0,
    detail_at: f64 = -1000.0,
    detail_eye: float3 = float3 { 0.0, 0.0, 0.0 },
    detail_dirty: bool = false,
    sorted: bool = true,
    revision: i64 = 0,                 // bumped when a draw comes or goes or a texture is swapped
}

struct Pipelines {
    opened: i64 = -1,
    mesh: gfx::Pipeline[2] = [gfx::Pipeline { 0 }; 2],        // opaque, blended
    instanced: gfx::Pipeline[2] = [gfx::Pipeline { 0 }; 2],
    solid: gfx::Pipeline[2] = [gfx::Pipeline { 0 }; 2],        // opaque, not cut out: mesh, instanced
    wire: gfx::Pipeline[2] = [gfx::Pipeline { 0 }; 2],
    sky: gfx::Pipeline = gfx::Pipeline { 0 },
    water: gfx::Pipeline = gfx::Pipeline { 0 },
    grid: gfx::Pipeline = gfx::Pipeline { 0 },
    grid_buffer: gfx::Buffer = gfx::Buffer { 0 },
    grid_count: i64 = 0,
    sampler: gfx::Sampler = gfx::Sampler { 0 },
    white: gfx::Texture = gfx::Texture { 0 },
}

// What a view's last frame was drawn from: a frame that would be drawn
// from the same is not drawn again, its image stays.
struct Shown { revision: i64 = -1, w: i64 = 0, h: i64 = 0, cam: Camera = Camera {}, world: bool = false,
               time_of_day: f64 = 0.0, show_water: bool = false, wireframe: bool = false, show_textures: bool = false }

// One viewport: its camera, its target, what it was told to show, and what
// its last frames cost.
struct View {
    cam: Camera = Camera {},
    color: gfx::Texture = gfx::Texture { 0 },
    depth: gfx::Texture = gfx::Texture { 0 },
    resolve: gfx::Texture = gfx::Texture { 0 },
    w: i64 = 0,
    h: i64 = 0,
    generation: i64 = 0,
    world: bool = false,            // sky, sun and water rather than the studio light and grid
    time_of_day: f64 = 13.0,
    show_water: bool = true,
    wireframe: bool = false,
    show_textures: bool = true,     // off: the untextured clay look of the C#'s Textures toggle
    spin: Spin = Spin {},
    chunks: i64 = 0,
    has_single: bool = false,
    pointer: PointerState = PointerState {},
    // Movement keys (bits of render::taken_bit) the window holding the view
    // uses for something else, so they do not fly its camera.
    taken_keys: u32 = 0,
    // The window holding the view handles F and Escape itself (the C#
    // viewer's key handler saw them before its viewport did).
    window_keys: bool = false,
    last_frame: f64 = 0.0,
    last_eye: float3 = float3 { 0.0, 0.0, 0.0 },
    // The eye while streaming, in game space, and its height over the
    // ground: moved is set when it went far enough to tell the page.
    eye: float3 = float3 { 0.0, 0.0, 0.0 },
    height: f32 = 0.0,
    moved: bool = false,
    reported: bool = false,
    reported_eye: float3 = float3 { 0.0, 0.0, 0.0 },
    stats: u8[..240] = "",
    stats_at: f64 = 0.0,
    frames: i64 = 0,
    drew_since: bool = false,      // drew since the stats line was last made
    frame_ms: f64 = 0.0,
    draws: i64 = 0,
    triangles: i64 = 0,
    shown: Shown = Shown {},
}

var pool = Pool {};
// Whether this frame's poll left meshes waiting.
var backlog = false;
var stalls: i64 = 0;
var pipes = Pipelines {};
var views: View[9];

fn mesh_desc(blended: bool, wireframe: bool, instanced: bool) -> gfx::PipelineDesc {
    var d = gfx::PipelineDesc { depth_test: true, depth_write: !blended, depth_compare: gfx::COMPARE_LESS_EQUAL,
                                wireframe: wireframe };
    d.formats[1] = gfx::VERTEX_BYTE4_NORM;
    d.formats[4] = gfx::VERTEX_UBYTE4_NORM;
    if instanced { d.instance_location = 5; }
    if blended {
        d.blend = gfx::BLEND_PREMULTIPLIED;
        d.depth_bias = -2.0;
        d.depth_bias_slope = -1.0;
    }
    return d;
}

fn make_pipelines() {
    if pipes.opened == gfx::open_count() { return; }
    pipes = Pipelines { opened: gfx::open_count() };
    for k in 2 {
        let blended = k == 1;
        pipes.mesh[k] = gfx::pipeline(MESH_VS, MESH_FS, mesh_desc(blended, false, false));
        pipes.instanced[k] = gfx::pipeline(MESH_INSTANCED_VS, MESH_FS, mesh_desc(blended, false, true));
        pipes.wire[k] = gfx::pipeline(MESH_VS, MESH_FS, mesh_desc(blended, true, false));
    }
    pipes.solid[0] = gfx::pipeline(MESH_VS, MESH_SOLID_FS, mesh_desc(false, false, false));
    pipes.solid[1] = gfx::pipeline(MESH_INSTANCED_VS, MESH_SOLID_FS, mesh_desc(false, false, true));
    pipes.sky = gfx::pipeline(SKY_VS, SKY_FS, gfx::PipelineDesc {
        depth_test: true, depth_write: false, depth_compare: gfx::COMPARE_LESS_EQUAL });
    pipes.water = gfx::pipeline(WATER_VS, WATER_FS, gfx::PipelineDesc {
        depth_test: true, depth_write: true, depth_compare: gfx::COMPARE_LESS_EQUAL, blend: gfx::BLEND_PREMULTIPLIED });
    pipes.grid = gfx::pipeline(GRID_VS, GRID_FS, gfx::PipelineDesc {
        primitive: gfx::LINES, depth_test: true, depth_write: true, depth_compare: gfx::COMPARE_LESS_EQUAL });
    var lines: float3[>..] = [];
    let n = 20;
    for i in -n..n + 1 {
        lines.append([float3 { i, 0.0, -n }, float3 { i, 0.0, n }, float3 { -n, 0.0, i }, float3 { n, 0.0, i }]);
    }
    pipes.grid_buffer = gfx::vertex_buffer(bytes_of(lines));
    pipes.grid_count = lines.len;
    pipes.sampler = gfx::sampler(gfx::SamplerDesc { max_anisotropy: 8.0 });
    pipes.white = gfx::texture2d(1, 1);
    let px: u8[4] = [255, 255, 255, 255];
    gfx::update_texture(pipes.white, px);
    // Everything uploaded before was released with the device.
    pool.draws.clear();
    pool.buffers.clear();
    pool.textures.clear();
    pool.tex_of.clear();
    pool.free_tex.clear();
    pool.texture_bytes = 0;
    pool.detail_bytes = 0;
    pool.detail_in_flight = 0;
    pool.native = native_formats();
    pool.sorted = true;
    for &v in views { v.color = gfx::Texture { 0 }; v.depth = gfx::Texture { 0 }; v.resolve = gfx::Texture { 0 }; v.w = 0; v.chunks = 0; }
}

// --- textures -------------------------------------------------------------------

fn create_texture(rgba: const u8[:], width: u32, height: u32) -> gfx::Texture, i64 {
    let t = gfx::texture(gfx::TextureDesc { format: gfx::RGBA8, usage: gfx::SAMPLED | gfx::COLOR_TARGET,
                                            width: width as i32, height: height as i32, mips: 0 });
    if t.id == 0 { return t, 0; }
    gfx::update_texture(t, rgba);
    gfx::generate_mips(t);
    return t, rgba.len * 4 / 3;
}

fn native_formats() -> u32 {
    var mask: u32 = 0;
    if gfx::format_supported(gfx::BC1, gfx::SAMPLED) { mask |= native_bit(ttpf::TtpfFormat.Bc1); }
    if gfx::format_supported(gfx::BC3, gfx::SAMPLED) { mask |= native_bit(ttpf::TtpfFormat.Bc3); }
    if gfx::format_supported(gfx::BC7, gfx::SAMPLED) { mask |= native_bit(ttpf::TtpfFormat.Bc7); }
    return mask;
}

fn gfx_format(f: ttpf::TtpfFormat) -> i32 {
    match f {
        Bc1 => gfx::BC1,
        Bc3 => gfx::BC3,
        _ => gfx::BC7,
    }
}

// Whether `data` is exactly `levels` mips of a w x h chain of format f's
// blocks, at most as many as w x h has.
fn chain_fits(f: ttpf::TtpfFormat, w: u32, h: u32, levels: i64, data: const u8[:]) -> bool {
    if levels < 1 || levels > ilog2(max(w, h)) + 1 || w % 4 != 0 || h % 4 != 0 { return false; }
    var n = 0;
    for k in levels { n += ttpf::block_level_bytes(f, w, h, k); }
    return n == data.len;
}

// A compressed texture with its own mips; bytes as create_texture.
fn create_compressed(f: ttpf::TtpfFormat, w: u32, h: u32, levels: i64, data: const u8[:]) -> gfx::Texture, i64 {
    let t = gfx::texture(gfx::TextureDesc { format: gfx_format(f), usage: gfx::SAMPLED, width: w as i32,
                                            height: h as i32, mips: levels as i32 });
    if t.id == 0 { return t, 0; }
    var start = 0;
    for k in levels {
        let end = start + ttpf::block_level_bytes(f, w, h, k);
        if !gfx::update_texture(t, gfx::Region { mip: k as i32 }, data[start..end]) {
            gfx::release(t);
            return gfx::Texture { 0 }, 0;
        }
        start = end;
    }
    return t, data.len;
}

// A texture from a worker's pixels: RGBA8, or a compressed mip chain, which
// a device that cannot sample its format gets decoded to RGBA8 here. None
// when the pixels don't fit what they say they are.
fn upload_pixels(f: ttpf::TtpfFormat, w: u32, h: u32, levels: i64, data: const u8[:]) -> gfx::Texture, i64 {
    if f == ttpf::TtpfFormat.Rgba8 {
        if data.len != 4 * (w as i64) * h { return gfx::Texture { 0 }, 0; }
        return create_texture(data, w, h);
    }
    if !ttpf::gpu_takes(f) || !chain_fits(f, w, h, levels, data) { return gfx::Texture { 0 }, 0; }
    if (native_bit(f) & pool.native) == 0 {
        var rgba: u8[>..] = [];
        ttpf::to_rgba(f, data[..ttpf::block_level_bytes(f, w, h, 0)], w, h, rgba);
        return create_texture(rgba, w, h);
    }
    return create_compressed(f, w, h, levels, data);
}

fn acquire_texture(m: const MeshMsg&, i: i32) -> i64 {
    if i < 0 || i >= m.textures.len { return -1; }
    let r = m.textures[i];
    let key = TexKey { key: r.key, width: r.width };
    if r.key != 0 {
        let have = pool.tex_of.get(key);
        if have {
            let slot = have;
            pool.textures[slot].refs += 1;
            return slot;
        }
    }
    if r.first < 0 || r.bytes < 0 || r.first + r.bytes > m.pixels.len { return -1; }
    let t, bytes = upload_pixels(r.format, r.width, r.height, r.levels, m.pixels[r.first..r.first + r.bytes]);
    if t.id == 0 { return -1; }
    let g = GpuTex { tex: t, key: r.key, width: r.width, refs: 1, bytes: bytes, base: max(r.width, r.height),
                     size: max(r.width, r.height) };
    var slot = pool.textures.len;
    if pool.free_tex.len > 0 { slot = pool.free_tex.pop(); pool.textures[slot] = g; } else { pool.textures.push(g); }
    if r.key != 0 { pool.tex_of.insert(key, slot); }
    pool.texture_bytes += bytes;
    return slot;
}

fn release_texture(slot: i64) {
    if slot < 0 || slot >= pool.textures.len { return; }
    pool.textures[slot].refs -= 1;
    if pool.textures[slot].refs > 0 { return; }
    let g = pool.textures[slot];
    gfx::release(g.tex);
    pool.texture_bytes -= g.bytes;
    if g.size > g.base { pool.detail_bytes -= g.bytes; }
    if g.key != 0 { pool.tex_of.remove(TexKey { key: g.key, width: g.width }); }
    pool.textures[slot] = GpuTex { tex: gfx::Texture { 0 }, key: 0, width: 0, refs: 0, bytes: 0 };
    pool.free_tex.push(slot);
}

// --- chunks ---------------------------------------------------------------------

fn release_buffers(b: MeshBuffers) {
    for buf in [b.vbuf, b.narrow, b.wide, b.inst] { if buf.id != 0 { gfx::release(buf); } }
}

// Drops the draws, and the chunk buffers, for which `drop(view, key)` holds,
// keeping the others in order.
fn drop_draws<F>() {
    var w = 0;
    for i in pool.draws.len {
        let d = pool.draws[i];
        if F(d.view, d.key) {
            if d.owns_tex { for t in d.tex { release_texture(t); } }
            continue;
        }
        pool.draws[w] = d;
        w++;
    }
    pool.draws.resize(w);
    pool.revision += 1;
    w = 0;
    for i in pool.buffers.len {
        let b = pool.buffers[i];
        if F(b.view, b.key) {
            release_buffers(b);
            continue;
        }
        pool.buffers[w] = b;
        w++;
    }
    pool.buffers.resize(w);
}

fn remove_chunk(view: i64, key: i64) {
    var found = false;
    drop_draws() { dv, dk => if dv == view && dk == key { found = true; true } else { false } };
    if found && key != SINGLE_KEY { views[view].chunks -= 1; }
}

fn clear_view(view: i64) {
    drop_draws() { dv, dk => dv == view };
    views[view].chunks = 0;
    views[view].has_single = false;
}

fn part_fits(m: const MeshMsg&, p: Part) -> bool {
    p.first_vertex >= 0 && p.vertex_count > 0 && (p.first_vertex + p.vertex_count) * STRIDE <= m.vertices.len &&
    p.first_index >= 0 && p.index_count >= 3 && p.first_index + p.index_count <= m.indices.len
}

// The message's vertices in one buffer and its parts' indices in two, 16-bit
// where a part's fit; `at` gets each part's first index in its buffer, -1
// for a part left out.
fn mesh_buffers(m: const MeshMsg&, b: MeshBuffers&, at: i64[>..]&) {
    var narrow: u16[>..] = [];
    var wide: u32[>..] = [];
    for p in m.parts {
        if !part_fits(m, p) { at.push(-1); continue; }
        let idx = m.indices[p.first_index..p.first_index + p.index_count];
        if p.vertex_count <= 65536 {
            at.push(narrow.len);
            for i in idx { narrow.push(i as! u16); }
        } else {
            at.push(wide.len);
            wide.append(idx);
        }
    }
    if narrow.len + wide.len == 0 { return; }
    b.vbuf = gfx::vertex_buffer(bytes_of(m.vertices));
    if narrow.len > 0 { b.narrow = gfx::index_buffer(bytes_of(narrow)); }
    if wide.len > 0 { b.wide = gfx::index_buffer(bytes_of(wide)); }
}

fn part_draw(m: const MeshMsg&, p: Part, b: MeshBuffers, first_index: i64) -> Draw, bool {
    let narrow = p.vertex_count <= 65536;
    var d = Draw { view: m.view, key: m.key, level: clamp(m.level, 0, MAX_LEVEL),
                   vbuf: b.vbuf, ibuf: if narrow { b.narrow } else { b.wide }, index_size: if narrow { 2 } else { 4 },
                   first_index: first_index, base_vertex: p.first_vertex, count: p.index_count,
                   inst: gfx::Buffer { 0 }, first_instance: 0, instances: 1, tex: [-1; 7], layer_count: 0,
                   cutout: p.cutout, blend: p.blend, small: p.small, hidden: p.instanced,
                   center: to_y_up(p.center), radius: p.radius, triangles: p.triangles, owns_tex: true };
    if first_index < 0 || d.vbuf.id == 0 || d.ibuf.id == 0 { return d, false; }
    d.tex[0] = acquire_texture(m, p.texture);
    d.tex[1] = acquire_texture(m, p.normal);
    if p.layer_count > 0 {
        d.tex[2] = acquire_texture(m, p.mask);
        if d.tex[2] >= 0 {
            for k in min(p.layer_count, 4) {
                let slot = acquire_texture(m, p.layers[k]);
                if slot < 0 { continue; }
                d.tex[3 + d.layer_count] = slot;
                d.layer_count += 1;
            }
        }
    }
    return d, true;
}

// Takes a worker's message into its view, replacing what it had under the key.
fn upload(m: const MeshMsg&) {
    make_pipelines();
    if m.view < 0 || m.view >= MAX_VIEWS { return; }
    if m.generation < views[m.view].generation { return; }
    if m.piece == 0 {
        if m.key == SINGLE_KEY { clear_view(m.view); } else { remove_chunk(m.view, m.key); }
    }
    let first = pool.draws.len;
    var b = MeshBuffers { view: m.view, key: m.key, vbuf: gfx::Buffer { 0 }, narrow: gfx::Buffer { 0 },
                          wide: gfx::Buffer { 0 }, inst: gfx::Buffer { 0 } };
    var at: i64[>..] = [];
    let made_at = gfx::time();
    mesh_buffers(m, b, at);
    if gfx::time() - made_at > STALL { stalls += 1; }
    var drawn: i64[>..] = [];            // each part's draw, -1 if it failed
    for p, i in m.parts {
        let d, ok = part_draw(m, p, b, at[i]);
        drawn.push(if ok { pool.draws.len } else { -1 });
        if ok { pool.draws.push(d); }
    }
    if m.transforms.len > 0 && pool.draws.len > first { b.inst = gfx::vertex_buffer(bytes_of(m.transforms)); }
    for g in m.groups {
        if b.inst.id == 0 { break; }
        if g.count <= 0 || g.first_transform < 0 || g.first_transform + g.count > m.transforms.len { continue; }
        if g.first_part < 0 || g.first_part + g.part_count > m.parts.len { continue; }
        for k in g.part_count {
            let at_draw = drawn[g.first_part + k];
            if at_draw < 0 { continue; }
            var d = pool.draws[at_draw];
            d.hidden = false;
            d.owns_tex = false;
            d.inst = b.inst;
            d.first_instance = g.first_transform;
            d.instances = g.count;
            d.center = to_y_up(g.center);
            d.radius = g.radius;
            d.small = g.small;
            d.triangles = d.count / 3 * g.count;
            pool.draws.push(d);
        }
    }
    if b.vbuf.id != 0 { pool.buffers.push(b); }
    let v .= views[m.view];
    if m.key == SINGLE_KEY {
        let had = m.piece > 0 && v.has_single;
        v.has_single = had || pool.draws.len > first;
        if v.has_single && !had { fit_bounds(v.cam, to_y_up_box_lo(m.lo, m.hi), to_y_up_box_hi(m.lo, m.hi), m.scene); }
    } else if pool.draws.len > first && m.piece == 0 {
        v.chunks += 1;
    }
    pool.sorted = false;
    pool.revision += 1;
}

fn to_y_up_box_lo(lo: float3, hi: float3) -> float3 { float3 { lo.x, lo.z, -hi.y } }
fn to_y_up_box_hi(lo: float3, hi: float3) -> float3 { float3 { hi.x, hi.z, -lo.y } }

var polled_frame: i64 = -1;
// The gfx frame a view last drew in: its new image needs the screen drawn (gui/pacing).
var drew_frame: i64 = -1;

// Uploads what the workers finished, for about UPLOAD_BUDGET seconds a
// frame (once a frame, however many views call it); true when meshes may
// still be waiting. A page takes its workers' done messages only after a
// poll that returned false: each mesh was queued before its done message,
// so by then it is uploaded.
fn poll() -> bool {
    if polled_frame == gfx::frame_count() { return backlog; }
    polled_frame = gfx::frame_count();
    let start = gfx::time();
    poll_detail(start + UPLOAD_BUDGET * 0.5);
    backlog = false;
    loop {
        let m, got = qpoll<MeshMsg>();
        if !got { return false; }
        upload(m);
        if gfx::time() - start > UPLOAD_BUDGET {
            backlog = true;
            return true;
        }
    }
}

// --- detail textures -----------------------------------------------------------

let DETAIL_BUDGET: i64 = 384 << 20;
let DETAIL_IN_FLIGHT = 4;
let DETAIL_INTERVAL: f64 = 0.25;
let DETAIL_LINGER: f64 = 2.0;
let DETAIL_SETTLE: f64 = 0.05;

fn target_of(t: GpuTex) -> u32 { min(max(t.wanted, t.base), t.ceiling) }

fn request_detail(slot: i64, size: u32) {
    let t .= pool.textures[slot];
    if t.pending != 0 || size == t.size { return; }
    t.pending = size;
    pool.detail_in_flight += 1;
    var j = plain_job(JOB_TEXTURE);
    j.key = t.key as! i64;
    j.tier = size;
    j.width = t.width;
    j.native = pool.native;
    send_job(j);
}

// ModelViewport.UpdateDetail: which textures the view wants sharper or can
// let go of, within the budget and DETAIL_IN_FLIGHT requests at a time.
fn update_detail(id: i64, eye: float3, now: f64, moving: bool) {
    let due = now - pool.detail_at >= DETAIL_INTERVAL;
    let settled = !moving && (pool.detail_dirty || eye != pool.detail_eye) && now - pool.detail_at >= DETAIL_SETTLE;
    if !due && !settled { return; }
    pool.detail_at = now;
    pool.detail_eye = eye;
    pool.detail_dirty = false;
    for &t in pool.textures { t.wanted = 0; }
    for d in pool.draws {
        if d.view != id || d.hidden { continue; }
        let size = detail_for(eye, d.center, d.radius);
        if size == 0 { continue; }
        for slot in d.tex {
            if slot < 0 { continue; }
            let t .= pool.textures[slot];
            if t.key != 0 && size > t.wanted { t.wanted = size; }
        }
    }
    var upgrades: i64[>..] = [];
    var downgrades: i64[>..] = [];
    for &t, i in pool.textures {
        if t.key == 0 || t.tex.id == 0 { continue; }
        let target = target_of(t);
        if target >= t.size { t.last_wanted = now; }
        if t.pending != 0 { continue; }
        if target > t.size { upgrades.push(i); } else if t.size > t.base && target < t.size { downgrades.push(i); }
    }
    var projected = pool.detail_bytes;
    var evictable: i64[>..] = [];
    if projected + (DETAIL_BUDGET >> 4) > DETAIL_BUDGET {
        for t, i in pool.textures { if t.key != 0 && t.tex.id != 0 && t.pending == 0 && t.size > t.base { evictable.push(i); } }
        stable_sort(evictable) { a, b =>
            let x = pool.textures[a];
            let y = pool.textures[b];
            x.wanted < y.wanted || (x.wanted == y.wanted && x.last_wanted < y.last_wanted)
        };
    }
    var evicted = 0;
    while projected > DETAIL_BUDGET && evicted < evictable.len && pool.detail_in_flight < DETAIL_IN_FLIGHT * 2 {
        let v = evictable[evicted];
        evicted++;
        projected -= pool.textures[v].bytes;
        request_detail(v, pool.textures[v].base);
    }
    stable_sort(upgrades) { a, b =>
        let x = pool.textures[a];
        let y = pool.textures[b];
        x.wanted > y.wanted || (x.wanted == y.wanted && x.size < y.size)
    };
    for i in upgrades {
        if pool.detail_in_flight >= DETAIL_IN_FLIGHT { break; }
        let t = pool.textures[i];
        let target = target_of(t);
        let estimate = t.bytes * (target as i64 * target) / max(1, t.size as i64 * t.size);
        while projected + estimate > DETAIL_BUDGET && evicted < evictable.len && pool.textures[evictable[evicted]].wanted < t.wanted {
            let v = evictable[evicted];
            evicted++;
            if pool.textures[v].pending != 0 { continue; }
            projected -= pool.textures[v].bytes;
            request_detail(v, pool.textures[v].base);
        }
        if projected + estimate > DETAIL_BUDGET { break; }
        projected += estimate;
        request_detail(i, target);
    }
    for i in downgrades {
        if pool.detail_in_flight >= DETAIL_IN_FLIGHT { break; }
        let t = pool.textures[i];
        if now - t.last_wanted < DETAIL_LINGER { continue; }
        request_detail(i, max(t.wanted, t.base));
    }
}

// ModelViewport.ApplyDetail: a sharper (or smaller) copy from a worker
// takes the texture's place in every draw using it.
fn apply_detail(m: const TexMsg&) {
    pool.detail_in_flight = max(0, pool.detail_in_flight - 1);
    pool.detail_dirty = true;
    let have = pool.tex_of.get(TexKey { key: m.key, width: m.width });
    guard have else { return; }
    let slot = have;
    let t .= pool.textures[slot];
    t.pending = 0;
    if !m.ok {
        if m.size > t.size { t.ceiling = t.size; }
        return;
    }
    let got = max(m.w, m.h);
    if m.size > t.size && got <= t.size {
        t.ceiling = t.size;
        return;
    }
    if got < m.size { t.ceiling = got; }
    if got == t.size { return; }
    let tex, bytes = upload_pixels(m.format, m.w, m.h, m.levels, m.data);
    if tex.id == 0 { return; }
    gfx::release(t.tex);
    pool.texture_bytes += bytes - t.bytes;
    if t.size > t.base { pool.detail_bytes -= t.bytes; }
    t.tex = tex;
    t.bytes = bytes;
    t.size = got;
    pool.revision += 1;
    if t.size > t.base { pool.detail_bytes += t.bytes; }
}

fn poll_detail(deadline: f64) {
    var first = true;
    while first || gfx::time() < deadline {
        let m, got = qpoll<TexMsg>();
        if !got { return; }
        apply_detail(m);
        first = false;
    }
}

// --- drawing --------------------------------------------------------------------

fn ensure_target(v: View&, w: i64, h: i64) {
    if v.color.id != 0 && v.w == w && v.h == h { return; }
    if v.color.id != 0 { gfx::release(v.color); gfx::release(v.depth); gfx::release(v.resolve); }
    v.color = gfx::texture(gfx::TextureDesc { format: gfx::RGBA8, usage: gfx::COLOR_TARGET, width: w as i32,
                                              height: h as i32, samples: SAMPLES });
    v.depth = gfx::texture(gfx::TextureDesc { format: gfx::DEPTH, usage: gfx::DEPTH_TARGET, width: w as i32,
                                              height: h as i32, samples: SAMPLES });
    v.resolve = gfx::render_target(w, h, gfx::RGBA8);
    v.w = w;
    v.h = h;
    v.shown = Shown {};            // a new target holds no frame yet
}

fn v4(v: float3, w: f32) -> float4 { float4 { v.x, v.y, v.z, w } }

fn fog_density(v: View, a: Atmosphere) -> f32 { a.fog_density * min(1.0, 3000.0 / max(v.cam.view_radius, 1.0)) }

fn scene_uniforms(v: View, f: Frame, a: Atmosphere) -> SceneUniforms {
    if v.world {
        return SceneUniforms { light: v4(a.light, 0.0), light_color: v4(a.light_color, 0.0),
                               fill: float4 { 0.0, 1.0, 0.0, 0.0 }, sky_ambient: v4(a.sky_ambient, 0.0),
                               ground_ambient: v4(a.ground_ambient, 0.0), fog: v4(a.horizon, fog_density(v, a)),
                               eye: v4(f.eye, 1.0) };
    }
    // The fixed studio rig: a warm key high on one side, a cool fill low on
    // the other, sky and ground ambient; the rim comes from the shader.
    return SceneUniforms { light: v4(normalize(float3 { 0.55, 0.78, 0.45 }), 0.0), light_color: float4 { 1.00, 0.95, 0.89, 0.0 },
                           fill: v4(normalize(float3 { -0.65, 0.25, -0.50 }), 0.40),
                           sky_ambient: float4 { 0.32, 0.36, 0.42, 0.0 }, ground_ambient: float4 { 0.11, 0.11, 0.12, 0.0 },
                           fog: float4 { 0.0, 0.0, 0.0, 0.0 }, eye: v4(f.eye, 1.0) };
}

fn draw_sky(f: Frame, a: Atmosphere) {
    gfx::bind(pipes.sky);
    gfx::uniforms(gfx::FRAGMENT, 0, SkyUniforms {
        inv_vp: inverse(f.view_proj), eye: v4(f.eye, 1.0), sun: v4(a.sun, 0.0), sun_color: v4(a.sun_color, 0.0),
        zenith: v4(a.zenith, 0.0), horizon: v4(a.horizon, 0.0), night: float4 { a.night, 0.0, 0.0, 0.0 } });
    gfx::draw(3);
}

fn draw_grid(v: View, f: Frame) {
    let c = v.cam;
    let cell = pow(10.0 as f32, floor(log10(c.radius * 2.0))) / 4.0;
    let model = mul(translate(float3 { c.center.x, c.center.y - c.radius, c.center.z }), scale(float3 { cell, cell, cell }));
    gfx::bind(pipes.grid);
    gfx::bind_vertex_buffer(pipes.grid_buffer);
    gfx::uniforms(gfx::VERTEX, 0, mul(f.view_proj, model));
    gfx::draw(pipes.grid_count);
}

fn draw_water(v: View, f: Frame, a: Atmosphere) {
    gfx::bind(pipes.water);
    gfx::uniforms(gfx::VERTEX, 0, WaterUniforms { vp: f.view_proj, area: float4 { f.eye.x, WATER_LEVEL, f.eye.z, f.far * 0.98 } });
    gfx::uniforms(gfx::FRAGMENT, 0, WaterLightUniforms {
        eye: v4(f.eye, 1.0), light: v4(a.light, 0.0), light_color: v4(a.light_color, 0.0), zenith: v4(a.zenith, 0.0),
        horizon: v4(a.horizon, 0.0), deep: v4(a.water_deep, 0.0), fog: v4(a.horizon, fog_density(v, a)) });
    gfx::draw(6);
}

// Which pipeline an opaque draw takes (draw_meshes), so that each level
// switches pipelines a few times rather than at every other draw. Blended
// draws all count as one, so they keep the order they blend in.
fn pipeline_class(d: Draw) -> i64 {
    if d.blend { return 0; }
    return (if d.inst.id != 0 { 2 } else { 0 }) + (if d.cutout { 1 } else { 0 });
}

fn draw_less(a: Draw, b: Draw) -> bool {
    if a.view != b.view { return a.view < b.view; }
    if a.level != b.level { return a.level < b.level; }
    if a.blend != b.blend { return b.blend; }
    let ca = pipeline_class(a);
    let cb = pipeline_class(b);
    if ca != cb { return ca < cb; }
    if a.tex[0] != b.tex[0] { return a.tex[0] < b.tex[0]; }
    return a.tex[1] < b.tex[1];
}

struct Bound { pipeline: u32, tex: i64[7], flags: DrawUniforms, fresh: bool, vbuf: u32, ibuf: u32, inst: u32 }

fn texture_of(slot: i64) -> gfx::Texture {
    if slot < 0 || slot >= pool.textures.len || pool.textures[slot].tex.id == 0 { return pipes.white; }
    return pool.textures[slot].tex;
}

// One pass over the view's draws: the opaque ones, or the blended ones.
fn draw_meshes(v: View&, id: i64, f: Frame, vu: VertexUniforms, su: SceneUniforms, blended: bool) {
    var b = Bound { pipeline: 0, tex: [-2; 7], flags: DrawUniforms { flags: int4 { -1, -1, -1, -1 }, layers: int4 { -1, 0, 0, 0 } },
                    fresh: true, vbuf: 0, ibuf: 0, inst: 0 };
    let k = if blended { 1 } else { 0 };
    for d in pool.draws {
        if d.view != id || d.hidden || d.blend != blended { continue; }
        if !in_view(f.planes, f.eye, d.center, d.radius, d.small) { continue; }
        let instanced = d.inst.id != 0;
        let solid = !blended && !d.cutout;
        let p = if instanced { if solid { pipes.solid[1] } else { pipes.instanced[k] } }
                else if v.wireframe { pipes.wire[k] } else if solid { pipes.solid[0] } else { pipes.mesh[k] };
        if p.id != b.pipeline {
            gfx::bind(p);
            gfx::uniforms(gfx::VERTEX, 0, vu);
            gfx::uniforms(gfx::FRAGMENT, 0, su);
            b.pipeline = p.id;
            b.fresh = true;
        }
        for s in TEXTURE_SLOTS {
            if b.fresh || b.tex[s] != d.tex[s] {
                gfx::bind_texture(gfx::FRAGMENT, s, texture_of(d.tex[s]), pipes.sampler);
                b.tex[s] = d.tex[s];
            }
        }
        let textured = v.show_textures;
        let flags = DrawUniforms {
            flags: int4 { if textured && d.tex[0] >= 0 { 1 } else { 0 }, if textured && d.tex[1] >= 0 { 1 } else { 0 },
                          if d.cutout { 1 } else { 0 }, if blended { 1 } else { 0 } },
            layers: int4 { if textured { d.layer_count as i32 } else { 0 }, 0, 0, 0 } };
        if b.fresh || flags != b.flags {
            gfx::uniforms(gfx::FRAGMENT, 1, flags);
            b.flags = flags;
        }
        b.fresh = false;
        if d.vbuf.id != b.vbuf { gfx::bind_vertex_buffer(0, d.vbuf, 0); b.vbuf = d.vbuf.id; }
        if instanced && d.inst.id != b.inst { gfx::bind_vertex_buffer(1, d.inst, 0); b.inst = d.inst.id; }
        if d.ibuf.id != b.ibuf { gfx::bind_index_buffer(d.ibuf, d.index_size); b.ibuf = d.ibuf.id; }
        gfx::draw_indexed(d.count, d.instances, d.first_index, d.base_vertex, d.first_instance);
        v.draws += 1;
        v.triangles += d.triangles;
    }
}

// Draws view `id` at w x h pixels into its resolve target; false when its
// last frame still shows what it would draw.
fn render_view(id: i64, w: i64, h: i64) -> bool {
    make_pipelines();
    if !pool.sorted {
        sort(pool.draws) { a, b => draw_less(a, b) };
        pool.sorted = true;
    }
    let v .= views[id];
    ensure_target(v, w, h);
    let f = frame_of(v.cam, w, h);
    let world = v.world;
    if world {
        let now = gfx::time();
        update_detail(id, f.eye, now, f.eye != v.last_eye);
    }
    v.last_eye = f.eye;
    if v.cam.streaming { report_eye(v, f); }
    let shown = Shown { revision: pool.revision, w: w, h: h, cam: v.cam, world: world, time_of_day: v.time_of_day,
                        show_water: v.show_water, wireframe: v.wireframe, show_textures: v.show_textures };
    if shown == v.shown { return false; }
    v.shown = shown;
    drew_frame = gfx::frame_count();
    let a = atmosphere_at(v.time_of_day);
    var pass = gfx::PassDesc { depth: v.depth, color_value: float4 { 0.11, 0.11, 0.125, 1.0 } };
    pass.color[0] = v.color;
    pass.resolve[0] = v.resolve;
    gfx::begin_pass(pass);
    if !world { draw_grid(v, f); }
    let vu = VertexUniforms { mvp: f.mvp, model: MODEL_Z_UP };
    let su = scene_uniforms(v, f, a);
    v.draws = 0;
    v.triangles = 0;
    draw_meshes(v, id, f, vu, su, false);
    if world { draw_sky(f, a); }
    if world && v.show_water && (v.cam.streaming || v.cam.aerial) { draw_water(v, f, a); }
    draw_meshes(v, id, f, vu, su, true);
    gfx::end_pass();
    return true;
}

fn report_eye(v: View&, f: Frame) {
    let height = eye_height(v.cam, f);
    let state = float3 { f.eye.x, height, f.eye.z };
    if v.reported && distance(v.reported_eye, state) < max(10.0, height * 0.05) { return; }
    v.reported = true;
    v.reported_eye = state;
    v.eye = eye_z_up(f);
    v.height = height;
    v.moved = true;
}

fn format_mb(out: u8[>..]&, bytes: i64) { format(out, bytes >> 20); }

// The stats line the original showed over the world, twice a second; the
// CPU time is that of the frames drawn. While the view shows the same
// picture the line stays as it is, so an idle window has nothing new to
// draw (gui/pacing).
fn update_stats(v: View&, now: f64, cpu_ms: f64, drawn: bool) {
    if drawn {
        v.frame_ms = if v.frame_ms == 0.0 { cpu_ms } else { v.frame_ms * 0.9 + cpu_ms * 0.1 };
        v.drew_since = true;
    }
    if v.stats_at == 0.0 { v.stats_at = now; }     // the first half second starts with the first frame
    v.frames += 1;
    if now - v.stats_at < 0.5 { return; }
    let fps = v.frames / max(1e-3, now - v.stats_at);
    v.stats_at = now;
    v.frames = 0;
    if !v.drew_since && v.stats.len > 0 { return; }
    v.drew_since = false;
    var s: u8[>..] = [];
    netfmt::fixed(s, v.frame_ms, 1);
    s.append(" ms CPU    ");
    netfmt::fixed(s, fps, 0);
    s.append(" fps    ");
    index::format_n0(s, v.draws);
    s.append(" draws    ");
    netfmt::fixed(s, v.triangles / 1000000.0, 2);
    format(s, " M triangles    ", v.chunks, " chunks    ");
    format_mb(s, pool.texture_bytes);
    s.append(" MB textures (");
    format_mb(s, pool.detail_bytes);
    s.append(" MB sharp)");
    v.stats.clear();
    v.stats.append(s[..min(s.len, v.stats.cap)]);
}
