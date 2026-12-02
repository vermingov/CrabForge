// A character's pieces loaded into one MeshSet (group = piece index), with
// the textures the game streams separately filled in: the face preset's
// albedo on the head, a skin tone sampled from it on bare skin, and a grey
// shade from each garment's material mask.

import std;
import dictionary;
import core.fsutil;
import core.carve.carver;
import core.carve.resource;
import core.ttpf.decoder;
import core.model.mesh;
import core.model.drawable;
import core.model.texture_catalog;
import core.world.scene;
import core.index.game_index;
import core.peds.ped_library;
import core.peds.face_presets;
namespace peds;

let MATERIAL_MASK_PARAM: u32 = 0x739e3d0d;
let SKIN_KEY: u64 = 0x534b494e00000000;
let CLOTH_KEY: u64 = 0x434c4f5400000000;
let SKIN_TEXELS = 4;
let CLOTH_FLOOR = 48;
let CLOTH_RANGE: f32 = 0.62;
let ROOT_EXTENT: f32 = 0.12;
let ROOT_HEIGHT: f32 = -0.85;

fn push_texture(set: model::MeshSet&, width: u32, height: u32, key: u64, rgba: const u8[:]) -> i64 {
    set.textures.push(model::Texture { width: width, height: height, mip: 0, key: key, first: set.pixels.len, bytes: rgba.len });
    set.pixels.append(rgba);
    return set.textures.len - 1;
}

fn decode_into(set: model::MeshSet&, catalog: model::TextureCatalog&, hash: u64) -> i64 {
    var d = ttpf::DecodedTexture { .. };
    var chain = ttpf::MipChain { .. };
    if !model::catalog_decode_blocks(catalog, hash, d, chain) { return -1; }
    return model::push_texture(set, d, chain);
}

fn median(v: u8[>..]&) -> u8 {
    if v.len == 0 { return 160; }
    sort(v);
    return v[v.len / 2];
}

// The median colour of the face's cheeks and nose, as a tiny texture.
fn skin_tone(rgba: const u8[:], width: u32, height: u32, key: u64, out: u8[>..]&) {
    let w = width as i64;
    let h = height as i64;
    var r: u8[>..] = [];
    var g: u8[>..] = [];
    var b: u8[>..] = [];
    for y in h * 2 / 10..h * 4 / 10 {
        for x in w * 3 / 10..w * 7 / 10 {
            let o = 4 * (y * w + x);
            if o + 3 >= rgba.len { continue; }
            r.push(rgba[o]);
            g.push(rgba[o + 1]);
            b.push(rgba[o + 2]);
        }
    }
    let mr = median(r);
    let mg = median(g);
    let mb = median(b);
    for k in SKIN_TEXELS * SKIN_TEXELS { out.push(mr); out.push(mg); out.push(mb); out.push(255); }
}

// A grey shade from the mask's green channel.
fn cloth(mask: const u8[:], out: u8[>..]&) {
    let start = out.len;
    push_n(out, 0, mask.len);
    var o = 0;
    while o + 3 < mask.len {
        let v = clamp(CLOTH_FLOOR + mask[o + 1] * CLOTH_RANGE, 0.0, 255.0) as! u8;   // truncates, as C#'s (byte) cast does
        out[start + o] = v;
        out[start + o + 1] = v;
        out[start + o + 2] = v;
        out[start + o + 3] = 255;
        o += 4;
    }
}

// Clothing that collapsed into a tiny lump below the root bone: a garment
// the skeleton hides.
fn at_root(set: model::MeshSet&, first: i64) -> bool {
    var lo = float3 { 3.4028235e38, 3.4028235e38, 3.4028235e38 };
    var hi = float3 { -3.4028235e38, -3.4028235e38, -3.4028235e38 };
    var any = false;
    for m in set.meshes[first..] {
        for p in model::positions_of(set, m) {
            any = true;
            lo = float3 { min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z) };
            hi = float3 { max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z) };
        }
    }
    if !any { return false; }
    let extent = max(hi.x - lo.x, max(hi.y - lo.y, hi.z - lo.z));
    return extent < ROOT_EXTENT && (lo.z + hi.z) * 0.5 < ROOT_HEIGHT && abs(lo.x + hi.x) * 0.5 < ROOT_EXTENT;
}

fn apply(m: model::Mesh&, texture: i64, key: u64) {
    m.texture = texture;
    m.has_texture_hash = true;
    m.texture_hash = key;
    m.texture_cutout = false;
    m.texture_fallback = false;
}

fn mask_param(set: model::MeshSet&, m: model::Mesh) -> u64 {
    for p in model::params_of(set, m) { if p.param == MATERIAL_MASK_PARAM { return p.hash; } }
    return 0;
}

// C# PedAssembler.Assemble: replaces `set` with the character's meshes and
// `source` with the head that lent the face (empty for none).
fn assemble_ped(set: model::MeshSet&, lib: PedLibrary&, c: PedCharacter, ix: index::Index&, game_root: const u8[:],
                catalog: model::TextureCatalog&, faces: FacePresets&, source: u8[>..]&) {
    world::clear_set(set);
    source.clear();
    var path: u8[>..] = [];
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    let pieces = pieces_of(lib, c);
    for piece, i in pieces {
        let e = ix.entries[piece.entry];
        path.clear();
        fsutil::join(path, game_root, index::archive_path(ix, e));
        if !carve::load(path, index::streams_of(ix, e), sys, gfx, true) { continue; }
        let mark = world::set_mark(set);
        model::extract_meshes(carve::Res { sys: sys, gfx: gfx }, set, catalog, -1, i);
        if piece.slot == PedSlot.Clothing && at_root(set, mark.meshes) { world::set_rollback(set, mark); }
    }

    var face = FaceTextures { albedo: 0, normal: 0 };
    var has_face = false;
    let head, has_head = head_of(lib, c);
    if has_head { face, has_face = face_for(faces, index::name(ix, ix.entries[head.entry]), source); }
    let face_texture = if has_face { decode_into(set, catalog, face.albedo) } else { -1 };
    let face_normal = if has_face && face.normal != 0 { decode_into(set, catalog, face.normal) } else { -1 };
    var skin = -1;
    if face_texture >= 0 {
        let t = set.textures[face_texture];
        var rgba: u8[>..] = [];
        skin_tone(model::rgba_of(set, t), t.width, t.height, t.key, rgba);
        skin = push_texture(set, SKIN_TEXELS, SKIN_TEXELS, SKIN_KEY ^ t.key, rgba);
    }

    var shades = dictionary<u64, i64> {};
    for &m in set.meshes {
        if m.texture >= 0 { continue; }
        let slot = pieces[m.group].slot;
        if slot == PedSlot.Head && face_texture >= 0 {
            apply(m, face_texture, face.albedo);
            if face_normal >= 0 { m.normal_map = face_normal; }
        } else if slot == PedSlot.Skin && skin >= 0 {
            apply(m, skin, SKIN_KEY ^ face.albedo);
        } else {
            let mask = mask_param(set, m);
            if mask == 0 { continue; }
            let known = shades.get(mask);
            var shade = -1;
            if known {
                shade = known;
            } else {
                var d = ttpf::DecodedTexture { .. };
                if model::catalog_decode(catalog, mask, d) {
                    var rgba: u8[>..] = [];
                    cloth(d.rgba, rgba);
                    shade = push_texture(set, d.width, d.height, CLOTH_KEY ^ mask, rgba);
                }
                shades.insert(mask, shade);
            }
            if shade >= 0 { apply(m, shade, CLOTH_KEY ^ mask); }
        }
    }
}

fn textured(set: model::MeshSet&) -> i64 {
    var n = 0;
    for m in set.meshes { if m.texture >= 0 { n++; } }
    return n;
}
