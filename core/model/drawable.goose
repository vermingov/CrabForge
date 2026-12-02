// A drawable's (or fragment's) meshes with their materials, decoded into a
// MeshSet.

import std;
import dictionary;
import core.carve.resource;
import core.ttpf.decoder;
import core.imaging.alpha_analysis;
import core.model.mesh_blob;
import core.model.geometry;
import core.model.mesh;
import core.model.drawable_tree;
import core.model.tint_palette;
import core.model.materials;
import core.model.texture_catalog;
namespace model;

// A streamed texture decoded into the set once per hash; -1 when missing.
fn catalog_texture(c: const TextureCatalog&, s: MeshSet&, hash: u64) -> i64 {
    let known = s.streamed.get(hash);
    if known { return known; }
    var index = -1;
    var d = ttpf::DecodedTexture { .. };
    if catalog_decode(c, hash, d) {
        s.textures.push(Texture { width: d.width, height: d.height, mip: d.mip, key: d.key, first: s.pixels.len, bytes: d.rgba.len });
        s.pixels.append(d.rgba);
        index = s.textures.len - 1;
    }
    s.streamed.insert(hash, index);
    return index;
}

// C#'s second chance for a mesh left without a colour texture (its pick
// missing, undecodable or the magenta placeholder): the first candidate,
// in rank order, that decodes to something else.
fn retry_candidates(r: carve::Res, c: const TextureCatalog&, cache: TextureCache&, s: MeshSet&, m: Mesh&, mat: const Material&) {
    for k in mat.candidates_first..mat.candidates_first + mat.candidates_count {
        let cand = cache.candidates[k];
        let t = if cand.has_hash { catalog_texture(c, s, cand.hash) } else { embedded_texture(r, cache, s, cand.embedded) };
        if t < 0 || imaging::is_magenta_placeholder(rgba_of(s, s.textures[t])) { continue; }
        let changed = cand.has_hash != m.has_texture_hash || cand.hash != m.texture_hash;
        m.texture = t;
        m.texture_cutout = is_cutout(m.pass, rgba_of(s, s.textures[t]));
        m.has_texture_hash = cand.has_hash;
        m.texture_hash = cand.hash;
        m.texture_name = "";
        let e = cache.embedded.get(cand.embedded);
        if !cand.has_hash && e { m.texture_name = e.name; }
        if changed { m.texture_fallback = true; }
        return;
    }
}

// Moves a mesh decoded into `from` onto the end of `s`, rebasing its ranges.
fn commit(s: MeshSet&, from: const MeshSet&, m: Mesh&) {
    m.first_vertex = s.positions.len;
    s.positions.append(from.positions);
    s.normals.append(from.normals);
    m.first_index = s.indices.len;
    s.indices.append(from.indices);
    for &f in m.uv_first { f += s.uvs.len; }
    s.uvs.append(from.uvs);
    if m.color_first >= 0 { m.color_first = s.colors.len; }
    s.colors.append(from.colors);
}

fn apply_material(m: Mesh&, mat: const Material&) {
    m.hashes_first = mat.hashes_first;
    m.hashes_count = mat.hashes_count;
    m.has_texture_hash = mat.has_stream_hash;
    m.texture_hash = mat.stream_hash;
    m.texture_name = mat.embedded_name;
    m.texture = mat.texture;
    m.texture_cutout = mat.cutout;
    m.pass = mat.pass;
    m.normal_map = mat.normal;
    m.has_normal_hash = mat.has_normal_hash;
    m.normal_hash = mat.normal_hash;
    m.has_terrain_material = mat.has_terrain;
    m.terrain_mask_hash = mat.terrain_mask;
    m.terrain_layer_hashes = mat.terrain_layers;
    m.shader = mat.shader;
    m.texture_fallback = mat.fallback;
    m.params_first = mat.params_first;
    m.params_count = mat.params_count;
}

// Streamed textures, terrain layers and the engine's magenta placeholder.
// False when the mesh is a placeholder decal and should be dropped.
fn finish_textures(c: const TextureCatalog&, s: MeshSet&, m: Mesh&) -> bool {
    if m.texture < 0 && m.has_texture_hash {
        let t = catalog_texture(c, s, m.texture_hash);
        if t >= 0 {
            m.texture = t;
            m.texture_cutout = is_cutout(m.pass, rgba_of(s, s.textures[t]));
        }
    }
    if m.normal_map < 0 && m.has_normal_hash { m.normal_map = catalog_texture(c, s, m.normal_hash); }
    if m.has_terrain_material {
        let mask = catalog_texture(c, s, m.terrain_mask_hash);
        if mask >= 0 {
            var layers: i64[..4] = [];
            var any = false;
            for h in m.terrain_layer_hashes {
                let t = catalog_texture(c, s, h);
                layers.push(t);
                any = any || t >= 0;
            }
            if any {
                m.has_terrain = true;
                m.terrain_mask = mask;
                m.terrain_layers = layers;
                m.terrain_uv = position(m.uv_slots, 4);
                if m.terrain_uv < 0 && m.uv_slots.len > 1 { m.terrain_uv = 1; }
            }
        }
    }
    if m.texture >= 0 && imaging::is_magenta_placeholder(rgba_of(s, s.textures[m.texture])) {
        if m.pass == MaterialPass.Decal { return false; }
        m.texture = -1;
        m.texture_cutout = false;
    }
    return true;
}

// C# Drawable.ExtractMeshes: appends the resource's meshes to `s`, tagged
// with `group`. With `drawable` (a drawable struct offset) only its high
// LOD's geometries are taken, with its own shader group. Returns how many
// meshes were added.
fn extract_meshes(r: carve::Res, s: MeshSet&, catalog: const TextureCatalog? = null, drawable: i64 = -1, group: i64 = 0) -> i64 {
    var bufs: GfxBuffer[>..] = [];
    find_buffers(r, bufs);
    var all: Geometry[>..] = [];
    find_geometries(r, bufs, all);
    var geoms: Geometry[>..] = [];
    var sg = -1;
    if drawable >= 0 {
        var allowed = dictionary<i64, bool> {};
        geometry_structs(r, drawable, allowed);
        for g in all { if allowed.contains(g.record_off - 8) { geoms.push(g); } }
        sg = shader_group(r, drawable);
    } else {
        geoms.append(all);
    }

    var materials: Material[>..] = [];
    var cache = TextureCache { .. };
    resolve_materials(r, geoms, catalog, sg, s, materials, cache);

    var palettes = dictionary<u64, PaletteRef> {};
    var scanned = false;
    var palette_index = dictionary<u64, i64> {};
    let before = s.meshes.len;
    // Each mesh decodes into scratch first: `s` cannot shrink while `r` may view it.
    var scratch = MeshSet { .. };

    for g, gi in geoms {
        let vb = bufs[g.vertex_buffer];
        if !vb.has_blob { continue; }
        scratch.positions.clear();
        scratch.normals.clear();
        scratch.uvs.clear();
        scratch.colors.clear();
        scratch.indices.clear();
        var m = Mesh { group: group, .. };
        decode_mesh(buffer_span(r.gfx, vb), vb.blob, buffer_span(r.gfx, bufs[g.index_buffer]), scratch, m);
        if m.vertex_count == 0 || m.index_count == 0 { continue; }

        let mat = materials[gi];
        apply_material(m, mat);
        if mat.has_tint_key {
            if !scanned { scan_tint_palettes(r, palettes); scanned = true; }
            let known = palette_index.get(mat.tint_key);
            if known {
                m.tint = known;
            } else {
                let at = palettes.get(mat.tint_key);
                m.tint = if at { add_palette(s, r, at) } else { -1 };
                palette_index.insert(mat.tint_key, m.tint);
            }
        }
        if catalog {
            if !finish_textures(catalog, s, m) { continue; }
            if m.texture < 0 { retry_candidates(r, catalog, cache, s, m, mat); }
        }
        commit(s, scratch, m);
        s.meshes.push(m);
    }
    return s.meshes.len - before;
}
