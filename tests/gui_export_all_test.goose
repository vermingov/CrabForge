// Export All from an archive (gui/explorer/export_all.goose) on a synthetic
// archive: audio banks to WAV and raw AWC, dictionaries to PNG, a texture
// store, the names .NET's case-insensitive set gave, the status lines, and
// one export through the worker. AOT only (the worker is a thread).

import std;
import vec;
import os;
import gfx;
import ui;
import core.zlib;
import core.awc.file;
import core.imaging.png;
import core.carve.carver;
import core.carve.kind;
import core.index.game_index;
import core.index.asset_category;
import core.ttpf.texture;
import core.ttpf.store;
import gui.theme;
import gui.gate;
import gui.game;
import gui.app;
import gui.explorer.tree;
import gui.explorer.state;
import gui.explorer.rows;
import gui.explorer.exporting;
import gui.explorer.export_all;
import gui.audio.library;
import tests.check;
import tests.fixtures;
import tests.awc_test;
namespace gui_export_all_test;

var file: u8[>..];

fn add_entry(kind: carve::Kind, cat: index::Category, tag: const u8[:], name: const u8[:]) -> index::Entry {
    var e = default<index::Entry>();
    e.archive = 0;
    e.offset = file.len as u64;
    e.kind = kind;
    e.category = cat;
    e.tag.append(tag);
    let at, len = index::add_text(game::ix, name);
    e.name_at = at;
    e.name_len = len;
    return e;
}

fn add_raw(kind: carve::Kind, cat: index::Category, name: const u8[:], blob: const u8[:]) {
    var e = add_entry(kind, cat, "", name);
    e.size = blob.len as u64;
    file.append(blob);
    while file.len % 16 != 0 { file.push(0); }
    game::ix.entries.push(e);
}

fn add_pages(cat: index::Category, tag: const u8[:], name: const u8[:], sys: const u8[:], gfx_page: const u8[:]) {
    var e = add_entry(carve::Kind.Resource, cat, tag, name);
    e.first_stream = game::ix.streams.len;
    e.stream_count = 2;
    for page in [sys, gfx_page] {
        var z: u8[>..] = [];
        zlib::compress(page, z);
        game::ix.streams.push(carve::ZStream { offset: file.len as u64, csize: z.len as u64, usize: page.len as u64 });
        file.append(z);
        while file.len % 16 != 0 { file.push(0); }
    }
    e.size = file.len as u64 - e.offset;
    game::ix.entries.push(e);
}

// An AWC of `streams` Opus streams, a short tone each.
fn awc_bank(streams: i64) -> u8[>..] {
    var packets: u8[][>..] = [];
    var tone: i16[>..] = [];
    encode_tone(10, packets, tone);
    var body: u8[>..] = [];
    pack_blocks(packets, body);
    let doff = 16 + 4 * streams + 16 * streams;
    var buf = zeros(doff);
    buf[..4].copy_from("ADAT");
    put(buf, 6, 0xFF00, 2);
    put(buf, 8, streams as u64, 4);
    put(buf, 12, doff as u64, 4);
    var payload = doff;
    for s in streams {
        put(buf, 16 + 4 * s, (2 << 29) | (0x700 + s) as u64, 4);
        let chunks = 16 + 4 * streams + 16 * s;
        put(buf, chunks, chunk_word(awc::TAG_FORMAT, 10, payload as u64), 8);
        put(buf, chunks + 8, chunk_word(awc::TAG_DATA, body.len as u64, (payload + 10) as u64), 8);
        payload += 10 + body.len;
    }
    for s in streams {
        let fmt = buf.len;
        buf.push_n(0, 10);
        put(buf, fmt, 10 * 960, 4);
        put(buf, fmt + 8, 48000, 2);
        buf.append(body);
    }
    return buf;
}

// A texture dictionary: a 64x32 BC1 texture per name, its struct at
// 0x100 * (k + 1), its name after 8 zero bytes 0x80 further.
fn dictionary(names: const u8[:][:]) -> u8[>..], u8[>..] {
    let n = names.len;
    var sys = zeros(0x100 * (n + 1) + 0x100);
    fixtures::put64(sys, 0x20, fixtures::sp(0x40));
    fixtures::put16(sys, 0x28, n as u16);
    fixtures::put64(sys, 0x30, fixtures::sp(0x80));
    fixtures::put16(sys, 0x38, n as u16);
    fixtures::put16(sys, 0x3a, n as u16);
    var texels = zeros(1024 * n);
    for name, k in names {
        let tp = 0x100 * (k + 1);
        fixtures::put64(sys, 0x40 + 8 * k, 0x1000 + k as u64);
        fixtures::put64(sys, 0x80 + 8 * k, fixtures::sp(tp));
        fixtures::put64(sys, tp + 0x18, fixtures::gp(1024 * k));
        fixtures::put64(sys, tp + 0x30, fixtures::sp(tp + 0x80));
        fixtures::put16(sys, tp + 0x38, 64);
        fixtures::put16(sys, tp + 0x3a, 32);
        sys[tp + 0x3f] = 71;
        for c, i in name { sys[tp + 0x88 + i] = c; }
        for b in 128 { texels[1024 * k + b * 8] = 0x1f; }
    }
    return sys, texels;
}

fn exists(dir: const u8[:], name: const u8[:]) -> bool { file_exists(str(dir, "/", name)) }

fn hex(v: u64) -> u8[>..] {
    var s: u8[>..] = [];
    format_uint(s, v, 16);
    return s;
}

// The last progress line the export queued, the queue left empty.
fn last_progress() -> u8[>..] {
    var text: u8[>..] = [];
    loop {
        let p, got = qpoll<explorer::ExportProgress>();
        if !got { break; }
        text.clear();
        text.append(p.text);
    }
    return text;
}

fn job(what: i64, out_dir: const u8[:], rows: const i64[:]) -> exportall::ArchiveJob {
    var items: explorer::ExportItem[>..] = [];
    for k in rows { items.push(exportall::archive_item(k)); }
    return exportall::ArchiveJob { what: what, out_dir: str(out_dir), label: str("x64/test.rpf"), store_path: [], items: copy(items), textures: [] };
}

fn all() {
    let root = check::tmp("crabforge_export_all_game");
    make_dir(root);
    make_dir(str(root, "/x64"));
    index::clear_index(game::ix);
    file.clear();
    let path_at, path_len = index::add_text(game::ix, "x64/test.rpf");

    add_raw(carve::Kind.Audio, index::Category.Audio, "Song", awc_bank(2));
    add_raw(carve::Kind.Xml, index::Category.Configs, "config.meta", "<Items/>");
    add_raw(carve::Kind.Audio, index::Category.Audio, "song", awc_bank(1));
    add_raw(carve::Kind.Audio, index::Category.Audio, "bad:name", "not an awc");
    let first, first_gfx = dictionary(["tex_a", "tex_b"]);
    add_pages(index::Category.TextureDicts, "td", "dict", first, first_gfx);
    var px: u8[>..] = [];
    for i in 4 * 4 { px.append([(i * 9) as! u8, 90, 160, 255]); }
    var png: u8[>..] = [];
    imaging::png_write_to(png, px, 4, 4);
    add_raw(carve::Kind.Png, index::Category.TextureDicts, "pic.png", png);
    let second, second_gfx = dictionary(["TEX_A", "other"]);
    add_pages(index::Category.Resources, "td", "more", second, second_gfx);
    game::ix.archives.push(index::Archive { path_at: path_at, path_len: path_len, length: file.len, stamp: 0, first_entry: 0,
                                            entry_count: game::ix.entries.len });
    write_file(str(root, "/x64/test.rpf"), file);
    game::root.clear();
    game::root.append(root);

    // Audio: offset order, the second "song" suffixed, a bank that decodes to nothing kept as it is.
    var audio: i64[>..] = [];
    exportall::archive_entries(exportall::ARCHIVE_AUDIO, 0, audio);
    check::that(audio.len == 3 && audio[0] == 0 && audio[1] == 2 && audio[2] == 3, "export all: the archive's audio entries in offset order");
    let out = check::tmp("crabforge_export_all_audio");
    let ajob = job(exportall::ARCHIVE_AUDIO, out, audio);
    let status = exportall::run(ajob);
    check::that(status == str("Exported 4 audio file(s) from 3 AWC(s) in x64/test.rpf to ", out), str("export all audio status: ", status));
    check::that(exists(out, "Song_track00.wav") && exists(out, "Song_track01.wav"), "export all: a two-track bank as _trackNN WAVs");
    let second_song = str("song_", hex(game::ix.entries[2].offset), ".wav");
    check::that(exists(out, second_song), str("export all: a name taken in another case gets the offset: ", second_song));
    check::that(exists(out, "bad_name.awc"), "export all: an undecodable bank written raw under a safe name");
    let p = last_progress();
    check::that(p == "Exporting audio... 3/3 (4 file(s), 0 failed)", str("export all audio progress: ", p));

    // Textures: dictionaries to PNG by texture name, a PNG entry as it is.
    var tex: i64[>..] = [];
    exportall::archive_entries(exportall::ARCHIVE_TEXTURES, 0, tex);
    check::eq(tex.len, 3, "export all: dictionaries and the PNG entry");
    let tout = check::tmp("crabforge_export_all_textures");
    let tjob = job(exportall::ARCHIVE_TEXTURES, tout, tex);
    let tstatus = exportall::run(tjob);
    check::that(tstatus == str("Exported 5 texture file(s) from x64/test.rpf to ", tout), str("export all textures status: ", tstatus));
    check::that(exists(tout, "tex_a.png") && exists(tout, "tex_b.png") && exists(tout, "pic.png") && exists(tout, "other.png"),
                "export all: textures named after themselves");
    check::that(exists(tout, "TEX_A_100.png"), "export all: a texture name taken in another case gets its struct offset");
    let tp = last_progress();
    check::that(tp == "Exporting textures... 3/3 (5 file(s), 0 failed)", str("export all textures progress: ", tp));

    // A store: the fixture's texture C sits in a BCPack chunk and fails.
    var st = ttpf::TtpfStore { .. };
    let store_path = str(root, "/ttpf_store.bin");
    write_file(store_path, embed_file("data/ttpf_store.bin"));
    check::that(ttpf::open(store_path, st).len == 0, "export all: store fixture opens");
    var list: exportall::StoreTexture[>..] = [];
    for t in st.textures { list.push(exportall::StoreTexture { hash: t.hash, virt: t.virt, name: ttpf::hash_hex(t) }); }
    let sout = check::tmp("crabforge_export_all_store");
    let sjob = exportall::ArchiveJob { what: exportall::STORE_TEXTURES, out_dir: copy(sout), label: str("ttpf_store.bin"),
                                       store_path: copy(store_path), items: [], textures: copy(list) };
    let sstatus = exportall::run(sjob);
    check::that(sstatus == str("Exported 4 texture file(s) from ttpf_store.bin (1 failed) to ", sout), str("export all store status: ", sstatus));
    check::that(exists(sout, "1111222233334444.png"), "export all: a store texture named by its hash");
    last_progress();

    // Through the worker, as the GUI runs it; the status is its last line.
    let wout = check::tmp("crabforge_export_all_worker");
    exportall::start(job(exportall::ARCHIVE_AUDIO, wout, audio));
    var line: u8[>..] = [];
    var finished = false;
    for spin in 100000 {
        line.clear();
        if explorer::poll_export(line) { finished = true; break; }
        if spin % 100 == 0 { sleep_ms(1); }
    }
    check::that(finished && line == str("Exported 4 audio file(s) from 3 AWC(s) in x64/test.rpf to ", wout), str("export all worker: ", line));
    check::that(!explorer::exporting, "export all: the worker finished");

    // Nothing to export: the status says so and no picker opens.
    explorer::pending_status.clear();
    exportall::export_archive(exportall::ARCHIVE_AUDIO, -1, "x64/other.rpf", wout);
    check::that(explorer::pending_status == "No audio entries found in x64/other.rpf.", "export all: an archive without audio");
    exportall::export_archive(exportall::ARCHIVE_TEXTURES, -1, "x64/other.rpf", wout);
    check::that(explorer::pending_status == "No texture resources found in x64/other.rpf.", "export all: an archive without textures");
    explorer::tree_selected = -1;
    explorer::cur_row = -1;
    audiolib::selected = -1;
    exportall::export_all_audio(true);
    check::that(explorer::pending_status == "Select an archive or audio entry first.", "export all audio: nothing selected");
    exportall::export_all_textures();
    check::that(explorer::pending_status == "Select an archive first.", "export all textures: nothing selected");
    explorer::status_pending = false;

    flyout(root);
}

fn draw(s: app::State&, ctx: ui::Context) {
    gfx::frame();
    app::input(ctx);
    app::frame(s, ctx);
    gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
    gfx::end_pass();
    ui::render(ctx);
}

fn frames(s: app::State&, ctx: ui::Context, n: i64) { for i in n { draw(s, ctx); } }

fn click_at(s: app::State&, ctx: ui::Context, x: f32, y: f32) {
    gfx::inject_mouse(x, y, 0, false);
    draw(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, true);
    draw(s, ctx);
    gfx::inject_mouse(x, y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
}

fn menu_covers() -> bool {
    for c in gate::last_covers { if c.layer == gate::MENU { return true; } }
    return false;
}

// The Explorer tool strip's flyout through the whole GUI: it opens under its
// button, an item acts and closes it, a press elsewhere closes it.
// CRABFORGE_SHOTS=<dir> keeps screenshots of both tool strips.
fn flyout(root: const u8[:]) {
    guard gfx::open_headless(1400, 860) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    theme::fonts = theme::load_fonts(1.0);
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    var s = app::State { started: true, .. };
    game::generation++;
    frames(s, ctx, 4);
    var shots: u8[>..] = [];
    env("CRABFORGE_SHOTS", shots);

    let b = exportall::flyout_button;
    check::that(b.w > 0.0, "export all: the Explorer tool strip has the button");
    let bx = b.x + b.w * 0.5;
    let by = b.y + b.h * 0.5;
    click_at(s, ctx, bx, by);
    check::that(exportall::flyout_open && menu_covers(), "export all: a click on the button opens its flyout");
    if shots.len > 0 { gfx::screenshot(str(shots, "/explorer-flyout.png")); }
    explorer::tree_selected = -1;
    explorer::cur_row = -1;
    // The second item, Textures (PNG), with nothing selected.
    click_at(s, ctx, bx, b.y + b.h + theme::MENU_EDGE + 1.5 * theme::CONTEXT_ITEM_H);
    check::that(!exportall::flyout_open, "export all: a chosen item closes the flyout");
    check::that(game::status == "Select an archive first.", str("export all: Textures (PNG) acted: ", game::status));

    click_at(s, ctx, bx, by);
    check::that(exportall::flyout_open, "export all: the button opens it again");
    click_at(s, ctx, bx, by);
    check::that(!exportall::flyout_open, "export all: and a second click on it closes it");
    click_at(s, ctx, bx, by);
    click_at(s, ctx, 200.0, 600.0);
    check::that(!exportall::flyout_open, "export all: a press elsewhere closes the flyout");
    frames(s, ctx, 2);
    check::that(!menu_covers(), "export all: and its window is gone");

    click_at(s, ctx, bx, by);
    s.mode = app::MODE_AUDIO;
    frames(s, ctx, 2);
    check::that(!exportall::flyout_open, "export all: another page closes the flyout with its button");
    s.mode = app::MODE_EXPLORER;
    frames(s, ctx, 2);

    if shots.len > 0 {
        gfx::screenshot(str(shots, "/explorer-strip.png"));
        s.mode = app::MODE_AUDIO;
        frames(s, ctx, 4);
        gfx::screenshot(str(shots, "/audio-strip.png"));
        s.mode = app::MODE_EXPLORER;
        frames(s, ctx, 2);
    }
}

fn ::test_gui_export_all() { gui_export_all_test::all(); }
