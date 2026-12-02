// The offline radio simulator of the Radio page (RadioViewModel.cs, 0.10.0):
// Simulate Radio plays a continuous mix of the selected station, Export Mix
// renders a 15 minute one to a WAV file. Planning, decoding and mixing run
// in workers (core/awc/radio_sim.goose does the work); the mix plays through
// the shared mixer at the preview's volume.
//
// The live mix comes in segments of about four minutes: when one ends, the
// next is planned with the same pick history, so songs do not repeat soon.

import std;
import os;
import audio;
import core.fsutil;
import core.netfmt;
import core.carve.carver;
import core.index.game_index;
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

// The planned length of a live segment and of an export; tests shorten them.
var segment_seconds = 240.0;
var export_seconds = 900.0;

// A station track the simulator can play: its kind and length, and where
// its AWC is (path = paths[path_at..path_at + path_len], streams from
// `streams` at entry.first).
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

struct SimJob {
    gen: i64,
    seed: u64,
    target: f64,
    history: awc::RadioSimPick[],
    paths: u8[],
    out: u8[],
    sources: Source[],
    streams: carve::ZStream[],
}

struct SimCancel { gen: i64 }
struct SimPhase { gen: i64, phase: i64 }
struct SimDone { gen: i64, cancelled: bool, timeline: f64, history: awc::RadioSimPick[], events: awc::RadioBroadcastEvent[],
                 samples: f32[] }
struct MixCancel { gen: i64 }
struct MixPlanned { gen: i64, seconds: f64 }
struct MixProgress { gen: i64, ratio: f64 }
struct MixDone { gen: i64, cancelled: bool, ok: bool, error: u8[..300] }

let PHASE_DECODING = 1;
let PHASE_MIXING = 2;

var simulating = false;
var exporting = false;
// The station whose mix plays (RadioStationItem.IsPlaying), or -1.
var playing_station: i64 = -1;
var status: u8[>..];
var now_text: u8[>..];
var next_text: u8[>..];
var progress = 0.0;

var sources: Source[>..];
var paths: u8[>..];
var streams: carve::ZStream[>..];
var history: awc::RadioSimPick[>..];
var events: awc::RadioBroadcastEvent[>..];
var timeline = 0.0;

var sim_gen: i64 = 0;
var sim_thread: i64 = -1;
var sim_thread_gen: i64 = -1;
var want_segment = false;
var sound = audio::Sound { id: 0 };
var voice = audio::Voice { id: 0 };
var voice_gain: f32 = -1.0;

var mix_gen: i64 = 0;
var mix_thread: i64 = -1;
var mix_file: u8[>..];
var picking = false;

fn has_status() -> bool { simulating || exporting || trim(status).len > 0 }
fn can_simulate() -> bool { simulating || (radio::selected_station >= 0 && !exporting) }
fn can_export() -> bool { radio::selected_station >= 0 && !exporting }
fn button_text() -> const u8[:] { if simulating { "Stop Simulation" } else { "Simulate Radio" } }

fn set_text(out: u8[>..]&, s: const u8[:]) { out.clear(); out.append(s); }

// --- the station's clips ---------------------------------------------------------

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

// BuildSimulationSources over the selected station's playlist; the song count.
fn gather() -> i64 {
    sources.clear();
    paths.clear();
    streams.clear();
    guard radio::selected_station >= 0 else { return 0; }
    let at, n = radio::ensure_station_tracks(radio::selected_station);
    var songs = 0;
    var path: u8[>..] = [];
    for t in radio::merged_tracks[at..at + n] {
        if !t.playable || t.duration_ms <= 0 { continue; }
        let kind, known = classify(t);
        if !known { continue; }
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
        if kind == awc::RadioSimClipKind.Song { songs++; }
    }
    return songs;
}

fn job(gen: i64, target: f64, out: const u8[:]) -> SimJob {
    SimJob { gen: gen, seed: random_seed(), target: target, history: copy(history), paths: copy(paths), out: str(out),
             sources: copy(sources), streams: copy(streams) }
}

// --- workers ---------------------------------------------------------------------

fn source_path(j: const SimJob&, s: Source) -> const u8[:] { j.paths[s.path_at..s.path_at + s.path_len] }

fn clips_of(j: const SimJob&) -> awc::RadioSimClip[>..] {
    var clips: awc::RadioSimClip[>..] = [];
    for s in j.sources { clips.push(awc::RadioSimClip { kind: s.kind, duration_seconds: s.seconds }); }
    return clips;
}

// LoadSimulationMarkers: the cue markers of song i's stream, else of its
// AWC's first stream that has any.
fn song_markers(j: const SimJob&, i: i64) -> awc::MarkerTrack {
    let s = j.sources[i];
    var data: u8[>..] = [];
    guard carve::read_all(source_path(j, s), s.entry, j.streams, data) else { return awc::MarkerTrack { .. }; }
    let f, ok = awc::parse(data, data.len);
    guard ok else { return awc::MarkerTrack { .. }; }
    let tracks = awc::read_marker_tracks(f, data);
    for t in tracks { if t.stream_index == s.stream_index { return copy(t); } }
    for t in tracks { return copy(t); }
    return awc::MarkerTrack { .. };
}

// DecodeSimulationClips: each clip the plan uses, decoded once into `pcm`;
// its stream by id, else by index, else the first. A clip that cannot be
// read stays silent. False when cancelled.
fn decode_clips<F>(j: const SimJob&, plan: const awc::RadioBroadcastPlan&, mix: awc::MixSource[>..]&, pcm: i16[>..]&) -> bool {
    mix.clear();
    mix.resize(j.sources.len, awc::MixSource { channels: 0, sample_rate: 0, at: 0, len: 0 });
    var data: u8[>..] = [];
    for e in plan.events {
        if mix[e.clip].channels != 0 { continue; }
        if F() { return false; }
        let s = j.sources[e.clip];
        // Marks the clip tried, so a failed read is not retried.
        mix[e.clip].channels = -1;
        data.clear();
        if !carve::read_all(source_path(j, s), s.entry, j.streams, data) { continue; }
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

fn plan_for(j: const SimJob&, h: awc::RadioSimHistory&) -> awc::RadioBroadcastPlan {
    let clips = clips_of(j);
    let options = awc::RadioSimOptions { target_duration_seconds: j.target, seed: j.seed, .. };
    return awc::build_plan(clips, options, h) { i => song_markers(j, i) };
}

fn sim_cancelled(gen: i64) -> bool {
    let c, got = qpoll<SimCancel>();
    return got && c.gen == gen;
}

// One live segment: planned, decoded, mixed, and handed over as f32 for the mixer.
thread_fn sim_worker(j: SimJob) {
    var cancelled = false;
    var h = awc::RadioSimHistory { size: 8, .. };
    h.picks.append(j.history);
    let plan = plan_for(j, h);
    let clips = clips_of(j);
    qput(SimPhase { gen: j.gen, phase: PHASE_DECODING });
    var mix: awc::MixSource[>..] = [];
    var pcm: i16[>..] = [];
    let decoded = decode_clips(j, plan, mix, pcm) {
        if !cancelled && sim_cancelled(j.gen) { cancelled = true; }
        cancelled
    };
    var samples: f32[>..] = [];
    if decoded {
        qput(SimPhase { gen: j.gen, phase: PHASE_MIXING });
        let done = awc::render_blocks(plan, clips, mix, pcm) { at, chunk =>
            for v in chunk { samples.push(v / 32768.0); }
            if !cancelled && sim_cancelled(j.gen) { cancelled = true; }
            cancelled
        };
    }
    qput(SimDone { gen: j.gen, cancelled: cancelled || !decoded, timeline: plan.timeline_duration_seconds, history: copy(h.picks),
                   events: copy(plan.events), samples: copy(samples) });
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

// ExportSimulationMixAsync: a 15 minute plan written as a 16-bit WAV, a
// megabyte at a time.
thread_fn mix_worker(j: SimJob) {
    var cancelled = false;
    var done = MixDone { gen: j.gen, cancelled: false, ok: false, error: [] };
    var h = awc::RadioSimHistory { size: 8, .. };
    let plan = plan_for(j, h);
    let clips = clips_of(j);
    qput(MixPlanned { gen: j.gen, seconds: plan.timeline_duration_seconds });
    var mix: awc::MixSource[>..] = [];
    var pcm: i16[>..] = [];
    let decoded = decode_clips(j, plan, mix, pcm) {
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

// --- live mix --------------------------------------------------------------------

fn stop_voice() {
    if voice.id != 0 { audio::stop(voice); }
    voice = audio::Voice { id: 0 };
    if sound.id != 0 { audio::release_sound(sound); }
    sound = audio::Sound { id: 0 };
}

// ToggleSimulation.
fn toggle() {
    if simulating { stop(); return; }
    start();
}

// StartSimulationAsync.
fn start() {
    if gather() == 0 {
        set_text(status, "No playable station songs for simulation.");
        return;
    }
    // SimulationStarted: the preview stops.
    audioplay::stop();
    history.clear();
    events.clear();
    timeline = 0.0;
    simulating = true;
    playing_station = radio::selected_station;
    progress = 0.0;
    set_text(status, "Preparing simulated broadcast...");
    now_text.clear();
    next_text.clear();
    sim_gen++;
    want_segment = true;
}

// StopSimulation.
fn stop() {
    let was = simulating;
    sim_gen++;
    want_segment = false;
    if sim_thread >= 0 { qput(SimCancel { gen: sim_thread_gen }); }
    simulating = false;
    playing_station = -1;
    stop_voice();
    events.clear();
    if was {
        set_text(status, "Simulation stopped.");
        now_text.clear();
        next_text.clear();
    }
}

fn spawn_segment() {
    want_segment = false;
    sim_thread_gen = sim_gen;
    sim_thread = thread_spawn(sim_worker, job(sim_gen, segment_seconds, ""));
}

fn play_segment(d: const SimDone&) {
    history.clear();
    history.append(d.history);
    events.clear();
    events.append(d.events);
    timeline = d.timeline;
    stop_voice();
    update_ticker(0.0);
    guard audioplay::ensure_device() else { stop(); return; }
    sound = audio::create_sound(d.samples, awc::MIX_RATE, 2);
    if sound.id != 0 {
        voice_gain = audioplay::gain();
        voice = audio::play(sound, voice_gain);
    }
    if voice.id == 0 {
        stop();
        set_text(status, str("Simulation failed: ", audio::error()));
    }
}

fn kind_label(e: awc::RadioBroadcastEvent) -> const u8[:] { awc::sim_kind_name(sources[e.clip].kind) }
fn label(e: awc::RadioBroadcastEvent) -> const u8[:] { radio::txt(sources[e.clip].label) }

// m:ss, minutes not wrapped at the hour (TimeSpan.TotalMinutes).
fn minutes_text(out: u8[>..]&, seconds: f64) {
    let total = audioplay::whole_seconds(max(0.0, seconds));
    format(out, total / 60, ":");
    audioplay::two(out, total % 60);
}

// UpdateSimulationTicker: what plays at `pos`, what comes next, and where the segment is.
fn update_ticker(pos: f64) {
    now_text.clear();
    next_text.clear();
    guard events.len > 0 else { return; }
    var host: i64 = -1;
    var main: i64 = -1;
    var any: i64 = -1;
    for e, i in events {
        if pos < e.start_seconds || pos > e.end_seconds { continue; }
        if any < 0 { any = i; }
        if e.ducks_music && host < 0 { host = i; }
        if !e.ducks_music && main < 0 { main = i; }
    }
    if main < 0 { main = any; }
    if main < 0 { for e, i in events { if main < 0 && e.start_seconds >= pos { main = i; } } }
    if main < 0 { main = events.len - 1; }
    let m = events[main];
    if host >= 0 && host != main {
        format(now_text, "Now: ", label(m), " \xc2\xb7 Host: ", label(events[host]));
    } else {
        format(now_text, "Now: ", label(m), " (", kind_label(m), ")");
    }
    var next: i64 = -1;
    for e, i in events { if next < 0 && e.start_seconds > m.start_seconds && !e.ducks_music { next = i; } }
    if next < 0 { next_text.append("Next: upcoming simulated block"); }
    else { format(next_text, "Next: ", label(events[next]), " (", kind_label(events[next]), ")"); }
    status.clear();
    status.append("Live Radio \xc2\xb7 ");
    minutes_text(status, pos);
    status.append(" / ");
    minutes_text(status, timeline);
}

// --- export ----------------------------------------------------------------------

// The Export Mix button: a save picker, then the export.
fn ask_export() {
    guard can_export() && !picking else { return; }
    var home: u8[>..] = [];
    env("HOME", home);
    var start: u8[>..] = [];
    fsutil::join(start, home, "radio-mix.wav");
    if dialog::save_file(start, "WAV audio", "wav") { picking = true; }
}

fn export_to(path: const u8[:]) {
    guard !exporting else { return; }
    if gather() == 0 {
        set_text(status, "No playable station songs to export.");
        return;
    }
    exporting = true;
    progress = 0.0;
    set_text(status, "Preparing simulated broadcast...");
    set_text(mix_file, audioplay::file_name(path));
    mix_gen++;
    mix_thread = thread_spawn(mix_worker, job(mix_gen, export_seconds, path));
}

// CancelSimulationExport.
fn cancel_export() {
    if mix_thread >= 0 { qput(MixCancel { gen: mix_gen }); }
    set_text(status, "Cancelling export...");
}

// --- each frame ------------------------------------------------------------------

fn poll_sim() {
    loop {
        let p, got = qpoll<SimPhase>();
        if !got { break; }
        if p.gen != sim_gen || !simulating { continue; }
        set_text(status, if p.phase == PHASE_DECODING { "Decoding station tracks..." } else { "Mixing simulated segment..." });
    }
    loop {
        let d, got = qpoll<SimDone>();
        if !got { break; }
        if sim_thread >= 0 { thread_wait(sim_thread); sim_thread = -1; }
        if d.gen == sim_gen && simulating && !d.cancelled { play_segment(d); }
    }
    // The selection moved on (OnSelectedStationChanged stops the mix).
    if simulating && radio::selected_station != playing_station { stop(); }
    if want_segment && sim_thread < 0 && simulating { spawn_segment(); }
    guard simulating && voice.id != 0 else { return; }
    if !audio::playing(voice) {
        // OnSimulationPlayerStopped: the next segment, with the same history.
        stop_voice();
        sim_gen++;
        want_segment = true;
        return;
    }
    let g = audioplay::gain();
    if g != voice_gain { audio::set_voice(voice, g, 0.0, 1.0); voice_gain = g; }
    let p = audio::voice_position(voice);
    if p >= 0.0 { update_ticker(p); }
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

// Once per frame, on every page: the mix keeps playing while another page shows.
fn poll() {
    poll_sim();
    poll_export();
}
