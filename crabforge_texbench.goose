// Texture decode benchmark (tools/bench/tex.goose): goose build crabforge_texbench.goose -o <exe>
import std;
import os;
import tools.bench.tex;

fn main() { exit(texbench::run()); }
