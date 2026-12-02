// Where World bins each map entity into its streaming cell: its anchor.
// A cell at level L is drawn while the camera is far from it and replaced
// by its level L - 1 cells when near, so a LOD parent and its children swap
// together only when both test the same level-L cell. An entity with no LOD
// parent anchors at its own position; one with a parent anchors at its own
// position clamped into the level-L cell (L the parent's) holding the
// parent's anchor. Children stay where they are unless they reach past
// their parent's cell, and every parent/child pair, at every level, swaps
// as one. (The C# binned each entity by its own position, so near a cell
// edge a LOD shell stood beside its own HD buildings, or neither showed.)

import std;
import vec;
import math;
import dictionary;
import core.world.map_placement;
namespace world;

// shortcut: a link resolving farther than this is taken as wrong (the links
// were never checked against a whole real map) and the entity keeps its own
// position; raise it if real LOD families turn out wider.
let MAX_LINK_DISTANCE: f32 = 2000.0;
let MAX_LINK_DEPTH = 8;
let MAX_STREAM_LEVEL = 4;               // SLOD3 and SLOD4 share the coarsest streaming level

// What a link needs of an entity: resolve_lod_parent takes it as a MapEntity.
struct LinkEntity { position: float2, parent: i32, level: LodLevel }

// One block: its entities and parent block names, runs of LodLinks' arrays.
struct LinkBlock { name: u64, first: i64, count: i64, first_parent: i64, parent_count: i64 }

// Every block of the map with its entities, then each entity's anchor.
root struct LodLinks {
    blocks: LinkBlock[>..] = [],
    entities: LinkEntity[>..] = [],
    parent_names: u64[>..] = [],
    by_name: dictionary<u64, i64> = dictionary<u64, i64> {},
    anchors: float2[>..] = [],          // per entity, filled by resolve_anchors
}

fn clear_links(l: LodLinks&) {
    l.blocks.clear();
    l.entities.clear();
    l.parent_names.clear();
    l.by_name.clear();
    l.anchors.clear();
}

// Adds a parsed block; returns its slot. A name two blocks share names
// neither: which one a link meant cannot be told.
fn add_link_block(l: LodLinks&, mp: const MapPlacement&) -> i64 {
    let slot = l.blocks.len;
    l.blocks.push(LinkBlock { name: mp.name, first: l.entities.len, count: mp.entities.len,
                              first_parent: l.parent_names.len, parent_count: mp.parent_blocks.len });
    for e in mp.entities {
        l.entities.push(LinkEntity { position: float2 { e.position.x, e.position.y }, parent: e.parent, level: e.level });
    }
    l.parent_names.append(mp.parent_blocks);
    if mp.name != 0 {
        let other = l.by_name.get(mp.name);
        if other { l.by_name.insert(mp.name, -1); } else { l.by_name.insert(mp.name, slot); }
    }
    return slot;
}

fn block_entities(l: const LodLinks&, slot: i64) -> const LinkEntity[:] {
    if slot < 0 { return l.entities[0..0]; }
    let b = l.blocks[slot];
    return l.entities[b.first..b.first + b.count];
}

fn anchors_of(l: const LodLinks&, slot: i64) -> const float2[:] {
    let b = l.blocks[slot];
    return l.anchors[b.first..b.first + b.count];
}

// Each entity's parent as an index into l.entities, -1 for none.
fn link_parents(l: LodLinks&, out: i64[>..]&) {
    out.clear();
    out.resize(l.entities.len, -1);
    var parents: (const LinkEntity[:])[>..] = [];
    var slots: i64[>..] = [];
    for b in l.blocks {
        parents.clear();
        slots.clear();
        for name in l.parent_names[b.first_parent..b.first_parent + b.parent_count] {
            let s = l.by_name.get(name);
            let slot = if s { s } else { -1 };
            slots.push(slot);
            parents.push(block_entities(l, slot));
        }
        if parents.len == 0 { continue; }
        for i in b.count {
            let child = l.entities[b.first + i];
            let k, e, ok = resolve_lod_parent(child, parents);
            if !ok { continue; }
            let p = l.blocks[slots[k]].first + e;
            if length(child.position - l.entities[p].position) <= MAX_LINK_DISTANCE { out[b.first + i] = p; }
        }
    }
}

// The streaming level a LOD parent's cells are at (World's TIER_LOD and up).
fn stream_level(e: LinkEntity) -> i64 { min(depth(e) as i64, MAX_STREAM_LEVEL) }

// `p` moved the least distance into the cell of side `size` holding `at`.
fn clamp_into_cell(p: float2, at: float2, size: f32) -> float2 {
    let x0 = floor(at.x / size) * size;
    let y0 = floor(at.y / size) * size;
    // Inside means below the far edge; a centimetre keeps rounding off it.
    let edge = size - 0.01;
    return float2 { clamp(p.x, x0, x0 + edge), clamp(p.y, y0, y0 + edge) };
}

// Fills l.anchors, parents before children; `cell_size` is World's level-0
// cell (a level-L cell is cell_size << L).
fn resolve_anchors(l: LodLinks&, cell_size: f32) {
    var parent: i64[>..] = [];
    link_parents(l, parent);
    l.anchors.clear();
    l.anchors.resize(l.entities.len, float2 { 0.0, 0.0 });
    var done: bool[>..] = [];
    done.resize(l.entities.len, false);
    var chain: i64[>..] = [];
    for i in l.entities.len {
        // Walk up to the first entity already anchored (or a root), then anchor down.
        chain.clear();
        var at = i;
        while !done[at] && chain.len < MAX_LINK_DEPTH {
            chain.push(at);
            if parent[at] < 0 { break; }
            at = parent[at];
        }
        var k = chain.len - 1;
        while k >= 0 {
            let e = chain[k];
            let p = parent[e];
            l.anchors[e] = if p >= 0 && done[p] {
                clamp_into_cell(l.entities[e].position, l.anchors[p], cell_size * (1 << stream_level(l.entities[p])))
            } else {
                l.entities[e].position
            };
            done[e] = true;
            k--;
        }
    }
}

// The block's bounds (centre xyz, radius w) grown to cover its entities'
// anchors, for the streaming grid.
fn anchored_bounds(l: const LodLinks&, slot: i64, bounds: float4) -> float4 {
    var lo = float2 { bounds.x - bounds.w, bounds.y - bounds.w };
    var hi = float2 { bounds.x + bounds.w, bounds.y + bounds.w };
    for a in anchors_of(l, slot) {
        if !is_finite(a.x) || !is_finite(a.y) { continue; }
        lo = float2 { min(lo.x, a.x), min(lo.y, a.y) };
        hi = float2 { max(hi.x, a.x), max(hi.y, a.y) };
    }
    let c = (lo + hi) * 0.5;
    return float4 { c.x, c.y, bounds.z, max(hi.x - c.x, hi.y - c.y) };
}

// A streaming cell as one key: level (0-4) and cell x, y.
fn cell_key(level: i64, x: i64, y: i64) -> u64 {
    let ux = ((x + (1 << 28)) as! u64) & 0x1fffffff;
    let uy = ((y + (1 << 28)) as! u64) & 0x1fffffff;
    return (level as! u64) << 58 | ux << 29 | uy;
}

// Appends the streaming cells (cell_key) the block's anchors change: for
// each entity binned elsewhere by its anchor than by its position, at each
// level where the two cells differ, both of them. Only chunks over those
// cells bin differently once the links are in.
fn changed_cells(l: const LodLinks&, slot: i64, cell_size: f32, out: u64[>..]&) {
    let b = l.blocks[slot];
    for i in b.count {
        let p = l.entities[b.first + i].position;
        let a = l.anchors[b.first + i];
        if p == a { continue; }
        for level in MAX_STREAM_LEVEL + 1 {
            let size = cell_size * (1 << level);
            let px = floor(p.x / size) as i64;
            let py = floor(p.y / size) as i64;
            let ax = floor(a.x / size) as i64;
            let ay = floor(a.y / size) as i64;
            if px == ax && py == ay { continue; }
            out.push(cell_key(level, px, py));
            out.push(cell_key(level, ax, ay));
        }
    }
}
