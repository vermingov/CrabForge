# Performance: the Goose CLI against the C# CLI

The CrabForge CLI in Goose and the C# CLI it was ported from (CrabForge
v0.9.1 on .NET 10, now the `legacy` branch) ran the same commands on the same synthetic data, and produced the same
output in every case measured. The Goose CLI is faster at every command,
uses less memory throughout, and writes smaller PNG files (see
[Where the C# comes close](#where-the-c-comes-close)).

`cli/bench.sh` times whole CLI commands ([Results](#results)).
`tools/bench` times the index operations on their own, at 1M and 3M entries
([The index on its own](#the-index-on-its-own)). `cli/parity.sh` checks that
the two CLIs behave the same ([Parity](#parity)). `tools/bench/world.sh`
times opening and streaming a world in the GUI's own code ([Worlds](#worlds)).

## What was compared

| | Goose CLI | C# CLI (`legacy` branch) |
|---|---|---|
| Source | this repository at 0f8cb52 (the 256 MiB inflate rows re-checked at c0ee9c3; the `ttpf dump` rows and parity after the dynamic-Huffman PNG writer) | v0.9.1 (04d3cd1) |
| Build | `goose build crabforge.goose`: goose 96bc6e2 (runtime ce832afee04f), generated C built by gcc 16.2.1 at `-O2` for baseline x86-64 (no `-march`) | `dotnet build -c Release`: framework-dependent, JIT; .NET SDK 10.0.404, runtime 10.0.15, `System.GC.ConserveMemory=5` from its runtimeconfig |
| Inflate | its own (`core/zlib.goose`) everywhere | SharpZipLib's managed `Inflater` in the carver, `System.IO.Compression` (zlib-ng) for resources and TTPF chunks |
| PNG writer | its own (`core/deflate.goose`): dynamic Huffman blocks, lazy matching over hash chains | `ZLibStream` at `CompressionLevel.Optimal` (zlib-ng) |

**Machine.** AMD Ryzen 7 PRO 7735U (8 cores, 16 threads, Zen 3+, up to
4.8 GHz), 30 GiB RAM, Samsung MZVL8512HDLU NVMe. CachyOS Linux 7.3.4 (BORE
scheduler), amd-pstate EPP `balance_performance`. The machine was not idle:
other work kept the load average between 5 and 12 during the runs. The CLIs
took turns on every command so that this load fell on both alike.

## Method

`cli/bench.sh [gigabytes]` (default 2.5):

- **The game.** `cli/fixture.py bench` writes it once under
  `~/.cache/crabforge-bench/cli`: on disk, because `/tmp` is RAM on some
  machines. It is 2.95 GB in 8 files:
  - 4 archives (2.5 GB, 7,594 index entries). About 55% of the entries are
    resources: 8-128 KiB system pages and 96 KiB-1 MiB graphics pages, each
    page cut into 64 KiB zlib streams. The rest are drawables with geometry
    and embedded textures, texture dictionaries, map blocks, XML, text and
    binaries, Opus AWC banks, Bink 2 blobs, and junk between files.
  - One 256 MiB text file stored as 4096 zlib streams.
  - Three TTPF stores: `big.ttpf` (160 textures of every format and tile
    mode, up to 2048x2048, 156 MB), `rgba8.ttpf` (24 RGBA8 textures,
    1024x1024) and `bc7.ttpf` (24 BC7 textures, 2048x2048).
- **A game-sized index.** 1,000,000 entries over 300 archive stubs and their
  RFIX caches, written by the index benchmark's generator (`tools/bench`).
- **Runs.** Every file is read once before timing, so all runs see a warm OS
  file cache. Each command then runs 3 times per CLI, the CLIs taking turns,
  and the table gives medians. Before each `index` run the CLI's index caches
  are deleted.
- **Measurements.** Wall time, CPU time (user + system) and peak RSS come
  from a small fork/exec/`wait4` helper the script builds. These are the
  numbers GNU `time -v` prints; GNU time is not installed here.
- **Output.** The two CLIs' stdout is compared on every command (the "Same"
  column). Only the `index` summary line is left out, since it contains the
  elapsed minutes.

## Results

Medians of 3 runs. Speedup is C# wall time divided by Goose wall time, so
above 1 means the Goose CLI is faster.

| Command | Goose wall | C# wall | Speedup | Goose CPU | C# CPU | Goose peak RSS | C# peak RSS | Same |
|---|---:|---:|---:|---:|---:|---:|---:|:---:|
| index (cold cache, 2.5 GB) | 7.72 s | 15.75 s | 2.04x | 16.20 s | 32.78 s | 103 MB | 379 MB | yes |
| categories | 0.01 s | 0.14 s | 18x | 0.01 s | 0.13 s | 5 MB | 43 MB | yes |
| search (all names with "_0") | 0.03 s | 0.15 s | 6.0x | 0.02 s | 0.14 s | 5 MB | 43 MB | yes |
| show (a drawable) | 0.01 s | 0.36 s | 27x | 0.01 s | 0.34 s | 5 MB | 46 MB | yes |
| show (a texture dictionary) | 0.01 s | 0.17 s | 19x | 0.01 s | 0.16 s | 5 MB | 43 MB | yes |
| peds | 0.01 s | 0.17 s | 20x | 0.01 s | 0.15 s | 5 MB | 45 MB | yes |
| export-all TextureDicts | 0.31 s | 0.89 s | 2.9x | 0.28 s | 0.90 s | 6 MB | 58 MB | yes |
| export-all Props | 2.21 s | 2.84 s | 1.29x | 2.06 s | 3.07 s | 8 MB | 66 MB | yes |
| ttpf dump (big store, mixed) | 13.76 s | 23.19 s | 1.68x | 12.11 s | 22.12 s | 170 MB | 259 MB | yes |
| ttpf dump (24 RGBA8 1024x1024) | 4.51 s | 8.24 s | 1.83x | 4.16 s | 7.94 s | 34 MB | 71 MB | yes |
| ttpf dump (24 BC7 2048x2048) | 19.48 s | 31.53 s | 1.62x | 18.21 s | 29.75 s | 70 MB | 172 MB | yes |
| show (256 MiB text: inflate) | 0.45 s | 0.56 s | 1.25x | 0.43 s | 0.58 s | 262 MB | 303 MB | yes |
| export (256 MiB text) | 0.73 s | 0.94 s | 1.29x | 0.47 s | 0.79 s | 263 MB | 304 MB | yes |
| 1M index: categories | 0.20 s | 2.05 s | 10x | 0.20 s | 2.27 s | 238 MB | 397 MB | yes |
| 1M index: search "_LOD" | 0.25 s | 2.15 s | 8.7x | 0.24 s | 2.37 s | 254 MB | 387 MB | yes |
| 1M index: list Props 20 | 0.20 s | 2.17 s | 11x | 0.19 s | 2.42 s | 238 MB | 388 MB | yes |
| 1M index: peds | 0.34 s | 2.77 s | 8.2x | 0.33 s | 3.05 s | 254 MB | 427 MB | yes |

Absolute times moved by up to 40% between runs, because of the background
load. The ratios did not move much. On a run of the same data at a higher
load average (11-12), index took 5.91 s against 13.01 s (2.20x).

The two 256 MiB text rows are from c0ee9c3, after the inflater rewrite
described below: medians of 5 runs per CLI, taking turns, at a load average
of 7-8. Before it, the C# was 1.27x faster at `show` and 1.38x at `export`.
The three `ttpf dump` rows are from the dynamic-Huffman PNG writer: medians
of 3 runs per CLI, taking turns, at a load average of 8-9. With the old
fixed-Huffman writer they were 1.36x, 1.37x and 1.09x, and its PNGs were 9
to 19% larger than the C#'s.

## The index on its own

`tools/bench/run.sh` (README beside it) times the index operations without
the rest of the CLI. The Goose side is `crabforge_bench.goose`, built AOT.
The C# side is a .NET 10 console project kept outside the repository
(`/tmp/cf_cs_bench`, with a copy in `~/.cache/crabforge-bench/cs`). It calls
the C# Core (`RageForge.Core`, v0.9.1) directly:
- `GameIndexer.LoadCached`;
- the CLI's `Find`, copied verbatim apart from its message;
- the CLI's search, `Where(Contains OrdinalIgnoreCase).ToList()`;
- the `categories` command's `GroupBy`;
- `ModelLookup.Build` and `PedLibrary.Build`.

**Data.** The games are written directly as RFIX v9 caches beside small
`.rpf` stubs, whose length and modification time match what the caches name,
so both loaders accept them. There are two sizes, 1M and 3M entries, over 300
archives each. Entries have realistic names, tags and categories, 1-8 streams
each, drawable dictionary children, archetype definitions and ped pieces. The
generator is seeded, so a given size always gives the same game.

**Queries.** 1000 lookups: 40% display names, 50% bare names in upper case,
10% misses. Six searches: "prop_", "_LOD", "zentorno", "a", "xyz_not_there"
and "Bench_0".

**Runs.** Each operation runs in a fresh process, 3 times inside that
process, and each cell takes 3 such processes. A cell reads: median time of
the first (cold) run; in brackets, the best warm run; then the cold run's peak
RSS (VmHWM). Cold includes page faults, and on the C# side the JIT (Tiered
PGO on, the .NET default).

**Same answers.**
- Lookups: the number found, plus the joaat sum of the found display names.
  The C#'s list is put in the Goose archive order first, because `Find`
  answers with the first match.
- Searches: the match counts. Categories: the count per category.
  ModelLookup: the model and archetype counts. Peds: the character and piece
  counts.

Every row matched. A separate check compared all 1000 Goose lookups on the
1M game with the C#'s three linear passes: 0 mismatches.

**What the rows mean.**
- "load + ModelLookup + PedLibrary" is `index::load_game` on the Goose side:
  the index from the RFIX caches, and the lookup and peds from the
  derived-tables snapshot, which is written on the first run. On the C# side
  it is `LoadCached` + `ModelLookup.Build` + `PedLibrary.Build`.
- The C# lookup is the CLI's linear `Find`; the C# has no lookup table. The
  Goose CLI's first lookups scan too. From the third on, it builds hash tables
  once and answers in O(1), so its cold lookup time includes building them.

1,000,000 entries:

| Operation | C# | Goose | Same result |
|---|---|---|:---:|
| load index (RFIX caches) | 3247 ms (2340), 385 MB | 729 ms (292), 233 MB | yes |
| load index + ModelLookup + PedLibrary | 4848 ms (3066), 503 MB | 816 ms (362), 341 MB | yes |
| query tables (first lookup) | - | 395 ms (236), 288 MB | - |
| exact lookup x1000 | 54279 ms, 408 MB | 475 ms (1), 288 MB | yes |
| substring search x6 | 572 ms (509), 406 MB | 140 ms (74), 248 MB | yes |
| category counts | 99 ms (83), 415 MB | 27 ms (26), 233 MB | yes |
| ModelLookup build | 755 ms (620), 480 MB | 363 ms (210), 353 MB | yes |
| PedLibrary build | 1243 ms (711), 446 MB | 225 ms (176), 249 MB | yes |

3,000,000 entries:

| Operation | C# | Goose | Same result |
|---|---|---|:---:|
| load index (RFIX caches) | 9363 ms (5936), 1063 MB | 1934 ms (658), 694 MB | yes |
| load index + ModelLookup + PedLibrary | 10056 ms (7937), 1339 MB | 1772 ms (693), 898 MB | yes |
| query tables (first lookup) | - | 908 ms (730), 820 MB | - |
| exact lookup x1000 | 126285 ms, 1135 MB | 1059 ms (1), 820 MB | yes |
| substring search x6 | 1504 ms (1417), 1149 MB | 469 ms (203), 740 MB | yes |
| category counts | 226 ms (219), 1180 MB | 84 ms (66), 694 MB | yes |
| ModelLookup build | 1883 ms (1654), 1338 MB | 1097 ms (673), 1091 MB | yes |
| PedLibrary build | 2351 ms (1556), 1226 MB | 692 ms (587), 746 MB | yes |

These runs were noisier than the CLI ones: load average 6-7, swap nearly full,
other builds running. The ratios held across several runs. On a quiet run, the
1M Goose loads took about 230-250 ms cold.

Where the differences come from:
- **Load.** A Goose entry is a fixed 100-byte record. Names, streams,
  children and archetypes live in shared pools. The cache parser reads fields
  in place and builds each entry once, so there is one allocation per pool,
  instead of 3-4 objects per entry.
- **Lookup.** Two open-addressing tables: one by display name, one by name
  with the first model's row. Each slot holds a 32-bit hash tag beside the
  row. The tables add 55 MB at 1M and 126 MB at 3M.
- **Search.** One pass over a lowercased copy of the names pool, with a SIMD
  two-byte prefilter (`find_pair`). A hit maps to its row by galloping
  forward from the previous hit.
- **Closest race.** ModelLookup at 3M, about 1.7x: on both sides it is hash
  table inserts with random memory access.
- **Snapshot.** A snapshot of the whole index measured no faster than the
  optimized cache parser, since `from_bytes` verifies every element. It also
  took 248 MB of disk at 1M and 684 MB at 3M. So the snapshot keeps only the
  derived ModelLookup and PedLibrary (20 MB at 1M).

## Where the Goose CLI wins, and why

- **Starting up.** The Goose CLI is a native executable: about 10 ms and
  5 MB of RSS before it does any work. The C# CLI starts the .NET runtime and
  JIT-compiles what it runs, which costs 110-350 ms and about 43 MB. Commands
  that only read the index (categories, search, show, peds on a small game)
  are mostly this difference.
- **Loading a large index.** At 1M entries, `categories`, `search`, `list`
  and `peds` are 8-11x faster and use 60% of the memory. The Goose index is a
  few flat arrays (fixed-size entries plus shared runs of text and streams),
  read straight from the RFIX caches. The C# builds an object per entry,
  with strings for its name, archive, sub-type and tag and arrays for its
  streams, children and archetypes, and pays allocation and GC for them.
  [The index on its own](#the-index-on-its-own) breaks this down per
  operation.
- **Indexing.** Both CLIs use the same algorithm. They scan each archive in
  256 MiB segments on several threads, inflate every zlib stream they meet,
  then name the resources in parallel. The C# carver inflates with
  SharpZipLib's managed `Inflater`; the Goose one uses its own inflater, which
  decodes through lookup tables. The Goose CLI needs half the CPU time and a
  quarter of the memory.
- **Writing PNGs.** The C# writes PNGs through `ZLibStream` at
  `CompressionLevel.Optimal` (zlib-ng). The Goose writer (`core/deflate.goose`)
  writes each block dynamic, fixed or stored, whichever is smallest, and
  starts a new block where the symbol statistics shift; code lengths are
  limited to 15 bits with package-merge, and matches come from lazy matching
  over hash chains with a cost model fed by the previous block's codes. The
  PNG writer also passes the scanline length, so the pixel one row up is
  tried as a match, which zlib cannot know. `ttpf dump` is 1.6 to 1.8x
  faster, and the PNGs are smaller:

  | Store | Goose PNG bytes | C# PNG bytes | Goose smaller by |
  |---|---:|---:|---:|
  | `rgba8.ttpf` | 90,951,647 | 91,262,467 | 0.34% |
  | `big.ttpf` | 139,546,279 | 149,908,423 | 6.91% |
  | `bc7.ttpf` | 282,603,992 | 284,325,784 | 0.61% |

  The pixels are identical: `cli/parity.sh` decodes both CLIs' PNGs and
  compares the pixels.

- **Inflating.** The C# inflates resources with `System.IO.Compression`,
  which in .NET 9 and later is zlib-ng: native C with SIMD match copies and
  SIMD Adler-32. The Goose inflater (`core/zlib.goose`) decodes a literal or
  length with one table load and a distance with another: each table entry
  also holds its symbol's extra-bit count, so a match costs two dependent
  loads instead of four. One 64-bit refill covers a whole match. A match of
  up to 16 bytes at a distance of 8 or more is copied as two 8-byte words and
  the surplus dropped, so nothing branches on its length. Adler-32 is an SSE2
  kernel in `native/platform.c`, summed block by block while the output is
  in cache. `show` of the 256 MiB text takes 1.00 billion user cycles
  against the C#'s 1.6 to 1.8 billion. The inflater is checked against
  system zlib on 2,200 streams (every level and strategy), about 91,000 cut
  points and 17,000 corrupted copies.

## Where the C# comes close

- **PNG size on near-random textures.** The bench's RGBA8 and BC7 stores are
  mostly noise, so both writers gain only from entropy coding and the margin
  is small (0.34% and 0.61%).
- **One smooth image.** On seven real images (photos, art, a normal map, a
  UI atlas) the Goose writer is 1.0% smaller in total, but one smooth
  wallpaper comes out 3.9% larger than zlib-ng's: Goose searches 32
  hash-chain steps where zlib-ng searches up to 128. Searching 128 deep
  closes it, at about 25% more time on photo-like images.

## Parity

`cli/parity.sh` runs every CLI command on both CLIs over five synthetic
games: the fixed folder of `cli/test_cli.sh`, plus four randomized games from
`cli/fixture.py random` (seeds 1-4, seed 4 at double size). The randomized
games contain:
- drawables, including dictionary children;
- texture dictionaries, map blocks, interiors and archetypes;
- human, world-ped and animal drawables;
- XML, text, binaries, Opus AWC, Bink 2 and PS09 shader caches;
- TTPF stores of every format;
- junk, truncated streams, and broken or empty archives.

For each command the script compares stdout, stderr, the exit code and the
exported files. Exported files must be byte-identical, except PNGs, which
must have the same header and pixels. It also checks that the two CLIs'
index caches are byte-identical and that each CLI reads the other's.

The latest run, at c0ee9c3, made 2,882 comparisons with 0 mismatches. This
includes the map block and interior GLBs, which now match byte for byte
because the scene transforms fuse their multiply-adds as .NET does. In 95
cases the C# died of an unhandled exception:
- 49 × `export-area` with nothing to export;
- 24 × `ttpf` with a broken store;
- 22 × `shaders <archive> -1`.

In each of these the port prints the exception's message and exits 1.

Both CLIs run with `LC_ALL=C`. The C# formats numbers by the user's locale
(for example "0,0 min" under a Danish locale), while the port always prints
them the invariant way.

## Worlds

There is no game data on the build machine, so the World page, the Peds and
Models pages and streaming are timed on a synthetic world that has the
game's shape where it matters for speed.

**The world.** `python3 -I cli/fixture.py world GAME [SEED]` writes it in
about 30 s (651 MB, seeded):
- a 6 km map in 16 region archives of 1.5 km, each holding its own
  buildings, LOD models, map blocks and archetype definitions;
- 2,304 HD blocks of 125 m (about 41,000 HD entities, 18 per block on
  average) whose entities point at LOD entities, 64 LOD blocks of 750 m, 16
  SLOD1 blocks, one SLOD2 and one SLOD3 block, with LOD levels and parent
  blocks set;
- 24 interiors (rooms, portals) and 4 shared prop archives (800 props, 10%
  of them in drawable dictionaries);
- about 4,400 drawables of 150 to 30,000 vertices (quantized positions,
  normals, colours, uvs, meshlet-packed triangles; 1-2 geometries of at most
  16,000 vertices, 1-2 shaders). Archetypes are reused Zipf-style, as props
  are in the game;
- textures: 20% of the drawables embed a BC1/BC3/BC7 texture of 128-512 px
  (tiled, full mips); the rest name streamed textures in 7 TTPF stores:
  400 diffuse (BC1/BC3/BC7), 200 BC5 normals, 120 LOD atlases, 256-2048 px
  (8% at 2048), full mip chains, Gfx10 S4K or D64K tiling, raw or zlib
  chunks.

**What it cannot show.** The pixels are pool bytes, not images, so decode
cost per block is real but alpha and cutout analysis are not; there is no
BCPack (nothing decodes it); every mesh is a dome, so the vertex cache and
normal repair see unusually regular geometry; the index has 6,857 entries,
far fewer than a game, so the page-open phases are also timed on the index
benchmark's 1M-entry index (which has map blocks with bounds but no archives
behind them); peds pieces are not part of the world.

**The harness.** `tools/bench/world.sh [runs]` builds `crabforge_bench`,
writes and indexes the world on first use (under
`~/.cache/crabforge-bench/world`, with `XDG_DATA_HOME` pointing there), does
one untimed run that writes the index snapshot and warms the OS file cache,
then runs `crabforge_bench world` `runs` times in fresh processes and prints
medians. `BENCH_EXE=<build>` times another build for an A/B comparison. The
phases (`tools/bench/world.goose`) call the GUI's own code, with no window
and no worker threads, one chunk at a time, so each phase's CPU time is its
own:
- `index.rfix`, `index.snapshot`: what `game::load` does when a folder
  opens;
- `open.places`, `open.grids`, `open.start`: the World page's place list,
  its five map grids and Load world's start (`gui/pages/world_index.goose`,
  shared with the page);
- `catalog`: the texture catalog each worker builds;
- `interior`: the first interior loaded as one scene;
- `settle`: every chunk Load world wants from its start (58 chunks);
- `fly`: a 3 km flight east at 60 m in 50 m steps (153 new chunks).

  Each chunk is read and parsed (with the workers' per-block cache),
  classified (`pick_chunk`), resolved, built (`build_scene_from`, catalog
  at 128 px) and packed (`add_scene`).
GPU uploads, frames and the threads are not in these numbers; perf-stream's
`crabforge_streambench` drives the real page on a device for those.

**Baseline** (HEAD 023161f code with the bench added, release build, median
of 3 runs, CPU ms of the bench thread):

| phase | CPU ms | what it made |
|---|---|---|
| index.rfix | 2.6 | 6,857 entries, 22 archives |
| index.snapshot | 1.2 | 4,668 models |
| open.places + grids + start | 3.5 | 2,410 places |
| catalog | 4.9 | 7 stores, 720 textures |
| interior | 287 | 65 models, 63k vertices, 91 textures (19 MB) |
| settle | 1,290 | parse 75, build 1,206; 259 models, 699k vertices, 263 textures |
| fly | 7,428 | build 7,343; 1,295 models, 7.7M vertices, 1,940 textures |
| fly, per step | median 4.4, p95 478, max 2,609 | main-thread share: median 0.04, max 0.36 |

`build_scene_from` (inflating, mesh decoding, texture decoding, batching)
is 95% of the chunk work.

**Page open at 1M entries.** The UI thread's work when the World, Models and
Peds pages open, on the index benchmark's 1M-entry index (49,845 places,
171,657 model rows), old and new builds taking turns, median of 5 runs, ms:

| work | before | after | how |
|---|---|---|---|
| World place list | 124 | 34 | sorted on upper-cased copies with an 8-byte prefix key, not `upper()` per compared byte |
| World map grids (5 levels) | 111 | 40 | each cell's items placed by counting in a dense table, not by sorting every cell hit |
| Models list, open | 473 | 233 | the sort order is made once per sort and annotation (same keys as above) |
| Models search "a" / "prop" | 395 / 213 | 19 / 39 | a search only filters the sorted order; Location tested once per archive |
| Models sort by Type | 81 | 37 | |
| Peds face presets request | 495 | 15 | one pass grouping rows by archive, not one pass per archive |
| Peds face donors | 45 | 16 | the name-dedupe set only takes the linked heads |

Every list is the same as before: the Goose tests in
`tests/gui_page_open_test.goose` compare each against the plain definition,
and on the 1M index the face rows (172 rows over 111 archives) and 84 Models
search, sort and group combinations matched the old code exactly.

**Load entire map.** The World page's second load button streams every
map block, interior and prop: interiors and blocks over 1.5 km join the HD
cells, every detail band reaches 2.5 times as far, and what reaches past
the game's distances is held to a budget of a quarter of the RAM (at most
6 GB). A mesh whose GPU buffers take over 60 ms to make means the GPU is
full; the budget then drops to 85% of what is loaded. `crabforge_streambench
GAME INDEX --entire` times it. On the synthetic stream world (stream_world.py,
seed 7), 680M with 1 GB VRAM, after the budget learned the GPU: open
settles in 8.4 s (plain Load world: 1.4 s) with 1.1 GB of geometry; the
flight runs at p99 11.8 ms a frame, worst 26 ms; until it learned, single
uploads stalled up to 1 s.
