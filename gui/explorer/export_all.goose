// Export All from an archive (MainViewModel's ExportAllAudioFromArchiveAsync,
// ExportAllTexturesFromArchiveAsync and ExportAllTexturesFromStoreAsync, the
// window's ExportAll*FromSelectedArchiveAsync): every audio bank of an
// archive as WAV, every texture its dictionaries hold as PNG, or every
// texture of a .ttpf store, written by the Explorer's export worker, whose
// progress the status bar already shows. Also the Explorer tool strip's
// Export All (Archive) flyout.

import std;
import os;
import dictionary;
import ui;
import gfx;
import core.fsutil;
import core.carve.kind;
import core.carve.carver;
import core.carve.resource;
import core.awc.decoder;
import core.ttpf.texture;
import core.ttpf.store;
import core.ttpf.decoder;
import core.imaging.png;
import core.model.embedded_textures;
import core.model.texture_dictionary;
import core.index.asset_category;
import core.index.game_index;
import core.index.cache;
import gui.theme;
import gui.gate;
import gui.game;
import gui.dialog;
import gui.stores.hashnames;
import gui.explorer.tree;
import gui.explorer.textures;
import gui.explorer.rows;
import gui.explorer.state;
import gui.explorer.exporting;
import gui.audio.library;
namespace exportall;

let NOTHING = 0;
let ARCHIVE_AUDIO = 1;
let ARCHIVE_TEXTURES = 2;
let STORE_TEXTURES = 3;

struct StoreTexture { hash: u64, virt: u64, name: u8[] }

// What one export writes: `items` are an archive's entries (ARCHIVE_*),
// `textures` a store's (STORE_TEXTURES, from the store at `store_path`).
// `label` names the source in the status line.
struct ArchiveJob {
    what: i64,
    out_dir: u8[],
    label: u8[],
    store_path: u8[],
    items: explorer::ExportItem[],
    textures: StoreTexture[],
}

// --- in the worker ---

// .NET's HashSet<string>(StringComparer.OrdinalIgnoreCase): names compared upper-cased.
// shortcut: a name is kept as a 64-bit hash of its upper case; a collision would only add a needless suffix.
struct NameSet { seen: dictionary<u64, bool> = dictionary<u64, bool> {} }

fn add(set: NameSet&, name: const u8[:]) -> bool {
    var up: u8[>..] = [];
    up.append(name);
    to_upper(up);
    return set.seen.insert(::hash(up), true);
}

fn hex(out: u8[>..]&, v: u64) { format_uint(out, v, 16); }

// "{stem}" made safe, `fallback` with the hex offset when that is empty, and
// "_{offset:x}" added when an earlier file took the name.
fn unique_stem(names: NameSet&, name: const u8[:], fallback: const u8[:], offset: u64) -> u8[>..] {
    var stem: u8[>..] = [];
    explorer::safe_name(stem, name);
    if stem.len == 0 { stem.append(fallback); hex(stem, offset); }
    if !names.add(stem) { stem.push('_'); hex(stem, offset); }
    return stem;
}

fn n0(out: u8[>..]&, n: i64) { index::format_n0(out, n); }

// "Exporting {what}... {done:N0}/{total:N0} ({ok:N0} file(s), {failed:N0} failed)"
fn progress(what: const u8[:], done: i64, total: i64, ok: i64, failed: i64) {
    var p: u8[>..] = [];
    format(p, "Exporting ", what, "... ");
    n0(p, done); p.push('/'); n0(p, total);
    p.append(" ("); n0(p, ok); p.append(" file(s), "); n0(p, failed); p.append(" failed)");
    explorer::report(p);
}

// "{head}" + " ({failed:N0} failed)" when any did + " to {outDir}"
fn summary(head: const u8[:], failed: i64, out_dir: const u8[:]) -> u8[>..] {
    var s: u8[>..] = [];
    s.append(head);
    if failed > 0 { s.append(" ("); n0(s, failed); s.append(" failed)"); }
    format(s, " to ", out_dir);
    return s;
}

// The files a bank became: one WAV per track ("_trackNN" when it has
// several), or the bank as it is when it decodes to none. Counts each file
// written into `ok`; false when one could not be.
fn write_bank(dir: const u8[:], stem: const u8[:], data: const u8[:], ok: i64&) -> bool {
    let tracks = awc::decode(data);
    if tracks.len == 0 {
        if !write_file(explorer::out_path(dir, stem, ".awc", true), data) { return false; }
        ok++;
        return true;
    }
    for t, ti in tracks {
        var name: u8[>..] = [];
        name.append(stem);
        if tracks.len == 1 { name.append(".wav"); } else { name.append("_track"); format_int(name, ti, 10, 2, '0'); name.append(".wav"); }
        var wav: u8[>..] = [];
        awc::write_wav(wav, t);
        var p: u8[>..] = [];
        fsutil::join(p, dir, name);
        if !write_file(p, wav) { return false; }
        ok++;
    }
    return true;
}

fn export_audio(job: const ArchiveJob&) -> u8[>..] {
    var names = NameSet { .. };
    var ok = 0;
    var failed = 0;
    var banks = 0;
    for it, idx in job.items {
        var data: u8[>..] = [];
        if explorer::read_entry(it, data) {
            let stem = unique_stem(names, it.name, "awc_", it.entry.offset);
            banks++;
            if !write_bank(job.out_dir, stem, data, ok) { failed++; }
        } else {
            failed++;
        }
        if (idx + 1) % 25 == 0 || idx + 1 == job.items.len { progress("audio", idx + 1, job.items.len, ok, failed); }
    }
    var head: u8[>..] = [];
    head.append("Exported "); n0(head, ok); head.append(" audio file(s) from "); n0(head, banks); format(head, " AWC(s) in ", job.label);
    return summary(head, failed, job.out_dir);
}

// A dictionary's textures in the order of its pointer array, as the C#'s
// Dictionary kept them: each texture struct once, by its offset.
fn dictionary_order(r: carve::Res, found: dictionary<i64, model::EmbeddedTexture>&, out: i64[>..]&) {
    let arr = r.sys_off(r.u64at(0x30));
    if arr < 0 { return; }
    var seen = dictionary<i64, bool> {};
    for i in r.u16at(0x38) as i64 {
        let tp = r.sys_off(r.u64at(arr + 8 * i));
        if found.contains(tp) && seen.insert(tp, true) { out.push(tp); }
    }
}

// A texture dictionary's textures as PNGs, named after each texture;
// false when the resource cannot be read.
fn write_dictionary(it: const explorer::ExportItem&, dir: const u8[:], stem: const u8[:], names: NameSet&, ok: i64&) -> bool {
    var sys: u8[>..] = [];
    var gfx_data: u8[>..] = [];
    if !carve::load(it.path, it.streams, sys, gfx_data, true) { return false; }
    let r = carve::Res { sys: sys, gfx: gfx_data };
    var found = dictionary<i64, model::EmbeddedTexture> {};
    model::read_texture_dictionary(r, found);
    var order: i64[>..] = [];
    dictionary_order(r, found, order);
    for tp in order {
        let t = found.get(tp);
        guard t else { return false; }
        var rgba: u8[>..] = [];
        let w, h, mip, decoded = model::decode_embedded(r, t, 0, rgba);
        if !decoded { continue; }
        let name = unique_stem(names, t.name, str(stem, "_"), tp as u64);
        if !imaging::png_write(explorer::out_path(dir, name, ".png", false), rgba, w, h) { return false; }
        ok++;
    }
    return true;
}

fn export_textures(job: const ArchiveJob&) -> u8[>..] {
    var names = NameSet { .. };
    var ok = 0;
    var failed = 0;
    for it, idx in job.items {
        let stem = unique_stem(names, it.name, "tex_", it.entry.offset);
        var done = false;
        if it.kind == carve::Kind.Dds || it.kind == carve::Kind.Png {
            var raw: u8[>..] = [];
            let ext = if it.kind == carve::Kind.Png { ".png" } else { ".dds" };
            done = explorer::read_entry(it, raw) && write_file(explorer::out_path(job.out_dir, stem, ext, true), raw);
            if done { ok++; }
        } else {
            done = write_dictionary(it, job.out_dir, stem, names, ok);
        }
        if !done { failed++; }
        if (idx + 1) % 50 == 0 || idx + 1 == job.items.len { progress("textures", idx + 1, job.items.len, ok, failed); }
    }
    var head: u8[>..] = [];
    head.append("Exported "); n0(head, ok); format(head, " texture file(s) from ", job.label);
    return summary(head, failed, job.out_dir);
}

fn store_texture_png(st: const ttpf::TtpfStore&, k: i64, t: const StoreTexture&, path: const u8[:]) -> bool {
    if k >= st.textures.len || st.textures[k].hash != t.hash { return false; }
    var d = ttpf::DecodedTexture { .. };
    return ttpf::decode(st, st.textures[k], 0, d).len == 0 && imaging::png_write(path, d.rgba, d.width, d.height);
}

fn export_store(job: const ArchiveJob&) -> u8[>..] {
    var st = ttpf::TtpfStore { .. };
    let opened = ttpf::open(job.store_path, st).len == 0;
    var names = NameSet { .. };
    var ok = 0;
    var failed = 0;
    for t, k in job.textures {
        let stem = unique_stem(names, t.name, "tex_", t.virt);
        if opened && store_texture_png(st, k, t, explorer::out_path(job.out_dir, stem, ".png", false)) { ok++; } else { failed++; }
        if (k + 1) % 50 == 0 || k + 1 == job.textures.len { progress("textures", k + 1, job.textures.len, ok, failed); }
    }
    var head: u8[>..] = [];
    head.append("Exported "); n0(head, ok); format(head, " texture file(s) from ", job.label);
    return summary(head, failed, job.out_dir);
}

// The whole export; its last status line.
fn run(job: const ArchiveJob&) -> u8[>..] {
    if !index::make_dirs(job.out_dir) {
        let what = if job.what == ARCHIVE_AUDIO { "Audio archive" } else if job.what == ARCHIVE_TEXTURES { "Texture archive" } else { "Texture store" };
        return str(what, " export failed: cannot create ", job.out_dir, ".");
    }
    if job.what == ARCHIVE_AUDIO { return export_audio(job); }
    if job.what == ARCHIVE_TEXTURES { return export_textures(job); }
    return export_store(job);
}

thread_fn archive_export_thread(job: ArchiveJob) {
    let text = run(job);
    var p = explorer::ExportProgress { text: [], finished: true };
    p.text.append(text[..min(text.len, 300)]);
    qput(p);
}

// --- on the main thread ---

// The source chosen when the folder picker opened: an archive (its index
// row, -1 when it is not indexed) or a texture store (a row of tex_stores),
// and its name for the status line.
var picking = NOTHING;
var pick_archive: i64 = -1;
var pick_store: i64 = -1;
var pick_label: u8[>..];

fn archive_item(row: i64) -> explorer::ExportItem {
    let e = game::ix.entries[row];
    var full: u8[>..] = [];
    game::archive_file(e, full);
    var streams: carve::ZStream[>..] = [];
    streams.append(index::streams_of(game::ix, e));
    return explorer::ExportItem { texture: false, model: false, kind: e.kind, hash: 0, entry: index::to_carved(e),
                                  path: copy(full), name: index::display(game::ix, e), streams: copy(streams) };
}

// The archive's entries the export takes (the C#'s Where), in offset order.
fn archive_entries(what: i64, archive: i64, out: i64[>..]&) {
    if archive < 0 || archive >= game::ix.archives.len { return; }
    let a = game::ix.archives[archive];
    for k in a.first_entry..a.first_entry + a.entry_count {
        let c = game::ix.entries[k].category;
        if what == ARCHIVE_AUDIO && c == index::Category.Audio
           || what == ARCHIVE_TEXTURES && (c == index::Category.TextureDicts || c == index::Category.Resources) { out.push(k); }
    }
    stable_sort(out) { x, y => game::ix.entries[x].offset < game::ix.entries[y].offset };
}

fn start(job: ArchiveJob) {
    explorer::exporting = true;
    explorer::export_worker = thread_spawn(archive_export_thread, copy(job));
}

fn export_archive(what: i64, archive: i64, label: const u8[:], out_dir: const u8[:]) {
    var rows: i64[>..] = [];
    archive_entries(what, archive, rows);
    if rows.len == 0 {
        explorer::status(str(if what == ARCHIVE_AUDIO { "No audio entries found in " } else { "No texture resources found in " }, label, "."));
        return;
    }
    var items: explorer::ExportItem[>..] = [];
    for k in rows { items.push(archive_item(k)); }
    start(ArchiveJob { what: what, out_dir: str(out_dir), label: str(label), store_path: [], items: copy(items), textures: [] });
}

fn export_store(store: i64, out_dir: const u8[:]) {
    let s = explorer::tex_stores[store];
    let path = explorer::store_path(s);
    if s.count == 0 { explorer::status(str(explorer::file_name(path), " has no textures.")); return; }
    var list: StoreTexture[>..] = [];
    for t in explorer::store_textures(s) {
        let hex_text = ttpf::hash_hex(t);
        let resolved = stores::hash_name(hex_text);
        list.push(StoreTexture { hash: t.hash, virt: t.virt, name: if resolved.len > 0 { str(resolved) } else { copy(hex_text) } });
    }
    start(ArchiveJob { what: STORE_TEXTURES, out_dir: str(out_dir), label: str(explorer::file_name(path)), store_path: str(path),
                       items: [], textures: copy(list) });
}

fn begin_pick(what: i64, archive: i64, store: i64, label: const u8[:]) {
    if explorer::exporting || picking != NOTHING { return; }
    if !dialog::open_folder(game::root) { return; }
    picking = what;
    pick_archive = archive;
    pick_store = store;
    pick_label.clear();
    pick_label.append(label);
}

// An archive by its index row: its path below the game folder.
fn archive_label(archive: i64) -> u8[>..] {
    let a = game::ix.archives[archive];
    return str(game::ix.names[(a.path_at as i64)..a.path_at as i64 + a.path_len]);
}

// The archive a tree node stands for (TreeNode.Archive): an archive or one
// of its categories. Its index row (-1 when not indexed) and path.
fn node_archive(node: i64) -> i64, u8[>..], bool {
    if node < 0 || node >= explorer::nodes.len { return -1, [], false; }
    var n = explorer::nodes[node];
    if n.kind == explorer::NK_ARCHIVE_CATEGORY && n.parent >= 0 { n = explorer::nodes[n.parent]; }
    if n.kind != explorer::NK_ARCHIVE { return -1, [], false; }
    return n.ix_archive, str(explorer::node_rel(n)), true;
}

fn entry_archive(row: i64) -> i64, u8[>..] {
    let a = game::ix.entries[row].archive as i64;
    return a, archive_label(a);
}

// ExportAllAudioFromSelectedArchiveAsync: the selected audio entry's
// archive on the Audio page; elsewhere the tree's archive, then the
// Explorer's selected entry's, then the audio list's.
fn export_all_audio(audio_page: bool) {
    let audio_selected = audiolib::selected >= 0 && audiolib::selected < audiolib::items.len;
    if audio_page && audio_selected {
        let a, label = entry_archive(audiolib::items[audiolib::selected].row);
        begin_pick(ARCHIVE_AUDIO, a, -1, label);
        return;
    }
    if !audio_page {
        let a, label, ok = node_archive(explorer::tree_selected);
        if ok { begin_pick(ARCHIVE_AUDIO, a, -1, label); return; }
    }
    var r = explorer::Row { kind: explorer::RK_FOLDER, ref: -1 };
    if explorer::current_row(r) && r.kind == explorer::RK_ENTRY {
        let a, label = entry_archive(r.ref);
        begin_pick(ARCHIVE_AUDIO, a, -1, label);
        return;
    }
    if audio_selected {
        let a, label = entry_archive(audiolib::items[audiolib::selected].row);
        begin_pick(ARCHIVE_AUDIO, a, -1, label);
        return;
    }
    explorer::status("Select an archive or audio entry first.");
}

fn node_store(node: i64) -> i64 {
    if node < 0 || node >= explorer::nodes.len || explorer::nodes[node].kind != explorer::NK_TEXTURE_STORE { return -1; }
    return explorer::nodes[node].store;
}

// ExportAllTexturesFromSelectedArchiveAsync: a texture store selected in
// the tree or the list, else the tree's archive or the selected entry's.
fn export_all_textures() {
    var r = explorer::Row { kind: explorer::RK_FOLDER, ref: -1 };
    let has_row = explorer::current_row(r);
    var store = node_store(explorer::tree_selected);
    if store < 0 && has_row && r.kind == explorer::RK_FOLDER { store = node_store(r.ref); }
    if store >= 0 {
        begin_pick(STORE_TEXTURES, -1, store, explorer::file_name(explorer::store_path(explorer::tex_stores[store])));
        return;
    }
    let a, label, ok = node_archive(explorer::tree_selected);
    if ok { begin_pick(ARCHIVE_TEXTURES, a, -1, label); return; }
    if has_row && r.kind == explorer::RK_ENTRY {
        let ea, elabel = entry_archive(r.ref);
        begin_pick(ARCHIVE_TEXTURES, ea, -1, elabel);
        return;
    }
    explorer::status("Select an archive first.");
}

fn poll_picker() {
    if picking == NOTHING { return; }
    var path: u8[>..] = [];
    let answer = dialog::poll(path);
    if answer == 0 { return; }
    let what = picking;
    picking = NOTHING;
    if answer < 0 { return; }
    if what == STORE_TEXTURES {
        if pick_store < explorer::tex_stores.len { export_store(pick_store, path); }
    } else {
        export_archive(what, pick_archive, pick_label, path);
    }
}

// --- the Explorer tool strip's Export All (Archive) flyout ---

// A Button.Flyout: open under its button (where the strip drew it this
// frame), toggled by it, closed by a press anywhere else, Escape, or a
// chosen item.
var flyout_open = false;
var flyout_button = ui::rect(0.0, 0.0, 0.0, 0.0);
var button_drawn = false;

// The tool strip drew the button at `r` this frame.
fn place_button(r: ui::Rect) {
    flyout_button = r;
    button_drawn = true;
}

let FLYOUT_ITEMS = ["Audio WAVs", "Textures (PNG)"];

// After the main window, before theme::flyouts_end: the flyout in the
// submenus' window, centred under its button (Placement Bottom).
fn draw_flyout(ctx: ui::Context) {
    // Its button not drawn this frame (another page): it closes with it.
    if !button_drawn { flyout_open = false; }
    guard flyout_open else { return; }
    let size = float2 { theme::menu_w(theme::widest(FLYOUT_ITEMS, true), 0.0, false, false),
                        theme::menu_h(FLYOUT_ITEMS.len * theme::CONTEXT_ITEM_H) };
    let b = ui::rect(floor(flyout_button.x + (flyout_button.w - size.x) / 2.0), flyout_button.y + flyout_button.h, size.x, size.y);
    let m = gate::mouse(ctx);
    let pressed_away = (gate::went_down(ctx, ui::BUTTON_LEFT) || gate::went_down(ctx, ui::BUTTON_RIGHT))
                       && !gate::inside(b, m) && !gate::inside(flyout_button, m);
    if pressed_away || gfx::key_pressed("Escape") || theme::flyout_begun { flyout_open = false; return; }

    var st = ui::style(ctx);
    st.window.padding = float2 { 1.0, theme::MENU_EDGE };
    st.window.spacing = float2 { 0.0, 0.0 };
    st.window.border = 0.0;
    st.window.fixed_background = ui::style_item_color(theme::CLEAR);
    ui::push_style(ctx, st);
    let layer = gate::enter(gate::MENU);
    theme::flyout_begun = true;
    var chosen = -1;
    if ui::begin(ctx, theme::FLYOUT_WINDOW, b, ui::WINDOW_NO_SCROLLBAR) {
        gate::cover(b);
        theme::flyout_face(ctx, b);
        theme::menu_big = true;
        theme::menu_chevrons = false;
        for label, i in FLYOUT_ITEMS {
            let r, p = theme::menu_row(ctx, false, false);
            if r.w <= 0.0 { continue; }
            theme::menu_label(ctx, r, label, false, theme::menu_font(), theme::pal.text);
            if p.click { chosen = i; }
        }
    }
    ui::end(ctx);
    gate::leave(layer);
    ui::pop_style(ctx);
    if chosen < 0 { return; }
    flyout_open = false;
    if chosen == 0 { export_all_audio(false); } else { export_all_textures(); }
}

// Each frame, after the main window: the picker's answer and the flyout.
fn frame(ctx: ui::Context) {
    poll_picker();
    draw_flyout(ctx);
    button_drawn = false;
}
