import std;
import os;
import math;
import vec;
import binary;
import core.bytes;
import core.zlib;
import core.rpf9.header;
import core.carve.kind;
import core.carve.carver;
import core.carve.resource;
import core.hashing.joaat;
import core.world.map_grid;
import core.world.map_placement;
import core.world.lod_anchor;
import core.index.links_cache;
import core.world.placement_schema;
import core.world.archetype_defs;
import core.index.asset_category;
import core.index.game_index;
import core.index.cache;
import core.index.indexer;
import core.index.model_lookup;
import core.model.mesh;
import core.model.tint_palette;
import core.model.gltf_export;
import core.world.scene;
import core.world.scene_batcher;
import core.world.scene_export;
import tests.check;
import tests.fixtures;
namespace world_test;

let SYS: u64 = 0x50000000;

fn put16(b: u8[:], at: i64, v: u16) { for k in 2 { b[at + k] = ((v >> (8 * k)) & 0xff) as! u8; } }
fn put32(b: u8[:], at: i64, v: u32) { check::put32(b, at, v); }
fn put64(b: u8[:], at: i64, v: u64) { for k in 8 { b[at + k] = ((v >> (8 * k)) & 0xff) as! u8; } }
fn putf(b: u8[:], at: i64, v: f32) {
    var t: u8[>..] = [];
    binary::write_f32le(t, v);
    for c, k in t { b[at + k] = c; }
}
fn ptr(o: i64) -> u64 { SYS | o as u64 }

fn zeros(n: i64) -> u8[>..] {
    var b: u8[>..] = [];
    push_n(b, 0, n);
    return b;
}

fn near(a: f32, b: f32) -> bool { abs(a - b) < 0.001 }

fn res(sys: const u8[:]) -> carve::Res {
    return carve::Res { sys: sys, gfx: sys[0..0] };
}

fn test_grid() {
    var g = world::MapGrid<float4> { .. };
    let one = [float4 { 190.0, 50.0, 0.0, 20.0 }];
    world::build(g, one, 200.0) { it };
    check::eq(world::items_of(g, world::GridCell { 0, 0 }).len, 1, "grid block in cell 0,0");
    check::eq(world::items_of(g, world::GridCell { 1, 0 }).len, 1, "grid block in cell 1,0");
    check::eq(world::items_of(g, world::GridCell { 2, 0 }).len, 0, "grid block not in cell 2,0");

    let three = [float4 { 100.0, 100.0, 0.0, 10.0 }, float4 { 500.0, 100.0, 0.0, 10.0 },
                 float4 { 2500.0, 100.0, 0.0, 10.0 }];
    world::build(g, three, 200.0) { it };
    let cells = world::cells_within(g, float2 { 450.0, 100.0 }, 300.0);
    check::eq(cells.len, 2, "grid two cells within radius");
    if cells.len == 2 {
        check::that(cells[0] == world::GridCell { 2, 0 } && cells[1] == world::GridCell { 0, 0 }, "grid nearest first");
    }

    let none: float4[>..] = [];
    world::build(g, none, 200.0) { it };
    check::that(world::cell_of(g, float2 { -0.5, -201.0 }) == world::GridCell { -1, -2 }, "grid negative cells");
    check::that(world::grid_contains(g, world::GridCell { -1, 0 }, float3 { -10.0, 10.0, 0.0 }), "grid contains");

    let nan = [float4 { NAN, 0.0, 0.0, 10.0 }];
    world::build(g, nan, 200.0) { it };
    check::eq(world::cell_count(g), 0, "grid ignores non-finite bounds");

    // Both fills (a dense count, or sorting when one item lies far away)
    // give each cell the items covering it, in the order given.
    var many: float4[>..] = [];
    var r: i64 = 12345;
    for i in 300 {
        r = (r * 1103515245 + 12345) % 2147483648;
        many.push(float4 { r % 4000 - 2000, (r / 4000) % 4000 - 2000, 0.0, (r / 16000000) % 128 * 3 });
    }
    let far = float4 { 9.0e8, 0.0, 0.0, 1.0 };
    for sorted in [false, true] {
        var input: float4[>..] = [];
        input.append(many);
        if sorted { input.push(far); }
        world::build(g, input, 200.0) { it };
        var same = true;
        var total = 0;
        for cx: i64 in -12..12 {
            for cy: i64 in -12..12 {
                let cell = world::GridCell { cx as i32, cy as i32 };
                var expect: float4[>..] = [];
                for b in many {
                    let lo = world::cell_of(g, float2 { b.x - b.w, b.y - b.w });
                    let hi = world::cell_of(g, float2 { b.x + b.w, b.y + b.w });
                    if cx >= lo.x && cx <= hi.x && cy >= lo.y && cy <= hi.y { expect.push(b); }
                }
                let got = world::items_of(g, cell);
                total += got.len;
                same = same && got.len == expect.len;
                if same { for b, k in expect { same = same && got[k] == b; } }
            }
        }
        check::that(same && total > 300, if sorted { "grid sorted fill: each cell's covering items in order" } else { "grid dense fill: each cell's covering items in order" });
    }
}

fn interior() -> u8[>..] {
    var sys = zeros(0x1000);
    let table = 0x100;
    let entities = 0x200;
    let rooms = 0x400;
    put64(sys, 0x38, ptr(table));
    put16(sys, 0x4c, 2);
    put32(sys, table, world::ENTITIES_FIELD);
    put32(sys, table + 4, 2 * 0x90);
    put64(sys, table + 8, ptr(entities));
    put32(sys, table + 16, world::ROOMS_FIELD);
    put32(sys, table + 20, 2 * 0x70);
    put64(sys, table + 24, ptr(rooms));
    for i in 2 {
        let b = entities + i * 0x90;
        putf(sys, b + 0x1c, 1.0);
        putf(sys, b + 0x38, 2.047 + i);
        putf(sys, b + 0x3c, 9.581);
        putf(sys, b + 0x40, 6.176);
        put32(sys, b + 0x44, hashing::joaat(if i == 0 { "test_place_armory" } else { "test_place_armory2" }));
        putf(sys, b + 0x54, 1.0);
        putf(sys, b + 0x58, 1.0);
        put32(sys, b + 0x5c, 0xffffffff);
    }
    put32(sys, rooms + 0x70, 0x33333333);
    return sys;
}

fn test_placement() {
    check::eq(hashing::joaat("diffuseTex"), 0xc8e8c282, "joaat diffuseTex");
    check::eq(hashing::joaat("test_place_armory"), 0xde06697f, "joaat lower");
    check::eq(hashing::joaat("TEST_PLACE_ARMORY"), 0xde06697f, "joaat upper");

    let sys = interior();
    var mp = world::MapPlacement { .. };
    check::that(world::parse_placement(res(sys), mp), "placement parses");
    check::that(world::is_interior(mp), "placement is interior");
    check::eq(mp.entities.len, 2, "placement entities");
    check::eq(mp.rooms.len, 2, "placement rooms");
    if mp.entities.len == 2 && mp.rooms.len == 2 {
        check::eq(mp.entities[0].archetype, 0xde06697f, "placement archetype");
        check::that(near(mp.entities[0].position.x, 2.047), "placement x 0");
        check::that(near(mp.entities[1].position.x, 3.047), "placement x 1");
        check::eq(mp.entities[0].rotation.w, 1.0, "placement rotation w");
        check::eq(mp.entities[0].parent, -1, "placement parent");
        check::eq(mp.rooms[1], 0x33333333, "placement room name");
    }
    check::that(world::probe_placement(res(sys)), "placement probe");

    let empty = zeros(0x200);
    var none = world::MapPlacement { .. };
    check::that(!world::parse_placement(res(empty), none), "placement rejects no entity table");
}

fn test_categorizer() {
    let cases = [
        ["van9_hi", "Vehicles"], ["coach4_mid", "Vehicles"], ["testcar1_spoiler_mu_07_mid", "Vehicles"],
        ["w_ar_sample_01", "Weapons"], ["a_m_y_tester_01", "Characters"], ["prop_sample_01", "Props"],
        ["test_ship_m_deck_int_01_detail_01a", "World"], ["test_ship_m_upper_deck_01", "AirSea"],
        ["test_int_floor_01_roof_01", "World"], ["xy_42c_plot1_building_01_roof_c", "World"],
        ["zz_07_building_01_roofhelipad", "World"], ["qa01_gas_1_test_01", "World"],
        ["test_door_double_closed", "Props"], ["testvar_am_door_test_01a", "Props"],
        ["b_test_2_slod_children_a_test_3_rooftop_access_01_lod_cln", "OtherModels"],
        ["testcar2_exhaust_rr_mu_04_hi", "Vehicles"],
    ];
    for c in cases {
        let got = str(index::model_category(c[0]));
        check::that(ends_with(got, c[1]) && got[got.len - c[1].len - 1] == '.', str("categorizer ", c[0], " -> ", c[1], ", got ", got));
    }
    check::that(index::category_of(carve::Kind.Resource, "x", "mp", index::Category.Binary, false) == index::Category.MapPlacements, "category mp tag");
    check::that(index::category_of(carve::Kind.Bin, "x", "", index::Category.Binary, false) == index::Category.Binary, "category plain binary");
    check::that(index::category_of(carve::Kind.Resource, "w_pi_x", "ft", index::Category.AirSea, true) == index::Category.AirSea, "category skeleton wins");
    check::that(index::is_model(index::Category.OtherModels) && !index::is_model(index::Category.TextureDicts), "category is_model");
    check::that(index::label(index::Category.AirSea) == "Air & Sea", "category label");

    var skel = zeros(28000);
    for c, i in "wheel_lf" { skel[100 + i] = c; }
    let v, vok = index::vehicle_from_skeleton(skel, "testcar");
    check::that(vok && v == index::Category.Vehicles, "skeleton vehicle");
    let p, pok = index::vehicle_from_skeleton(skel, "testcar_dmg");
    check::that(!pok, "skeleton part is no vehicle");
}

fn archetype_sys() -> u8[>..] {
    var sys = zeros(0x400);
    let table = 0x300;
    let records = 0x60;
    put64(sys, 0x38, ptr(table));
    put16(sys, 0x4c, 1);
    put32(sys, table, world::ARCHETYPE_FIELD);
    put32(sys, table + 4, 2 * world::ARCHETYPE_RECORD_SIZE);
    put64(sys, table + 8, ptr(records));
    putf(sys, records + 0x38, 450.0);
    putf(sys, records + 0x64, 45.27);
    put32(sys, records + 0x74, 0x11111111);
    putf(sys, records + world::ARCHETYPE_RECORD_SIZE + 0x38, 1000.0);
    put32(sys, records + world::ARCHETYPE_RECORD_SIZE + 0x74, 0x22222222);
    return sys;
}

fn test_archetypes() {
    let sys = archetype_sys();
    var defs: world::ArchetypeDef[>..] = [];
    check::that(world::parse_archetype_defs(res(sys), defs), "archetypes parse");
    check::eq(defs.len, 2, "archetypes count");
    if defs.len == 2 {
        check::that(defs[0] == world::ArchetypeDef { 0x11111111, 450.0, 45.27 }, "archetype 0");
        check::eq(defs[1].lod_distance, 1000.0, "archetype 1 lod distance");
    }
}

fn lod_block(schema: bool, tint_at: i64, level_at: i64) -> u8[>..] {
    var sys = zeros(0x2000);
    let fields = 0x100;
    let blk = 0x200;
    let parents = 0x300;
    let entities = 0x400;
    let structs = 0x700;
    let members = 0x800;
    put64(sys, 0x38, ptr(fields));
    put16(sys, 0x4c, 3);
    put32(sys, fields, world::BLOCK_FIELD);
    put32(sys, fields + 4, 0x100);
    put64(sys, fields + 8, ptr(blk));
    put32(sys, fields + 16, world::PARENT_BLOCKS_FIELD);
    put32(sys, fields + 20, 16);
    put64(sys, fields + 24, ptr(parents));
    put32(sys, fields + 32, world::ENTITIES_FIELD);
    put32(sys, fields + 36, 3 * 0x90);
    put64(sys, fields + 40, ptr(entities));

    put64(sys, blk + 0x10, 0x1122334455667788);
    put32(sys, blk + 0x18, 2);
    put64(sys, parents, 0xaaaa000000000001);
    put64(sys, parents + 8, 0xbbbb000000000002);

    let tints: u32[3] = [0, 3, 7];
    let levels: u8[3] = [0, 1, 5];
    let links: u32[3] = [0xffff0004, 0x00020006, 0xffffffff];
    for i in 3 {
        let b = entities + i * 0x90;
        putf(sys, b + 0x1c, 1.0);
        putf(sys, b + 0x54, 1.0);
        putf(sys, b + 0x58, 1.0);
        put32(sys, b + 0x5c, links[i]);
        put32(sys, b + tint_at, tints[i]);
        sys[b + level_at] = levels[i];
    }

    if schema {
        put64(sys, 0x28, ptr(structs));
        put16(sys, 0x48, 1);
        put32(sys, structs, world::ENTITIES_FIELD);
        put64(sys, structs + 0x10, ptr(members));
        put32(sys, structs + 0x18, 0x90);
        put16(sys, structs + 0x1e, 2);
        put32(sys, members, world::TINT_MEMBER);
        put32(sys, members + 4, tint_at as u32);
        put32(sys, members + 8, 0x15);
        put32(sys, members + 16, world::LOD_LEVEL_MEMBER);
        put32(sys, members + 20, level_at as u32);
        put32(sys, members + 24, 0x60);
    }
    return sys;
}

fn entity(x: f32, y: f32, level: world::LodLevel, parent: i32 = -1) -> world::MapEntity {
    world::MapEntity { archetype: 1, position: float3 { x, y, 0.0 }, rotation: float4 { 0.0, 0.0, 0.0, 1.0 },
                       scale_xy: 1.0, scale_z: 1.0, parent: parent, lod_distance: 100.0, flags: 0, guid: 0,
                       level: level }
}

fn test_tint_and_lod() {
    let with_schema = lod_block(true, 0x74, 0x80);
    var mp = world::MapPlacement { .. };
    check::that(world::parse_placement(res(with_schema), mp), "schema block parses");
    if mp.entities.len == 3 {
        check::that(mp.entities[0].tint == 0 && mp.entities[1].tint == 3 && mp.entities[2].tint == 7, "schema tints");
        check::that(mp.entities[0].level == world::LodLevel.Hd && mp.entities[1].level == world::LodLevel.Lod
                    && mp.entities[2].level == world::LodLevel.OrphanHd, "schema lod levels");
    } else {
        check::that(false, "schema block has three entities");
    }
    var members: world::SchemaMember[>..] = [];
    let st, found = world::schema_struct(res(with_schema), world::ENTITIES_FIELD, members);
    check::that(found, "schema struct found");
    check::eq(st.size, 0x90, "schema struct size");
    let off, has_off = world::offset_of(st, members, world::TINT_MEMBER);
    check::that(has_off && off == 0x74, "schema tint offset");

    let plain = lod_block(false, world::DEFAULT_TINT_OFFSET, world::DEFAULT_LOD_LEVEL_OFFSET);
    var mp2 = world::MapPlacement { .. };
    check::that(world::parse_placement(res(plain), mp2), "default block parses");
    if mp2.entities.len == 3 {
        check::that(mp2.entities[0].tint == 0 && mp2.entities[1].tint == 3 && mp2.entities[2].tint == 7, "default tints");
        check::that(mp2.entities[1].level == world::LodLevel.Lod, "default lod level");
        check::that(world::is_lod(mp2.entities[1]) && !world::is_lod(mp2.entities[2]), "is_lod");
        check::eq(world::lod_parent_index(mp2.entities[0]), 4, "lod parent link");
        check::eq(world::lod_parent_index(mp2.entities[1]), -1, "no lod parent with high half");
        check::eq(world::lod_parent_index(mp2.entities[2]), -1, "no lod parent for all ones");
    }
    check::eq(mp2.name, 0x1122334455667788, "block name");
    check::that(mp2.parent_blocks.len == 2 && mp2.parent_blocks[0] == 0xaaaa000000000001
                && mp2.parent_blocks[1] == 0xbbbb000000000002, "parent blocks");

    let child = entity(100.0, 100.0, world::LodLevel.Hd, 0xffff0001 as! i32);
    let hd = [entity(0.0, 0.0, world::LodLevel.Hd), entity(100.0, 100.0, world::LodLevel.Hd)];
    let far = [entity(0.0, 0.0, world::LodLevel.Lod), entity(900.0, 900.0, world::LodLevel.Lod)];
    let close = [entity(0.0, 0.0, world::LodLevel.Lod), entity(101.0, 100.0, world::LodLevel.Lod)];
    let missing: world::MapEntity[>..] = [];
    let four: const world::MapEntity[:][4] = [hd, missing, close, far];
    let b1, e1, ok1 = world::resolve_lod_parent(child, four);
    check::that(ok1 && b1 == 2 && e1 == 1, "lod parent nearest among blocks");
    let two: const world::MapEntity[:][2] = [hd, far];
    let b2, e2, ok2 = world::resolve_lod_parent(child, two);
    check::that(ok2 && b2 == 1 && e2 == 1, "lod parent far block");
    let only_hd: const world::MapEntity[:][1] = [hd];
    let b3, e3, ok3 = world::resolve_lod_parent(child, only_hd);
    check::that(!ok3, "no lod parent among hd entities");
    var linked = child;
    linked.parent = 0x00030001;
    let only_close: const world::MapEntity[:][1] = [close];
    let b4, e4, ok4 = world::resolve_lod_parent(linked, only_close);
    check::that(!ok4, "no lod parent without the high half");
}

// .NET BinaryWriter.Write(string): 7-bit-encoded byte count, then the bytes.
fn put_string(out: u8[>..]&, s: const u8[:]) {
    var n = s.len;
    while n >= 0x80 { out.push(((n & 0x7f) | 0x80) as! u8); n >>= 7; }
    out.push(n as! u8);
    out.append(s);
}

let CS_ARCHIVE = "update/x64/dlcpacks/patch/dlc.rpf";
let CS_LENGTH: i64 = 0x1000000;
let CS_STAMP: i64 = 638700000000000000;

// A cache file as the C# build writes it, laid out field by field.
fn csharp_cache(long_name: const u8[:]) -> u8[>..] {
    var f: u8[>..] = [];
    f.append("RFIX");
    binary::write_i32le(f, 9);
    put_string(f, CS_ARCHIVE);
    binary::write_i64le(f, CS_LENGTH);
    binary::write_i64le(f, CS_STAMP);
    binary::write_i32le(f, 2);

    binary::write_u64le(f, 0x12340);
    binary::write_u64le(f, 0x10000);
    binary::write_u8(f, 0);              // ResourceKind.Resource
    put_string(f, "2b");
    put_string(f, long_name);
    put_string(f, "dr");
    binary::write_u8(f, 8);              // AssetCategory.OtherModels
    for k in 4 { binary::write_f32le(f, k + 1); }
    binary::write_i32le(f, 1);
    binary::write_u64le(f, 0x12340);
    binary::write_u64le(f, 0x800);
    binary::write_u64le(f, 0x10000);
    binary::write_i32le(f, 2);
    binary::write_u32le(f, 0xdeadbeef);
    binary::write_i32le(f, 0x700);
    binary::write_u32le(f, 1);
    binary::write_i32le(f, -1);
    binary::write_i32le(f, 1);
    binary::write_u32le(f, 0x11111111);
    binary::write_f32le(f, 450.0);
    binary::write_f32le(f, 45.27);

    binary::write_u64le(f, 0x50000);
    binary::write_u64le(f, 777);
    binary::write_u8(f, 10);             // ResourceKind.Audio
    put_string(f, "2st");
    put_string(f, "sound_50000_2st");
    put_string(f, "");
    binary::write_u8(f, 10);             // AssetCategory.Audio
    for k in 4 { binary::write_f32le(f, 0.0); }
    for k in 3 { binary::write_i32le(f, 0); }
    return f;
}

fn tmp_root() -> u8[>..] { check::tmp("crabforge_world_test") }

// `name` (with '/' separators) inside the test's scratch folder.
fn scratch(name: const u8[:]) -> u8[>..] {
    var p = tmp_root();
    p.push('/');
    p.append(name);
    return p;
}

fn path_in(dir: const u8[:], name: const u8[:]) -> u8[>..] { str(dir, "/", name) }

fn test_cache() {
    var long_name: u8[>..] = [];
    long_name.append("v_");
    for k in 198 { long_name.push('z'); }
    let file = csharp_cache(long_name);
    check::eq(file[4 + 4 + 1 + CS_ARCHIVE.len + 8 + 8 + 4 + 8 + 8 + 1 + 3], 0xc8, "csharp fixture has a two-byte length");

    let cs_path = scratch("csharp.rfx");
    assert(write_file(cs_path, file));
    var ix = index::Index { .. };
    check::that(index::load_cache(ix, cs_path, CS_LENGTH, CS_STAMP), "csharp cache loads");
    check::eq(ix.entries.len, 2, "csharp cache entries");
    if ix.entries.len == 2 {
        let a = ix.entries[0];
        let b = ix.entries[1];
        check::that(index::archive_path(ix, a) == CS_ARCHIVE, "csharp cache archive path");
        check::that(index::name(ix, a) == long_name, "csharp cache long name");
        check::that(a.kind == carve::Kind.Resource && a.category == index::Category.OtherModels, "csharp cache kind and category");
        check::that(a.sub == "2b" && a.tag == "dr", "csharp cache sub and tag");
        check::that(a.offset == 0x12340 && a.size == 0x10000, "csharp cache offset and size");
        check::that(a.bounds == float4 { 1.0, 2.0, 3.0, 4.0 } && index::has_bounds(a), "csharp cache bounds");
        let s = index::streams_of(ix, a);
        check::that(s.len == 1 && s[0] == carve::ZStream { 0x12340, 0x800, 0x10000 }, "csharp cache streams");
        let c = index::children_of(ix, a);
        check::that(c.len == 2 && c[0] == index::Child { 0xdeadbeef, 0x700 } && c[1] == index::Child { 1, -1 }, "csharp cache children");
        let d = index::archetypes_of(ix, a);
        check::that(d.len == 1 && d[0] == world::ArchetypeDef { 0x11111111, 450.0, 45.27 }, "csharp cache archetypes");
        check::that(str(index::display(ix, a)) == str(long_name, ".#dr"), "display with tag");
        check::that(index::name(ix, b) == "sound_50000_2st" && b.tag.len == 0 && index::is_raw(b), "csharp cache raw entry");
        check::that(str(index::display(ix, b)) == "sound_50000_2st", "display without tag");
        check::that(b.kind == carve::Kind.Audio && b.category == index::Category.Audio, "csharp cache audio");
        let ce = index::to_carved(b);
        check::that(ce.raw_size == 777 && ce.count == 0 && ce.kind == carve::Kind.Audio, "to_carved raw");
        let ca = index::to_carved(a);
        check::that(ca.raw_size == 0 && ca.first == a.first_stream && ca.count == 1 && ca.usize == 0x10000, "to_carved streams");
    }

    let back = scratch("back.rfx");
    check::that(index::save_cache(ix, 0, back), "cache saves");
    var saved: u8[>..] = [];
    check::that(read_file(back, saved), "saved cache readable");
    check::that(saved == file, "saved cache is byte-identical to the C# layout");

    let before = index::mark(ix);
    check::that(!index::load_cache(ix, cs_path, CS_LENGTH, CS_STAMP + 1), "stale stamp is no cache");
    check::that(!index::load_cache(ix, cs_path, CS_LENGTH + 1, CS_STAMP), "stale length is no cache");
    check::that(!index::load_cache(ix, scratch("missing.rfx"), CS_LENGTH, CS_STAMP), "missing file is no cache");
    var any_cut_loaded = false;
    let cut_path = scratch("cut.rfx");
    for n in file.len {
        assert(write_file(cut_path, file[..n]));
        if index::load_cache(ix, cut_path, CS_LENGTH, CS_STAMP) { any_cut_loaded = true; }
    }
    check::that(!any_cut_loaded, "every truncated cache is no cache");
    var bad = copy(file);
    bad[4] = 8;
    assert(write_file(cut_path, bad));
    check::that(!index::load_cache(ix, cut_path, CS_LENGTH, CS_STAMP), "other format version is no cache");
    var bad_kind = copy(file);
    bad_kind[4 + 4 + 1 + CS_ARCHIVE.len + 8 + 8 + 4 + 8 + 8] = 13;
    assert(write_file(cut_path, bad_kind));
    check::that(!index::load_cache(ix, cut_path, CS_LENGTH, CS_STAMP), "unknown kind is no cache");
    var long_len: u8[>..] = [];
    long_len.append(file[..8]);
    long_len.append("\xff\xff\xff\xff\x1f");
    assert(write_file(cut_path, long_len));
    check::that(!index::load_cache(ix, cut_path, CS_LENGTH, CS_STAMP), "overlong string length is no cache");
    let after = index::mark(ix);
    check::that(after == before, "failed loads leave the index unchanged");
    delete_file(cs_path);
    delete_file(back);
    delete_file(cut_path);

    var n0: u8[>..] = [];
    index::format_n0(n0, 1234567);
    n0.push(' ');
    index::format_n0(n0, 999);
    n0.push(' ');
    index::format_n0(n0, 0);
    check::that(n0 == "1,234,567 999 0", "N0 formatting");
}

fn drawable_sys() -> u8[>..] {
    var sys = zeros(0x400);
    fixtures::resource_head(sys, 0x2b);
    for c, i in "xa_tower_big_01.#dr" { sys[0x100 + i] = c; }
    return sys;
}

// Two entities of `archetype` at (10, 20, 30) and (30, 40, 30).
fn placement_sys(archetype: const u8[:]) -> u8[>..] {
    var sys = zeros(0x400);
    fixtures::resource_head(sys, 0x2b);
    let table = 0x100;
    let entities = 0x200;
    put64(sys, 0x38, ptr(table));
    put16(sys, 0x4c, 1);
    put32(sys, table, world::ENTITIES_FIELD);
    put32(sys, table + 4, 2 * 0x90);
    put64(sys, table + 8, ptr(entities));
    for i in 2 {
        let b = entities + i * 0x90;
        putf(sys, b + 0x38, 10.0 + 20 * i);
        putf(sys, b + 0x3c, 20.0 + 20 * i);
        putf(sys, b + 0x40, 30.0);
        putf(sys, b + 0x1c, 1.0);
        putf(sys, b + 0x54, 1.0);
        putf(sys, b + 0x58, 1.0);
        put32(sys, b + 0x44, hashing::joaat(archetype));
    }
    return sys;
}

let RPF_STREAMS: i64[4] = [0x400, 0x2000, 0x4000, 0x6000];

fn game_archive() -> u8[>..] {
    var file = zeros(0x8000);
    for c, i in rpf9::MAGIC { file[i] = c; }
    put32(file, 0x04, 0x1c0);
    var arch = archetype_sys();
    fixtures::resource_head(arch, 0x2b);
    let xml = "<?xml version=\"1.0\"?><CMapTypes><name>xa_tower</name></CMapTypes>";
    for k in 4 {
        let z = match k { 0 => fixtures::zstored(drawable_sys()), 1 => fixtures::zstored(placement_sys("xa_tower_big_01")), 2 => fixtures::zstored(arch), _ => fixtures::zstored(xml) };
        for c, i in z { file[RPF_STREAMS[k] + i] = c; }
    }
    return file;
}

fn count_with(lines: const u8[:], what: const u8[:]) -> i64 {
    var n = 0;
    each_split(lines, '\n') { if find(it, what) >= 0 { n++; } };
    return n;
}

fn test_index_game() {
    let game = scratch("game");
    let index_dir = scratch("index/deeper");
    assert(make_dir(game) && make_dir(path_in(game, "sub")));
    let rpf = path_in(game, "sub/a.rpf");
    assert(write_file(rpf, game_archive()));

    var ix = index::Index { .. };
    var log: u8[>..] = [];
    index::index_game(ix, game, index_dir) { msg => log.append(msg); log.push('\n'); };
    check::that(starts_with(log, "[1/1] sub/a.rpf: scanning "), str("index_game first message, log:\n", log));
    check::that(count_with(log, "Indexed 4 entries in 1 archives.") == 1, str("index_game summary, log:\n", log));
    check::that(file_exists(path_in(index_dir, "sub_a.rpf.rfx")), "index_game wrote the cache");
    check::eq(ix.archives.len, 1, "index_game one archive");
    check::eq(ix.entries.len, 4, "index_game entries");
    if ix.entries.len == 4 {
        let dr = ix.entries[0];
        check::that(index::name(ix, dr) == "xa_tower_big_01" && dr.tag == "dr", "drawable named by itself");
        check::that(dr.kind == carve::Kind.Resource && dr.sub == "2b" && dr.category == index::Category.OtherModels, "drawable kind and category");
        check::eq(dr.offset, 0x400, "drawable offset");
        check::eq(dr.size, 0x400, "drawable size");
        check::that(index::archive_path(ix, dr) == "sub/a.rpf", "archive path");
        check::eq(index::streams_of(ix, dr).len, 1, "drawable streams");

        let mp = ix.entries[1];
        check::that(index::name(ix, mp) == "xa_tower_big_2000" && mp.tag == "mp", str("placement named after its models: ", index::name(ix, mp)));
        check::that(mp.category == index::Category.MapPlacements, "placement category");
        check::that(near(mp.bounds.x, 20.0) && near(mp.bounds.y, 30.0) && near(mp.bounds.z, 30.0) && near(mp.bounds.w, 14.142136), "placement bounds");

        let at = ix.entries[2];
        check::that(index::name(ix, at) == "archetypes_4000" && at.tag == "at" && at.category == index::Category.Resources, "archetype defs named");
        let defs = index::archetypes_of(ix, at);
        check::that(defs.len == 2 && defs[0].name == 0x11111111, "archetype defs kept");

        let xml = ix.entries[3];
        check::that(index::name(ix, xml) == "xml_6000" && xml.tag.len == 0 && xml.kind == carve::Kind.Xml, "synthetic name");
        check::that(xml.category == index::Category.Configs, "xml category");
        var data: u8[>..] = [];
        check::that(carve::read_all(rpf, index::to_carved(xml), ix.streams, data) && starts_with(data, "<?xml"), "entry reads back");
    }

    var first: index::Entry[>..] = [];
    for e in ix.entries { first.push(e); }
    log.clear();
    index::index_game(ix, game, index_dir) { msg => log.append(msg); log.push('\n'); };
    check::that(log == "Indexed 4 entries in 1 archives.\n", str("second index_game hits the cache, log:\n", log));
    check::that(ix.entries.len == 4 && ix.entries == first, "cached entries equal the indexed ones");
    if ix.entries.len == 4 { check::that(index::name(ix, ix.entries[1]) == "xa_tower_big_2000", "cached placement name"); }

    var cached = index::Index { .. };
    index::load_cached(cached, game, index_dir);
    check::that(cached.entries == first, "load_cached gives the same entries");

    assert(write_file(path_in(index_dir, "sub_a.rpf.rfx"), "RFIX garbage"));
    log.clear();
    index::index_game(ix, game, index_dir) { msg => log.append(msg); log.push('\n'); };
    check::that(count_with(log, "scanning") > 0 && ix.entries.len == 4, "corrupt cache is re-indexed");
    log.clear();
    index::index_game(ix, game, index_dir) { msg => log.append(msg); log.push('\n'); };
    check::that(count_with(log, "scanning") == 0, "rewritten cache hits again");

    assert(append_file(rpf, "0123456789abcdef"));
    log.clear();
    index::index_game(ix, game, index_dir) { msg => log.append(msg); log.push('\n'); };
    check::that(count_with(log, "scanning") > 0 && ix.entries.len == 4, "changed archive is re-indexed");

    index::load_cached(cached, scratch("no_game"), index_dir);
    check::eq(cached.entries.len, 0, "load_cached without a game is empty");

    var dir: u8[>..] = [];
    index::default_index_dir(dir);
    check::that(ends_with(dir, "Forge/index") || ends_with(dir, "Forge\\index"), str("default index dir: ", dir));
}


fn add_quad(set: model::MeshSet&, size: f32, group: i64 = 0) -> i64 {
    let first = set.positions.len;
    for p in [float3 { 0.0, 0.0, 0.0 }, float3 { size, 0.0, 0.0 }, float3 { size, size, 0.0 }, float3 { 0.0, size, 0.0 }] {
        set.positions.push(p);
        set.normals.push(float3_0);
    }
    let first_index = set.indices.len;
    let quad: u32[6] = [0, 1, 2, 0, 2, 3];
    set.indices.append(quad);
    set.meshes.push(model::Mesh { group: group, first_vertex: first, vertex_count: 4, first_index: first_index, index_count: 6, .. });
    return set.meshes.len - 1;
}

fn add_model(sc: world::Scene&, first_mesh: i64, count: i64, center: float3, radius: f32, tint_rows: i64 = 0) {
    sc.models.push(world::SceneModel { archetype: 1, name_at: 0, name_len: 0, first_mesh: first_mesh, mesh_count: count,
                                       center: center, radius: radius, tint_rows: tint_rows });
}

fn add_instance(sc: world::Scene&, model: i64, at: float3, tint: i64 = 0) {
    sc.instances.push(world::SceneInstance { model: model, entity: sc.instances.len, transform: world::translation(at), tint: tint });
}

// 256 + 2 texels: four rows of 64, red = row * 60, green = index.
fn add_palette(set: model::MeshSet&) -> i64 {
    var p = model::tint_palette_of_width(258);
    p.first = set.palette_rgba.len;
    for i in 258 {
        set.palette_rgba.push(if i < 256 { (i / 64 * 60) as u8 } else { 0 });
        set.palette_rgba.push(if i < 256 { (i % 64) as u8 } else { 0 });
        set.palette_rgba.push(0);
        set.palette_rgba.push(0);
    }
    set.palettes.push(p);
    return set.palettes.len - 1;
}

// Every vertex of the mesh gets palette index 5 (the blue channel).
fn tint_mesh(set: model::MeshSet&, mesh: i64, palette: i64) {
    let m .= set.meshes[mesh];
    m.tint = palette;
    m.color_first = set.colors.len;
    let rgba: u8[4] = [0, 0, 5, 255];
    for i in m.vertex_count { set.colors.append(rgba); }
}

fn vertex_word(sc: world::Scene&, b: world::SceneBatch, vertex: i64, k: i64) -> u32 {
    world::batch_vertices(sc, b)[vertex * world::STRIDE + k]
}

fn test_scene_batcher() {
    check::that(!world::is_instanced(1, 1000000) && !world::is_instanced(50, 200), "few cheap copies are baked");
    check::that(world::is_instanced(2, 60000) && world::is_instanced(10, 10000), "costly copies are instanced");

    var set = model::MeshSet { .. };
    var sc = world::Scene { .. };
    let q = add_quad(set, 10.0);
    add_quad(set, 10.0);
    add_model(sc, q, 2, float3 { 5.0, 5.0, 0.0 }, 8.0);
    add_instance(sc, 0, float3_0);
    add_instance(sc, 0, float3 { 20.0, 0.0, 0.0 });
    world::scene_batches(sc, set);
    check::eq(sc.batches.len, 1, "one cell and material bake into one batch");
    if sc.batches.len == 1 {
        let b = sc.batches[0];
        check::eq(world::batch_vertices(sc, b).len, 16 * world::STRIDE, "baked vertex floats");
        check::eq(b.triangles, 8, "baked triangles");
        check::eq(binary::f32_of_bits(vertex_word(sc, b, 8, 0)), 20.0, "second instance is moved");
        check::eq(vertex_word(sc, b, 0, 8), world::WHITE, "untinted vertices are white");
    }

    var set2 = model::MeshSet { .. };
    var sc2 = world::Scene { .. };
    let q1 = add_quad(set2, 1.0);
    add_quad(set2, 2.0);
    add_quad(set2, 3.0);
    add_model(sc2, q1, 3, float3_0, 2.0);
    add_instance(sc2, 0, float3_0);
    let one: world::ModelTint[1] = [world::ModelTint { 0, 0 }];
    world::merge_models(sc2, set2, one);
    let merged = world::merged_batches(sc2, 0, 0);
    check::that(merged.len == 1 && merged[0].triangles == 6, "an instanced model's parts merge by material");

    var set3 = model::MeshSet { .. };
    var sc3 = world::Scene { .. };
    let tq = add_quad(set3, 1.0);
    tint_mesh(set3, tq, add_palette(set3));
    add_model(sc3, tq, 1, float3 { 0.5, 0.5, 0.0 }, 1.0, 4);
    add_instance(sc3, 0, float3_0, 0);
    add_instance(sc3, 0, float3 { 5.0, 0.0, 0.0 }, 3);
    world::scene_batches(sc3, set3);
    check::eq(sc3.batches.len, 1, "tinted instances share a batch");
    if sc3.batches.len == 1 {
        let first = vertex_word(sc3, sc3.batches[0], 0, 8);
        let last = vertex_word(sc3, sc3.batches[0], 7, 8);
        check::eq(first & 0xff, 0, "row 0 tint");
        check::eq(last & 0xff, 180, "row 3 tint");
        check::eq((last >> 8) & 0xff, 5, "tint palette index");
    }

    var set4 = model::MeshSet { .. };
    var sc4 = world::Scene { .. };
    let big = set4.positions.len;
    for i in 20000 {
        set4.positions.push(float3 { i % 3, i / 3 % 2, 0.0 });
        set4.normals.push(float3_0);
    }
    let tri: u32[3] = [0, 1, 2];
    set4.indices.append(tri);
    set4.meshes.push(model::Mesh { first_vertex: big, vertex_count: 20000, first_index: 0, index_count: 3, .. });
    tint_mesh(set4, 0, add_palette(set4));
    add_model(sc4, 0, 1, float3_0, 1.0, 4);
    check::eq(world::row_of(sc4.models[0], 9), 3, "tint row is clamped");
    for i in 4 { add_instance(sc4, 0, float3 { i, 0.0, 0.0 }, i % 2); }
    world::scene_groups(sc4, set4);
    check::eq(sc4.groups.len, 2, "instanced groups split by tint row");
    check::that(sc4.groups.len == 2 && sc4.groups[0].tint + sc4.groups[1].tint == 1, "group tints 0 and 1");
    let two: world::ModelTint[2] = [world::ModelTint { 0, 0 }, world::ModelTint { 0, 1 }];
    world::merge_models(sc4, set4, two);
    let row0 = world::merged_batches(sc4, 0, 0);
    let row1 = world::merged_batches(sc4, 0, 1);
    check::that(row0.len == 1 && (vertex_word(sc4, row0[0], 0, 8) & 0xff) == 0, "merged row 0");
    check::that(row1.len == 1 && (vertex_word(sc4, row1[0], 0, 8) & 0xff) == 60, "merged row 1");

    var set5 = model::MeshSet { .. };
    var sc5 = world::Scene { .. };
    let tm = add_quad(set5, 1.0);
    let uv_first = set5.uvs.len;
    for k in 4 { set5.uvs.push(float2 { k, 0.0 }); }
    let skip_rgba: u8[4] = [9, 9, 9, 9];
    set5.pixels.append(skip_rgba);
    set5.textures.push(model::Texture { width: 1, height: 1, mip: 0, key: 0, first: 0, bytes: 4 });
    let rgba: u8[4] = [1, 2, 3, 4];
    set5.textures.push(model::Texture { width: 1, height: 1, mip: 0, key: 77, first: set5.pixels.len, bytes: 4 });
    set5.pixels.append(rgba);
    let tmesh .= set5.meshes[tm];
    tmesh.uv_first.push(uv_first);
    tmesh.uv_slots.push(3);
    tmesh.texture = 1;
    add_model(sc5, tm, 1, float3_0, 1.0);
    add_instance(sc5, 0, float3_0);
    world::scene_batches(sc5, set5);
    check::that(sc5.batches.len == 1 && sc5.batches[0].texture == 0 && sc5.textures.len == 1, "a batch's texture is copied into the scene");
    if sc5.textures.len == 1 {
        check::that(world::texture_rgba(sc5, sc5.textures[0]) == rgba && sc5.textures[0].key == 77, "scene texture pixels");
    }
    check::eq(binary::f32_of_bits(vertex_word(sc5, sc5.batches[0], 2, 4)), 2.0, "baked uv");

    let mark = world::set_mark(set5);
    set5.streamed.insert(5, 1);
    set5.textures.push(model::Texture { width: 1, height: 1, mip: 0, key: 6, first: set5.pixels.len, bytes: 4 });
    set5.pixels.append(rgba);
    set5.streamed.insert(6, 2);
    set5.streamed.insert(7, -1);
    world::set_rollback(set5, mark);
    check::that(set5.textures.len == 2 && set5.streamed.contains(5) && !set5.streamed.contains(6) && set5.streamed.contains(7),
                "rollback forgets the streamed textures it drops");

    check::eq(world::pack_normal(float3 { 0.0, 0.0, 1.0 }, 255), 0x7f7f0000, "packed normal");
    check::eq(world::pack_normal(float3 { -1.0, 0.5, 0.0 }, 0), 0x00004081, "packed negative normal, even rounding");
}

fn test_scene() {
    var e = entity(1.0, 2.0, world::LodLevel.Hd);
    e.position.z = 3.0;
    e.scale_xy = 2.0;
    let t = world::entity_transform(e);
    check::that(t[0] == float4 { 2.0, 0.0, 0.0, 0.0 } && t[2] == float4 { 0.0, 0.0, 1.0, 0.0 }
                && t[3] == float4 { 1.0, 2.0, 3.0, 1.0 }, "entity transform scales then moves");
    var turned = entity(0.0, 0.0, world::LodLevel.Hd);
    turned.rotation = float4 { 0.0, 0.0, 0.70710677, 0.70710677 };
    let p = world::net_transform(float3 { 1.0, 0.0, 0.0 }, world::entity_transform(turned));
    check::that(near(p.x, 0.0) && near(p.y, -1.0), "stored rotation is applied inverted");
    // The C#'s bits (.NET 10 on x64 with FMA), down to the last one.
    var exact = entity(100.25, -20.5, world::LodLevel.Hd);
    exact.position.z = 3.75;
    exact.rotation = float4 { 0.1, 0.2, 0.3, 0.9 };
    exact.scale_xy = 1.5;
    exact.scale_z = 2.0;
    let m = world::entity_transform(exact);
    let want_m: u32[16] = [0x3f8b73df, 0xbf4a1af3, 0x3f29c4b8, 0x00000000, 0x3f6a712e, 0x3f979436, 0xbdc20562, 0x00000000,
                           0xbf21af28, 0x3f21af29, 0x3fe50d79, 0x00000000, 0x42c88000, 0xc1a40000, 0x40700000, 0x3f800000];
    var bits_ok = true;
    for i in 4 {
        let row: f32[4] = [m[i].x, m[i].y, m[i].z, m[i].w];
        for j in 4 { if binary::bits_of_f32(row[j]) != want_m[4 * i + j] { bits_ok = false; } }
    }
    check::that(bits_ok, "entity transform matches the C# bit for bit");
    let tp = world::net_transform(float3 { 0.3, -0.7, 1.1 }, m);
    let tn = world::net_transform_normal(float3 { 0.3, -0.7, 1.1 }, m);
    check::that(binary::bits_of_f32(tp.x) == 0x42c67b6b && binary::bits_of_f32(tp.y) == 0xc1a6f7ea && binary::bits_of_f32(tp.z) == 0x40bf7a58,
                "Vector3.Transform bit for bit");
    check::that(binary::bits_of_f32(tn.x) == 0xbf812530 && binary::bits_of_f32(tn.y) == 0xbebdfa9a && binary::bits_of_f32(tn.z) == 0x400ef4af,
                "Vector3.TransformNormal bit for bit");
    var far_away = entity(200000.0, 0.0, world::LodLevel.Hd);
    check::that(!world::is_finite_entity(far_away) && world::is_finite_entity(turned), "entities off the map are dropped");

    var ix = index::Index { .. };
    ix.archives.push(index::Archive { path_at: 0, path_len: 0, length: 0, stamp: 0, first_entry: 0, entry_count: 0 });
    fn add(name: const u8[:], tag: const u8[:]) -> i64 {
        var x = index::Entry { archive: 0, .. };
        x.name_at, x.name_len = index::add_text(ix, name);
        x.tag.append(tag);
        x.first_child = ix.children.len;
        x.first_arch = ix.archetypes.len;
        ix.entries.push(x);
        return ix.entries.len - 1;
    }
    let dd = add("drawables_400", "dd");
    ix.children.push(index::Child { hashing::joaat("xa_tower_lod"), 0x700 });
    ix.entries[dd].child_count = 1;
    let at = add("archetypes_800", "at");
    ix.archetypes.push(world::ArchetypeDef { 0x42, 450.0, 12.5 });
    ix.entries[at].arch_count = 1;
    let dr = add("xa_tower_lod", "dr");
    let ft = add("w_pi_sample", "ft");
    var ml = index::ModelLookup { .. };
    index::build_model_lookup(ml, ix);
    let tower = ml.models.get(hashing::joaat("xa_tower_lod"));
    check::that(tower && tower.entry == dd && tower.has_drawable && tower.drawable == 0x700, "dictionary child claims the hash first");
    let gun = ml.models.get(hashing::joaat("w_pi_sample"));
    check::that(gun && gun.entry == ft && !gun.has_drawable, "fragments are models");
    check::that(dr == 2, "drawable row");
    var label: u8[>..] = [];
    if tower { index::model_ref_name(label, ix, tower); }
    check::that(label == "drawables_400:700", str("model ref name: ", label));
    var lodded = entity(0.0, 0.0, world::LodLevel.Unknown);
    lodded.archetype = 0x42;
    lodded.lod_distance = 0.0;
    check::eq(index::lod_distance(ml, lodded), 450.0, "lod distance from the archetype");
    let r, has_r = index::model_radius(ml, 0x42);
    check::that(has_r && r == 12.5, "archetype radius");
    check::that(index::is_lod_name("XA_Tower_LOD") && index::is_lod_name("lod_x") && !index::is_lod_name("lodge"), "lod names");
    lodded.archetype = hashing::joaat("xa_tower_lod");
    check::that(!index::is_lod_parent(ml, ix, lodded), "a child's dictionary name is not a lod name");
    lodded.archetype = hashing::joaat("w_pi_sample");
    lodded.child_lod_distance = 10.0;
    check::that(index::is_lod_parent(ml, ix, lodded), "child lod distance marks a lod parent");

    // A block placing a building, its LOD and an SLOD shows only the building;
    // a LOD-only block shows its finest LODs.
    var hd = entity(1.0, 0.0, world::LodLevel.Hd);
    var lod = entity(2.0, 0.0, world::LodLevel.Lod);
    var slod = entity(3.0, 0.0, world::LodLevel.Slod1);
    var named_lod = entity(4.0, 0.0, world::LodLevel.Unknown);
    named_lod.archetype = hashing::joaat("w_pi_sample");
    named_lod.child_lod_distance = 10.0;
    var shown: world::MapEntity[>..] = [];
    index::finest_entities(ml, ix, [lod, hd, slod, named_lod], shown);
    check::that(shown.len == 1 && shown[0].position.x == 1.0, "a block shows its HD entities only");
    shown.clear();
    index::finest_entities(ml, ix, [slod, lod, named_lod], shown);
    check::that(shown.len == 2 && shown[0].position.x == 2.0 && shown[1].position.x == 4.0, "a LOD-only block shows its finest LODs");

    // The models cannot be loaded (the archives do not exist): every one is missing.
    var set = model::MeshSet { .. };
    var sc = world::Scene { .. };
    var ents: world::MapEntity[>..] = [];
    for h in [hashing::joaat("xa_tower_lod"), hashing::joaat("w_pi_sample"), 0x1234, hashing::joaat("xa_tower_lod")] {
        var x = entity(0.0, 0.0, world::LodLevel.Hd);
        x.archetype = h;
        ents.push(x);
    }
    var reports = 0;
    world::build_scene(sc, set, ents, ml, ix, scratch("no_game"), null) { done, total => reports++; };
    check::that(sc.missing_models == 3 && sc.models.len == 0 && sc.instances.len == 0, "unloadable models are missing");
    var instances: model::Instance[>..] = [];
    let missing = world::collect_scene(set, instances, ents, ml, ix, scratch("no_game"), null);
    check::that(missing == 3 && instances.len == 0, "export collects no missing models");
}


// A game folder with one archive: the synthetic drawable and a placement
// of two of it. Fills the index, model lookup and placement from it.
fn scene_game(game: const u8[:], index_dir: const u8[:], ix: index::Index&, ml: index::ModelLookup&, mp: world::MapPlacement&) {
    assert(make_dir(game));
    var file: u8[>..] = [];
    fixtures::rpf_begin(file);
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    fixtures::named_drawable(sys, gfx, "xa_box_01");
    fixtures::rpf_add(file, sys, gfx);
    fixtures::rpf_add(file, placement_sys("xa_box_01"), "");
    assert(write_file(path_in(game, "a.rpf"), file));
    index::index_game(ix, game, index_dir) { msg => };
    index::build_model_lookup(ml, ix);
    for e in ix.entries {
        if e.tag != "mp" { continue; }
        var page: u8[>..] = [];
        var none: u8[>..] = [];
        if carve::load(path_in(game, index::archive_path(ix, e)), index::streams_of(ix, e), page, none, false) {
            world::parse_placement(res(page), mp);
        }
    }
}

fn test_scene_end_to_end() {
    let game = scratch("scene_game");
    var ix = index::Index { .. };
    var ml = index::ModelLookup { .. };
    var mp = world::MapPlacement { .. };
    scene_game(game, scratch("scene_index"), ix, ml, mp);
    check::eq(ix.entries.len, 2, "scene game: drawable and placement indexed");
    var drawable = -1;
    for e, i in ix.entries { if e.tag == "dr" { drawable = i; } }
    check::that(drawable >= 0 && index::name(ix, ix.entries[drawable]) == "xa_box_01", "the synthetic drawable is named by itself");
    check::that(drawable >= 0 && index::streams_of(ix, ix.entries[drawable]).len == 2, "the drawable has a system and a graphics stream");
    check::eq(mp.entities.len, 2, "scene game placement entities");

    var set = model::MeshSet { .. };
    var sc = world::Scene { .. };
    var reports = 0;
    world::build_scene(sc, set, mp.entities, ml, ix, game, null) { done, total => reports++; };
    check::eq(sc.missing_models, 0, "scene loads every model");
    check::eq(sc.models.len, 1, "scene models");
    check::eq(sc.instances.len, 2, "scene instances");
    check::eq(set.meshes.len, 1, "scene meshes");
    check::eq(reports, 1, "scene progress reported at the last model");
    if sc.models.len == 1 {
        let m = sc.models[0];
        check::that(world::model_name(sc, m) == "xa_box_01", "scene model name");
        check::that(near(m.center.x, 0.5) && near(m.center.y, 0.5) && near(m.radius, 0.70710677), "scene model bounds");
        check::that(set.meshes.len == 1 && set.meshes[0].group == 0, "scene mesh group is its model");
    }
    check::eq(sc.batches.len, 1, "both instances bake into one batch");
    check::that(sc.groups.len == 0 && sc.merged.len == 0, "a cheap model is not instanced");
    if sc.batches.len == 1 {
        let b = sc.batches[0];
        check::eq(b.vertex_count, 8, "scene batch vertices");
        check::eq(b.index_count, 12, "scene batch indices");
        check::eq(b.triangles, 4, "scene batch triangles");
        check::eq(world::batch_indices(sc, b)[6], 4, "second instance's indices follow its vertices");
        check::that(b.texture == 0 && sc.textures.len == 1, "scene batch texture is the scene's copy");
        let p0 = float3 { binary::f32_of_bits(vertex_word(sc, b, 0, 0)), binary::f32_of_bits(vertex_word(sc, b, 0, 1)),
                          binary::f32_of_bits(vertex_word(sc, b, 0, 2)) };
        check::that(p0 == float3 { 10.0, 20.0, 30.0 }, str("first instance placed: ", p0));
        check::eq(binary::f32_of_bits(vertex_word(sc, b, 5, 0)), 31.0, "second instance placed");
    }
    if sc.textures.len == 1 {
        let t = sc.textures[0];
        check::that(t.width == 16 && world::texture_rgba(sc, t)[0..4] == [255 as u8, 0, 0, 255], "scene texture texels");
    }

    var eset = model::MeshSet { .. };
    var insts: model::Instance[>..] = [];
    check::eq(world::collect_scene(eset, insts, mp.entities, ml, ix, game, null), 0, "export misses no model");
    check::eq(insts.len, 2, "export instances");
    check::that(eset.meshes.len == 1 && eset.meshes[0].group == 0 && insts[0].model == 0, "export model group");
    let glb = scratch("scene.glb");
    check::eq(model::write_scene(eset, insts, glb).len, 0, "scene glb written");
    var file: u8[>..] = [];
    check::that(read_file(glb, file) && bytes::u32le(file, 0) == 0x46546c67, "scene glb magic");
    let json = file[20..20 + bytes::u32le(file, 12)];
    check::that(find(json, "\"scenes\":[{\"nodes\":[0,1]}]") >= 0, "scene glb has both instances");
    check::that(find(json, "\"meshes\":[{\"primitives\":[") >= 0 && find(json, "}]},{\"primitives\"") < 0, "scene glb has one mesh");
    check::that(find(json, "\"matrix\":[1,0,0,0,0,1,0,0,0,0,1,0,10,30,-20,1]") >= 0, "scene glb places the first instance y-up");
}

// The three-lane transforms give the bits the four-lane fused form did.
fn test_transform_lanes() {
    var seed: u32 = 12345;
    fn next() -> f32 {
        seed = seed * 1664525 + 1013904223;
        return ((seed >> 8) / 16777216.0 - 0.5) * 2000.0;
    }
    var same = true;
    for round in 300 {
        var m = float4x4_identity;
        for i in 4 { m[i] = float4 { next(), next(), next(), next() } * 0.001; }
        m[3] = float4 { next(), next(), next(), 1.0 };
        let p = float3 { next(), next(), next() };
        let full = world::mad(m[2], p.z, world::mad(m[1], p.y, m[0] * p.x)) + m[3];
        let normal = world::mad(m[2], p.z, world::mad(m[1], p.y, m[0] * p.x));
        let a = world::net_transform(p, m);
        let b = world::net_transform_normal(p, m);
        fn bits(v: float3) -> u32[3] { [binary::bits_of_f32(v.x), binary::bits_of_f32(v.y), binary::bits_of_f32(v.z)] }
        same = same && bits(a) == bits(float3 { full.x, full.y, full.z }) && bits(b) == bits(float3 { normal.x, normal.y, normal.z });
    }
    check::that(same, "net_transform and net_transform_normal match the four-lane fused form bit for bit");
}

fn keep_none(hash: u32, radius: f32) -> bool { false }
fn no_progress(done: i64, total: i64) {}

// Builds with a model cache: the same scene as without one, its model
// loaded once and kept across builds, also through a build that refuses it.
fn test_model_cache() {
    let game = scratch("cache_game");
    var ix = index::Index { .. };
    var ml = index::ModelLookup { .. };
    var mp = world::MapPlacement { .. };
    scene_game(game, scratch("cache_index"), ix, ml, mp);
    var src = world::SceneSources { .. };
    world::resolve_sources(src, mp.entities, ml, ix, game);

    var plain = world::Scene { .. };
    var plain_set = model::MeshSet { .. };
    world::build_scene_from(plain, plain_set, mp.entities, src, null, 200.0, null, world::keep_every_model, no_progress);

    var cache = world::ModelCache { .. };
    var set = model::MeshSet { .. };
    var sc = world::Scene { .. };
    world::build_scene_from(sc, set, mp.entities, src, null, 200.0, cache, keep_none, no_progress);
    check::that(sc.models.len == 0 && cache.models.count == 1 && set.meshes.len == 1, "model cache: a refused model stays cached");
    for round in 2 {
        world::build_scene_from(sc, set, mp.entities, src, null, 200.0, cache, world::keep_every_model, no_progress);
        check::that(set.meshes.len == 1 && cache.models.count == 1, str("model cache: build ", round, " loads nothing again"));
        check::that(sc.vertices == plain.vertices && sc.indices == plain.indices && sc.pixels == plain.pixels
                    && sc.batches.len == plain.batches.len && sc.missing_models == plain.missing_models,
                    str("model cache: build ", round, " bakes what an uncached build does"));
    }
    check::that(world::set_bytes(set) > 0, "model cache: the set's bytes are counted");
    world::clear_model_cache(cache, set);
    check::that(cache.models.count == 0 && set.meshes.len == 0 && world::set_bytes(set) == 0, "model cache: cleared with its set");
}

// A LOD family over blocks: an SLOD1 at the origin, its LODs, their HD
// children, plus an HD with no parent and one whose link resolves 3 km
// away. Each anchors at its own place clamped into its parent's cell (a
// level-L cell is 200 << L metres): parent and children then test the same
// streaming cell, and nothing moves farther than it has to.
fn test_lod_anchors() {
    fn link(index: i32) -> i32 { (0xffff0000 | index as u32) as! i32 }
    let edge: f32 = 799.99;
    var slod = world::MapPlacement { .. };
    slod.name = 0x5;
    slod.entities.push(entity(0.0, 0.0, world::LodLevel.Slod1));
    slod.entities.push(entity(3000.0, 0.0, world::LodLevel.Lod));
    var lod = world::MapPlacement { .. };
    lod.name = 0x6;
    lod.parent_blocks.push(0x5);
    lod.entities.push(entity(150.0, 0.0, world::LodLevel.Lod, link(0)));
    lod.entities.push(entity(900.0, 0.0, world::LodLevel.Lod, link(0)));
    var hd = world::MapPlacement { .. };
    hd.name = 0x7;
    hd.parent_blocks.push(0x6);
    hd.entities.push(entity(190.0, 0.0, world::LodLevel.Hd, link(0)));
    hd.entities.push(entity(-30.0, 0.0, world::LodLevel.Hd, link(0)));
    hd.entities.push(entity(500.0, 0.0, world::LodLevel.Hd));
    hd.entities.push(entity(905.0, 0.0, world::LodLevel.Hd, link(1)));
    var far = world::MapPlacement { .. };
    far.name = 0x8;
    far.parent_blocks.push(0x5);
    far.entities.push(entity(20.0, 0.0, world::LodLevel.Hd, link(1)));

    var l = world::LodLinks { .. };
    world::add_link_block(l, hd);
    world::add_link_block(l, slod);
    world::add_link_block(l, lod);
    world::add_link_block(l, far);
    world::resolve_anchors(l, 200.0);
    let a = world::anchors_of(l, 0);
    let lods = world::anchors_of(l, 2);
    check::that(world::anchors_of(l, 1)[0].x == 0.0, "lod anchors: a root anchors at itself");
    check::that(lods[0].x == 150.0, "lod anchors: a LOD inside its parent's cell stays put");
    check::that(abs(lods[1].x - edge) < 0.001, "lod anchors: a LOD past its parent's cell moves to its edge");
    check::that(a[0].x == 190.0, "lod anchors: an HD inside its LOD's cell stays put");
    check::that(a[1].x == 0.0, "lod anchors: an HD past its LOD's cell moves into it");
    check::that(a[2].x == 500.0, "lod anchors: an HD without parent keeps its place");
    check::that(abs(a[3].x - edge) < 0.001, "lod anchors: a chain clamps level by level");
    check::that(world::anchors_of(l, 3)[0].x == 20.0, "lod anchors: a link resolving too far is ignored");
    // The LOD at 900 moved to 799.99: cells 4 -> 3, 2 -> 1, 1 -> 0 at levels 0-2.
    var cells: u64[>..] = [];
    world::changed_cells(l, 2, 200.0, cells);
    check::that(cells == [world::cell_key(0, 4, 0), world::cell_key(0, 3, 0), world::cell_key(1, 2, 0), world::cell_key(1, 1, 0),
                          world::cell_key(2, 1, 0), world::cell_key(2, 0, 0)], "lod anchors: the cells a moved LOD changes");
    cells.clear();
    world::changed_cells(l, 3, 200.0, cells);
    check::that(cells.len == 0, "lod anchors: nothing moved, no cell changes");
    check::that(world::cell_key(0, -1, 0) != world::cell_key(0, 0, -1) && world::cell_key(1, 0, 0) != world::cell_key(0, 0, 0),
                "lod anchors: cell keys tell level, x and y apart");
    let b = world::anchored_bounds(l, 0, float4 { 450.0, 0.0, 0.0, 460.0 });
    check::that(b.x - b.w <= -10.0 && b.x + b.w >= 905.0, "lod anchors: block bounds cover its anchors");

    // Two blocks sharing a name: links to it are not followed.
    var twin = world::MapPlacement { .. };
    twin.name = 0x6;
    twin.entities.push(entity(150.0, 0.0, world::LodLevel.Lod));
    world::add_link_block(l, twin);
    world::resolve_anchors(l, 200.0);
    check::that(world::anchors_of(l, 0)[1].x == -30.0, "lod anchors: an ambiguous block name links nothing");
}

// The LOD links cached beside the index snapshot: read back as written,
// refused for an index of another size, a changed game or a damaged file.
fn test_links_cache() {
    let root = str(tmp_root(), "/links_game");
    let dir = str(tmp_root(), "/links_index");
    make_dir(root);
    make_dir(dir);
    var c = index::LinksColumns { .. };
    c.rows.append([3, 7]);
    c.first.append([0, 2, 3]);
    c.anchors.append([float2 { 1.0, 2.0 }, float2 { 3.0, 4.0 }, float2 { -5.0, 6.5 }]);
    c.bounds.append([float4 { 1.0, 2.0, 3.0, 4.0 }, float4 { 5.0, 6.0, 7.0, 8.0 }]);
    c.changed.append([world::cell_key(0, 1, 2), world::cell_key(3, -4, 5)]);
    check::that(index::save_links(c, 10, root, dir), "links cache written");
    var back = index::LinksColumns { .. };
    check::that(index::load_links(back, 10, root, dir) && back.rows == c.rows && back.first == c.first
                && back.anchors == c.anchors && back.bounds == c.bounds && back.changed == c.changed, "links cache read back");
    check::that(!index::load_links(back, 11, root, dir) && back.rows.len == 0, "links cache refused for another index size");
    write_file(str(root, "/new.rpf"), "9FPR");
    check::that(!index::load_links(back, 10, root, dir), "links cache refused after the game changed");
    check::that(index::save_links(c, 10, root, dir), "links cache rewritten");
    var path: u8[>..] = [];
    index::links_path(path, dir, root);
    var bytes: u8[>..] = [];
    read_file(path, bytes);
    write_file(path, bytes[..bytes.len - 3]);
    check::that(!index::load_links(back, 10, root, dir), "links cache refused when cut short");
}

fn ::test_world() {
    fixtures::remove_tree(world_test::tmp_root());
    assert(make_dir(world_test::tmp_root()));
    world_test::test_grid();
    world_test::test_placement();
    world_test::test_categorizer();
    world_test::test_archetypes();
    world_test::test_tint_and_lod();
    world_test::test_lod_anchors();
    world_test::test_links_cache();
    world_test::test_cache();
    world_test::test_index_game();
    world_test::test_scene_batcher();
    world_test::test_scene();
    world_test::test_scene_end_to_end();
    world_test::test_model_cache();
    world_test::test_transform_lanes();
    fixtures::remove_tree(world_test::tmp_root());
}
