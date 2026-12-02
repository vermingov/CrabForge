// LOD chunks skip blocks a parse found to hold only HD entities
// (world::hd_only, worldview::skip_hd_rows): a block with any LOD, SLOD or
// unmarked entity is still read, as is one not parsed yet, and a LOD
// chunk picks the same entities with the skip as without it.

import std;
import vec;
import gui.game;
import core.world.map_placement;
import gui.render.streaming;
import gui.pages.world_index;
import tests.check;
namespace gui_lod_skip_test;

fn entity(x: f32, level: world::LodLevel) -> world::MapEntity {
    world::MapEntity { archetype: 7, position: float3 { x, 10.0, 0.0 }, rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
                       scale_xy: 1.0, scale_z: 1.0, parent: -1, lod_distance: 0.0, flags: 0, guid: 0, level: level }
}

fn run() {
    let hd = [entity(1.0, world::LodLevel.Hd), entity(2.0, world::LodLevel.OrphanHd)];
    let lod = [entity(3.0, world::LodLevel.Lod), entity(4.0, world::LodLevel.Slod2)];
    let mixed = [entity(5.0, world::LodLevel.Hd), entity(6.0, world::LodLevel.Slod1)];
    let unmarked = [entity(7.0, world::LodLevel.Hd), entity(8.0, world::LodLevel.Unknown)];
    check::that(world::hd_only(hd), "lod skip: a block of HD and orphan HD entities is HD-only");
    check::that(!world::hd_only(lod), "lod skip: a block of LOD and SLOD entities is not");
    check::that(!world::hd_only(mixed), "lod skip: a block with one SLOD entity among HD is not");
    check::that(!world::hd_only(unmarked), "lod skip: a block with an unmarked entity is not");

    // Rows 10 (HD), 11 (LOD), 12 (mixed), 13 (unmarked), 14 (not parsed).
    worldview::hd_only_generation = -1;
    var rows: i64[>..] = [10, 11, 12, 13, 14];
    worldview::skip_hd_rows(1, rows);
    check::eq(rows.len, 5, "lod skip: nothing is skipped before a parse marked a block");
    var learned: i64[>..] = [];
    for r, k in rows {
        let ents = match k { 0 => hd[..], 1 => lod[..], 2 => mixed[..], 3 => unmarked[..], _ => hd[0..0] };
        if k < 4 && world::hd_only(ents) { learned.push(r); }
    }
    worldview::learn_hd_rows(learned);
    var hd_rows: i64[>..] = [10, 11, 12, 13, 14];
    worldview::skip_hd_rows(0, hd_rows);
    check::eq(hd_rows.len, 5, "lod skip: an HD-level chunk reads every block");
    var lod_rows: i64[>..] = [10, 11, 12, 13, 14];
    worldview::skip_hd_rows(2, lod_rows);
    check::that(lod_rows.len == 4 && !contains(lod_rows, 10), str("lod skip: a LOD chunk skips the HD-only block alone: ", lod_rows));

    // What a LOD chunk of each tier picks from every block, and from the blocks it still reads.
    var every: world::MapEntity[>..] = [];
    every.append(hd); every.append(lod); every.append(mixed); every.append(unmarked);
    var read: world::MapEntity[>..] = [];
    read.append(lod); read.append(mixed); read.append(unmarked);
    var same = true;
    for tier in render::TIER_LOD..render::TIER_SLOD3 + 1 {
        var a: world::MapEntity[>..] = [];
        var b: world::MapEntity[>..] = [];
        worldview::pick_chunk(every, tier, a);
        worldview::pick_chunk(read, tier, b);
        same = same && a.len == b.len;
        for e, i in a { same = same && i < b.len && e.position == b[i].position; }
    }
    check::that(same, "lod skip: every LOD tier picks the same entities with the skip as without it");

    game::generation++;
    var later: i64[>..] = [10, 11];
    worldview::skip_hd_rows(1, later);
    check::eq(later.len, 2, "lod skip: what was learned is dropped with the index");
    game::generation--;
}

fn ::test_gui_lod_skip() { gui_lod_skip_test::run(); }
