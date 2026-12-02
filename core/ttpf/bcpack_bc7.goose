// BCPack BC7 block rebuild. The shared entropy layer (bcpack.goose) decodes
// 16 lanes of two symbols per block; this turns them into 16-byte BC7
// blocks. Each block takes its endpoints and indices from a reference state
// (an earlier block, a dictionary entry or zero) and adds lane residuals,
// then is packed in the mode its control code names.
// Ported from bcpack-rs by Ahmet Dedeler (MIT OR Apache-2.0, see
// THIRD_PARTY_NOTICES.md) by way of the C# edition.
//
// Lanes: 0 and 1 the reference pair, 2-5 / 6-9 endpoint rows 0 / 1, 10, 5
// and 9 row 2 of three-subset modes, 11-14 index set 0, 6-8 and 10 index
// set 1, 15 the control code.

import std;
import core.ttpf.bptc_tables;
import core.ttpf.bcn;
import core.ttpf.bcpack_bc7_tables;
namespace ttpf;

let BC7_ALPHABET_BITS: u8[16] = [3, 3, 7, 7, 7, 7, 7, 6, 6, 4, 5, 7, 7, 7, 7, 4];

// Per BC7 mode: bits per R/G/B/A endpoint channel, and the index bits of
// the two index sets in the order the lanes carry them (mode 4's 3-bit set first).
let BC7_CHANNEL_BITS: u8[32] = [
    4, 4, 4, 0,
    6, 6, 6, 0,
    5, 5, 5, 0,
    7, 7, 7, 0,
    5, 5, 5, 6,
    7, 7, 7, 8,
    7, 7, 7, 7,
    5, 5, 5, 5
];
let BC7_SET_INDEX_BITS: u8[16] = [3, 0, 3, 0, 2, 0, 2, 0, 3, 2, 2, 2, 4, 0, 2, 0];
let BC7_INDEX_LANES: u8[8] = [11, 12, 13, 14, 6, 7, 8, 10];

struct Bc7Control { valid: bool = false, mode: i64 = 0, partition: i64 = 0, rotation: i64 = 0, index_selection: i64 = 0 }

// A block's endpoints (3 subset rows of R0 R1 G0 G1 B0 B1 A0 A1) and its
// two sets of 16 indices, each value kept in the high bits of its byte.
struct Bc7State { subsets: u8 = 0, ep: u8[24] = [0; 24], ix: u8[32] = [0; 32] }

fn build_bc7_controls() -> Bc7Control[512] {
    var controls: Bc7Control[512] = [Bc7Control { .. }; 512];
    for k in BC7_CONTROL_ROWS {
        let row = BC7_CONTROL[k * 6..k * 6 + 6];
        controls[(row[1] as i64) << 5 | row[0]] =
            Bc7Control { valid: true, mode: row[2], partition: row[3], rotation: row[4], index_selection: row[5] };
    }
    return controls;
}

let BC7_CONTROLS: Bc7Control[512] = build_bc7_controls();

fn has_pbits(mode: i64) -> bool { BC7_ENDPOINT_PBITS[mode] || BC7_SHARED_PBITS[mode] }

// Bits per channel: a rotation swaps alpha with the channel it names; with
// p-bits, red carries one more (its lowest bit is the p-bit).
fn precision(c: const Bc7Control&) -> u8[4] {
    var p: u8[4] = [0; 4];
    for ch in 4 { p[ch] = BC7_CHANNEL_BITS[c.mode * 4 + ch]; }
    if c.rotation != 0 {
        let a = p[3];
        p[3] = p[c.rotation - 1];
        p[c.rotation - 1] = a;
    } else if has_pbits(c.mode) {
        p[0] += 1;
    }
    return p;
}

// Bit p set for every pixel whose index is stored one bit short.
fn anchor_mask(c: const Bc7Control&) -> i64 {
    let part = c.partition & 63;
    return match BC7_SUBSETS[c.mode] {
        2 => 1 | 1 << ANCHORS2[part],
        3 => 1 | 1 << ANCHORS3_2[part] | 1 << ANCHORS3_3[part],
        _ => 1,
    };
}

fn channel_order(rotation: i64, channel: i64) -> i64 {
    if rotation == 0 { return channel; }
    if channel == 3 { return rotation - 1; }
    if channel == rotation - 1 { return 3; }
    return channel;
}

// The lane holding an endpoint row's residuals for a channel, or -1 for none.
fn endpoint_lane(subsets: i64, row: i64, channel: i64) -> i64 {
    if channel == 3 && row < 2 && subsets == 3 { return -1; }
    if row == 0 { return 2 + channel; }
    if row == 1 { return 6 + channel; }
    return match channel { 0 => 10, 1 => 5, 2 => 9, _ => -1 };
}

fn signed_residual(value: i64, bits: i64) -> i64 {
    let s = if (value & 1) != 0 { -((value + 1) >> 1) } else { value >> 1 };
    return s & ((1 << bits) - 1);
}

fn interleave(even: i64, odd: i64) -> i64 {
    var result = 0;
    for k in 4 { result |= (even >> k & 1) << (2 * k) | (odd >> k & 1) << (2 * k + 1); }
    return result;
}

fn deinterleave(value: i64) -> i64, i64 {
    var even = 0;
    var odd = 0;
    for k in 4 {
        even |= (value >> (2 * k) & 1) << k;
        odd |= (value >> (2 * k + 1) & 1) << k;
    }
    return even, odd;
}

fn dictionary_state(k: i64) -> Bc7State {
    var s = Bc7State { subsets: BC7_DICTIONARY_SUBSETS[k], .. };
    s.ep[0..24].copy_from(BC7_DICTIONARY_EP[k * 24..k * 24 + 24]);
    s.ix[0..32].copy_from(BC7_DICTIONARY_IX[k * 32..k * 32 + 32]);
    return s;
}

// Reference 0 is the zero state, 1..index an earlier block, past that a dictionary entry.
fn reference_state(index: i64, reference: i64, history: const Bc7State[:]) -> Bc7State {
    if reference == 0 { return Bc7State { .. }; }
    if reference <= index { return history[(index - reference) & 255]; }
    return dictionary_state(reference - index - 1);
}

fn lane_at(lanes: const u16[:], target: i64, lane: i64, k: i64) -> i64 { lanes[lane * target + k] }

fn apply_bc7(c: const Bc7Control&, lanes: const u16[:], target: i64, index: i64,
             ep_ref: const Bc7State&, ix_ref: const Bc7State&) -> Bc7State {
    let subsets = BC7_SUBSETS[c.mode];
    let p = precision(c);
    var st = Bc7State { subsets: subsets as u8, .. };
    for channel in 4 {
        let bits: i64 = p[channel];
        if bits == 0 { continue; }
        let mask = 0xff >> (8 - bits);
        for row in subsets {
            let from = if row < ep_ref.subsets { row } else { 0 };
            let lane = endpoint_lane(subsets, row, channel);
            for e in 2 {
                let column = 2 * channel + e;
                let residual = if lane >= 0 { signed_residual(lane_at(lanes, target, lane, 2 * index + e), bits) } else { 0 };
                let basis = (ep_ref.ep[from * 8 + column] as i64) >> (8 - bits);
                st.ep[row * 8 + column] = (((basis + residual) & mask) << (8 - bits)) as u8;
            }
        }
    }
    apply_index_set(st, 0, BC7_SET_INDEX_BITS[c.mode * 2], lanes, target, index, ix_ref);
    apply_index_set(st, 1, BC7_SET_INDEX_BITS[c.mode * 2 + 1], lanes, target, index, ix_ref);
    return st;
}

fn apply_index_set(st: Bc7State&, set: i64, bits: i64, lanes: const u16[:], target: i64, index: i64, reference: const Bc7State&) {
    if bits == 0 { return; }
    let mask = 0xf >> (4 - bits);
    for row in 4 {
        let lane: i64 = BC7_INDEX_LANES[set * 4 + row];
        for half in 2 {
            let even, odd = deinterleave(lane_at(lanes, target, lane, 2 * index + half) & 0xff);
            for h in 2 {
                // The first three rows store each pair odd pixel first.
                let code = if (h == 0) == (row < 3) { odd } else { even };
                let at = set * 16 + 4 * row + 2 * half + h;
                let basis = (reference.ix[at] as i64) >> (4 - bits);
                st.ix[at] = (((basis + signed_residual(code, bits)) & mask) << (4 - bits)) as u8;
            }
        }
    }
}

// Little-endian bit writer over one 128-bit block; bits past the end are dropped.
struct Bc7Bits { bytes: u8[16] = [0; 16], at: i64 = 0 }

fn put(w: Bc7Bits&, value: i64, bits: i64) {
    for k in bits {
        if w.at < 128 && (value >> k & 1) != 0 { w.bytes[w.at >> 3] |= (1 << (w.at & 7)) as u8; }
        w.at++;
    }
}

fn field(st: const Bc7State&, row: i64, column: i64, bits: i64) -> i64 { (st.ep[row * 8 + column] as i64) >> (8 - bits) }

fn put_indices(w: Bc7Bits&, st: const Bc7State&, set: i64, bits: i64, anchors: i64) {
    if bits == 0 { return; }
    for p in 16 { w.put((st.ix[set * 16 + p] as i64) >> (4 - bits), bits - (anchors >> p & 1)); }
}

fn pack_bc7(c: const Bc7Control&, st: const Bc7State&, out: u8[:]) {
    let mode = c.mode;
    let subsets = BC7_SUBSETS[mode];
    let p = precision(c);
    let pbits = has_pbits(mode);
    var w = Bc7Bits { .. };

    w.put(1 << mode, mode + 1);
    w.put(c.partition, BC7_PARTITION_BITS[mode]);
    if mode == 4 || mode == 5 { w.put(c.rotation, 2); }
    if mode == 4 { w.put(c.index_selection, 1); }

    for channel in 4 {
        let order = channel_order(c.rotation, channel);
        let bits: i64 = p[order];
        if bits == 0 { continue; }
        let drop = if order == 0 && pbits { 1 } else { 0 };
        for e in 2 * subsets { w.put(field(st, e / 2, 2 * order + e % 2, bits) >> drop, bits - drop); }
    }

    // Mode 1 shares one p-bit per subset; the other p-bit modes have one per endpoint.
    if mode == 1 {
        for row in subsets { w.put(field(st, row, 0, p[0]) & 1, 1); }
    } else if pbits {
        for e in 2 * subsets { w.put(field(st, e / 2, e % 2, p[0]) & 1, 1); }
    }

    let anchors = anchor_mask(c);
    let first: i64 = BC7_SET_INDEX_BITS[mode * 2];
    let second: i64 = BC7_SET_INDEX_BITS[mode * 2 + 1];
    if mode == 4 {
        put_indices(w, st, 1, second, anchors);
        put_indices(w, st, 0, first, anchors);
    } else {
        put_indices(w, st, 0, first, anchors);
        if mode == 5 { put_indices(w, st, 1, second, anchors); }
    }
    out.copy_from(w.bytes);
}

// Rebuilds target / 2 blocks from lanes decoded with BC7_ALPHABET_BITS
// (lane i at lanes[i * target ..]), appending 16 bytes per block to `out`.
// A block with an unknown control code stays zero and resets its history slot.
fn assemble_bc7(lanes: const u16[:], target: i64, out: u8[>..]&) {
    let blocks = target / 2;
    let base = out.len;
    push_n(out, 0 as u8, blocks * 16);
    var history: Bc7State[>..] = [];
    push_n(history, Bc7State { .. }, 256);

    for i in blocks {
        let d = interleave(lane_at(lanes, target, 0, 2 * i), lane_at(lanes, target, 0, 2 * i + 1));
        let x = interleave(lane_at(lanes, target, 1, 2 * i), lane_at(lanes, target, 1, 2 * i + 1));
        let delta = if (d & 1) != 0 { -((d + 1) >> 1) } else { d >> 1 };
        let endpoint_ref = (x + delta) & 0xff;
        let code = (lane_at(lanes, target, 15, 2 * i + 1) & 15) << 5 | (lane_at(lanes, target, 15, 2 * i) & 31);
        let c = BC7_CONTROLS[code];
        if !c.valid {
            history[i & 255] = Bc7State { .. };
            continue;
        }
        let ep_state = reference_state(i, endpoint_ref, history);
        let ix_state = reference_state(i, x, history);
        let st = apply_bc7(c, lanes, target, i, ep_state, ix_state);
        pack_bc7(c, st, out[base + i * 16..base + i * 16 + 16]);
        history[i & 255] = st;
    }
}
