// The Explorer's navigation (Navigate, Back, Forward, Up, Refresh, Search
// All), its selection, Find in List, and keeping the tree in step with
// the game folder and its index.

import std;
import os;
import core.carve.kind;
import core.index.game_index;
import core.index.cache;
import core.index.indexer;
import gui.game;
import gui.stores.textmap;
import gui.stores.favorites;
import gui.stores.settings_stores;
import gui.stores.column_layout;
import gui.stores.hashnames;
import gui.explorer.tree;
import gui.explorer.textures;
import gui.explorer.rows;
import gui.explorer.gallery;
import gui.app_hooks;
namespace explorer;

let ENCRYPTED_TOC_NOTICE = "The archive's table of contents is encrypted and CrabForge does not decrypt it. Entries were located by scanning for compressed data: archive paths and file names from the table of contents are not available. Displayed names come from data inside each resource, or are generated.";

var current: i64 = -1;
// Status text set by actions: game::set_status clears its buffer, which
// the checker will not allow while an action still holds slices that might
// view it, so it is passed on once a frame (flush_status).
var pending_status: u8[..1024];
var status_pending = false;

fn status(s: const u8[:]) {
    pending_status.clear();
    pending_status.append(s[..min(s.len, 1024)]);
    status_pending = true;
}

fn flush_status() {
    if !status_pending { return; }
    status_pending = false;
    game::set_status(pending_status);
}

var back_stack: i64[>..<];
var forward_stack: i64[>..<];
var search: u8[..256];
var search_dirty_at: f64 = -1.0;
var selected: bool[>..];
var cur_row: i64 = -1;
var anchor: i64 = -1;
// Scroll the list to this row next frame; -1 for none.
var scroll_to: i64 = -1;

var seen_root: u8[>..];
var seen_generation: i64 = -1;
var seen_tags: i64 = -1;
var seen_visibility: i64 = -1;
var seen_hash_names: i64 = -1;
var started = false;
var index_prompted = false;

// Find in List.
var find_open = false;
var find_text: u8[..256];
var find_matches: i64[>..];
var find_pos: i64 = -1;
var find_status: u8[..64];

fn has_index() -> bool { game::ix.entries.len > 0 }

fn start() {
    if started { return; }
    started = true;
    stores::load_column_layout();
}

// Rows wait for the Explorer to show when something changes while it does not.
var rows_stale = false;

fn refresh_when(visible: bool) {
    if visible { refresh_keep_selection(); } else { rows_stale = true; }
}

// Called every frame, whatever mode shows: follows the game folder, the
// index, the texture stores and tag changes; `visible` while the Explorer
// is the page on screen.
fn sync(visible: bool) {
    start();
    if seen_root != game::root || nodes.len == 0 {
        seen_root.clear();
        seen_root.append(game::root);
        back_stack.clear();
        forward_stack.clear();
        current = -1;
        index_prompted = false;
        build_tree();
        load_texture_stores();
        seen_generation = -1;
        navigate(FILES, false);
    }
    if seen_generation != game::generation {
        seen_generation = game::generation;
        archive_rank.clear();
        apply_index();
        if has_index() && current == FILES { navigate(CATEGORIES, false); } else { refresh_when(visible); }
    }
    if poll_texture_stores() {
        apply_tree_filter();
        if current == FILES || (current >= 0 && nodes[current].kind == NK_DIRECTORY) { refresh_when(visible); }
    }
    if seen_tags != stores::tags_version || seen_visibility != stores::visibility_version || seen_hash_names != stores::hash_names_version {
        let first = seen_tags < 0;
        seen_tags = stores::tags_version;
        seen_visibility = stores::visibility_version;
        seen_hash_names = stores::hash_names_version;
        if !first {
            if trim(tree_filter).len > 0 { apply_tree_filter(); }
            refresh_when(visible);
        }
    }
    if visible && rows_stale { rows_stale = false; refresh_keep_selection(); }
    if search_dirty_at >= 0.0 && clock() - search_dirty_at >= 0.18 {
        search_dirty_at = -1.0;
        refresh();
    }
}

fn search_changed() {
    if current >= 0 && nodes[current].kind != NK_SEARCH { search_dirty_at = clock(); }
}

fn navigate(node: i64, record: bool) {
    if node < 0 || node >= nodes.len { return; }
    if record && current >= 0 && current != node {
        back_stack.push(current);
        forward_stack.clear();
    }
    current = node;
    expand_ancestors(node);
    if nodes[node].kind == NK_SEARCH { tree_selected = -1; } else { tree_selected = node; search.clear(); search_dirty_at = -1.0; }
    ext_filter.clear();
    choose_view(node);
    if nodes[node].kind == NK_ARCHIVE {
        status(str(node_name(nodes[node]), ": ", ENCRYPTED_TOC_NOTICE));
    }
    refresh();
}

fn can_back() -> bool { back_stack.len > 0 }
fn can_forward() -> bool { forward_stack.len > 0 }

fn go_back() {
    if back_stack.len == 0 || current < 0 { return; }
    forward_stack.push(current);
    navigate(back_stack.pop(), false);
}

fn go_forward() {
    if forward_stack.len == 0 || current < 0 { return; }
    back_stack.push(current);
    navigate(forward_stack.pop(), false);
}

fn go_up() {
    if current >= 0 && nodes[current].parent >= 0 { navigate(nodes[current].parent, true); }
}

// GlobalSearch: a search node over the whole index.
fn search_all() {
    let q = trim(search);
    if q.len == 0 { return; }
    if !has_index() {
        status("Global search needs the index (Index > Load or Build).");
        return;
    }
    let node = new_node(NK_SEARCH, str("Search \"", q, "\""), -1);
    nodes[node].path_at = add_text(q);
    nodes[node].path_len = q.len;
    navigate(node, true);
}

fn sort_by(column: i64) {
    if sort_column == column { sort_desc = !sort_desc; } else { sort_column = column; sort_desc = false; }
    refresh();
}

fn clear_selection() {
    selected.clear();
    selected.resize(rows.len, false);
    cur_row = -1;
    anchor = -1;
}

fn refresh() {
    if current < 0 { all_rows.clear(); rows.clear(); clear_selection(); return; }
    let filter = if nodes[current].kind == NK_SEARCH { search[0..0] } else { trim(search) };
    all_total = build_rows(current, filter, all_rows);
    update_chips();
    apply_extension_filter();
    clear_selection();
    if find_open { update_find(false); }
    if nodes[current].kind == NK_ARCHIVE && !has_children(current) {
        status("Build the index (Index > Build index) to browse this archive.");
    }
}

fn same_row(a: Row, b: Row) -> bool { a.kind == b.kind && a.ref == b.ref }

// Tag changes rebuild the rows (labels can change what a filter matches)
// but keep the row the user is on.
fn refresh_keep_selection() {
    let had = cur_row >= 0 && cur_row < rows.len;
    let keep = if had { rows[cur_row] } else { Row { kind: -1, ref: -1 } };
    refresh();
    if had {
        for r, i in rows { if same_row(r, keep) { select_only(i); break; } }
    }
}

fn select_extension(key: const u8[:]) {
    if ext_filter == key { return; }
    ext_filter.clear();
    ext_filter.append(key);
    apply_extension_filter();
    clear_selection();
}

fn select_only(i: i64) {
    for &s in selected { s = false; }
    if i >= 0 && i < rows.len {
        selected[i] = true;
        cur_row = i;
        anchor = i;
        scroll_to = i;
        selection_changed();
    }
}

fn click_row(i: i64, ctrl: bool, shift: bool) {
    if i < 0 || i >= rows.len { return; }
    if shift && anchor >= 0 {
        for &s in selected { s = false; }
        for k in min(anchor, i)..max(anchor, i) + 1 { selected[k] = true; }
        cur_row = i;
    } else if ctrl {
        selected[i] = !selected[i];
        cur_row = i;
        anchor = i;
    } else {
        select_only(i);
        return;
    }
    selection_changed();
}

// OnSelectedRowChanged loaded audio and video into the preview pane; the
// Explorer page's pane column does it when it next draws (preview_row).
fn selection_changed() {}

// The selected rows in list order, or the current row when none is.
fn selected_rows() -> Row[>..] {
    var out: Row[>..] = [];
    for s, i in selected { if s { out.push(rows[i]); } }
    if out.len == 0 && cur_row >= 0 && cur_row < rows.len { out.push(rows[cur_row]); }
    return out;
}

fn current_row(out: Row&) -> bool {
    if cur_row < 0 || cur_row >= rows.len { return false; }
    out = rows[cur_row];
    return true;
}

// StepExplorerFile: the next file (not folder) up or down.
fn step_file(delta: i64) {
    if rows.len == 0 { return; }
    var at = if cur_row >= 0 { cur_row } else if delta > 0 { -1 } else { rows.len };
    at += delta;
    while at >= 0 && at < rows.len {
        if rows[at].kind != RK_FOLDER { select_only(at); return; }
        at += delta;
    }
}

// --- Find in List ---

fn open_find() {
    find_open = true;
    update_find(false);
}

fn close_find() {
    find_open = false;
    find_matches.clear();
    find_pos = -1;
    find_status.clear();
}

fn row_matches(r: Row, needle: const u8[:]) -> bool {
    var name: u8[>..] = [];
    row_name(name, r);
    if stores::contains_ci(name, needle) { return true; }
    let t = row_tags(r);
    var display: u8[>..] = [];
    row_display(display, r, t);
    if stores::contains_ci(display, needle) { return true; }
    let resolved = row_resolved(r);
    if resolved.len > 0 && stores::contains_ci(resolved, needle) { return true; }
    var offset: u8[>..] = [];
    row_offset(offset, r);
    return offset.len > 0 && stores::contains_ci(offset, needle);
}

fn update_find(jump_to_nearest: bool) {
    find_matches.clear();
    find_pos = -1;
    find_status.clear();
    let needle = trim(find_text);
    if needle.len == 0 { return; }
    for r, i in rows { if row_matches(r, needle) { find_matches.push(i); } }
    if find_matches.len == 0 { find_status.append("0 matches"); return; }
    if jump_to_nearest {
        let from = max(0, cur_row);
        var hit = 0;
        for m, k in find_matches { if m >= from { hit = k; break; } }
        find_pos = hit;
        select_find(find_pos);
    } else {
        var s: u8[>..] = [];
        index::format_n0(s, find_matches.len);
        s.append(" match(es)");
        find_status.append(s[..min(s.len, 64)]);
    }
}

fn jump_find(delta: i64) {
    if find_matches.len == 0 { update_find(true); return; }
    find_pos = (find_pos + delta) % find_matches.len;
    select_find(find_pos);
}

fn select_find(pos: i64) {
    if pos < 0 || pos >= find_matches.len { return; }
    select_only(find_matches[pos]);
    var s: u8[>..] = [];
    index::format_n0(s, pos + 1);
    s.append(" / ");
    index::format_n0(s, find_matches.len);
    find_status.clear();
    find_status.append(s[..min(s.len, 64)]);
}

// --- index ---

// LoadIndexAsync: the caches only, never indexing.
fn load_index() {
    if !is_dir(game::root) { return; }
    if game::index_dir.len == 0 { index::default_index_dir(game::index_dir); }
    status("Loading index...");
    index::load_cached(game::ix, game::root, game::index_dir);
    game::generation++;
    if game::ix.entries.len == 0 {
        status("No index for this folder yet. Use Index > Build index (one-time scan, cached per archive).");
    } else {
        var s: u8[>..] = [];
        s.append("Index loaded: ");
        index::format_n0(s, game::ix.entries.len);
        s.append(" entries found by scanning (tables of contents are encrypted and not decrypted; names come from resource data or are generated).");
        status(s);
    }
}

fn build_index() {
    if !is_dir(game::root) { status("Open the game folder first."); return; }
    game::start_indexing();
}

// View > Columns > Reset Columns: every list's columns, not only these.
fn reset_columns() {
    stores::reset_column_layout();
    stores::save_column_layout();
}
