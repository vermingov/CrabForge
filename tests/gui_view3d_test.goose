// The 3D views' First Person and auto-rotate through the whole GUI,
// headless, on the World page with nothing loaded: F over the focused view
// turns First Person on and holds the mouse, Escape lets go of it, a click
// holds it again, the page's pill turns First Person off, and a page that
// is no longer drawn lets go of the mouse. Auto-rotate goes on through a
// focus loss (Alt-Tab) and pauses while a movement key is held.

import std;
import vec;
import os;
import gfx;
import ui;
import gui.theme;
import gui.app;
import gui.render.gpu;
import gui.render.view;
import gui.render.spin;
import tests.check;
namespace gui_view3d_test;

let W = 1400;
let H = 860;

fn frame(s: app::State&, ctx: ui::Context) {
    gfx::frame();
    app::input(ctx);
    app::frame(s, ctx);
    gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
    gfx::end_pass();
    ui::render(ctx);
}

fn frames(s: app::State&, ctx: ui::Context, n: i64) { for i in n { frame(s, ctx); sleep_ms(5); } }

fn tap(s: app::State&, ctx: ui::Context, key: const u8[:]) {
    gfx::inject_key(key, true);
    frame(s, ctx);
    gfx::inject_key(key, false);
    frames(s, ctx, 2);
}

fn click(s: app::State&, ctx: ui::Context, p: float2) {
    gfx::inject_mouse(p.x, p.y, 0, false);
    frame(s, ctx);
    gfx::inject_mouse(p.x, p.y, gfx::MOUSE_LEFT, true);
    frame(s, ctx);
    gfx::inject_mouse(p.x, p.y, gfx::MOUSE_LEFT, false);
    frames(s, ctx, 2);
}

fn first_person(s: app::State&, ctx: ui::Context) {
    let v .= render::views[render::VIEW_WORLD];
    let pill = v.pointer.keep_out;
    check::that(pill.w > 0.0 && pill.h > 0.0, "World draws its First Person pill over the view");
    let scale = ui::scale(ctx);
    let in_view = float2 { (pill.x - 80.0) * scale, (pill.y + 160.0) * scale };
    click(s, ctx, in_view);
    check::that(v.pointer.focused && !v.cam.first_person, "a click gives the World view the keys");
    tap(s, ctx, "F");
    check::that(v.cam.first_person, "F: First Person");
    check::that(gfx::mouse_relative(), "and the view holds the mouse");
    tap(s, ctx, "Escape");
    check::that(!gfx::mouse_relative() && v.cam.first_person, "Escape lets go of the mouse, First Person stays");
    click(s, ctx, in_view);
    check::that(gfx::mouse_relative(), "a click holds it again");
    let eye = v.cam.fp_pos;
    gfx::inject_key("Space", true);
    frames(s, ctx, 6);
    gfx::inject_key("Space", false);
    frame(s, ctx);
    check::that(v.cam.fp_pos.y > eye.y, "Space flies the eye up");
    tap(s, ctx, "Escape");
    click(s, ctx, float2 { (pill.x + pill.w * 0.5) * scale, (pill.y + pill.h * 0.5) * scale });
    check::that(!v.cam.first_person && !gfx::mouse_relative(), "the pill turns First Person off");
    click(s, ctx, float2 { (pill.x + pill.w * 0.5) * scale, (pill.y + pill.h * 0.5) * scale });
    check::that(v.cam.first_person && v.pointer.focused && !gfx::mouse_relative(),
                "and on again, with the keys but not yet the mouse");
    click(s, ctx, in_view);
    check::that(gfx::mouse_relative(), "a click in the view holds the mouse");
    s.mode = 0;
    frames(s, ctx, 2);
    check::that(!gfx::mouse_relative(), "another page lets go of the mouse");
    s.mode = 1;
    frames(s, ctx, 2);
    render::set_first_person(v, false);
    frame(s, ctx);
}

fn auto_rotate(s: app::State&, ctx: ui::Context) {
    let v .= render::views[render::VIEW_WORLD];
    render::set_auto_rotate(v, true);
    check::that(render::auto_rotate(v), "auto-rotate on");
    // Past the ease in, so each frame's turn is large enough to see.
    v.spin.resume_at = gfx::time() - 10.0;
    frames(s, ctx, 2);
    let yaw = v.cam.yaw;
    gfx::inject_focus(false);
    frames(s, ctx, 3);
    gfx::inject_focus(true);
    frames(s, ctx, 3);
    check::that(v.cam.yaw > yaw, "a focus loss does not pause auto-rotate");
    v.pointer.focused = true;
    gfx::inject_key("Z", true);
    frame(s, ctx);
    let held = v.cam.yaw;
    frames(s, ctx, 4);
    check::that(v.cam.yaw == held, "a held movement key pauses it");
    gfx::inject_key("Z", false);
    frames(s, ctx, 2);
    check::that(v.cam.yaw == held, "and it stays paused just after");
    render::set_auto_rotate(v, false);
    v.pointer.focused = false;
}

fn run() {
    guard gfx::open_headless(W, H) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    theme::fonts = theme::load_fonts(1.0);
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    var s = app::State { started: true, mode: 1, .. };
    frames(s, ctx, 3);
    first_person(s, ctx);
    auto_rotate(s, ctx);
}

fn ::test_gui_view3d() { gui_view3d_test::run(); }
