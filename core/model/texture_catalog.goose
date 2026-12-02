// Every streamed texture under a game folder, by hash: the TTPF stores'
// indexes merged, the first store (by path, case-insensitive) winning a
// hash several stores carry.
//
// A store is a root struct and roots cannot sit in an array, so the
// catalog keeps each store's path and chunk table itself and rebuilds a
// TtpfStore view around them for a decode.

import std;
import os;
import dictionary;
import core.fsutil;
import core.ttpf.format;
import core.ttpf.texture;
import core.ttpf.store;
import core.ttpf.decoder;
import core.imaging.alpha_analysis;
namespace model;

struct StoreInfo {
    path_first: i64,
    path_len: i64,
    chunks_first: i64,
    chunks_count: i64,
    virt_size: u64,
    file_len: i64,
    textures_first: i64,
    textures_count: i64,
}

struct CatalogEntry { store: i64, texture: i64 }

root struct TextureCatalog {
    max_dimension: u32 = 2048,
    keep_blocks: bool = false,          // catalog_decode_blocks keeps compressed mips (for a GPU)
    stores: StoreInfo[>..] = [],
    paths: u8[>..] = [],
    chunks: ttpf::Chunk[>..] = [],
    textures: ttpf::TtpfTexture[>..] = [],
    map: dictionary<u64, CatalogEntry> = dictionary<u64, CatalogEntry> {},
    cutout: dictionary<u64, bool> = dictionary<u64, bool> {},
}

fn upper(c: u8) -> u8 { if c >= 'a' && c <= 'z' { c - 32 } else { c } }

// StringComparer.OrdinalIgnoreCase on ASCII paths.
fn path_less(a: const u8[:], b: const u8[:]) -> bool {
    for i in min(a.len, b.len) {
        let x = upper(a[i]);
        let y = upper(b[i]);
        if x != y { return x < y; }
    }
    return a.len < b.len;
}

fn store_path(c: const TextureCatalog&, s: StoreInfo) -> const u8[:] { c.paths[s.path_first..s.path_first + s.path_len] }

fn catalog_count(c: const TextureCatalog&) -> i64 { c.map.count }

// C# TextureCatalog.Build: opens every .ttpf under `folder` into `c`.
// Stores that fail to open are skipped.
fn build_catalog(c: TextureCatalog&, folder: const u8[:], max_dimension: u32 = 2048) {
    c.max_dimension = max_dimension;
    c.stores.clear();
    c.paths.clear();
    c.chunks.clear();
    c.textures.clear();
    c.map.clear();
    c.cutout.clear();

    var listing: u8[>..] = [];
    fsutil::find_files(folder, ".ttpf", listing);
    let files = split(listing, '\n');
    var order: i64[>..] = [];
    for f, i in files { if f.len > 0 { order.push(i); } }
    stable_sort(order) { a, b => path_less(files[a], files[b]) };

    var st = ttpf::TtpfStore { .. };
    for i in order {
        let err = ttpf::open(files[i], st);
        if err.len > 0 { continue; }
        let index = c.stores.len;
        c.stores.push(StoreInfo {
            path_first: c.paths.len, path_len: st.path.len,
            chunks_first: c.chunks.len, chunks_count: st.chunks.len,
            virt_size: st.virt_size, file_len: st.file_len,
            textures_first: c.textures.len, textures_count: st.textures.len,
        });
        c.paths.append(st.path);
        c.chunks.append(st.chunks);
        for t in st.textures {
            if !c.map.contains(t.hash) { c.map.insert(t.hash, CatalogEntry { store: index, texture: c.textures.len }); }
            c.textures.push(t);
        }
    }
}

// The catalog's texture entry for `hash`, or null (also without a catalog).
fn catalog_find(c: const TextureCatalog?, hash: u64) -> const ttpf::TtpfTexture? {
    if !c { return null; }
    let e = c.map.get(hash);
    if !e { return null; }
    return c.textures[e.texture];
}

fn store_view(c: const TextureCatalog&, s: StoreInfo, st: ttpf::TtpfStore&) {
    st.path.clear();
    st.path.append(store_path(c, s));
    st.chunks.clear();
    st.chunks.append(c.chunks[s.chunks_first..s.chunks_first + s.chunks_count]);
    st.virt_size = s.virt_size;
    st.file_len = s.file_len;
}

// C# TextureCatalog.Decode: the texture at the catalog's max dimension,
// key set to the hash; false when absent or undecodable.
fn catalog_decode(c: const TextureCatalog&, hash: u64, out: ttpf::DecodedTexture&) -> bool {
    out.rgba.clear();
    let e = c.map.get(hash);
    if !e { return false; }
    var st = ttpf::TtpfStore { .. };
    store_view(c, c.stores[e.store], st);
    let err = ttpf::decode(st, c.textures[e.texture], c.max_dimension, out);
    if err.len > 0 { out.rgba.clear(); return false; }
    out.key = hash;
    return true;
}

// catalog_decode, also keeping the texture's compressed mips in `chain`
// when the catalog keeps blocks, the GPU takes the format (ttpf::gpu_takes)
// and its size allows.
fn catalog_decode_blocks(c: const TextureCatalog&, hash: u64, out: ttpf::DecodedTexture&, chain: ttpf::MipChain&) -> bool {
    out.rgba.clear();
    chain.level_ends.clear();
    chain.data.clear();
    let e = c.map.get(hash);
    if !e { return false; }
    var st = ttpf::TtpfStore { .. };
    store_view(c, c.stores[e.store], st);
    let t = c.textures[e.texture];
    let err = ttpf::decode_with_blocks(st, t, c.max_dimension, c.keep_blocks && ttpf::gpu_takes(ttpf::format_of(t)), out, chain);
    if err.len > 0 { out.rgba.clear(); chain.level_ends.clear(); return false; }
    out.key = hash;
    return true;
}

// C# TextureCatalog.Mips: the compressed chain when native(format) says the
// GPU takes it, else one RGBA8 level; false when absent or undecodable.
fn catalog_mips<F>(c: const TextureCatalog&, hash: u64, max_dim: u32, chain: ttpf::MipChain&) -> bool {
    chain.level_ends.clear();
    chain.data.clear();
    let e = c.map.get(hash);
    if !e { return false; }
    var st = ttpf::TtpfStore { .. };
    store_view(c, c.stores[e.store], st);
    let t = c.textures[e.texture];
    if F(ttpf::format_of(t)) {
        let err = ttpf::read_blocks(st, t, max_dim, chain);
        if err.len == 0 && chain.level_ends.len > 0 { return true; }
    }
    chain.level_ends.clear();
    chain.data.clear();
    var d = ttpf::DecodedTexture { .. };
    let err = ttpf::decode(st, t, max_dim, d);
    if err.len > 0 { return false; }
    chain.format = ttpf::TtpfFormat.Rgba8;
    chain.width = d.width;
    chain.height = d.height;
    chain.data.append(d.rgba);
    chain.level_ends.push(chain.data.len);
    return true;
}

// C# TextureCatalog.IsCutout, remembered per hash.
fn catalog_is_cutout(c: TextureCatalog&, hash: u64) -> bool {
    let known = c.cutout.get(hash);
    if known { return known; }
    var d = ttpf::DecodedTexture { .. };
    let v = catalog_decode(c, hash, d) && imaging::is_cutout(d.rgba);
    c.cutout.insert(hash, v);
    return v;
}
