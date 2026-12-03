// Which map chunks the world view wants (the streaming half of
// WorldViewModel.cs): HD cells of 200 m in three tiers by model size, and
// the game's LOD levels in cells that double per level, each shown only in
// its distance band. No GPU and no threads, so the tests can drive it.

import std;
import vec;
import math;
import core.world.map_grid;
namespace render;

let TIER_FAR = 0;
let TIER_NEAR = 1;
let TIER_DETAIL = 2;
let TIER_LOD = 3;
let TIER_SLOD1 = 4;
let TIER_SLOD2 = 5;
let TIER_SLOD3 = 6;
let NO_TIER = -1;

let MAX_LEVEL = 4;
let CELL_SIZE: f32 = 200.0;
let DETAIL_RADIUS: f32 = 120.0;
let NEAR_RADIUS: f32 = 220.0;
let HD_RADIUS: f32 = 300.0;
let LOD_RADIUS: f32 = 700.0;
let SLOD1_RADIUS: f32 = 1500.0;
let SLOD2_RADIUS: f32 = 3000.0;
let SMALL_MODEL_RADIUS: f32 = 5.0;
let LARGE_MODEL_RADIUS: f32 = 15.0;

// Where the camera is over the map (game x, y), how high the eye is, how
// far the view reaches, and how far out each detail band goes (1: the
// game's distances; the entire map stretches them).
struct StreamPos { camera: float2, height: f32, radius: f32, detail: f32 = 1.0 }

struct Chunk { cell: world::GridCell, tier: i64 }

let KEY_OFFSET: i64 = 1 << 20;

// A chunk as one i64: cell x and y (offset, 20 bits of range each way) and
// the tier.
fn chunk_key(c: Chunk) -> i64 { (c.cell.x + KEY_OFFSET) << 36 | (c.cell.y + KEY_OFFSET) << 4 | c.tier }

fn chunk_at(key: i64) -> Chunk {
    Chunk { cell: world::GridCell { x: ((key >> 36) - KEY_OFFSET) as i32, y: (((key >> 4) & 0xffffffff) - KEY_OFFSET) as i32 },
            tier: key & 15 }
}

fn level_of(tier: i64) -> i64 { if tier >= TIER_LOD { tier - TIER_LOD + 1 } else { 0 } }

fn hd_tier_of(radius: f32) -> i64 {
    if radius < SMALL_MODEL_RADIUS { TIER_DETAIL } else if radius < LARGE_MODEL_RADIUS { TIER_NEAR } else { TIER_FAR }
}

fn cell_size_of(level: i64) -> f32 { CELL_SIZE * (1 << level) }

fn split_of(level: i64) -> f32 {
    match level { 1 => HD_RADIUS, 2 => LOD_RADIUS, 3 => SLOD1_RADIUS, _ => SLOD2_RADIUS }
}

fn near_of(p: StreamPos, cell: world::GridCell, level: i64) -> f32 {
    let size = cell_size_of(level);
    let x0: f32 = cell.x * size;
    let y0: f32 = cell.y * size;
    let dx = max(max(x0 - p.camera.x, 0.0), p.camera.x - (x0 + size));
    let dy = max(max(y0 - p.camera.y, 0.0), p.camera.y - (y0 + size));
    return sqrt(dx * dx + dy * dy + p.height * p.height);
}

fn parent_of(cell: world::GridCell) -> world::GridCell {
    world::GridCell { x: floor(cell.x / 2.0) as i32, y: floor(cell.y / 2.0) as i32 }
}

fn chunk_distance(p: StreamPos, key: i64) -> f32 { let c = chunk_at(key); near_of(p, c.cell, level_of(c.tier)) }

// WorldViewModel.Rendered: within reach, past the finer level's band, not
// yet handed to the coarser level, and for the small-model tiers close.
fn rendered(p: StreamPos, key: i64, slack: f32) -> bool {
    let c = chunk_at(key);
    let level = level_of(c.tier);
    let near = near_of(p, c.cell, level);
    if near > p.radius + slack { return false; }
    if level > 0 && near <= split_of(level) * p.detail - slack { return false; }
    if level < MAX_LEVEL && near_of(p, parent_of(c.cell), level + 1) > split_of(level + 1) * p.detail + slack { return false; }
    if c.tier == TIER_DETAIL { return near <= DETAIL_RADIUS * p.detail + slack; }
    if c.tier == TIER_NEAR { return near <= NEAR_RADIUS * p.detail + slack; }
    return true;
}

fn reach_of(p: StreamPos, level: i64) -> f32 {
    if level >= MAX_LEVEL { p.radius } else { min(p.radius, split_of(level + 1) * p.detail + cell_size_of(level + 1) * 1.5) }
}

fn area_of(key: i64) -> float4 {
    let c = chunk_at(key);
    let size = cell_size_of(level_of(c.tier));
    float4 { c.cell.x * size, c.cell.y * size, (c.cell.x + 1) * size, (c.cell.y + 1) * size }
}

fn overlaps(a: i64, b: i64) -> bool {
    let p = area_of(a);
    let q = area_of(b);
    p.x < q.z && q.x < p.z && p.y < q.w && q.y < p.w
}
