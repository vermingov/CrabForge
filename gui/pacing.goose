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

// Meshes left waiting by a view's upload last frame; a backlog no view
// polls any more (its page was left) changes nothing on screen.
fn uploading() -> bool { render::backlog && render::polled_frame >= gfx::frame_count() - 1 }

// Work whose results reach the screen with no input, and pictures updated in place.
fn busy(started: bool, now: f64) -> bool {
    return !started || game::busy || update_ui::checking || update_ui::installing ||
           audioplay::loading || audioplay::playing || audioplay::scanning || audioplay::decode_due >= 0.0 ||
           radiosim::playing_station >= 0 || radiosim::simulating || radiosim::exporting || radio::loading_songs ||
           worldview::loading.count > 0 || worldview::loading_place || worldview::waiting_for_links ||
           uploading() || render::pool.detail_in_flight > 0 ||
           pedsview::loading || pedsview::pending >= 0 || preview::loading ||
           viewer::vp_loading || viewer::video_playing || viewer::frame_busy || viewer::vt_playing ||
           viewer::autoplay_at >= 0.0 || viewer::thumb_busy > 0 || viewer::thumb_pending.len > 0 ||
           explorer::exporting || explorer::tex_worker >= 0 || spinning(now);
}

// Whether to draw the frame the ui just built: it differs from the last
// one, input came, a 3D view drew, the window changed, work is under way,
// or any of these happened in the last LINGER seconds.
fn wants_draw(p: Pacer&, ctx: ui::Context, now: f64, is_busy: bool) -> bool {
    let f = fingerprint(ctx);
    let size = gfx::screen_size();
    let changed = f != p.fingerprint || size != p.size || gfx::events().len > 0 ||
                  render::drew_frame == gfx::frame_count();
    p.fingerprint = f;
    p.size = size;
    if changed || is_busy { p.active_at = now; }
    return now - p.active_at < LINGER;
}
