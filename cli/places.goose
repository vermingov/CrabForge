// Interiors and map blocks: show, export, export-area.

import std;
import os;
import math;
import dictionary;
import core.fsutil;
import core.carve.resource;
import core.index.game_index;
import core.index.cache;
import core.index.model_lookup;
import core.model.mesh;
import core.model.texture_catalog;
import core.model.gltf_export;
import core.world.map_placement;
import core.world.scene_export;
import cli.text;
import cli.index_view;
namespace cli;

struct Group { archetype: u32, count: i64 }

// False when the resource is no placement, so `show` goes on as for any other entry.
fn show_place(ix: index::Index&, e: index::Entry, r: carve::Res) -> bool {
    var mp = world::MapPlacement { .. };
    if !world::parse_placement(r, mp) { return false; }
    var ml = index::ModelLookup { .. };
    index::build_model_lookup(ml, ix);
    var groups: Group[>..] = [];
    var at = dictionary<u32, i64> {};
    for x in mp.entities {
        let k = at.get_or_insert(x.archetype, groups.len);
        if k == groups.len { groups.push(Group { archetype: x.archetype, count: 0 }); }
        groups[k].count += 1;
    }
    var found = 0;
    for g in groups { if ml.models.contains(g.archetype) { found++; } }
    print(if world::is_interior(mp) { "Interior" } else { "Map block" }, ": ", n0(mp.entities.len), " objects, ",
          n0(groups.len), " models (", n0(found), " found), ", mp.rooms.len, " rooms, ", mp.portal_count,
          " portals, ", mp.entity_sets.len, " entity sets");
    if index::has_bounds(e) {
        print("Centre (", f(e.bounds.x, 1), ", ", f(e.bounds.y, 1), ", ", f(e.bounds.z, 1), "), radius ",
              f(e.bounds.w, 0), " m");
    }
    stable_sort(groups) { a, b => a.count > b.count };
    for g in groups[..min(groups.len, 15)] {
        var line: u8[>..] = [];
        line.append("  ");
        rcol(line, str(g.count), 5);
        line.append(" x ");
        let m = ml.models.get(g.archetype);
        if m { index::model_ref_name(line, ix, m); } else { format(line, "0x", hex(g.archetype, 8)); }
        print(line);
    }
    return true;
}

fn model_count(s: model::MeshSet&) -> i64 {
    var n = 0;
    for m in s.meshes { n = max(n, m.group + 1); }
    return n;
}

// The placement as one .glb at `stem`.glb; false when it is no placement.
fn export_place(root: const u8[:], ix: index::Index&, ml: index::ModelLookup&, r: carve::Res, stem: const u8[:], catalog: model::TextureCatalog&) -> Written, bool {
    var mp = world::MapPlacement { .. };
    if !world::parse_placement(r, mp) { return Written { .. }, false; }
    var entities: world::MapEntity[>..] = [];
    for x in mp.entities {
        if world::is_interior(mp) || !index::is_lod_parent(ml, ix, x) { entities.push(x); }
    }
    var set = model::MeshSet { .. };
    var instances: model::Instance[>..] = [];
    world::collect_scene(set, instances, entities, ml, ix, root, catalog);
    if instances.len == 0 { return Written { .. }, true; }
    let glb = str(stem, ".glb");
    let err = model::write_scene(set, instances, glb);
    return if err.len > 0 { failure(err) } else { written(glb) }, true;
}

fn distance2(ax: f32, ay: f32, bx: f32, by: f32) -> f32 {
    let dx = ax - bx;
    let dy = ay - by;
    return sqrt(dx * dx + dy * dy);
}

fn cmd_export_area(root: const u8[:], place_name: const u8[:], radius: f32, output: const u8[:]) -> i32 {
    var ix = index::Index { .. };
    load(ix, root);
    var place = -1;
    for e, i in ix.entries {
        if e.tag == "mp" && eq_ci(index::name(ix, e), place_name) { place = i; break; }
    }
    if place < 0 || !index::has_bounds(ix.entries[place]) {
        err_line(str("'", place_name, "' is not an indexed map block. Try 'crabforge list ", root, " MapPlacements'."));
        return 1;
    }
    var ml = index::ModelLookup { .. };
    index::build_model_lookup(ml, ix);
    let c = ix.entries[place].bounds;
    var entities: world::MapEntity[>..] = [];
    var blocks = 0;
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    for b in ix.entries {
        if b.tag != "mp" || !index::has_bounds(b) || b.bounds.w > 1500.0 { continue; }
        if distance2(b.bounds.x, b.bounds.y, c.x, c.y) > radius + b.bounds.w { continue; }
        blocks++;
        if !carve::load(archive_file(ix, root, b), index::streams_of(ix, b), sys, gfx, false) { continue; }
        var mp = world::MapPlacement { .. };
        if !world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp) { continue; }
        for x in mp.entities {
            if distance2(x.position.x, x.position.y, c.x, c.y) <= radius && !index::is_lod_parent(ml, ix, x) {
                entities.push(x);
            }
        }
    }
    var r: u8[>..] = [];
    model::format_net_f32(r, radius);
    print(blocks, " blocks, ", n0(entities.len), " objects within ", r, " m");
    var catalog = model::TextureCatalog { .. };
    model::build_catalog(catalog, root, 512);
    var set = model::MeshSet { .. };
    var instances: model::Instance[>..] = [];
    let missing = world::collect_scene(set, instances, entities, ml, ix, root, catalog);
    index::make_dirs(output);
    var glb: u8[>..] = [];
    fsutil::join(glb, output, str(index::name(ix, ix.entries[place]), "_", f(radius, 0), "m.glb"));
    let err = model::write_scene(set, instances, glb);
    if err.len > 0 { err_line(err); return 1; }
    print(n0(model_count(set)), " models, ", n0(instances.len), " objects (", n0(missing), " models missing) -> ", glb);
    return 0;
}

// One entity near a place, for `entities`: its block and what it is.
struct NearEntity { e: world::MapEntity, row: i64 }

fn level_text(l: world::LodLevel) -> const u8[:] {
    match l { Hd => "hd", Lod => "lod", Slod1 => "slod1", Slod2 => "slod2", Slod3 => "slod3", OrphanHd => "orphan-hd",
              Slod4 => "slod4", Unknown => "unknown" }
}

// Every entity within `radius` of a map block's centre, one row each, with
// what World does with it (drawn as HD, or a LOD parent drawn only far
// away) and a mark on copies of the same model at the same spot. For
// telling why buildings stand inside each other: a copy, a LOD shell next
// to its building, or two versions of one place.
fn cmd_entities(root: const u8[:], place_name: const u8[:], radius: f32) -> i32 {
    var ix = index::Index { .. };
    load(ix, root);
    var place = -1;
    for e, i in ix.entries {
        if e.tag == "mp" && eq_ci(index::name(ix, e), place_name) { place = i; break; }
    }
    if place < 0 || !index::has_bounds(ix.entries[place]) {
        err_line(str("'", place_name, "' is not an indexed map block. Try 'crabforge list ", root, " MapPlacements'."));
        return 1;
    }
    var ml = index::ModelLookup { .. };
    index::build_model_lookup(ml, ix);
    let c = ix.entries[place].bounds;
    var near: NearEntity[>..] = [];
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    for b, k in ix.entries {
        if b.tag != "mp" || !index::has_bounds(b) { continue; }
        if distance2(b.bounds.x, b.bounds.y, c.x, c.y) > radius + b.bounds.w { continue; }
        if !carve::load(archive_file(ix, root, b), index::streams_of(ix, b), sys, gfx, false) { continue; }
        var mp = world::MapPlacement { .. };
        if !world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp) { continue; }
        for x in mp.entities {
            if distance2(x.position.x, x.position.y, c.x, c.y) <= radius { near.push(NearEntity { e: x, row: k }); }
        }
    }
    print(n0(near.len), " entities within ", f(radius, 0), " m of ", index::name(ix, ix.entries[place]));
    for n, i in near {
        var line: u8[>..] = [];
        let m = ml.models.get(n.e.archetype);
        if m { index::model_ref_name(line, ix, m); } else { line.append("0x"); format_uint(line, n.e.archetype, 16, 8, '0'); }
        let p = n.e.position;
        format(line, "  at ", f(p.x, 1), " ", f(p.y, 1), " ", f(p.z, 1), "  level ", level_text(n.e.level));
        line.append(if index::is_lod_parent(ml, ix, n.e) { "  lod-parent" } else { "  drawn-hd" });
        format(line, "  lod ", f(index::lod_distance(ml, n.e), 0), "  block ", index::name(ix, ix.entries[n.row]));
        for o in near[..i] {
            let d = o.e.position - p;
            if o.e.archetype == n.e.archetype && d.x * d.x + d.y * d.y + d.z * d.z < 0.25 {
                format(line, "  COPY of the one in ", index::name(ix, ix.entries[o.row]));
                break;
            }
        }
        print(line);
    }
    return 0;
}
