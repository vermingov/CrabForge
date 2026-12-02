// CrabForge probes, the developer research tool: goose build crabforge_probe.goose -o /tmp/probe
// One command per C# `args is [...]` pattern in tools/RageForge.Probe/Program.cs (legacy branch),
// tried in the same order; anything else prints the usage text.

import std;
import os;
import tools.probe.common;
import tools.probe.usage;
import tools.probe.fields;
import tools.probe.links;
import tools.probe.models;
import tools.probe.scene_stats;
import tools.probe.radio;

fn run(a: const u8[:][:]) -> i32 {
    let n = a.len;
    if n == 0 { return -1; }
    let c = a[0];
    if c == "radio-export" && n == 3 { return probe::cmd_radio_export(a); }
    if c == "awc-export" && n >= 5 { return probe::cmd_awc_export(a); }
    if c == "near-entities" && n == 5 { return probe::cmd_near_entities(a); }
    if c == "tier-diff" && n >= 2 { return probe::cmd_tier_diff(a); }
    if c == "lod-links4" && n == 2 { return probe::cmd_lod_links4(a); }
    if c == "block-parents" && n == 3 { return probe::cmd_block_parents(a); }
    if c == "lod-links3" && n == 2 { return probe::cmd_lod_links3(a); }
    if c == "schema-dump" && n == 3 { return probe::cmd_schema_dump(a); }
    if c == "tint-check" && n == 4 { return probe::cmd_tint_check(a); }
    if c == "entity-schema" && n == 2 { return probe::cmd_entity_schema(a); }
    if c == "lod-levels" && n == 3 { return probe::cmd_lod_levels(a); }
    if c == "lod-dict" && n == 3 { return probe::cmd_lod_dict(a); }
    if c == "awc-multi" && n == 3 { return probe::cmd_awc_multi(a); }
    if c == "awc-info" && n == 3 { return probe::cmd_awc_info(a); }
    if c == "area-stats" && n == 4 { return probe::cmd_area_stats(a); }
    if c == "load-profile" && n == 4 { return probe::cmd_load_profile(a); }
    if c == "scene-stats" && n == 4 { return probe::cmd_scene_stats(a); }
    if c == "placement" && n == 4 { return probe::cmd_placement(a); }
    if c == "world-survey" && n == 4 { return probe::cmd_world_survey(a); }
    if c == "interior-link" && n == 5 { return probe::cmd_interior_link(a); }
    if c == "drawable-tree" && n == 3 { return probe::cmd_drawable_tree(a); }
    if c == "parent-probe" && n == 4 { return probe::cmd_parent_probe(a); }
    if c == "entity-raw" && n == 4 { return probe::cmd_entity_raw(a); }
    if c == "dict-show" && n == 3 { return probe::cmd_dict_show(a); }
    if c == "lod-uvs" && n == 4 { return probe::cmd_lod_uvs(a); }
    if c == "blob-dump" && n == 3 { return probe::cmd_blob_dump(a); }
    if c == "mesh-info" && n == 3 { return probe::cmd_mesh_info(a); }
    if c == "bad-geom" && n == 4 { return probe::cmd_bad_geom(a); }
    if c == "shader-survey" && n == 4 { return probe::cmd_shader_survey(a); }
    if c == "field-entities" && n == 5 { return probe::cmd_field_entities(a); }
    if c == "who-places" && n == 6 { return probe::cmd_who_places(a); }
    if c == "small-fields" && n >= 2 { return probe::cmd_small_fields(a); }
    if c == "field-rows" && n == 5 { return probe::cmd_field_rows(a); }
    if c == "lod-links" && n == 2 { return probe::cmd_lod_links(a); }
    if c == "parent-fields" && n == 2 { return probe::cmd_parent_fields(a); }
    if c == "lod-links2" && n == 2 { return probe::cmd_lod_links2(a); }
    if c == "decal-survey" && n == 4 { return probe::cmd_decal_survey(a); }
    if c == "near-blocks" && n == 4 { return probe::cmd_near_blocks(a); }
    if c == "dict-pairing" && n == 4 { return probe::cmd_dict_pairing(a); }
    if c == "lod-float" && n == 4 { return probe::cmd_lod_float(a); }
    if c == "lod-stats" && n == 2 { return probe::cmd_lod_stats(a); }
    if c == "tag-stats" && n == 2 { return probe::cmd_tag_stats(a); }
    if c == "hash-hunt" && n == 4 { return probe::cmd_hash_hunt(a); }
    if c == "sys-dump" && n == 5 { return probe::cmd_sys_dump(a); }
    if c == "interior-header" && n == 3 { return probe::cmd_interior_header(a); }
    if c == "placement-survey" && n == 3 { return probe::cmd_placement_survey(a); }
    if c == "memory" && n == 2 { return probe::cmd_memory(a); }
    if c == "drawables" && n >= 2 { return probe::cmd_drawables(a); }
    if c == "carve" && n >= 2 { return probe::cmd_carve(a); }
    return -1;
}

fn main() {
    let argv = args();
    var a: const u8[:][>..] = [];
    for x in argv[1..] { a.push(x); }
    let code = run(a);
    if code >= 0 { exit(code); }
    probe::usage();
    exit(if a.len == 0 { 0 } else { 1 });
}
