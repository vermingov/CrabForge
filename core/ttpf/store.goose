// A TTPF texture store: an RDS5 chunk table mapping a virtual address space
// onto compressed file chunks, and an ETPF index of the textures in it.
//
// Chunks are stored raw, zlib-compressed, or BCPack-encoded (the Xbox
// hardware codec, decodable here for BC1 and BC7). The file is read on demand,
// one chunk at a time, so a store far larger than memory can be browsed.

import std;
import os;
import core.bytes;
import core.zlib;
import core.ttpf.format;
import core.ttpf.texture;
import core.ttpf.gfx10_layout;
import core.ttpf.bcpack;
namespace ttpf;

let MAX_TEXTURE_BYTES: u64 = 1 << 30;
let NO_END: u64 = 0xffffffffffffffff;

// A larger BCPack chunk is treated as undecodable rather than allocated:
// its lanes would take 24 bytes per block before the stream is checked.
let MAX_BCPACK_BLOCKS = 1 << 22;

struct Chunk { file_offset: u64, virt_offset: u64, flags: u8, tail_pad: u64 }

root struct TtpfStore {
    path: u8[>..] = [],
    chunks: Chunk[>..] = [],
    textures: TtpfTexture[>..] = [],
    virt_size: u64 = 0,
    file_len: i64 = 0,
}

// Appends exactly n bytes from `offset`, or returns false (a short file).
fn read_exact(path: const u8[:], offset: i64, n: i64, out: u8[>..]&) -> bool {
    let start = out.len;
    let got = read_file(path, offset, n, out);
    if got == n { return true; }
    if got > 0 { out.resize(start); }
    return false;
}

// os has no stat, so the length is found by probing single-byte reads.
fn file_length(path: const u8[:]) -> i64 {
    var probe: u8[>..] = [];
    fn has_byte(at: i64) -> bool {
        probe.clear();
        return read_file(path, at, 1, probe) == 1;
    }
    if !has_byte(0) { return 0; }
    var hi = 1;
    while has_byte(hi) { hi *= 2; }
    var lo = hi / 2;        // lo has a byte, hi does not
    while hi - lo > 1 {
        let mid = lo + (hi - lo) / 2;
        if has_byte(mid) { lo = mid; } else { hi = mid; }
    }
    return lo + 1;
}

// Array.BinarySearch, kept exact so an unsorted chunk table picks the same
// entry the C# did. Returns the index, or a negative number when absent.
fn dotnet_binary_search(chunks: const Chunk[:], v: u64) -> i64 {
    var lo = 0;
    var hi = chunks.len - 1;
    while lo <= hi {
        let i = lo + ((hi - lo) >> 1);
        let c = chunks[i].virt_offset;
        if c == v { return i; }
        if c < v { lo = i + 1; } else { hi = i - 1; }
    }
    return ~lo;
}

// The message of the EndOfStreamException the C#'s ReadExact threw (its default one).
fn end_of_stream() -> u8[>..] { str("Attempted to read past the end of the stream.") }

// One chunk table entry. Its file offset has 26 bits (bcpack-rs, fitted to
// real stores), but bits 24-25 can only be offset bits in a store past
// 4 GiB: in a smaller one they stay flags, so zlib flagged 0x01 still
// reads as before. The codec is bits 26-29 (0x20 zlib, 0x04-0x1c BCPack).
fn chunk_entry(a: u32, b: u32, file_len: i64) -> Chunk {
    let big = file_len > 4294967296;
    let offset_mask: u32 = if big { 0x3ffffff } else { 0xffffff };
    let flag_mask: u32 = if big { 0xfc } else { 0xff };
    return Chunk {
        file_offset: ((a & offset_mask) as u64) << 8,
        virt_offset: 0x1000 + ((b & 0xfffff) as u64) * 0x4000 + ((a >> 30) as u64) * 0x1000,
        flags: ((a >> 24) & flag_mask) as! u8,
        tail_pad: b >> 20,
    };
}

// Opens the store at `path` into `s`. Returns an error message, empty on success.
fn open(path: const u8[:], s: TtpfStore&) -> u8[>..] {
    s.path.clear();
    s.path.append(path);
    s.chunks.clear();
    s.textures.clear();
    if !file_exists(path) { return str("Could not find file '", path, "'."); }
    s.file_len = file_length(path);

    var head: u8[>..] = [];
    if !read_exact(path, 0, 24, head) { return end_of_stream(); }
    if head[0..4] != "RDS5" { return str("Not an RDS5 (TTPF) store."); }
    let n = bytes::u32le(head, 4) as i64;
    s.virt_size = bytes::u32le(head, 8) | ((bytes::u32le(head, 12) & 0xff) as u64) << 32;

    var table: u8[>..] = [];
    if !read_exact(path, 24, 8 * n, table) { return end_of_stream(); }
    for i in n {
        let a = bytes::u32le(table, 8 * i);
        let b = bytes::u32le(table, 8 * i + 4);
        if a == 0 && b == 0 { break; }
        s.chunks.push(chunk_entry(a, b, s.file_len));
    }

    let eoff = (0x10 + 8 * n + 0xff) & ~0xff;
    var etpf: u8[>..] = [];
    if !read_exact(path, eoff, 16, etpf) { return end_of_stream(); }
    if etpf[0..4] != "ETPF" {
        var hex: u8[>..] = [];
        format_int(hex, eoff, 16);
        return str("No ETPF index at 0x", hex, ".");
    }

    let nt = bytes::u32le(etpf, 8) as i64;
    var body: u8[>..] = [];
    if !read_exact(path, eoff + 16, 24 * nt, body) { return end_of_stream(); }
    for i in nt {
        let d0 = bytes::u32le(body, 16 * i);
        let d1 = bytes::u32le(body, 16 * i + 4);
        let loc = bytes::u64le(body, 16 * i + 8);
        s.textures.push(TtpfTexture {
            hash: bytes::u64le(body, 16 * nt + 8 * i),
            width: (d0 & 0x3fff) + 1,
            height: ((d0 >> 14) & 0x3fff) + 1,
            dxgi_format: (d1 >> 3) & 0x7f,
            virt: (loc & 0x1fffff) * 0x1000 + 0x1000,
            d0: d0,
            d1: d1,
            loc: loc,
        });
    }

    // A cube's last mip-chain copy starts where the chunk table says it does.
    for &t in s.textures {
        if is_cube(t) {
            let copies = (tile_mode(t) - 8) as i64;
            let idx = dotnet_binary_search(s.chunks, t.virt);
            if idx >= 0 && idx + copies - 1 < s.chunks.len {
                t.has_cube_base = true;
                t.cube_base = s.chunks[idx + copies - 1].virt_offset - t.virt;
            }
        }
        t.size = layout_total(t);
    }

    var order: i64[>..] = [];
    for i in s.textures.len { order.push(i); }
    stable_sort(order) { x, y => s.textures[x].virt < s.textures[y].virt };
    for k in 0..order.len - 1 {
        let cur .= s.textures[order[k]];
        let next_virt = s.textures[order[k + 1]].virt;
        if next_virt > cur.virt { fit_mips_to(cur, next_virt - cur.virt); }
    }
    return [];
}

fn is_packed(flags: u8) -> bool { (flags & 0x1c) != 0 }

fn codec(flags: u8) -> i64 { flags & 0x3c }

fn undecodable(flags: u8) -> bool { is_packed(flags) && codec(flags) != CODEC_BC1 && codec(flags) != CODEC_BC7 }

// Decodes a BCPack chunk spanning `length` bytes of the virtual space into `raw`.
fn decode_bcpack(flags: u8, comp: const u8[:], length: u64, raw: u8[>..]&) -> bool {
    if codec(flags) == CODEC_BC1 {
        let blocks = (length / 8) as! i64;
        return blocks <= MAX_BCPACK_BLOCKS && decode_bc1(comp, blocks, raw);
    }
    return codec(flags) == CODEC_BC7 && decode_bc7(comp, length as! i64, raw);
}

// Reads `len` bytes of the virtual address space at `virt` into `out`
// (zeros where nothing could be read). Returns the bytes left out because
// they sit in BCPack chunks this decoder cannot handle, and an error
// message (empty on success) for a short file or corrupt zlib chunk.
fn read_virtual(s: const TtpfStore&, virt: u64, len: u64, out: u8[>..]&) -> u64, u8[>..] {
    if len > MAX_TEXTURE_BYTES { return 0, str("read of ", len, " bytes is too large."); }
    let base = out.len;
    push_zeros(out, len as i64);
    var skipped: u64 = 0;
    let end = virt + len;
    let file_len = s.file_len as u64;
    var comp: u8[>..] = [];
    var raw: u8[>..] = [];
    for c, i in s.chunks {
        var fnext = file_len;
        var v1 = if s.virt_size > c.virt_offset { s.virt_size } else { NO_END };
        if i + 1 < s.chunks.len {
            fnext = s.chunks[i + 1].file_offset;
            v1 = s.chunks[i + 1].virt_offset;
        }
        let v0 = c.virt_offset;
        if c.file_offset >= file_len || fnext <= c.file_offset { continue; }
        if v1 <= virt || v0 >= end { continue; }
        let overlap = min(end, v1) - max(virt, v0);
        if undecodable(c.flags) {
            skipped += overlap;
            continue;
        }

        let span = fnext - c.file_offset;
        let size = if span > c.tail_pad { span - c.tail_pad } else { 0 };
        comp.clear();
        if !read_exact(s.path, c.file_offset as i64, size as i64, comp) { return skipped, end_of_stream(); }

        raw.clear();
        if is_packed(c.flags) {
            if v1 == NO_END || !decode_bcpack(c.flags, comp, v1 - v0, raw) {
                skipped += overlap;
                continue;
            }
        } else if (c.flags & 0x3f) == 0 {
            raw.append(comp);
        } else {
            // A cut-short stream keeps what it decoded, as .NET's ZLibStream does.
            let used, status = zlib::inflate(comp, raw);
            if status == zlib::BAD {
                var hex: u8[>..] = [];
                format_uint(hex, c.file_offset, 16);
                return skipped, str("invalid zlib data in the chunk at 0x", hex, ".");
            }
        }

        let st = max(virt, v0);
        let en = min(min(end, v1), v0 + (raw.len as u64));
        if en > st {
            let from = (st - v0) as i64;
            let to = base + (st - virt) as i64;
            let n = (en - st) as i64;
            out[to..to + n].move_from(raw[from..from + n]);
        }
    }
    return skipped, [];
}

// Bytes of [virt, virt + len) that sit in BCPack chunks this decoder cannot handle.
fn bcpack_bytes(s: const TtpfStore&, virt: u64, len: u64) -> u64 {
    let end = virt + len;
    var n: u64 = 0;
    for i in 0..s.chunks.len - 1 {
        let c = s.chunks[i];
        let v1 = s.chunks[i + 1].virt_offset;
        if v1 > virt && c.virt_offset < end && undecodable(c.flags) {
            n += min(end, v1) - max(virt, c.virt_offset);
        }
    }
    return n;
}

// The largest mip clear of undecodable BCPack chunks, or false for none.
fn best_mip(s: const TtpfStore&, t: const TtpfTexture&) -> u32, bool {
    let l, ok = layout(t);
    if !ok { return 0, false; }
    for m in l.mips.len {
        let a, b = mip_span(l, m);
        if bcpack_bytes(s, t.virt + a, b - a) == 0 { return m as u32, true; }
    }
    return 0, false;
}

// 1234567 -> "1,234,567", as C#'s "N0" format writes it.
fn grouped(v: u64) -> u8[>..] {
    var digits: u8[>..] = [];
    format_uint(digits, v);
    var out: u8[>..] = [];
    for ch, i in digits {
        if i > 0 && (digits.len - i) % 3 == 0 { out.push(','); }
        out.push(ch);
    }
    return out;
}

// The texture's first `length` bytes (at most its size) into `out`; see read_virtual.
fn read_texture(s: const TtpfStore&, t: const TtpfTexture&, length: u64, out: u8[>..]&) -> u64, u8[>..] {
    let len = min(length, t.size);
    if len > MAX_TEXTURE_BYTES {
        return 0, str("texture ", hash_hex(t), " claims ", grouped(len), " bytes, more than the ",
                      MAX_TEXTURE_BYTES >> 20, " MB limit.");
    }
    return read_virtual(s, t.virt, len, out);
}
