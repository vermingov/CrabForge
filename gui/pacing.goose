// Whether the GUI's frame is worth drawing (crabforge_gui.goose's loop, with
// gfx::WAIT_WHEN_IDLE). A frame that would look as the last one is still
// drawn for LINGER seconds after anything changed, so timers that fire soon
// after input (search debounce, tooltips, a click's release frame) run on
// time; after that it is skipped, and gfx waits for input, up to a second,
// instead of drawing the same picture 60 times a second.
//
// What changes the picture with no input keeps it drawing:
// - anything the ui draws differently (fingerprint): progress bars, the
//   radio ticker, audio positions, status text, worker results shown;
// - a 3D view that drew (render::drew_frame): auto-rotate, flying, streaming;
// - busy(): work whose result arrives with no input, and textures updated in
//   place (video frames, thumbnails).
// Something else that changes later with no input shows up to a second late.

import std;
import vec;
import gfx;
import ui;
import gui.game;
import gui.app;
import gui.update_ui;
import gui.audio.player;
import gui.audio.meta_cache;
import gui.radio.sim;
import gui.radio.model;
import gui.pages.world;
import gui.pages.world_links;
import gui.pages.peds;
import gui.preview.sidebar;
import gui.viewer.view_video;
import gui.viewer.video_pane;
import gui.viewer.view_audio;
import gui.viewer.thumbs;
import gui.explorer.exporting;
import gui.explorer.textures;
import gui.render.gpu;
namespace pacing;

let LINGER: f64 = 1.5;          // longer than the 1 s ticks of clocks the ui shows

struct Pacer {
    fingerprint: u64 = 0,
    size: int2 = int2 { 0, 0 },
    active_at: f64 = -1e9,
    reason: u8[..96] = "",          // what last kept the window drawing
}

// What the ui drew this frame, as one number.
fn fingerprint(ctx: ui::Context) -> u64 {
    let cmds = ui::commands(ctx);
    let points = ui::command_points(ctx);
    let text = ui::command_text(ctx);
    return hash_combine(hash_combine(hash(bytes_of(cmds)), hash(bytes_of(points))), hash(text));
}

// A 3D view on screen turning by itself.
fn spinning(now: f64) -> bool {
    for v in render::views { if v.spin.on && now - v.last_frame < 0.5 { return true; } }
    return false;
}

// Whether a 3D view polled its uploads last frame: meshes and sharper
// textures a page left behind (its view no longer drawn) change nothing on
// screen until it is shown again, which takes input.
fn view_polling() -> bool { render::polled_frame >= gfx::frame_count() - 1 }

fn uploading() -> bool { render::backlog && view_polling() }

// The work under way whose results reach the screen with no input, or a
// picture updated in place, by name; "" for none. The World, Peds and Radio
// pages take their workers' results only while they are shown, so their
// work counts only then: coming back to the page is input.
fn busy_reason(s: const app::State&, now: f64) -> const u8[:] {
    let page = s.mode;
    if !s.started { return "start-up"; }
    if game::busy { return "game::busy (indexing)"; }
    if update_ui::checking { return "update_ui::checking"; }
    if update_ui::installing { return "update_ui::installing"; }
    if audioplay::loading { return "audioplay::loading"; }
    if audioplay::playing { return "audioplay::playing"; }
    if audioplay::scanning { return "audioplay::scanning"; }
    if audioplay::decode_due >= 0.0 { return "audioplay::decode_due"; }
    if radiosim::playing_station >= 0 { return "radiosim::playing_station"; }
    if radiosim::simulating { return "radiosim::simulating"; }
    if radiosim::exporting { return "radiosim::exporting"; }
    if radio::loading_songs && page == app::MODE_RADIO { return "radio::loading_songs"; }
    if worldview::loading.count > 0 && page == app::MODE_WORLD { return "worldview::loading (chunks)"; }
    if worldview::loading_place && page == app::MODE_WORLD { return "worldview::loading_place"; }
    if worldview::waiting_for_links && page == app::MODE_WORLD { return "worldview::waiting_for_links"; }
    if uploading() { return "render::backlog"; }
    if render::pool.detail_in_flight > 0 && view_polling() { return "render detail textures"; }
    if pedsview::loading && page == app::MODE_PEDS { return "pedsview::loading"; }
    if pedsview::pending >= 0 && page == app::MODE_PEDS { return "pedsview::pending"; }
    if preview::loading { return "preview::loading"; }
    if viewer::vp_loading { return "viewer::vp_loading"; }
    if viewer::video_playing { return "viewer::video_playing"; }
    if viewer::frame_busy { return "viewer::frame_busy"; }
    if viewer::vt_playing { return "viewer::vt_playing"; }
    if viewer::autoplay_at >= 0.0 { return "viewer::autoplay_at"; }
    if viewer::thumb_busy > 0 { return "viewer::thumb_busy"; }
    if viewer::thumb_pending.len > 0 { return "viewer::thumb_pending"; }
    if explorer::exporting { return "explorer::exporting"; }
    if explorer::tex_worker >= 0 { return "explorer::tex_worker"; }
    if spinning(now) { return "a 3D view auto-rotating"; }
    return "";
}

fn busy(s: const app::State&, now: f64) -> bool { busy_reason(s, now).len > 0 }

// Whether to draw the frame the ui just built: it differs from the last
// one, input came, a 3D view drew, the window changed, work is under way,
// or any of these happened in the last LINGER seconds. p.reason names what
// last kept it drawing.
fn wants_draw(p: Pacer&, ctx: ui::Context, now: f64, busy_why: const u8[:]) -> bool {
    let f = fingerprint(ctx);
    let size = gfx::screen_size();
    let events = gfx::events();
    var why: u8[>..] = [];
    if f != p.fingerprint { why.append("the ui drew something else"); }
    else if size != p.size { why.append("the window's size"); }
    else if events.len > 0 { format(why, "input (event kind ", events[0].kind, ", ", events.len, " events)"); }
    else if render::drew_frame == gfx::frame_count() { why.append("a 3D view drew"); }
    else { why.append(busy_why); }
    p.fingerprint = f;
    p.size = size;
    if why.len > 0 {
        p.active_at = now;
        p.reason.clear();
        p.reason.append(why[..min(why.len, p.reason.cap)]);
    }
    return now - p.active_at < LINGER;
}
