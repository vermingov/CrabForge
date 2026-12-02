// CrabForge, the GUI: goose build crabforge_gui.goose && ./crabforge_gui
// `-- --screenshot out.png --frames N` draws N frames and saves the last.

import std;
import vec;
import os;
import gfx;
import ui;
import gui.theme;
import gui.app;
import gui.game;
import gui.update_ui;
import gui.window_icon;
import gui.audio.player;
import gui.radio.sim;
import gui.viewer.viewer;
import gui.explorer.actions;
import gui.pages.world;
import gui.pacing;

fn main() {
    // [game folder] [--open name] [--world name] [--time hours]
    // [--frames N] [--screenshot out.png], in any order.
    var shot: u8[>..] = [];
    var folder: u8[>..] = [];
    var frames = -1;
    var open_name: u8[>..] = [];
    var world_name: u8[>..] = [];
    var hours = -1.0;
    let argv = args();
    var i = 1;
    while i < argv.len {
        let a = argv[i];
        if a == "--screenshot" && i + 1 < argv.len {
            shot.append(argv[i + 1]);
            i += 2;
        } else if (a == "--open" || a == "--world" || a == "--time") && i + 1 < argv.len {
            // The C#'s start-up arguments, applied once the index is loaded.
            if a == "--open" { open_name.append(argv[i + 1]); }
            if a == "--world" { world_name.append(argv[i + 1]); }
            if a == "--time" { let t, tok = parse_flt(argv[i + 1]); if tok { hours = clamp(t, 0.0, 23.99); } }
            i += 2;
        } else if a == "--frames" && i + 1 < argv.len {
            let n, ok = parse_int(argv[i + 1]);
            if ok { frames = n; }
            i += 2;
        } else {
            folder.clear();
            folder.append(a);
            i += 1;
        }
    }

    window_icon::set_app_metadata();
    guard gfx::open("CrabForge", 1400, 860, gfx::WINDOW_RESIZABLE | gfx::WAIT_WHEN_IDLE) else {
        write_stderr(str("gfx: ", gfx::error(), "\n"));
        exit(1);
    }
    defer gfx::close();
    window_icon::apply();
    let scale = max(1.0, gfx::display_scale());
    theme::fonts = theme::load_fonts(scale);
    let ctx = ui::create_context(theme::fonts.text);
    guard ctx.id != 0 else { write_stderr(str("ui: ", ui::error(), "\n")); exit(1); }
    defer ui::destroy(ctx);
    ui::set_scale(ctx, scale);

    var s = app::State { .. };
    game::set_status("Ready");
    update_ui::startup();
    if folder.len > 0 { game::open_folder(folder); }
    var dark = !s.dark;
    var drawn = 0;
    var pacer = pacing::Pacer {};
    while gfx::frame() {
        if dark != s.dark { theme::apply(ctx, s.dark); dark = s.dark; }
        app::input(ctx);
        if update_ui::poll() { break; }
        if (open_name.len > 0 || world_name.len > 0 || hours >= 0.0) && game::ix.entries.len > 0 && !game::busy {
            if open_name.len > 0 { explorer::open_by_name(open_name); open_name.clear(); }
            if hours >= 0.0 { worldview::set_time_of_day(hours); hours = -1.0; }
            if world_name.len > 0 {
                if worldview::load_by_name(world_name) { s.mode = app::MODE_WORLD; }
                world_name.clear();
            }
        }
        app::frame(s, ctx);
        audioplay::poll();
        radiosim::poll();
        // A frame that looks as the last one is left undrawn once the window
        // has been still a while, and gfx then waits for input (gui/pacing).
        if pacing::wants_draw(pacer, ctx, gfx::time(), pacing::busy_reason(s.started, gfx::time())) || drawn + 1 == frames {
            let bg = theme::pal.surface;
            gfx::begin_screen(float4 { bg.r / 255.0, bg.g / 255.0, bg.b / 255.0, 1.0 });
            gfx::end_pass();
            ui::render(ctx);
        }
        drawn++;
        if s.quit || drawn == frames { break; }
    }
    if shot.len > 0 { gfx::screenshot(shot); }
    // Kills a playing Bink decoder and removes its temp folder (the C# viewer's Dispose).
    viewer::shutdown();
}
