import std;
import os;
import vec;
import mat;
import json;
import dictionary;
import binary;
import core.bytes;
import core.carve.resource;
import core.model.mesh_blob;
import core.model.mesh;
import core.model.geometry;
import core.model.drawable_tree;
import core.model.tint_palette;
import core.model.mesh_normals;
import core.model.texture_dictionary;
import core.model.embedded_textures;
import core.model.texture_catalog;
import core.model.materials;
import core.model.drawable;
import core.model.gltf_export;
import core.model.software_renderer;
import core.model.mesh_report;
import core.ttpf.format;
import core.ttpf.decoder;
import core.ttpf.texture;
import tests.check;
import tests.fixtures;
namespace model_test;

let SYS: u64 = 0x50000000;
let GFX: u64 = 0x60000000;

fn put16(b: u8[:], at: i64, v: u16) { for k in 2 { b[at + k] = ((v >> (8 * k)) & 0xff) as! u8; } }
fn put32(b: u8[:], at: i64, v: u32) { check::put32(b, at, v); }
fn put64(b: u8[:], at: i64, v: u64) { for k in 8 { b[at + k] = ((v >> (8 * k)) & 0xff) as! u8; } }
fn putf(b: u8[:], at: i64, v: f32) { put32(b, at, binary::bits_of_f32(v)); }
fn sp(o: i64) -> u64 { SYS | o as u64 }
fn gp(o: i64) -> u64 { GFX | o as u64 }

// Byte strings compared as text, both shown on a mismatch.
fn eq_text(got: const u8[:], want: const u8[:], what: const u8[:]) {
    if got == want { check::that(true, what); return; }
    check::that(false, what);
    print("  got:  \"", got, "\"");
    print("  want: \"", want, "\"");
}

fn zeros(n: i64) -> u8[>..] { var b: u8[>..] = []; b.resize(n, 0); return b; }

let TILE_HASHES: u32[4] = [0x0101, 0x0202, 0x0303, 0x0404];
let TILE_DRAWABLES: i64[4] = [0x700, 0x7e0, 0x620, 0x540];

// LodFormatTests.Dictionary: four drawables, each with one model of one geometry.
fn lod_dictionary() -> u8[>..] {
    var sys = zeros(0x2800);
    let items = 0x21b0;
    let hashes = 0x26a0;
    put64(sys, 0x20, sp(hashes));
    put16(sys, 0x28, 4);
    put16(sys, 0x2a, 4);
    put64(sys, 0x30, sp(items));
    put16(sys, 0x38, 4);
    put16(sys, 0x3a, 4);
    for k in 4 {
        put32(sys, hashes + 4 * k, TILE_HASHES[k]);
        put64(sys, items + 8 * k, sp(TILE_DRAWABLES[k]));
        let d = TILE_DRAWABLES[k];
        let collection = 0x2400 + 0x40 * k;
        let models = collection + 0x10;
        let model = 0x1c00 + 0x40 * k;
        let geoms = model + 0x30;
        put64(sys, d + 0x10, sp(0x1e80));
        put64(sys, d + 0x50, sp(collection));
        put64(sys, collection, sp(models));
        put16(sys, collection + 8, 1);
        put64(sys, models, sp(model));
        put64(sys, model + 8, sp(geoms));
        put16(sys, model + 0x10, 1);
        put64(sys, geoms, sp(0x1000 + 0x80 * k));
    }
    return sys;
}

// A meshlet index buffer as the game lays one out: 32-bit counts, each
// meshlet's first remap as 32 bits at +4 of its 16-byte record, triangles
// naming their meshlet in the top 11 bits, remaps `width` bytes each. Every
// meshlet has `per` remaps naming vertices first..first + per (wrapping at
// `vertices`) and the triangles (i, i + 1, i + 2) over them.
fn meshlet_buffer(meshlets: i64, per: i64, vertices: i64, width: i64) -> u8[>..] {
    let tris = per - 2;
    var ib = zeros(0x0c + 16 * meshlets + 4 * tris * meshlets + width * per * meshlets);
    put32(ib, 0, meshlets as u32);
    put32(ib, 4, (tris * meshlets) as u32);
    put32(ib, 8, (per * meshlets) as u32);
    let tri0 = 0x0c + 16 * meshlets;
    let rem0 = tri0 + 4 * tris * meshlets;
    for m in meshlets {
        put32(ib, 0x0c + 16 * m + 4, (m * per) as u32);
        for t in tris {
            let w = (t as u32) | ((t + 1) as u32) << 7 | ((t + 2) as u32) << 14 | ((m % 2048) as u32) << 21;
            put32(ib, tri0 + 4 * (m * tris + t), w);
        }
        for k in per {
            let v = ((m * per + k) % vertices) as u32;
            if width == 4 { put32(ib, rem0 + 4 * (m * per + k), v); } else { put16(ib, rem0 + 2 * (m * per + k), v as! u16); }
        }
    }
    return ib;
}

// True when the decoded triangles are exactly the ones meshlet_buffer laid out.
fn meshlets_intact(ib: const u8[:], meshlets: i64, per: i64, vertices: i64) -> bool {
    var idx: u32[>..] = [];
    let dropped = model::decode_meshlets(ib, vertices, idx);
    let tris = per - 2;
    if dropped != 0 || idx.len != 3 * tris * meshlets { return false; }
    for m in meshlets {
        for t in tris {
            for k in 3 {
                if idx[3 * (m * tris + t) + k] != ((m * per + t + k) % vertices) as u32 { return false; }
            }
        }
    }
    return true;
}

// Big geometries (the _hi fragments): over 65536 triangles and remaps, over
// 65536 vertices with 32-bit remaps, and over 2048 meshlets.
fn test_big_meshlets() {
    check::that(meshlets_intact(meshlet_buffer(4, 10, 40, 2), 4, 10, 40), "meshlets small geometry");
    check::that(meshlets_intact(meshlet_buffer(600, 120, 60000, 2), 600, 120, 60000), "meshlets over 65536 triangles and remaps");
    check::that(meshlets_intact(meshlet_buffer(600, 120, 72000, 4), 600, 120, 72000), "meshlets over 65536 vertices, 32-bit remaps");
    check::that(meshlets_intact(meshlet_buffer(2100, 3, 6300, 2), 2100, 3, 6300), "meshlets past 2048 meshlets");
}

fn test_lod_format() {
    var sys = lod_dictionary();
    let r = carve::Res { sys: sys, gfx: sys[0..0] };
    var kids: model::DictChild[>..] = [];
    check::that(model::drawable_dictionary(r, kids), "model dictionary children read");
    check::eq(kids.len, 4, "model dictionary child count");
    for c, k in kids {
        check::eq(c.hash, TILE_HASHES[k], "model dictionary child hash");
        check::eq(c.drawable, TILE_DRAWABLES[k], "model dictionary child drawable");
    }

    var geoms = dictionary<i64, bool> {};
    check::that(model::geometry_structs(r, 0x7e0, geoms), "model high lod has geometry structs");
    check::eq(geoms.count, 1, "model high lod geometry count");
    check::that(geoms.contains(0x1080), "model high lod geometry struct");
    check::eq(model::shader_group(r, 0x7e0), 0x1e80, "model drawable shader group");
    check::that(!model::geometry_structs(r, 0x7e0, geoms, 1), "model lod 1 has no geometry structs");

    put16(sys, 0x38, 3);
    let bad = carve::Res { sys: sys, gfx: sys[0..0] };
    check::that(!model::drawable_dictionary(bad, kids), "model dictionary with mismatched counts rejected");
}

// TintAndLodTests.Palette: 256 + 2 texels, so rows of 64.
fn palette_rgba() -> u8[>..] {
    var rgba = zeros(4 * (256 + 2));
    for i in 256 {
        rgba[4 * i] = (i / 64 * 60) as u8;
        rgba[4 * i + 1] = (i % 64) as u8;
    }
    return rgba;
}

fn test_tint() {
    let rgba = palette_rgba();
    let p = model::tint_palette_from_rgba(rgba);
    check::eq(p.row_length, 64, "model palette row length");
    check::eq(p.rows, 4, "model palette rows");
    check::eq(model::colour(p, rgba, 2, 5), 0xff000578, "model palette colour");

    // TintedQuad + KeepTintIndex (the SceneBatcher half of that test is World's).
    var s = model::MeshSet { .. };
    s.positions.append([float3 { 0.0, 0.0, 0.0 }, float3 { 1.0, 0.0, 0.0 }, float3 { 1.0, 1.0, 0.0 }, float3 { 0.0, 1.0, 0.0 }]);
    s.normals.resize(4, float3_0);
    s.indices.append([0, 1, 2, 0, 2, 3]);
    s.colors.append([0, 0, 5, 255, 0, 0, 5, 255, 0, 0, 5, 255, 0, 0, 5, 255]);
    var pal = p;
    pal.first = s.palette_rgba.len;
    s.palette_rgba.append(rgba);
    s.palettes.push(pal);
    s.meshes.push(model::Mesh { vertex_count: 4, index_count: 6, color_first: 0, tint: 0, .. });
    let m = s.meshes[0];
    var index: u8[>..] = [];
    check::that(model::tint_index(s, m, index), "model tint index kept");
    check::eq(index.len, 4, "model tint index per vertex");
    check::eq(index[3], 5, "model tint index is the blue channel");
    check::eq(model::tint_rows(s, m), 4, "model tint rows");
    let c, ok = model::tint_colour(s, m, 3, 1);
    check::that(ok, "model tint colour found");
    check::eq(c, 0xff0005b4, "model tint colour row 3");
    var alpha: u8[>..] = [];
    check::that(!model::vertex_alpha(s, m, alpha), "model opaque mesh keeps no vertex alpha");
}

fn test_drawable() {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    fixtures::synthetic_drawable(sys, gfx);
    let r = carve::Res { sys: sys, gfx: gfx };

    var bufs: model::GfxBuffer[>..] = [];
    model::find_buffers(r, bufs);
    check::eq(bufs.len, 2, "model buffers found");
    if bufs.len == 2 {
        check::that(bufs[0].has_blob && !bufs[1].has_blob, "model vertex blob parses, index buffer has none");
        check::eq(bufs[0].blob.vertex_count, 4, "model blob vertex count");
        check::eq(bufs[0].blob.sections.len, 4, "model blob sections");
    }
    var geoms: model::Geometry[>..] = [];
    model::find_geometries(r, bufs, geoms);
    check::eq(geoms.len, 1, "model geometry found");

    var s = model::MeshSet { .. };
    check::eq(model::extract_meshes(r, s, null, 0x900, 7), 1, "model drawable mesh extracted");
    guard s.meshes.len == 1 else { return; }
    let m = s.meshes[0];
    check::eq(m.group, 7, "model mesh group");
    check::eq(m.vertex_count, 4, "model mesh vertices");
    check::eq(m.index_count, 6, "model mesh indices");
    check::eq(m.dropped, 1, "model degenerate triangle dropped");
    check::eq(m.flipped, 1, "model wrong-winding triangle flipped");
    check::eq(m.rebuilt_normals, 1, "model invalid normal rebuilt");
    check::that(m.has_normals, "model mesh has normals");
    check::eq(model::indices_of(s, m)[4], 2, "model flipped triangle order");
    check::that(abs(model::normals_of(s, m)[3].z - 1.0) < 1e-6, "model rebuilt normal faces +z");
    check::eq(m.uv_slots.len, 1, "model one uv set");
    check::eq(model::uv_of(s, m, 0)[2], float2 { 1.0, 1.0 }, "model uv decoded");
    check::eq(model::colors_of(s, m).len, 16, "model colours kept");
    check::eq(m.axis_order, [0, 1, 2], "model axis order");
    check::eq(m.texture, 0, "model embedded texture resolved");
    eq_text(m.texture_name, "test_tex", "model embedded texture name");
    check::eq(m.shader, 0x12345678, "model shader name");
    check::that(m.pass == model::MaterialPass.Opaque, "model opaque pass");
    if m.texture == 0 {
        let t = s.textures[0];
        check::eq(t.width, 16, "model texture width");
        check::eq(model::rgba_of(s, t)[0..4], [255 as u8, 0, 0, 255], "model texture texel");
    }

    var all = model::MeshSet { .. };
    check::eq(model::extract_meshes(r, all), 1, "model whole-resource mesh extracted");
    check::eq(model::extract_meshes(r, s, null, 0x904), 0, "model non-drawable offset yields nothing");
    check::eq(s.positions.len, 4, "model nothing left behind by a failed extract");

    var normals: float3[>..] = [];
    model::mesh_normals(s, m, normals);
    check::eq(normals.len, 4, "model mesh normals per vertex");
    check::that(normals[0].z > 0.99, "model mesh normals keep the given ones");

    var text: u8[>..] = [];
    model::describe_materials(r, null, text);
    let want = """
        shaders 1, embedded dictionary 0x600 (1 textures)
        shader 0 name 0x12345678 pass 0
          param 0xc8e8c282 code 0: embedded 'test_tex' dxgi 28 16x16
          param 0xdeadbeef code 4: value (0.5, -2.25, 0.3333, 0)

        """;
    eq_text(text, want, "model materials describe");

    test_glb(s);
    test_render(s);
}

// The elements of member `key` of `n`, if there is one.
fn each_of<F>(n: json::Node&, key: const u8[:]) {
    let m = json::member(n, key);
    if m { json::each(m) { F(it); }; }
}

fn test_glb(s: model::MeshSet&) {
    // Give the mesh a streamed hash so the material path runs.
    s.meshes[0].has_texture_hash = true;
    s.meshes[0].texture_hash = 0x0123456789abcdef;
    s.meshes[0].texture_cutout = true;
    let path = check::tmp("crabforge_model_test.glb");
    eq_text(model::write_glb(s, path), "", "model glb written");
    var file: u8[>..] = [];
    check::that(read_file(path, file), "model glb read back");
    check::eq(bytes::u32le(file, 0), 0x46546c67, "model glb magic");
    check::eq(bytes::u32le(file, 4), 2, "model glb version");
    check::eq(bytes::u32le(file, 8) as i64, file.len, "model glb total length");
    let json_len = bytes::u32le(file, 12) as i64;
    check::eq(bytes::u32le(file, 16), 0x4e4f534a, "model glb json chunk");
    check::eq(json_len % 4, 0, "model glb json padded");
    let bin_at = 20 + json_len;
    let bin_len = bytes::u32le(file, bin_at) as i64;
    check::eq(bytes::u32le(file, bin_at + 4), 0x004e4942, "model glb bin chunk");
    check::eq(bin_at + 8 + bin_len, file.len, "model glb bin fills the file");

    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, err = json::parse(trim(file[20..bin_at]), doc, decoded);
    eq_text(err, "", "model glb json parses");
    guard root else { return; }
    let gen, gen_ok = json::as_string(json::member(json::member(root, "asset"), "generator"));
    eq_text(gen, "CrabForge", "model glb generator");
    var buffer_bytes = -1;
    each_of(root, "buffers") { b => let v, ok = json::as_i64(json::member(b, "byteLength")); buffer_bytes = v; };
    check::that(bin_len - buffer_bytes >= 0 && bin_len - buffer_bytes < 4, "model glb buffer length is the bin chunk unpadded");
    var views = 0;
    var last_end = 0;
    each_of(root, "bufferViews") { v =>
        views++;
        let o, ook = json::as_i64(json::member(v, "byteOffset"));
        let l, lok = json::as_i64(json::member(v, "byteLength"));
        last_end = o + l;
    };
    check::eq(views, 5, "model glb views: position, normal, uv, index, png");
    check::eq(last_end, buffer_bytes, "model glb views end at the buffer end");
    var first_view_len = 0;
    var k = 0;
    each_of(root, "bufferViews") { v =>
        let l, lok = json::as_i64(json::member(v, "byteLength"));
        if k == 0 { first_view_len = l; }
        k++;
    };
    check::eq(first_view_len, 48, "model glb position view size");
    var mat_name: u8[>..] = [];
    var mode: u8[>..] = [];
    each_of(root, "materials") { mt =>
        let n, nok = json::as_string(json::member(mt, "name"));
        mat_name.append(n);
        let a, aok = json::as_string(json::member(mt, "alphaMode"));
        mode.append(a);
    };
    eq_text(mat_name, "0123456789abcdef", "model glb material name");
    eq_text(mode, "MASK", "model glb cutout material");
    let json_text = file[20..bin_at];
    check::that(find(json_text, "\"min\":[0,0,-1],\"max\":[1,0,-0]") >= 0, "model glb bounds in .NET float text");
}

fn test_render(s: const model::MeshSet&) {
    var px: u8[>..] = [];
    model::render(s, 64, 64, 0.0, 1.5707964, px);
    check::eq(px.len, 64 * 64 * 4, "model render size");
    check::eq(px[0..4], [30 as u8, 30, 34, 255], "model render background corner");
    let c = (32 * 64 + 32) * 4;
    check::that(px[c] > 100 && px[c + 1] < 60, "model render centre is the red texture");
}

fn put_txd(sys: u8[:], name: const u8[:]) {
    put64(sys, 0x20, sp(0x100));
    put16(sys, 0x28, 1);
    put64(sys, 0x30, sp(0x140));
    put16(sys, 0x38, 1);
    put16(sys, 0x3a, 1);
    put64(sys, 0x100, 0xabcdef);
    put64(sys, 0x140, sp(0x180));
    put64(sys, 0x198, gp(0));
    put64(sys, 0x1b0, sp(0x200));
    put16(sys, 0x1b8, 64);
    put16(sys, 0x1ba, 32);
    sys[0x1bf] = 71;
    for c, i in name { sys[0x208 + i] = c; }
}

fn test_texture_dictionary() {
    var sys = zeros(0x300);
    put_txd(sys, "my_textures");
    let name, count, ok = model::probe_texture_dictionary(sys);
    check::that(ok, "model txd probe accepts a dictionary");
    check::eq(count, 1, "model txd probe count");
    eq_text(name, "my_textures", "model txd probe name after the zero prefix");

    var plain = zeros(0x300);
    put_txd(plain, "a b");
    let n2, c2, ok2 = model::probe_texture_dictionary(plain);
    eq_text(n2, "txd_1tex", "model txd probe falls back for a name with spaces");

    put16(plain, 0x28, 2);
    let n3, c3, ok3 = model::probe_texture_dictionary(plain);
    check::that(!ok3, "model txd probe rejects mismatched counts");

    let r = carve::Res { sys: sys, gfx: sys[0..0] };
    var textures = dictionary<i64, model::EmbeddedTexture> {};
    model::read_texture_dictionary(r, textures);
    check::eq(textures.count, 0, "model txd without a graphics page reads no textures");
    var hashes: model::TexHash[>..] = [];
    model::texture_dictionary_hashes(r, hashes);
    check::eq(hashes.len, 1, "model txd hashes");
    if hashes.len == 1 { check::eq(hashes[0].hash, 0xabcdef, "model txd hash value"); }
}

fn test_number_text() {
    fn net(v: f32) -> u8[>..] { var o: u8[>..] = []; model::format_net_f32(o, v); return o; }
    eq_text(net(1.0), "1", "model .NET float 1");
    eq_text(net(-0.0), "-0", "model .NET float -0");
    eq_text(net(0.1), "0.1", "model .NET float 0.1");
    eq_text(net(1e-5), "1E-05", "model .NET float 1e-5");
    eq_text(net(0.0001), "0.0001", "model .NET float 0.0001");
    eq_text(net(123456789.0), "1.2345679E+08", "model .NET float big");
    eq_text(net(16777216.0), "16777216", "model .NET float 2^24");
    eq_text(net(3.4028235e38), "3.4028235E+38", "model .NET float max");
    eq_text(net(-4.371139e-08), "-4.371139E-08", "model .NET float tiny");
    fn dp(v: f32) -> u8[>..] { var o: u8[>..] = []; model::format_net_4dp(o, v); return o; }
    eq_text(dp(0.5), "0.5", "model 0.#### half");
    eq_text(dp(2.0), "2", "model 0.#### integer");
    eq_text(dp(-0.00001), "-0", "model 0.#### negative zero");
    eq_text(dp(1.23456), "1.2346", "model 0.#### rounds");
    eq_text(dp(0.99999), "1", "model 0.#### carries");
    eq_text(dp(99999.99), "99999.99", "model 0.#### keeps 7 digits");
}

fn test_bad_input() {
    // Hostile pages never abort: random-ish bytes everywhere.
    var sys = zeros(0x800);
    var gfx = zeros(0x400);
    var x: u32 = 0x9e3779b9;
    for &b in sys { x = x * 1664525 + 1013904223; b = (x >> 24) as! u8; }
    for &b in gfx { x = x * 1664525 + 1013904223; b = (x >> 24) as! u8; }
    for i in 16 { put64(sys, 0x18 + 0x40 * i, gp(x % 0x400)); put16(sys, 0xc + 0x40 * i, 4); put16(sys, 0xe + 0x40 * i, 8); }
    let r = carve::Res { sys: sys, gfx: gfx };
    var s = model::MeshSet { .. };
    model::extract_meshes(r, s);
    var text: u8[>..] = [];
    model::describe_materials(r, null, text);
    var kids: model::DictChild[>..] = [];
    model::drawable_dictionary(r, kids);
    let n, c, ok = model::probe_texture_dictionary(sys);
    var px: u8[>..] = [];
    model::render(s, 16, 16, 0.3, 0.2, px);
    check::that(true, "model hostile input survives");
}

let HASH_A: u64 = 0x1111222233334444;   // 32x32 RGBA8 in the ttpf fixture
let HASH_B: u64 = 0x5555666677778888;   // 16x16 BC1

fn test_catalog() {
    let dir = check::tmp("crabforge_model_catalog");
    make_dir(dir);
    let store = embed_file("data/ttpf_store.bin");
    check::that(write_file(str(dir, "/b.ttpf"), store), "model catalog fixture written");
    write_file(str(dir, "/A.ttpf"), store);
    write_file(str(dir, "/junk.ttpf"), "not a store");
    var c = model::TextureCatalog { .. };
    model::build_catalog(c, dir, 0);
    check::eq(c.stores.len, 2, "model catalog skips a broken store");
    check::eq(model::catalog_count(c), 5, "model catalog textures by hash");
    if c.stores.len == 2 { check::that(ends_with(model::store_path(c, c.stores[0]), "/A.ttpf"), "model catalog orders stores ignoring case"); }
    let a = model::catalog_find(c, HASH_A);
    check::that(a != null, "model catalog finds a hash");
    if a { check::eq(a.width, 32, "model catalog entry width"); }
    check::that(model::catalog_find(c, 42) == null, "model catalog misses an unknown hash");
    test_color_retry(c);

    var d = ttpf::DecodedTexture { .. };
    check::that(model::catalog_decode(c, HASH_A, d), "model catalog decodes");
    check::eq(d.width, 32, "model catalog decode width");
    check::eq(d.key, HASH_A, "model catalog decode key");
    check::eq(d.rgba.len, 32 * 32 * 4, "model catalog decode size");
    check::that(!model::catalog_decode(c, 42, d), "model catalog decode of a missing hash");
    check::that(!model::catalog_is_cutout(c, HASH_A), "model catalog opaque texture is no cutout");

    var chain = ttpf::MipChain { .. };
    check::that(model::catalog_mips(c, HASH_B, 0, chain) { fmt => true }, "model catalog native mips");
    check::that(chain.format == ttpf::TtpfFormat.Bc1, "model catalog native chain keeps BC1");
    check::that(model::catalog_mips(c, HASH_B, 0, chain) { fmt => false }, "model catalog rgba mips");
    check::that(chain.format == ttpf::TtpfFormat.Rgba8 && chain.level_ends.len == 1, "model catalog rgba chain is one level");

    // A BC1 texture keeps its blocks beside the same decoded pixels; RGBA8 has none.
    var plain = ttpf::DecodedTexture { .. };
    check::that(model::catalog_decode(c, HASH_B, plain), "model catalog decodes BC1");
    var kept = ttpf::DecodedTexture { .. };
    check::that(model::catalog_decode_blocks(c, HASH_B, kept, chain) && ttpf::level_count(chain) == 0,
                "model catalog keeps no blocks unless asked");
    c.keep_blocks = true;
    check::that(model::catalog_decode_blocks(c, HASH_B, kept, chain), "model catalog decodes BC1 with its blocks");
    check::that(kept.rgba == plain.rgba && kept.key == HASH_B, "model catalog blocks decode to the same pixels");
    check::that(chain.format == ttpf::TtpfFormat.Bc1 && ttpf::level_count(chain) > 0, "model catalog keeps the BC1 chain");
    var with_chain = model::MeshSet { .. };
    let t = model::push_texture(with_chain, kept, chain);
    let tex = with_chain.textures[t];
    check::that(model::rgba_of(with_chain, tex) == plain.rgba, "model set texture keeps its pixels before its chain");
    check::that(model::chain_of(with_chain, tex) == chain.data, "model set texture chain follows its pixels");
    check::that(model::catalog_decode_blocks(c, HASH_A, kept, chain) && ttpf::level_count(chain) == 0,
                "model catalog keeps no chain for RGBA8");
    c.keep_blocks = false;

    // The synthetic drawable with its base colour streamed instead of embedded.
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    fixtures::synthetic_drawable(sys, gfx);
    put64(sys, 0x800, sp(0xb00));
    put64(sys, 0xb10, 0x980);
    put64(sys, 0xb30, sp(0xb80));
    put64(sys, 0xb88, HASH_A);
    put32(sys, 0xb90, 6);
    // A tint palette parameter whose texture struct is the palette itself.
    sys[0x481] = 3;
    put32(sys, 0x498, model::TINT_PARAM);
    put32(sys, 0x49c, 16);
    put64(sys, 0x820, sp(0xb40));
    put64(sys, 0xb50, 0x980);
    put64(sys, 0xb58, gp(0x400));
    put64(sys, 0xb70, sp(0xba0));
    put16(sys, 0xb78, 66);
    put16(sys, 0xb7a, 1);
    sys[0xb7f] = 28;
    put64(sys, 0xba8, 0x77);
    put32(sys, 0xbb0, 6);
    let r = carve::Res { sys: sys, gfx: gfx };
    var s = model::MeshSet { .. };
    check::eq(model::extract_meshes(r, s, c), 1, "model streamed drawable extracted");
    var report: u8[>..] = [];
    model::describe_meshes(r, c, report);
    check::that(find(report, "  texture hash 1111222233334444 param 0xc8e8c282 32x32 mean rgba ") >= 0
                && find(report, " stored ") >= 0, str("model mesh report names the stored texture: ", report));
    guard s.meshes.len == 1 else { return; }
    let m = s.meshes[0];
    check::that(m.has_texture_hash && m.texture_hash == HASH_A, "model streamed texture hash");
    check::eq(m.hashes_count, 2, "model shader hashes");
    check::eq(m.tint, 0, "model tint palette found by key");
    check::eq(s.palettes.len, 1, "model one palette");
    check::eq(model::tint_rows(s, m), 1, "model palette of 64 + 2 texels has one row");
    let tc, tok = model::tint_colour(s, m, 0, 2);
    check::that(tok && tc == 0xff0000ff, "model tint colour from the palette");
    var vt: u8[>..] = [];
    check::that(model::vertex_tint(s, m, 0, vt) && vt.len == 16, "model vertex tint per vertex");
    check::that(m.texture >= 0, "model streamed texture decoded");
    if m.texture >= 0 {
        check::eq(s.textures[m.texture].key, HASH_A, "model streamed texture key");
        check::eq(s.textures[m.texture].width, 32, "model streamed texture width");
    }
    check::eq(m.params_count, 1, "model streamed texture params");
    let textures_before = s.textures.len;
    check::eq(model::extract_meshes(r, s, c, -1, 1), 1, "model second model extracted into the same set");
    check::eq(s.textures.len, textures_before, "model streamed texture shared across extractions");
    check::eq(s.meshes[1].texture, m.texture, "model second model reuses the texture index");

    let moved: float4x4 = [float4 { 1.0, 0.0, 0.0, 0.0 }, float4 { 0.0, 1.0, 0.0, 0.0 }, float4 { 0.0, 0.0, 1.0, 0.0 }, float4 { 5.0, 0.0, 2.0, 1.0 }];
    let insts: model::Instance[3] = [model::Instance { model: 0, transform: float4x4_identity },
                                     model::Instance { model: 0, transform: moved },
                                     model::Instance { model: 3, transform: moved }];
    let path = check::tmp("crabforge_model_scene.glb");
    eq_text(model::write_scene(s, insts, path), "", "model scene written");
    var file: u8[>..] = [];
    read_file(path, file);
    let text = file[20..20 + bytes::u32le(file, 12)];
    check::that(find(text, "\"nodes\":[0,1]}") >= 0, "model scene skips an instance of a missing model");
    check::that(find(text, "\"matrix\":[1,0,0,0,0,1,0,0,0,0,1,0,5,2,0,1]") >= 0, "model scene node matrix turned y-up");
    var empty = model::MeshSet { .. };
    eq_text(model::write_glb(empty, path), "Nothing to export: no mesh has geometry.", "model empty glb refused");
}

// One shader naming a streamed texture per parameter: names[k] -> hashes[k].
fn streamed_shader(names: const u32[:], hashes: const u64[:]) -> u8[>..] {
    var sys = zeros(0x540);
    let shader = 0x180;
    let parameters = 0x200;
    let slots = 0x280;
    put64(sys, 0x100, sp(shader));
    for c, i in "atem" { sys[shader + 4 + i] = c; }
    put64(sys, shader + 0x10, sp(slots));
    put64(sys, shader + 0x20, sp(parameters));
    sys[parameters + 1] = names.len as! u8;
    for k in names.len {
        put32(sys, parameters + 8 + 8 * k, names[k]);
        put32(sys, parameters + 12 + 8 * k, (4 * k) as u32);
        let texture = 0x300 + 0x40 * k;
        put64(sys, slots + 8 * k, sp(texture));
        put64(sys, texture + 0x10, 0x980);
        let reference = 0x400 + 0x40 * k;
        put64(sys, texture + 0x30, sp(reference));
        put64(sys, reference + 8, hashes[k]);
        put32(sys, reference + 0x10, 6);
    }
    return sys;
}

fn shader_material(sys: const u8[:], catalog: const model::TextureCatalog?, cache: model::TextureCache&) -> model::Material {
    let geoms: model::Geometry[1] = [model::Geometry { vertex_buffer: 0, index_buffer: 0, record_off: 0x1000 }];
    var s = model::MeshSet { .. };
    var out: model::Material[>..] = [];
    model::resolve_materials(carve::Res { sys: sys, gfx: "" }, geoms, catalog, -1, s, out, cache);
    return if out.len == 1 { out[0] } else { model::Material { .. } };
}

// C# MaterialFallbackTests: four declared colour slots, none in a catalog.
fn test_color_candidates() {
    let names: u32[4] = [0xc8e8c282, 0x346394ea, 0x0df47048, 0x8e0d63ee];
    let hashes: u64[4] = [0x1111111111111111, 0x2222222222222222, 0x3333333333333333, 0x4444444444444444];
    var cache = model::TextureCache { .. };
    let m = shader_material(streamed_shader(names, hashes), null, cache);
    check::eq(m.candidates_count, 4, "model every declared colour slot is a candidate");
    var in_order = m.candidates_count == 4;
    for k in min(m.candidates_count, 4) {
        let c = cache.candidates[m.candidates_first + k];
        in_order = in_order && c.has_hash && c.hash == hashes[k];
    }
    check::that(in_order, "model colour candidates in slot rank order");
    check::that(m.has_stream_hash && m.stream_hash == hashes[0], "model first candidate picked without a catalog");
    check::that(!m.fallback, "model diffuse pick is no fallback");
}

// A shader naming its diffuse, which the catalog lacks, beside an sRGB
// dirt map: the dirt map must not become the base colour (C# 0.10.0 took
// it). Without a named colour slot the sRGB guess still applies.
fn test_color_no_srgb_guess_beside_diffuse() {
    let diffuse: u64 = 0xd1ff;
    let dirt: u64 = 0xd127;
    var c = model::TextureCatalog { .. };
    c.textures.push(ttpf::TtpfTexture { hash: dirt, width: 64, height: 64, dxgi_format: 72, virt: 0, d0: 0, d1: 0, loc: 0 });
    c.map.insert(dirt, model::CatalogEntry { store: 0, texture: 0 });

    let named: u32[2] = [0xc8e8c282, 0x5eed0001];
    let hashes: u64[2] = [diffuse, dirt];
    var cache = model::TextureCache { .. };
    let m = shader_material(streamed_shader(named, hashes), c, cache);
    check::eq(m.candidates_count, 1, "model declared diffuse keeps only colour slot candidates");
    check::that(!m.has_stream_hash && m.texture < 0, "model missing diffuse is not replaced by a dirt map");

    let unnamed: u32[1] = [0x5eed0001];
    let only_dirt: u64[1] = [dirt];
    var cache2 = model::TextureCache { .. };
    let g = shader_material(streamed_shader(unnamed, only_dirt), c, cache2);
    check::that(g.has_stream_hash && g.stream_hash == dirt && g.fallback, "model sRGB guess when no colour slot is named");
}

// The mesh report of `crabforge meshes` on the synthetic drawable.
fn test_mesh_report() {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    fixtures::synthetic_drawable(sys, gfx);
    var text: u8[>..] = [];
    model::describe_meshes(carve::Res { sys: sys, gfx: gfx }, null, text);
    eq_text(text, str("meshes 1\n",
                      "mesh 0 shader 0x12345678 pass opaque vertices 4 triangles 2 (1 dropped)\n",
                      "  streams 1:0x26 2:0x21 3:0x42\n",
                      "  uv slot 3: u 0.000..1.000 v 0.000..1.000, uv area per m2 1.0000, smeared triangles 0/2\n",
                      "  colours r 255..255 (1) g 0..0 (1) b 0..0 (1) a 255..255 (1)\n",
                      "  texture embedded 'test_tex' 16x16 mean rgba 255 0 0 255\n"), "model mesh report");

    // v copies u: every triangle's uv collapses onto a line.
    for i in 4 { put32(gfx, 0xa0 + 8 * i + 4, bytes::u32le(gfx, 0xa0 + 8 * i)); }
    text.clear();
    model::describe_meshes(carve::Res { sys: sys, gfx: gfx }, null, text);
    check::that(find(text, "uv area per m2 0.0000, smeared triangles 2/2") >= 0, str("model mesh report sees smeared uvs: ", text));
}

let HASH_C: u64 = 0x0123456789abcdef;   // 16x16 RGBA8 inside the fixture's BCPack chunk: never decodes

// The diffuse slot names a texture that will not decode; the body slot's takes over.
fn test_color_retry(c: const model::TextureCatalog&) {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    fixtures::synthetic_drawable(sys, gfx);
    put64(sys, 0x800, sp(0xb00));
    put64(sys, 0xb10, 0x980);
    put64(sys, 0xb30, sp(0xb80));
    put64(sys, 0xb88, HASH_C);
    put32(sys, 0xb90, 6);
    put32(sys, 0x490, 0x346394ea);          // BodyTex, code 4: slot 0x808
    put64(sys, 0x808, sp(0xb40));
    put64(sys, 0xb50, 0x980);
    put64(sys, 0xb70, sp(0xba0));
    put64(sys, 0xba8, HASH_A);
    put32(sys, 0xbb0, 6);
    let r = carve::Res { sys: sys, gfx: gfx };
    var s = model::MeshSet { .. };
    check::eq(model::extract_meshes(r, s, c), 1, "model retry drawable extracted");
    guard s.meshes.len == 1 else { return; }
    let m = s.meshes[0];
    check::that(m.texture >= 0 && s.textures[m.texture].key == HASH_A, "model undecodable diffuse falls back to the body texture");
    check::that(m.has_texture_hash && m.texture_hash == HASH_A, "model retry records the texture it took");
    check::that(m.texture_fallback, "model retried texture marked as fallback");

    var plain = model::MeshSet { .. };
    model::extract_meshes(r, plain);
    check::that(plain.meshes.len == 1 && plain.meshes[0].texture_hash == HASH_C && !plain.meshes[0].texture_fallback,
                "model no retry without a catalog");
}

// Random damage to the synthetic drawable: nothing may abort.
fn test_fuzz() {
    var x: u32 = 12345;
    fn next() -> u32 { x = x * 1664525 + 1013904223; return x; }
    var runs = 0;
    for round in 300 {
        var sys: u8[>..] = [];
        var gfx: u8[>..] = [];
        fixtures::synthetic_drawable(sys, gfx);
        for k in 1 + round % 12 {
            let at = (next() % (sys.len as u32)) as i64;
            sys[at] = (next() >> 24) as! u8;
            let g = (next() % (gfx.len as u32)) as i64;
            gfx[g] = (next() >> 24) as! u8;
        }
        let cut = if round % 5 == 0 { (next() % (gfx.len as u32)) as i64 } else { gfx.len };
        let r = carve::Res { sys: sys, gfx: gfx[..cut] };
        var s = model::MeshSet { .. };
        model::extract_meshes(r, s, null, if round % 2 == 0 { 0x900 } else { -1 });
        var text: u8[>..] = [];
        model::describe_materials(r, null, text);
        var px: u8[>..] = [];
        model::render(s, 24, 24, 0.5, 0.25, px);
        var normals: float3[>..] = [];
        for &m in s.meshes { model::mesh_normals(s, m, normals); }
        model::write_glb(s, check::tmp("crabforge_model_fuzz.glb"));
        runs++;
    }
    check::eq(runs, 300, "model damaged drawables never abort");
}

// A swizzled BC1 texture embedded in a drawable keeps its three mips beside
// the same pixels when asked, and none when not.
fn test_embedded_blocks() {
    let l, laid = ttpf::create(ttpf::Swizzle.S4K, 4, 4, 3, 8);
    check::that(laid, "embedded BC1 layout");
    var gfx: u8[>..] = [];
    for i in l.total as i64 { gfx.push((i * 37 + (i >> 3)) as! u8); }
    let sys: u8[0] = [];
    let r = carve::Res { sys: sys, gfx: gfx };
    let e = model::EmbeddedTexture { name: "", dxgi: 71, width: 16, height: 16, gfx_off: 0, gfx_len: gfx.len,
                                     swizzled: true, mips: 3 };
    var plain: u8[>..] = [];
    let w, h, mip, ok = model::decode_embedded(r, e, 0, plain);
    check::that(ok && w == 16 && h == 16 && mip == 0, "embedded BC1 decodes");
    var px: u8[>..] = [];
    var chain = ttpf::MipChain { .. };
    model::decode_embedded_blocks(r, e, 0, false, px, chain);
    check::that(px == plain && ttpf::level_count(chain) == 0, "embedded BC1 keeps no blocks unless asked");
    px.clear();
    model::decode_embedded_blocks(r, e, 0, true, px, chain);
    check::that(px == plain, "embedded BC1 with blocks decodes the same");
    check::that(chain.format == ttpf::TtpfFormat.Bc1 && ttpf::level_count(chain) == 3 && chain.data.len == (16 + 4 + 1) * 8,
                "embedded BC1 keeps its three levels");
    var again: u8[>..] = [];
    ttpf::to_rgba(ttpf::TtpfFormat.Bc1, ttpf::level(chain, 0), 16, 16, again);
    check::that(again == plain, "embedded BC1 chain level 0 is the decoded image");
}

fn ::test_model() {
    model_test::test_lod_format();
    model_test::test_tint();
    model_test::test_drawable();
    model_test::test_texture_dictionary();
    model_test::test_number_text();
    model_test::test_bad_input();
    model_test::test_catalog();
    model_test::test_embedded_blocks();
    model_test::test_color_candidates();
    model_test::test_big_meshlets();
    model_test::test_color_no_srgb_guess_beside_diffuse();
    model_test::test_mesh_report();
    model_test::test_fuzz();
}
