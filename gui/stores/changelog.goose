// ChangelogStore: the release notes the Changelog dialog lists, and
// lastversion.txt, which decides whether it opens after an update.

import std;
import gui.stores.textmap;
namespace stores;

struct Release { version: const u8[:], date: const u8[:], title: const u8[:], first: i64, count: i64 }

let RELEASES = [
    Release { version: "v1.3.0", date: "Current Release", title: "Load Entire Map: Every Block, Interior & Prop", first: 0, count: 3 },
    Release { version: "v1.2.0", date: "Previous Release", title: "Faster Worlds, Textures & Drawing; Model and LOD Fixes", first: 3, count: 11 },
    Release { version: "v1.1.0", date: "Previous Release", title: "Models Tab, 3D Preview Sidebar, First-Person Camera & Live Radio", first: 14, count: 10 },
    Release { version: "v1.0.2", date: "Previous Release", title: "The C# Look, Keyboard Navigation & Crash Fixes", first: 24, count: 6 },
    Release { version: "v1.0.1", date: "Previous Release", title: "Linux Opus Fix & Complete Updates", first: 30, count: 2 },
    Release { version: "v1.0.0", date: "Previous Release", title: "Goose Edition: Linux & Windows, Faster Indexing", first: 32, count: 6 },
    Release { version: "v0.9.1", date: "Previous Release", title: "Audio Switching Stability & Radio Tab Polish", first: 38, count: 3 },
    Release { version: "v0.9.0", date: "Previous Release", title: "CrabForge Rebrand, Standalone Audio & Radio Tabs", first: 41, count: 4 },
    Release { version: "v0.8.3.5", date: "Previous Release", title: "Find in List, Reveal in Archive, Rename Hotkey & Audio Fix", first: 45, count: 4 },
    Release { version: "v0.8.3.4", date: "Previous Release", title: "Presets, Tag Packs, 3D Mesh Filter & Audio Auto-Start", first: 49, count: 5 },
    Release { version: "v0.8.3.3", date: "Previous Release", title: "Silent Updater & Update Check Cooldown", first: 54, count: 2 },
    Release { version: "v0.8.3.2", date: "Previous Release", title: "Audio Waveform, Batch Rename & Color Tags", first: 56, count: 3 },
    Release { version: "v0.8.3.1", date: "Previous Release", title: "Two-Step Updater & Explorer Polish", first: 59, count: 3 },
    Release { version: "v0.8.3", date: "Previous Release", title: "Visual Gallery Browser, Datamining Tools & Disk Cache", first: 62, count: 5 },
    Release { version: "v0.8.2", date: "Previous Release", title: "Virtualized Gallery, #td Thumbnails & Extension Filter Chips", first: 67, count: 4 },
    Release { version: "v0.8.1", date: "Previous Release", title: "Gallery Mode, Explorer Polish & Inline Audio/Video Preview", first: 71, count: 3 },
    Release { version: "v0.8.0", date: "Previous Release", title: "3D World Streaming, Ped Assembly & Favorites Manager", first: 74, count: 3 },
];

// Each release's highlights are HIGHLIGHTS[first..first + count].
let HIGHLIGHTS = [
    "World: Load entire map streams the whole map with nothing left out: every map block, every interior in its place, and every prop, including those of very large map blocks that Load world only showed as LOD models.",
    "Load entire map shows full detail 2.5x as far (small props to about 300 m, buildings to about 750 m), held to a geometry budget of up to a quarter of your RAM that shrinks by itself when the GPU runs out of memory.",
    "After Load entire map, picking an interior in the list drops you into it with the world streaming around it.",
    "Faster World streaming: up to 4 background workers keep the models they loaded within a memory budget scaled to your RAM; after a camera jump the view settles about twice as fast.",
    "No more long hitches while flying: chunks reach the GPU in pieces over several frames.",
    "Textures go to the GPU compressed (BC1, BC3, BC7) with their own mips: 2048 px textures upload about 7x faster and use far less GPU memory; Gfx10 detiling and BC decoding are faster too.",
    "3D views draw a frame with about a third of the CPU time and 25-40% less GPU time, and a view that isn't moving is not redrawn.",
    "An idle CrabForge window no longer redraws 60 times a second, and the What's New dialog no longer uses most of a CPU core.",
    "World, Models and Peds open faster on large games; Models search and sort are up to 20x faster.",
    "Fixed spiky triangles on big fragments (e.g. cretacean_hi): the meshlet counts are 32-bit.",
    "Fixed low-detail stand-ins showing inside full-detail buildings: a building and its LOD stand-ins now swap together, and map block previews show only the finest level.",
    "Fixed materials borrowing a dirt or wear texture as base colour when the real diffuse can't be used.",
    "Fixed texture chunks past 4 GiB in large .ttpf stores being read from the wrong place.",
    "New CLI diagnostics: crabforge meshes <root> <model> and crabforge entities <root> <block> <radius>.",
    "Models tab (Ctrl+4): props, vehicles, weapons, characters, animals, clothing, air & sea and other models by category, with search, sort and batch .glb export. Audio, Radio and Favorites move to Ctrl+5, Ctrl+6 and Ctrl+7.",
    "3D Model Preview Sidebar beside the Explorer, Models and Favorites: orbit, pan and zoom, Rotate / Wire / Textures / Reset, Lock Cam, layer switcher, mesh and material stats, favorite star, Open in Viewer and .glb export. Map placements and interiors load as 3D scenes with Time-of-Day and Water.",
    "First-Person fly camera (F) in World, the viewer and the sidebar: click to hold the mouse, WASD, Space up, Ctrl down, Shift faster, the wheel steps the speed (now up to 32x), Esc leaves it.",
    "3D views: Blender-style cavity shading and a 3-point studio light rig; Auto-Rotate pauses while you move the camera and eases back 1.5 s later.",
    "Live Radio Mode: one 60-minute broadcast clock for every station, zapping with < Prev / Skip / Next > or another station, optional tuning static, shared ads & news, a track progress bar, and 15 / 30 / 60 minute WAV mix export.",
    "Xbox BCPack BC7 textures decode, and a model whose base colour texture is missing or undecodable falls back to the shader's next colour texture.",
    "Export All from an archive: every audio bank as WAV or every texture as PNG, from the Explorer tree, its new Export All (Archive) button, and the Audio tab.",
    "Resizable Windows Explorer style columns in every list (drag, double-click to fit, right-click to size or hide), and a resizable 360 px preview pane.",
    "New crab logo and splash screen; the Explorer tree is 260 px wide and its audio lists show up to 200,000 rows.",
    "Updates now come from the vermingov/CrabForge releases.",
    "The GUI looks like the C# CrabForge: its colours, spacing, fonts and menus, with Segoe icons on Windows and the Windows accent colour where the C# uses it.",
    "Keyboard navigation works as in the C#: WASD and arrow keys in lists, trees and viewers, Enter and Escape in dialogs, and the tab shortcuts.",
    "Clicks register on the first frame and stay with the window on top, so quick clicks no longer go through a menu or dialog to the list behind it.",
    "Lists sort as in the C# (underscores after letters), and View > Custom Tags has the C#'s submenu.",
    "Fixed crashes: World on Windows, double-clicking a folder in the Explorer, closing the presets dialog, and Radio when its station scan finishes late.",
    "Every 3D view has a speed control, and the viewer's stepping keys no longer move the camera.",
    "On Linux the GUI loads the Opus library by its runtime name (libopus.so.0), so it starts with only libopus0 or opus installed, without the development package.",
    "Updates also install the release's licenses folder, as the C# updater copied every folder.",
    "Rewritten in Goose: one native program for Linux and Windows. Indexes, favorites, labels, colors, presets and settings carry over from the C# edition, and both editions read each other's index caches.",
    "Faster indexing: scanning and naming use every core, and a new zlib decoder outruns system zlib on game data. Loading the index, looking up names and searching are several times faster than in 0.9.1, with less memory.",
    "The model lookup and character library are saved beside the index, so World and Peds open without rebuilding them.",
    "Index > Cancel Indexing stops after the archive being scanned; finished archives stay cached and the next Build / Update Index picks up from there.",
    "Updates install in place from the goose-v releases on GitHub (Settings > Install Update, or crabforge update); a git checkout pulls and rebuilds instead.",
    "On Linux: the system's file pickers, Bink 2 playback through Wine, and a desktop entry with the crab icon.",
    "Fixed crashes and UI-thread hangs when rapidly switching audio archives by serializing WinMM playback/teardown on a dedicated background worker, removing cross-thread waveOutGetPosition calls, and making Opus decoding cancellable.",
    "Optimized waveform peak/RMS calculation for instant rendering on long tracks.",
    "Replaced the Radio station sort dropdown with clickable column header sorting (#, Title, Artist, Kind, Duration, Size, Archive) and removed the redundant bottom Radio player bar.",
    "Rebranded to CrabForge while keeping existing local indexes, favorites, labels, colors, presets, and auto-updates fully compatible.",
    "Added standalone Audio tab (Ctrl+4) with fast AWC header inspection, automatic grouping (Music & Long Streams, Multichannel/Stems, Engines & Granular, Dialogue & Voice, SFX Banks), persistent header cache, and shared waveform preview.",
    "Added standalone Radio tab (Ctrl+5) with dynamic station registry parsing, playable Music Banks & Mixes, All Songs view with real song titles & durations, persistent song scan cache, optional user-supplied radio catalog support, sequential Play Station player, and ordered WAV export.",
    "Updated Favorites tab shortcut to Ctrl+6; all custom labels, colors, presets, and R/F2 rename hotkeys stay synced across Explorer, Audio, Radio, and Favorites.",
    "Added non-filtering Find in List (Ctrl+G, F3 / Shift+F3) to jump directly between matching files while keeping all surrounding archive rows visible.",
    "Added Reveal in Archive (right-click menu & Edit menu) to jump from any search/filtered result to its exact place inside the unfiltered archive.",
    "Added R hotkey for quick single and batch renaming (F2 continues to work as well).",
    "Fixed intermittent audio auto-play stops when stepping up/down tracks inside an archive.",
    "Added Rename & Color Presets with configurable keybinds (Settings > Rename & Color Presets..., Edit > Apply Preset, and right-click menu) with instant in-place updates.",
    "Made custom rename numbering globally consistent across all archives: repeated names automatically continue from the highest existing (N).",
    "Added portable Tag Pack export/import (Tools > Export/Import Labels & Colors...) and global/per-category tag visibility toggles (View > Custom Tags).",
    "Added 3D Viewer Sub-Mesh filter panel (Meshes toggle) to show/hide individual sub-meshes and cycle through texture slots.",
    "Added Audio Auto-Start checkbox next to Auto-Play to automatically play audio archives on selection, plus automatic RAD Video Tools (Bink 2) detection with setup/download links.",
    "Check for Updates now immediately scans fresh release info and enforces a 15-second cooldown while scanning/waiting.",
    "Applying a staged update now runs completely silently without opening a visible Command Prompt window before restarting the app.",
    "Added interactive audio waveform display (peak + RMS envelope with live playhead and click/drag scrubbing) in both the Explorer preview pane and standalone Audio Viewer.",
    "Added batch rename for multi-selected items (Shift+Click / Ctrl+Click, F2 or Rename...) with automatic (1), (2), (3) numbering.",
    "Added persistent color tagging for single or multiple items via Edit > Set Color and the right-click menu in both List and Gallery views.",
    "Update checks now run 3 seconds after startup with a clean top-bar Update pill visible across all tabs.",
    "Split updating into two explicit steps: Download/Prepare first, then Apply & Restart only when you click it.",
    "Removed the duplicate Favorites node from the left Files tree (Favorites remains available in the top tab bar).",
    "Added visual Gallery / List browser with virtualized rows, size slider, and alpha checkerboard (credit @dvckie for the gallery idea).",
    "Added lazy thumbnails (#td, .ttpf, .png) with persistent 256 MB thumbnail disk cache (Tools > Clear Thumbnail Cache) and parallel .ttpf loading.",
    "Unified left Files tree hierarchy (.rpf + .ttpf) with Expand / Collapse buttons, live tree filter, and visual file-extension filter chips.",
    "Added Image Viewer RGBA channel toggles (R/G/B/A + Reset), Hex/ASCII binary inspector, Tools > Load Hash Names..., and Edit > Batch Export Converted....",
    "Added Set radvideo64.exe... picker, fixed WASD / arrow navigation in #td / audio viewers, cohesive UI pass, new crab app icon, and post-update Changelog.",
    "Virtualized row-chunked Gallery view eliminates UI freezes on folders and texture stores with thousands of items.",
    "Added lazy thumbnail decoding for Texture Dictionary (#td) entries directly in Gallery view.",
    "Added visual file-extension filter chips below the toolbar to filter folders and categories by type.",
    "Added post-update Changelog popup and Settings > Changelog menu entry.",
    "Added Gallery / List view toggle with adjustable tile size and transparency checkerboard.",
    "Added customizable column visibility, column resizing, and tree filtering in Explorer.",
    "Improved inline Audio & Bink 2 Video preview pane with scrubbing, volume persistence, and keyboard navigation.",
    "Added interactive 3D World mode with streaming map blocks, interiors, time-of-day presets, and water toggle.",
    "Added Peds mode to inspect assembled characters and animals in 3D and export them as .glb.",
    "Added Favorites manager with custom labels, folder notes, and fast search.",
];

struct Version4 { a: i64, b: i64, c: i64, d: i64 }

// System.Version.TryParse: two to four dot-separated non-negative numbers;
// missing parts are -1 as in .NET, which Normalize turns to 0.
fn parse_version(text: const u8[:]) -> Version4, bool {
    var v = Version4 { a: 0, b: 0, c: -1, d: -1 };
    let parts = split(trim(text), '.');
    if parts.len < 2 || parts.len > 4 { return v, false; }
    for p, i in parts {
        let n, ok = parse_int(p);
        if !ok || n < 0 { return v, false; }
        match i { 0 => { v.a = n; }, 1 => { v.b = n; }, 2 => { v.c = n; }, _ => { v.d = n; } }
    }
    return v, true;
}

fn normalized(v: Version4) -> Version4 { Version4 { a: v.a, b: v.b, c: max(0, v.c), d: max(0, v.d) } }

fn version_greater(x: Version4, y: Version4) -> bool {
    if x.a != y.a { return x.a > y.a; }
    if x.b != y.b { return x.b > y.b; }
    if x.c != y.c { return x.c > y.c; }
    return x.d > y.d;
}

// ShouldShowAfterUpdate: a development build (0.0.0) never shows it.
fn changelog_due(current: Version4) -> bool {
    if current.a == 0 && current.b == 0 && current.c <= 0 { return false; }
    var text: u8[>..] = [];
    if !load_file("lastversion.txt", text) { return true; }
    let last, ok = parse_version(text);
    if !ok { return true; }
    return version_greater(normalized(current), normalized(last));
}

fn mark_changelog_seen(current: Version4) {
    let n = normalized(current);
    save_file("lastversion.txt", str(n.a, ".", n.b, ".", n.c, ".", n.d));
}
