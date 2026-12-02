// A map placement block (#mp / #it): the entities a map region places,
// with interior rooms, entity sets and portals, read from its PSO field
// table.

import std;
import math;
import vec;
import dictionary;
import core.bytes;
import core.carve.carver;
import core.carve.resource;
import core.world.ordinal;
import core.world.placement_schema;
namespace world;

enum LodLevel { Hd, Lod, Slod1, Slod2, Slod3, OrphanHd, Slod4, Unknown }

struct MapEntity {
    archetype: u32,
    position: float3,
    rotation: float4,          // quaternion x, y, z, w
    scale_xy: f32,
    scale_z: f32,
    parent: i32,
    lod_distance: f32,
    flags: u32,
    guid: u64,
    child_lod_distance: f32 = 0.0,
    tint: u32 = 0,
    level: LodLevel = LodLevel.Unknown,
}

fn has_lod_level<E>(e: E) -> bool { e.level != LodLevel.Unknown }

fn is_lod<E>(e: E) -> bool {
    match e.level { Lod, Slod1, Slod2, Slod3, Slod4 => true, _ => false }
}

// The parent's entity index when the link's high half is 0xffff and its
// low half is not.
fn lod_parent_index<E>(e: E) -> i32 {
    let p = e.parent as! u32;
    return if (p & 0xffff) != 0xffff && p >> 16 == 0xffff { (p & 0xffff) as i32 } else { -1 };
}

// Whether every entity is marked HD (or orphan HD): such a block gives a
// LOD chunk nothing, since its tier comes from the marked level. An
// unmarked entity may still be a LOD parent by its name or distances.
fn hd_only<E>(entities: const E[:]) -> bool {
    for e in entities { if !has_lod_level(e) || is_lod(e) { return false; } }
    return true;
}

fn depth<E>(e: E) -> i32 {
    match e.level { Lod => 1, Slod1 => 2, Slod2 => 3, Slod3 => 4, Slod4 => 5, _ => 0 }
}

let ENTITIES_FIELD: u32 = 0xce501483;
let ROOMS_FIELD: u32 = 0x0b1811f1;
let ENTITY_SETS_FIELD: u32 = 0xd6a799f9;
let PORTALS_FIELD: u32 = 0x00000033;
let BLOCK_FIELD: u32 = 0xd3593fa6;
let PARENT_BLOCKS_FIELD: u32 = 0x0000004f;
let TINT_MEMBER: u32 = 0x3c852527;
let LOD_LEVEL_MEMBER: u32 = 0x6c8f1715;
let DEFAULT_TINT_OFFSET = 0x70;
let DEFAULT_LOD_LEVEL_OFFSET = 0x7e;

let ENTITY_SIZE = 0x90;
let ROOM_SIZE = 0x70;
let ENTITY_SET_SIZE = 0x28;
let PORTAL_SIZE = 0x40;

struct Field { offset: i64, size: i64 }

// Declared by the caller, filled by parse_placement.
root struct MapPlacement {
    entities: MapEntity[>..] = [],
    rooms: u32[>..] = [],              // room name hashes
    entity_sets: u32[>..] = [],        // entity set name hashes
    portal_count: i32 = 0,
    fields: dictionary<u32, Field> = dictionary<u32, Field> {},
    name: u64 = 0,
    parent_blocks: u64[>..] = [],
}

fn is_interior(mp: MapPlacement&) -> bool { mp.rooms.len > 0 }

// Centre of the entity positions and half their extent, at least 1.
fn bounds(mp: MapPlacement&) -> float4 {
    if mp.entities.len == 0 { return float4_0; }
    var lo = float3 { 3.4028235e38, 3.4028235e38, 3.4028235e38 };
    var hi = float3 { -3.4028235e38, -3.4028235e38, -3.4028235e38 };
    for e in mp.entities {
        let p = e.position;
        if !is_finite(p.x) || !is_finite(p.y) || !is_finite(p.z) { continue; }
        lo = float3 { min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z) };
        hi = float3 { max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z) };
    }
    if lo.x > hi.x { return float4_0; }
    let c = (lo + hi) * 0.5;
    return float4 { c.x, c.y, c.z, max(1.0, length(hi - lo) * 0.5) };
}

// The PSO field table: name hash -> (system offset, size). The first row
// wins for a repeated hash; rows pointing outside the page are skipped.
fn read_fields(r: carve::Res, out: dictionary<u32, Field>&) -> bool {
    out.clear();
    let table = carve::sys_off(r, r.u64at(0x38));
    if table < 0 { return false; }
    let n: i64 = r.u16at(0x4c);
    if n == 0 || n > 1024 || table + n * 16 > r.sys.len { return false; }
    for i in n {
        let row = table + 16 * i;
        let hash = r.u32at(row);
        let size: i64 = min(r.u32at(row + 4), 0x7fffffff);
        let off = carve::sys_off(r, r.u64at(row + 8));
        if off < 0 || size <= 0 || off + size > r.sys.len { continue; }
        if !out.contains(hash) { out.insert(hash, Field { offset: off, size: size }); }
    }
    return true;
}

fn probe_placement(r: carve::Res) -> bool {
    var fields = dictionary<u32, Field> {};
    if !read_fields(r, fields) { return false; }
    let e = fields.get(ENTITIES_FIELD);
    return if e { e.size % ENTITY_SIZE == 0 } else { false };
}

fn field(mp: MapPlacement&, hash: u32) -> Field, bool {
    let f = mp.fields.get(hash);
    if f { return f, true; }
    return default<Field>(), false;
}

fn clear_placement(mp: MapPlacement&) {
    mp.entities.clear();
    mp.rooms.clear();
    mp.entity_sets.clear();
    mp.parent_blocks.clear();
    mp.fields.clear();
    mp.portal_count = 0;
    mp.name = 0;
}

// Fills an empty `mp` (a fresh one, or after clear_placement; clearing
// here would make the checker suspect `r` views it). False when the
// resource has no whole entity table.
fn parse_placement(r: carve::Res, mp: MapPlacement&) -> bool {
    if !read_fields(r, mp.fields) { return false; }
    let ent, has_ent = field(mp, ENTITIES_FIELD);
    if !has_ent || ent.size % ENTITY_SIZE != 0 { return false; }

    var members: SchemaMember[>..] = [];
    var tint_at: i64 = DEFAULT_TINT_OFFSET;
    var level_at: i64 = DEFAULT_LOD_LEVEL_OFFSET;
    let schema, has_schema = schema_struct(r, ENTITIES_FIELD, members);
    if has_schema {
        let t, has_t = offset_of(schema, members, TINT_MEMBER);
        if has_t && t + 4 <= ENTITY_SIZE { tint_at = t; }
        let l, has_l = offset_of(schema, members, LOD_LEVEL_MEMBER);
        if has_l && l < ENTITY_SIZE { level_at = l; }
    }

    var b = ent.offset;
    while b + ENTITY_SIZE <= ent.offset + ent.size {
        let level, known = from_ord<LodLevel>(bytes::u8at(r.sys, b + level_at));
        mp.entities.push(MapEntity {
            archetype: r.u32at(b + 0x44),
            position: float3 { r.f32at(b + 0x38), r.f32at(b + 0x3c), r.f32at(b + 0x40) },
            rotation: float4 { r.f32at(b + 0x10), r.f32at(b + 0x14), r.f32at(b + 0x18), r.f32at(b + 0x1c) },
            scale_xy: r.f32at(b + 0x54),
            scale_z: r.f32at(b + 0x58),
            parent: r.u32at(b + 0x5c) as! i32,
            lod_distance: r.f32at(b + 0x60),
            flags: r.u32at(b + 0x48),
            guid: r.u64at(b + 0x08),
            child_lod_distance: r.f32at(b + 0x64),
            tint: r.u32at(b + tint_at),
            level: if known && level != LodLevel.Unknown { level } else { LodLevel.Unknown },
        });
        b += ENTITY_SIZE;
    }

    let rf, has_rf = field(mp, ROOMS_FIELD);
    if has_rf && rf.size % ROOM_SIZE == 0 {
        var at = rf.offset;
        while at + ROOM_SIZE <= rf.offset + rf.size { mp.rooms.push(r.u32at(at)); at += ROOM_SIZE; }
    }

    let sf, has_sf = field(mp, ENTITY_SETS_FIELD);
    if has_sf && sf.size % ENTITY_SET_SIZE == 0 {
        var at = sf.offset;
        while at + ENTITY_SET_SIZE <= sf.offset + sf.size { mp.entity_sets.push(r.u32at(at)); at += ENTITY_SET_SIZE; }
    }

    let pf, has_pf = field(mp, PORTALS_FIELD);
    if has_pf && pf.size % PORTAL_SIZE == 0 { mp.portal_count = (pf.size / PORTAL_SIZE) as i32; }

    let blk, has_blk = field(mp, BLOCK_FIELD);
    if has_blk && blk.size >= 0x20 {
        mp.name = r.u64at(blk.offset + 0x10);
        let count: i64 = r.u32at(blk.offset + 0x18);
        let parents, has_parents = field(mp, PARENT_BLOCKS_FIELD);
        // The C# read the count as an int: from 2^31 up it was negative.
        if count > 0 && count < 0x80000000 && has_parents && parents.size == 8 * count {
            for k in count { mp.parent_blocks.push(r.u64at(parents.offset + 8 * k)); }
        }
    }
    return true;
}

// The nearest entity, among the parent blocks' entities at the child's
// parent index, that is a LOD deeper than the child. (Generic so a compact
// entity with position, parent and level works as a MapEntity does.) An empty block stands
// for one that did not load. Gives (block, entity) and true when found.
fn resolve_lod_parent<E>(child: E, blocks: const E[:][:]) -> i32, i32, bool {
    let index = lod_parent_index(child);
    if index < 0 { return 0, 0, false; }
    var best_block: i32 = -1;
    var best_distance: f32 = 3.4028235e38;
    let at = float2 { child.position.x, child.position.y };
    for entities, k in blocks {
        if index >= entities.len { continue; }
        let parent = entities[index];
        if !is_lod(parent) || (has_lod_level(child) && depth(parent) <= depth(child)) { continue; }
        let dx = at.x - parent.position.x;
        let dy = at.y - parent.position.y;
        let d = sqrt(dx * dx + dy * dy);
        if d < best_distance {
            best_distance = d;
            best_block = k as i32;
        }
    }
    return best_block, index, best_block >= 0;
}
