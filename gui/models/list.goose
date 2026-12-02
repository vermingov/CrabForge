// ModelsViewModel.cs: every indexed 3D model resource in the model
// categories, grouped by category, searched and sorted for the Models tab.
// The page itself is gui/pages/models.goose.

import std;
import core.netfmt;
import core.index.game_index;
import core.index.asset_category;
import core.world.ordinal;
import gui.game;
import gui.icons;
import gui.audio.text;
import gui.audio.rows;
import gui.audio.tags;
import gui.explorer.rows;
namespace modelsview;

// The groups after All Models, in the C#'s order.
let CATEGORIES = [index::Category.Props, index::Category.Vehicles, index::Category.Weapons, index::Category.Characters,
                  index::Category.Animals, index::Category.Clothing, index::Category.AirSea, index::Category.OtherModels];
let GROUP_COUNT = 9;

let SORT_OPTIONS = ["Name", "Type", "Size (Largest)", "Location"];
let SORT_NAME = 0;
let SORT_TYPE = 1;
let SORT_SIZE = 2;
let SORT_LOCATION = 3;

let EMPTY_INFO = "No indexed 3D model resources.";

// A row: the index row, its DisplayName and Type in `text`, and its tags.
struct Item {
    row: i64,
    disp_at: i64,
    disp_len: i64,
    type_at: i64,
    type_len: i64,
    favorite: bool,
    has_color: bool,
    color: u32,
    mark: bool,                 // one of the selected rows
}

var items: Item[>..];
var text: u8[>..];
var filtered: i64[>..];         // rows of `items`, in list order
var order: i64[>..];            // every row of `items`, in sort_by's order
var order_sort: i64 = -1;       // the sort `order` is in, -1 when stale
var counts: i64[9] = [0; 9];
var group: i64 = 0;             // 0 All Models, k CATEGORIES[k - 1]
var selected: i64 = -1;         // the current item, a row of `items`
var anchor: i64 = -1;

var search: u8[..256] = [];
var search_applied: u8[..256] = [];
var search_due = 0.0;
var sort_by = SORT_NAME;

var list_info: u8[>..] = "Open the Models tab after indexing to browse 3D resources.";
var built_generation: i64 = -1;
var tags_seen: i64 = -1;

// ModelsViewModel.IsModelCategory: the model categories but World / Map.
fn is_model_category(c: index::Category) -> bool {
    for k in CATEGORIES { if k == c { return true; } }
    return false;
}

fn group_name(g: i64) -> const u8[:] { if g == 0 { "All Models" } else { index::label(CATEGORIES[g - 1]) } }

// "Indexed vehicles resources": Categorizer.Label lower-cased, as the C# wrote it.
fn group_tip(out: u8[>..]&, g: i64) {
    if g == 0 { out.append("Every indexed 3D model resource in the selected categories"); return; }
    var label: u8[>..] = [];
    label.append(index::label(CATEGORIES[g - 1]));
    to_lower(label);
    format(out, "Indexed ", label, " resources");
}

// ModelsViewModel.GlyphFor's Segoe glyphs on Windows, Lucide's elsewhere.
fn group_glyph(g: i64) -> const u8[:] {
    if g == 0 { return icons::MODELS; }
    return match CATEGORIES[g - 1] {
        Vehicles => icons::MODELS_VEHICLES,
        Weapons => icons::MODELS_WEAPONS,
        Characters => icons::MODELS_CHARACTERS,
        Animals => icons::MODELS_ANIMALS,
        Clothing => icons::MODELS_CLOTHING,
        AirSea => icons::MODELS_AIR_SEA,
        _ => icons::MODELS,
    };
}

fn entry(it: Item) -> index::Entry { game::ix.entries[it.row] }
fn display(it: Item) -> const u8[:] { text[it.disp_at..it.disp_at + it.disp_len] }
fn type_text(it: Item) -> const u8[:] { text[it.type_at..it.type_at + it.type_len] }
fn location(it: Item) -> const u8[:] { index::archive_path(game::ix, entry(it)) }

// The selected index row, -1 for none.
fn selected_row() -> i64 { if selected >= 0 && selected < items.len { items[selected].row } else { -1 } }

// Activate: the list built again when the index changed since.
fn activate() {
    if built_generation == game::generation { return; }
    built_generation = game::generation;
    items.clear();
    selected = -1;
    anchor = -1;
    for e, r in game::ix.entries {
        if is_model_category(e.category) {
            items.push(Item { row: r, disp_at: 0, disp_len: 0, type_at: 0, type_len: 0, favorite: false, has_color: false,
                              color: 0, mark: false });
        }
    }
    annotate();
    update_counts();
    apply_filter();
}

// AnnotateFavorite on every row: the display name, favorite and colour.
fn annotate() {
    text.clear();
    var s: u8[>..] = [];
    for &it in items {
        let r = explorer::Row { kind: explorer::RK_ENTRY, ref: it.row };
        let t = explorer::row_tags(r);
        s.clear();
        explorer::row_display(s, r, t);
        it.disp_at = text.len;
        it.disp_len = s.len;
        text.append(s);
        it.type_at = text.len;
        explorer::type_of(text, entry(it));
        it.type_len = text.len - it.type_at;
        it.favorite = t.favorite;
        let c, ok = audioplay::parse_hex_color(trim(t.color));
        it.has_color = ok;
        it.color = c;
    }
    tags_seen = audioplay::tags_stamp();
    order_sort = -1;
}

// RefreshAnnotations: names, stars and colours after a tag changed.
fn refresh_annotations() {
    if items.len == 0 { tags_seen = audioplay::tags_stamp(); return; }
    annotate();
    apply_filter();
}

fn update_counts() {
    for &c in counts { c = 0; }
    counts[0] = items.len;
    for it in items {
        for k, i in CATEGORIES { if entry(it).category == k { counts[i + 1]++; } }
    }
}

// Called every frame the page is drawn: tag changes and the search box's
// 120 ms debounce.
fn tick() {
    if tags_seen != audioplay::tags_stamp() { refresh_annotations(); }
    if search != search_applied && clock() >= search_due {
        search_applied.clear();
        search_applied.append(search);
        apply_filter();
    }
}

fn search_edited() { search_due = clock() + 0.12; }

// The C#'s needle test: DisplayName, Type, Location or Offset ("0x1a2b").
// `in_archive` remembers the Location test per archive (-1 not yet known);
// `off` is scratch.
fn matches(it: Item, needle: const u8[:], in_archive: i8[>..]&, off: u8[>..]&) -> bool {
    if audioplay::ci_contains(display(it), needle) || audioplay::ci_contains(type_text(it), needle) { return true; }
    let a = entry(it).archive;
    if in_archive[a] < 0 { in_archive[a] = if audioplay::ci_contains(location(it), needle) { 1 } else { 0 }; }
    if in_archive[a] == 1 { return true; }
    off.clear();
    explorer::hex_offset(off, entry(it).offset);
    return audioplay::ci_contains(off, needle);
}

// A row's place in a sort: a number (size, or the archive's rank by
// location), or for names and types the first 8 bytes of its folded text,
// big-endian and zero-padded, with the folded text for ties.
struct SortKey { item: i64, key: u64, at: i64, len: i64 }

fn prefix_of(folded: const u8[:]) -> u64 {
    var k: u64 = 0;
    for i in 8 { k = k << 8 | (if i < folded.len { folded[i] } else { 0 }); }
    return k;
}

// Each archive's rank by its path, case-insensitively; archives whose paths
// compare equal share a rank.
fn archive_ranks(ranks: i64[>..]&) {
    var first: i64[>..] = [];
    first.resize(game::ix.archives.len, -1);
    var present: i64[>..] = [];
    for it, i in items {
        let a = entry(it).archive;
        if first[a] < 0 { first[a] = i; present.push(a); }
    }
    stable_sort(present) { x, y => audioplay::ci_compare(location(items[first[x]]), location(items[first[y]])) < 0 };
    ranks.resize(game::ix.archives.len, 0);
    for a, k in present {
        let same = k > 0 && audioplay::ci_compare(location(items[first[present[k - 1]]]), location(items[first[a]])) == 0;
        ranks[a] = if k == 0 { 0 } else if same { ranks[present[k - 1]] } else { ranks[present[k - 1]] + 1 };
    }
}

// Every row in the order sort_by gives (ci_compare on names, types or
// locations, largest size first), stable, made once per sort and annotation
// so a search only filters it.
fn sort_order() {
    if order_sort == sort_by { return; }
    order_sort = sort_by;
    var folded: u8[>..] = [];
    var ranks: i64[>..] = [];
    if sort_by == SORT_LOCATION { archive_ranks(ranks); }
    var keys: SortKey[>..] = [];
    for it, i in items {
        if sort_by == SORT_SIZE { keys.push(SortKey { item: i, key: entry(it).size, at: 0, len: 0 }); continue; }
        if sort_by == SORT_LOCATION { keys.push(SortKey { item: i, key: ranks[entry(it).archive] as u64, at: 0, len: 0 }); continue; }
        let at = folded.len;
        for c in if sort_by == SORT_TYPE { type_text(it) } else { display(it) } { folded.push(audioplay::fold(c)); }
        keys.push(SortKey { item: i, key: prefix_of(folded[at..]), at: at, len: folded.len - at });
    }
    let by_text = sort_by != SORT_SIZE && sort_by != SORT_LOCATION;
    stable_sort(keys) { a, b =>
        if sort_by == SORT_SIZE { b.key < a.key }
        else if a.key != b.key || !by_text { a.key < b.key }
        else { compare(folded[a.at..a.at + a.len], folded[b.at..b.at + b.len]) < 0 }
    };
    order.clear();
    for k in keys { order.push(k.item); }
}

// ApplyFilterAsync: the group's rows matching the search, sorted; the
// selection kept when still listed.
fn apply_filter() {
    filtered.clear();
    list_info.clear();
    if items.len == 0 {
        selected = -1;
        list_info.append(EMPTY_INFO);
        return;
    }
    sort_order();
    let needle = trim(search_applied);
    var in_archive: i8[>..] = [];
    in_archive.resize(game::ix.archives.len, -1);
    var off: u8[>..] = [];
    // Tested in row order, which reads `items` and `text` front to back.
    var shown: bool[>..] = [];
    shown.resize(items.len, false);
    for it, i in items {
        if group > 0 && entry(it).category != CATEGORIES[group - 1] { continue; }
        shown[i] = needle.len == 0 || matches(it, needle, in_archive, off);
    }
    for i in order { if shown[i] { filtered.push(i); } }
    var still = false;
    for i in filtered { if i == selected { still = true; } }
    if !still { selected = -1; }
    // A new list keeps only SelectedItem selected.
    for &it in items { it.mark = false; }
    if selected >= 0 { items[selected].mark = true; }
    index::format_n0(list_info, filtered.len);
    list_info.append(" model resource(s)");
    if filtered.len > 0 {
        var s: u8[>..] = [];
        s.append("Models: ");
        index::format_n0(s, filtered.len);
        s.append(" resource(s)");
        game::set_status(s);
    }
}

fn set_group(g: i64) { if g != group { group = g; apply_filter(); } }
fn set_sort(s: i64) { if s != sort_by { sort_by = s; apply_filter(); } }

// The selected rows of `items` (marked ones, else the current one).
fn selected_items(out: i64[>..]&) {
    for i in filtered { if items[i].mark { out.push(i); } }
    if out.len == 0 && selected >= 0 { out.push(selected); }
}
