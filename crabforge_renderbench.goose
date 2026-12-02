// World view frame benchmark (tools/bench/render.goose): goose build crabforge_renderbench.goose -o <exe>
//   GOOSE_GFX_HEADLESS=1 <exe> render [frames] [pixels-out or -] [width height]     synthetic map
//   GOOSE_GFX_HEADLESS=1 <exe> world <game> <index dir> [frames] [pixels-out or -] [width height]
//     Load world's settled chunks of cli/fixture.py's world (tools/bench/world.goose)
import std;
import os;
import tools.bench.render;

fn main() { exit(render_bench::run(args())); }
