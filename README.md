<p align="center"><img src="packaging/github-social-preview.png" alt="CrabForge, RAGE engine archive toolkit" width="100%"></p>

Independent open-source research, visualization and extraction toolkit for next-generation RAGE engine archives (`RPF9` archives and `TTPF` texture stores). GUI and CLI for Linux and Windows, written in [Goose](https://github.com/aardappel/goose).

> **Disclaimer:** This repository contains **source code only**. It contains **no copyrighted game files, game assets, encryption keys, or proprietary third-party binaries**. All tests use synthetic data. Users are solely responsible for ensuring they only inspect lawfully accessible local files.

This is the Goose port of CrabForge, in development on the `goose-port` branch: the whole C# application (Core, CLI, GUI and the probe tool) ported to Goose, a memory-safe systems language without a heap that compiles to C, so it runs natively on Linux and Windows. The main CrabForge is the C# edition at [SKBwastaken/CrabForge](https://github.com/SKBwastaken/CrabForge); this port follows it up to its `v0.11.0`. Both read and write the same index caches and settings, so switching between them keeps your indexes, favorites, labels, colors and presets.

## Features

- **Explorer (`Ctrl+1`):** browse indexed resources by category, archive, texture store or favorites, with search and sortable columns.
- **World (`Ctrl+2`):** fly over the map in 3D with native LOD hierarchy streaming (HD, LOD, SLOD1-3) up to 6 km, sky, time of day, fog and water.
- **Peds (`Ctrl+3`):** assemble modular characters and animals in 3D with face textures and export them as `.glb`.
- **Models (`Ctrl+4`):** props, vehicles, weapons, characters, animals, clothing and other 3D models by category, with a 3D preview sidebar and batch `.glb` export.
- **Audio (`Ctrl+5`):** an automatically grouped audio browser.
- **Radio (`Ctrl+6`):** radio stations, banks and tracks, and an offline radio simulator that mixes a station live or exports the mix to `.wav`.
- **Favorites (`Ctrl+7`):** search, filter by type, rename, open and organize starred assets.
- **3D viewer:** textured models, orbit, pan and zoom, a first-person fly camera (`F`), export to `.glb`.
- **Textures (`.ttpf`):** AMD Gfx10/RDNA2 detiling, BC1 to BC7 and Xbox BCPack BC1 and BC7, export to `.png`.
- **Audio (`AWC`, Opus):** playback with live volume and mute, export to `.wav`.
- **Video (Bink 2):** header inspection, in-app playback and export to `.mp4`, `.mov` or raw `.bk2` (see the external tools below).
- **Shaders:** RDNA2 pipeline cache disassembly (GFX10.3 ISA and pseudo-HLSL).
- **Updates:** CrabForge checks GitHub Releases at start-up and installs a new version in place (Settings > Install Update, or `crabforge update`). Run from a git checkout, it pulls and rebuilds instead (or run `update.sh` / `update.cmd`).

## Install

Download the archive for your system from [Releases](https://github.com/vermingov/CrabForge/releases) (the `goose-v*` releases) and unpack it anywhere.

- **Linux:** `CrabForge-goose-linux-x64.tar.gz`. Needs the system's Opus library (`opus` on Arch, `libopus0` on Debian and Ubuntu, `opus` on Fedora). To get a menu entry, copy `crabforge.png` to `~/.local/share/icons/` and `io.github.crabport.CrabForge.desktop` to `~/.local/share/applications/`, with `crabforge_gui` on your `PATH`.
- **Windows:** `CrabForge-goose-win-x64.zip`, with `opus.dll` included.

Start `crabforge_gui`, then File > Open Game Folder.

## Optional external tools (not bundled)

To comply with third-party licenses, no proprietary binaries are included in this repository or its releases:

- **RAD Video Tools (`radvideo64.exe`):** for in-app `.bk2` playback and `.mp4`/`.mov` conversion. Download it from [radgametools.com](https://www.radgametools.com/bnkdown.htm) and install it, or place `radvideo64.exe` beside `crabforge_gui`. On Linux it runs through Wine when Wine is installed.
- **FFmpeg:** only for `.mp4`/`.mov` encoding, on `PATH` or beside `crabforge_gui`. Raw `.bk2` export works without external tools.

## CLI

```
crabforge index <gameRoot>                        Index every archive (cached)
crabforge categories <gameRoot>                   Categories with item counts
crabforge archives <gameRoot>                     Archives with item counts
crabforge list <gameRoot> [category] [n]          List indexed files of a category
crabforge search <gameRoot> <text> [n]            Search every archive by name
crabforge show <gameRoot> <name>                  Describe a model, textures, audio, video, place or text
crabforge peds <gameRoot> [filter]                Characters and animals with their pieces
crabforge export <gameRoot> <name> <out>          Export .glb, .png, .wav, .bk2, text, or raw
crabforge export-all <gameRoot> <category> <out>  Export every file of a category
crabforge export-area <gameRoot> <block> <radius> <out>  Export a map area as one .glb
crabforge info <archive.rpf>                      Show an RPF9 header
crabforge ttpf list <store.ttpf>                  List textures in a store
crabforge ttpf dump <store.ttpf> <out> [format]   Decode every texture to PNG
crabforge ttpf dump-all <gameRoot> <out>          Decode every store of the game
crabforge shaders <shaders.rpf> [n] [--hlsl]      Shader cache summary or one shader's disassembly
crabforge materials <gameRoot> <model>            Shader parameters and textures of a model
crabforge version                                 Show the CrabForge version
crabforge update [--check]                        Install the latest release, or only check for one
```

## Local files and privacy

CrabForge opens archives read-only and never modifies original files. It keeps its own data in `~/.local/share/CrabForge/` on Linux (or `$XDG_DATA_HOME/CrabForge/`) and `%LOCALAPPDATA%\CrabForge\` on Windows. A file it has not written yet is read from the old `RageForge` folder, so existing data keeps working:

- `index/`: cached scan metadata, one file per archive
- `favorites.json`, `notes.json`, `labels.json`, `colors.json`: favorites, notes, labels and colors you created
- `keybindings.json`, presets and other UI preferences
- `thumbs/`: the thumbnail cache
- `crash.log`: on Windows, where the GUI has no console, the error that stopped it

The update check asks the GitHub API for the release list; nothing else leaves your machine.

## Build from source

You need the Goose compiler built with its graphics packages at the commit CrabForge is developed against (`96bc6e2`), a C compiler, CMake and Python 3. On Linux, SDL also needs the X11 or Wayland development packages and the Opus library.

```
git clone https://github.com/aardappel/goose
cd goose && git checkout 96bc6e2
cmake -B build -DCMAKE_BUILD_TYPE=Release -DGOOSE_BUILTIN_LIBS=gfx
cmake --build build --config Release
```

Then, with `goose` on your `PATH`, in a clone of this branch (`git clone -b goose-port https://github.com/vermingov/CrabForge.git`):

```
goose build crabforge_gui.goose -o crabforge_gui
goose build crabforge.goose -o crabforge
goose crabforge_tests.goose                    # the test suite, run in-process
goose build crabforge_gui_tests.goose -o t && ./t   # the GUI tests (they use threads)
bash cli/test_cli.sh                           # the CLI end to end on a synthetic game
```

`docs/PORTING.md` describes the code layout, the conventions and the Goose traps met during the port.

## Credits

CrabForge is the work of several people, in this order:

- **[nullbrik](https://github.com/nullbrik)**, [nullbrik/RageForge](https://github.com/nullbrik/RageForge) (`v0.7.271126`): the original RageForge. RPF9 carving and TTPF decoding, the 3D World streaming viewer, the 3D Peds assembler, Xbox BCPack BC1 support, the RDNA2 shader disassembler, the unit test suite and the update check.
- **[zsy-miao](https://github.com/zsy-miao)**, [zsy-miao/RageForge](https://github.com/zsy-miao/RageForge) (`v0.4.1`): the restored export and extraction layer. PNG writer, glTF (`.glb`) export, scene export, WAV writing, raw and batch texture export, and the CLI export commands.
- **[SKBwastaken](https://github.com/SKBwastaken)** and **[akitm](https://github.com/akitm)**, [SKBwastaken/CrabForge](https://github.com/SKBwastaken/CrabForge) (formerly Crab-Port/CrabForge and SKBwastaken/RageForge), up to `v0.11.0`: CrabForge itself. The in-app Bink 2 player and video export, volume and mute, viewer navigation, image zoom, Peds export, favorites and archive notes, the gallery, presets and tag packs, the Audio, Radio and Models tabs, the radio simulator, the 3D preview sidebar, the updater, and the CrabForge name and crab icon.
- **[Dvckie](https://github.com/Dvckie)**: the idea for the gallery view.
- **[vermingov](https://github.com/vermingov)**: the Goose edition, `1.0.0` onwards.

Built with:

- **[Goose](https://github.com/aardappel/goose)** by Wouter van Oortmerssen: the language and compiler, and its `gfx`, `ui` and `audio` packages.
- **[SDL](https://www.libsdl.org/)** (Sam Lantinga and contributors): windows, input, GPU, audio and file dialogs.
- **[Nuklear](https://github.com/Immediate-Mode-UI/Nuklear)** (Micha Mettke and contributors), with Sean Barrett's **stb** libraries: the widgets.
- **[Opus](https://opus-codec.org/)** (Xiph.Org Foundation and contributors): AWC audio decoding.
- **[BCnEncoder.NET](https://github.com/Nominom/BCnEncoder.NET)** by Nomi Lakkala: the BC1 to BC7 and BC6H decoders are ported from it.
- **[silicon-rans](https://github.com/microsoft/silicon-rans)** (Microsoft): the BCPack rANS model tables.
- **[bcpack-rs](https://github.com/Ahmet-Dedeler/bcpack-rs)** by Ahmet Dedeler: the clean-room BCPack BC7 block rebuild and its tables.
- **[Inter](https://rsms.me/inter/)** (The Inter Project Authors), **[JetBrains Mono](https://www.jetbrains.com/lp/mono/)** (JetBrains) and **[Lucide](https://lucide.dev/)** icons: the fonts and glyphs.

Used when installed, never bundled: RAD Video Tools (Epic Games Tools) for Bink playback, FFmpeg for video encoding, and Wine to run RAD Video Tools on Linux. Licence texts are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the C# edition's own dependencies are credited on the `legacy` branch.

## License

CrabForge is licensed under the [GNU Lesser General Public License v3.0](LICENSE) (`LGPL-3.0-only`). The LGPL supplements the [GNU GPL v3.0](COPYING), included as required. Third-party notices are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This project is independent and is not affiliated with or endorsed by Rockstar Games, Take-Two Interactive, or Epic Games.
