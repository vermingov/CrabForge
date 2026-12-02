// BC1-BC7 block decoders.
//
// The C# decoded through BCnEncoder.Net 2.2; these follow its conventions
// so the pixels come out the same: BC1 decodes with punch-through alpha
// (index 3 of a c0 <= c1 block is transparent black), BC2/BC3 colour
// blocks always use the four-colour palette, interpolation truncates
// (with +2 / +3 rounding only for the BC4 palettes), BC4 lands in red and
// BC5 in red and green with the rest 0 and alpha 255, and an invalid BC7
// or BC6H mode decodes to magenta. Pixel i of a block is (i % 4, i / 4).
//
// Ported from BCnEncoder.NET 2.2.1 by Nomi Lakkala (MIT OR Unlicense; see THIRD_PARTY_NOTICES.md).

import std;
import core.bytes;
import core.ttpf.format;
import core.ttpf.bptc_tables;
namespace ttpf;

fn rgb565(c: u16, pal: u8[16]&, at: i64) {
    let r = (c >> 11) & 31;
    let g = (c >> 5) & 63;
    let b = c & 31;
    pal[at] = ((r << 3) | (r >> 2)) as! u8;
    pal[at + 1] = ((g << 2) | (g >> 4)) as! u8;
    pal[at + 2] = ((b << 3) | (b >> 2)) as! u8;
    pal[at + 3] = 255;
}

// The colour half of BC1/BC2/BC3. Only a BC1 block switches to the
// three-colour palette when c0 <= c1.
fn decode_color_block(b: const u8[:], bc1: bool, px: u8[64]&) {
    let c0 = bytes::u16le(b, 0);
    let c1 = bytes::u16le(b, 2);
    let indices = bytes::u32le(b, 4);
    var pal: u8[16] = [0; 16];
    rgb565(c0, pal, 0);
    rgb565(c1, pal, 4);
    let three = bc1 && c0 <= c1;
    for ch in 3 {
        let a = pal[ch] as i64;
        let z = pal[4 + ch] as i64;
        if three {
            pal[8 + ch] = ((a + z) / 2) as u8;
            pal[12 + ch] = 0;
        } else {
            pal[8 + ch] = ((2 * a + z) / 3) as u8;
            pal[12 + ch] = ((a + 2 * z) / 3) as u8;
        }
    }
    pal[11] = 255;
    pal[15] = if three { 0 } else { 255 };
    for i in 16 {
        let ci = ((indices >> (2 * i)) & 3) as i64 * 4;
        set_pixel(px, i, pal[ci], pal[ci + 1], pal[ci + 2], pal[ci + 3]);
    }
}

// One BC4 channel (also BC3 alpha and each BC5 channel): 16 values.
fn decode_component_block(b: const u8[:], out: u8[16]&) {
    let bits = bytes::u64le(b, 0);
    let e0 = b[0] as i64;
    let e1 = b[1] as i64;
    var v: u8[8] = [0; 8];
    v[0] = b[0];
    v[1] = b[1];
    if e0 > e1 {
        for n in 1..7 { v[n + 1] = (((7 - n) * e0 + n * e1 + 3) / 7) as u8; }
    } else {
        for n in 1..5 { v[n + 1] = (((5 - n) * e0 + n * e1 + 2) / 5) as u8; }
        v[6] = 0;
        v[7] = 255;
    }
    for i in 16 { out[i] = v[((bits >> (16 + 3 * i)) & 7) as i64]; }
}

fn set_pixel(px: u8[64]&, i: i64, r: u8, g: u8, b: u8, a: u8) {
    px[i * 4] = r;
    px[i * 4 + 1] = g;
    px[i * 4 + 2] = b;
    px[i * 4 + 3] = a;
}

fn decode_bc1_block(b: const u8[:], px: u8[64]&) { decode_color_block(b, true, px); }

fn decode_bc2_block(b: const u8[:], px: u8[64]&) {
    decode_color_block(b[8..16], false, px);
    let alphas = bytes::u64le(b, 0);
    for i in 16 { px[i * 4 + 3] = (((alphas >> (4 * i)) & 15) * 17) as u8; }
}

fn decode_bc3_block(b: const u8[:], px: u8[64]&) {
    decode_color_block(b[8..16], false, px);
    var a: u8[16] = [0; 16];
    decode_component_block(b[0..8], a);
    for i in 16 { px[i * 4 + 3] = a[i]; }
}

fn decode_bc4_block(b: const u8[:], px: u8[64]&) {
    var r: u8[16] = [0; 16];
    decode_component_block(b, r);
    for i in 16 { set_pixel(px, i, r[i], 0, 0, 255); }
}

fn decode_bc5_block(b: const u8[:], px: u8[64]&) {
    var r: u8[16] = [0; 16];
    var g: u8[16] = [0; 16];
    decode_component_block(b[0..8], r);
    decode_component_block(b[8..16], g);
    for i in 16 { set_pixel(px, i, r[i], g[i], 0, 255); }
}

// Bits [at, at + n) of a 128-bit block held as two little-endian halves; n <= 32.
fn bits128(lo: u64, hi: u64, at: i64, n: i64) -> u64 {
    let mask = ((1 as u64) << n) - 1;
    if at + n <= 64 { return (lo >> at) & mask; }
    if at >= 64 { return (hi >> (at - 64)) & mask; }
    return ((lo >> at) | (hi << (64 - at))) & mask;
}

struct BitCursor { lo: u64, hi: u64, pos: i64 }

fn take(c: BitCursor&, n: i64) -> u32 {
    let v = bits128(c.lo, c.hi, c.pos, n);
    c.pos += n;
    return v as u32;
}

let WEIGHTS2: i64[4] = [0, 21, 43, 64];
let WEIGHTS3: i64[8] = [0, 9, 18, 27, 37, 46, 55, 64];
let WEIGHTS4: i64[16] = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64];

fn bptc_interpolate(e0: i64, e1: i64, index: i64, precision: i64) -> i64 {
    let w = match precision { 2 => WEIGHTS2[index & 3], 3 => WEIGHTS3[index & 7], _ => WEIGHTS4[index & 15] };
    return ((64 - w) * e0 + w * e1 + 32) >> 6;
}

fn is_anchor(i: i64, subsets: i64, partition: i64) -> bool {
    if i == 0 { return true; }
    if subsets == 2 { return i == ANCHORS2[partition]; }
    if subsets == 3 { return i == ANCHORS3_2[partition] || i == ANCHORS3_3[partition]; }
    return false;
}

fn subset_of(i: i64, subsets: i64, partition: i64) -> i64 {
    if subsets == 2 { return PARTITIONS2[partition * 16 + i]; }
    if subsets == 3 { return PARTITIONS3[partition * 16 + i]; }
    return 0;
}

// The anchor pixels of a partition besides pixel 0 (-1: none): they store one index bit fewer.
fn anchors(subsets: i64, partition: i64) -> i64, i64 {
    if subsets == 2 { return ANCHORS2[partition], -1; }
    if subsets == 3 { return ANCHORS3_2[partition], ANCHORS3_3[partition]; }
    return -1, -1;
}

// One index per pixel, read in order; each subset's anchor pixel stores one bit fewer.
fn read_indices(c: BitCursor&, bits: i64, subsets: i64, partition: i64, out: u8[16]&) {
    let a1, a2 = anchors(subsets, partition);
    out[0] = take(c, bits - 1) as u8;
    for i in 1..16 {
        let n = if i == a1 || i == a2 { bits - 1 } else { bits };
        out[i] = take(c, n) as u8;
    }
}

let BC7_SUBSETS: i64[8] = [3, 2, 3, 2, 1, 1, 1, 2];
let BC7_PARTITION_BITS: i64[8] = [4, 6, 6, 6, 0, 0, 0, 6];
let BC7_ROTATION_BITS: i64[8] = [0, 0, 0, 0, 2, 2, 0, 0];
let BC7_SELECTOR_BITS: i64[8] = [0, 0, 0, 0, 1, 0, 0, 0];
let BC7_COLOR_BITS: i64[8] = [4, 6, 5, 7, 5, 7, 7, 5];
let BC7_ALPHA_BITS: i64[8] = [0, 0, 0, 0, 6, 8, 7, 5];
let BC7_ENDPOINT_PBITS: bool[8] = [true, false, false, true, false, false, true, true];
let BC7_SHARED_PBITS: bool[8] = [false, true, false, false, false, false, false, false];
let BC7_INDEX_BITS: i64[8] = [3, 3, 2, 2, 2, 2, 4, 2];
let BC7_INDEX2_BITS: i64[8] = [0, 0, 0, 0, 3, 2, 0, 0];

// Widens a field of `precision` bits (p-bit included) to 8 by repeating its top bits.
fn widen(v: u8, precision: i64) -> u8 {
    let w = ((v as u32) << (8 - precision)) & 0xff;
    return (w | (w >> precision)) as u8;
}

fn decode_bc7_block(b: const u8[:], px: u8[64]&) {
    var mode = 0;
    while mode < 8 && (b[0] >> mode) & 1 == 0 { mode++; }
    if mode == 8 {
        for i in 16 { set_pixel(px, i, 255, 0, 255, 255); }
        return;
    }
    var c = BitCursor { lo: bytes::u64le(b, 0), hi: bytes::u64le(b, 8), pos: mode + 1 };
    let subsets = BC7_SUBSETS[mode];
    let partition = take(c, BC7_PARTITION_BITS[mode]) as i64;
    let rotation = take(c, BC7_ROTATION_BITS[mode]);
    let selector = take(c, BC7_SELECTOR_BITS[mode]);
    let endpoints = subsets * 2;

    var ep: u8[24] = [0; 24];
    for ch in 3 {
        for e in endpoints { ep[e * 4 + ch] = take(c, BC7_COLOR_BITS[mode]) as u8; }
    }
    let alpha_bits = BC7_ALPHA_BITS[mode];
    if alpha_bits > 0 {
        for e in endpoints { ep[e * 4 + 3] = take(c, alpha_bits) as u8; }
    }
    let has_pbits = BC7_ENDPOINT_PBITS[mode] || BC7_SHARED_PBITS[mode];
    if has_pbits {
        var pbits: u8[6] = [0; 6];
        if BC7_ENDPOINT_PBITS[mode] {
            for e in endpoints { pbits[e] = take(c, 1) as u8; }
        } else {
            for s in subsets {
                let p = take(c, 1) as u8;
                pbits[2 * s] = p;
                pbits[2 * s + 1] = p;
            }
        }
        for e in endpoints {
            for ch in 4 { ep[e * 4 + ch] = ep[e * 4 + ch] << 1 | pbits[e]; }
        }
    }
    let pbit = if has_pbits { 1 } else { 0 };
    let color_precision = BC7_COLOR_BITS[mode] + pbit;
    let alpha_precision = if alpha_bits > 0 { alpha_bits + pbit } else { 0 };
    for e in endpoints {
        for ch in 3 { ep[e * 4 + ch] = widen(ep[e * 4 + ch], color_precision); }
        ep[e * 4 + 3] = if alpha_bits > 0 { widen(ep[e * 4 + 3], alpha_precision) } else { 255 };
    }

    // Modes 4 and 5 carry a second index set; mode 4's selector swaps which
    // of the two sets colour and alpha use.
    var first: u8[16] = [0; 16];
    var second: u8[16] = [0; 16];
    read_indices(c, BC7_INDEX_BITS[mode], subsets, partition, first);
    let second_bits = BC7_INDEX2_BITS[mode];
    if second_bits > 0 { read_indices(c, second_bits, subsets, partition, second); }
    let swapped = selector == 1;
    let color_bits = if swapped { second_bits } else { BC7_INDEX_BITS[mode] };
    let alpha_index_bits = if second_bits > 0 {
        if swapped { BC7_INDEX_BITS[mode] } else { second_bits }
    } else if alpha_bits > 0 { BC7_INDEX_BITS[mode] } else { 0 };

    // Every value an index can pick, per subset: rgb at (s * 16 + k) * 4 + ch, alpha at s * 16 + k.
    var colors: u8[192] = [0; 192];
    var alphas: u8[48] = [0; 48];
    let cw = weights(color_bits);
    let aw = weights(alpha_index_bits);
    for s in subsets {
        for ch in 3 {
            let e0 = ep[s * 8 + ch] as i64;
            let e1 = ep[s * 8 + 4 + ch] as i64;
            for w, k in cw { colors[(s * 16 + k) * 4 + ch] = (((64 - w) * e0 + w * e1 + 32) >> 6) as u8; }
        }
        let a0 = ep[s * 8 + 3] as i64;
        let a1 = ep[s * 8 + 7] as i64;
        if alpha_index_bits == 0 { alphas[s * 16] = ep[s * 8 + 3]; }
        for w, k in aw { alphas[s * 16 + k] = (((64 - w) * a0 + w * a1 + 32) >> 6) as u8; }
    }

    let part = if subsets == 3 { PARTITIONS3[partition * 16..partition * 16 + 16] } else { PARTITIONS2[partition * 16..partition * 16 + 16] };
    for i in 16 {
        let s = if subsets == 1 { 0 } else { part[i] as i64 };
        let ci = if swapped { second[i] } else { first[i] };
        let ai = if alpha_index_bits == 0 { 0 } else if second_bits == 0 || swapped { first[i] } else { second[i] };
        let at = (s * 16 + ci) * 4;
        var out: u8[4] = [colors[at], colors[at + 1], colors[at + 2], alphas[s * 16 + ai]];
        if rotation != 0 {
            let r = (rotation - 1) as i64;
            let t = out[r];
            out[r] = out[3];
            out[3] = t;
        }
        set_pixel(px, i, out[0], out[1], out[2], out[3]);
    }
}

// The interpolation weights of `bits`-bit indices; none for 0 bits.
fn weights(bits: i64) -> const i64[:] {
    return match bits { 2 => WEIGHTS2[..], 3 => WEIGHTS3[..], 4 => WEIGHTS4[..], _ => WEIGHTS4[0..0] };
}

// BC6H mode numbers are BCnEncoder's block types: the low 2 bits when they
// are 0 or 1, else the low 5 bits.
fn bc6_type(lo: u64) -> i64 {
    if (lo & 3) < 2 { return (lo & 3) as i64; }
    let t = (lo & 31) as i64;
    match t {
        2, 3, 6, 7, 10, 11, 14, 15, 18, 22, 26, 30 => t,
        _ => -1,
    }
}

fn bc6_endpoint_bits(t: i64) -> i64 {
    match t {
        0 => 10, 1 => 7, 2, 6, 10 => 11, 14 => 9, 18, 22, 26 => 8, 30 => 6,
        3 => 10, 7 => 11, 11 => 12, 15 => 16, _ => 0,
    }
}

fn bc6_delta_bits(t: i64) -> i64, i64, i64 {
    match t {
        0, 14 => { return 5, 5, 5; },
        1 => { return 6, 6, 6; },
        2 => { return 5, 4, 4; },
        6 => { return 4, 5, 4; },
        10 => { return 4, 4, 5; },
        18 => { return 6, 5, 5; },
        22 => { return 5, 6, 5; },
        26 => { return 5, 5, 6; },
        7 => { return 9, 9, 9; },
        11 => { return 8, 8, 8; },
        15 => { return 4, 4, 4; },
        _ => { return 0, 0, 0; },
    }
}

fn bc6_has_subsets(t: i64) -> bool { t != 3 && t != 7 && t != 11 && t != 15 }

fn bc6_transformed(t: i64) -> bool { t != 3 && t != 30 }

fn sign_extend(v: i64, precision: i64) -> i64 {
    let sign = (1 as i64) << (precision - 1);
    let number = sign - 1;
    if (v & sign) != 0 { return ~number | (v & number); }
    return v & number;
}

fn bc6_unquantize(v: i64, bits: i64, signed: bool) -> i64 {
    if !signed {
        if bits >= 15 { return v; }
        if v == 0 { return 0; }
        if v == ((1 as i64) << bits) - 1 { return 0xffff; }
        return ((v << 15) + 0x4000) >> (bits - 1);
    }
    if bits >= 16 { return v; }
    let negative = v < 0;
    let m = if negative { -v } else { v };
    var q = 0;
    if m == 0 {
        q = 0;
    } else if m >= ((1 as i64) << (bits - 1)) - 1 {
        q = 0x7fff;
    } else {
        q = ((m << 15) + 0x4000) >> (bits - 1);
    }
    return if negative { -q } else { q };
}

// The interpolated value scaled into half-float bits, then widened to f32.
fn bc6_finish(v: i64, signed: bool) -> f32 {
    if !signed { return bytes::half(((v * 31) >> 6) as! u16); }
    let c = if v < 0 { -(((-v) * 31) >> 5) } else { (v * 31) >> 5 };
    let bits = if c < 0 { 0x8000 | -c } else { c };
    return bytes::half(bits as! u16);
}

// Endpoints exactly as BCnEncoder's ExtractEp0..3 read them: rgb of up to
// four endpoints, before sign extension and delta decoding.
fn bc6_raw_endpoints(lo: u64, hi: u64, t: i64, ep: i64[12]&) {
    fn e(at: i64, n: i64) -> i64 { bits128(lo, hi, at, n) as i64 }
    let eb = bc6_endpoint_bits(t);
    let dr, dg, db = bc6_delta_bits(t);

    var r0 = e(5, min(10, eb));
    var g0 = e(15, min(10, eb));
    var b0 = e(25, min(10, eb));
    match t {
        2 => { r0 |= e(40, 1) << 10; g0 |= e(49, 1) << 10; b0 |= e(59, 1) << 10; },
        6 => { r0 |= e(39, 1) << 10; g0 |= e(50, 1) << 10; b0 |= e(59, 1) << 10; },
        10 => { r0 |= e(39, 1) << 10; g0 |= e(49, 1) << 10; b0 |= e(60, 1) << 10; },
        7 => { r0 |= e(44, 1) << 10; g0 |= e(54, 1) << 10; b0 |= e(64, 1) << 10; },
        11 => {
            r0 |= e(44, 1) << 10 | e(43, 1) << 11;
            g0 |= e(54, 1) << 10 | e(53, 1) << 11;
            b0 |= e(64, 1) << 10 | e(63, 1) << 11;
        },
        15 => {
            r0 |= e(44, 1) << 10 | e(43, 1) << 11 | e(42, 1) << 12 | e(41, 1) << 13 | e(40, 1) << 14 | e(39, 1) << 15;
            g0 |= e(54, 1) << 10 | e(53, 1) << 11 | e(52, 1) << 12 | e(51, 1) << 13 | e(50, 1) << 14 | e(49, 1) << 15;
            b0 |= e(64, 1) << 10 | e(63, 1) << 11 | e(62, 1) << 12 | e(61, 1) << 13 | e(60, 1) << 14 | e(59, 1) << 15;
        },
        _ => {},
    }

    var r1 = 0;
    var g1 = 0;
    var b1 = 0;
    if bc6_transformed(t) {
        r1 = e(35, min(5, dr));
        g1 = e(45, min(5, dg));
        b1 = e(55, min(5, db));
    }
    match t {
        1 => { r1 |= e(40, 1) << 5; g1 |= e(50, 1) << 5; b1 |= e(60, 1) << 5; },
        18 => { r1 |= e(40, 1) << 5; },
        22 => { g1 |= e(50, 1) << 5; },
        26 => { b1 |= e(60, 1) << 5; },
        30 => { r1 = e(35, 6); g1 = e(45, 6); b1 = e(55, 6); },
        3 => { r1 = e(35, 10); g1 = e(45, 10); b1 = e(55, 10); },
        7 => { r1 |= e(40, 4) << 5; g1 |= e(50, 4) << 5; b1 |= e(60, 4) << 5; },
        11 => { r1 |= e(40, 3) << 5; g1 |= e(50, 3) << 5; b1 |= e(60, 3) << 5; },
        _ => {},
    }

    var r2 = e(65, min(5, dr));
    var g2 = e(41, 4);
    var b2 = e(61, 4);
    match t {
        0 => { g2 |= e(2, 1) << 4; b2 |= e(3, 1) << 4; },
        1 => { r2 |= e(70, 1) << 5; g2 |= e(24, 1) << 4 | e(2, 1) << 5; b2 |= e(14, 1) << 4 | e(22, 1) << 5; },
        6 => { g2 |= e(75, 1) << 4; },
        10 => { b2 |= e(40, 1) << 4; },
        14 => { g2 |= e(24, 1) << 4; b2 |= e(14, 1) << 4; },
        18 => { r2 |= e(70, 1) << 5; g2 |= e(24, 1) << 4; b2 |= e(14, 1) << 4; },
        22 => { g2 |= e(24, 1) << 4 | e(23, 1) << 5; b2 |= e(14, 1) << 4; },
        26 => { g2 |= e(24, 1) << 4; b2 |= e(14, 1) << 4 | e(23, 1) << 5; },
        30 => { r2 = e(65, 6); g2 |= e(24, 1) << 4 | e(21, 1) << 5; b2 |= e(14, 1) << 4 | e(22, 1) << 5; },
        _ => {},
    }

    var r3 = e(71, min(5, dr));
    var g3 = e(51, 4);
    var b3 = 0;
    match t {
        0 => { g3 |= e(40, 1) << 4; b3 = e(50, 1) | e(60, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3 | e(4, 1) << 4; },
        1 => { r3 |= e(76, 1) << 5; g3 |= e(3, 2) << 4; b3 = e(12, 2) | e(23, 1) << 2 | e(32, 1) << 3 | e(34, 1) << 4 | e(33, 1) << 5; },
        2 => { b3 = e(50, 1) | e(60, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3; },
        6 => { g3 |= e(40, 1) << 4; b3 = e(69, 1) | e(60, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3; },
        10 => { b3 = e(50, 1) | e(69, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3 | e(75, 1) << 4; },
        14 => { g3 |= e(40, 1) << 4; b3 = e(50, 1) | e(60, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3 | e(34, 1) << 4; },
        18 => { r3 |= e(76, 1) << 5; g3 |= e(13, 1) << 4; b3 = e(50, 1) | e(60, 1) << 1 | e(23, 1) << 2 | e(33, 1) << 3 | e(34, 1) << 4; },
        22 => { g3 |= e(40, 1) << 4 | e(33, 1) << 5; b3 = e(13, 1) | e(60, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3 | e(34, 1) << 4; },
        26 => { g3 |= e(40, 1) << 4; b3 = e(50, 1) | e(13, 1) << 1 | e(70, 1) << 2 | e(76, 1) << 3 | e(34, 1) << 4 | e(33, 1) << 5; },
        30 => { r3 = e(71, 6); g3 |= e(11, 1) << 4 | e(31, 1) << 5; b3 = e(12, 2) | e(23, 1) << 2 | e(32, 1) << 3 | e(34, 1) << 4 | e(33, 1) << 5; },
        _ => {},
    }
    ep = [r0, g0, b0, r1, g1, b1, r2, g2, b2, r3, g3, b3];
}

// Decodes one BC6H block to 16 rgb float triples.
fn decode_bc6_block(b: const u8[:], signed: bool, px: f32[48]&) {
    let lo = bytes::u64le(b, 0);
    let hi = bytes::u64le(b, 8);
    let t = bc6_type(lo);
    if t < 0 {
        for i in 16 {
            px[i * 3] = 1.0;
            px[i * 3 + 1] = 0.0;
            px[i * 3 + 2] = 1.0;
        }
        return;
    }
    let eb = bc6_endpoint_bits(t);
    let deltas = { let dr, dg, db = bc6_delta_bits(t); [dr, dg, db] };
    let subsets = if bc6_has_subsets(t) { 2 } else { 1 };
    var ep: i64[12] = [0; 12];
    bc6_raw_endpoints(lo, hi, t, ep);

    let mask = ((1 as i64) << eb) - 1;
    for ch in 3 {
        if signed { ep[ch] = sign_extend(ep[ch], eb); }
        for e in 1..subsets * 2 {
            var v = ep[e * 3 + ch];
            if bc6_transformed(t) { v = (sign_extend(v, deltas[ch]) + ep[ch]) & mask; }
            if signed { v = sign_extend(v, eb); }
            ep[e * 3 + ch] = v;
        }
    }
    for k in subsets * 6 { ep[k] = bc6_unquantize(ep[k], eb, signed); }

    let partition = if subsets == 2 { bits128(lo, hi, 77, 5) as i64 } else { 0 };
    let index_bits = if subsets == 2 { 3 } else { 4 };
    var c = BitCursor { lo: lo, hi: hi, pos: if subsets == 2 { 82 } else { 65 } };
    var idx: u8[16] = [0; 16];
    read_indices(c, index_bits, subsets, partition, idx);
    for i in 16 {
        let s = subset_of(i, subsets, partition);
        for ch in 3 {
            let v = bptc_interpolate(ep[s * 6 + ch], ep[s * 6 + 3 + ch], idx[i], index_bits);
            px[i * 3 + ch] = bc6_finish(v, signed);
        }
    }
}

fn decode_block(fmt: TtpfFormat, b: const u8[:], px: u8[64]&) {
    match fmt {
        Bc1 => decode_bc1_block(b, px),
        Bc2 => decode_bc2_block(b, px),
        Bc3 => decode_bc3_block(b, px),
        Bc4 => decode_bc4_block(b, px),
        Bc5 => decode_bc5_block(b, px),
        Bc7 => decode_bc7_block(b, px),
        _ => { px = [0; 64]; },
    }
}

// A w x h image of BC1-5/BC7 blocks (ceil(w / 4) per row, row-major) to
// RGBA8, appended to `out`. `data` must hold every block the image covers.
fn decode_bcn(fmt: TtpfFormat, data: const u8[:], w: i64, h: i64, out: u8[>..]&) {
    let bpe = bytes_per_elem(fmt) as i64;
    let blocks_wide = (w + 3) / 4;
    let base = out.len;
    push_zeros(out, w * h * 4);
    var px: u8[64] = [0; 64];
    for by in (h + 3) / 4 {
        let rows = min(4, h - by * 4);
        for bx in blocks_wide {
            let at = (by * blocks_wide + bx) * bpe;
            decode_block(fmt, data[at..at + bpe], px);
            // The block's rows, clipped to the image.
            let n = min(4, w - bx * 4) * 4;
            for r in rows {
                let o = base + ((by * 4 + r) * w + bx * 4) * 4;
                out[o..o + n].move_from(px[r * 16..r * 16 + n]);
            }
        }
    }
}

// The BC6H counterpart: rgb floats, three per pixel.
fn decode_bc6(data: const u8[:], w: i64, h: i64, signed: bool, out: f32[>..]&) {
    let blocks_wide = (w + 3) / 4;
    let base = out.len;
    push_n(out, 0.0 as f32, w * h * 3);
    var px: f32[48] = [0.0; 48];
    for by in (h + 3) / 4 {
        for bx in blocks_wide {
            let at = (by * blocks_wide + bx) * 16;
            decode_bc6_block(data[at..at + 16], signed, px);
            for i in 16 {
                let x = bx * 4 + i % 4;
                let y = by * 4 + i / 4;
                if x < w && y < h {
                    let o = base + (y * w + x) * 3;
                    out[o..o + 3].copy_from(px[i * 3..i * 3 + 3]);
                }
            }
        }
    }
}
