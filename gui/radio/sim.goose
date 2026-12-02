// Live Radio Mode of the Radio page (RadioViewModel.cs, 0.11.0). Every
// station has an hour-long broadcast, planned once per session, and one
// clock runs for all of them, so tuning in (or zapping with < Prev / Next >)
// lands wherever that station is now. Skip moves a station's clock to its
// next song. Export Mix renders a fresh 15, 30 or 60 minute broadcast of the
// selected station to a WAV file. Planning, decoding and mixing run in
// workers (core/awc/radio_sim.goose does the work); the radio plays through
// the shared mixer at the preview's volume.
//
// Playback comes in one-minute windows of the station's plan: when one
// ends the next is rendered, and after the hour the broadcast loops.

import std;
import os;
import audio;
import dictionary;
import core.fsutil;
import core.netfmt;
import core.carve.carver;
import core.index.game_index;
import core.hashing.joaat;
import core.awc.file;
import core.awc.decoder;
import core.awc.radio_sim;
import gui.game;
import gui.dialog;
import gui.audio.text;
import gui.audio.player;
import gui.radio.types;
import gui.radio.model;
namespace radiosim;

let BROADCAST_SECONDS = 3600.0;
let WINDOW_SECONDS = 60.0;
let EXPORT_LENGTHS = ["15 min", "30 min", "60 min"];
// Tests shorten them.
var export_seconds: f64[3] = [900.0, 1800.0, 3600.0];

// A station track the radio can play: its kind and length, and where its
// AWC is (path = paths[path_at..path_at + path_len], streams from `streams`
// at entry.first).
struct Source {
    kind: awc::RadioSimClipKind,
    seconds: f64,
    entry: carve::Entry,
    path_at: i64,
    path_len: i64,
    stream_id: u32,
    stream_index: i32,
    label: radio::Span,
}

// A station's broadcast: its clips sources[src_at..src_at + src_len] and,
// once planned, its events events[ev_at..ev_at + ev_len] (clip numbers
// relative to src_at). `stale` ones are no longer found by key.
struct Broadcast { key: u32, src_at: i64, src_len: i64, ev_at: i64, ev_len: i64, timeline: f64, planned: bool, stale: bool }

// A window to play: `start` seconds into the broadcast, or (-1) where the
// clock has it; `tuning` puts the static before it.
struct Request { broadcast: i64, start: f64, tuning: bool }

struct WindowJob {
    gen: i64,
    pool: i64,
    broadcast: i64,
    seed: u64,
    start: f64,
    clock_at: f64,
    tuning: bool,
    plan: bool,
    timeline: f64,
    events: awc::RadioBroadcastEvent[],
    paths: u8[],
    sources: Source[],
    streams: carve::ZStream[],
}

struct WindowCancel { gen: i64 }
// A station's plan, sent as soon as it is built, before its window is mixed.
struct WindowPlanned { gen: i64, pool: i64, broadcast: i64, timeline: f64, events: awc::RadioBroadcastEvent[] }
struct WindowDone { gen: i64, pool: i64, broadcast: i64, cancelled: bool, start: f64, samples: f32[] }

struct ExportJob { gen: i64, seed: u64, target: f64, out: u8[], paths: u8[], sources: Source[], streams: carve::ZStream[] }
struct MixCancel { gen: i64 }
struct MixPlanned { gen: i64, seconds: f64 }
struct MixProgress { gen: i64, ratio: f64 }
struct MixDone { gen: i64, cancelled: bool, ok: bool, error: u8[..300] }

var simulating = false;
var exporting = false;
// The station on the air (RadioStationItem.IsPlaying), or -1.
var playing_station: i64 = -1;
var status: u8[>..];
var now_text: u8[>..];
var next_text: u8[>..];
var progress = 0.0;
var track_progress = 0.0;
var include_ads = true;
var tuning_static = true;
var export_length: i64 = 0;
var settings_open = false;

var sources: Source[>..];
var paths: u8[>..];
var streams: carve::ZStream[>..];
var events: awc::RadioBroadcastEvent[>..];
var broadcasts: Broadcast[>..];
// Bumped when the pools above are emptied, so late worker results are dropped.
var pool_gen: i64 = 0;
var pool_stations_gen: i64 = -1;
// Each station's clock offset from the shared one, set by Skip, by station key.
var offsets = dictionary<u32, f64> {};
var clock_origin = -1.0;
var session_seed: u64 = 0;

// The broadcast on the air and where its current window starts.
var cur: i64 = -1;
var window_start = 0.0;

var sim_gen: i64 = 0;
var window_thread: i64 = -1;
var window_thread_gen: i64 = -1;
var want_window = false;
var request = Request { broadcast: -1, start: -1.0, tuning: false };
var sound = audio::Sound { id: 0 };
var voice = audio::Voice { id: 0 };
var voice_gain: f32 = -1.0;
// _simTicker: the now / next lines every 500 ms, restarted with each window.
var next_tick = 0.0;

var mix_gen: i64 = 0;
var mix_thread: i64 = -1;
var mix_file: u8[>..];
var picking = false;

fn has_status() -> bool { simulating || exporting || trim(status).len > 0 }
fn can_simulate() -> bool { simulating || (radio::selected_station >= 0 && !exporting) }
fn can_export() -> bool { radio::selected_station >= 0 && !exporting }
fn can_zap() -> bool { radio::station_view.len > 1 && !exporting }
fn button_text() -> const u8[:] { if simulating { "Stop Radio" } else { "Tune In" } }

fn set_text(out: u8[>..]&, s: const u8[:]) { out.clear(); out.append(s); }

// The radio's world clock: seconds since the page first polled.
fn world_clock() -> f64 { clock() - clock_origin }

fn station_key(si: i64) -> u32 { hashing::joaat(radio::txt(radio::stations[si].key)) }

// --- the stations' clips ---------------------------------------------------------

// ClassifySimulationKind: false for a track the mix has no place for.
fn classify(t: radio::Track) -> awc::RadioSimClipKind, bool {
    let kind = radio::txt(t.kind);
    let title = radio::txt(t.title);
    if audioplay::ci_equal(kind, "Song") { return awc::RadioSimClipKind.Song, true; }
    if audioplay::ci_contains(kind, "News") { return awc::RadioSimClipKind.News, true; }
    if audioplay::ci_contains(kind, "Ad") { return awc::RadioSimClipKind.Ad, true; }
    if audioplay::ci_contains(kind, "Stinger") || audioplay::ci_contains(kind, "Ident") || audioplay::ci_contains(kind, "Jingle")
        || audioplay::ci_contains(title, "stinger") || audioplay::ci_contains(title, "ident") || audioplay::ci_contains(title, "jingle") {
        return awc::RadioSimClipKind.Ident, true;
    }
    if audioplay::ci_contains(kind, "Host") || audioplay::ci_contains(kind, "DJ") { return awc::RadioSimClipKind.Host, true; }
    if audioplay::ci_contains(kind, "Chatter") || t.chatter { return awc::RadioSimClipKind.Ident, true; }
    return awc::RadioSimClipKind.Song, false;
}

fn add_source(t: radio::Track, kind: awc::RadioSimClipKind) {
    var path: u8[>..] = [];
    let e = radio::ref_entry(t.bank);
    game::archive_file(e, path);
    var carved = index::to_carved(e);
    if carved.count > 0 {
        carved.first = streams.len;
        streams.append(index::streams_of(game::ix, e));
    }
    sources.push(Source { kind: kind, seconds: t.duration_ms / 1000.0, entry: carved, path_at: paths.len, path_len: path.len,
                          stream_id: t.stream_id, stream_index: t.stream_index, label: t.title });
    paths.append(path);
}

fn usable(t: radio::Track) -> bool { t.playable && t.duration_ms > 0 }

// BuildSimulationSources for station `si`, appended to the pool, and with
// `with_ads` (AppendGlobalAdsAndNews) every station's ads and news when it
// lacks either. Its first source and the song count.
fn gather(si: i64, with_ads: bool) -> i64, i64 {
    let first = sources.len;
    let at, n = radio::ensure_station_tracks(si);
    var songs = 0;
    var ads = 0;
    var news = 0;
    for t in radio::merged_tracks[at..at + n] {
        if !usable(t) { continue; }
        let kind, known = classify(t);
        if !known { continue; }
        add_source(t, kind);
        if kind == awc::RadioSimClipKind.Song { songs++; }
        if kind == awc::RadioSimClipKind.Ad { ads++; }
        if kind == awc::RadioSimClipKind.News { news++; }
    }
    if with_ads && (ads == 0 || news == 0) { add_global_ads(); }
    return first, songs;
}

// AppendGlobalAdsAndNews: the ads and news of every station with a
// playlist, once each (the station's own come again, as in the C#).
fn add_global_ads() {
    var seen = dictionary<u32, bool> {};
    var id: u8[>..] = [];
    for s, si in radio::stations {
        if s.track_count == 0 && radio::cat_at[si] < 0 { continue; }
        let at, n = radio::ensure_station_tracks(si);
        for t in radio::merged_tracks[at..at + n] {
            if !usable(t) { continue; }
            let kind, known = classify(t);
            if !known || (kind != awc::RadioSimClipKind.Ad && kind != awc::RadioSimClipKind.News) { continue; }
            id.clear();
            format(id, radio::txt(t.archive), ":", t.stream_index, ":", t.stream_id, ":", t.number);
            if !seen.insert(hashing::joaat(id), true) { continue; }
            add_source(t, kind);
        }
    }
}

// The pools are emptied when the station list is rebuilt (their labels
// point into its text), once nothing uses them.
fn maybe_reset_pools() {
    guard pool_stations_gen != radio::stations_gen else { return; }
    guard !simulating && !exporting && window_thread < 0 && mix_thread < 0 else { return; }
    pool_stations_gen = radio::stations_gen;
    sources.clear();
    paths.clear();
    streams.clear();
    events.clear();
    broadcasts.clear();
    cur = -1;
    pool_gen++;
}

// OnIncludeGlobalAdsChanged: every station is planned again on its next tune.
fn set_include_ads(v: bool) {
    if v == include_ads { return; }
    include_ads = v;
    for &b in broadcasts { b.stale = true; }
}

fn find_broadcast(key: u32) -> i64 {
    for b, i in broadcasts { if b.key == key && !b.stale { return i; } }
    return -1;
}

// --- workers ---------------------------------------------------------------------

fn source_path(paths_: const u8[:], s: Source) -> const u8[:] { paths_[s.path_at..s.path_at + s.path_len] }

fn clips_of(src: const Source[:]) -> awc::RadioSimClip[>..] {
    var clips: awc::RadioSimClip[>..] = [];
    for s in src { clips.push(awc::RadioSimClip { kind: s.kind, duration_seconds: s.seconds, .. }); }
    return clips;
}

// LoadSimulationMarkers: the cue markers of song i's stream, else of its
// AWC's first stream that has any.
fn song_markers(src: const Source[:], paths_: const u8[:], zs: const carve::ZStream[:], i: i64) -> awc::MarkerTrack {
    let s = src[i];
    var data: u8[>..] = [];
    guard carve::read_all(source_path(paths_, s), s.entry, zs, data) else { return awc::MarkerTrack { .. }; }
    let f, ok = awc::parse(data, data.len);
    guard ok else { return awc::MarkerTrack { .. }; }
    let tracks = awc::read_marker_tracks(f, data);
    for t in tracks { if t.stream_index == s.stream_index { return copy(t); } }
    for t in tracks { return copy(t); }
    return awc::MarkerTrack { .. };
}

// BuildSimulationPlan: `target` seconds of the clips from `seed`.
fn plan_of(src: const Source[:], paths_: const u8[:], zs: const carve::ZStream[:], target: f64, seed: u64) -> awc::RadioBroadcastPlan {
    let clips = clips_of(src);
    var h = awc::RadioSimHistory { size: 8, .. };
    let options = awc::RadioSimOptions { target_duration_seconds: target, seed: seed, .. };
    return awc::build_plan(clips, "", options, h) { i => song_markers(src, paths_, zs, i) };
}

// DecodeSimulationClips: each clip of the events between `from` and
// `from + seconds`, decoded once into `pcm`; its stream by id, else by
// index, else the first. A clip that cannot be read stays silent. False
// when cancelled.
fn decode_clips<F>(src: const Source[:], paths_: const u8[:], zs: const carve::ZStream[:], plan: const awc::RadioBroadcastPlan&,
                   from: f64, seconds: f64, mix: awc::MixSource[>..]&, pcm: i16[>..]&) -> bool {
    mix.clear();
    mix.resize(src.len, awc::MixSource { channels: 0, sample_rate: 0, at: 0, len: 0 });
    var data: u8[>..] = [];
    for e in plan.events {
        if !awc::in_window(e, from, seconds) || mix[e.clip].channels != 0 { continue; }
        if F() { return false; }
        let s = src[e.clip];
        // Marks the clip tried, so a failed read is not retried.
        mix[e.clip].channels = -1;
        data.clear();
        if !carve::read_all(source_path(paths_, s), s.entry, zs, data) { continue; }
        var stopped = false;
        let decoded = awc::decode_until(data) {
            if !stopped && F() { stopped = true; }
            stopped
        };
        if stopped { return false; }
        var pick: i64 = -1;
        if s.stream_id != 0 { for a, k in decoded { if pick < 0 && a.stream_id == s.stream_id { pick = k; } } }
        if pick < 0 && s.stream_index >= 0 && s.stream_index < decoded.len { pick = s.stream_index; }
        if pick < 0 && decoded.len > 0 { pick = 0; }
        for a, k in decoded {
            if k != pick { continue; }
            mix[e.clip] = awc::MixSource { channels: a.channels, sample_rate: a.sample_rate, at: pcm.len, len: a.samples.len };
            pcm.append(a.samples);
        }
    }
    return true;
}

fn window_cancelled(gen: i64) -> bool {
    let c, got = qpoll<WindowCancel>();
    return got && c.gen == gen;
}

// x mod m into [0, m).
fn wrap(x: f64, m: f64) -> f64 {
    let r = x - floor(x / m) * m;
    return if r < 0.0 { r + m } else { r };
}

// PlaySimulationWindowAsync: the station's plan (built here the first time),
// a minute of it from the clock's or the asked position, mixed and handed
// over as f32 for the mixer.
thread_fn window_worker(j: WindowJob) {
    var cancelled = false;
    let planned = j.plan;
    let plan = if planned { plan_of(j.sources, j.paths, j.streams, BROADCAST_SECONDS, j.seed) }
               else { awc::RadioBroadcastPlan { timeline_duration_seconds: j.timeline, options: awc::RadioSimOptions { .. }, events: copy(j.events) } };
    if planned {
        qput(WindowPlanned { gen: j.gen, pool: j.pool, broadcast: j.broadcast, timeline: plan.timeline_duration_seconds,
                             events: copy(plan.events) });
    }
    let duration = max(1.0, plan.timeline_duration_seconds);
    // The clock as it is once the plan is there, as the C# reads it.
    let start = wrap(if j.start >= 0.0 { j.start } else { clock() - j.clock_at }, duration);
    let seconds = min(WINDOW_SECONDS, max(1.0, duration - start));
    let clips = clips_of(j.sources);
    var mix: awc::MixSource[>..] = [];
    var pcm: i16[>..] = [];
    let decoded = decode_clips(j.sources, j.paths, j.streams, plan, start, seconds, mix, pcm) {
        if !cancelled && window_cancelled(j.gen) { cancelled = true; }
        cancelled
    };
    var stereo: i16[>..] = [];
    if decoded {
        let rendered = awc::render_window(plan, clips, mix, pcm, start, seconds, j.tuning, stereo) {
            if !cancelled && window_cancelled(j.gen) { cancelled = true; }
            cancelled
        };
    }
    var samples: f32[>..] = [];
    for v in stereo { samples.push(v / 32768.0); }
    qput(WindowDone { gen: j.gen, pool: j.pool, broadcast: j.broadcast, cancelled: cancelled || !decoded, start: start,
                      samples: copy(samples) });
}

fn mix_cancelled(gen: i64) -> bool {
    let c, got = qpoll<MixCancel>();
    return got && c.gen == gen;
}

fn put16(out: u8[>..]&, v: i16) {
    let u = (v as i64) & 0xFFFF;
    out.push((u & 0xFF) as u8);
    out.push((u >> 8) as u8);
}

// ExportSimulationMixAsync: a plan of the chosen length written as a 16-bit
// WAV, a megabyte at a time.
thread_fn mix_worker(j: ExportJob) {
    var cancelled = false;
    var done = MixDone { gen: j.gen, cancelled: false, ok: false, error: [] };
    let plan = plan_of(j.sources, j.paths, j.streams, j.target, j.seed);
    let clips = clips_of(j.sources);
    qput(MixPlanned { gen: j.gen, seconds: plan.timeline_duration_seconds });
    var mix: awc::MixSource[>..] = [];
    var pcm: i16[>..] = [];
    let decoded = decode_clips(j.sources, j.paths, j.streams, plan, 0.0, plan.timeline_duration_seconds + 1.0, mix, pcm) {
        if !cancelled && mix_cancelled(j.gen) { cancelled = true; }
        cancelled
    };
    if !decoded {
        done.cancelled = true;
        qput(done);
        return;
    }
    var buf: u8[>..] = [];
    awc::mix_wav_header(buf, awc::mix_data_bytes(plan));
    if !write_file(j.out, buf) {
        done.error.append(str("cannot write ", j.out)[..]);
        qput(done);
        return;
    }
    buf.clear();
    let total = awc::mix_frames(plan.timeline_duration_seconds);
    var failed = false;
    var last_ratio = -1.0;
    let finished = awc::render_blocks(plan, clips, mix, pcm) { at, chunk =>
        for v in chunk { put16(buf, v); }
        if buf.len >= (1 << 20) {
            if !append_file(j.out, buf) { failed = true; }
            buf.clear();
        }
        let ratio = if total == 0 { 1.0 } else { min(1.0, (at + chunk.len / 2) / (total as f64)) };
        if ratio - last_ratio >= 0.01 { qput(MixProgress { gen: j.gen, ratio: ratio }); last_ratio = ratio; }
        if !cancelled && mix_cancelled(j.gen) { cancelled = true; }
        cancelled || failed
    };
    if finished && buf.len > 0 && !append_file(j.out, buf) { failed = true; }
    if failed { done.error.append(str("cannot write ", j.out)[..]); }
    done.cancelled = cancelled;
    done.ok = finished && !failed;
    qput(done);
}

// --- live radio ------------------------------------------------------------------

fn stop_voice() {
    if voice.id != 0 { audio::stop(voice); }
    voice = audio::Voice { id: 0 };
    if sound.id != 0 { audio::release_sound(sound); }
    sound = audio::Sound { id: 0 };
}

fn cancel_window() {
    want_window = false;
    if window_thread >= 0 { qput(WindowCancel { gen: window_thread_gen }); }
}

// ToggleSimulation.
fn toggle() {
    if simulating { stop(); return; }
    start(false);
}

// StartSimulationAsync: the selected station, where the clock has it; a
// zap keeps the old window playing until the new one is there.
fn start(zap: bool) {
    let si = radio::selected_station;
    if si < 0 {
        set_text(status, "Select a station first.");
        return;
    }
    cancel_window();
    simulating = true;
    playing_station = si;
    progress = 0.0;
    track_progress = 0.0;
    let name = radio::station_name(si);
    if zap { set_text(status, str("Tuning ", name, "...")); } else { set_text(status, "Tuning station..."); }
    // SimulationStarted: the preview stops.
    audioplay::stop();
    let key = station_key(si);
    var b = find_broadcast(key);
    if b < 0 {
        let first, songs = gather(si, include_ads);
        if songs == 0 {
            sources.resize(first);
            stop();
            set_text(status, str("No playable songs for ", name, "."));
            return;
        }
        broadcasts.push(Broadcast { key: key, src_at: first, src_len: sources.len - first, ev_at: 0, ev_len: 0, timeline: 0.0,
                                    planned: false, stale: false });
        b = broadcasts.len - 1;
    }
    // _simCurrentPlan: a station planned before is the ticker's at once.
    if broadcasts[b].planned { cur = b; }
    sim_gen++;
    request = Request { broadcast: b, start: -1.0, tuning: zap && tuning_static };
    want_window = true;
}

// StopSimulation.
fn stop() {
    let was = simulating;
    sim_gen++;
    cancel_window();
    simulating = false;
    playing_station = -1;
    cur = -1;
    stop_voice();
    if was {
        set_text(status, "Simulation stopped.");
        now_text.clear();
        next_text.clear();
    }
}

fn spawn_window() {
    want_window = false;
    let b = broadcasts[request.broadcast];
    var src: Source[>..] = [];
    src.append(sources[b.src_at..b.src_at + b.src_len]);
    var evs: awc::RadioBroadcastEvent[>..] = [];
    evs.append(events[b.ev_at..b.ev_at + b.ev_len]);
    if session_seed == 0 { session_seed = random_seed() | 1; }
    let offset = offsets.get(b.key);
    let shift: f64 = if offset { offset } else { 0.0 };
    window_thread_gen = sim_gen;
    window_thread = thread_spawn(window_worker, WindowJob {
        gen: sim_gen, pool: pool_gen, broadcast: request.broadcast, seed: session_seed ^ b.key, start: request.start,
        clock_at: clock_origin - shift, tuning: request.tuning, plan: !b.planned, timeline: if b.planned { b.timeline } else { 0.0 },
        events: copy(evs),
        paths: copy(paths), sources: copy(src), streams: copy(streams) });
}

fn play_window(d: const WindowDone&) {
    stop_voice();
    cur = d.broadcast;
    window_start = d.start;
    update_ticker(window_start);
    next_tick = clock() + 0.5;
    guard audioplay::ensure_device() else { stop(); return; }
    if d.samples.len > 0 { sound = audio::create_sound(d.samples, awc::MIX_RATE, 2); }
    if sound.id != 0 {
        voice_gain = audioplay::gain();
        voice = audio::play(sound, voice_gain);
    }
    if voice.id == 0 {
        stop();
        set_text(status, str("Simulation failed: ", audio::error()));
    }
}

fn cur_events() -> const awc::RadioBroadcastEvent[:] {
    if cur < 0 { return events[0..0]; }
    let b = broadcasts[cur];
    return events[b.ev_at..b.ev_at + b.ev_len];
}

fn clip_source(e: awc::RadioBroadcastEvent) -> Source { sources[broadcasts[cur].src_at + e.clip] }
fn kind_label(e: awc::RadioBroadcastEvent) -> const u8[:] { awc::sim_kind_name(clip_source(e).kind) }
fn label(e: awc::RadioBroadcastEvent) -> const u8[:] { radio::txt(clip_source(e).label) }

// m:ss, minutes not wrapped at the hour (TimeSpan.TotalMinutes).
fn minutes_text(out: u8[>..]&, seconds: f64) {
    let total = audioplay::whole_seconds(max(0.0, seconds));
    format(out, total / 60, ":");
    audioplay::two(out, total % 60);
}

// Where the listener is in the broadcast.
fn position() -> f64 {
    let p = if voice.id != 0 { audio::voice_position(voice) } else { -1.0 };
    return window_start + max(0.0, p);
}

// UpdateSimulationTicker: what plays at `pos`, what comes next, and how far
// into its track the broadcast is.
fn update_ticker(pos: f64) {
    now_text.clear();
    next_text.clear();
    let evs = cur_events();
    if evs.len == 0 { track_progress = 0.0; return; }
    var host: i64 = -1;
    var main: i64 = -1;
    var any: i64 = -1;
    for e, i in evs {
        if pos < e.start_seconds || pos > e.end_seconds { continue; }
        if any < 0 { any = i; }
        if e.ducks_music && host < 0 { host = i; }
        if !e.ducks_music && main < 0 { main = i; }
    }
    if main < 0 { main = any; }
    if main < 0 { for e, i in evs { if main < 0 && e.start_seconds >= pos { main = i; } } }
    if main < 0 { main = evs.len - 1; }
    let m = evs[main];
    if host >= 0 && host != main {
        format(now_text, "Now: ", label(m), " \xc2\xb7 Host: ", label(evs[host]));
    } else {
        format(now_text, "Now: ", label(m), " (", kind_label(m), ")");
    }
    var next: i64 = -1;
    for e, i in evs { if next < 0 && e.start_seconds > m.start_seconds && !e.ducks_music { next = i; } }
    if next < 0 { next_text.append("Next: looping broadcast"); }
    else { format(next_text, "Next: ", label(evs[next]), " (", kind_label(evs[next]), ")"); }
    let elapsed = max(0.0, pos - m.start_seconds);
    let length = max(0.1, awc::event_seconds(m));
    track_progress = clamp(elapsed / length * 100.0, 0.0, 100.0);
    status.clear();
    status.append(if playing_station >= 0 { radio::station_name(playing_station) } else { "Radio" });
    status.append(" \xc2\xb7 ");
    minutes_text(status, elapsed);
    status.append(" / ");
    minutes_text(status, length);
}

// ZapStation: the next or previous station of the list with something to
// play (any station when none has), tuned in.
fn zap(delta: i64) {
    var playable: i64[>..] = [];
    for si in radio::station_view {
        let s = radio::stations[si];
        if s.track_count > 0 || s.song_count > 0 { playable.push(si); }
    }
    if playable.len == 0 { playable.append(radio::station_view); }
    guard playable.len > 0 else { return; }
    var idx: i64 = -1;
    for si, k in playable { if si == radio::selected_station { idx = k; } }
    let next = if idx < 0 { 0 } else { (idx + delta + playable.len) % playable.len };
    let was = simulating;
    radio::set_station(playable[next]);
    if was { follow_selection(); } else { start(true); }
}

// SkipSimulatedTrack: the station's clock moves to its next song.
fn skip() {
    guard simulating && cur >= 0 && radio::selected_station >= 0 else { return; }
    let evs = cur_events();
    let pos = position();
    var target: i64 = -1;
    for e, i in evs {
        if target < 0 && clip_source(e).kind == awc::RadioSimClipKind.Song && e.start_seconds > pos + 1.0 { target = i; }
    }
    for e, i in evs { if target < 0 && clip_source(e).kind == awc::RadioSimClipKind.Song { target = i; } }
    guard target >= 0 else { return; }
    let key = station_key(radio::selected_station);
    offsets.insert(key, evs[target].start_seconds - world_clock());
    start(true);
}

// OnSelectedStationChanged while the radio plays: a station with a
// playlist is zapped to, anything else stops it.
fn follow_selection() {
    let si = radio::selected_station;
    if si >= 0 {
        let at, n = radio::ensure_station_tracks(si);
        if n > 0 { start(true); return; }
    }
    stop();
}

// --- export ----------------------------------------------------------------------

// The Export Mix button: a save picker, then the export.
fn ask_export() {
    guard can_export() && !picking else { return; }
    var home: u8[>..] = [];
    env("HOME", home);
    var start_at: u8[>..] = [];
    fsutil::join(start_at, home, "radio-mix.wav");
    if dialog::save_file(start_at, "WAV audio", "wav") { picking = true; }
}

fn export_to(path: const u8[:]) {
    guard !exporting else { return; }
    if radio::selected_station < 0 {
        set_text(status, "No playable station songs to export.");
        return;
    }
    let first, songs = gather(radio::selected_station, include_ads);
    if songs == 0 {
        sources.resize(first);
        set_text(status, "No playable station songs to export.");
        return;
    }
    exporting = true;
    progress = 0.0;
    set_text(status, "Preparing simulated broadcast...");
    set_text(mix_file, audioplay::file_name(path));
    var src: Source[>..] = [];
    src.append(sources[first..]);
    mix_gen++;
    mix_thread = thread_spawn(mix_worker, ExportJob { gen: mix_gen, seed: random_seed(), target: export_seconds[clamp(export_length, 0, 2)],
                                                      out: str(path), paths: copy(paths), sources: copy(src), streams: copy(streams) });
}

// CancelSimulationExport.
fn cancel_export() {
    if mix_thread >= 0 { qput(MixCancel { gen: mix_gen }); }
    set_text(status, "Cancelling export...");
}

// --- each frame ------------------------------------------------------------------

fn poll_live() {
    loop {
        let p, got = qpoll<WindowPlanned>();
        if !got { break; }
        if p.pool != pool_gen || p.broadcast < 0 || p.broadcast >= broadcasts.len || broadcasts[p.broadcast].planned { continue; }
        broadcasts[p.broadcast].ev_at = events.len;
        broadcasts[p.broadcast].ev_len = p.events.len;
        broadcasts[p.broadcast].timeline = p.timeline;
        broadcasts[p.broadcast].planned = true;
        events.append(p.events);
        // _simCurrentPlan: the ticker reads the new station's plan at once.
        if p.gen == sim_gen && simulating { cur = p.broadcast; }
    }
    loop {
        let d, got = qpoll<WindowDone>();
        if !got { break; }
        if window_thread >= 0 { thread_wait(window_thread); window_thread = -1; }
        if d.pool != pool_gen || d.broadcast < 0 || d.broadcast >= broadcasts.len { continue; }
        if d.gen == sim_gen && simulating && !d.cancelled { play_window(d); }
    }
    if simulating && radio::selected_station != playing_station { follow_selection(); }
    if want_window && window_thread < 0 && simulating { spawn_window(); }
    guard simulating && voice.id != 0 else { return; }
    if !audio::playing(voice) {
        // OnSimulationPlayerStopped: the next window, looping after the hour.
        stop_voice();
        if !want_window && window_thread < 0 && cur >= 0 {
            var next = window_start + WINDOW_SECONDS;
            if next >= broadcasts[cur].timeline - 0.5 { next = 0.0; }
            sim_gen++;
            request = Request { broadcast: cur, start: next, tuning: false };
            want_window = true;
        }
        return;
    }
    let g = audioplay::gain();
    if g != voice_gain { audio::set_voice(voice, g, 0.0, 1.0); voice_gain = g; }
    if clock() >= next_tick {
        next_tick = clock() + 0.5;
        update_ticker(position());
    }
}

fn poll_export() {
    loop {
        let p, got = qpoll<MixPlanned>();
        if !got { break; }
        if p.gen != mix_gen { continue; }
        status.clear();
        status.append("Rendering ");
        netfmt::fixed(status, p.seconds / 60.0, 1);
        status.append(" min broadcast...");
    }
    loop {
        let p, got = qpoll<MixProgress>();
        if !got { break; }
        if p.gen != mix_gen { continue; }
        progress = 40.0 + 60.0 * p.ratio;
        status.clear();
        status.append("Writing mix... ");
        netfmt::fixed(status, progress, 0);
        status.push('%');
    }
    loop {
        let d, got = qpoll<MixDone>();
        if !got { break; }
        if mix_thread >= 0 { thread_wait(mix_thread); mix_thread = -1; }
        exporting = false;
        if d.cancelled {
            progress = 0.0;
            set_text(status, "Simulation export cancelled.");
        } else if !d.ok {
            progress = 0.0;
            set_text(status, str("Simulation export failed: ", d.error));
        } else {
            progress = 100.0;
            set_text(status, str("Exported simulated mix: ", mix_file));
        }
    }
    guard picking else { return; }
    var path: u8[>..] = [];
    let r = dialog::poll(path);
    if r == 0 { return; }
    picking = false;
    if r > 0 { export_to(path); }
}

// Once per frame, on every page: the radio keeps playing while another page shows.
fn poll() {
    if clock_origin < 0.0 { clock_origin = clock(); }
    maybe_reset_pools();
    poll_live();
    poll_export();
}
