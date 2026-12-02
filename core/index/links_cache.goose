// World's LOD links on disk beside the index snapshot, so an open after the
// first has every block's anchors before its first chunk and nothing
// streams twice. Like the snapshot it names every archive and cache file it
// was made from and counts only while they are all unchanged.
//
// Layout: "CFLK", version, the index's entry count, then Goose to_bytes
// images of the game state's stamps and text, and of the links' columns.

import std;
import os;
import vec;
import core.bytes;
import core.fsutil;
import core.hashing.joaat;
import core.index.game_index;
import core.index.snapshot;
namespace index;

let LINKS_MAGIC = "CFLK";
let LINKS_VERSION: u32 = 2;
let LINKS_HEAD = 16;

// Per block row: its anchors (anchors[first[k]..first[k + 1]]) and grown
// bounds; and every streaming cell the anchors bin differently
// (world::cell_key).
root struct LinksColumns {
    rows: i64[>..] = [],
    first: i64[>..] = [],
    anchors: float2[>..] = [],
    bounds: float4[>..] = [],
    changed: u64[>..] = [],
}

// <index dir>/lodlinks_<joaat of the game root, hex>.cflinks
fn links_path(out: u8[>..]&, index_dir: const u8[:], game_root: const u8[:]) {
    var name: u8[>..] = [];
    name.append("lodlinks_");
    format_uint(name, hashing::joaat(game_root), 16, 8, '0');
    name.append(".cflinks");
    fsutil::join(out, index_dir, name);
}

fn save_links(c: const LinksColumns&, entries: i64, game_root: const u8[:], index_dir: const u8[:]) -> bool {
    var st = GameState { .. };
    game_state(st, game_root, index_dir);
    var out: u8[>..] = [];
    out.append(LINKS_MAGIC);
    put_u32(out, LINKS_VERSION);
    put_u64(out, entries as u64);
    to_bytes(st.stamps, out);
    to_bytes(st.text, out);
    to_bytes(c.rows, out);
    to_bytes(c.first, out);
    to_bytes(c.anchors, out);
    to_bytes(c.bounds, out);
    to_bytes(c.changed, out);
    var path: u8[>..] = [];
    links_path(path, index_dir, game_root);
    return write_file_atomic(path, out);
}

// Reads the next to_bytes image at `at` into `col`; false when it is not one.
fn next_image<T>(b: const u8[:], at: i64&, col: T[>..]&) -> bool {
    if at >= b.len { return false; }
    let len, head = parse_uleb(b[at..]);
    if head == 0 || len > b.len - at - head { return false; }
    let part, ok = from_bytes<T[>..]>(b[at..at + head + len]);
    if !ok { return false; }
    col.append(part);
    at += head + len;
    return true;
}

// Fills `c` from the file when it was made for an index of `entries` rows
// from exactly the archives and caches there are now; false (and `c` left
// empty) otherwise, a corrupt or foreign file included.
fn load_links(c: LinksColumns&, entries: i64, game_root: const u8[:], index_dir: const u8[:]) -> bool {
    c.rows.clear(); c.first.clear(); c.anchors.clear(); c.bounds.clear(); c.changed.clear();
    var path: u8[>..] = [];
    links_path(path, index_dir, game_root);
    var b: u8[>..] = [];
    if !file_exists(path) || !read_file(path, b) || b.len < LINKS_HEAD || b[..4] != LINKS_MAGIC { return false; }
    if bytes::u32le(b, 4) != LINKS_VERSION || bytes::u64le(b, 8) != entries as u64 { return false; }
    var then = GameState { .. };
    var at: i64 = LINKS_HEAD;
    if !next_image(b, at, then.stamps) || !next_image(b, at, then.text) { return false; }
    var now = GameState { .. };
    game_state(now, game_root, index_dir);
    var good = then.text == now.text && then.stamps == now.stamps
        && next_image(b, at, c.rows) && next_image(b, at, c.first) && next_image(b, at, c.anchors)
        && next_image(b, at, c.bounds) && next_image(b, at, c.changed)
        && c.first.len == c.rows.len + 1 && c.bounds.len == c.rows.len;
    if good {
        for k in c.rows.len {
            if c.rows[k] < 0 || c.rows[k] >= entries || c.first[k] > c.first[k + 1] { good = false; }
        }
        good = good && (c.first.len == 0 || c.first[c.first.len - 1] == c.anchors.len);
    }
    if !good { c.rows.clear(); c.first.clear(); c.anchors.clear(); c.bounds.clear(); c.changed.clear(); }
    return good;
}
