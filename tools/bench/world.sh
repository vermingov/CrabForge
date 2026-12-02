#!/usr/bin/env bash
# World benchmark: what opening and streaming a world costs the CPU, phase
# by phase (tools/bench/world.goose), on the synthetic world of
# `cli/fixture.py world`, plus the World page's open work on the index
# benchmark's 1M-entry index when it exists.
#
#   tools/bench/world.sh [runs]        default 3; prints medians as a table
#
# The world is written once under $CRABFORGE_BENCH/world (default
# ~/.cache/crabforge-bench/world) and indexed with the CLI there, with
# XDG_DATA_HOME pointing at world/xdg so no real profile is touched. One
# untimed run first writes the index snapshot and warms the OS file cache.
# BENCH_EXE=<crabforge_bench> times an existing build (an A/B comparison)
# instead of building one from this tree.

set -u
repo=$(cd "$(dirname "$0")/../.." && pwd)
base=${CRABFORGE_BENCH:-$HOME/.cache/crabforge-bench}
data=$base/world
runs=${1:-3}
game=$data/game
xdg=$data/xdg
index=$xdg/CrabForge/index
mkdir -p "$data"
exe=${BENCH_EXE:-$data/cfbench}
if [ -z "${BENCH_EXE:-}" ]; then
    (cd "$repo" && nice -n 19 goose build crabforge_bench.goose -o "$exe" >/dev/null) || { echo "goose build failed"; exit 1; }
fi
if [ ! -e "$game/.complete" ]; then
    rm -rf "$game" "$xdg"
    echo "writing the world to $game ..."
    nice -n 19 python3 -I "$repo/cli/fixture.py" world "$game" || { echo "fixture failed"; exit 1; }
    touch "$game/.complete"
fi
if [ ! -d "$index" ]; then
    (cd "$repo" && nice -n 19 goose build crabforge.goose -o "$data/crabforge" >/dev/null) || { echo "goose build failed"; exit 1; }
    XDG_DATA_HOME=$xdg nice -n 19 "$data/crabforge" index "$game" > /dev/null 2>&1 || { echo "index failed"; exit 1; }
fi

log=$data/results.log
: > "$log"
XDG_DATA_HOME=$xdg nice -n 19 "$exe" world "$game" "$index" > /dev/null || { echo "world run failed"; exit 1; }
for r in $(seq "$runs"); do
    XDG_DATA_HOME=$xdg nice -n 19 "$exe" world "$game" "$index" | sed 's/^/game=world /' >> "$log"
done
big=$base/1000000
if [ -d "$big/index" ]; then
    for r in $(seq "$runs"); do
        nice -n 19 "$exe" world "$big/game" "$big/index" open | sed 's/^/game=1M /' >> "$log"
    done
fi

python3 -I - "$log" <<'PY'
import re, statistics, sys
rows, extra = {}, {}
for line in open(sys.argv[1]):
    m = re.match(r"game=(\S+) world (\S+) (.*)", line.strip())
    if not m:
        continue
    game, phase, rest = m.groups()
    kv = dict(re.findall(r"(\w+)=(\S+)", rest))
    cell = rows.setdefault((game, phase), {"wall": [], "cpu": []})
    if "wall_ms" in kv:
        cell["wall"].append(float(kv.pop("wall_ms")))
        cell["cpu"].append(float(kv.pop("cpu_ms")))
    extra[(game, phase)] = " ".join(f"{k}={v}" for k, v in kv.items())
print("| index | phase | wall ms | CPU ms | |")
print("|---|---|---|---|---|")
for (game, phase), c in rows.items():
    wall = f"{statistics.median(c['wall']):.1f}" if c["wall"] else ""
    cpu = f"{statistics.median(c['cpu']):.1f}" if c["cpu"] else ""
    print(f"| {game} | {phase} | {wall} | {cpu} | {extra[(game, phase)]} |")
PY
