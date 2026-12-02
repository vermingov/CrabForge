import std;
import os;
import core.zlib;
import core.deflate;
import core.ttpf.format;
import core.ttpf.gfx10_layout;
import core.ttpf.texture;
import core.ttpf.bcpack;
import core.ttpf.bcpack_bc7;
import core.ttpf.bcpack_bc7_tables;
import core.ttpf.bcn;
import core.ttpf.store;
import core.ttpf.decoder;
import core.imaging.png;
import core.imaging.alpha_analysis;
import tests.check;
namespace ttpf_test;

fn layout_of(sw: ttpf::Swizzle, w: u32, h: u32, mips: u32, bpe: u32) -> ttpf::Gfx10Layout {
    let l, ok = ttpf::create(sw, w, h, mips, bpe);
    check::that(ok, str("layout ", w, "x", h, " mips ", mips, " bpe ", bpe, " created"));
    return l;
}

// Gfx10LayoutTests.cs
fn test_layout_sizes() {
    check::eq(layout_of(ttpf::Swizzle.S4K, 16, 16, 6, 8).total, 4096, "S4K 16x16x6 bpe8 total");

    let l = layout_of(ttpf::Swizzle.S4K, 32, 32, 7, 8);
    check::eq(l.total, 12288, "S4K 32x32x7 total");
    check::eq(l.mips[0].offset, 4096, "S4K 32x32x7 mip0 offset");
    check::that(l.mips[1].is_tail, "S4K 32x32x7 mip1 in tail");
    check::eq(l.mips[1].tail_x, 16, "S4K 32x32x7 mip1 tail x");
    check::eq(l.mips[1].tail_y, 0, "S4K 32x32x7 mip1 tail y");

    check::eq(layout_of(ttpf::Swizzle.S4K, 32, 16, 6, 16).total, 16384, "S4K 32x16x6 bpe16 total");
}

fn test_layout_arrays_and_cubes() {
    var l = layout_of(ttpf::Swizzle.D64K, 64, 64, 9, 16);
    ttpf::with_slices(l, 8);
    check::eq(l.total, 1 << 20, "D64K array total");
    let a, b = ttpf::mip_span(l, 0);
    check::eq(a, 8 * 65536, "D64K array mip0 start");
    check::eq(b, 9 * 65536, "D64K array mip0 end");
    check::eq(ttpf::addr(l, 0, 3, 0, 0), 11 * 65536, "D64K array slice 3 origin");

    var c = layout_of(ttpf::Swizzle.S4K, 32, 32, 6, 16);
    check::that(ttpf::with_cube_copies(c, 6, 3, false, 0), "cube 3 copies accepted");
    check::eq(c.base, 18 * 4096, "cube 3 copies base");
    check::eq(c.total, (18 + 36) * 4096, "cube 3 copies total");

    var c2 = layout_of(ttpf::Swizzle.S4K, 128, 128, 7, 8);
    check::that(ttpf::with_cube_copies(c2, 6, 4, false, 0), "cube 4 copies accepted");
    check::eq(c2.base, 104 * 4096, "cube 4 copies base");
    check::eq(c2.total, (104 + 258) * 4096, "cube 4 copies total");

    var c3 = layout_of(ttpf::Swizzle.S4K, 32, 32, 6, 16);
    check::that(ttpf::with_cube_copies(c3, 6, 3, true, 12345), "cube with measured base");
    check::eq(c3.base, 12345, "cube measured base kept");
    var c4 = layout_of(ttpf::Swizzle.S4K, 32, 32, 6, 16);
    check::that(!ttpf::with_cube_copies(c4, 6, 0, false, 0), "cube with no copies refused");
}

fn test_layout_s4k_swizzle() {
    let r32 = layout_of(ttpf::Swizzle.S4K, 64, 64, 1, 4);
    check::eq(r32.block_width, 32, "r32 block width");
    check::eq(r32.block_height, 32, "r32 block height");
    check::eq(ttpf::addr(r32, 0, 0, 0, 1), 16, "r32 (0,1)");
    check::eq(ttpf::addr(r32, 0, 0, 4, 0), 128, "r32 (4,0)");
    check::eq(ttpf::addr(r32, 0, 0, 0, 8), 256, "r32 (0,8)");
    check::eq(ttpf::addr(r32, 0, 0, 32, 0), 4096, "r32 (32,0)");
    check::eq(ttpf::addr(r32, 0, 0, 0, 32), 8192, "r32 (0,32)");

    let r16 = layout_of(ttpf::Swizzle.S4K, 64, 32, 1, 2);
    check::eq(r16.block_width, 64, "r16 block width");
    check::eq(r16.block_height, 32, "r16 block height");
    check::eq(ttpf::addr(r16, 0, 0, 0, 1), 16, "r16 (0,1)");
    check::eq(ttpf::addr(r16, 0, 0, 8, 0), 128, "r16 (8,0)");
    check::eq(ttpf::addr(r16, 0, 0, 0, 8), 256, "r16 (0,8)");
    check::eq(ttpf::addr(r16, 0, 0, 32, 0), 2048, "r16 (32,0)");

    let r8 = layout_of(ttpf::Swizzle.S4K, 64, 64, 1, 1);
    check::eq(r8.block_width, 64, "r8 block width");
    check::eq(r8.block_height, 64, "r8 block height");
    check::eq(ttpf::addr(r8, 0, 0, 0, 1), 16, "r8 (0,1)");
    check::eq(ttpf::addr(r8, 0, 0, 15, 15), 255, "r8 (15,15)");
    check::eq(ttpf::addr(r8, 0, 0, 0, 16), 256, "r8 (0,16)");
    check::eq(ttpf::addr(r8, 0, 0, 16, 0), 512, "r8 (16,0)");

    let mips = layout_of(ttpf::Swizzle.S4K, 32, 32, 2, 4);
    check::eq(mips.total, 8192, "S4K 32x32x2 total");
    check::that(mips.mips[1].is_tail, "S4K 32x32x2 mip1 in tail");

    let none, ok = ttpf::create(ttpf::Swizzle.S4K, 4, 4, 1, 3);
    check::that(!ok, "no swizzle equation for 3-byte elements");
}

// untile_slice against addr(), element by element, on every mip (tails
// included), a slice past the first, both swizzles and every element size.
fn test_untile_matches_addr() {
    let sizes: u32[5] = [1, 2, 4, 8, 16];
    for sw in [ttpf::Swizzle.S4K, ttpf::Swizzle.D64K] {
        for bpe in sizes {
            var l = layout_of(sw, 200, 72, 8, bpe);
            ttpf::with_slices(l, 2);
            var src: u8[>..] = [];
            for i in l.total as i64 - 7 { src.push((i * 131 + (i >> 9)) as! u8); }
            var ok = true;
            for m in l.mips.len {
                for slice: u32 in 0..2 {
                    var got: u8[>..] = [];
                    ttpf::untile_slice(l, src, m, slice, got);
                    let p = l.mips[m];
                    for py: u32 in 0..p.height {
                        for px: u32 in 0..p.width {
                            let a = ttpf::addr(l, m, slice, px, py) as i64;
                            let d = ((py as i64) * p.width + px) * bpe;
                            for k in bpe as i64 {
                                let want: u8 = if a + bpe <= src.len { src[a + k] } else { 0 };
                                if got[d + k] != want { ok = false; }
                            }
                        }
                    }
                }
            }
            check::that(ok, str("untile matches addr, swizzle ", if sw == ttpf::Swizzle.S4K { "S4K" } else { "D64K" }, " bpe ", bpe));
        }
    }
}

// TextureFormatTests.cs
fn test_formats() {
    fn maps(dxgi: u32, want: ttpf::TtpfFormat, bpe: u32) {
        let f = ttpf::from_dxgi(dxgi);
        check::that(f == want, str("dxgi ", dxgi, " format"));
        check::eq(ttpf::bytes_per_elem(want), bpe, str("dxgi ", dxgi, " bytes per element"));
    }
    maps(54, ttpf::TtpfFormat.R16F, 2);
    maps(10, ttpf::TtpfFormat.Rgba16F, 8);
    maps(11, ttpf::TtpfFormat.Rgba16, 8);
    maps(65, ttpf::TtpfFormat.R8, 1);
    maps(95, ttpf::TtpfFormat.Bc6U, 16);
    maps(96, ttpf::TtpfFormat.Bc6S, 16);
    maps(72, ttpf::TtpfFormat.Bc1, 8);
    maps(99, ttpf::TtpfFormat.Bc7, 16);
    maps(91, ttpf::TtpfFormat.Bgra8, 4);
    maps(1, ttpf::TtpfFormat.Unknown, 0);
    check::eq(ttpf::block_dim(ttpf::TtpfFormat.Bc5), 4, "BC5 block dim");
    check::eq(ttpf::block_dim(ttpf::TtpfFormat.Rg8), 1, "RG8 block dim");
    check::that(ttpf::dxgi_name(98) == "BC7_UNORM", "dxgi name 98");
    check::that(ttpf::dxgi_name(3) == "DXGI_3", "dxgi name for an unnamed format");

    fn block_of(sw: ttpf::Swizzle, bpe: u32, bw: u32, bh: u32, bytes: u64) {
        let l = layout_of(sw, bw, bh, 1, bpe);
        check::eq(l.block_bytes, bytes, str("bpe ", bpe, " block bytes"));
        check::eq(l.block_width, bw, str("bpe ", bpe, " block width"));
        check::eq(l.block_height, bh, str("bpe ", bpe, " block height"));
    }
    block_of(ttpf::Swizzle.D64K, 4, 128, 128, 65536);
    block_of(ttpf::Swizzle.D64K, 2, 256, 128, 65536);
    block_of(ttpf::Swizzle.D64K, 1, 256, 256, 65536);
    block_of(ttpf::Swizzle.S4K, 4, 32, 32, 4096);
    block_of(ttpf::Swizzle.S4K, 2, 64, 32, 4096);
    block_of(ttpf::Swizzle.S4K, 1, 64, 64, 4096);
}

fn test_half_and_linear() {
    var rgba: u8[>..] = [];
    let half: u8[8] = [0x00, 0x00, 0x00, 0x3c, 0x00, 0x38, 0x00, 0x00];
    ttpf::to_rgba(ttpf::TtpfFormat.R16F, half, 4, 1, rgba);
    check::eq(rgba[0], 0, "R16F 0.0");
    check::eq(rgba[4], 255, "R16F 1.0");
    check::eq(rgba[8], 188, "R16F 0.5 in sRGB");
    check::eq(rgba[11], 255, "R16F alpha");

    rgba.clear();
    let wide: u8[8] = [0x11, 0xaa, 0x22, 0xbb, 0x33, 0xcc, 0x44, 0xdd];
    ttpf::to_rgba(ttpf::TtpfFormat.Rgba16, wide, 1, 1, rgba);
    check::that(bytes_eq(rgba, [0xaa, 0xbb, 0xcc, 0xdd]), "RGBA16 keeps high bytes");

    // Peak 2.0 is over 1, so everything is scaled by 1/2.
    rgba.clear();
    let hdr: u8[8] = [0x00, 0x40, 0x00, 0x3c, 0x00, 0x38, 0x00, 0x3c];
    ttpf::to_rgba(ttpf::TtpfFormat.Rgba16F, hdr, 1, 1, rgba);
    check::that(bytes_eq(rgba, [255, 188, 137, 255]), "RGBA16F exposure");

    rgba.clear();
    let bgra: u8[8] = [1, 2, 3, 4, 5, 6, 7, 8];
    ttpf::to_rgba(ttpf::TtpfFormat.Bgra8, bgra, 2, 1, rgba);
    check::that(bytes_eq(rgba, [3, 2, 1, 4, 7, 6, 5, 8]), "BGRA8 swizzled");

    rgba.clear();
    ttpf::to_rgba(ttpf::TtpfFormat.R8, bgra[0..1], 2, 1, rgba);
    check::that(bytes_eq(rgba, [1, 1, 1, 255, 255, 255, 255, 255]), "R8 grey, short data left white");

    rgba.clear();
    ttpf::to_rgba(ttpf::TtpfFormat.Rg8, bgra[0..2], 1, 1, rgba);
    check::that(bytes_eq(rgba, [1, 2, 0, 255]), "RG8");
}

fn bytes_eq(got: const u8[:], want: const u8[:]) -> bool { got == want }

fn block_pixel(px: u8[64], i: i64) -> u8[4] { [px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3]] }

fn test_bc1_to_bc5() {
    var px: u8[64] = [0; 64];
    // c0 red > c1 blue: four colours; pixels 0-3 take indices 0, 1, 2, 3.
    let four: u8[8] = [0x00, 0xf8, 0x1f, 0x00, 0xe4, 0xe4, 0xe4, 0xe4];
    ttpf::decode_bc1_block(four, px);
    check::that(bytes_eq(block_pixel(px, 0), [255, 0, 0, 255]), "BC1 index 0");
    check::that(bytes_eq(block_pixel(px, 1), [0, 0, 255, 255]), "BC1 index 1");
    check::that(bytes_eq(block_pixel(px, 2), [170, 0, 85, 255]), "BC1 index 2 is 2/3 c0");
    check::that(bytes_eq(block_pixel(px, 3), [85, 0, 170, 255]), "BC1 index 3 is 1/3 c0");

    // c0 <= c1: three colours and punch-through black.
    let three: u8[8] = [0x1f, 0x00, 0x00, 0xf8, 0xe4, 0xe4, 0xe4, 0xe4];
    ttpf::decode_bc1_block(three, px);
    check::that(bytes_eq(block_pixel(px, 2), [127, 0, 127, 255]), "BC1 three-colour midpoint");
    check::that(bytes_eq(block_pixel(px, 3), [0, 0, 0, 0]), "BC1 punch-through");

    // BC2: explicit 4-bit alpha, and its colours never punch through.
    let bc2: u8[16] = [0x10, 0x32, 0x54, 0x76, 0x98, 0xba, 0xdc, 0xfe,
                       0x1f, 0x00, 0x00, 0xf8, 0xe4, 0xe4, 0xe4, 0xe4];
    ttpf::decode_bc2_block(bc2, px);
    check::that(bytes_eq(block_pixel(px, 3), [170, 0, 85, 51]), "BC2 four colours and alpha 3 * 17");
    check::eq(px[15 * 4 + 3], 255, "BC2 alpha 15 * 17");

    // Alpha / component blocks: pixel i takes index i % 8.
    var idx: u64 = 0;
    for i in 16 { idx |= ((i % 8) as u64) << (3 * i); }
    var eight: u8[8] = [255, 0, 0, 0, 0, 0, 0, 0];
    var six: u8[8] = [0, 255, 0, 0, 0, 0, 0, 0];
    for k in 6 {
        eight[2 + k] = (idx >> (8 * k)) as! u8;
        six[2 + k] = (idx >> (8 * k)) as! u8;
    }
    var bc3: u8[16] = [0; 16];
    bc3[0..8].copy_from(eight);
    bc3[8..16].copy_from(four);
    ttpf::decode_bc3_block(bc3, px);
    check::eq(px[2 * 4 + 3], 219, "BC3 alpha 6/7 rounds up");
    check::eq(px[3 * 4 + 3], 182, "BC3 alpha 5/7");
    check::that(bytes_eq(block_pixel(px, 3), [85, 0, 170, 182]), "BC3 colour beside alpha");

    ttpf::decode_bc4_block(six, px);
    check::that(bytes_eq(block_pixel(px, 2), [51, 0, 0, 255]), "BC4 six-value 1/5");
    check::that(bytes_eq(block_pixel(px, 3), [102, 0, 0, 255]), "BC4 six-value 2/5");
    check::that(bytes_eq(block_pixel(px, 6), [0, 0, 0, 255]), "BC4 six-value zero");
    check::that(bytes_eq(block_pixel(px, 7), [255, 0, 0, 255]), "BC4 six-value full");

    var bc5: u8[16] = [0; 16];
    bc5[0..8].copy_from(six);
    bc5[8..16].copy_from(eight);
    ttpf::decode_bc5_block(bc5, px);
    check::that(bytes_eq(block_pixel(px, 2), [51, 219, 0, 255]), "BC5 red and green");

    // A 3x3 image takes the top-left of its one block; missing data is a zero block.
    var rgba: u8[>..] = [];
    ttpf::to_rgba(ttpf::TtpfFormat.Bc1, four, 3, 3, rgba);
    check::eq(rgba.len, 36, "BC1 3x3 size");
    check::that(bytes_eq(rgba[8..12], [170, 0, 85, 255]), "BC1 3x3 pixel (2,0)");
    rgba.clear();
    ttpf::to_rgba(ttpf::TtpfFormat.Bc1, four[0..0], 4, 4, rgba);
    check::that(bytes_eq(rgba[0..4], [0, 0, 0, 255]), "BC1 padded with a zero block");
}

// Writes n bits of v at *pos into a 128-bit little-endian block.
fn put_bits(b: u8[16]&, pos: i64&, v: u64, n: i64) {
    for k in n {
        let at = pos + k;
        b[at / 8] |= (((v >> k) & 1) << (at % 8)) as u8;
    }
    pos += n;
}

fn test_bc7() {
    var px: u8[64] = [0; 64];
    // Mode 6: endpoint 0 all 0 (p-bit 0), endpoint 1 all 0x7f (p-bit 1 -> 255);
    // pixel i has index i (pixel 0 is the anchor, 3 bits).
    var b: u8[16] = [0; 16];
    var pos = 0;
    put_bits(b, pos, 1 << 6, 7);
    for ch in 4 { put_bits(b, pos, 0, 7); put_bits(b, pos, 0x7f, 7); }
    put_bits(b, pos, 0, 1);
    put_bits(b, pos, 1, 1);
    put_bits(b, pos, 0, 3);
    for i in 1..16 { put_bits(b, pos, i as u64, 4); }
    check::eq(pos, 128, "BC7 mode 6 block fills 128 bits");
    ttpf::decode_bc7_block(b, px);
    check::that(bytes_eq(block_pixel(px, 0), [0, 0, 0, 0]), "BC7 mode 6 index 0");
    check::that(bytes_eq(block_pixel(px, 1), [16, 16, 16, 16]), "BC7 mode 6 index 1 (weight 4)");
    check::that(bytes_eq(block_pixel(px, 8), [135, 135, 135, 135]), "BC7 mode 6 index 8 (weight 34)");
    check::that(bytes_eq(block_pixel(px, 15), [255, 255, 255, 255]), "BC7 mode 6 index 15");

    // Mode 5 with rotation 1: alpha and red trade places.
    var r: u8[16] = [0; 16];
    pos = 0;
    put_bits(r, pos, 1 << 5, 6);
    put_bits(r, pos, 1, 2);
    put_bits(r, pos, 0x7f, 7);
    put_bits(r, pos, 0x7f, 7);
    pos += 28;
    put_bits(r, pos, 0x10, 8);
    put_bits(r, pos, 0x10, 8);
    ttpf::decode_bc7_block(r, px);
    check::that(bytes_eq(block_pixel(px, 5), [0x10, 0, 0, 255]), "BC7 mode 5 rotation swaps red and alpha");

    let reserved: u8[16] = [0; 16];
    ttpf::decode_bc7_block(reserved, px);
    check::that(bytes_eq(block_pixel(px, 9), [255, 0, 255, 255]), "BC7 reserved mode is magenta");
}

fn test_bc6h() {
    var px: f32[48] = [0.0; 48];
    // Mode 11 (5-bit mode 3): one subset, 10-bit endpoints, indices all 0.
    var b: u8[16] = [0; 16];
    var pos = 0;
    put_bits(b, pos, 3, 5);
    put_bits(b, pos, 0x3ff, 10);     // r0: the top code unquantizes to 0xffff
    put_bits(b, pos, 0, 10);         // g0
    put_bits(b, pos, 512, 10);       // b0
    ttpf::decode_bc6_block(b, false, px);
    check::eq(px[0], 65504.0, "BC6H unsigned max red");
    check::eq(px[1], 0.0, "BC6H unsigned zero green");
    check::eq(px[2], 1.5146484375, "BC6H unsigned mid blue");
    check::eq(px[45], 65504.0, "BC6H pixel 15 red");

    // Signed: 0x3ff sign-extends to -1.
    ttpf::decode_bc6_block(b, true, px);
    check::eq(px[0], -0.000005543231964111328, "BC6H signed -1");

    var bad: u8[16] = [0; 16];
    bad[0] = 19;
    ttpf::decode_bc6_block(bad, false, px);
    check::that(px[3] == 1.0 && px[4] == 0.0 && px[5] == 1.0, "BC6H invalid mode is magenta");

    // Through to_rgba: peak 65504 sets the exposure, so red is white.
    var rgba: u8[>..] = [];
    ttpf::to_rgba(ttpf::TtpfFormat.Bc6U, b, 4, 4, rgba);
    check::that(bytes_eq(rgba[0..4], [255, 0, 0, 255]), "BC6H tone-mapped");
}

fn test_bcpack() {
    check::eq(ttpf::back_distance(2), 1, "BCPack back distance even");
    check::eq(ttpf::back_distance(3), 254, "BCPack back distance odd");
    check::eq(ttpf::signed(4), 2, "BCPack signed even");
    check::eq(ttpf::signed(3), -2, "BCPack signed odd");
    let codes: u8[4] = [1, 2, 3, 0];
    check::eq(ttpf::quadrant_mask(3, codes), (1 << 20 | 2 << 22 | 3 << 28), "BCPack quadrant 3 mask");

    // Two blocks: the second predicts from the first (distance 1) and steps every field by -1.
    var lanes: u16[24] = [0; 24];
    lanes[1] = 2;
    let first: u16[6] = [62, 126, 0, 0, 0, 62];
    for k in 6 { lanes[(2 + k) * 2] = first[k]; lanes[(2 + k) * 2 + 1] = 1; }
    for q in 4 { lanes[(8 + q) * 2 + 1] = 1; }
    var out: u8[>..] = [];
    ttpf::assemble_bc1(lanes, 2, ttpf::BC1_WINDOW, ttpf::QUADRANT_BITS, out);
    check::that(bytes_eq(out, [0xe0, 0xff, 0x1f, 0x00, 0xaa, 0xaa, 0xaa, 0xaa,
                        0xdf, 0xf7, 0xfe, 0xff, 0xff, 0xff, 0xff, 0xff]), "BCPack BC1 assembly");

    // A distance reaching before block 0 reads the window.
    var w: u16[12] = [0; 12];
    w[0] = 1;
    out.clear();
    ttpf::assemble_bc1(w, 1, ttpf::BC1_WINDOW, ttpf::QUADRANT_BITS, out);
    check::that(bytes_eq(out[0..4], [0xa6, 0x3b, 0xc7, 0x43]), "BCPack BC1 window prediction");

    var lane_out: u16[>..] = [];
    check::that(!ttpf::decode_bc1_lanes("", 4, lane_out), "BCPack empty stream refused");
    lane_out.clear();
    check::that(!ttpf::decode_bc1_lanes("not a bcpack stream at all", 4, lane_out), "BCPack garbage refused");
    out.clear();
    check::that(!ttpf::decode_bc1("xyz", 0, out), "BCPack zero blocks refused");
}

fn from_hex(text: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    for i in text.len / 2 { out.push((ascii::hex_value(text[2 * i]) * 16 + ascii::hex_value(text[2 * i + 1])) as u8); }
    return out;
}

// Synthetic stream from the MIT/Apache-2.0 bcpack-rs test encoder (no game data): eight BC7 blocks.
let BC7_CHUNK = "151c1b1bdf93db1c050306080303030401011507018510bc2527b8f400799a09ba0c85e360c7e5b2538264170363c44c8ff4ffa5dd1cd2121e1d03030408dd50040301cd69a2030901040129604b0102736968cb14be2400d16795b469da9106bc3ee5880f1a1a176c0507272c2dd158ebc7b742a9e89bd707d24b2717e55e5712070a7e01b523a95eacfb56e5b0e9cb427d16cb94ad301faa1e190317180303033f070501300d9b09070587fa87da320fb4f398f2b605bee8ebe9fa665fde3a00aa1256691fd01ad0dc0703d58d03140319032b06010401061213540b050602010ace8bbf0f8138e25a2ebd9605fb9c36bdc5335b2cf877d7c0fd6890191c1e139e17036203031ca60801027b1111150d09a6e2080409b441892cdb020ab07a07502037e014ab0f61e8f81fa8d80423f4640305cb60e13a03013ed400bc6095060bd3a118421813151f8318fd14a003060306061bc715ea140106050505550e9e0220230124a0290335fabc0530f702e5e6d674d58d5c97c91691c8963916d42505d01f1f870f04034e8001791d00f6f8c01de80302210034beec593c1b138e0304884c20db011b0458d1132903540303039d01ea142702b82951402c149db26598f017b8a8e4890304446bab";
let BC7_BLOCKS = "d80b7fc15fedd7dbd95eb6d753009f8280657466b9b01e3430790080fe01feea142c402b7cf801070015803d6801a87980dc8b94105b15305972ced736ab6655b6dc47821fe8971f1bcd0e03c88e1a00f8037f3ee00ffef32d51f0532b48400114a7782bfcb0520510b6d3c2214600d25cf9692efc7a878a21136a48de071a03";

fn test_bcpack_bc7() {
    let want = from_hex(BC7_BLOCKS);
    var out: u8[>..] = [];
    check::that(ttpf::decode_bc7(from_hex(BC7_CHUNK), want.len, out) && bytes_eq(out, want), "BCPack BC7 synthetic stream");

    // Control code 20 (E 20, O 0) selects mode 6; all-zero residuals leave a flat block.
    var lanes: u16[32] = [0; 32];
    lanes[15 * 2] = 20;
    out.clear();
    ttpf::assemble_bc7(lanes, 2, out);
    var flat: u8[16] = [0; 16];
    flat[0] = 0x40;
    check::that(bytes_eq(out, flat), "BCPack BC7 flat mode 6 block");

    var controls = 0;
    for c in ttpf::BC7_CONTROLS { if c.valid { controls++; } }
    check::eq(controls, 285, "BCPack BC7 control codes");
    check::eq(ttpf::BC7_DICTIONARY_SUBSETS.len, 255, "BCPack BC7 dictionary states");

    out.clear();
    check::that(!ttpf::decode_bc7(from_hex(BC7_CHUNK), 15, out), "BCPack BC7 under one block refused");
    check::that(!ttpf::decode_bc7("not a bcpack stream at all", 128, out), "BCPack BC7 garbage refused");
}

fn fixture(name: const u8[:]) -> u8[>..] { str(resource_dir(), "tests/data/", name) }

fn find_texture(s: const ttpf::TtpfStore&, hash: u64) -> i64 {
    for t, i in s.textures { if t.hash == hash { return i; } }
    return -1;
}

// Chunk table entries: 26-bit file offsets past 4 GiB (bcpack-rs), and the
// old reading of bits 24-25 as flags in smaller stores.
fn test_chunk_entries() {
    let small: i64 = 200 << 20;
    let big: i64 = 6 << 30;
    let z = ttpf::chunk_entry(0x01000010, 2, small);
    check::eq(z.file_offset, 0x1000, "small store: 24-bit chunk offset");
    check::that(z.flags == 0x01 && z.virt_offset == 0x1000 + 2 * 0x4000, "small store: zlib flag 0x01 kept");
    let far = ttpf::chunk_entry(0x23000010 | 0x40000000, 7 | 3 << 20, big);
    check::eq(far.file_offset, (0x3000010 as u64) << 8, "big store: 26-bit chunk offset past 4 GiB");
    check::that(far.file_offset > (1 as u64) << 32, "big store: the offset is past 4 GiB");
    check::eq(far.flags & 0x3f, 0x20, "big store: offset bits are not flags, zlib is 0x20");
    check::eq(far.virt_offset, 0x1000 + 7 * 0x4000 + 0x1000, "big store: sub-block virtual offset");
    check::eq(far.tail_pad, 3, "big store: tail pad");
    let packed = ttpf::chunk_entry(0x1d000020, 0, big);
    check::that(packed.file_offset == (0x1000020 as u64) << 8 && (packed.flags & 0x3c) == 0x1c, "big store: BCPack BC7 past 4 GiB");
    check::eq(ttpf::chunk_entry(0x00000010, 0, big).flags, 0, "big store: stored chunk stays stored");
}

fn test_store() {
    var s = ttpf::TtpfStore { .. };
    let err = ttpf::open(fixture("ttpf_store.bin"), s);
    check::that(err.len == 0, str("store opens: ", err));
    check::eq(s.chunks.len, 4, "store chunks stop at the zero entry");
    check::eq(s.virt_size, 0x18000, "store virtual size");
    check::eq(s.chunks[1].virt_offset, 0x2000, "chunk 1 virtual offset");
    check::eq(s.chunks[2].flags, 0x88, "chunk 2 flags");
    check::eq(s.textures.len, 5, "store textures");

    let a .= s.textures[find_texture(s, 0x1111222233334444)];
    check::eq(a.width, 32, "texture A width");
    check::that(ttpf::format_name(a) == "R8G8B8A8_UNORM", "texture A format");
    check::that(ttpf::hash_hex(a) == "1111222233334444", "texture A hash");
    check::eq(a.size, 4096, "texture A size");
    var tex = ttpf::DecodedTexture { .. };
    let a_err = ttpf::decode(s, a, 0, tex);
    check::that(a_err.len == 0, str("texture A decodes: ", a_err));
    var picture_ok = tex.width == 32 && tex.height == 32 && tex.rgba.len == 32 * 32 * 4;
    for y in 32 {
        for x in 32 {
            let o = (y * 32 + x) * 4;
            let want: u8[4] = [(x * 8) as u8, (y * 8) as u8, (x ^ y) as u8, (255 - x) as u8];
            if picture_ok && tex.rgba[o..o + 4] != want { picture_ok = false; }
        }
    }
    check::that(picture_ok, "texture A untiles to its picture");

    // B is BC1 in the zlib chunk: block (bx, by) is flat colour c0.
    let b .= s.textures[find_texture(s, 0x5555666677778888)];
    let b_err = ttpf::decode(s, b, 0, tex);
    check::that(b_err.len == 0, str("texture B decodes: ", b_err));
    var blocks_ok = tex.rgba.len == 16 * 16 * 4;
    for by in 4 {
        for bx in 4 {
            let c0 = 0x8000 | ((bx * 9 + by * 3) << 5) | ((bx + by * 7) & 31);
            let g = (c0 >> 5) & 63;
            let bl = c0 & 31;
            let want: u8[4] = [132, ((g << 2) | (g >> 4)) as u8, ((bl << 3) | (bl >> 2)) as u8, 255];   // red 16 of 31
            let o = ((by * 4 + 3) * 16 + bx * 4 + 2) * 4;
            if blocks_ok && tex.rgba[o..o + 4] != want { blocks_ok = false; }
        }
    }
    check::that(blocks_ok, "texture B decodes its BC1 blocks");

    var chain = ttpf::MipChain { .. };
    check::that(ttpf::read_blocks(s, b, 0, chain).len == 0, "texture B block chain reads");
    check::eq(ttpf::level_count(chain), 1, "texture B chain levels");
    check::eq(ttpf::level(chain, 0).len, 4 * 4 * 8, "texture B chain level 0 bytes");

    let c .= s.textures[find_texture(s, 0x0123456789abcdef)];
    check::that(ttpf::decode(s, c, 0, tex) == "4096 bytes in BCPack chunks, no mip outside them (Xbox hardware codec).",
                "texture C in a BCPack chunk");
    check::eq(ttpf::bcpack_bytes(s, c.virt, 4096), 4096, "texture C BCPack bytes");

    let d .= s.textures[find_texture(s, 0xaaaabbbbccccdddd)];
    check::eq(ttpf::declared_mips(d), 1, "texture D declares 1 mip");
    check::eq(ttpf::mips(d), 2, "texture D fitted to 2 mips");
    check::eq(d.size, 20480, "texture D size after fitting");
    check::eq(ttpf::full_mip_chain(d), 7, "texture D full mip chain");

    var bad = ttpf::TtpfStore { .. };
    check::that(ttpf::open(fixture("ttpf_badzlib.bin"), bad).len == 0, "corrupt-chunk store opens");
    let bad_b .= bad.textures[find_texture(bad, 0x5555666677778888)];
    let bad_err = ttpf::decode(bad, bad_b, 0, tex);
    check::that(starts_with(bad_err, "invalid zlib data"), str("corrupt zlib chunk reported: ", bad_err));

    var other = ttpf::TtpfStore { .. };
    check::that(ttpf::open(fixture("zlib_plain.bin"), other) == "Not an RDS5 (TTPF) store.", "not a store");
    check::that(ttpf::open(fixture("ttpf_short.bin"), other) == "Attempted to read past the end of the stream.",
                "short store");
    check::that(starts_with(ttpf::open(fixture("ttpf_missing.bin"), other), "Could not find file"), "missing store");
    check::that(ttpf::grouped(1234567) == "1,234,567", "N0 grouping");
}

// zlib::compress output put back by zlib::inflate; returns the compressed size.
fn deflate_round_trip(data: const u8[:], name: const u8[:], row: i64 = 0) -> i64 {
    var z: u8[>..] = [];
    zlib::compress(data, z, row);
    var back: u8[>..] = [];
    let used, st = zlib::inflate(z, back);
    check::eq(st, zlib::OK, str("deflate ", name, " status"));
    check::eq(used, z.len, str("deflate ", name, " consumed"));
    check::that(back == data, str("deflate ", name, " round trip"));
    return z.len;
}

// The type of the stream's first block: 0 stored, 1 fixed codes, 2 dynamic codes.
fn deflate_first_block(data: const u8[:]) -> i64 {
    var z: u8[>..] = [];
    zlib::compress(data, z);
    return (z[2] >> 1) & 3;
}

// A width x height RGBA image as PNG scanlines (filter byte 0, then the
// row): bands of a horizontal ramp, a flat square, a transparent disc and a
// strip of noise.
fn deflate_texture(width: i64, height: i64) -> u8[>..] {
    var out: u8[>..] = [];
    var r = rng { 99 };
    for y in height {
        out.push(0);
        for x in width {
            var red = (x * 255 / width) as u8;
            var green = (y / 4 * 4) as u8;
            var blue = (x / 8 * 8) as u8;
            var alpha: u8 = 255;
            if x >= width / 2 && y < height / 2 {
                red = 40;
                green = 80;
                blue = 120;
            }
            let dx = x - width / 4;
            let dy = y - 3 * height / 4;
            if dx * dx + dy * dy < width * width / 25 {
                red = 0;
                green = 0;
                blue = 0;
                alpha = 0;
            }
            if y >= height * 7 / 8 { red = r.rand_int(256) as u8; }
            out.append([red, green, blue, alpha]);
        }
    }
    return out;
}

// Kraft sum of a code in units of 2^-limit: 2^limit for a complete code.
fn deflate_kraft(lens: const u8[:], limit: i64) -> i64 {
    var k = 0;
    for l in lens { if l > 0 { k += 1 << (limit - l); } }
    return k;
}

fn test_deflate() {
    deflate_round_trip("", "empty");
    deflate_round_trip("a", "one byte");
    deflate_round_trip("abc", "three bytes");
    deflate_round_trip("abcabcab", "short repeat");
    var runs: u8[>..] = [];
    for i in 5000 { runs.push('x'); }
    check::that(deflate_round_trip(runs, "long run") < 100, "deflate long run shrinks");
    var noise: u8[>..] = [];
    var r = rng { 12345 };
    for i in 70000 { noise.push(r.rand_int(256) as u8); }
    // Noise is stored: 5 bytes per stored block of at most 64 KB, and the zlib framing.
    check::that(deflate_round_trip(noise, "noise") <= noise.len + 6 + 5 * 4, "deflate noise costs no more than stored");
    var far: u8[>..] = [];
    far.append(noise[0..1000]);
    far.append(noise[2000..34000]);
    far.append(noise[0..1000]);       // a repeat just inside the 32 KB window
    far.append(noise[0..3000]);
    deflate_round_trip(far, "window edge");
    let text = embed_file("data/zlib_plain.bin");
    let text_z = deflate_round_trip(text, "text");
    check::that(text_z < text.len / 2, "deflate text halves");

    // Long enough to slide the match window many times and to hit both
    // block limits: copies of the text, every third one altered, then a run
    // of noise longer than a block's symbol limit.
    var long: u8[>..] = [];
    for k in 12 {
        let at = long.len;
        long.append(text);
        if k % 3 == 2 { for i in 0..text.len / 7 { long[at + i * 7] ^= (k + i) as! u8; } }
    }
    for i in 100000 { long.push(r.rand_int(256) as u8); }
    deflate_round_trip(long, "long mixed");

    // Text, noise, text: blocks end where the statistics change, so the
    // three parts cost about what they cost alone.
    var mixed: u8[>..] = [];
    mixed.append(text);
    mixed.append(noise[0..20000]);
    mixed.append(text);
    var alone: u8[>..] = [];
    zlib::compress(noise[0..20000], alone);
    check::that(deflate_round_trip(mixed, "text noise text") < 2 * text_z + alone.len, "deflate splits blocks at a change");

    check::eq(deflate_first_block("hello"), 1, "deflate tiny input uses the fixed codes");
    check::eq(deflate_first_block(noise[0..2000]), 0, "deflate noise is stored");
    check::eq(deflate_first_block(text), 2, "deflate text uses dynamic codes");
    var stored: u8[>..] = [];
    zlib::compress(noise[0..2000], stored);
    check::eq(stored.len, 2 + 5 + 2000 + 4, "deflate stored block size");

    let width = 256;
    let tex = deflate_texture(width, 192);
    let plain = deflate_round_trip(tex, "texture");
    let rowed = deflate_round_trip(tex, "texture with rows", 4 * width + 1);
    check::that(rowed <= plain, "deflate row hint does not cost");
    check::that(rowed * 6 < tex.len, "deflate texture shrinks below a sixth");
    deflate_round_trip(text[..20000], "text, row 1", 1);
    deflate_round_trip(text[..20000], "text, row past the window", 70000);

    // Code lengths stay within the limit and make a complete code, even
    // for Fibonacci counts, whose plain Huffman tree is too deep.
    var fib: u32[30] = [0; 30];
    fib[0] = 1;
    fib[1] = 1;
    for i in 2..30 { fib[i] = fib[i - 1] + fib[i - 2]; }
    var lens: u8[30] = [0; 30];
    zlib::code_lengths(fib, 15, lens);
    var longest: u8 = 0;
    for l in lens { longest = max(longest, l); }
    check::eq(longest, 15, "deflate code lengths limited to 15");
    check::eq(deflate_kraft(lens, 15), 1 << 15, "deflate limited code is complete");
    var small: u8[19] = [0; 19];
    zlib::code_lengths(fib[..19], 7, small);
    check::eq(deflate_kraft(small, 7), 1 << 7, "deflate 7-bit limited code is complete");
    let four: u32[4] = [1, 1, 2, 4];
    var four_lens: u8[4] = [0; 4];
    zlib::code_lengths(four, 15, four_lens);
    check::that(bytes_eq(four_lens, [3, 3, 2, 1]), "deflate Huffman lengths");
    let one: u32[4] = [0, 0, 5, 0];
    var one_lens: u8[4] = [0; 4];
    zlib::code_lengths(one, 15, one_lens);
    check::that(bytes_eq(one_lens, [1, 0, 1, 0]), "deflate one symbol gets a partner");
}

fn test_png() {
    var rgba: u8[>..] = [];
    for y in 3 { for x in 5 { rgba.append([(x * 50) as u8, (y * 100) as u8, 7, 255]); } }
    var png: u8[>..] = [];
    check::that(imaging::png_write_to(png, rgba, 5, 3), "PNG written");
    check::that(bytes_eq(png[0..8], [0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a]), "PNG signature");
    check::that(png[12..16] == "IHDR" && bytes_eq(png[16..24], [0, 0, 0, 5, 0, 0, 0, 3]), "PNG IHDR size");
    check::that(bytes_eq(png[24..29], [8, 6, 0, 0, 0]), "PNG IHDR RGBA8");
    check::that(bytes_eq(png[png.len - 12..png.len], [0, 0, 0, 0, 'I', 'E', 'N', 'D', 0xae, 0x42, 0x60, 0x82]), "PNG IEND and CRC");
    let idat_len = (png[33] as i64) << 24 | (png[34] as i64) << 16 | (png[35] as i64) << 8 | png[36];
    check::that(png[37..41] == "IDAT", "PNG IDAT follows IHDR");
    var raw: u8[>..] = [];
    let used, st = zlib::inflate(png[41..41 + idat_len], raw);
    check::eq(st, zlib::OK, "PNG IDAT inflates");
    check::that(raw.len == 3 * 21 && raw[0] == 0 && raw[22..42] == rgba[20..40], "PNG rows filtered with None");
    check::that(!imaging::png_write_to(png, rgba[0..10], 5, 3), "PNG refuses short pixels");

    // A larger image goes through the row hint: the scanlines come back intact.
    let rows = deflate_texture(128, 96);
    var pixels: u8[>..] = [];
    for y in 96 { pixels.append(rows[y * 513 + 1..(y + 1) * 513]); }
    png.clear();
    check::that(imaging::png_write_to(png, pixels, 128, 96), "PNG of a texture written");
    let big_len = (png[33] as i64) << 24 | (png[34] as i64) << 16 | (png[35] as i64) << 8 | png[36];
    raw.clear();
    let big_used, big_st = zlib::inflate(png[41..41 + big_len], raw);
    check::eq(big_st, zlib::OK, "PNG texture IDAT inflates");
    check::that(raw == rows, "PNG texture scanlines");
}

fn test_alpha() {
    var magenta: u8[>..] = [];
    for i in 100 { magenta.append([255, 0, 255, 255]); }
    check::that(imaging::is_magenta_placeholder(magenta), "magenta placeholder");
    var grey: u8[>..] = [];
    for i in 100 { grey.append([128, 128, 128, 255]); }
    check::that(!imaging::is_magenta_placeholder(grey), "grey is no placeholder");
    check::that(!imaging::is_magenta_placeholder(""), "empty is no placeholder");

    var cut: u8[>..] = [];
    for i in 64 { cut.append([0, 0, 0, if i % 8 < 4 { 0 } else { 255 }]); }
    check::that(imaging::is_cutout(cut), "half clear, half solid is a cutout");
    check::that(!imaging::is_cutout(grey), "solid is no cutout");
    var soft: u8[>..] = [];
    for i in 64 { soft.append([0, 0, 0, 128]); }
    check::that(!imaging::is_cutout(soft), "half-transparent is no cutout");
}

fn ::test_ttpf() {
    ttpf_test::test_layout_sizes();
    ttpf_test::test_layout_arrays_and_cubes();
    ttpf_test::test_layout_s4k_swizzle();
    ttpf_test::test_untile_matches_addr();
    ttpf_test::test_formats();
    ttpf_test::test_half_and_linear();
    ttpf_test::test_bc1_to_bc5();
    ttpf_test::test_bc7();
    ttpf_test::test_bc6h();
    ttpf_test::test_bcpack();
    ttpf_test::test_bcpack_bc7();
    ttpf_test::test_chunk_entries();
    ttpf_test::test_store();
    ttpf_test::test_deflate();
    ttpf_test::test_png();
    ttpf_test::test_alpha();
}
