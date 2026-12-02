// What keeps an idle GUI cheap, through the whole GUI headless: a frame
// that looks as the last one is left undrawn once the window has been still
// LINGER seconds, while input, a changed picture, a 3D view turning by
// itself and work under way keep it drawing; and text wrapping by bisection
// breaks every line where measuring each prefix did (the What's New dialog
// wraps its notes every frame).

import std;
import gfx;
import ui;
import gui.theme;
import gui.dialogs.common;
import gui.stores.changelog;
import gui.app;
import gui.game;
import gui.pacing;
import gui.audio.player;
import gui.audio.meta_cache;
import gui.update_ui;
import gui.radio.sim;
import gui.radio.model;
import gui.render.gpu;
import gui.render.spin;
import tests.check;
namespace gui_pacing_test;

// dialogs::wrap as it was: every prefix measured until one is too wide.
fn wrap_by_prefixes(f: ui::Font, t: const u8[:], w: f32) -> i64[>..] {
    var ends: i64[>..] = [];
    var start = 0;
    while start <= t.len {
        var nl = start;
        while nl < t.len && t[nl] != '\n' { nl++; }
        var at = start;
        loop {
            var end = nl;
            if ui::text_width(f, t[at..nl]) > w {
                var last_space = -1;
                var i = at;
                while i < nl {
                    var j = i + 1;
                    while j < nl && (t[j] & 0xc0) == 0x80 { j++; }
                    if ui::text_width(f, t[at..j]) > w { break; }
                    if t[i] == ' ' { last_space = j; }
                    i = j;
                }
                end = if last_space > at { last_space } else { max(i, at + 1) };
            }
            ends.push(end);
            at = end;
            while at < nl && t[at] == ' ' { at++; }
            if at >= nl { break; }
        }
        start = nl + 1;
    }
    return ends;
}

// How many widths `t` wraps differently at; its lines are counted.
fn wrap_differs(t: const u8[:], lines: i64&) -> i64 {
    let f = theme::fonts.text;
    var differ = 0;
    let widths: f32[7] = [1.0, 30.0, 97.5, 180.0, 333.0, 480.0, 2000.0];
    for w in widths {
        let a = dialogs::wrap(f, t, w);
        let b = wrap_by_prefixes(f, t, w);
        lines += b.len;
        if a.len != b.len { differ++; continue; }
        for e, i in a { if e != b[i] { differ++; break; } }
    }
    return differ;
}

fn wrap_matches() {
    let more = ["averyveryverylongwordthatnolinecanhold and then some words",
                "Ærø, Ødegård and Ålborg: æøå ÆØÅ — ünïcödé wraps by character\n\nafter a blank line",
                "  leading spaces, trailing spaces  \n", ""];
    var differ = 0;
    var lines = 0;
    for t in stores::HIGHLIGHTS { differ += wrap_differs(t, lines); }
    for t in more { differ += wrap_differs(t, lines); }
    check::that(lines > 1000, str("wrap is compared on many lines: ", lines));
    check::eq(differ, 0, "wrapping by bisection breaks every line where measuring each prefix did");
}

// One GUI frame as crabforge_gui.goose runs it, with its polls; whether
// the pacer draws it at `now`.
fn frame(s: app::State&, ctx: ui::Context, p: pacing::Pacer&, now: f64) -> bool {
    gfx::frame();
    app::input(ctx);
    update_ui::poll();
    app::frame(s, ctx);
    audioplay::poll();
    radiosim::poll();
    let draw = pacing::wants_draw(p, ctx, now, pacing::busy_reason(s, gfx::time()));
    if draw {
        gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
        gfx::end_pass();
        ui::render(ctx);
    }
    return draw;
}

// A check that the window rests, saying what kept it drawing if it did not.
fn rests(drawn: bool, p: pacing::Pacer, what: const u8[:]) { check::that(!drawn, str(what, " (kept drawing by: ", p.reason, ")")); }

fn pacing_frames() {
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    var s = app::State { started: true, .. };
    var p = pacing::Pacer {};
    // Work earlier tests started (a decode, a store scan, an update check)
    // finishes first, as it would in the GUI: up to about five seconds.
    for i in 250 {
        if pacing::busy_reason(s, gfx::time()).len == 0 { break; }
        frame(s, ctx, p, 0.0);
        sleep_ms(20);
    }
    let left = pacing::busy_reason(s, gfx::time());
    check::that(left.len == 0, str("no work is left under way before the idle checks: ", left));
    let t = 1000.0;
    check::that(frame(s, ctx, p, t), "the first frame is drawn");
    for i in 3 { frame(s, ctx, p, t + 0.1); }
    check::that(frame(s, ctx, p, t + 0.5), "a still window is drawn for a while");
    let drew1 = frame(s, ctx, p, t + 0.5 + pacing::LINGER);
    rests(drew1, p, "and then left undrawn");
    let drew2 = frame(s, ctx, p, t + 9.0);
    rests(drew2, p, "for as long as nothing happens");

    gfx::inject_mouse(300.0, 300.0, 0, false);
    check::that(frame(s, ctx, p, t + 10.0), "the mouse moving draws it");
    check::that(frame(s, ctx, p, t + 10.5), "and the next frames too");
    let drew3 = frame(s, ctx, p, t + 12.0);
    rests(drew3, p, "until it is still again");

    s.mode = app::MODE_WORLD;
    check::that(frame(s, ctx, p, t + 20.0), "another page is drawn");
    for i in 5 { frame(s, ctx, p, t + 20.1); }
    let drew4 = frame(s, ctx, p, t + 23.0);
    rests(drew4, p, "the World page left alone is not");

    render::backlog = true;
    render::polled_frame = gfx::frame_count();
    check::that(pacing::uploading(), "meshes a view left waiting this frame count as work");
    render::polled_frame = gfx::frame_count() - 5;
    check::that(!pacing::uploading(), "a backlog no view polls any more does not");
    render::backlog = false;

    // A page's own work counts only while the page is shown: Radio scanning
    // songs (its results are taken on the Radio page), seen from another page.
    radio::loading_songs = true;
    s.mode = app::MODE_EXPLORER;
    check::that(!pacing::busy(s, gfx::time()), "a song scan the Radio page left running does not keep another page drawing");
    s.mode = app::MODE_RADIO;
    check::eq(pacing::busy_reason(s, gfx::time()), "radio::loading_songs", "on the Radio page it does");
    radio::loading_songs = false;
    s.mode = app::MODE_WORLD;

    // (audioplay::poll ends a "playing" with no voice, so indexing stands in for work here.)
    game::busy = true;
    check::that(frame(s, ctx, p, t + 30.0) && frame(s, ctx, p, t + 40.0), "an index being built keeps it drawing");
    game::busy = false;
    let drew5 = frame(s, ctx, p, t + 45.0);
    rests(drew5, p, "done, it rests again");

    // Auto-rotate turns the World view by itself: every frame is drawn, in
    // real time, as long as it is on.
    let v .= render::views[render::VIEW_WORLD];
    render::set_spin(v.spin, true, gfx::time());
    var drawn = 0;
    for i in 30 {
        if frame(s, ctx, p, gfx::time() + 100.0 + i) { drawn++; }
        sleep_ms(5);
    }
    check::eq(drawn, 30, "the World view auto-rotating draws every frame");
    render::set_spin(v.spin, false, gfx::time());
    s.mode = 0;
    frame(s, ctx, p, gfx::time() + 200.0);
}

fn ::test_gui_pacing() {
    guard gfx::open_headless(1400, 860) else { check::that(false, str("gfx opens headless: ", gfx::error())); return; }
    defer gfx::close();
    theme::fonts = theme::load_fonts(1.0);
    gui_pacing_test::wrap_matches();
    gui_pacing_test::pacing_frames();
}
