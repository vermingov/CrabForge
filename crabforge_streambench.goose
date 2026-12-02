// World streaming benchmark (tools/bench/stream.goose): goose build crabforge_streambench.goose -o <exe>
//   python3 -I tools/bench/stream_world.py GAME && GOOSE_GFX_HEADLESS=1 <exe> GAME INDEX_DIR
import std;
import os;
import tools.bench.stream;

fn main() { exit(stream_bench::run(args())); }
