#!/usr/bin/env bash
# End-to-end check of the CLI: builds it, makes the synthetic game folder of
# cli/fixture.py (archives carved like tests/*_test.goose build them, the
# TTPF fixture of tests/data), indexes it into a temporary XDG_DATA_HOME and
# compares what each command prints. Exits nonzero when a check fails.
#
#   cli/test_cli.sh            (from anywhere; needs goose and python3)

set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d /tmp/crabforge_cli.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

(cd "$repo" && goose build crabforge.goose -o "$tmp/crabforge") || { echo "FAIL build"; exit 1; }

python3 -I "$repo/cli/fixture.py" small "$tmp/game" "$repo/tests/data/ttpf_store.bin" || { echo "FAIL fixture"; exit 1; }

export XDG_DATA_HOME="$tmp/xdg"
unset RAGEFORGE_RAW CRABFORGE_RAW
export LC_ALL=C
cd "$tmp"
fails=0

# run <args...>: stdout in $out, stderr in $err, exit code in $rc.
run() {
    out=$(./crabforge "$@" 2>"$tmp/stderr")
    rc=$?
    err=$(cat "$tmp/stderr")
}

same() {
    if [[ "$2" == "$3" ]]; then
        echo "ok   $1"
    else
        echo "FAIL $1"
        diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/     /'
        fails=$((fails + 1))
    fi
}

# check <label> <exit code> <stdout> <stderr> <args...>
check() {
    local label=$1 want_rc=$2 want_out=$3 want_err=$4
    shift 4
    run "$@"
    same "$label: stdout" "$want_out" "$out"
    same "$label: stderr" "$want_err" "$err"
    same "$label: exit code" "$want_rc" "$rc"
}

# file_is <label> <path> <expected bytes as printf format>
file_is() {
    if [[ -f "$2" ]] && cmp -s "$2" <(printf "$3"); then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

exists() {
    if [[ -e "$2" ]]; then echo "ok   $1"; else echo "FAIL $1 ($2 missing)"; fails=$((fails + 1)); fi
}

# --- program ---------------------------------------------------------------

run
same "usage: exit code" 0 "$rc"
same "usage: first line" "CrabForge - RAGE engine archive toolkit (RPF9 / TTPF)" "$(printf '%s\n' "$out" | head -n 1)"
same "usage: categories" "Categories: Vehicles, AirSea, Weapons, Characters, Clothing, Animals, Props, World, OtherModels, TextureDicts, Audio, Video, Configs, UiText, Resources, Binary, Shaders, Interiors, MapPlacements" "$(printf '%s\n' "$out" | tail -n 1)"
run bogus
same "unknown command: exit code" 1 "$rc"
run export-area game somewhere -5 out
same "export-area bad radius: usage" "CrabForge - RAGE engine archive toolkit (RPF9 / TTPF) 1" "$(printf '%s\n' "$out" | head -n 1) $rc"
version=$(sed -n 's/^let VERSION = "\(.*\)";$/\1/p' "$repo/core/update/updater.goose")
check "version" 0 "CrabForge $version" "" version
# Offline on purpose: a dead proxy makes curl fail at once, so the check finds nothing.
export https_proxy=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9
check "update --check offline" 0 "Checking for updates...
CrabForge $version is up to date" "" update --check
unset https_proxy HTTPS_PROXY

# --- browse ----------------------------------------------------------------

check "no index yet" 1 "" "No index for 'game'. Run 'crabforge index game' first." categories game
check "index: missing folder" 1 "" "Folder not found: nowhere" index nowhere

run index game
same "index: exit code" 0 "$rc"
same "index: categories" "  Animals                      2
  Other models                 2
  Texture dicts                1
  Video                        1
  Configs (XML/PSO)            1
  UI & Text                    1
  Binary                       1
  Shaders (RDNA2)              1
  Map placements               1" "$(printf '%s\n' "$out" | head -n -1)"
[[ "$(printf '%s\n' "$out" | tail -n 1)" =~ ^11\ entries\ in\ [0-9]+\.[0-9]\ min$ ]]
same "index: summary line" 0 $?
[[ "$err" == *"Indexed 11 entries in 2 archives."* ]]
same "index: progress on stderr" 0 $?
exists "index: cache written" "$tmp/xdg/CrabForge/index/x64_data_test.rpf.rfx"

check "categories" 0 "Animals                         2   (Animals)
Binary                          1   (Binary)
Configs (XML/PSO)               1   (Configs)
Map placements                  1   (MapPlacements)
Other models                    2   (OtherModels)
Shaders (RDNA2)                 1   (Shaders)
Texture dicts                   1   (TextureDicts)
UI & Text                       1   (UiText)
Video                           1   (Video)" "" categories game

check "archives" 0 "shaders.rpf                                       1
x64/data/test.rpf                                10" "" archives game

check "list" 0 "psocache_1000                                      Shaders (RDNA2)    shaders.rpf
xml_1000                                           Configs (XML/PSO)  x64/data/test.rpf
txt_2000                                           UI & Text          x64/data/test.rpf" "" list game unknown 3

check "list category" 0 "crc_deer_m_01_head_00.#dr                          Animals            x64/data/test.rpf
crc_deer_m_01_body_00.#dr                          Animals            x64/data/test.rpf" "" list game animals

check "list numeric category" 0 "xa_tower_big_7000.#mp                              Map placements     x64/data/test.rpf" "" list game 18
check "list category past the enum" 0 "" "" list game 99

check "search" 0 "psocache_1000                                      Shaders (RDNA2)         488 B shaders.rpf
xa_tower_big_01.#dr                                Other models           4.5 KB x64/data/test.rpf
bench_textures.#td                                 Texture dicts          1.0 KB x64/data/test.rpf
8 matches (3 shown)" "" search game E 3

check "search none" 0 "0 matches" "" search game nothing

check "show xml" 0 'xml_1000    Configs (XML/PSO)    46 B    x64/data/test.rpf @ 0x1000
<?xml version="1.0"?>
<root>hello crab</root>' "" show game XML_1000

check "show text" 0 "txt_2000    UI & Text    162 B    x64/data/test.rpf @ 0x2000
This is a plain text file for the CrabForge CLI test.
This is a plain text file for the CrabForge CLI test.
This is a plain text file for the CrabForge CLI test." "" show game txt_2000

run show game bin_3000
same "show binary: hex dump" "bin_3000    Binary    516 B    x64/data/test.rpf @ 0x3000
  00000000  feedface000102030405060708090a0b  ................
  00000010  0c0d0e0f101112131415161718191a1b  ................
  00000020  1c1d1e1f202122232425262728292a2b  .... !\"#\$%&'()*+" "$(printf '%s\n' "$out" | head -n 4)"
same "show binary: 512 bytes" "33   000001f0  ecedeeeff0f1f2f3f4f5f6f7f8f9fafb  ................" \
    "$(printf '%s\n' "$out" | wc -l) $(printf '%s\n' "$out" | tail -n 1)"

check "show model" 0 "xa_tower_big_01.#dr    Other models    4.5 KB    x64/data/test.rpf @ 0x4000
Model: 1 meshes (1 textured), 4 vertices, 2 triangles
  Opaque         4 vertices   texture test_tex 16x16" "" show game xa_tower_big_01

check "show texture dictionary" 0 "bench_textures.#td    Texture dicts    1.0 KB    x64/data/test.rpf @ 0x5000
Texture dictionary: 0 textures" "" show game bench_textures.#td

check "show video" 0 "video_6000_640x360    Video    2.0 KB    x64/data/test.rpf @ 0x6000
Bink 2 video: 640 x 360, 30 frames, 29.97 fps, 1.0 s" "" show game video_6000_640x360

check "show map block" 0 "xa_tower_big_7000.#mp    Map placements    1.0 KB    x64/data/test.rpf @ 0x7000
Map block: 2 objects, 1 models (1 found), 0 rooms, 0 portals, 0 entity sets
Centre (20.0, 30.0, 30.0), radius 14 m
      2 x xa_tower_big_01" "" show game xa_tower_big_7000.#mp

check "show missing" 1 "" "'nothing' is not in the index. Try 'crabforge search'." show game nothing

check "peds" 0 "legacypedworld_ma1_01                        World ped  ma1     1 pieces   legacypedworld_ma1_01_fullbody_ws00_full
crc_deer_m_01                                Animal             2 pieces   crc_deer_m_01_body_00, crc_deer_m_01_head_00
2 characters" "" peds game

check "peds filter" 0 "crc_deer_m_01                                Animal             2 pieces   crc_deer_m_01_body_00, crc_deer_m_01_head_00
1 characters" "" peds game DEER

# --- export ----------------------------------------------------------------

check "export xml" 0 "xml_1000 -> out/xml_1000.xml" "" export game xml_1000 out
file_is "export xml: bytes" out/xml_1000.xml '<?xml version="1.0"?>\n<root>hello crab</root>\n'
check "export text" 0 "txt_2000 -> out/txt_2000.txt" "" export game txt_2000 out
check "export binary" 0 "bin_3000 -> out/bin_3000.bin" "" export game bin_3000 out
check "export model" 0 "xa_tower_big_01.#dr -> out/xa_tower_big_01.glb" "" export game xa_tower_big_01 out
same "export model: glb magic" "glTF" "$(head -c 4 out/xa_tower_big_01.glb)"
check "export resource without meshes" 0 "legacypedworld_ma1_01_fullbody_ws00_full.#dr -> out/legacypedworld_ma1_01_fullbody_ws00_full.bin" "" \
    export game legacypedworld_ma1_01_fullbody_ws00_full out
check "export video" 0 "video_6000_640x360 -> out/video_6000_640x360.bk2" "" export game video_6000_640x360 out
same "export video: size" "2048" "$(wc -c < out/video_6000_640x360.bk2)"
check "export empty texture dictionary" 1 "bench_textures.#td: nothing to export" "" export game bench_textures.#td out
check "export map block" 0 "xa_tower_big_7000.#mp -> out/xa_tower_big_7000.glb" "" export game xa_tower_big_7000 out
same "export map block: glb magic" "glTF" "$(head -c 4 out/xa_tower_big_7000.glb)"

run export-all game othermodels all
same "export-all" "$(printf '\r2/2 exported, 0 failed\n-> all/OtherModels')" "$out"
same "export-all: exit code" 0 "$rc"
exists "export-all: file" all/OtherModels/xa_tower_big_01.glb
check "export-all: unknown category" 1 "" "Unknown category 'cars'. Use one of: Vehicles, AirSea, Weapons, Characters, Clothing, Animals, Props, World, OtherModels, TextureDicts, Audio, Video, Configs, UiText, Resources, Binary, Shaders, Interiors, MapPlacements" export-all game cars all

check "export-area: not a map block" 1 "" "'xml_1000' is not an indexed map block. Try 'crabforge list game MapPlacements'." export-area game xml_1000 50 area
check "export-area" 0 "1 blocks, 2 objects within 50 m
1 models, 2 objects (0 models missing) -> area/xa_tower_big_7000_50m.glb" "" export-area game xa_tower_big_7000 50 area
same "export-area: glb magic" "glTF" "$(head -c 4 area/xa_tower_big_7000_50m.glb)"
check "export-area: nothing in reach" 1 "1 blocks, 0 objects within 2.5 m" "Nothing to export: no mesh has geometry." export-area game xa_tower_big_7000 2.5 area

# --- formats ---------------------------------------------------------------

check "info" 0 "RPF9 archive: test.rpf
  count       : 5
  shape       : hierarchical (flags byte0=0x02)
  key_id      : deadbeef
  toc_end     : 256
  toc_field_b : 64
  names_size  : 4660 (decompressed)
  tail_size   : 192
  toc_hash    : 0123456789abcdef
  layout ok   : True
  toc         : encrypted, not decrypted by CrabForge (entries are located by scanning; paths and file names from the table of contents are unavailable, displayed names come from resource data or are generated)" "" info game/x64/data/test.rpf
check "info: missing" 1 "" "File not found: nope.rpf" info nope.rpf
check "info: not an archive" 1 "" "Not an RPF9 archive: magic mismatch at offset 0." info game/textures/store.ttpf
printf 'short' > short.rpf
check "info: short file" 1 "" "File too small to contain an RPF9 header." info short.rpf

check "ttpf list" 0 "TTPF store: store.ttpf  (5 textures)
    1111222233334444     32x32    R8G8B8A8_UNORM   mips=1 tile=1 size=4096
    5555666677778888     16x16    BC1_UNORM        mips=1 tile=1 size=4096
    0123456789abcdef     16x16    R8G8B8A8_UNORM   mips=1 tile=1 size=4096
    aaaabbbbccccdddd     64x64    R8G8B8A8_UNORM   mips=2 tile=1 size=20480
    feedfacecafebeef      8x8     R8G8B8A8_UNORM   mips=1 tile=1 size=4096" "" ttpf list game/textures/store.ttpf
check "ttpf list: missing" 1 "" "File not found: nope.ttpf" ttpf list nope.ttpf

check "ttpf dump" 0 "Decoded 4 textures, 1 failed -> dump" "" ttpf dump game/textures/store.ttpf dump
same "ttpf dump: files" "1111222233334444.png 5555666677778888.png aaaabbbbccccdddd.png feedfacecafebeef.png" "$(ls dump | tr '\n' ' ' | sed 's/ $//')"
same "ttpf dump: png magic" "89504e47" "$(head -c 4 dump/1111222233334444.png | od -An -tx1 | tr -d ' \n')"
check "ttpf dump: filter reports failures" 0 "Decoded 3 textures, 1 failed -> dump_r8" \
    "0123456789abcdef R8G8B8A8_UNORM 16x16: 4096 bytes in BCPack chunks, no mip outside them (Xbox hardware codec)." \
    ttpf dump game/textures/store.ttpf dump_r8 r8g8
RAGEFORGE_RAW=1 run ttpf dump game/textures/store.ttpf dump_raw BC1
same "ttpf dump RAGEFORGE_RAW" "Decoded 1 textures, 0 failed -> dump_raw|5555666677778888.png 5555666677778888_16x16_m1_t1.raw" \
    "$out|$(ls dump_raw | tr '\n' ' ' | sed 's/ $//')"
CRABFORGE_RAW=1 run ttpf dump game/textures/store.ttpf dump_raw2 BC1
exists "ttpf dump CRABFORGE_RAW" dump_raw2/5555666677778888_16x16_m1_t1.raw

check "ttpf dump-all" 0 "textures/store.ttpf  (4 ok, 1 failed)
Done: 4 textures from 1 stores (1 failed) -> dall" "" ttpf dump-all game dall
exists "ttpf dump-all: png" dall/textures/store/aaaabbbbccccdddd.png
check "ttpf dump-all: missing folder" 1 "" "Folder not found: nowhere" ttpf dump-all nowhere dall

check "shaders" 0 "id cache-7  driver AMD 23.1  graphics PSOs 1  compute PSOs 1  code base 0x168
  Compute            1
  Pixel              1
2 shaders" "" shaders game/shaders.rpf
check "shaders listing" 0 "; shader #0  stage Compute  size 64 bytes  pso 0xabcdef0012345678
; numthreads(8, 8, 1)
; CBV      slot 3  offset 0x40  dwords 16

  0024:  7e0002ff 3f800000                   v_mov_b32                v0, 0x3f800000
  002c:  06020300                            v_add_f32                v1, v0, v1
  0030:  bf8cc07f                            s_waitcnt                lgkmcnt(0)
  0034:  f8001811 80808007                   exp                      mrt1 v7, off, off, off done vm
  003c:  bf810000                            s_endpgm                 " "" shaders game/shaders.rpf 0
check "shaders hlsl" 0 "void PSMain()  // shader #1, lifted from GFX10.3 ISA
{
    v0 = 0x3f800000;
    v1 = v0 + v1;
    // s_waitcnt lgkmcnt(0)
    OUT.mrt1 = (v7, off, off, off);
    return;
}" "" shaders game/shaders.rpf 1 --hlsl
check "shaders coverage" 0 "10 instructions, 0 unresolved (0.000%)" "" shaders game/shaders.rpf --coverage
check "shaders: none in the archive" 1 "" "No PS09 pipeline cache found." shaders game/x64/data/test.rpf

check "materials" 0 "shaders 1, embedded dictionary 0x600 (1 textures)
shader 0 name 0x12345678 pass 0
  param 0xc8e8c282 code 0: embedded 'test_tex' dxgi 28 16x16
  param 0xdeadbeef code 4: value (0.5, -2.25, 0.3333, 0)" "" materials game xa_tower_big_01
check "materials: not a model" 1 "" "'xml_1000' not in the index." materials game xml_1000
check "meshes" 0 "meshes 1
mesh 0 shader 0x12345678 pass opaque vertices 4 triangles 2 (1 dropped)
  streams 1:0x26 2:0x21 3:0x42
  uv slot 3: u 0.000..1.000 v 0.000..1.000, uv area per m2 1.0000, smeared triangles 0/2
  colours r 255..255 (1) g 0..0 (1) b 0..0 (1) a 255..255 (1)
  texture embedded 'test_tex' 16x16 mean rgba 255 0 0 255" "" meshes game xa_tower_big_01
check "meshes: not a model" 1 "" "'xml_1000' not in the index." meshes game xml_1000
check "entities: not a map block" 1 "" "'xml_1000' is not an indexed map block. Try 'crabforge list game MapPlacements'." entities game xml_1000 50
check "entities" 0 "2 entities within 50 m of xa_tower_big_7000
xa_tower_big_01  at 10.0 20.0 30.0  level hd  drawn-hd  lod 0  block xa_tower_big_7000
xa_tower_big_01  at 30.0 40.0 30.0  level hd  drawn-hd  lod 0  block xa_tower_big_7000" "" entities game xa_tower_big_7000 50

if (( fails > 0 )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
