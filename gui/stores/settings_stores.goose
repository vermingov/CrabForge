// The small stores: KeybindingsStore (keybindings.json), tag visibility
// (tag-visibility.json), ToolPaths (radvideo.txt and its dismissed prompt),
// the last folder and theme (lastfolder.txt, theme.txt), and LegacyFiles.
// ColumnLayoutStore is gui/stores/column_layout.goose.

import std;
import json;
import core.platform;
import gui.stores.textmap;
import gui.stores.keys;
namespace stores;

// --- keybindings ---

let BIND_SLOTS: const (const u8[:])[6] = ["PrevFile", "NextFile", "PrevSubItem", "NextSubItem", "PlayPause", "ToggleMute"];
let BIND_DEFAULTS: const (const u8[:])[6] = ["W", "S", "A", "D", "Space", "M"];
let BIND_LABELS: const (const u8[:])[6] = ["Previous file", "Next file", "Previous track / texture", "Next track / texture",
                   "Play / Stop (Audio & Video)", "Mute / Unmute"];
let BIND_PREV_FILE = 0;
let BIND_NEXT_FILE = 1;
let BIND_PREV_SUB = 2;
let BIND_NEXT_SUB = 3;
let BIND_PLAY_PAUSE = 4;
let BIND_TOGGLE_MUTE = 5;

// As written in keybindings.json (Avalonia names).
var bindings: u8[..32][6] = [[]; 6];
var bindings_version: i64 = 1;

fn reset_bindings() {
    for i in 6 { bindings[i].clear(); bindings[i].append(BIND_DEFAULTS[i]); }
}

// The SDL name of a slot's key; a name Avalonia cannot parse falls back to the default.
fn binding_key(slot: i64) -> u8[>..] {
    let s = sdl_key(bindings[slot]);
    return if s.len > 0 { s } else { sdl_key(BIND_DEFAULTS[slot]) };
}

// Key.ToString of the parsed key, as the dialog's buttons show it.
fn binding_text(slot: i64) -> u8[>..] { avalonia_key(binding_key(slot)) }

fn set_binding(slot: i64, avalonia_name: const u8[:]) {
    bindings[slot].clear();
    bindings[slot].append(avalonia_name[..min(avalonia_name.len, 32)]);
    save_bindings();
}

fn save_bindings() {
    var out: u8[>..] = [];
    out.push('{');
    for name, i in BIND_SLOTS {
        if i > 0 { out.push(','); }
        indent(out, 1);
        write_key(out, name);
        json::format_string(out, bindings[i]);
    }
    indent(out, 0);
    out.push('}');
    save_file("keybindings.json", out);
    bindings_version++;
}

fn load_bindings() {
    reset_bindings();
    var text: u8[>..] = [];
    if load_file("keybindings.json", text) {
        var doc: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let root, err = json::parse(text, doc, decoded);
        if root {
            for name, i in BIND_SLOTS {
                let v, ok = json::as_string(json::member(root, name));
                if ok { bindings[i].clear(); bindings[i].append(v[..min(v.len, 32)]); }
            }
        }
    }
    bindings_version++;
}

// --- tag visibility ---

let TEXTURES_CATEGORY_KEY = "Textures";
let FOLDERS_CATEGORY_KEY = "Folders";

// AssetCategory's names (the persisted keys) and labels, then the two extra keys.
let CATEGORY_KEYS: const (const u8[:])[21] = ["Vehicles", "AirSea", "Weapons", "Characters", "Clothing", "Animals", "Props", "World",
                     "OtherModels", "TextureDicts", "Audio", "Video", "Configs", "UiText", "Resources", "Binary",
                     "Shaders", "Interiors", "MapPlacements", "Textures", "Folders"];
let CATEGORY_LABELS: const (const u8[:])[21] = ["Vehicles", "Air & Sea", "Weapons", "Characters", "Clothing", "Animals", "Props", "World / Map",
                       "Other models", "Texture dicts", "Audio", "Video", "Configs (XML/PSO)", "UI & Text", "Resources",
                       "Binary", "Shaders (RDNA2)", "Interiors", "Map placements", "Textures (.ttpf)", "Folders"];

var show_custom_names = true;
var show_color_tags = true;
var disabled_categories: bool[21] = [false; 21];
var visibility_version: i64 = 1;

fn category_slot(key: const u8[:]) -> i64 {
    for k, i in CATEGORY_KEYS { if eq_ci(k, key) { return i; } }
    return -1;
}

fn category_enabled(key: const u8[:]) -> bool {
    if key.len == 0 { return true; }
    let i = category_slot(key);
    return i < 0 || !disabled_categories[i];
}

fn set_category_enabled(key: const u8[:], enabled: bool) {
    let i = category_slot(key);
    if i < 0 || disabled_categories[i] == !enabled { return; }
    disabled_categories[i] = !enabled;
    save_visibility();
}

fn set_all_categories_enabled(enabled: bool) {
    var changed = false;
    for i in 21 { if disabled_categories[i] == enabled { disabled_categories[i] = !enabled; changed = true; } }
    if changed { save_visibility(); }
}

fn set_show_custom_names(on: bool) { if show_custom_names != on { show_custom_names = on; save_visibility(); } }
fn set_show_color_tags(on: bool) { if show_color_tags != on { show_color_tags = on; save_visibility(); } }

fn save_visibility() {
    var names: i64[>..] = [];
    for i in 21 { if disabled_categories[i] { names.push(i); } }
    stable_sort(names) { a, b => compare_ci(CATEGORY_KEYS[a], CATEGORY_KEYS[b]) < 0 };
    var out: u8[>..] = [];
    out.push('{');
    indent(out, 1); write_key(out, "ShowCustomNames"); json::format_bool(out, show_custom_names); out.push(',');
    indent(out, 1); write_key(out, "ShowColorTags"); json::format_bool(out, show_color_tags); out.push(',');
    indent(out, 1); write_key(out, "DisabledCategories");
    if names.len == 0 { out.append("[]"); }
    else {
        out.push('[');
        for k, n in names {
            if n > 0 { out.push(','); }
            indent(out, 2);
            json::format_string(out, CATEGORY_KEYS[k]);
        }
        indent(out, 1);
        out.push(']');
    }
    indent(out, 0);
    out.push('}');
    save_file("tag-visibility.json", out);
    visibility_version++;
}

fn load_visibility() {
    show_custom_names = true;
    show_color_tags = true;
    for i in 21 { disabled_categories[i] = false; }
    var text: u8[>..] = [];
    if load_file("tag-visibility.json", text) {
        var doc: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let root, err = json::parse(text, doc, decoded);
        if root {
            show_custom_names = json_bool(root, "ShowCustomNames", true);
            show_color_tags = json_bool(root, "ShowColorTags", true);
            let list = json::member(root, "DisabledCategories");
            if list {
                json::each(list) { n =>
                    let s, ok = json::as_string(n);
                    let i = category_slot(trim(s));
                    if ok && i >= 0 { disabled_categories[i] = true; }
                };
            }
        }
    }
    visibility_version++;
}

// --- tool paths ---

let RAD_VIDEO_DOWNLOAD_URL = "https://www.radgametools.com/bnkdown.htm";

fn rad_video_prompt_dismissed() -> bool {
    var t: u8[>..] = [];
    return load_file("radvideo-prompt-dismissed.txt", t);
}

fn set_rad_video_prompt_dismissed(dismissed: bool) {
    if dismissed { save_file("radvideo-prompt-dismissed.txt", "1"); } else { delete_store_file("radvideo-prompt-dismissed.txt"); }
}

// The saved radvideo64 path when that file still exists, else empty.
fn saved_rad_video_path() -> u8[>..] {
    var t: u8[>..] = [];
    var out: u8[>..] = [];
    if load_file("radvideo.txt", t) && file_exists(trim(t)) { out.append(trim(t)); }
    return out;
}

fn set_rad_video_path(path: const u8[:]) {
    if is_blank(path) { delete_store_file("radvideo.txt"); } else { save_file("radvideo.txt", trim(path)); }
}

// FindRadVideo: the saved path, then beside the program, the usual install
// folders, then PATH; empty when none is there.
fn find_rad_video() -> u8[>..] {
    var found = saved_rad_video_path();
    if found.len > 0 { return found; }
    let exe = "radvideo64.exe";
    var candidates: u8[>..] = [];
    var self_path: u8[>..] = [];
    if platform::exe_path(self_path) {
        var cut = 0;
        for c, i in self_path { if c == '/' || c == '\\' { cut = i + 1; } }
        format(candidates, self_path[..cut], exe, "\n");
    }
    for var_name in ["ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA"] {
        var dir: u8[>..] = [];
        if env(var_name, dir) && dir.len > 0 { format(candidates, dir, "\\RADVideo\\", exe, "\n"); }
    }
    var path_var: u8[>..] = [];
    if env("PATH", path_var) {
        let sep: u8 = if platform::is_windows() { ';' } else { ':' };
        each_split(path_var, sep) {
            let d = trim(it);
            if d.len > 0 { format(candidates, d, if platform::is_windows() { "\\" } else { "/" }, exe, "\n"); }
        };
    }
    each_split(candidates, '\n') { if found.len == 0 && it.len > 0 && file_exists(it) { found.append(it); } };
    return found;
}

// --- last folder, recent folders, theme ---

fn last_folder() -> u8[>..] {
    var t: u8[>..] = [];
    var out: u8[>..] = [];
    if load_file("lastfolder.txt", t) { out.append(trim(t)); }
    return out;
}

fn save_last_folder(path: const u8[:]) { save_file("lastfolder.txt", path); }

// Recent folders for the Open Game Folder dialog, newest first, one a line.
fn recent_folders() -> u8[>..] {
    var t: u8[>..] = [];
    load_file("recentfolders.txt", t);
    return t;
}

fn add_recent_folder(path: const u8[:]) {
    let old = recent_folders();
    var out: u8[>..] = [];
    format(out, path, "\n");
    var n = 1;
    each_split(old, '\n') {
        if it.len > 0 && it != path && n < 10 { format(out, it, "\n"); n++; }
    };
    save_file("recentfolders.txt", out);
}

// theme.txt says "dark" or "light"; anything else is light, as in the C#.
fn load_dark_theme() -> bool {
    var t: u8[>..] = [];
    return load_file("theme.txt", t) && trim(t) == "dark";
}

fn save_dark_theme(dark: bool) { save_file("theme.txt", if dark { "dark" } else { "light" }); }

// --- legacy files ---

// LegacyFiles.Clean: the old RageForge temp folders for extracted videos
// and staged updates.
fn clean_legacy_files() {
    var tmp: u8[>..] = [];
    platform::temp_dir(tmp);
    let sep = if platform::is_windows() { "\\" } else { "/" };
    let video = str(tmp, sep, "RageForge");
    var names: u8[>..] = [];
    if list_dir(video, names) {
        var left = 0;
        each_split(names, '\n') {
            if it.len > 0 {
                if ends_with(it, ".bk2") { delete_file(str(video, sep, it)); } else { left++; }
            }
        };
        if left == 0 { delete_dir(video); }
    }
    remove_tree(str(tmp, sep, "RageForge-update"), sep);
}

fn remove_tree(root: const u8[:], sep: const u8[:]) {
    var queue: u8[>..] = [];
    var dirs: u8[>..] = [];
    if !is_dir(root) { return; }
    format(queue, root, "\n");
    var at = 0;
    while at < queue.len {
        let nl = at + find(queue[at..], "\n");
        let dir = queue[at..nl];
        format(dirs, dir, "\n");
        var names: u8[>..] = [];
        if list_dir(dir, names) {
            each_split(names, '\n') {
                if it.len > 0 {
                    let p = str(dir, sep, it);
                    if is_dir(p) { format(queue, p, "\n"); } else { delete_file(p); }
                }
            };
        }
        at = nl + 1;
    }
    let parts = split(dirs, '\n');
    var k = parts.len - 1;
    while k >= 0 { if parts[k].len > 0 { delete_dir(parts[k]); } k--; }
}
