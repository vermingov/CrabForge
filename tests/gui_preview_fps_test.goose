// First Person in the 3D Model Preview Sidebar (C# 0.11.0), through the
// whole GUI headless on gui_models_test's synthetic game: with the sidebar
// open beside the Explorer, F turns First Person on from the list and gives
// the view the keys; then W, S, A, D and the arrows fly instead of stepping
// files, Space and Ctrl fly up and down, a preset's key applies no preset,
// Ctrl+4 switches no tab, and Escape leaves First Person. Out of it the
// Explorer's W/S step files again, as the C#'s window handler did.

import std;
import vec;
import os;
import gfx;
import ui;
import gui.theme;
import gui.app;
import gui.audio.player;
import gui.explorer.state;
import gui.explorer.rows;
import gui.render.gpu;
import gui.preview.sidebar;
import gui.stores.presets;
import gui.stores.favorites;
import gui.stores.settings_stores;
import gui.viewer.viewer;
import tests.check;
import tests.gui_models_test;
namespace gui_preview_fps_test;

fn hold(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key(key, true);
    for i in 6 { gui_models_test::frame(s, ctx); sleep_ms(10); }
    gfx::inject_key(key, false);
    gui_models_test::frames(s, ctx, 2);
}

fn tap(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key(key, true);
    gui_models_test::frame(s, ctx);
    gfx::inject_key(key, false);
    gui_models_test::frames(s, ctx, 2);
}

fn label_of(ref: i64) -> const u8[:] {
    var key: u8[>..] = [];
    explorer::row_key(key, explorer::Row { kind: explorer::RK_ENTRY, ref: ref });
    return stores::label_of(key);
}

fn flying(s: app::State&, ctx: ui::Context) {
    gui_models_test::ctrl_key(s, ctx, "1");
    guard gui_models_test::show_category(s, ctx, "Props") else { return; }
    gui_models_test::select_entry(s, ctx, gui_models_test::E_PROP_SMALL);
    gui_models_test::loaded(s, ctx);
    check::that(preview::open && preview::row == gui_models_test::E_PROP_SMALL, "the sidebar shows the small prop");
    let v .= render::views[render::VIEW_PREVIEW];
    check::that(!v.pointer.focused, "the list has the keys, not the view");

    hold(s, ctx, "S");
    check::eq(preview::row, gui_models_test::E_PROP_TOWER, "out of First Person, S steps the Explorer's file");
    hold(s, ctx, "W");
    check::eq(preview::row, gui_models_test::E_PROP_SMALL, "and W steps back");

    tap(s, ctx, "F");
    check::that(v.cam.first_person && v.pointer.focused, "F from the list: First Person, the view has the keys");
    let eye = v.cam.fp_pos;
    hold(s, ctx, "W");
    hold(s, ctx, "S");
    hold(s, ctx, "A");
    hold(s, ctx, "D");
    hold(s, ctx, "Down");
    hold(s, ctx, "Right");
    check::eq(preview::row, gui_models_test::E_PROP_SMALL, "W, S, A, D and the arrows keep the file in First Person");
    check::that(v.cam.fp_pos != eye, "and they fly the eye");
    let y = v.cam.fp_pos.y;
    hold(s, ctx, "Space");
    check::that(v.cam.fp_pos.y > y, "Space flies up");
    let up = v.cam.fp_pos.y;
    hold(s, ctx, "Left Ctrl");
    check::that(v.cam.fp_pos.y < up, "Ctrl flies down");

    stores::presets.clear();
    stores::presets.push(stores::preset("fps-test", "Mark", "Marked", "", "Space"));
    hold(s, ctx, "Space");
    check::that(label_of(gui_models_test::E_PROP_SMALL).len == 0, "Space flies rather than applying its preset");
    gui_models_test::ctrl_key(s, ctx, "4");
    check::eq(s.mode, app::MODE_EXPLORER, "Ctrl+4 switches no tab while flying");

    tap(s, ctx, "Escape");
    check::that(!v.cam.first_person && preview::open, "Escape leaves First Person, the sidebar stays");
    tap(s, ctx, "Space");
    check::that(label_of(gui_models_test::E_PROP_SMALL).len > 0, "out of it, Space applies the preset again");
    stores::presets.clear();
    tap(s, ctx, "F");
    tap(s, ctx, "F");
    check::that(!v.cam.first_person, "F twice: back to the orbit");
}

fn run() {
    let root = check::tmp("crabforge_preview_fps_game");
    make_dir(root);
    guard gfx::open_headless(gui_models_test::W, gui_models_test::H) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    theme::fonts = theme::load_fonts(1.0);
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    audioplay::use_offline();
    var s = app::State { started: true, .. };
    gui_models_test::synthetic_game(root);
    stores::reset_bindings();
    gui_models_test::frames(s, ctx, 3);
    flying(s, ctx);
    viewer::shutdown();
    preview::close();
}

fn ::test_gui_preview_fps() { gui_preview_fps_test::run(); }
