// The Explorer's file list (RowItem, BuildRows, the extension chips): what
// a node lists, filtered, sorted and capped (MAX_ROWS, MAX_AUDIO_ROWS), and
// the text of each row's columns, worked out only for the rows on screen.

import std;
import dictionary;
import core.netfmt;
import core.carve.kind;
import core.world.ordinal;
import core.index.asset_category;
import core.index.game_index;
import core.ttpf.texture;
import gui.game;
import gui.icons;
import gui.stores.textmap;
import gui.stores.favorites;
import gui.stores.hashnames;
import gui.stores.settings_stores;
import gui.explorer.tree;
import gui.explorer.textures;
import gui.viewer.thumbs;
namespace explorer;

let MAX_ROWS = 50000;
// Audio categories list more: a game has far more sound banks than other files.
let MAX_AUDIO_ROWS = 200000;

let RK_FOLDER = 0;
let RK_ENTRY = 1;
let RK_TEXTURE = 2;
let RK_FAVORITE = 3;    // a favorite the loaded index and stores do not have

let COL_NAME = 0;
let COL_TYPE = 1;
let COL_SIZE = 2;
let COL_LOCATION = 3;

struct Row { kind: i64, ref: i64, number: i64 = 0 }

struct Chip { key: u8[..16], count: i64 }

var all_rows: Row[>..];
var all_total: i64 = 0;
var rows: Row[>..];
var chips: Chip[>..];
var ext_filter: u8[..16];
var items_text: u8[>..];
var sort_column: i64 = 0;
var sort_desc = false;

fn entry(i: i64) -> index::Entry { game::ix.entries[i] }

// RowItem.FormatSize, with .NET's "F2" and "F1" (ties to even).
fn format_size(out: u8[>..]&, b: u64) {
    if b >= 1 << 30 { netfmt::fixed(out, b / ((1 << 30) as f64), 2); out.append(" GB"); }
    else if b >= 1 << 20 { netfmt::fixed(out, b / ((1 << 20) as f64), 1); out.append(" MB"); }
    else if b >= 1 << 10 { netfmt::fixed(out, b / 1024.0, 1); out.append(" KB"); }
    else { format(out, b, " B"); }
}

fn hex_offset(out: u8[>..]&, v: u64) { out.append("0x"); format_uint(out, v, 16); }

// RowItem.TypeOf.
fn type_of(out: u8[>..]&, e: index::Entry) {
    match e.kind {
        Audio => out.append("Audio (AWC)"),
        Video => out.append("Video (Bink 2)"),
        Shader => out.append("Shader cache (PS09)"),
        Xml => out.append("XML"),
        Text => out.append("Text"),
        Pso => out.append("PSO"),
        Rbf => out.append("RBF"),
        Gfx => out.append("Scaleform GFX"),
        Png => out.append("PNG image"),
        Dds => out.append("DDS image"),
        _ => {
            if e.tag == "dr" { out.append("Drawable"); }
            else if e.tag == "ft" { out.append("Fragment"); }
            else if e.tag == "td" { out.append("Texture dictionary"); }
            else if e.tag == "it" { out.append("Interior"); }
            else if e.tag == "mp" { out.append("Map placement"); }
            else if e.tag.len > 0 { format(out, "Resource .#", e.tag); }
            else if e.kind == carve::Kind.Resource { format(out, "Resource r", e.sub); }
            else if e.kind == carve::Kind.RageObj { out.append("RAGE object"); }
            else { out.append("Binary"); }
        },
    }
}

fn entry_glyph(e: index::Entry) -> const u8[:] {
    match e.kind {
        Audio => icons::FILE_AUDIO,
        Video => icons::FILE_VIDEO,
        Shader => icons::CPU,
        Xml, Text, Pso, Rbf => icons::FILE_CODE,
        Png, Dds => icons::FILE_IMAGE,
        _ => if index::is_model(e.category) { icons::BOX } else { icons::FILE },
    }
}

fn folder_type(kind: i64) -> const u8[:] {
    match kind { NK_ARCHIVE => "RPF9 archive", NK_TEXTURE_STORE => "TTPF store", _ => "Folder" }
}

fn tex_of(r: Row) -> ttpf::TtpfTexture { textures[r.ref] }

fn store_of_texture(t: i64) -> i64 {
    for s, i in tex_stores { if t >= s.first && t < s.first + s.count { return i; } }
    return -1;
}

fn file_name(path: const u8[:]) -> const u8[:] {
    var cut = 0;
    for c, i in path { if c == '/' || c == '\\' { cut = i + 1; } }
    return path[cut..];
}

fn fav_packed(r: Row) -> const u8[:] { stores::item_value(stores::favorites, stores::favorites.items[r.ref]) }

// RowItem.Name.
fn row_name(out: u8[>..]&, r: Row) {
    match r.kind {
        RK_FOLDER => out.append(node_name(nodes[r.ref])),
        RK_ENTRY => out.append(index::display(game::ix, entry(r.ref))),
        RK_TEXTURE => format_uint(out, tex_of(r).hash, 16, 16, '0'),
        _ => out.append(stores::fav_field(fav_packed(r), stores::FAV_ORIGINAL)),
    }
}

fn row_type(out: u8[>..]&, r: Row) {
    match r.kind {
        RK_FOLDER => out.append(folder_type(nodes[r.ref].kind)),
        RK_ENTRY => type_of(out, entry(r.ref)),
        RK_TEXTURE => { let t = tex_of(r); format(out, "Texture ", ttpf::format_name(t), " ", t.width, "x", t.height); },
        _ => out.append(stores::fav_field(fav_packed(r), stores::FAV_TYPE)),
    }
}

fn row_size(r: Row) -> u64 {
    match r.kind {
        RK_FOLDER => 0,
        RK_ENTRY => entry(r.ref).size,
        RK_TEXTURE => tex_of(r).size,
        _ => stores::fav_size(fav_packed(r)),
    }
}

// RowItem.SizeText.
fn row_size_text(out: u8[>..]&, r: Row) {
    if r.kind == RK_FOLDER {
        let n = nodes[r.ref].count;
        if n >= 0 { index::format_n0(out, n); out.append(" items"); }
        return;
    }
    format_size(out, row_size(r));
}

fn row_location(out: u8[>..]&, r: Row) {
    match r.kind {
        RK_FOLDER => {},
        RK_ENTRY => out.append(index::archive_path(game::ix, entry(r.ref))),
        RK_TEXTURE => { let s = store_of_texture(r.ref); if s >= 0 { out.append(file_name(store_path(tex_stores[s]))); } },
        _ => out.append(stores::fav_field(fav_packed(r), stores::FAV_LOCATION)),
    }
}

fn row_offset(out: u8[>..]&, r: Row) {
    if r.kind == RK_ENTRY { hex_offset(out, entry(r.ref).offset); }
    else if r.kind == RK_TEXTURE { hex_offset(out, tex_of(r).virt); }
}

fn row_glyph(r: Row) -> const u8[:] {
    match r.kind {
        RK_FOLDER => node_glyph(nodes[r.ref].kind),
        RK_ENTRY => entry_glyph(entry(r.ref)),
        RK_TEXTURE => icons::IMAGE,
        _ => icons::FILE,
    }
}

// FavoritesStore.KeyOf(row): a folder's tree path, an entry's archive and
// offset, a texture's store and hash.
fn row_key(out: u8[>..]&, r: Row) {
    match r.kind {
        RK_FOLDER => node_path(out, r.ref),
        RK_ENTRY => { let e = entry(r.ref); stores::key_of_entry(out, index::archive_path(game::ix, e), e.offset); },
        RK_TEXTURE => { let s = store_of_texture(r.ref); if s >= 0 { stores::key_of_texture(out, store_path(tex_stores[s]), tex_of(r).hash, game::root); } },
        _ => out.append(stores::item_key(stores::favorites, stores::favorites.items[r.ref])),
    }
}

// HashNamesStore's name for a texture row, else empty.
fn row_resolved(r: Row) -> const u8[:] {
    if r.kind != RK_TEXTURE { return stores::hash_names.text[0..0]; }
    var hex: u8[>..] = [];
    format_uint(hex, tex_of(r).hash, 16, 16, '0');
    return stores::hash_name(hex);
}

// CategoryKeyOf: the tag visibility category a row belongs to; empty for none.
fn row_category_key(r: Row) -> const u8[:] {
    match r.kind {
        RK_ENTRY => stores::CATEGORY_KEYS[world::ord(entry(r.ref).category)],
        RK_TEXTURE => stores::TEXTURES_CATEGORY_KEY,
        RK_FOLDER => stores::FOLDERS_CATEGORY_KEY,
        _ => "",
    }
}

// What AnnotateFavorite works out for a row on screen.
struct Tags { favorite: bool, label: u8[..512], color: u8[..16] }

fn row_tags(r: Row) -> Tags {
    var t = Tags { favorite: false, label: [], color: [] };
    var key: u8[>..] = [];
    row_key(key, r);
    let cat = row_category_key(r);
    let enabled = cat.len == 0 || stores::category_enabled(cat);
    let names = stores::show_custom_names && enabled;
    let colors = stores::show_color_tags && enabled;
    fn put(label: const u8[:]) { t.label.append(label[..min(label.len, 512)]); }
    if r.kind == RK_FOLDER {
        if names { put(node_note(r.ref)); }
        t.favorite = stores::is_favorite(key);
    } else {
        let p, fav = stores::favorite(key);
        if fav {
            t.favorite = true;
            if names { put(stores::fav_field(p, stores::FAV_LABEL)); }
        } else if names {
            put(stores::label_of(key));
        }
    }
    if colors {
        let c = stores::color_of(key);
        t.color.append(c[..min(c.len, 16)]);
    }
    return t;
}

// RowItem.DisplayName.
fn row_display(out: u8[>..]&, r: Row, t: const Tags&) {
    var name: u8[>..] = [];
    row_name(name, r);
    if r.kind == RK_FOLDER {
        out.append(name);
        if t.label.len > 0 { format(out, "  \xc2\xb7  ", t.label); }
        return;
    }
    if t.label.len > 0 && t.label != name { format(out, t.label, "  [", name, "]"); return; }
    let resolved = row_resolved(r);
    if resolved.len > 0 && resolved != name { format(out, resolved, "  [", name, "]"); return; }
    out.append(name);
}

// --- building ---

fn name_less(a: i64, b: i64) -> bool {
    let ea = entry(a);
    let eb = entry(b);
    let c = stores::compare_ci(index::name(game::ix, ea), index::name(game::ix, eb));
    if c != 0 { return c < 0; }
    return compare(ea.tag, eb.tag) < 0;
}

var archive_rank: i64[>..];

fn rank_archives() {
    var order: i64[>..] = [];
    for i in game::ix.archives.len { order.push(i); }
    fn path_of(i: i64) -> const u8[:] {
        let a = game::ix.archives[i];
        return game::ix.names[(a.path_at as i64)..a.path_at as i64 + a.path_len];
    }
    stable_sort(order) { a, b => stores::compare_ci(path_of(a), path_of(b)) < 0 };
    archive_rank.clear();
    archive_rank.resize(order.len, 0);
    for a, r in order { archive_rank[a] = r; }
}

fn location_less(a: i64, b: i64) -> bool {
    let ea = entry(a);
    let eb = entry(b);
    let ra = archive_rank[ea.archive];
    let rb = archive_rank[eb.archive];
    if ra != rb { return ra < rb; }
    return ea.offset < eb.offset;
}

fn type_key(e: index::Entry) -> u64 {
    var h: u64 = 14695981039346656037;
    h ^= world::ord(e.kind);
    h *= 1099511628211;
    for c in e.tag { h ^= c; h *= 1099511628211; }
    h ^= 0xff;
    h *= 1099511628211;
    for c in e.sub { h ^= c; h *= 1099511628211; }
    return h;
}

// Sorts entries by their type text: each distinct type ranked once.
fn sort_by_type(matched: i64[>..]&, desc: bool) {
    var rank_of = dictionary<u64, i64> {};
    var kinds: i64[>..] = [];
    var texts: u8[>..] = [];
    var spans: i64[>..] = [];
    for i in matched {
        let k = type_key(entry(i));
        if rank_of.contains(k) { continue; }
        rank_of.insert(k, kinds.len);
        kinds.push(i);
        spans.push(texts.len);
        type_of(texts, entry(i));
        spans.push(texts.len);
    }
    var order: i64[>..] = [];
    for k in kinds.len { order.push(k); }
    stable_sort(order) { a, b => stores::compare_ci(texts[spans[2 * a]..spans[2 * a + 1]], texts[spans[2 * b]..spans[2 * b + 1]]) < 0 };
    for k, r in order { rank_of.insert(type_key(entry(kinds[k])), r); }
    var keyed: i64[>..] = [];
    for i in matched {
        let r = rank_of.get(type_key(entry(i)));
        keyed.push(if r { r } else { 0 });
    }
    var idx: i64[>..] = [];
    for k in matched.len { idx.push(k); }
    stable_sort(idx) { a, b => keyed[a] < keyed[b] };
    var sorted: i64[>..] = [];
    for k in idx { sorted.push(matched[k]); }
    if desc { reverse(sorted); }
    matched.clear();
    matched.append(sorted);
}

fn row_less(a: Row, b: Row, column: i64) -> bool {
    match column {
        COL_TYPE => {
            var x: u8[>..] = [];
            var y: u8[>..] = [];
            row_type(x, a);
            row_type(y, b);
            stores::compare_ci(x, y) < 0
        },
        COL_SIZE => row_size(a) < row_size(b),
        COL_LOCATION => {
            var x: u8[>..] = [];
            var y: u8[>..] = [];
            row_location(x, a);
            row_location(y, b);
            stores::compare_ci(x, y) < 0
        },
        _ => {
            var x: u8[>..] = [];
            var y: u8[>..] = [];
            row_name(x, a);
            row_name(y, b);
            stores::compare_ci(x, y) < 0
        },
    }
}

fn sort_rows(list: Row[:], column: i64, desc: bool) {
    stable_sort(list) { a, b => if desc { row_less(b, a, column) } else { row_less(a, b, column) } };
}

fn tagged_with(key: const u8[:], needle: const u8[:]) -> bool {
    let p, fav = stores::favorite(key);
    if fav && stores::contains_ci(stores::fav_field(p, stores::FAV_LABEL), needle) { return true; }
    return stores::contains_ci(stores::label_of(key), needle);
}

// BuildRows: the node's folders, then its files, `total` counting the
// files past the cap.
fn build_rows(node: i64, filter: const u8[:], out: Row[>..]&) -> i64 {
    out.clear();
    var c = nodes[node].first_child;
    while c >= 0 {
        if filter.len == 0 || stores::contains_ci(node_name(nodes[c]), filter) { out.push(Row { kind: RK_FOLDER, ref: c }); }
        c = nodes[c].next;
    }
    sort_rows(out, sort_column, sort_desc);
    let n = nodes[node];
    let cap = if n.category == world::ord(index::Category.Audio) { MAX_AUDIO_ROWS } else { MAX_ROWS };
    let room = max(0, cap - out.len);
    let folders = out.len;

    if n.kind == NK_TEXTURE_STORE && n.store >= 0 {
        let s = tex_stores[n.store];
        var tex: Row[>..] = [];
        for k in s.first..s.first + s.count {
            let t = textures[k];
            var hex: u8[>..] = [];
            format_uint(hex, t.hash, 16, 16, '0');
            if filter.len == 0 || stores::contains_ci(hex, filter) || stores::contains_ci(ttpf::format_name(t), filter)
               || stores::contains_ci(stores::hash_name(hex), filter) {
                tex.push(Row { kind: RK_TEXTURE, ref: k });
            }
        }
        sort_rows(tex, sort_column, sort_desc);
        out.append(tex[..min(tex.len, room)]);
        return folders + tex.len;
    }

    let search = n.kind == NK_SEARCH;
    let needle = if search { node_rel(n) } else { filter };
    let tags = stores::favorites.count + stores::labels.count > 0;
    var matched: i64[>..] = [];
    fn consider(i: i64) {
        if needle.len == 0 || stores::contains_ci(index::name(game::ix, entry(i)), needle) { matched.push(i); return; }
        if tags {
            let e = entry(i);
            var key: u8[>..] = [];
            stores::key_of_entry(key, index::archive_path(game::ix, e), e.offset);
            if tagged_with(key, needle) { matched.push(i); }
        }
    }
    if search { for i in game::ix.entries.len { consider(i); } }
    else { for i in entries_of(node) { consider(i); } }
    let total = folders + matched.len;

    if sort_column == COL_TYPE {
        sort_by_type(matched, sort_desc);
    } else if sort_column == COL_SIZE {
        stable_sort(matched) { a, b => if sort_desc { entry(b).size < entry(a).size } else { entry(a).size < entry(b).size } };
    } else if sort_column == COL_LOCATION {
        if archive_rank.len != game::ix.archives.len { rank_archives(); }
        stable_sort(matched) { a, b => if sort_desc { location_less(b, a) } else { location_less(a, b) } };
    } else {
        stable_sort(matched) { a, b => if sort_desc { name_less(b, a) } else { name_less(a, b) } };
    }
    for i in matched[..min(matched.len, room)] { out.push(Row { kind: RK_ENTRY, ref: i }); }
    return total;
}

fn path_extension(name: const u8[:]) -> const u8[:] {
    var dot = -1;
    for c, i in name {
        if c == '.' { dot = i; }
        if c == '/' || c == '\\' { dot = -1; }
    }
    if dot < 0 || dot == name.len - 1 { return name[0..0]; }
    return name[dot..];
}

fn kind_extension(k: carve::Kind) -> const u8[:] {
    match k {
        Audio => ".awc", Video => ".bk2", Png => ".png", Dds => ".dds", Xml => ".xml", Text => ".txt",
        Pso => ".pso", Rbf => ".rbf", Gfx => ".gfx", Shader => ".psocache", RageObj => ".rage", _ => ".bin",
    }
}

// ExtensionKeyOf, lower-cased; empty for a folder or no extension.
fn extension_key(r: Row) -> u8[..16] {
    var out: u8[..16] = [];
    if r.kind == RK_FOLDER { return out; }
    if r.kind == RK_TEXTURE { out.append(".ttpf"); return out; }
    var name: u8[>..] = [];
    row_name(name, r);
    if r.kind == RK_ENTRY {
        let e = entry(r.ref);
        if e.tag.len > 0 { out.push('#'); for c in e.tag { out.push(stores::ascii_lower(c)); } return out; }
        let ext = path_extension(name);
        if ext.len > 0 && ext.len <= 12 { for c in ext { out.push(stores::ascii_lower(c)); } return out; }
        out.append(kind_extension(e.kind));
        return out;
    }
    let ext = path_extension(name);
    for c in ext[..min(ext.len, 16)] { out.push(stores::ascii_lower(c)); }
    return out;
}

fn update_chips() {
    chips.clear();
    var counts = dictionary<u8[..16], i64> {};
    var keys: u8[..16][>..] = [];
    var has_folders = false;
    for r in all_rows {
        if r.kind == RK_FOLDER { has_folders = true; continue; }
        let k = extension_key(r);
        if k.len == 0 { continue; }
        if !counts.contains(k) { keys.push(k); }
        counts.update(k, 0) { it += 1; };
    }
    if keys.len < 2 && !(keys.len >= 1 && has_folders) { ext_filter.clear(); return; }
    var order: i64[>..] = [];
    for k in keys.len { order.push(k); }
    fn count_of(k: i64) -> i64 { let c = counts.get(keys[k]); return if c { c } else { 0 }; }
    stable_sort(order) { a, b =>
        let ca = count_of(a);
        let cb = count_of(b);
        if ca != cb { ca > cb } else { stores::compare_ci(keys[a], keys[b]) < 0 }
    };
    var found = ext_filter.len == 0;
    chips.push(Chip { key: [], count: all_rows.len });
    for k in order[..min(order.len, 12)] {
        chips.push(Chip { key: keys[k], count: count_of(k) });
        if keys[k] == ext_filter { found = true; }
    }
    if !found { ext_filter.clear(); }
}

fn apply_extension_filter() {
    viewer::reset_thumbnails();
    rows.clear();
    var shown_total = all_total;
    if ext_filter.len == 0 {
        rows.append(all_rows);
    } else {
        for r in all_rows { if extension_key(r) == ext_filter { rows.push(r); } }
        shown_total = rows.len;
    }
    var num = 0;
    for &r in rows { if r.kind != RK_FOLDER { num++; r.number = num; } }
    items_text.clear();
    index::format_n0(items_text, shown_total);
    items_text.append(" items");
    if shown_total > rows.len {
        items_text.append(" (");
        index::format_n0(items_text, rows.len);
        items_text.append(" shown, refine with search)");
    }
}

// --- finding a favorite's row by its key ---

fn archive_row_by_path(path: const u8[:]) -> i64 {
    for a, i in game::ix.archives {
        if game::ix.names[(a.path_at as i64)..a.path_at as i64 + a.path_len] == path { return i; }
    }
    return -1;
}

// The index entry an "archive@0xoffset" key names, or -1.
fn entry_for_key(key: const u8[:]) -> i64 {
    let at = rfind(key, "@0x");
    if at < 0 { return -1; }
    let offset, ok = parse_uint(key[at + 3..], 16);
    if !ok { return -1; }
    let a = archive_row_by_path(key[..at]);
    if a < 0 { return -1; }
    let arc = game::ix.archives[a];
    for i in arc.first_entry..arc.first_entry + arc.entry_count {
        if i < game::ix.entries.len && entry(i).offset == offset { return i; }
    }
    return -1;
}

// The texture a "store#hash" key names, or -1.
fn texture_for_key(key: const u8[:]) -> i64 {
    let at = rfind(key, "#");
    if at < 0 { return -1; }
    let hash, ok = parse_uint(key[at + 1..], 16);
    if !ok { return -1; }
    for s in tex_stores {
        var k: u8[>..] = [];
        stores::key_of_texture(k, store_path(s), hash, game::root);
        if k != key { continue; }
        for t in s.first..s.first + s.count { if textures[t].hash == hash { return t; } }
    }
    return -1;
}

// The row a favorite shows as: its entry or texture when loaded.
fn favorite_row(item: i64) -> Row {
    let key = stores::item_key(stores::favorites, stores::favorites.items[item]);
    let e = entry_for_key(key);
    if e >= 0 { return Row { kind: RK_ENTRY, ref: e }; }
    let t = texture_for_key(key);
    if t >= 0 { return Row { kind: RK_TEXTURE, ref: t }; }
    return Row { kind: RK_FAVORITE, ref: item };
}
