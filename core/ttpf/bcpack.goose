// BCPack: the Xbox hardware codec some TTPF chunks are stored in.
//
// A chunk is up to 16 interleaved rANS lanes, each producing one field of
// every block. The lanes share one input byte stream that a hardware
// arbiter hands out at most FEED_PER_CLOCK bytes per clock, so the decode
// has to replay that arbitration clock by clock to know which lane each
// byte belongs to. The BC1 and BC7 codecs are understood; their lanes are
// reassembled into ordinary BC1 and BC7 blocks.

import std;
import binary;
import core.ttpf.bcpack_models;
import core.ttpf.bcpack_bc1_tables;
import core.ttpf.bcpack_bc7;
namespace ttpf;

let CODEC_BC1 = 0x04;
let CODEC_BC7 = 0x1c;

let LOWER: u32 = 1 << 24;
let FEED_PER_CLOCK = 8;
let SEGMENTS = 10;
let MODELS = 16;

let BC1_WIDTHS: u8[12] = [8, 8, 5, 6, 5, 5, 6, 5, 8, 8, 8, 8];

// Lane phases, in the order the clock loop's progress check sums them.
let IDLE: u8 = 0;
let HEADER0: u8 = 1;
let HEADER1: u8 = 2;
let HEADER2: u8 = 3;
let PROCESSING: u8 = 4;
let DRAINING: u8 = 5;

struct Lane {
    alphabet_bits: i64,
    phase: u8 = IDLE,
    input: u8 = 0,
    input_full: bool = false,
    symbol: u16 = 0,
    symbol_full: bool = false,
    input_left: u32 = 0,
    output_left: u32 = 0,
    state_p0: u32 = 0,
    state_p1: u32 = 0,
    three_byte_header: bool = false,
    flush: bool = false,
    model: i64 = 0,
    bits: i64 = 0,
    done: bool = false,
    started: bool = false,
    stalled: bool = false,
    produced: i64 = 0,
    final_state: u32 = 0,
    inverse: i64 = 0,       // where its inverse table starts in inverse_cache
}

// Inverse tables (65536 entries each) for every (bits, model) used so far.
var inverse_cache: u16[>..];
var inverse_at: i64[144] = [-1; 144];

fn model_index(bits: i64, model: i64, seg: i64) -> i64 { (bits * MODELS + model) * SEGMENTS + seg }

fn bit_length(v: u16) -> i64 { 64 - clz(v) }

fn forward(bits: i64, model: i64, symbol: u16) -> u32, u32 {
    let seg = bit_length(symbol);
    let start: u32 = if seg == 0 { 0 } else { 1 << (seg - 1) };
    let k = model_index(bits, model, seg);
    let fa = MODEL_FREQ[k] as u32;
    let cfa = (MODEL_BASE[k] + fa * ((symbol - start) & 0x1ff)) & 0xffff;
    if cfa == 0 { return (fa - 1) & 0xffff, 1; }
    return fa, cfa;
}

fn advance(bits: i64, model: i64, x: u32, symbol: u16) -> u32 {
    let f, cf = forward(bits, model, symbol);
    return f * (x >> 16) + (x & 0xffff) - cf;
}

fn inverse_exact(bits: i64, model: i64, cf: u32) -> u16 {
    var seg = 0;
    var k = bits + 1;
    while k >= 1 {
        if cf >= MODEL_BASE[model_index(bits, model, k)] { seg = k; break; }
        k--;
    }
    let i = model_index(bits, model, seg);
    let base_x: u32 = if seg == 0 { 0 } else { 1 << (seg - 1) };
    let dist = (cf - MODEL_BASE[i] + MODEL_OFFSET[i]) & 0xffff;
    let steps = ((dist * MODEL_RECIPROCAL[i]) >> 15 >> MODEL_SHIFT[i]) & 0x1ff;
    return ((base_x + steps) & 0x1ff) as u16;
}

fn inverse_table(bits: i64, model: i64) -> i64 {
    let key = bits * MODELS + model;
    if inverse_at[key] >= 0 { return inverse_at[key]; }
    let at = inverse_cache.len;
    for cf: u32 in 0..65536 { inverse_cache.push(inverse_exact(bits, model, cf)); }
    inverse_at[key] = at;
    return at;
}

// Decodes `alphabet_bits.len` lanes of `target` symbols each into `out`,
// lane i at out[i * target ..]. False when the stream does not decode
// cleanly to exactly that shape; `out` may then hold partial output.
fn decode_lanes(data: const u8[:], alphabet_bits: const u8[:], target: i64, out: u16[>..]&) -> bool {
    let n = alphabet_bits.len;
    if n == 0 || n > 16 || target <= 0 || data.len == 0 { return false; }
    let base = out.len;
    push_n(out, 0 as u16, n * target);
    var lanes: Lane[16] = [Lane { alphabet_bits: 0 }; 16];
    let start_table = inverse_table(0, 0);
    for i in n { lanes[i] = Lane { alphabet_bits: alphabet_bits[i], inverse: start_table }; }

    var slots: u32 = 0;
    var pos = 0;
    let max_clocks = 64 * (n * target + data.len) + 1000;
    var last_pos = -1;
    var last_symbols = -1;
    var last_state_sum = -1;
    var last_change = 0;
    var symbols = 0;

    for clock in max_clocks {
        var served = 0;
        for i in n {
            let ln .= lanes[i];
            let bit: u32 = 1 << i;
            let blocked = ln.symbol_full && (slots & bit) != 0;
            let in_header = ln.phase == HEADER0 || ln.phase == HEADER1 || ln.phase == HEADER2;
            let need = !ln.input_full && (in_header || ln.phase == PROCESSING && ln.input_left > 0);
            let grant = need && !blocked && served < FEED_PER_CLOCK && pos < data.len;
            ln.stalled = need && !grant || blocked;
            if ln.stalled { continue; }
            if ln.phase == PROCESSING || ln.phase == DRAINING {
                ln.state_p0 = if ln.symbol_full { advance(ln.bits, ln.model, ln.state_p1, ln.symbol) } else { ln.state_p1 };
            }
            if grant {
                ln.input = data[pos];
                pos++;
                ln.input_full = true;
                served++;
            }
            if ln.symbol_full {
                slots |= bit;
                out[base + i * target + ln.produced] = ln.symbol;
                ln.produced++;
                symbols++;
                ln.symbol_full = false;
            }
        }

        var active: u32 = 0;
        var finished = true;
        var state_sum = 0;
        for i in n {
            let ln .= lanes[i];
            if !ln.stalled && !step(ln, target) { return false; }
            let bit: u32 = 1 << i;
            if !(ln.done && !ln.symbol_full && (slots & bit) == 0) { active |= bit; }
            finished = finished && ln.done && !ln.symbol_full;
            state_sum += ln.phase;
        }
        if slots != 0 && (slots & active) == active { slots = 0; }

        if finished {
            for i in n {
                let f = lanes[i].final_state;
                if f != LOWER && f != LOWER >> 8 && f != LOWER >> 16 { return false; }
            }
            for k in pos..data.len { if data[k] != 0 { return false; } }
            return true;
        }
        if pos != last_pos || symbols != last_symbols || state_sum != last_state_sum {
            last_pos = pos;
            last_symbols = symbols;
            last_state_sum = state_sum;
            last_change = clock;
        } else if clock - last_change > 64 {
            return false;
        }
    }
    return false;
}

fn step(ln: Lane&, target: i64) -> bool {
    if ln.phase == IDLE {
        if !ln.started {
            ln.started = true;
            ln.phase = HEADER0;
            ln.output_left = target as u32;
            ln.state_p0 = 0;
            ln.state_p1 = 0;
        }
        return true;
    }
    if ln.phase == HEADER0 {
        if !ln.input_full { return true; }
        ln.input_full = false;
        ln.input_left = 0;
        ln.model = ln.input & 15;
        ln.three_byte_header = (ln.input & 0x20) != 0;
        ln.flush = (ln.input & 0x10) != 0;
        let bits = (ln.alphabet_bits - (ln.input >> 6)) & 15;
        ln.bits = if bits < 10 { bits } else { 9 };
        ln.phase = HEADER1;
        return ln.bits <= 8;
    }
    if ln.phase == HEADER1 {
        if !ln.input_full { return true; }
        ln.input_full = false;
        ln.inverse = inverse_table(ln.bits, ln.model);
        if ln.three_byte_header {
            ln.input_left = ln.input;
            ln.phase = HEADER2;
        } else {
            ln.input_left = ln.input as u32 + 1;
            ln.phase = PROCESSING;
        }
        return true;
    }
    if ln.phase == HEADER2 {
        if !ln.input_full { return true; }
        ln.input_full = false;
        ln.input_left = ((ln.input as u32) << 8 | (ln.input_left & 0xff)) + 257;
        ln.phase = PROCESSING;
        return true;
    }

    let processing = ln.phase == PROCESSING;
    let feed = processing && ln.state_p0 < LOWER && ln.input_left > 0 && ln.input_full;
    let x = if feed { (ln.state_p0 & 0xffffff) << 8 | ln.input } else { ln.state_p0 };
    let emit = x > LOWER && ln.output_left > 0;
    if emit {
        ln.output_left--;
        ln.symbol = inverse_cache[ln.inverse + (x & 0xffff)];
    }
    ln.state_p1 = x;
    ln.symbol_full = emit;
    if processing {
        if feed {
            ln.input_left--;
            ln.input_full = false;
        }
        if ln.input_left != 0 { return true; }
        if ln.output_left > 0 {
            if x == LOWER {
                ln.phase = HEADER0;
                if ln.flush { ln.state_p1 = 0; }
            } else {
                ln.phase = DRAINING;
            }
        } else {
            finish(ln, x, emit);
        }
        return true;
    }
    if x > LOWER { return true; }
    if ln.output_left > 0 {
        ln.phase = HEADER0;
        if ln.flush {
            ln.state_p0 = 0;
            ln.state_p1 = 0;
        }
    } else {
        finish(ln, x, emit);
    }
    return true;
}

fn finish(ln: Lane&, x: u32, emitted: bool) {
    ln.done = true;
    ln.phase = IDLE;
    ln.final_state = if emitted { advance(ln.bits, ln.model, x, ln.symbol) } else { x };
}

// The 2-bit codes of a 2x2 quadrant placed into a BC1 index word.
fn quadrant_mask(quadrant: i64, codes: const u8[:]) -> u32 {
    let ox = (quadrant & 1) * 2;
    let oy = (quadrant >> 1) * 2;
    var word: u32 = 0;
    for k in 4 {
        let px = ox + (k & 1);
        let py = oy + (k >> 1);
        word |= ((codes[k] & 3) as u32) << (2 * (4 * py + px));
    }
    return word;
}

fn build_quadrant_bits() -> u32[1024] {
    var bits: u32[1024] = [0; 1024];
    for q in 4 {
        for s in 256 {
            let p = BC1_PATTERNS[s];
            var codes: u8[4] = [0; 4];
            for k in 4 { codes[k] = (p >> (2 * k)) & 3; }
            bits[q * 256 + s] = quadrant_mask(q, codes);
        }
    }
    return bits;
}

let QUADRANT_BITS: u32[1024] = build_quadrant_bits();

// Decodes a BCPack BC1 chunk of `blocks` blocks, appending 8 bytes per block to `out`.
fn decode_bc1(data: const u8[:], blocks: i64, out: u8[>..]&) -> bool {
    if blocks <= 0 { return false; }
    var lanes: u16[>..] = [];
    if !decode_bc1_lanes(data, blocks, lanes) { return false; }
    assemble_bc1(lanes, blocks, BC1_WINDOW, QUADRANT_BITS, out);
    return true;
}

// Decodes a BCPack BC7 chunk covering `virtual_length` bytes, appending
// 16 bytes per block to `out`.
fn decode_bc7(data: const u8[:], virtual_length: i64, out: u8[>..]&) -> bool {
    if virtual_length < 16 { return false; }
    let blocks = virtual_length / 16;
    if blocks > 1 << 20 { return false; }
    var lanes: u16[>..] = [];
    if !decode_lanes(data, BC7_ALPHABET_BITS, blocks * 2, lanes) { return false; }
    assemble_bc7(lanes, blocks * 2, out);
    return true;
}

fn decode_bc1_lanes(data: const u8[:], blocks: i64, out: u16[>..]&) -> bool {
    var bits: u8[12] = [0; 12];
    for w, i in BC1_WIDTHS { bits[i] = w - 1; }
    return decode_lanes(data, bits, blocks, out);
}

fn back_distance(v: u16) -> i64 {
    let b = (v & 0xff) as i64;
    if (b & 1) == 0 { b >> 1 } else { 255 - (b >> 1) }
}

fn signed(v: u16) -> i64 {
    let w: i64 = v;
    if (w & 1) != 0 { -((w + 1) >> 1) } else { w >> 1 }
}

// Lanes: 0 back distance, 2-7 endpoint field deltas, 8-11 quadrant patterns.
fn assemble_bc1(lanes: const u16[:], n: i64, window: const u8[:], quadrant_bits: const u32[:], out: u8[>..]&) {
    var fields: u8[>..] = [];
    push_n(fields, 0 as u8, n * 6);
    var e: u8[6] = [0; 6];
    for i in n {
        let d = back_distance(lanes[i]);
        for k in 6 {
            let pred: i64 = if d == 0 { 0 } else if d <= i { fields[(i - d) * 6 + k] } else { window[((i - d) & 0xff) * 6 + k] };
            let mask = (1 << BC1_WIDTHS[2 + k]) - 1;
            e[k] = ((pred + signed(lanes[(2 + k) * n + i])) & mask) as u8;
            fields[i * 6 + k] = e[k];
        }
        let c0 = (e[0] as u16) << 11 | (e[1] as u16) << 5 | e[2];
        let c1 = (e[3] as u16) << 11 | (e[4] as u16) << 5 | e[5];
        var word: u32 = 0;
        for q in 4 { word |= quadrant_bits[q * 256 + (lanes[(8 + q) * n + i] & 0xff)]; }
        binary::write_u16le(out, c0);
        binary::write_u16le(out, c1);
        binary::write_u32le(out, word);
    }
}
