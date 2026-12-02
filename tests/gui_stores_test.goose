// The GUI's JSON stores: each written and read back, and files in the C#
// edition's format read as it wrote them.

import std;
import os;
import gui.stores.textmap;
import gui.stores.favorites;
import gui.stores.presets;
import gui.stores.keys;
import gui.stores.settings_stores;
import gui.stores.column_layout;
import gui.stores.hashnames;
import gui.stores.tagpack;
import gui.stores.changelog;
import tests.check;
namespace gui_stores_test;

// Scratch folder in the system temp dir (Windows has no /tmp).
var DIR: u8[>..] = check::tmp("crabforge_gui_stores_test");

fn reset_dir() {
    make_dir(DIR);
    var names: u8[>..] = [];
    if list_dir(DIR, names) { each_split(names, '\n') { if it.len > 0 { delete_file(str(DIR, "/", it)); } }; }
    stores::test_dir.clear();
    stores::test_dir.append(DIR);
}

fn test_favorites() {
    // As System.Text.Json writes it, with an escaped key and a missing field.
    assert(write_file(str(DIR, "/favorites.json"), """
        [
          {
            "Key": "x64/a.rpf@0x1f00",
            "Label": "B é",
            "OriginalName": "prop_box.#dr",
            "Type": "Drawable",
            "Size": 4096,
            "Location": "x64/a.rpf"
          },
          { "Key": "", "Label": "dropped" },
          { "Key": "s.ttpf#00000000000000ab", "Label": "a", "OriginalName": "ab", "Type": "Texture", "Size": 1 }
        ]
        """));
    assert(write_file(str(DIR, "/labels.json"), "{ \"k1\": \"Rock (2)\", \"k2\": \" \" }"));
    stores::load_favorites();
    check::eq(stores::fav_count(), 2, "favorites loaded, the keyless one skipped");
    check::that(stores::favorite_label("x64/a.rpf@0x1f00") == "B \xc3\xa9", "escaped label decoded");
    let p, ok = stores::favorite("x64/a.rpf@0x1f00");
    check::that(ok && stores::fav_size(p) == 4096 && stores::fav_field(p, stores::FAV_TYPE) == "Drawable", "favorite fields");
    check::eq(stores::labels.count, 1, "blank label skipped");

    var key: u8[>..] = [];
    stores::key_of_entry(key, "update/x64/dlc.rpf", 0xabc0);
    check::that(key == "update/x64/dlc.rpf@0xabc0", "entry key");
    key.clear();
    stores::key_of_texture(key, "/g/x64/tex/a.ttpf", 0xab, "/g");
    check::that(key == "x64/tex/a.ttpf#00000000000000ab", "texture key");

    stores::set_label("x64/a.rpf@0x1f00", "  Rock  ");
    check::that(stores::favorite_label("x64/a.rpf@0x1f00") == "Rock", "a label renames its favorite");
    let ex: const u8[:][1] = ["k1"];
    check::eq(stores::next_number_for_base("rock", ex), 2, "numbering counts favorites, not excluded keys");
    let none: const u8[:][1] = [""];
    check::eq(stores::next_number_for_base("Rock", none), 3, "numbering continues past (2)");
    stores::set_note("Files\\x64", "maps");
    stores::set_favorite("k3", "Alpha", "k3name", "Binary", 7, "x64/b.rpf");
    var colors: stores::TagUpdate[>..] = [];
    colors.push(stores::TagUpdate { key: "k3", value: "#22C55E" });
    let no_labels: stores::TagUpdate[>..] = [];
    stores::set_labels_and_colors(no_labels, colors);

    stores::load_favorites();
    check::eq(stores::fav_count(), 3, "favorites round trip");
    check::that(stores::favorite_label("x64/a.rpf@0x1f00") == "Rock", "relabel saved");
    check::that(stores::note_of("Files\\x64") == "maps", "note round trip");
    check::that(stores::color_of("k3") == "#22C55E", "color round trip");
    let order = stores::sorted_favorites();
    check::that(stores::fav_field(stores::item_value(stores::favorites, stores::favorites.items[order[0]]), stores::FAV_LABEL) == "a",
                "favorites sorted by label, ignoring case");
    check::that(stores::remove_favorite("k3") && !stores::is_favorite("k3"), "remove favorite");
}

fn test_presets_and_keys() {
    stores::load_presets();
    check::eq(stores::presets.len, 0, "no presets file");
    stores::add_or_update_preset(stores::preset("ab12cd34", "Tested OK", "", "#22C55E", "Ctrl+1"));
    stores::add_or_update_preset(stores::preset("ef", "Discard", "trash", "CLEAR", ""));
    stores::add_or_update_preset(stores::preset("ab12cd34", "Tested", "", "#22C55E", "Ctrl+1"));
    stores::load_presets();
    check::eq(stores::presets.len, 2, "presets round trip, update in place");
    check::that(stores::presets[0].name == "Tested" && stores::presets[1].rename == "trash" && stores::presets[0].rename.len == 0,
                "preset fields, null rename");
    let kb = stores::parse_keybind("Ctrl+1");
    check::that(kb.ok && kb.ctrl && !kb.shift && kb.sdl == "1", "keybind parse");
    check::that(stores::format_keybind("D7", true, false, true) == "Ctrl+Shift+7", "keybind format");
    check::that(stores::new_preset_id().len == 8, "preset id");
    check::that(stores::sdl_key("OemComma") == "," && stores::sdl_key("numpad3") == "Keypad 3" && stores::sdl_key("q") == "Q",
                "Avalonia to SDL key names");
    check::that(stores::avalonia_key("Return") == "Enter" && stores::avalonia_key("5") == "D5" && stores::avalonia_key("Space") == "Space",
                "SDL to Avalonia key names");

    assert(write_file(str(DIR, "/keybindings.json"), "{ \"PrevFile\": \"Up\", \"PlayPause\": \"Nonsense\" }"));
    stores::load_bindings();
    check::that(stores::binding_key(stores::BIND_PREV_FILE) == "Up" && stores::binding_key(stores::BIND_NEXT_FILE) == "S",
                "keybindings read, missing slots default");
    stores::set_binding(stores::BIND_TOGGLE_MUTE, "OemPeriod");
    stores::load_bindings();
    check::that(stores::binding_key(stores::BIND_TOGGLE_MUTE) == "." && stores::binding_text(stores::BIND_TOGGLE_MUTE) == "OemPeriod",
                "keybinding round trip");
}

// columns.json as the C# 0.9.1 left it (the Explorer's keys only, a width
// out of range) and as 0.9.2 writes it; Size to Fit's rule.
fn test_column_layout() {
    assert(write_file(str(DIR, "/columns.json"), "{\"ShowType\": false, \"TypeWidth\": 9000, \"SizeWidth\": 70.5, \"AudioShowGroup\": false}"));
    stores::load_column_layout();
    let ex = stores::column_tables[stores::COLS_EXPLORER];
    check::that(!ex.cols[2].shown && ex.cols[3].shown && ex.cols[2].width == 800.0 && ex.cols[3].width == 70.5 && ex.cols[4].width == 180.0,
                "columns read and clamped, missing keys default");
    check::that(!stores::column_tables[stores::COLS_AUDIO].cols[1].shown, "another table's toggle read");
    check::that(ex.cols[1].width == 340.0 && !ex.cols[1].hideable, "the Name column has its own width and cannot be hidden");
    stores::column_tables[stores::COLS_RADIO_SONGS].cols[4].width = 222.0;
    stores::column_tables[stores::COLS_FAVORITES].auto_fit = true;
    stores::save_column_layout();
    var text: u8[>..] = [];
    assert(read_file(str(DIR, "/columns.json"), text));
    fn has(key: const u8[:]) -> bool { find(text, key) >= 0 }
    check::that(has("\"RadioSongArchiveWidth\": 222") && has("\"FavoritesAutoFit\": true") && has("\"ShowNumber\": true")
                && !has("ModelsAutoFit") && !has("\"ShowName\""),
                "columns written with the C#'s keys");
    stores::reset_column_layout();
    stores::load_column_layout();
    check::that(stores::column_tables[stores::COLS_RADIO_SONGS].cols[4].width == 222.0 && stores::column_tables[stores::COLS_FAVORITES].auto_fit
                && !stores::column_tables[stores::COLS_AUDIO].cols[1].shown, "columns round trip");
    stores::reset_column_layout();
    check::that(stores::column_tables[stores::COLS_AUDIO].cols[1].shown && stores::column_tables[stores::COLS_RADIO_SONGS].cols[4].width == 155.0,
                "Reset Columns resets every table");
    check::that(stores::table_width(stores::column_tables[stores::COLS_EXPLORER]) == 48.0 + 340.0 + 140.0 + 85.0 + 180.0, "the Explorer's rows reach 793 px");

    // FitWidthToLongest: the wider of header + 22 and text + padding, rounded up, clamped.
    let type_col = stores::column_tables[stores::COLS_EXPLORER].cols[2];
    check::eq(stores::fit_width(type_col, 30.0, 100.2, true), 121.0, "fit: the longest cell and its 20 px");
    check::eq(stores::fit_width(type_col, 30.0, 0.0, false), 52.0, "fit: the header and its 22 px when no cell has text");
    check::eq(stores::fit_width(type_col, 30.0, 2000.0, true), 800.0, "fit: clamped to the column's bounds");
    let name_col = stores::column_tables[stores::COLS_EXPLORER].cols[1];
    check::eq(stores::fit_width(name_col, 30.0, 100.0, true), 154.0, "fit: a Name column leaves 54 px for its star and glyph");
}

fn test_small_stores() {
    test_column_layout();

    stores::load_visibility();
    check::that(stores::category_enabled("Vehicles") && stores::show_custom_names, "visibility defaults");
    stores::set_category_enabled("audio", false);
    stores::set_show_color_tags(false);
    stores::load_visibility();
    check::that(!stores::category_enabled("Audio") && !stores::show_color_tags && stores::category_enabled("Folders"), "visibility round trip");
    stores::set_all_categories_enabled(false);
    check::that(!stores::category_enabled("Folders"), "disable all");

    stores::add_recent_folder("/g1");
    stores::add_recent_folder("/g2");
    stores::add_recent_folder("/g1");
    check::that(stores::recent_folders() == "/g1\n/g2\n", "recent folders, newest first, no repeats");
    stores::save_dark_theme(true);
    check::that(stores::load_dark_theme(), "theme round trip");

    check::that(stores::normalize_hex_key("hash_0xAb") == "000000AB" && stores::normalize_hex_key("123456789") == "0000000123456789"
                && stores::normalize_hex_key("xyz").len == 0, "hash key normalization");
    check::eq(stores::jenkins_oaat_lower("Prop_Box"), stores::jenkins_oaat_lower("prop_box"), "joaat lowers");
    let list = str(DIR, "/names.txt");
    assert(write_file(list, "# comment\n0x1234 my_texture\nplain_name\n\n"));
    let added, total, ok = stores::import_hash_names(list);
    check::that(ok && added == 2 && total == 3, str("hash names import: ", added, " ", total));
    stores::hash_names_loaded = false;
    stores::map_clear(stores::hash_names);
    check::that(stores::hash_name("1234") == "my_texture", "hash names round trip");

    var next = 0;
    for r in stores::RELEASES { check::eq(r.first, next, str("changelog highlights of ", r.version, " follow the previous release's")); next += r.count; }
    check::eq(next, stores::HIGHLIGHTS.len, "every changelog highlight belongs to a release");

    let v, vok = stores::parse_version("0.9.0");
    check::that(vok && stores::changelog_due(v), "changelog due without lastversion.txt");
    stores::mark_changelog_seen(v);
    check::that(!stores::changelog_due(v), "changelog seen");
    let dev, dok = stores::parse_version("0.0.0.0");
    check::that(dok && !stores::changelog_due(dev), "development build never shows the changelog");
}

fn test_tag_pack() {
    stores::build_pack(true, true, true, true, "mine") { k => k != "k1" };
    check::that(!stores::map_has(stores::pack_labels, "k1") && stores::pack_notes.count == 1, "export filter");
    let path = str(DIR, "/pack.json");
    check::that(stores::save_pack(path), "pack written");
    check::that(stores::load_pack(path) && stores::pack_name == "mine" && stores::pack_presets.len == 2, "pack read back");

    stores::set_note("Files\\x64", "other");
    let kept = stores::apply_pack(false, true, true, true, false);
    check::that(kept.notes == 0 && stores::note_of("Files\\x64") == "other", "merge keeps existing tags");
    let over = stores::apply_pack(true, false, false, true, true);
    check::that(over.notes == 1 && stores::note_of("Files\\x64") == "maps" && over.presets == 2, "overwrite replaces them");
    assert(write_file(path, "[1, 2]"));
    check::that(!stores::load_pack(path), "an array is not a tag pack");
}

// The order of string.Compare(.., OrdinalIgnoreCase), which upper-cases.
fn test_compare_ci() {
    check::that(stores::compare_ci("prop_roof", "p_phone") < 0, "prop_roof sorts before p_phone, as in the C#");
    check::that(stores::compare_ci("A_b", "ab") > 0, "'_' sorts after the letters");
    check::eq(stores::compare_ci("Props", "pROPS"), 0, "case is ignored");
    check::that(stores::compare_ci("a", "ab") < 0 && stores::compare_ci("b", "ab") > 0, "a prefix sorts first");
}

fn ::test_gui_stores() {
    gui_stores_test::test_compare_ci();
    gui_stores_test::reset_dir();
    gui_stores_test::test_favorites();
    gui_stores_test::test_presets_and_keys();
    gui_stores_test::test_small_stores();
    gui_stores_test::test_tag_pack();
    stores::test_dir.clear();
}
