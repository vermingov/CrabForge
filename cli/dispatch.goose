// The command line: which command the arguments name, and the usage text.

import std;
import os;
import cli.text;
import cli.version;
import cli.index_view;
import cli.browse;
import cli.exporting;
import cli.formats;
import cli.places;
import cli.peds;
namespace cli;

fn usage() {
    print("""
        CrabForge - RAGE engine archive toolkit (RPF9 / TTPF)

        Browse (same views as the Explorer):
          crabforge index <gameRoot>                       Index every archive (cached)
          crabforge categories <gameRoot>                  Categories with item counts
          crabforge archives <gameRoot>                    Archives with item counts
          crabforge list <gameRoot> [category] [n]         List indexed files of a category
          crabforge search <gameRoot> <text> [n]           Search every archive by name
          crabforge show <gameRoot> <name>                 Preview: model, textures, audio, video, place, text or hex
          crabforge peds <gameRoot> [filter]               Characters and animals (same list as Peds)

        Export:
          crabforge export <gameRoot> <name> <out>         Model .glb, texture dictionary .png, sound .wav, video .bk2,
                                                           interior or map block .glb, text .xml/.txt, otherwise raw
          crabforge export-all <gameRoot> <category> <out> [n]  Export every file of a category
          crabforge export-area <gameRoot> <mapBlock> <radius> <out>  Every map block within radius as one .glb (World)

        Formats:
          crabforge info <archive.rpf>                     Show the RPF9 header of an archive
          crabforge ttpf list <store.ttpf>                 List textures in a store
          crabforge ttpf dump <store.ttpf> <out> [format]  Decode every texture to PNG
          crabforge ttpf dump-all <gameRoot> <out>         Decode every store of the game
          crabforge shaders <shaders.rpf> [n] [--hlsl]     Shader cache summary or one shader's disassembly
          crabforge materials <gameRoot> <model>           Shader parameters and textures of a model
          crabforge meshes <gameRoot> <model>              Vertex streams, uv mapping, colours and texture of each mesh
          crabforge entities <gameRoot> <mapBlock> <radius>  Every placed entity near a map block, copies marked

        Program:
          crabforge version                                Show the CrabForge version
          crabforge update [--check]                       Update CrabForge (or only check for an update)

        """);
    print("Categories: ", category_names());
}

// float.TryParse(invariant) and > 0, as TryMetres did.
fn metres(text: const u8[:]) -> f32, bool {
    let v, ok = parse_flt(trim(text));
    if !ok || !(v > 0.0) { return 0.0, false; }
    return v as f32, true;
}

// The C# matched the user commands first, then Program.cs's; a shape
// neither knew falls through to the usage text.
fn run(args: u8[:][:]) -> i32 {
    let n = args.len;
    fn int_arg(k: i64, fallback: i64) -> i64 {
        if n <= k { return fallback; }
        let v, ok = parse_i32(args[k]);
        return if ok { v } else { fallback };
    }
    if n >= 1 {
        let c = args[0];
        if c == "version" && n == 1 { return cmd_version(); }
        if c == "update" && n == 1 { return cmd_update(false); }
        if c == "update" && n == 2 && args[1] == "--check" { return cmd_update(true); }
        if c == "categories" && n == 2 { return cmd_categories(args[1]); }
        if c == "archives" && n == 2 { return cmd_archives(args[1]); }
        if c == "search" && n >= 3 { return cmd_search(args[1], args[2], int_arg(3, 50)); }
        if c == "show" && n == 3 { return cmd_show(args[1], args[2]); }
        if c == "peds" && n >= 2 { return cmd_peds(args[1], n >= 3, if n >= 3 { args[2] } else { "" }); }
        if c == "export" && n == 4 { return cmd_export(args[1], args[2], args[3]); }
        if c == "export-all" && n >= 4 { return cmd_export_all(args[1], args[2], args[3], int_arg(4, 2147483647)); }
        if c == "export-area" && n == 5 {
            let m, ok = metres(args[3]);
            if ok { return cmd_export_area(args[1], args[2], m, args[4]); }
        }
        if c == "index" && n == 2 { return cmd_index(args[1]); }
        if c == "list" && n >= 2 { return cmd_list(args); }
        if c == "materials" && n == 3 { return cmd_materials(args[1], args[2]); }
        if c == "meshes" && n == 3 { return cmd_meshes(args[1], args[2]); }
        if c == "entities" && n == 4 {
            let m, ok = metres(args[3]);
            if ok { return cmd_entities(args[1], args[2], m); }
        }
        if c == "shaders" && n >= 2 { return cmd_shaders(args); }
        if c == "ttpf" && n == 4 && args[1] == "dump-all" { return cmd_ttpf_dump_all(args[2], args[3]); }
        if c == "ttpf" && n >= 4 && args[1] == "dump" { return cmd_ttpf_dump(args); }
        if c == "ttpf" && n == 3 && args[1] == "list" { return cmd_ttpf_list(args[2]); }
        if c == "info" && n == 2 { return cmd_info(args[1]); }
    }
    usage();
    return if n == 0 { 0 } else { 1 };
}
