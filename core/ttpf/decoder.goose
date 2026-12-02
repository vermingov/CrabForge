// Turns a TTPF texture into RGBA8 pixels: read its bytes from the store,
// pick a mip, untile it, and decode the element format. HDR formats are
// tone-mapped to sRGB with an exposure that puts the 99.5th percentile
// peak at white.

import std;
import math;
import core.bytes;
import core.ttpf.format;
import core.ttpf.texture;
import core.ttpf.gfx10_layout;
import core.ttpf.store;
import core.ttpf.bcn;
namespace ttpf;

struct DecodedTexture { width: u32 = 0, height: u32 = 0, mip: u32 = 0, key: u64 = 0, rgba: u8[>..] = [] }

// The still-compressed blocks of mips mip.. (untiled, row-major), for
// writing a DDS without re-encoding. No levels means no chain.
struct MipChain {
    format: TtpfFormat = TtpfFormat.Unknown,
    width: u32 = 0,
    height: u32 = 0,
    level_ends: i64[..16] = [],
    data: u8[>..] = [],
}

fn level_count(c: const MipChain&) -> i64 { c.level_ends.len }

fn level(c: const MipChain&, i: i64) -> const u8[:] {
    let start = if i == 0 { 0 } else { c.level_ends[i - 1] };
    return c.data[start..c.level_ends[i]];
}

fn total_bytes(c: const MipChain&) -> i64 { c.data.len }

fn out_of_range(name: const u8[:]) -> u8[>..] {
    str("Specified argument was out of the range of valid values. (Parameter '", name, "')")
}

// Decodes the largest mip that fits max_dim (0: no limit) into `out`.
// Returns an error message, empty on success.
fn decode(s: const TtpfStore&, t: const TtpfTexture&, max_dim: u32, out: DecodedTexture&) -> u8[>..] {
    var data: u8[>..] = [];
    let mip, err = read(s, t, max_dim, data);
    if err.len > 0 { return err; }
    return decode_slice(t, data, mip, 0, out);
}

// As decode; with `with_blocks`, also keeps the compressed blocks in
// `chain` where the format and size allow, and decodes from those.
fn decode_with_blocks(s: const TtpfStore&, t: const TtpfTexture&, max_dim: u32, with_blocks: bool,
                      out: DecodedTexture&, chain: MipChain&) -> u8[>..] {
    var data: u8[>..] = [];
    let mip, err = read(s, t, max_dim, data);
    if err.len > 0 { return err; }
    if !with_blocks || !blocks(t, data, mip, chain) { return decode_slice(t, data, mip, 0, out); }
    out.rgba.clear();
    to_rgba(chain.format, level(chain, 0), chain.width, chain.height, out.rgba);
    out.width = chain.width;
    out.height = chain.height;
    out.mip = mip;
    return [];
}

// The block chain for the mip max_dim picks; an empty chain when the
// texture has none. Returns an error message, empty on success.
fn read_blocks(s: const TtpfStore&, t: const TtpfTexture&, max_dim: u32, chain: MipChain&) -> u8[>..] {
    var data: u8[>..] = [];
    let mip, err = read(s, t, max_dim, data);
    if err.len > 0 { return err; }
    blocks(t, data, mip, chain);
    return [];
}

// Only power-of-two block formats (not BC6H) whose mips are exactly their
// block count have a chain; it stops at the first mip that is padded.
fn blocks(t: const TtpfTexture&, data: const u8[:], mip: u32, chain: MipChain&) -> bool {
    chain.level_ends.clear();
    chain.data.clear();
    let l, ok = layout(t);
    return ok && chain_from(l, format_of(t), t.width, t.height, data, mip, chain);
}

// blocks() for any tiled width x height texture of format fmt laid out as l.
fn chain_from(l: const Gfx10Layout&, fmt: TtpfFormat, width: u32, height: u32, data: const u8[:], mip: u32,
              chain: MipChain&) -> bool {
    if block_dim(fmt) != 4 || fmt == TtpfFormat.Bc6U || fmt == TtpfFormat.Bc6S { return false; }
    if !is_pow2(width) || !is_pow2(height) || mip >= l.mips.len { return false; }
    let w = max(width >> mip, 1);
    let h = max(height >> mip, 1);
    if w % 4 != 0 || h % 4 != 0 { return false; }

    let bpe = bytes_per_elem(fmt) as i64;
    for m in (mip as i64)..l.mips.len {
        let need = (div_ceil(max(width >> m, 1), 4) as i64) * div_ceil(max(height >> m, 1), 4) * bpe;
        let place = l.mips[m];
        if (place.width as i64) * place.height * bpe != need { break; }
        untile_slice(l, data, m, 0, chain.data);
        chain.level_ends.push(chain.data.len);
    }
    if chain.level_ends.len == 0 { return false; }
    chain.format = fmt;
    chain.width = w;
    chain.height = h;
    return true;
}

// Reads the texture's bytes into `data` and picks the mip to decode: the
// first that fits max_dim, moved down past any mip lost to BCPack chunks.
fn read(s: const TtpfStore&, t: const TtpfTexture&, max_dim: u32, data: u8[>..]&) -> u32, u8[>..] {
    let l, ok = layout(t);
    if !ok { return 0, str("tile mode ", tile_mode(t), " / format ", format_name(t), " not supported."); }

    var want: u32 = 0;
    if max_dim != 0 {
        while want + 1 < l.mips.len && max(t.width, t.height) >> want > max_dim { want++; }
    }
    if want != 0 {
        var needed = t.size;
        if !l.slice_major && l.slices == 1 {
            let start, end = mip_span(l, want);
            needed = end;
        }
        let part_skipped, err = read_texture(s, t, needed, data);
        if err.len > 0 { return 0, err; }
        var floor: u32 = 0;
        if part_skipped != 0 {
            let best, found = best_mip(s, t);
            floor = if found { best } else { want };
        }
        return max(want, floor), [];
    }

    let skipped, err = read_texture(s, t, t.size, data);
    if err.len > 0 { return 0, err; }
    if skipped == 0 { return 0, []; }
    let best, found = best_mip(s, t);
    if !found { return 0, str(skipped, " bytes in BCPack chunks, no mip outside them (Xbox hardware codec)."); }
    return best, [];
}

// Decodes one mip of one slice from the texture's bytes. Returns an error
// message, empty on success.
fn decode_slice(t: const TtpfTexture&, data: const u8[:], mip: u32, slice: u32, out: DecodedTexture&) -> u8[>..] {
    let fmt = format_of(t);
    if fmt == TtpfFormat.Unknown { return str("unsupported format ", format_name(t), "."); }
    let l, ok = layout(t);
    if !ok { return str("tile mode ", tile_mode(t), " / ", format_name(t), " not supported."); }
    if mip >= l.mips.len { return out_of_range("mip"); }
    if slice >= l.slices { return out_of_range("slice"); }

    let mw = max(t.width >> mip, 1);
    let mh = max(t.height >> mip, 1);
    var linear: u8[>..] = [];
    untile_slice(l, data, mip, slice, linear);
    out.rgba.clear();
    to_rgba(fmt, linear, mw, mh, out.rgba);
    out.width = mw;
    out.height = mh;
    out.mip = mip;
    return [];
}

// Appends w * h RGBA8 pixels decoded from linear (untiled) `data` to `out`.
fn to_rgba(fmt: TtpfFormat, data: const u8[:], w: u32, h: u32, out: u8[>..]&) {
    let wi = w as i64;
    let hi = h as i64;
    if fmt == TtpfFormat.R16F || fmt == TtpfFormat.Rgba16F { decode_half(fmt, data, wi, hi, out); return; }
    if block_dim(fmt) == 1 { decode_linear(fmt, data, wi, hi, out); return; }

    // Short data decodes as if padded with zero blocks.
    let need = ((wi + 3) / 4) * ((hi + 3) / 4) * bytes_per_elem(fmt);
    if data.len >= need { decode_blocks(fmt, data, wi, hi, out); return; }
    var padded: u8[>..] = [];
    padded.append(data);
    push_n(padded, 0 as u8, need - data.len);
    decode_blocks(fmt, padded, wi, hi, out);
}

fn decode_blocks(fmt: TtpfFormat, data: const u8[:], w: i64, h: i64, out: u8[>..]&) {
    if fmt == TtpfFormat.Bc6U || fmt == TtpfFormat.Bc6S {
        decode_hdr(data, w, h, fmt == TtpfFormat.Bc6S, out);
    } else {
        decode_bcn(fmt, data, w, h, out);
    }
}

// MathF.Max: NaN if either side is NaN.
fn max_nan(a: f32, b: f32) -> f32 { if is_nan(a) || is_nan(b) { NAN } else if a > b { a } else { b } }

fn decode_hdr(data: const u8[:], w: i64, h: i64, signed: bool, out: u8[>..]&) {
    var px: f32[>..] = [];
    decode_bc6(data, w, h, signed, px);
    let n = w * h;
    let scale = exposure(n) { i => max_nan(px[i * 3], max_nan(px[i * 3 + 1], px[i * 3 + 2])) };
    for i in n {
        out.push(to_srgb8(px[i * 3] * scale));
        out.push(to_srgb8(px[i * 3 + 1] * scale));
        out.push(to_srgb8(px[i * 3 + 2] * scale));
        out.push(255);
    }
}

fn decode_half(fmt: TtpfFormat, data: const u8[:], w: i64, h: i64, out: u8[>..]&) {
    let bpe = bytes_per_elem(fmt) as i64;
    let single = fmt == TtpfFormat.R16F;
    let n = min(w * h, data.len / bpe);
    fn channel(i: i64, c: i64) -> f32 { bytes::f16le(data, i * bpe + c * 2) }
    let scale = exposure(n) { i =>
        if single { channel(i, 0) } else { max_nan(channel(i, 0), max_nan(channel(i, 1), channel(i, 2))) }
    };
    let base = out.len;
    push_n(out, 0 as u8, w * h * 4);
    for i in n {
        let o = base + i * 4;
        if single {
            let v = to_srgb8(channel(i, 0) * scale);
            out[o] = v;
            out[o + 1] = v;
            out[o + 2] = v;
        } else {
            out[o] = to_srgb8(channel(i, 0) * scale);
            out[o + 1] = to_srgb8(channel(i, 1) * scale);
            out[o + 2] = to_srgb8(channel(i, 2) * scale);
        }
        out[o + 3] = 255;
    }
}

// The scale that maps the 99.5th percentile of finite peaks (sampled to at
// most ~65536) to 1, or 1 when that peak is already at most 1.
fn exposure<F>(n: i64) -> f32 {
    let step = max(1, n / 65536);
    var samples: f32[>..] = [];
    var i = 0;
    while i < n {
        let m: f32 = F(i);
        if is_finite(m) { samples.push(m); }
        i += step;
    }
    if samples.len == 0 { return 1.0; }
    sort(samples);
    let at: f32 = ((samples.len - 1) as f32) * 0.995;
    let peak = samples[at as! i64];
    return if peak > 1.0 { 1.0 / peak } else { 1.0 };
}

fn to_srgb8(v: f32) -> u8 {
    if !is_finite(v) || v <= 0.0 { return 0; }
    if v >= 1.0 { return 255; }
    let one: f32 = 1.0;
    let s: f32 = if v <= 0.0031308 { v * 12.92 } else { 1.055 * pow(v, one / 2.4) - 0.055 };
    return (s * 255.0 + 0.5) as! u8;
}

fn decode_linear(fmt: TtpfFormat, data: const u8[:], w: i64, h: i64, out: u8[>..]&) {
    let bpe = bytes_per_elem(fmt) as i64;
    let base = out.len;
    push_n(out, 255 as u8, w * h * 4);
    for i in w * h {
        let si = i * bpe;
        let o = base + i * 4;
        match fmt {
            Rgba8 => { if si + 4 <= data.len { out[o..o + 4].copy_from(data[si..si + 4]); } },
            Bgra8 => {
                if si + 4 <= data.len {
                    out[o] = data[si + 2];
                    out[o + 1] = data[si + 1];
                    out[o + 2] = data[si];
                    out[o + 3] = data[si + 3];
                }
            },
            R8 => {
                if si < data.len {
                    out[o] = data[si];
                    out[o + 1] = data[si];
                    out[o + 2] = data[si];
                }
            },
            Rg8 => {
                if si + 2 <= data.len {
                    out[o] = data[si];
                    out[o + 1] = data[si + 1];
                    out[o + 2] = 0;
                }
            },
            Rgba16 => {
                if si + 8 <= data.len {
                    out[o] = data[si + 1];
                    out[o + 1] = data[si + 3];
                    out[o + 2] = data[si + 5];
                    out[o + 3] = data[si + 7];
                }
            },
            _ => {},
        }
    }
}
