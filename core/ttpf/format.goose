// Texture formats a TTPF store declares, as DXGI format numbers, and what
// each one costs per element.

import std;
namespace ttpf;

enum TtpfFormat {
    Bc1, Bc2, Bc3, Bc4, Bc5, Bc6U, Bc6S, Bc7,
    Rgba8, Bgra8, R8, Rg8, R16F, Rgba16F, Rgba16,
    Unknown,
}

fn from_dxgi(f: u32) -> TtpfFormat {
    match f {
        70..73 => TtpfFormat.Bc1,
        73..76 => TtpfFormat.Bc2,
        76..79 => TtpfFormat.Bc3,
        79..82 => TtpfFormat.Bc4,
        82..85 => TtpfFormat.Bc5,
        94, 95 => TtpfFormat.Bc6U,
        96 => TtpfFormat.Bc6S,
        97..100 => TtpfFormat.Bc7,
        27..33 => TtpfFormat.Rgba8,
        87, 88, 90, 91 => TtpfFormat.Bgra8,
        60..66 => TtpfFormat.R8,
        48..53 => TtpfFormat.Rg8,
        54 => TtpfFormat.R16F,
        10 => TtpfFormat.Rgba16F,
        11 => TtpfFormat.Rgba16,
        _ => TtpfFormat.Unknown,
    }
}

let ZEROS: u8[4096] = [0; 4096];

// push_n(out, 0, n) in 4 KB copies: push_n stores byte by byte, and
// resize would count as shrinking `out` for every caller's borrows.
fn push_zeros(out: u8[>..]&, n: i64) {
    var left = n;
    while left > 0 {
        let k = min(left, ZEROS.len);
        out.append(ZEROS[..k]);
        left -= k;
    }
}

// The compressed formats GPUs sample as they are (gfx BC1, BC3 and BC7).
fn gpu_takes(f: TtpfFormat) -> bool { f == TtpfFormat.Bc1 || f == TtpfFormat.Bc3 || f == TtpfFormat.Bc7 }

// Bytes of level k of a w x h mip chain of 4x4 blocks of format f.
fn block_level_bytes(f: TtpfFormat, w: u32, h: u32, k: i64) -> i64 {
    let bw = (max(w >> k, 1) + 3) / 4;
    let bh = (max(h >> k, 1) + 3) / 4;
    return (bw as i64) * bh * bytes_per_elem(f);
}

// Pixels per element side: 4 for the block-compressed formats.
fn block_dim(f: TtpfFormat) -> u32 {
    match f {
        Rgba8, Bgra8, R8, Rg8, R16F, Rgba16F, Rgba16, Unknown => 1,
        _ => 4,
    }
}

fn bytes_per_elem(f: TtpfFormat) -> u32 {
    match f {
        Bc1, Bc4 => 8,
        Bc2, Bc3, Bc5, Bc6U, Bc6S, Bc7 => 16,
        Rgba8, Bgra8 => 4,
        Rg8, R16F => 2,
        Rgba16F, Rgba16 => 8,
        R8 => 1,
        _ => 0,
    }
}

fn dxgi_name(f: u32) -> u8[>..] {
    let known = match f {
        10 => "R16G16B16A16_FLOAT",
        11 => "R16G16B16A16_UNORM",
        28 => "R8G8B8A8_UNORM",
        29 => "R8G8B8A8_UNORM_SRGB",
        49 => "R8G8_UNORM",
        54 => "R16_FLOAT",
        61 => "R8_UNORM",
        65 => "A8_UNORM",
        71 => "BC1_UNORM",
        72 => "BC1_UNORM_SRGB",
        74 => "BC2_UNORM",
        75 => "BC2_UNORM_SRGB",
        77 => "BC3_UNORM",
        78 => "BC3_UNORM_SRGB",
        80 => "BC4_UNORM",
        81 => "BC4_SNORM",
        83 => "BC5_UNORM",
        84 => "BC5_SNORM",
        87 => "B8G8R8A8_UNORM",
        91 => "B8G8R8A8_UNORM_SRGB",
        95 => "BC6H_UF16",
        96 => "BC6H_SF16",
        98 => "BC7_UNORM",
        99 => "BC7_UNORM_SRGB",
        _ => "",
    };
    if known.len > 0 { return str(known); }
    return str("DXGI_", f);
}
