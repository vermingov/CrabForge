// World streaming on a synthetic map (tools/bench/stream_world.py): the
// World page's own streaming code (worldview, render::jobs, render::poll)
// driven without its widgets on a headless device. It loads the whole map,
// waits until nothing is loading, jumps the camera and waits again, then
// flies a straight line at 120 m/s. Reported per phase:
//   settle   seconds until no chunk is loading and none is wanted
//   main     main-thread milliseconds per frame (poll_results + pump):
//            median, p99 and max
//   chunks   chunks loaded, and geometry megabytes
// and for the run: process CPU seconds (main + workers) and peak RSS.
// Frames are paced to 60 Hz; the meshes are uploaded but not drawn.

import std;
import os;
import vec;
import gfx;
import core.index.indexer;
import core.index.parallel;
import gui.game;
import gui.pages.world;
import gui.render.gpu;
import gui.render.jobs;
namespace stream_bench;

let FRAME: f64 = 1.0 / 60.0;
let HEIGHT: f32 = 60.0;
let SETTLE_LIMIT: f64 = 240.0;

fn proc_field(path: const u8[:], key: const u8[:]) -> i64 {
    var text: u8[>..] = [];
    if !read_file(path, text) { return -1; }
    let at = find(text, key);
    if at < 0 { return -1; }
    var v: i64 = 0;
    var i = at + key.len;
    while i < text.len && (text[i] == ' ' || text[i] == '\t') { i++; }
    while i < text.len && text[i] >= '0' && text[i] <= '9' { v = v * 10 + (text[i] - '0'); i++; }
    return v;
}

// utime + stime of the whole process, from /proc/self/stat (clock ticks of 1/100 s).
fn cpu_seconds() -> f64 {
    var text: u8[>..] = [];
    if !read_file("/proc/self/stat", text) { return -1.0; }
    let close = rfind(text, ")");
    let fields = split(text[close + 2..], ' ');
    let u, uok = parse_int(fields[11]);
    let s, sok = parse_int(fields[12]);
    return if uok && sok { (u + s) / 100.0 } else { -1.0 };
}

// Main-thread seconds per frame, and the worst frame's split: uploads
// (render::poll), the page's results and pumping, camera moves.
struct Split { upload: f64 = 0.0, results: f64 = 0.0, moved: f64 = 0.0 }

struct Phase { start: f64 = 0.0, cpu: f64 = 0.0, worst: Split = Split {}, worst_total: f64 = 0.0, frames: f64[>..] = [] }

fn begin(p: Phase&) {
    p.frames.clear();
    p.worst = Split {};
    p.worst_total = 0.0;
    p.start = gfx::time();
    p.cpu = cpu_seconds();
}

fn geometry_mb() -> i64 {
    var total: i64 = 0;
    worldview::loaded.each() { k, b => total += b; };
    return total >> 20;
}

fn report(name: const u8[:], p: Phase&, settle: f64) {
    sort(p.frames) { a, b => a < b };
    let n = p.frames.len;
    let med = if n > 0 { p.frames[n / 2] } else { 0.0 };
    let p99 = if n > 0 { p.frames[min(n - 1, n * 99 / 100)] } else { 0.0 };
    let top = if n > 0 { p.frames[n - 1] } else { 0.0 };
    var s: u8[>..] = [];
    format(s, name, ": settle ");
    format_flt(s, settle, 2);
    s.append(" s  main ms median ");
    format_flt(s, med * 1000.0, 2);
    s.append(" p99 ");
    format_flt(s, p99 * 1000.0, 2);
    s.append(" max ");
    format_flt(s, top * 1000.0, 2);
    format(s, "  frames ", n, "  chunks ", worldview::loaded.count, "  geometry ", geometry_mb(), " MB  cpu ");
    format_flt(s, cpu_seconds() - p.cpu, 2);
    s.append(" s\n    worst frame: upload ");
    format_flt(s, p.worst.upload * 1000.0, 2);
    s.append(" ms, results + pump ");
    format_flt(s, p.worst.results * 1000.0, 2);
    s.append(" ms, camera ");
    format_flt(s, p.worst.moved * 1000.0, 2);
    s.append(" ms\n");
    print(s);
}

// One frame of what worldview::draw does for streaming, timed; `eye` is
// where the camera moved to this frame, if `moving`.
fn frame(p: Phase&, moving: bool = false, eye: float2 = float2_0) {
    let t0 = gfx::time();
    gfx::frame();
    let a = gfx::time();
    render::poll();
    let b = gfx::time();
    worldview::poll_results();
    let c = gfx::time();
    if moving { worldview::update_camera(float3 { eye.x, eye.y, HEIGHT }, HEIGHT); }
    if worldview::streaming && worldview::in_flight() < worldview::max_in_flight() && gfx::time() - worldview::pumped_at > 0.25 {
        worldview::pump();
    }
    let d = gfx::time();
    p.frames.push(d - a);
    if d - a > p.worst_total {
        p.worst_total = d - a;
        p.worst = Split { upload: b - a, results: c - b, moved: d - c };
    }
    let left = FRAME - (gfx::time() - t0);
    if left > 0.0 { sleep(left); }
}

fn idle() -> bool {
    // Held back for the LOD links (a first open) is not settled.
    if worldview::loading.count > 0 || render::backlog || worldview::waiting_for_links { return false; }
    worldview::pump();
    return worldview::loading.count == 0;
}

// Frames until nothing is loading; seconds taken.
fn settle(p: Phase&) -> f64 {
    while gfx::time() - p.start < SETTLE_LIMIT {
        frame(p);
        if idle() { break; }
    }
    return gfx::time() - p.start;
}

fn move_to(x: f32, y: f32) { worldview::update_camera(float3 { x, y, HEIGHT }, HEIGHT); }

fn run(argv: u8[:][:]) -> i32 {
    guard argv.len >= 3 else {
        print("usage: streambench GAME INDEX_DIR [--entire]\n");
        return 2;
    }
    game::root.append(argv[1]);
    game::index_dir.append(argv[2]);
    make_dir(game::index_dir);
    game::load();
    if game::ix.entries.len == 0 {
        var local = index::Index { .. };
        index::index_game_parallel(local, game::root, game::index_dir) { msg => };
        game::load();
    }
    print("entries ", game::ix.entries.len, "  workers ", render::worker_count(), "\n");

    guard gfx::open("streambench", 640, 360, gfx::NO_VSYNC) else {
        print("gfx: ", gfx::error(), "\n");
        return 1;
    }
    defer gfx::close();

    var p = Phase {};
    begin(p);
    worldview::load_world(argv.len > 3 && argv[3] == "--entire");
    report("open", p, settle(p));

    let jumps: float2[4] = [float2 { 600.0, 600.0 }, float2 { 2600.0, 600.0 }, float2 { 2600.0, 2600.0 }, float2 { 600.0, 2600.0 }];
    var total: f64 = 0.0;
    var worst: f64 = 0.0;
    var all = Phase {};
    begin(all);
    for j in jumps {
        begin(p);
        move_to(j.x, j.y);
        let t = settle(p);
        total += t;
        worst = max(worst, t);
        all.frames.append(p.frames);
        if p.worst_total > all.worst_total { all.worst_total = p.worst_total; all.worst = p.worst; }
    }
    var s: u8[>..] = [];
    s.append("jumps: mean settle ");
    format_flt(s, total / jumps.len, 2);
    s.append(" s, worst ");
    format_flt(s, worst, 2);
    s.append(" s\n");
    print(s);
    report("jumps", all, total);

    // 120 m/s from (600, 1600) to (2600, 1600).
    begin(p);
    var x: f32 = 600.0;
    while x < 2600.0 {
        frame(p, true, float2 { x, 1600.0 });
        x += 2.0;
    }
    let flight = gfx::time() - p.start;
    report("flight", p, flight);
    begin(p);
    report("after flight", p, settle(p));

    print("peak RSS ", proc_field("/proc/self/status", "VmHWM:") >> 10, " MB\n");
    // Workers give their scratch back after a second without jobs (render::IDLE_MS).
    begin(p);
    while gfx::time() - p.start < 2.5 { frame(p); }
    print("RSS after 2.5 s idle ", proc_field("/proc/self/status", "VmRSS:") >> 10, " MB\n");
    return 0;
}
