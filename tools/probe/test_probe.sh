#!/usr/bin/env bash
# End-to-end test of crabforge-probe on a synthetic game folder:
# builds the fixture (make_fixture.py), indexes it with the CLI, builds the
# probe AOT and runs the main commands, checking a line of each output.
# Run from anywhere: tools/probe/test_probe.sh   (exit status 0 = all passed)
set -u
repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d /tmp/crabforge-probe-test.XXXXXX)"
trap 'rm -rf "$work"' EXIT
export XDG_DATA_HOME="$work/xdg"
cd "$repo"

eval "$(python3 -I tools/probe/make_fixture.py "$work/game" tests/data/ttpf_store.bin)" || exit 1
goose build crabforge.goose -o "$work/crabforge" >/dev/null || { echo "FAIL building the CLI"; exit 1; }
goose build crabforge_probe.goose -o "$work/probe" >/dev/null || { echo "FAIL building the probe"; exit 1; }
"$work/crabforge" index "$work/game" >/dev/null 2>&1 || { echo "FAIL indexing the fixture"; exit 1; }

pass=0
fail=0
# expect <text that must appear in stdout> <probe arguments...>
expect() {
    local want="$1"; shift
    local out
    out="$("$work/probe" "$@" 2>/dev/null)"
    if grep -qF -- "$want" <<<"$out"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL probe $*: no line with '$want'; got:"
        sed 's/^/    /' <<<"$out" | head -20
    fi
}
# fails <text that must appear on stderr> <probe arguments...>: bad input
# gives one error line and exit status 1, never an abort.
fails() {
    local want="$1"; shift
    local err
    err="$("$work/probe" "$@" 2>&1 >/dev/null)"
    local got=$?
    if [ "$got" -eq 1 ] && grep -qF -- "$want" <<<"$err" && [ "$(wc -l <<<"$err")" -eq 1 ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL probe $*: exit $got, want 1 with the one line '$want'; stderr:"
        sed 's/^/    /' <<<"$err" | head -5
    fi
}
# exits <status> <probe arguments...>
exits() {
    local want="$1"; shift
    "$work/probe" "$@" >/dev/null 2>&1
    local got=$?
    if [ "$got" -eq "$want" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL probe $*: exit $got, want $want"; fi
}

g="$work/game"
mkdir -p "$work/empty"
expect "crabforge-probe - CrabForge reverse-engineering probes"
exits 0
exits 1 no-such-command x
expect "  dr              2  e.g. xa_tower_big_01, xa_tower_lod" tag-stats "$g"
expect "lookup: 2 models, 2 archetypes" lod-stats "$g"
expect "$hd_block                        (20, 30, 30) r 14" near-blocks "$g" 15 25
expect "  field 0x0000004f at 0x680 size 8: 33334444 11112222" schema-dump "$g" "$hd_block"
expect "  field 0xd3593fa6 at 0x600 size 96" interior-header "$g" "$hd_where"
expect "$hd_block.#mp: 2 entities" entity-raw "$g" "$hd_where" 2
expect "  +0x0010: 50524430 0000002b 00000000 00000000" sys-dump "$g" "$hd_where" 0 0x40
expect "  field 0x0000004a size    4: 00001111" small-fields "$g" "$hd_where" "$lod_where"
expect "$hd_block.#mp [0] of 2: pos (10.0 20.0) flags 0x00180090" who-places "$g" xa_tower_big_01 20 30 100
expect "map placement: 2 entities (2 resolved to models), 0 rooms" placement "$g" fix.rpf "${hd_where#fix.rpf@}"
exits 1 placement "$g" fix.rpf 0x123
expect "LOD parent links: 2, resolved 2 (100.00%)" tier-diff "$g"
expect "  single RULE resolved: 2" lod-links4 "$g"
expect "mode 0: linked 2 close 2 levelOk 2; unresolved 0" lod-links3 "$g"
expect "roots 1; parent block not found 0; slot beyond list 0; index beyond parent 0; linked 2" lod-links2 "$g"
expect "  parent[0] 1111222233334444 / 00001111 -> $lod_block" block-parents "$g" "$hd_block"
expect "oldLod True  newLod True  lod 500 child 200 r 60" near-entities "$g" 20 30 50
expect "  lod                            1 entities, lodDist: 500x1" world-survey "$g" "$hd_block" 500
expect "Opaque       4 v  tex none  s3[0.00..1.00,0.00..1.00]" mesh-info "$g" xa_tower_big_01
expect "gfx 0x0 bytes 208 magic 0x3063 float True vcount 4" blob-dump "$g" xa_tower_big_01
expect "xa_tower_big_01.#dr: sys 4352, 1 geometries" drawable-tree "$g" xa_tower_big_01
expect "not a drawable dictionary" dict-show "$g" "$tower_where"
expect "2 models checked, 0 bad meshes" bad-geom "$g" "$hd_block" 500
expect ".#dr/.#ft resources: 2   decodable drawables: 2  (2 geometries, 8 vertices)" drawables "$g/fix.rpf"
expect "  Resource         5         0.0 MB" carve "$g/fix.rpf"
exits 1 carve "$g/missing.rpf"
expect "2 blocks, 2 entities, 1 models, 1 meshes" area-stats "$g" "$hd_block" 500
expect "full Scene.Build (warm texture cache):" load-profile "$g" "$hd_block" 500
expect "1 models, 1 meshes, 0 vertices, 0 triangles" scene-stats "$g" fix.rpf "${hd_where#fix.rpf@}"
expect "texture catalog: 5 textures" memory "$g"
expect "scanned 0" awc-multi "$g" 3
fails "xa_tower_big_01.#dr is not a drawable dictionary." dict-pairing "$g" "$tower_where" "$arch_where"
fails "'no_such_block' is not in the index. Try 'crabforge search'." schema-dump "$g" no_such_block
fails "'fix.rpf@0x123' is not in the index." entity-raw "$g" fix.rpf@0x123 2
fails "'no_such_block' is not an indexed map block." world-survey "$g" no_such_block 500
fails "'abc' is not a number." near-blocks "$g" abc 25
fails "everyNthBlock cannot be 0." tint-check "$g" 0 5
fails "'0' is not a valid stride: use 1 or more." field-rows "$g" "$hd_where" 0x4f 0
fails "has no field 0x00000033." field-rows "$g" "$hd_where" 0x33 8
fails "is not a placement resource." scene-stats "$g" fix.rpf "${tower_where#fix.rpf@}"
fails "No index for '$work/empty'." schema-dump "$work/empty" any_block

# awc-export reads any file at an offset: a one-stream AWC with a BEAT marker.
python3 -I - "$work/markers.awc" <<'PY'
import struct, sys
def joaat(s):
    h = 0
    for c in s.lower().encode():
        h = (h + c) & 0xFFFFFFFF; h = (h + (h << 10)) & 0xFFFFFFFF; h ^= h >> 6
    h = (h + (h << 3)) & 0xFFFFFFFF; h ^= h >> 11; return (h + (h << 15)) & 0xFFFFFFFF
doff = 36
head = b"ADAT" + struct.pack("<HHII", 0, 0xFF20, 1, doff) + struct.pack("<I", 2 << 29)
head += struct.pack("<QQ", 0x76 << 56 | 10 << 28 | doff, 0xBD << 56 | 16 << 28 | doff + 10)
fmt = struct.pack("<IIH", 48000, 0, 48000)
marker = struct.pack("<IfII", joaat("BEAT"), 0.5, 0, 0)
open(sys.argv[1], "wb").write(head + fmt + marker)
PY
expect "wrote $work/cues/out.json: 1 track(s), 1 marker(s)" awc-export "$work" markers.awc 0x0 "$work/cues/out.json"
expect "  stream 0: 1.00s @ 48000 Hz, 1 marker(s)" awc-export "$work" markers.awc 0 "$work/cues/out.json"
if grep -qF '"knownName": "BEAT"' "$work/cues/out.json"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL awc-export: no BEAT marker in the JSON"; fi
expect "not an AWC at this offset" awc-export "$work" markers.awc 0x10 "$work/cues/out.json"
fails "offset must be hex" awc-export "$work" markers.awc zz "$work/cues/out.json"
expect "no indexed config with named pools found" radio-export "$g" "$work/radio.json"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
