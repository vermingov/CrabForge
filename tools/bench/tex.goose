// Texture decode benchmark (perf-tex): times the CPU texture paths on
// synthetic blocks and on TTPF stores, and prints a checksum of every
// output so a faster decoder can be checked against the old one.
//
//   texbench blocks [reps] [name part]  BC1-BC7 and BC6H decode, Gfx10 untiling
//   texbench store <folder> <max_dim> [reps] [blocks]  catalog_decode(_blocks) of every texture
//   texbench detail <folder> <max_dim> [reps]  a detail job's RGBA8 decode against its block chain

import std;
import os;
import core.ttpf.format;
import core.ttpf.gfx10_layout;
import core.ttpf.bcn;
import core.ttpf.decoder;
import core.ttpf.texture;
import core.model.texture_catalog;
namespace texbench;

var seed: u64 = 0x9e3779b97f4a7c15;

fn next() -> u64 {
    seed ^= seed << 13;
    seed ^= seed >> 7;
    seed ^= seed << 17;
    return seed;
}

fn random_bytes(n: i64, out: u8[>..]&) {
    out.clear();
    var i = 0;
    while i < n {
        let v = next();
        for k in 8 { if i + k < n { out.push((v >> (8 * k)) as! u8); } }
        i += 8;
    }
}

fn fnv(h: u64, data: const u8[:]) -> u64 {
    var x = h;
    for c in data { x = (x ^ c) * 0x100000001b3; }
    return x;
}

// BC7 blocks spread over the modes a real encoder picks (mostly 6, 1, 5 and 3).
fn bc7_modes(out: u8[>..]&) {
    let picks: i64[20] = [6, 6, 6, 6, 6, 6, 1, 1, 1, 1, 5, 5, 5, 3, 3, 4, 2, 0, 7, 8];
    for b in out.len / 16 {
        let mode = picks[(next() % 20) as! i64];
        if mode == 8 { out[b * 16] = 0; continue; }
        out[b * 16] = (((out[b * 16] as u32) << (mode + 1) | (1 << mode)) & 0xff) as u8;
    }
}

// BC6H blocks with a valid type in the low bits.
fn bc6_types(out: u8[>..]&) {
    let types: u8[14] = [0, 1, 2, 3, 6, 7, 10, 11, 14, 15, 18, 22, 26, 30];
    for b in out.len / 16 {
        let t = types[(next() % 14) as! i64];
        out[b * 16] = if t < 2 { (out[b * 16] & 0xfc) | t } else { (out[b * 16] & 0xe0) | t };
    }
}

struct Timing { best: f64, median: f64, sum: u64 }

// Times F, which returns a checksum of its output (outside the time, in check).
fn timed<F>(reps: i64) -> Timing {
    var times: f64[>..] = [];
    for k in reps {
        let t = clock();
        F(false);
        times.push(clock() - t);
    }
    sort(times);
    return Timing { best: times[0], median: times[times.len / 2], sum: F(true) };
}

fn line(name: const u8[:], t: Timing, pixels: i64) {
    var s: u8[>..] = [];
    format(s, name, " median_ms=");
    format_flt(s, t.median * 1000.0, 2);
    s.append(" best_ms=");
    format_flt(s, t.best * 1000.0, 2);
    s.append(" mpix_s=");
    format_flt(s, pixels / t.best / 1e6, 1);
    s.append(" sum=");
    format_uint(s, t.sum, 16);
    print(s);
}

var only: u8[>..] = [];      // run only the benchmarks whose name contains this

fn bench_format(name: const u8[:], fmt: ttpf::TtpfFormat, data: const u8[:], side: i64, reps: i64) {
    if find(name, only) < 0 { return; }
    var out: u8[>..] = [];
    let t = timed(reps) { check =>
        out.clear();
        ttpf::to_rgba(fmt, data, side as u32, side as u32, out);
        if check { fnv(0xcbf29ce484222325, out) } else { 0 }
    };
    line(name, t, side * side);
}

fn bench_untile(name: const u8[:], sw: ttpf::Swizzle, w: u32, h: u32, bpe: u32, reps: i64) {
    if find(name, only) < 0 { return; }
    let l, ok = ttpf::create(sw, w, h, 1, bpe);
    if !ok { print(name, " layout failed"); return; }
    var src: u8[>..] = [];
    random_bytes(l.total as i64, src);
    var out: u8[>..] = [];
    let t = timed(reps) { check =>
        out.clear();
        ttpf::untile_slice(l, src, 0, 0, out);
        if check { fnv(0xcbf29ce484222325, out) } else { 0 }
    };
    line(name, t, (w as i64) * h);
}

fn blocks(reps: i64) {
    let side = 2048;
    let n = (side / 4) * (side / 4);
    var raw8: u8[>..] = [];
    var raw16: u8[>..] = [];
    random_bytes(n * 8, raw8);
    random_bytes(n * 16, raw16);
    var bc7 = copy(raw16);
    bc7_modes(bc7);
    var bc6 = copy(raw16);
    bc6_types(bc6);
    bench_format("bc1_2048", ttpf::TtpfFormat.Bc1, raw8, side, reps);
    bench_format("bc3_2048", ttpf::TtpfFormat.Bc3, raw16, side, reps);
    bench_format("bc4_2048", ttpf::TtpfFormat.Bc4, raw8, side, reps);
    bench_format("bc5_2048", ttpf::TtpfFormat.Bc5, raw16, side, reps);
    bench_format("bc7_2048", ttpf::TtpfFormat.Bc7, bc7, side, reps);
    bench_format("bc7_random_2048", ttpf::TtpfFormat.Bc7, raw16, side, reps);
    bench_format("bc6u_1024", ttpf::TtpfFormat.Bc6U, bc6[..bc6.len / 4], 1024, reps);
    bench_format("bc6s_1024", ttpf::TtpfFormat.Bc6S, bc6[..bc6.len / 4], 1024, reps);
    bench_untile("untile_s4k_bc7_2048", ttpf::Swizzle.S4K, 512, 512, 16, reps);
    bench_untile("untile_d64k_bc7_2048", ttpf::Swizzle.D64K, 512, 512, 16, reps);
    bench_untile("untile_s4k_bc1_2048", ttpf::Swizzle.S4K, 512, 512, 8, reps);
    bench_untile("untile_s4k_rgba8_1024", ttpf::Swizzle.S4K, 1024, 1024, 4, reps);
}

fn store(folder: const u8[:], max_dim: u32, reps: i64, with_blocks: bool) {
    var c = model::TextureCatalog {};
    model::build_catalog(c, folder, max_dim);
    var hashes: u64[>..] = [];
    for t in c.textures { hashes.push(t.hash); }
    var d = ttpf::DecodedTexture { .. };
    var chain = ttpf::MipChain { .. };
    var pixels = 0;
    let t = timed(reps) { check =>
        var h: u64 = 0xcbf29ce484222325;
        pixels = 0;
        for k in hashes {
            let ok = if with_blocks { model::catalog_decode_blocks(c, k, d, chain) } else { model::catalog_decode(c, k, d) };
            if ok {
                if check { h = fnv(h, d.rgba); }
                pixels += d.rgba.len / 4;
            }
        }
        h
    };
    line(str(if with_blocks { "store_blocks_" } else { "store_" }, hashes.len, "tex_max", max_dim), t, pixels);
}

// A detail texture job (jobs.goose texture()) for every texture at max_dim:
// the RGBA8 decode it was, then the block chain it is where the GPU takes the format.
fn detail(folder: const u8[:], max_dim: u32, reps: i64, only_native: bool) {
    var c = model::TextureCatalog {};
    model::build_catalog(c, folder, max_dim);
    var hashes: u64[>..] = [];
    for t in c.textures {
        let f = ttpf::format_of(t);
        let native = f == ttpf::TtpfFormat.Bc1 || f == ttpf::TtpfFormat.Bc3 || f == ttpf::TtpfFormat.Bc7;
        if native || !only_native { hashes.push(t.hash); }
    }
    var d = ttpf::DecodedTexture { .. };
    var bytes = 0;
    let rgba = timed(reps) { check =>
        bytes = 0;
        for k in hashes { if model::catalog_decode(c, k, d) { bytes += d.rgba.len * 4 / 3; } }
        0 as u64
    };
    print("detail_rgba max", max_dim, " gpu_mb=", bytes >> 20);
    line(str("detail_rgba_max", max_dim), rgba, 0);
    var chain = ttpf::MipChain { .. };
    var native = 0;
    let blocks = timed(reps) { check =>
        bytes = 0;
        native = 0;
        for k in hashes {
            let ok = model::catalog_mips(c, k, max_dim, chain) { f =>
                f == ttpf::TtpfFormat.Bc1 || f == ttpf::TtpfFormat.Bc3 || f == ttpf::TtpfFormat.Bc7
            };
            if !ok { continue; }
            if chain.format == ttpf::TtpfFormat.Rgba8 { bytes += chain.data.len * 4 / 3; } else { bytes += chain.data.len; native++; }
        }
        0 as u64
    };
    print("detail_native max", max_dim, " gpu_mb=", bytes >> 20, " native=", native, "/", hashes.len);
    line(str("detail_native_max", max_dim), blocks, 0);
}

fn run() -> i32 {
    let a = args();
    fn reps_at(i: i64, dflt: i64) -> i64 {
        if a.len <= i { return dflt; }
        let r, ok = parse_int(a[i]);
        return if ok { r } else { dflt };
    }
    if a.len >= 2 && a[1] == "blocks" {
        if a.len >= 4 { only.append(a[3]); }
        blocks(reps_at(2, 5));
        return 0;
    }
    if a.len >= 4 && a[1] == "store" {
        let m, ok = parse_int(a[3]);
        store(a[2], m as u32, reps_at(4, 3), a.len >= 6 && a[5] == "blocks");
        return 0;
    }
    if a.len >= 4 && a[1] == "detail" {
        let m, ok = parse_int(a[3]);
        detail(a[2], m as u32, reps_at(4, 3), a.len >= 6 && a[5] == "native");
        return 0;
    }
    print("usage: texbench blocks [reps] | store <folder> <max_dim> [reps] [blocks] | detail <folder> <max_dim> [reps] [native]");
    return 2;
}
