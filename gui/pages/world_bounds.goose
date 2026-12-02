// Each map block's bounds for World's streaming grids: the index's, grown
// over the block's LOD anchors once the links are in (world_links.goose
// fills this; it stays free of the job code so the world benchmark can
// build the grids without it).

import std;
import vec;
import dictionary;
import gui.game;
import core.world.lod_anchor;
namespace worldview;

var links_generation: i64 = -1;          // game::generation the anchored bounds are for
var anchored = dictionary<i64, float4> {};
var changed = dictionary<u64, bool> {};      // streaming cells the anchors bin differently (world::cell_key)

fn has_links() -> bool { links_generation == game::generation }

fn block_bounds(row: i64) -> float4 {
    if has_links() {
        let b = anchored.get(row);
        if b { return b; }
    }
    return game::ix.entries[row].bounds;
}
