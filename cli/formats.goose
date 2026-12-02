// The format commands: info, ttpf list/dump/dump-all, shaders, materials, meshes.

import std;
import os;
import dictionary;
import core.fsutil;
import core.rpf9.header;
import core.carve.kind;
import core.carve.carver;
import core.carve.resource;
import core.world.ordinal;
import core.index.asset_category;
import core.index.game_index;
import core.index.cache;
import core.index.indexer;
import core.ttpf.store;
import core.ttpf.texture;
import core.ttpf.decoder;
import core.imaging.png;
import core.model.texture_catalog;
import core.model.materials;
import core.model.mesh_report;
import core.shaders.ps09;
import core.shaders.rdna2;
import cli.text;
import cli.index_view;
namespace cli;

fn cmd_info(path: const u8[:]) -> i32 {
    if !file_exists(path) { err_line(str("File not found: ", path)); return 1; }
    var buf: u8[>..] = [];
    if read_file(path, 0, rpf9::HEADER_SIZE, buf) < rpf9::HEADER_SIZE {
        err_line("File too small to contain an RPF9 header.");
        return 1;
    }
    let h, ok = rpf9::read_header(buf);
    if !ok { err_line("Not an RPF9 archive: magic mismatch at offset 0."); return 1; }
    print("RPF9 archive: ", file_name(path));
    print("  count       : ", h.count);
    print("  shape       : ", if rpf9::shape(h) == 2 { "hierarchical" } else { "flat" }, " (flags byte0=0x",
          hex(rpf9::shape(h), 2), ")");
    print("  key_id      : ", hex(h.key_id, 8));
    print("  toc_end     : ", h.toc_end);
    print("  toc_field_b : ", h.toc_field_b);
    print("  names_size  : ", h.names_size, " (decompressed)");
    print("  tail_size   : ", rpf9::tail_size(h));
    print("  toc_hash    : ", rpf9::toc_hash_hex(h));
    print("  layout ok   : ", if rpf9::constants_match(h) { "True" } else { "False" });
    print("  toc         : encrypted, not decrypted by CrabForge (entries are located by scanning; paths and file names from the table of contents are unavailable, displayed names come from resource data or are generated)");
    return 0;
}

// TtpfStore.Open threw when it failed and nothing caught it; here the
// message goes to stderr with exit code 1.
fn open_store(path: const u8[:], s: ttpf::TtpfStore&) -> bool {
    let err = ttpf::open(path, s);
    if err.len == 0 { return true; }
    err_line(err);
    return false;
}

fn cmd_ttpf_list(path: const u8[:]) -> i32 {
    if !file_exists(path) { err_line(str("File not found: ", path)); return 1; }
    var s = ttpf::TtpfStore { .. };
    if !open_store(path, s) { return 1; }
    print("TTPF store: ", file_name(path), "  (", s.textures.len, " textures)");
    for &t in s.textures {
        var line: u8[>..] = [];
        format(line, "  ", if ttpf::decodable(t) { " " } else { "!" }, " ", ttpf::hash_hex(t), "  ");
        rcol(line, str(t.width), 5);
        line.push('x');
        col(line, str(t.height), 5);
        line.push(' ');
        col(line, ttpf::format_name(t), 16);
        format(line, " mips=", ttpf::mips(t), " tile=", ttpf::tile_mode(t), " size=", t.size);
        print(line);
    }
    return 0;
}

// Decodes one texture to `png`; an error message, empty on success.
fn dump_texture(s: ttpf::TtpfStore&, t: ttpf::TtpfTexture&, png: const u8[:]) -> u8[>..] {
    var dec = ttpf::DecodedTexture { .. };
    let err = ttpf::decode(s, t, 0, dec);
    if err.len > 0 { return err; }
    if !imaging::png_write(png, dec.rgba, dec.width, dec.height) { return str("Could not write '", png, "'."); }
    return [];
}

fn raw_wanted() -> bool {
    var v: u8[>..] = [];
    if env("CRABFORGE_RAW", v) && v == "1" { return true; }
    v.clear();
    return env("RAGEFORGE_RAW", v) && v == "1";
}

fn cmd_ttpf_dump(args: u8[:][:]) -> i32 {
    let path = args[2];
    let out_dir = args[3];
    if !file_exists(path) { err_line(str("File not found: ", path)); return 1; }
    index::make_dirs(out_dir);
    var s = ttpf::TtpfStore { .. };
    if !open_store(path, s) { return 1; }
    let has_filter = args.len >= 5;
    let filter = if has_filter { args[4] } else { "" };
    let raw = raw_wanted();
    var ok = 0;
    var failed = 0;
    for &t in s.textures {
        if has_filter && !contains_ci(ttpf::format_name(t), filter) { continue; }
        let hash = ttpf::hash_hex(t);
        var err: u8[>..] = [];
        if raw {
            var data: u8[>..] = [];
            let skipped, rerr = ttpf::read_texture(s, t, t.size, data);
            err.append(rerr);
            if err.len == 0 {
                var file: u8[>..] = [];
                fsutil::join(file, out_dir, str(hash, "_", t.width, "x", t.height, "_m", ttpf::mips(t), "_t",
                                                ttpf::tile_mode(t), ".raw"));
                if !write_file(file, data) { err.append(str("Could not write '", file, "'.")); }
            }
        }
        if err.len == 0 {
            var png: u8[>..] = [];
            fsutil::join(png, out_dir, str(hash, ".png"));
            err.append(dump_texture(s, t, png));
        }
        if err.len == 0 { ok++; continue; }
        failed++;
        if has_filter { err_line(str(hash, " ", ttpf::format_name(t), " ", t.width, "x", t.height, ": ", err)); }
    }
    print("Decoded ", ok, " textures, ", failed, " failed -> ", out_dir);
    return 0;
}

fn cmd_ttpf_dump_all(root: const u8[:], all_out: const u8[:]) -> i32 {
    if !is_dir(root) { err_line(str("Folder not found: ", root)); return 1; }
    index::make_dirs(all_out);
    var list: u8[>..] = [];
    fsutil::find_files(root, ".ttpf", list);
    var files = split(list, '\n');
    if files.len > 0 && files[files.len - 1].len == 0 { files.pop(); }
    stable_sort(files) { a, b => less_ci(a, b) };
    var ok = 0;
    var failed = 0;
    var stores = 0;
    for file in files {
        var s = ttpf::TtpfStore { .. };
        if ttpf::open(file, s).len > 0 { continue; }
        stores++;
        var rel: u8[>..] = [];
        index::relative_to(rel, root, file);
        let stem = if fsutil::ends_with_ci(rel, ".ttpf") { rel[..rel.len - 5] } else { rel[..] };
        var dir: u8[>..] = [];
        fsutil::join(dir, all_out, stem);
        index::make_dirs(dir);
        for &t in s.textures {
            var png: u8[>..] = [];
            fsutil::join(png, dir, str(ttpf::hash_hex(t), ".png"));
            if file_exists(png) || dump_texture(s, t, png).len == 0 { ok++; } else { failed++; }
        }
        print(rel, "  (", ok, " ok, ", failed, " failed)");
    }
    print("Done: ", ok, " textures from ", stores, " stores (", failed, " failed) -> ", all_out);
    return 0;
}

// A model resolved by name, loaded with the game's textures and described by
// `DESCRIBE(r, catalog, text)`, which is printed.
fn describe_model<DESCRIBE>(root: const u8[:], name: const u8[:]) -> i32 {
    var ix = index::Index { .. };
    index::load_cached(ix, root, index_dir());
    var row = -1;
    for e, i in ix.entries {
        if eq_ci(index::name(ix, e), name) && index::is_model(e.category) { row = i; break; }
    }
    if row < 0 { err_line(str("'", name, "' not in the index.")); return 1; }
    let e = ix.entries[row];
    var catalog = model::TextureCatalog { .. };
    model::build_catalog(catalog, root);
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    if !carve::load(archive_file(ix, root, e), index::streams_of(ix, e), sys, gfx, true) {
        err_line(str(index::display(ix, e), ": the resource could not be read."));
        return 1;
    }
    var text: u8[>..] = [];
    DESCRIBE(carve::Res { sys: sys, gfx: gfx }, catalog, text);
    write_stdout(text);
    return 0;
}

fn cmd_materials(root: const u8[:], name: const u8[:]) -> i32 {
    return describe_model(root, name) { r, catalog, text => model::describe_materials(r, catalog, text) };
}

fn cmd_meshes(root: const u8[:], name: const u8[:]) -> i32 {
    return describe_model(root, name) { r, catalog, text => model::describe_meshes(r, catalog, text) };
}

fn is_unresolved(m: const u8[:]) -> bool {
    find(m, "_op") >= 0 || find(m, "_sop") >= 0 || find(m, "_vop") >= 0 || m == ".word"
}

struct Unknown { key: u8[..64], count: i64 }

fn cmd_shaders(args: u8[:][:]) -> i32 {
    let archive = args[1];
    var entries: carve::Entry[>..] = [];
    var table: carve::ZStream[>..] = [];
    carve::scan_archive(archive, entries, table) { done, total => };
    var at = -1;
    for e, i in entries { if e.kind == carve::Kind.Shader { at = i; break; } }
    if at < 0 { err_line("No PS09 pipeline cache found."); return 1; }
    var raw: u8[>..] = [];
    carve::read_all(archive, entries[at], table, raw);
    var cache = shaders::Ps09Cache { raw: raw, .. };
    if !cache.parse_ps09(raw) { err_line("Invalid PS09 cache."); return 1; }

    if args.len >= 3 {
        let si, ok = parse_i32(args[2]);
        if ok && si < 0 {
            // cache.Shaders[si] threw here, uncaught.
            err_line("Index was out of range. Must be non-negative and less than the size of the collection. (Parameter 'index')");
            return 1;
        }
        if ok && si < cache.shaders.len {
            let sh = cache.shaders[si];
            if args.len == 4 && args[3] == "--hlsl" {
                print(shaders::pseudo_hlsl(sh, cache.code(sh)));
            } else {
                print(shaders::listing(sh, cache.shader_bindings(sh), cache.code(sh)));
            }
            return 0;
        }
    }
    if args.len == 3 && args[2] == "--coverage" {
        var counts = dictionary<u8[..64], i64> {};
        var total = 0;
        for sh in cache.shaders {
            for &i in shaders::decode(shaders::skip_prologue(cache.code(sh))) {
                total++;
                if !is_unresolved(i.mnemonic) { continue; }
                var key: u8[..64] = [];
                format(key, enum_name(i.encoding), " ", i.mnemonic);
                counts.update(key, 0) { it += 1; };
            }
        }
        var rows: Unknown[>..] = [];
        var bad = 0;
        counts.each() { k, n => rows.push(Unknown { key: k, count: n }); bad += n; };
        sort(rows) { a, b => a.count > b.count || (a.count == b.count && compare(a.key, b.key) < 0) };
        print(n0(total), " instructions, ", n0(bad), " unresolved (", f(100.0 * bad / max(1, total), 3), "%)");
        for r in rows[..min(rows.len, 30)] {
            var line: u8[>..] = [];
            line.append("  ");
            rcol(line, n0(r.count), 9);
            format(line, "  ", r.key);
            print(line);
        }
        return 0;
    }

    print("id ", cache.id, "  driver ", cache.driver, "  graphics PSOs ", n0(cache.graphics_psos), "  compute PSOs ",
          n0(cache.compute_psos), "  code base 0x", hex(cache.code_base as u64));
    var counts: i64[8] = [0; 8];
    for sh in cache.shaders { counts[world::ord(sh.stage)] += 1; }
    var k = 0;
    const for <N, V> in variants<shaders::ShaderStage> {
        let c = counts[k];
        k++;
        if c > 0 {
            var line: u8[>..] = [];
            line.append("  ");
            col(line, N, 12);
            line.push(' ');
            rcol(line, n0(c), 7);
            print(line);
        }
    }
    print(n0(cache.shaders.len), " shaders");
    return 0;
}
