// Where each element of a tiled RDNA (GFX10) texture sits in memory.
//
// A texture is cut into 4 KB (S4K) or 64 KB (D64K) blocks; inside a block an
// element's address interleaves bits of x and y in an order fixed by the
// swizzle and the element size. Mips small enough to share one block form
// the "mip tail", each at a fixed position inside that block.

import std;
import core.ttpf.format;
namespace ttpf;

enum Swizzle { S4K, D64K }

struct MipPlace { width: u32, height: u32, offset: u64, is_tail: bool, tail_x: u32, tail_y: u32 }

// One bit of an in-block address: the coordinate it comes from and which bit of it.
struct EqBit { is_x: bool, bit: u8 }

struct Gfx10Layout {
    eq: EqBit[..16],
    bpe: u32,
    block_width: u32,
    block_height: u32,
    block_bytes: u64,
    mips: MipPlace[..16],
    slices: u32 = 1,
    slice_major: bool = false,
    slice_bytes: u64,
    base: u64 = 0,
    total: u64,
}

fn x(bit: u8) -> EqBit { EqBit { is_x: true, bit: bit } }
fn y(bit: u8) -> EqBit { EqBit { is_x: false, bit: bit } }

fn equation(sw: Swizzle, bpe: u32, eq: EqBit[..16]&) -> bool {
    match sw {
        S4K => match bpe {
            16 => { eq = [y(0), y(1), x(0), x(1), y(2), x(2), y(3), x(3)]; },
            8 => { eq = [x(0), y(0), y(1), x(1), x(2), y(2), x(3), y(3), x(4)]; },
            4 => { eq = [x(0), x(1), y(0), y(1), y(2), x(2), y(3), x(3), y(4), x(4)]; },
            2 => { eq = [x(0), x(1), x(2), y(0), y(1), y(2), x(3), y(3), x(4), y(4), x(5)]; },
            1 => { eq = [x(0), x(1), x(2), x(3), y(0), y(1), y(2), y(3), y(4), x(4), y(5), x(5)]; },
            _ => { return false; },
        },
        D64K => match bpe {
            16 => { eq = [x(0), y(0), x(1), y(1), y(2), x(2), y(3), x(3), y(4), x(4), y(5), x(5)]; },
            8 => { eq = [x(0), y(0), x(1), x(2), y(1), y(2), x(3), y(3), x(4), y(4), x(5), y(5), x(6)]; },
            4 => { eq = [x(0), x(1), y(0), y(1), x(2), y(2), y(3), x(3), y(4), x(4), y(5), x(5), y(6), x(6)]; },
            2 => { eq = [x(0), x(1), x(2), y(0), y(1), y(2), x(3), y(3), x(4), y(4), x(5), y(5), x(6), y(6), x(7)]; },
            1 => { eq = [y(0), y(1), y(2), x(1), x(0), x(2), y(3), x(3), x(4), y(4), x(5), y(5), x(6), y(6), x(7), y(7)]; },
            _ => { return false; },
        },
    }
    return true;
}

fn div_ceil(a: u32, b: u32) -> u32 { (a + b - 1) / b }

// Bytes a w x h level takes when padded out to whole blocks.
fn padded_bytes(w: u32, h: u32, bw: u32, bh: u32, bpe: u32) -> u64 {
    ((div_ceil(w, bw) * bw) as u64) * (div_ceil(h, bh) * bh) * bpe
}

// w and h count elements (blocks of pixels for compressed formats). More
// than 16 mips cannot come out of a texture header and is refused.
fn create(sw: Swizzle, w: u32, h: u32, mips: u32, bpe: u32) -> Gfx10Layout, bool {
    var l = Gfx10Layout { .. };
    guard equation(sw, bpe, l.eq) else { return l, false; }
    let nm = max(mips, 1);
    guard nm <= 16 else { return l, false; }

    var nx: u32 = 0;
    for e in l.eq { if e.is_x { nx++; } }
    let bw: u32 = 1 << nx;
    let bh: u32 = 1 << (l.eq.len as u32 - nx);
    let bs = (bw as u64) * bh * bpe;
    let log2 = ilog2(bs);
    let max_tail: u32 = if log2 <= 11 { (1 + (1 << (log2 - 9))) as u32 } else { (log2 - 4) as u32 };
    let tw = bw / 2;
    let th = bh;

    for i: u32 in 0..nm {
        l.mips.push(MipPlace { width: max(w >> i, 1), height: max(h >> i, 1), .. });
    }
    var first = nm;
    for i: u32 in 0..nm {
        let p = l.mips[i];
        if p.width <= tw && p.height <= th && nm - i <= max_tail {
            first = i;
            break;
        }
    }

    var off: u64 = if first < nm { bs } else { 0 };
    var i = first as i64 - 1;
    while i >= 0 {
        l.mips[i].offset = off;
        off += padded_bytes(l.mips[i].width, l.mips[i].height, bw, bh, bpe);
        i--;
    }

    let b256x: u32 = match bpe { 16 => 4, 8 => 8, 4 => 8, 2 => 16, _ => 16 };
    let b256y: u32 = match bpe { 16 => 4, 8 => 4, 4 => 8, 2 => 8, _ => 16 };
    for k: u32 in first..nm {
        let m = max_tail - 1 - (k - first);
        let mo: u32 = if m > 6 { 16 << m } else { m << 8 };
        var mx: u32 = 0;
        var my: u32 = 0;
        for b: u32 in 0..6 {
            mx |= ((mo >> (9 + 2 * b)) & 1) << b;
            my |= ((mo >> (8 + 2 * b)) & 1) << b;
        }
        let p .= l.mips[k];
        p.offset = 0;
        p.is_tail = true;
        p.tail_x = mx * b256x;
        p.tail_y = my * b256y;
    }

    l.bpe = bpe;
    l.block_width = bw;
    l.block_height = bh;
    l.block_bytes = bs;
    l.slice_bytes = off;
    l.total = off;
    return l, true;
}

fn with_slices(l: Gfx10Layout&, n: u32) {
    let s = max(n, 1);
    l.total = l.slice_bytes * s;
    l.slices = s;
}

// Cube maps store `copies` whole mip chains one after another, each slice-major;
// only the last one is the texture. `base_override` is the measured start of
// that last copy when the store's chunk table gives it.
fn with_cube_copies(l: Gfx10Layout&, slices: u32, copies: u32, has_base_override: bool, base_override: u64) -> bool {
    var first = l.mips.len;
    for p, i in l.mips {
        if p.is_tail { first = i; break; }
    }
    let tail = first < l.mips.len;
    let tail_units = if tail { 1 } else { 0 };
    let units = first + tail_units;
    let n = copies as i64;
    if n == 0 || n > units { return false; }

    fn chain(j: i64) -> u64 {
        if tail && j == 0 { return l.block_bytes; }
        let m = first - (j + 1 - tail_units);
        return l.mips[m].offset + level_bytes(l, m);
    }
    fn round_up_64k(b: u64) -> u64 {
        let k64: u64 = 64 << 10;
        if b > (128 << 10) { (b + k64 - 1) / k64 * k64 } else { b }
    }

    let s = max(slices, 1) as u64;
    var computed_base: u64 = 0;
    if !has_base_override {
        for c in 0..n - 1 { computed_base += round_up_64k(s * chain(units - n + c)); }
    }
    l.slices = max(slices, 1);
    l.slice_major = true;
    l.base = if has_base_override { base_override } else { computed_base };
    l.total = l.base + s * l.slice_bytes;
    return true;
}

fn level_bytes(l: const Gfx10Layout&, m: i64) -> u64 {
    let p = l.mips[m];
    if p.is_tail { return l.block_bytes; }
    return padded_bytes(p.width, p.height, l.block_width, l.block_height, l.bpe);
}

fn level_start(l: const Gfx10Layout&, m: i64, s: u32) -> u64 {
    let p = l.mips[m];
    if l.slice_major {
        let off = if p.is_tail { 0 } else { p.offset };
        return l.base + s * l.slice_bytes + off;
    }
    let b = if p.is_tail { 0 } else { p.offset * l.slices };
    return b + s * level_bytes(l, m);
}

fn in_block(l: const Gfx10Layout&, px: u32, py: u32) -> u64 {
    var a: u64 = 0;
    for e, k in l.eq {
        let v = if e.is_x { px } else { py };
        a |= (((v >> e.bit) & 1) as u64) << k;
    }
    return a;
}

// The byte range mip m of slice 0 covers: start, end.
fn mip_span(l: const Gfx10Layout&, m: i64) -> u64, u64 {
    let a = level_start(l, m, 0);
    return a, a + level_bytes(l, m);
}

fn addr(l: const Gfx10Layout&, m: i64, s: u32, px: u32, py: u32) -> u64 {
    let p = l.mips[m];
    let base = level_start(l, m, s);
    if p.is_tail { return base + in_block(l, px + p.tail_x, py + p.tail_y) * l.bpe; }
    let pitch = div_ceil(p.width, l.block_width) as u64;
    let blk = (py / l.block_height) * pitch + px / l.block_width;
    return base + blk * l.block_bytes + in_block(l, px % l.block_width, py % l.block_height) * l.bpe;
}

// The in-block address bits each x (or y) within a block contributes: an
// address is the OR of the two, since every bit comes from one of them.
fn axis_bits(l: const Gfx10Layout&, is_x: bool, n: u32, out: u32[>..]&) {
    out.clear();
    for v: u32 in 0..n {
        var a: u32 = 0;
        for e, k in l.eq {
            if e.is_x == is_x { a |= ((v >> e.bit) & 1) << k; }
        }
        out.push(a);
    }
}

// Mip m of one slice in row-major element order. Elements whose address
// falls outside `src` (a short read) stay zero.
fn untile_slice(l: const Gfx10Layout&, src: const u8[:], m: i64, slice: u32, out: u8[>..]&) {
    let p = l.mips[m];
    let b = l.bpe as i64;
    let start = out.len;
    push_zeros(out, (p.width as i64) * p.height * b);
    var xs: u32[>..] = [];
    var ys: u32[>..] = [];
    axis_bits(l, true, l.block_width, xs);
    axis_bits(l, false, l.block_height, ys);
    let base = level_start(l, m, slice) as i64;
    let block_size = l.block_bytes as i64;
    let pitch = div_ceil(p.width, l.block_width) as i64;
    let bw_mask = l.block_width - 1;
    let bw_shift = ilog2(l.block_width) as u32;
    let bh_mask = l.block_height - 1;
    var d = start;
    for py: u32 in 0..p.height {
        // addr(): a tail mip sits at (tail_x, tail_y) of the one block; others tile blocks.
        var row = base;
        var x0 = 0 as u32;
        if p.is_tail {
            row += ys[((py + p.tail_y) & bh_mask) as i64] * b;
            x0 = p.tail_x;
        } else {
            row += (py / l.block_height) * pitch * block_size + ys[(py & bh_mask) as i64] * b;
        }
        for px: u32 in 0..p.width {
            let x = px + x0;
            var s = row + xs[(x & bw_mask) as i64] * b;
            if !p.is_tail { s += (x >> bw_shift) * block_size; }
            if s + b <= src.len { out[d..d + b].move_from(src[s..s + b]); }
            d += b;
        }
    }
}
