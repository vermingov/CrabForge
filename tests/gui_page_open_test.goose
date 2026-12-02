// What the World, Peds and Models pages build when they open, against the
// plain definitions they replace: the World place list sorted like less_ci,
// the Peds face preset rows archive by archive, and the Models list
// filtered and sorted like a stable sort with ci_compare (or size, or
// location). The rows are an in-memory index; no archive is read.

import std;
import os;
import core.carve.kind;
import core.index.game_index;
import core.index.asset_category;
import core.peds.face_presets;
import gui.game;
import gui.audio.text;
import gui.pages.world_index;
import gui.pages.peds;
import gui.models.list;
import tests.check;
namespace gui_page_open_test;

let NAMES = ["dt1_05_build_1a", "DT1_05_build_1A", "dt1_05_build_1", "dt1_05_build_1b0", "dt1_05_b", "dt1_05_",
             "Zeta", "alpha", "dt1_05_build_1A", "x", "ab", "AB", "dt1_06_build_00", "prop_bench_01", "Prop_Bench_01a",
             "v_ilev_door", "v_ilev_door_lod", "int_milo_01", "INT_milo_01", "a"];
let ARCHIVES = ["x64/levels/b.rpf", "x64/levels/A.rpf", "x64/levels/a.rpf", "update/x.rpf"];
let QUERIES = ["", "DT1", "0x1", "levels/a", "zz"];
let CATEGORIES = [index::Category.Props, index::Category.Vehicles, index::Category.Props, index::Category.Characters];

fn add_archive(ix: index::Index&, path: const u8[:]) {
    let at, len = index::add_text(ix, path);
    ix.archives.push(index::Archive { path_at: at, path_len: len, length: 0, stamp: 0, first_entry: 0, entry_count: 0 });
}

// 120 rows cycling through the names, tags, archives and categories, with a
// face preset resource every seventh row.
fn fill_index(ix: index::Index&) {
    index::clear_index(ix);
    for a in ARCHIVES { add_archive(ix, a); }
    for i in 120 {
        var e = default<index::Entry>();
        let at, len = index::add_text(ix, NAMES[i % NAMES.len]);
        e.name_at = at;
        e.name_len = len;
        e.archive = ((i * 7) % ARCHIVES.len) as i32;
        e.offset = (i * 0x1f0) as u64;
        e.size = ((i * 37) % 11) as u64;
        e.kind = carve::Kind.Resource;
        if i % 7 == 3 {
            e.sub.append(peds::FACE_RESOURCE_SUB);
        } else {
            e.tag.append(if i % 5 == 0 { "it" } else if i % 3 == 0 { "dr" } else { "mp" });
            e.category = CATEGORIES[i % CATEGORIES.len];
        }
        ix.entries.push(e);
    }
}

fn places_in_order() {
    let ix .= game::ix;
    var expect: i64[>..] = [];
    for e, i in ix.entries { if worldview::is_place(e) { expect.push(i); } }
    stable_sort(expect) { a, b =>
        let ia = ix.entries[a].tag == "it";
        let ib = ix.entries[b].tag == "it";
        if ia != ib { ia } else { worldview::less_ci(index::name(ix, ix.entries[a]), index::name(ix, ix.entries[b])) }
    };
    worldview::sorted_places();
    check::that(expect.len > 50 && worldview::place_rows == expect, "world places: interiors first, then less_ci, stable");
}

fn face_rows_in_order() {
    let ix .= game::ix;
    var archives: i64[>..] = [];
    for e in ix.entries { if pedsview::is_face_resource(e) && !contains(archives, e.archive) { archives.push(e.archive); } }
    var expect: i64[>..] = [];
    for a in archives { for e, i in ix.entries { if e.archive == a && pedsview::is_face_resource(e) { expect.push(i); } } }
    check::that(expect.len > 10 && pedsview::face_rows(ix) == expect, "peds face rows: archive by archive, index order");
}

fn less(a: modelsview::Item, b: modelsview::Item) -> bool {
    return match modelsview::sort_by {
        1 => audioplay::ci_compare(modelsview::type_text(a), modelsview::type_text(b)) < 0,
        2 => modelsview::entry(b).size < modelsview::entry(a).size,
        3 => audioplay::ci_compare(modelsview::location(a), modelsview::location(b)) < 0,
        _ => audioplay::ci_compare(modelsview::display(a), modelsview::display(b)) < 0,
    };
}

fn models_in_order() {
    modelsview::activate();
    var same = true;
    var listed = 0;
    for sort in 4 {
        for group in [0, 1, 2] {
            for k in QUERIES.len {
                var q: u8[>..] = [];
                q.append(QUERIES[k]);
                modelsview::sort_by = sort;
                modelsview::group = group;
                modelsview::search_applied.clear();
                modelsview::search_applied.append(q);
                modelsview::apply_filter();
                var expect: i64[>..] = [];
                for it, i in modelsview::items {
                    if group > 0 && modelsview::entry(it).category != modelsview::CATEGORIES[group - 1] { continue; }
                    var off: u8[>..] = [];
                    explorer_offset(off, modelsview::entry(it).offset);
                    let hit = audioplay::ci_contains(modelsview::display(it), q) || audioplay::ci_contains(modelsview::type_text(it), q)
                              || audioplay::ci_contains(modelsview::location(it), q) || audioplay::ci_contains(off, q);
                    if q.len == 0 || hit { expect.push(i); }
                }
                stable_sort(expect) { x, y => less(modelsview::items[x], modelsview::items[y]) };
                same = same && modelsview::filtered == expect;
                listed += expect.len;
            }
        }
    }
    check::that(same && listed > 100, "models list: filtered and sorted as a stable sort of the matches");
}

fn explorer_offset(out: u8[>..]&, v: u64) { out.append("0x"); format_uint(out, v, 16); }

fn ::test_gui_page_open() {
    gui_page_open_test::fill_index(game::ix);
    game::generation++;
    gui_page_open_test::places_in_order();
    gui_page_open_test::face_rows_in_order();
    gui_page_open_test::models_in_order();
    index::clear_index(game::ix);
    game::generation++;
}
