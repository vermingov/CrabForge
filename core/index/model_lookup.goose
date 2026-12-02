// Which index entry holds the model an archetype hash names (a drawable
// dictionary child, a drawable or a fragment), and every archetype
// definition by name.

import std;
import dictionary;
import core.hashing.joaat;
import core.world.map_placement;
import core.world.archetype_defs;
import core.index.game_index;
namespace index;

// Row `entry` of the index; with `has_drawable`, child `drawable` (a
// system-page offset) of that drawable dictionary.
struct ModelRef { entry: i64, drawable: i32 = 0, has_drawable: bool = false }

root struct ModelLookup {
    models: dictionary<u32, ModelRef> = dictionary<u32, ModelRef> {},
    archetypes: dictionary<u32, world::ArchetypeDef> = dictionary<u32, world::ArchetypeDef> {},
}

// The first claim to a hash wins: dictionary children, then drawables
// without children, then fragments, each in index order.
fn build_model_lookup(ml: ModelLookup&, ix: Index&) {
    ml.models.clear();
    ml.archetypes.clear();
    var models = 0;
    for e in ix.entries { if e.tag == "dr" || e.tag == "ft" { models++; } }
    ml.models.reserve(ix.children.len + models);
    ml.archetypes.reserve(ix.archetypes.len);
    for e, i in ix.entries {
        for c in children_of(ix, e) { ml.models.get_or_insert(c.hash, ModelRef { entry: i, drawable: c.drawable, has_drawable: true }); }
        for d in archetypes_of(ix, e) { ml.archetypes.get_or_insert(d.name, d); }
    }
    for e, i in ix.entries {
        if e.tag == "dr" && e.child_count == 0 { ml.models.get_or_insert(name_hash(name(ix, e)), ModelRef { entry: i, .. }); }
    }
    for e, i in ix.entries {
        if e.tag == "ft" { ml.models.get_or_insert(name_hash(name(ix, e)), ModelRef { entry: i, .. }); }
    }
}

// hashing::joaat, byte by byte for the ASCII every index name is.
fn name_hash(text: const u8[:]) -> u32 {
    var h: u32 = 0;
    for c in text {
        if c >= 0x80 { return hashing::joaat(text); }
        h += if c >= 'A' && c <= 'Z' { c + 32 } else { c };
        h += h << 10;
        h ^= h >> 6;
    }
    h += h << 3;
    h ^= h >> 11;
    h += h << 15;
    return h;
}

// "name", or "name:<drawable in hex>" for a dictionary child.
fn model_ref_name(out: u8[>..]&, ix: Index&, r: ModelRef) {
    out.append(name(ix, ix.entries[r.entry]));
    if r.has_drawable {
        out.push(':');
        format_uint(out, r.drawable as! u32, 16);
    }
}

fn lod_distance(ml: ModelLookup&, e: world::MapEntity) -> f32 {
    if e.lod_distance > 0.0 { return e.lod_distance; }
    let d = ml.archetypes.get(e.archetype);
    if d && d.lod_distance > 0.0 { return d.lod_distance; }
    return 0.0;
}

fn is_lod_name(text: const u8[:]) -> bool {
    var lo: u8[>..] = [];
    lo.append(text);
    to_lower(lo);
    return find(lo, "_lod") >= 0 || find(lo, "slod") >= 0 || starts_with(lo, "lod_");
}

// A dictionary child's ":<hex>" suffix cannot add "_lod", "slod" or a
// "lod_" prefix, so the entry name alone decides.
fn is_lod_parent(ml: ModelLookup&, ix: Index&, e: world::MapEntity) -> bool {
    if world::has_lod_level(e) { return world::is_lod(e); }
    if e.child_lod_distance > 0.0 { return true; }
    let m = ml.models.get(e.archetype);
    if m { return is_lod_name(name(ix, ix.entries[m.entry])); }
    return false;
}

// The entities a block shows on its own: only its finest detail level, so
// an HD building and the LOD shell standing in for it are not both drawn.
// A LOD-only block keeps its finest LODs. (The C# preview drew them all.)
fn finest_entities(ml: ModelLookup&, ix: Index&, entities: const world::MapEntity[:], out: world::MapEntity[>..]&) {
    fn level(e: world::MapEntity) -> i32 {
        if !is_lod_parent(ml, ix, e) { return 0; }
        return if world::has_lod_level(e) { world::depth(e) } else { 1 };
    }
    var finest: i32 = 0x7fffffff;
    for e in entities { finest = min(finest, level(e)); }
    for e in entities { if level(e) == finest { out.push(e); } }
}

fn model_radius(ml: ModelLookup&, archetype: u32) -> f32, bool {
    let d = ml.archetypes.get(archetype);
    if d && d.radius > 0.0 { return d.radius, true; }
    return 0.0, false;
}

// A lookup as flat rows, for the snapshot: each model and archetype once.
struct ModelPair { hash: u32, model: ModelRef }

fn lookup_pairs(ml: ModelLookup&, models: ModelPair[>..]&, archetypes: world::ArchetypeDef[>..]&) {
    ml.models.each() { h, m => models.push(ModelPair { hash: h, model: m }); };
    ml.archetypes.each() { h, d => archetypes.push(d); };
}

fn lookup_from_pairs(ml: ModelLookup&, models: const ModelPair[:], archetypes: const world::ArchetypeDef[:]) {
    ml.models.clear();
    ml.archetypes.clear();
    ml.models.reserve(models.len);
    ml.archetypes.reserve(archetypes.len);
    for m in models { ml.models.insert(m.hash, m.model); }
    for d in archetypes { ml.archetypes.insert(d.name, d); }
}
