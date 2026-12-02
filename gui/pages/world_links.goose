// The World page's side of the LOD links (gui/render/lod_links.goose): asks
// for them once per index, keeps each block's entity anchors and grown
// bounds, hands a chunk's parse job the anchors of its blocks, and gives the
// grids each block's bounds.

import std;
import vec;
import dictionary;
import gfx;
import gui.game;
import core.carve.carver;
import core.index.game_index;
import gui.render.jobs;
import gui.render.lod_links;
import gui.pages.world_bounds;
namespace worldview;

struct AnchorSpan { first: i64, count: i64 }

var links_requested: i64 = -1;           // game::generation a LinksJob went out for
var links_requested_at: f64 = 0.0;

// shortcut: how long streaming waits for links still being made (a first
// open; later ones read them from the cache at once) before it starts
// without them and streams the changed chunks again when they land.
let LINKS_WAIT: f64 = 4.0;

// True while the links for this index are on their way and not overdue:
// World holds its first chunks back rather than build them twice.
fn links_pending() -> bool {
    links_requested == game::generation && !has_links() && gfx::time() - links_requested_at < LINKS_WAIT
}
var anchor_spans = dictionary<i64, AnchorSpan> {};
var anchors: float2[>..] = [];

// Sends the LinksJob for this index, once: every map block with bounds.
fn request_links() {
    if links_requested == game::generation || has_links() { return; }
    links_requested = game::generation;
    links_requested_at = gfx::time();
    let ix .= game::ix;
    var refs: render::ResRef[>..] = [];
    var text: u8[>..] = [];
    var streams: carve::ZStream[>..] = [];
    var bounds: float4[>..] = [];
    for e, i in ix.entries {
        if e.tag != "mp" || !index::has_bounds(e) { continue; }
        render::add_ref(refs, text, streams, i, 0);
        bounds.push(e.bounds);
    }
    var j = render::LinksJob { index_generation: game::generation, root: "", index_dir: "", entries: ix.entries.len,
                               refs: copy(refs), text: copy(text), streams: copy(streams), bounds: copy(bounds) };
    j.root.append(game::root[..min(game::root.len, j.root.cap)]);
    j.index_dir.append(game::index_dir[..min(game::index_dir.len, j.index_dir.cap)]);
    render::send_links_job(j);
}

// Takes finished links; true when they are for this index, so the grids
// and the chunks binned without them need building again.
fn take_links() -> bool {
    var fresh = false;
    loop {
        let d, got = qpoll<render::LinksDone>();
        if !got { break; }
        if d.index_generation != game::generation { continue; }
        anchor_spans.clear();
        anchored.clear();
        changed.clear();
        for c in d.changed { changed.insert(c, true); }
        anchors.clear();
        anchors.append(d.anchors);
        for row, k in d.rows {
            anchor_spans.insert(row, AnchorSpan { first: d.first[k], count: d.first[k + 1] - d.first[k] });
            anchored.insert(row, d.bounds[k]);
        }
        links_generation = d.index_generation;
        fresh = true;
    }
    return fresh;
}

// The parse job for a chunk's blocks: anchored once the links are in.
fn chunk_parse_job(rows: const i64[:]) -> render::Job {
    var firsts: i64[>..] = [];
    var counts: i64[>..] = [];
    var all: float2[>..] = [];
    let linked = has_links();
    for row in rows {
        let s = anchor_spans.get(row);
        if !linked || !s || s.count == 0 { firsts.push(-1); counts.push(0); continue; }
        firsts.push(all.len);
        counts.push(s.count);
        all.append(anchors[s.first..s.first + s.count]);
    }
    return render::anchored_parse_job(rows, firsts, all, counts);
}
