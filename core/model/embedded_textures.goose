// Textures embedded in a drawable's own graphics page (its texture
// dictionary), as opposed to streamed ones found by hash in TTPF stores.

import std;
import dictionary;
import core.carve.resource;
import core.ttpf.format;
import core.ttpf.gfx10_layout;
import core.ttpf.decoder;
namespace model;

struct EmbeddedTexture {
    name: u8[..128],
    dxgi: u32,
    width: u32,
    height: u32,
    gfx_off: i64,
    gfx_len: i64,
    swizzled: bool,
    mips: u32,
}

// Decodes the texture, at the largest mip within max_dim (0: no limit),
// appending its RGBA8 pixels to `out`. Returns width, height and mip, or
// false when it cannot be decoded (nothing appended).
fn decode_embedded(r: carve::Res, e: const EmbeddedTexture&, max_dim: u32, out: u8[>..]&) -> u32, u32, u32, bool {
    let fmt = ttpf::from_dxgi(e.dxgi);
    let bd = ttpf::block_dim(fmt);
    let bpe = ttpf::bytes_per_elem(fmt);
    let ew = (e.width + bd - 1) / bd;
    let eh = (e.height + bd - 1) / bd;
    if e.gfx_off < 0 || e.gfx_len < 0 || e.gfx_off + e.gfx_len > r.gfx.len { return 0, 0, 0, false; }
    let alloc = r.gfx[e.gfx_off..e.gfx_off + e.gfx_len];

    if !e.swizzled {
        let need = (ew as i64) * eh * bpe;
        var linear: u8[>..] = [];
        linear.append(alloc[..min(alloc.len, need)]);
        ttpf::push_zeros(linear, need - linear.len);
        ttpf::to_rgba(fmt, linear, e.width, e.height, out);
        return e.width, e.height, 0, true;
    }

    let layout, ok = embedded_layout(e, alloc.len);
    if !ok { return 0, 0, 0, false; }

    var mip = 0;
    if max_dim > 0 {
        while mip + 1 < layout.mips.len && max(e.width >> mip, e.height >> mip) > max_dim { mip++; }
    }
    let w = max(e.width >> mip, 1);
    let h = max(e.height >> mip, 1);
    var lin: u8[>..] = [];
    ttpf::untile_slice(layout, alloc, mip, 0, lin);
    ttpf::to_rgba(fmt, lin, w, h, out);
    return w, h, mip as u32, true;
}

// A swizzled texture's layout: all its mips, or only the first when its
// bytes are too few for them.
fn embedded_layout(e: const EmbeddedTexture&, bytes: i64) -> ttpf::Gfx10Layout, bool {
    let fmt = ttpf::from_dxgi(e.dxgi);
    let bd = ttpf::block_dim(fmt);
    let bpe = ttpf::bytes_per_elem(fmt);
    let ew = (e.width + bd - 1) / bd;
    let eh = (e.height + bd - 1) / bd;
    var layout, ok = ttpf::create(ttpf::Swizzle.S4K, ew, eh, e.mips, bpe);
    if !ok || (bytes as u64) < layout.total {
        layout, ok = ttpf::create(ttpf::Swizzle.S4K, ew, eh, 1, bpe);
    }
    return layout, ok;
}

// decode_embedded; with `keep`, also the texture's own mips from the decoded
// one down into `chain` (pass an empty one) where the GPU takes the format
// (ttpf::chain_from), which stays empty otherwise.
fn decode_embedded_blocks(r: carve::Res, e: const EmbeddedTexture&, max_dim: u32, keep: bool, out: u8[>..]&,
                          chain: ttpf::MipChain&) -> u32, u32, u32, bool {
    let w, h, mip, ok = decode_embedded(r, e, max_dim, out);
    let fmt = ttpf::from_dxgi(e.dxgi);
    if !ok || !keep || !e.swizzled || !ttpf::gpu_takes(fmt) { return w, h, mip, ok; }
    let alloc = r.gfx[e.gfx_off..e.gfx_off + e.gfx_len];
    let layout, laid = embedded_layout(e, alloc.len);
    if laid { ttpf::chain_from(layout, fmt, e.width, e.height, alloc, mip, chain); }    // false leaves it empty
    return w, h, mip, ok;
}

// Also used by texture_dictionary.goose, which imports this file.
fn all_zero(s: const u8[:]) -> bool { for c in s { if c != 0 { return false; } } return true; }

fn printable(s: const u8[:]) -> bool { for c in s { if c < 0x20 || c > 0x7e { return false; } } return true; }

// The texture's name, or empty when it has none that reads as text.
fn embedded_name(r: carve::Res, tp: i64) -> const u8[:] {
    let no = r.sys_off(r.u64at(tp + 0x30));
    if no < 0 { return r.sys[0..0]; }
    var s = r.sys[no..];
    if s.len >= 8 && all_zero(s[..8]) { s = s[8..]; }
    let end = position(s, 0);
    if end <= 0 || end >= 128 || !printable(s[..end]) { return r.sys[0..0]; }
    return s[..end];
}

struct EmbeddedItem { tp: i64, tex: EmbeddedTexture }

// C# EmbeddedTextures.Read: adds the dictionary at dict_off to `out` (pass
// an empty one), keyed by each texture struct's offset. A texture's bytes
// run to the next texture's start.
fn read_embedded(r: carve::Res, dict_off: i64, out: dictionary<i64, EmbeddedTexture>&) {
    if dict_off < 0 || dict_off + 0x3a > r.sys.len { return; }
    let arr = r.sys_off(r.u64at(dict_off + 0x30));
    if arr < 0 { return; }
    let count = r.u16at(dict_off + 0x38) as i64;
    if count == 0 || count > 2048 || arr + count * 8 > r.sys.len { return; }

    var items: EmbeddedItem[>..] = [];
    for i in count {
        let tp = r.sys_off(r.u64at(arr + 8 * i));
        if tp < 0 || tp + 0x48 > r.sys.len { continue; }
        let goff = r.gfx_off(r.u64at(tp + 0x18));
        if goff < 0 || goff >= r.gfx.len { continue; }
        let w = r.u16at(tp + 0x38) as u32;
        let h = r.u16at(tp + 0x3a) as u32;
        let dxgi = r.sys[tp + 0x3f] as u32;
        if w < 4 || w > 8192 || h < 4 || h > 8192 || ttpf::from_dxgi(dxgi) == ttpf::TtpfFormat.Unknown { continue; }
        var t = EmbeddedTexture {
            name: "", dxgi: dxgi, width: w, height: h, gfx_off: goff, gfx_len: 0,
            swizzled: r.sys[tp + 0x40] != 0, mips: max(1, r.sys[tp + 0x42] as u32),
        };
        let name = embedded_name(r, tp);
        if name.len > 0 { t.name.append(name); } else { format(t.name, "tex_"); format_int(t.name, i, 10, 3, '0'); }
        items.push(EmbeddedItem { tp: tp, tex: t });
    }

    var starts: i64[>..] = [];
    for it in items { starts.push(it.tex.gfx_off); }
    sort(starts);
    dedup(starts);
    for &it in items {
        let k, found = binary_search(starts, it.tex.gfx_off);
        let next = if found && k + 1 < starts.len { starts[k + 1] } else { r.gfx.len };
        it.tex.gfx_len = next - it.tex.gfx_off;
        out.insert(it.tp, it.tex);
    }
}
