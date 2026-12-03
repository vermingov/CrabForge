// World's side of the LOD links: until they arrive a chunk's parse job bins
// by position and the grids take the index bounds; once they are in, each
// block's anchors ride in the job and its grid bounds grow over them.

import std;
import vec;
import core.carve.kind;
import core.index.game_index;
import gui.game;
import gui.render.jobs;
import gui.render.lod_links;
import gui.pages.world_bounds;
import gui.pages.world_links;
import gui.pages.world_index;
import gui.render.streaming;
import core.world.map_grid;
import core.world.lod_anchor;
import tests.check;
namespace gui_world_links_test;

fn add_block(ix: index::Index&, name: const u8[:], b: float4) {
    var e = default<index::Entry>();
    let at, len = index::add_text(ix, name);
    e.name_at = at;
    e.name_len = len;
    e.kind = carve::Kind.Resource;
    e.tag.append("mp");
    e.bounds = b;
    ix.entries.push(e);
}

fn ::test_gui_world_links() {
    index::clear_index(game::ix);
    let at, len = index::add_text(game::ix, "x64/levels/a.rpf");
    game::ix.archives.push(index::Archive { path_at: at, path_len: len, length: 0, stamp: 0, first_entry: 0, entry_count: 0 });
    gui_world_links_test::add_block(game::ix, "hd_block", float4 { 100.0, 0.0, 0.0, 20.0 });
    gui_world_links_test::add_block(game::ix, "lod_block", float4 { 0.0, 0.0, 0.0, 10.0 });
    game::generation++;

    let rows: i64[2] = [0, 1];
    let plain = worldview::chunk_parse_job(rows);
    check::that(plain.refs.len == 2 && plain.refs[0].first_anchor < 0 && plain.anchors.len == 0, "world links: none yet, bin by position");
    check::that(worldview::block_bounds(0).x == 100.0, "world links: index bounds before the links");

    // Block 0's two entities anchor at the LOD block's centre; block 1 did not parse.
    let rows_done: i64[2] = [0, 1];
    let first: i64[3] = [0, 2, 2];
    let anchors: float2[2] = [float2 { 0.0, 0.0 }, float2 { 0.0, 0.0 }];
    let bounds: float4[2] = [float4 { 60.0, 0.0, 0.0, 60.0 }, float4 { 0.0, 0.0, 0.0, 10.0 }];
    let changed: u64[1] = [world::cell_key(0, 0, 0)];     // the links bin level-0 cell (0, 0) differently
    qput(render::LinksDone { index_generation: game::generation - 1, rows: copy(rows_done), first: copy(first),
                             anchors: copy(anchors), bounds: copy(bounds), changed: copy(changed) });
    check::that(!worldview::take_links(), "world links: links of an older index are dropped");
    qput(render::LinksDone { index_generation: game::generation, rows: copy(rows_done), first: copy(first),
                             anchors: copy(anchors), bounds: copy(bounds), changed: copy(changed) });
    check::that(worldview::take_links(), "world links: taken");
    check::that(worldview::block_bounds(0).x == 60.0 && worldview::block_bounds(0).w == 60.0, "world links: grid bounds grown over the anchors");
    let j = worldview::chunk_parse_job(rows);
    check::that(j.refs.len == 2 && j.refs[0].first_anchor == 0 && j.refs[0].anchor_count == 2 && j.anchors.len == 2,
                "world links: a parse job carries the block's anchors");
    check::that(j.refs[1].first_anchor < 0, "world links: a block without anchors bins by position");

    // Only chunks over a block whose binning changes at their level stream again.
    worldview::grids_generation = -1;
    worldview::build_grids();
    let hd = render::chunk_key(render::Chunk { cell: world::GridCell { x: 0, y: 0 }, tier: render::TIER_FAR });
    let lod = render::chunk_key(render::Chunk { cell: world::GridCell { x: 0, y: 0 }, tier: render::TIER_LOD });
    let away = render::chunk_key(render::Chunk { cell: world::GridCell { x: 9, y: 9 }, tier: render::TIER_FAR });
    check::that(worldview::binning_changed(hd), "world links: a chunk over a changed cell streams again");
    check::that(!worldview::binning_changed(lod) && !worldview::binning_changed(away), "world links: other chunks stay");

    index::clear_index(game::ix);
    game::generation++;
}

// Load entire map: interiors and blocks too large for the HD cells join
// them (never the LOD cells), and leave when the map is loaded plainly.
fn ::test_gui_world_entire_map() {
    index::clear_index(game::ix);
    gui_world_links_test::add_block(game::ix, "block", float4 { 50.0, 50.0, 0.0, 20.0 });
    gui_world_links_test::add_block(game::ix, "cafe", float4 { 60.0, 60.0, 5.0, 10.0 });
    gui_world_links_test::add_block(game::ix, "huge", float4 { 0.0, 0.0, 0.0, 2000.0 });
    game::ix.entries[1].tag.clear();
    game::ix.entries[1].tag.append("it");
    game::generation++;

    let cell = world::GridCell { x: 0, y: 0 };
    worldview::entire_map = true;
    worldview::grids_generation = -1;
    worldview::build_grids();
    let hd = worldview::rows_of(0, cell);
    let lod = worldview::rows_of(1, cell);
    check::that(hd.len == 3, "entire map: the interior and the huge block stream in the HD cell");
    check::that(lod.len == 2 && lod[0] == 0 && lod[1] == 2, "entire map: LOD cells read map blocks only");

    worldview::entire_map = false;
    worldview::grids_generation = -1;
    worldview::build_grids();
    let plain = worldview::rows_of(0, cell);
    check::that(plain.len == 1 && plain[0] == 0, "whole map: the HD cell holds the small map block only");

    // The detail bands stretch: a detail chunk 200 m out shows only for the entire map.
    let far = render::chunk_key(render::Chunk { cell: world::GridCell { x: 1, y: 0 }, tier: render::TIER_DETAIL });
    let at = render::StreamPos { camera: float2 { 0.0, 100.0 }, height: 0.0, radius: 3000.0 };
    var stretched = at;
    stretched.detail = 2.5;
    check::that(!render::rendered(at, far, 0.0) && render::rendered(stretched, far, 0.0), "entire map: detail props reach further");

    worldview::grids_generation = -1;
    index::clear_index(game::ix);
    game::generation++;
}
