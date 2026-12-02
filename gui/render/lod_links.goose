// World's LOD links, built once per index on a thread of their own: every
// map block parsed, each entity's anchor resolved (core/world/lod_anchor)
// and each block's bounds grown to cover its anchors. World bins entities
// into streaming cells by anchor, so LOD parents swap with their children.

import std;
import vec;
import dictionary;
import core.carve.carver;
import core.carve.resource;
import core.fsutil;
import core.world.map_placement;
import core.world.lod_anchor;
import core.index.links_cache;
import gui.render.jobs;
namespace render;

// Every map block with bounds, as ResRefs; bounds[k] is refs[k]'s index bounds.
struct LinksJob {
    index_generation: i64,
    root: u8[..1024],
    index_dir: u8[..1024],      // where the links are cached beside the index snapshot
    entries: i64,               // the index's size, which the cache must match
    refs: ResRef[],
    text: u8[],
    streams: carve::ZStream[],
    bounds: float4[],
}

// Per row: its anchors (anchors[first[k]..first[k + 1]], in its entities'
// order; none when it did not parse) and grown bounds; and the streaming
// cells the anchors bin differently (index::LinksColumns).
struct LinksDone {
    index_generation: i64,
    rows: i64[],
    first: i64[],
    anchors: float2[],
    bounds: float4[],
    changed: u64[],
}

fn done_of(j: const LinksJob&, c: const index::LinksColumns&) -> LinksDone {
    LinksDone { index_generation: j.index_generation, rows: copy(c.rows), first: copy(c.first), anchors: copy(c.anchors),
                bounds: copy(c.bounds), changed: copy(c.changed) }
}

var links_started = false;

fn send_links_job(j: const LinksJob&) {
    if !links_started {
        links_started = true;
        thread_spawn(links_worker);
    }
    qput(j);
}

thread_fn links_worker() {
    var links = world::LodLinks { .. };
    var mp = world::MapPlacement { .. };
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    var path: u8[>..] = [];
    var slots: i64[>..] = [];
    var cols = index::LinksColumns { .. };
    loop {
        let j = qget<LinksJob>();
        if index::load_links(cols, j.entries, j.root, j.index_dir) {
            qput(done_of(j, cols));
            continue;
        }
        world::clear_links(links);
        slots.clear();
        for r in j.refs {
            path.clear();
            fsutil::join(path, j.root, j.text[r.path_at..r.path_at + r.path_len]);
            world::clear_placement(mp);
            let ok = r.first_stream >= 0 && r.first_stream + r.stream_count <= j.streams.len
                && carve::load(path, j.streams[r.first_stream..r.first_stream + r.stream_count], sys, gfx, false)
                && world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp);
            slots.push(if ok { world::add_link_block(links, mp) } else { -1 });
        }
        world::resolve_anchors(links, CELL_SIZE);
        cols.rows.clear(); cols.first.clear(); cols.anchors.clear(); cols.bounds.clear(); cols.changed.clear();
        for r, k in j.refs {
            cols.rows.push(r.row);
            cols.first.push(cols.anchors.len);
            let s = slots[k];
            if s >= 0 {
                cols.anchors.append(world::anchors_of(links, s));
                cols.bounds.push(world::anchored_bounds(links, s, j.bounds[k]));
                world::changed_cells(links, s, CELL_SIZE, cols.changed);
            } else {
                cols.bounds.push(j.bounds[k]);
            }
        }
        cols.first.push(cols.anchors.len);
        sort(cols.changed);
        dedup(cols.changed);
        qput(done_of(j, cols));
        world::clear_links(links);
        index::save_links(cols, j.entries, j.root, j.index_dir);
    }
}
