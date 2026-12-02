// The usage text, printed for no arguments or a command line no probe matches.

import std;
namespace probe;

fn usage() {
    print("""
        crabforge-probe - CrabForge reverse-engineering probes

          crabforge-probe radio-export <root> <out.json>
          crabforge-probe awc-export <root> <archive> <offset> <out.json>
          crabforge-probe entity-schema <root>
          crabforge-probe tint-check <root> <everyNthBlock> <models>
          crabforge-probe schema-dump <root> <block>
          crabforge-probe lod-links3 <root>
          crabforge-probe block-parents <root> <block>
          crabforge-probe lod-links4 <root>
          crabforge-probe tier-diff <root> [x y radius]
          crabforge-probe near-entities <root> <x> <y> <radius>
          crabforge-probe lod-levels <root> <take>
          crabforge-probe lod-dict <root> <take>
          crabforge-probe ped-parts <root> <prefix> ...
          crabforge-probe awc-multi <root> <take>
          crabforge-probe awc-info <root> <take>
          crabforge-probe area-stats <root> <place> <radius>
          crabforge-probe load-profile <root> <place> <radius>
          crabforge-probe scene-stats <root> <archive> <offset>
          crabforge-probe placement <root> <archive> <offset>
          crabforge-probe world-survey <root> <place> <radius>
          crabforge-probe interior-link <root> <place> <interior> <radius>
          crabforge-probe drawable-tree <root> <name>
          crabforge-probe parent-probe <root> <place> <radius>
          crabforge-probe entity-raw <root> <where> <count>
          crabforge-probe dict-show <root> <where>
          crabforge-probe lod-uvs <root> <place> <radius>
          crabforge-probe blob-dump <root> <name>
          crabforge-probe mesh-info <root> <name>
          crabforge-probe bad-geom <root> <place> <radius>
          crabforge-probe shader-survey <root> <place> <radius>
          crabforge-probe field-entities <root> <where> <field> <count>
          crabforge-probe who-places <root> <name> <x> <y> <radius>
          crabforge-probe small-fields <root> <where...>
          crabforge-probe field-rows <root> <where> <field> <stride>
          crabforge-probe lod-links <root>
          crabforge-probe parent-fields <root>
          crabforge-probe lod-links2 <l2Root>
          crabforge-probe decal-survey <root> <place> <radius>
          crabforge-probe near-blocks <root> <x> <y>
          crabforge-probe dict-pairing <root> <dict> <archetypes>
          crabforge-probe lod-float <root> <place> <radius>
          crabforge-probe lod-stats <root>
          crabforge-probe tag-stats <root>
          crabforge-probe hash-hunt <root> <hash> <subs>
          crabforge-probe sys-dump <root> <where> <start> <length>
          crabforge-probe interior-header <root> <name>
          crabforge-probe placement-survey <root> <archive>
          crabforge-probe find-u32 <root> <archive> <out> <values...>
          crabforge-probe pso-find <root> <archive> <out> <names...>
          crabforge-probe memory <root>
          crabforge-probe txd-probe <archive> ...
          crabforge-probe audio-export <archive> <index> <out>
          crabforge-probe export-glb <archive> <maxMb> <startMb> <out>
          crabforge-probe drawables <archive> ...
          crabforge-probe carve <archive> ...
        """);
}
