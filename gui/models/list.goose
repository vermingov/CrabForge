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
fn matches(it: Item, needle: const u8[:]) -> bool {
    var off: u8[>..] = [];
    explorer::hex_offset(off, entry(it).offset);
    return audioplay::ci_contains(display(it), needle) || audioplay::ci_contains(type_text(it), needle) ||
           audioplay::ci_contains(location(it), needle) || audioplay::ci_contains(off, needle);
}

fn less(a: Item, b: Item) -> bool {
    return match sort_by {
        SORT_TYPE => audioplay::ci_compare(type_text(a), type_text(b)) < 0,
        SORT_SIZE => entry(b).size < entry(a).size,
        SORT_LOCATION => audioplay::ci_compare(location(a), location(b)) < 0,
        _ => audioplay::ci_compare(display(a), display(b)) < 0,
    };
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
    let needle = trim(search_applied);
    for it, i in items {
        if group > 0 && entry(it).category != CATEGORIES[group - 1] { continue; }
        if needle.len > 0 && !matches(it, needle) { continue; }
        filtered.push(i);
    }
    stable_sort(filtered) { x, y => less(items[x], items[y]) };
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
