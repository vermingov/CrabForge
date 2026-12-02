#!/usr/bin/env bash
# Parity with the C# CLI (rageforge): runs every command on both CLIs over the
# same synthetic game folders (the fixed folder of cli/test_cli.sh and
# randomized ones from cli/fixture.py) and diffs stdout, stderr, exit codes and
# exported files. Each CLI keeps its own index (its own XDG_DATA_HOME); the
# index caches must come out byte for byte the same, and each CLI must work
# from the other's.
#
#   cli/parity.sh [seed...]        default seeds: 1 2 3 4 (seed 4 at scale 2)
#   cli/parity.sh small            only the fixed folder
#
# The games run side by side, each in a folder of its own.
#
# Needs the C# CLI (RAGEFORGE_CLI, default the Release build in /tmp/cf_cs) and
# a .NET runtime (DOTNET_ROOT, default ~/.dotnet). Without them it says so and
# exits 0. Both run with LC_ALL=C: the C# formats numbers by the locale.
#
# Accepted differences, normalized before comparing:
#   - "rageforge" / "RageForge" in the C# output read "crabforge" / "CrabForge"
#   - the usage text's "Program:" section (version, update) and its "meshes" and
#     "entities" lines are the port's own
#   - the minutes in "N entries in X min"
#   - shaders --coverage: rows tied on their count, which the C# orders by a
#     per-process string hash
#   - where the C# died of an unhandled exception the port prints the message
#     and exits 1: then only stdout is compared, and the case is listed with
#     whether the port's message is the exception's
#   - exported PNGs are compared by their pixels: the encoders compress
#     differently. GLBs name their generator (the C# said RageForge before 0.9.4).
#     Every other exported file must be byte-identical.

set -u
ulimit -c 0     # a C# crash would leave a core dump
repo=$(cd "$(dirname "$0")/.." && pwd)
cs=${RAGEFORGE_CLI:-/tmp/cf_cs/src/RageForge.Cli/bin/Release/net10.0/rageforge}
export DOTNET_ROOT=${DOTNET_ROOT:-$HOME/.dotnet} DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
if [[ ! -x "$cs" ]] || ! "$cs" >/dev/null 2>&1; then
    echo "parity: skipped: no runnable C# CLI at $cs (set RAGEFORGE_CLI, and DOTNET_ROOT to a .NET 10 runtime)"
    exit 0
fi

seeds=("$@")
(( ${#seeds[@]} )) || seeds=(1 2 3 4)
[[ ${seeds[0]} == small ]] && seeds=()
root=$(mktemp -d /tmp/crabforge_parity.XXXXXX)
# PARITY_KEEP=1 keeps the games, logs and exports for a look afterwards.
if [[ -n ${PARITY_KEEP:-} ]]; then echo "parity: keeping $root"; else trap 'rm -rf "$root"' EXIT; fi
go="$root/crabforge"
(cd "$repo" && goose build crabforge.goose -o "$go" >/dev/null) || { echo "FAIL build"; exit 1; }

cat > "$root/compare.py" <<'PY'
"""compare.py A B: the two export trees hold the same files with the same
bytes; PNGs need only the same header and pixels."""
import os, struct, sys, zlib


def png(data):
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    pos, ihdr, idat = 8, b"", b""
    while pos + 8 <= len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        if kind == b"IHDR":
            ihdr = data[pos + 8:pos + 8 + n]
        elif kind == b"IDAT":
            idat += data[pos + 8:pos + 8 + n]
        pos += 12 + n
    try:
        return ihdr, zlib.decompress(idat)
    except zlib.error:
        return None


def files(root):
    out = {}
    for d, _, names in os.walk(root):
        for n in names:
            p = os.path.join(d, n)
            out[os.path.relpath(p, root)] = p
    return out


a, b = files(sys.argv[1]), files(sys.argv[2])
bad = []
for rel in sorted(set(a) | set(b)):
    if rel not in a or rel not in b:
        bad.append("only in %s: %s" % ("C#" if rel in a else "Goose", rel))
        continue
    x, y = open(a[rel], "rb").read(), open(b[rel], "rb").read()
    if rel.lower().endswith(".glb"):
        # A C# before 0.9.4 names itself RageForge in the glTF asset block; same length, so offsets hold.
        x = x.replace(b'"generator":"RageForge"', b'"generator":"CrabForge"')
    if x == y:
        continue
    if rel.lower().endswith(".png") and png(x) is not None and png(x) == png(y):
        continue
    bad.append("differs: %s (%d vs %d bytes)" % (rel, len(x), len(y)))
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY

compared=0
mismatches=0

# Both CLIs work in a directory of their own holding the same relative
# names (game -> the folder, out/ for exports), so their output can be
# compared as text.
setup() {
    rm -rf "$work/cs" "$work/go"
    mkdir -p "$work/cs/xdg" "$work/go/xdg"
    ln -s "$1" "$work/cs/game"
    ln -s "$1" "$work/go/game"
}

normalize_cs() {
    sed -e 's/rageforge/crabforge/g' -e 's/RageForge/CrabForge/g' "$@"
}

# Drops the port's "Program:" usage section, its "meshes" and "entities" lines and
# the time an index took.
normalize() {
    sed -e '/^Program:$/,/^$/d' -e '/^ *crabforge \(meshes\|entities\) /d' -e 's/ entries in [0-9.,]* min$/ entries in T min/' "$@"
}

# The C# lists equal counts of unresolved instructions in the order of a
# ConcurrentDictionary of strings, whose hashes change from run to run, and
# cuts the list at 30 inside such a tie: keep the totals line, drop the rows
# tied with a full list's last one, and sort the rest.
normalize_coverage() {
    awk 'NR == 1 { print; next } { rows[++n] = $0; c[n] = $1 }
         END { cut = (n == 30) ? c[n] : -1
               for (i = 1; i <= n; i++) if (c[i] != cut) print rows[i] | "sort" }'
}

report() {
    mismatches=$((mismatches + 1))
    echo "MISMATCH [$game_label] $*"
}

# both <args...>: one command on each CLI, compared. CS_XDG / GO_XDG pick
# other index folders (cache interop); CS_ENV / GO_ENV add variables.
both() {
    local csx=${CS_XDG:-$work/cs/xdg} gox=${GO_XDG:-$work/go/xdg}
    (cd "$work/cs" && env ${CS_ENV:-} XDG_DATA_HOME="$csx" LC_ALL=C "$cs" "$@" > "$work/cs.out" 2> "$work/cs.err")
    local csrc=$?
    (cd "$work/go" && env ${GO_ENV:-} XDG_DATA_HOME="$gox" LC_ALL=C "$go" "$@" > "$work/go.out" 2> "$work/go.err")
    local gorc=$?
    compared=$((compared + 1))
    normalize_cs "$work/cs.out" | normalize > "$work/cs.n.out"
    normalize_cs "$work/cs.err" | normalize > "$work/cs.n.err"
    normalize "$work/go.out" > "$work/go.n.out"
    normalize "$work/go.err" > "$work/go.n.err"
    if [[ " $* " == *" --coverage "* ]]; then
        normalize_coverage < "$work/cs.n.out" > "$work/cs.c.out" && mv "$work/cs.c.out" "$work/cs.n.out"
        normalize_coverage < "$work/go.n.out" > "$work/go.c.out" && mv "$work/go.c.out" "$work/go.n.out"
    fi
    local what="$*"
    if grep -q "^Unhandled exception" "$work/cs.err"; then
        local ex msg mine same=same
        ex=$(grep -m1 "^Unhandled exception" "$work/cs.err")
        msg=$(sed 's/^Unhandled exception\. [A-Za-z.]*: //' <<< "$ex")
        mine=$(head -n 1 "$work/go.err")
        [[ $msg == "$mine" ]] || same="DIFFERENT"
        echo "CRASH [$game_label] $what: ${ex#Unhandled exception. } | port: exit $gorc, $same message${mine:+: $mine}"
        if ! cmp -s "$work/cs.n.out" "$work/go.n.out"; then
            report "$what: stdout before the C# crash"
            diff "$work/cs.n.out" "$work/go.n.out" | head -20 | sed 's/^/    /'
        fi
        if [[ $gorc -ne 1 || ! -s "$work/go.err" ]]; then
            report "$what: C# crashed, port exit code $gorc (want 1 and a message)"
        fi
    else
        if ! cmp -s "$work/cs.n.out" "$work/go.n.out"; then
            report "$what: stdout"
            diff "$work/cs.n.out" "$work/go.n.out" | head -20 | sed 's/^/    /'
        fi
        if ! cmp -s "$work/cs.n.err" "$work/go.n.err"; then
            report "$what: stderr"
            diff <(tr '\r' '\n' < "$work/cs.n.err") <(tr '\r' '\n' < "$work/go.n.err") | head -20 | sed 's/^/    /'
        fi
        [[ $csrc -eq $gorc ]] || report "$what: exit code C# $csrc, port $gorc"
    fi
    if [[ -e "$work/cs/out" || -e "$work/go/out" ]]; then
        mkdir -p "$work/cs/out" "$work/go/out"
        if ! python3 -I "$root/compare.py" "$work/cs/out" "$work/go/out" > "$work/tree.txt"; then
            report "$what: exported files"
            head -20 "$work/tree.txt" | sed 's/^/    /'
        fi
        rm -rf "$work/cs/out" "$work/go/out"
    fi
}

# The entries and categories the commands are run on, as the port lists them.
goq() { (cd "$work/go" && XDG_DATA_HOME="$work/go/xdg" LC_ALL=C "$go" "$@"); }
names() { goq list game x 100000000 | awk '{print $1}'; }
categories() { goq categories game | sed -n 's/.*(\(.*\))$/\1/p'; }

run_all() {
    both
    both bogus
    both index
    both list
    both categories game
    both index nowhere
    both index game
    both index game

    both categories game
    both archives game
    both categories nowhere
    both list game
    both list game x 3
    both list game 99
    both list game 3
    both list game -1 2
    both list game Props -4
    both list game " vehicles "
    local c
    for c in $(categories); do
        both list game "$c"
        both list game "${c,,}" 2
    done
    for t in _ a prop tex 0 ZZZ "" .; do
        both search game "$t"
        both search game "$t" 2
    done
    both search game a -3
    both search game a x

    local all=() n
    mapfile -t all < <(names)
    for n in "${all[@]}"; do
        both show game "$n"
        both export game "$n" out
    done
    for n in "${all[@]:0:12}"; do
        both show game "${n%%.#*}"
        both show game "${n^^}"
        both materials game "${n%%.#*}"
    done
    both show game nothing
    both export game nothing out

    for c in $(categories); do
        both export-all game "$c" out
        both export-all game "${c,,}" out 2
    done
    both export-all game nope out
    both export-all game 99 out

    for n in "${all[@]}"; do
        [[ $n == *.#mp ]] || continue
        for r in 1 25 150 1e9 0.5; do
            both export-area game "${n%.#mp}" "$r" out
        done
    done
    both export-area game nothing 10 out
    both export-area game x -5 out
    both export-area game x abc out

    local f
    while IFS= read -r f; do
        both info "game/$f"
        both shaders "game/$f"
        both shaders "game/$f" --coverage
        for i in 0 1 2 3 4 5 6 7 8 -1 x; do
            both shaders "game/$f" "$i"
            both shaders "game/$f" "$i" --hlsl
        done
    done < <(cd "$work/go/game" && find . -name '*.rpf' -printf '%P\n' | sort)
    both info nope.rpf
    both info game

    while IFS= read -r f; do
        both ttpf list "game/$f"
        both ttpf dump "game/$f" out
        both ttpf dump "game/$f" out bc
        both ttpf dump "game/$f" out UNORM
        both ttpf dump "game/$f" out nothing
        CS_ENV="RAGEFORGE_RAW=1" GO_ENV="RAGEFORGE_RAW=1" both ttpf dump "game/$f" out
    done < <(cd "$work/go/game" && find . -name '*.ttpf' -printf '%P\n' | sort)
    both ttpf list nope.ttpf
    both ttpf dump-all game out
    both ttpf dump-all nowhere out

    both peds game
    for t in a cs_ CR deer zzz; do both peds game "$t"; done
    both peds nowhere
}

# The caches of both indexes match byte for byte, and each CLI reads the other's.
interop() {
    local a="$work/cs/xdg/RageForge/index" b="$work/go/xdg/CrabForge/index" f
    for f in "$a"/*.rfx "$b"/*.rfx; do
        local name=${f##*/}
        compared=$((compared + 1))
        if ! cmp -s "$a/$name" "$b/$name"; then
            report "cache $name differs between the indexes"
        fi
    done
    # C# reads the port's caches from its own folder name.
    rm -rf "$work/cross"
    mkdir -p "$work/cross/RageForge"
    cp -r "$b" "$work/cross/RageForge/index"
    local cmd
    for cmd in "categories game" "archives game" "list game" "search game _" "peds game"; do
        # shellcheck disable=SC2086
        CS_XDG="$work/cross" GO_XDG="$work/cs/xdg" both $cmd
    done
    local n
    while IFS= read -r n; do
        CS_XDG="$work/cross" GO_XDG="$work/cs/xdg" both show game "$n"
    done < <(names | head -40)
    CS_XDG="$work/cross" GO_XDG="$work/cs/xdg" both index game
}

# play <label> <fixture args...>: one game, in a work folder of its own.
# Prints MISMATCH and CRASH lines, then "RESULT <comparisons> <mismatches>".
play() {
    game_label=$1
    shift
    work="$root/${game_label// /_}"
    mkdir -p "$work"
    python3 -I "$repo/cli/fixture.py" "$@" || { echo "MISMATCH [$game_label] fixture failed"; echo "RESULT 0 1"; return; }
    setup "${2}"
    run_all
    interop
    echo "RESULT $compared $mismatches"
}

pids=()
play small small "$root/small-game" "$repo/tests/data/ttpf_store.bin" > "$root/small.log" 2>&1 &
pids+=($!)
for seed in "${seeds[@]}"; do
    scale=1
    (( seed == 4 )) && scale=2
    play "seed $seed" random "$root/game-$seed" "$seed" "$scale" > "$root/seed-$seed.log" 2>&1 &
    pids+=($!)
done
wait "${pids[@]}"

total=0
bad=0
crash_lines=()
for log in "$root"/*.log; do
    grep "^MISMATCH\|^    " "$log"
    while IFS= read -r line; do crash_lines+=("$line"); done < <(grep "^CRASH" "$log")
    read -r _ c m < <(grep "^RESULT" "$log" || echo "RESULT 0 1")
    total=$((total + c))
    bad=$((bad + m))
done
echo
echo "${#crash_lines[@]} C# crash(es) where the port reports the error and exits 1:"
printf '  %s\n' "${crash_lines[@]#CRASH }"
echo "$total comparisons, $bad mismatch(es)"
(( bad == 0 ))
