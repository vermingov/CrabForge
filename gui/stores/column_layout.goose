// ColumnLayoutStore (columns.json): the width and visibility of every
// list's columns, each list a table of columns laid left to right as the
// C#'s Windows Explorer style headers are. The keys are the C#'s:
// <prefix>Show<key> and <prefix><key>Width, e.g. AudioShowGroup and
// AudioGroupWidth, with the Explorer's prefix empty.

import std;
import math;
import json;
import gui.stores.textmap;
namespace stores;

// How a column's header text is drawn: SemiBold text, a sort button
// (Button.header), or the Explorer's "#" in subtle 11 px mono.
let HEAD_TEXT = 0;
let HEAD_BUTTON = 1;
let HEAD_NUMBER = 2;

struct Column {
    key: u8[..16],
    label: u8[..16],
    width: f64,
    default_w: f64,
    min_w: f64,
    max_w: f64,
    // Size to Fit's room after the longest cell's text (FitWidthToLongest's extraPadding).
    fit_pad: f64,
    shown: bool,
    // The header menu lists it as a toggle (the C#'s GetVisible was set).
    hideable: bool,
    right: bool,
    mono: bool,
    head: i64,
    // A HEAD_TEXT label cut with an ellipsis (TextTrimming); the others overflow.
    head_trim: bool,
    // The page's sort key for a HEAD_BUTTON column.
    sort: i64,
}

let MAX_COLUMNS = 7;

struct Table {
    prefix: u8[..16],
    // Only three tables kept an AutoFit flag in the C#; only the Explorer's has a menu item.
    has_auto_fit: bool,
    auto_fit: bool,
    cols: Column[7],
    n: i64,
}

// The tables, in the order the C#'s ColumnLayout writes them.
let COLS_EXPLORER = 0;
let COLS_RADIO_TRACKS = 1;
let COLS_FAVORITES = 2;
let COLS_MODELS = 3;
let COLS_AUDIO = 4;
let COLS_RADIO_BANKS = 5;
let COLS_RADIO_SONGS = 6;
let TABLE_COUNT = 7;

var column_tables: Table[7] = [default_table(0), default_table(1), default_table(2), default_table(3),
                               default_table(4), default_table(5), default_table(6)];

fn column(key: const u8[:], label: const u8[:], w: f64, lo: f64, hi: f64) -> Column {
    var c = Column { key: [], label: [], width: w, default_w: w, min_w: lo, max_w: hi, fit_pad: 20.0, shown: true,
                     hideable: true, right: false, mono: false, head: HEAD_TEXT, head_trim: key == "Archive", sort: -1 };
    c.key.append(key);
    c.label.append(label);
    return c;
}

// The Name columns: always shown, the file glyph and star before the text.
fn name_column(label: const u8[:], w: f64, fit_pad: f64) -> Column {
    var c = column("Name", label, w, 80.0, 1400.0);
    c.hideable = false;
    c.fit_pad = fit_pad;
    return c;
}

fn right_aligned(c: Column) -> Column { var r = c; r.right = true; return r; }
fn monospace(c: Column) -> Column { var r = c; r.mono = true; r.right = true; return r; }
fn sorted_by(c: Column, key: i64) -> Column { var r = c; r.head = HEAD_BUTTON; r.sort = key; return r; }

fn add(t: Table&, c: Column) {
    t.cols[t.n] = c;
    t.n++;
}

// The C#'s defaults and bounds (ColumnLayout, MainWindow's WinColumnSpecs).
// The Explorer's and the station playlist's sort keys are their pages'
// (explorer::COL_*, the playlist's column index).
fn default_table(id: i64) -> Table {
    var t = Table { prefix: [], has_auto_fit: id <= COLS_FAVORITES, auto_fit: false, cols: [default<Column>(); 7], n: 0 };
    if id == COLS_EXPLORER {
        var number = column("Number", "#", 48.0, 32.0, 160.0);
        number.mono = true;
        number.right = true;
        number.head = HEAD_NUMBER;
        add(t, number);
        add(t, sorted_by(name_column("Name", 340.0, 54.0), 0));
        add(t, sorted_by(column("Type", "Type", 140.0, 50.0, 800.0), 1));
        add(t, sorted_by(right_aligned(column("Size", "Size", 85.0, 50.0, 400.0)), 2));
        add(t, sorted_by(column("Location", "Location", 180.0, 60.0, 1200.0), 3));
    } else if id == COLS_RADIO_TRACKS {
        t.prefix.append("Radio");
        var number = sorted_by(column("Number", "#", 40.0, 32.0, 160.0), 0);
        number.mono = true;
        add(t, number);
        add(t, sorted_by(column("Title", "Title", 280.0, 80.0, 1400.0), 1));
        add(t, sorted_by(column("Artist", "Artist", 170.0, 60.0, 1000.0), 2));
        add(t, sorted_by(column("Kind", "Kind", 68.0, 50.0, 400.0), 3));
        add(t, sorted_by(monospace(column("Duration", "Duration", 70.0, 50.0, 260.0)), 4));
        add(t, sorted_by(right_aligned(column("Size", "Size", 82.0, 50.0, 300.0)), 5));
        add(t, sorted_by(column("Archive", "Archive", 155.0, 60.0, 1000.0), 6));
    } else if id == COLS_FAVORITES {
        t.prefix.append("Favorites");
        var name = name_column("Name", 320.0, 54.0);
        name.hideable = true;
        add(t, name);
        add(t, column("Type", "Type", 140.0, 50.0, 800.0));
        add(t, right_aligned(column("Size", "Size", 85.0, 50.0, 400.0)));
        add(t, column("Location", "Location", 200.0, 60.0, 1200.0));
    } else if id == COLS_MODELS {
        t.prefix.append("Models");
        add(t, name_column("Name", 240.0, 54.0));
        add(t, column("Type", "Type", 110.0, 50.0, 800.0));
        add(t, right_aligned(column("Size", "Size", 82.0, 50.0, 400.0)));
        add(t, column("Archive", "Archive", 155.0, 60.0, 1000.0));
    } else if id == COLS_AUDIO {
        t.prefix.append("Audio");
        add(t, name_column("Name", 260.0, 54.0));
        add(t, column("Group", "Group", 145.0, 60.0, 600.0));
        add(t, monospace(column("Tracks", "Tracks", 56.0, 44.0, 200.0)));
        add(t, monospace(column("Length", "Length", 64.0, 50.0, 220.0)));
        var format = column("Format", "Format", 135.0, 60.0, 600.0);
        format.mono = true;
        add(t, format);
        add(t, right_aligned(column("Size", "Size", 82.0, 50.0, 300.0)));
        add(t, column("Archive", "Archive", 160.0, 60.0, 1000.0));
    } else if id == COLS_RADIO_BANKS {
        t.prefix.append("RadioBank");
        add(t, name_column("Name", 260.0, 54.0));
        add(t, column("Type", "Type", 115.0, 55.0, 500.0));
        add(t, monospace(column("Tracks", "Tracks", 58.0, 44.0, 200.0)));
        add(t, monospace(column("Length", "Length", 64.0, 50.0, 220.0)));
        add(t, right_aligned(column("Size", "Size", 82.0, 50.0, 300.0)));
        add(t, column("Archive", "Archive", 155.0, 60.0, 1000.0));
    } else {
        t.prefix.append("RadioSong");
        add(t, name_column("Song", 260.0, 34.0));
        add(t, column("Artist", "Artist", 170.0, 60.0, 1000.0));
        add(t, monospace(column("Duration", "Duration", 70.0, 50.0, 260.0)));
            add(t, right_aligned(column("Size", "Size", 82.0, 50.0, 300.0)));
            add(t, column("Archive", "Archive", 155.0, 60.0, 1000.0));
    }
    return t;
}

fn clamp_f(v: f64, lo: f64, hi: f64) -> f64 { if v < lo { lo } else if v > hi { hi } else { v } }

fn auto_fit_key(t: const Table&) -> u8[>..] { str(t.prefix, "AutoFit") }
fn show_key(t: const Table&, c: const Column&) -> u8[>..] { str(t.prefix, "Show", c.key) }
fn width_key(t: const Table&, c: const Column&) -> u8[>..] { str(t.prefix, c.key, "Width") }

// ColumnLayoutStore.Load: missing keys keep their defaults, widths are
// clamped to their columns' bounds, a file that does not parse is ignored.
fn load_column_layout() {
    reset_column_layout();
    var text: u8[>..] = [];
    guard load_file("columns.json", text) else { return; }
    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, err = json::parse(text, doc, decoded);
    guard root else { return; }
    for &t in column_tables {
        if t.has_auto_fit { t.auto_fit = json_bool(root, auto_fit_key(t), false); }
        for i in t.n {
            var c = t.cols[i];
            if c.hideable { c.shown = json_bool(root, show_key(t, c), true); }
            c.width = clamp_f(json_f64(root, width_key(t, c), c.default_w), c.min_w, c.max_w);
            t.cols[i] = c;
        }
    }
}

// ColumnLayoutStore.Save: every table, its flags before its widths.
fn save_column_layout() {
    var out: u8[>..] = [];
    out.push('{');
    var first = true;
    fn entry(key: const u8[:]) {
        if !first { out.push(','); }
        first = false;
        indent(out, 1);
        write_key(out, key);
    }
    for t in column_tables {
        if t.has_auto_fit { entry(auto_fit_key(t)); json::format_bool(out, t.auto_fit); }
        for i in t.n {
            if t.cols[i].hideable { entry(show_key(t, t.cols[i])); json::format_bool(out, t.cols[i].shown); }
        }
        for i in t.n { entry(width_key(t, t.cols[i])); json::format_number(out, t.cols[i].width); }
    }
    indent(out, 0);
    out.push('}');
    save_file("columns.json", out);
}

// View > Columns > Reset Columns: every list's columns as they shipped.
fn reset_column_layout() {
    for &t, id in column_tables { t = default_table(id); }
}

// FitWidthToLongest's rule, on widths already measured: the header's text
// with 22 px of room, or the longest cell's with its column's fit_pad,
// whichever is wider, rounded up and clamped; no cells, no change.
fn fit_width(c: const Column&, header_w: f64, longest_w: f64, has_cells: bool) -> f64 {
    let content = if has_cells { longest_w + c.fit_pad } else { 0.0 };
    return clamp_f(ceil(max(header_w + 22.0, content)), c.min_w, c.max_w);
}

// The visible columns' total width: how far a list's rows reach.
fn table_width(t: const Table&) -> f64 {
    var w = 0.0;
    for i in t.n { if t.cols[i].shown { w += t.cols[i].width; } }
    return w;
}
