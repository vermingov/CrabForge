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
import gui.pacing;
import gui.audio.player;
import gui.audio.meta_cache;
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

// One GUI frame as crabforge_gui.goose runs it; whether the pacer draws it at `now`.
fn frame(s: app::State&, ctx: ui::Context, p: pacing::Pacer&, now: f64) -> bool {
    gfx::frame();
    app::input(ctx);
    app::frame(s, ctx);
    let draw = pacing::wants_draw(p, ctx, now, pacing::busy(s.started, gfx::time()));
    if draw {
        gfx::begin_screen(float4 { 0.1, 0.1, 0.1, 1.0 });
        gfx::end_pass();
        ui::render(ctx);
    }
    return draw;
}

fn pacing_frames() {
    let ctx = ui::create_context(theme::fonts.text);
    defer ui::destroy(ctx);
    theme::apply(ctx, true);
    var s = app::State { started: true, .. };
    var p = pacing::Pacer {};
    // gui_audio_test leaves its decode and scan marked as under way.
    let was_loading = audioplay::loading;
    let was_scanning = audioplay::scanning;
    audioplay::loading = false;
    audioplay::scanning = false;
    defer { audioplay::loading = was_loading; audioplay::scanning = was_scanning; }
    let t = 1000.0;
    check::that(frame(s, ctx, p, t), "the first frame is drawn");
    for i in 3 { frame(s, ctx, p, t + 0.1); }
    check::that(frame(s, ctx, p, t + 0.5), "a still window is drawn for a while");
    check::that(!frame(s, ctx, p, t + 0.5 + pacing::LINGER), "and then left undrawn");
    check::that(!frame(s, ctx, p, t + 9.0), "for as long as nothing happens");

    gfx::inject_mouse(300.0, 300.0, 0, false);
    check::that(frame(s, ctx, p, t + 10.0), "the mouse moving draws it");
    check::that(frame(s, ctx, p, t + 10.5), "and the next frames too");
    check::that(!frame(s, ctx, p, t + 12.0), "until it is still again");

    s.mode = app::MODE_WORLD;
    check::that(frame(s, ctx, p, t + 20.0), "another page is drawn");
    for i in 5 { frame(s, ctx, p, t + 20.1); }
    check::that(!frame(s, ctx, p, t + 23.0), "the World page left alone is not");

    render::backlog = true;
    render::polled_frame = gfx::frame_count();
    check::that(pacing::uploading(), "meshes a view left waiting this frame count as work");
    render::polled_frame = gfx::frame_count() - 5;
    check::that(!pacing::uploading(), "a backlog no view polls any more does not");
    render::backlog = false;

    audioplay::playing = true;
    check::that(frame(s, ctx, p, t + 30.0) && frame(s, ctx, p, t + 40.0), "playing audio keeps it drawing");
    audioplay::playing = false;
    check::that(!frame(s, ctx, p, t + 45.0), "stopped, it rests again");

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
