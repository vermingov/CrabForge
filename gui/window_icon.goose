// The CrabForge logo as the window and taskbar icon, and the app id that
// desktops match to packaging/linux/io.github.crabport.CrabForge.desktop.

import std;
import core.update.updater;
namespace window_icon;

extern fn cf_set_app_metadata(name: const u8&, version: const u8&, id: const u8&) -> i32;
extern fn cf_set_window_icon(rgba: const u8&, w: i32, h: i32) -> i32;

let APP_ID = "io.github.crabport.CrabForge";
// packaging/linux/crabforge.png (the C#'s rageforge-256.png) scaled to 128 x 128 RGBA8.
let ICON = embed_file("icon_128.rgba");

// Call before gfx::open.
fn set_app_metadata() {
    let name = "CrabForge\0";
    let version = str(update::VERSION, "\0");
    let id = str(APP_ID, "\0");
    cf_set_app_metadata(name[0], version[0], id[0]);
}

// Call after gfx::open.
fn apply() {
    if ICON.len == 128 * 128 * 4 { cf_set_window_icon(ICON[0], 128, 128); }
}
