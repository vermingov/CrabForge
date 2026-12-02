// The one audio player every view shares: AudioPlayer.cs and the audio half
// of AudioPreviewViewModel.cs. An AWC is decoded in a worker; its tracks'
// PCM is kept here and one track at a time is handed to the mixer. The
// pane that shows all this is pane.goose, the waveform waveform.goose.
//
// Call poll() once per frame. What happened in it (a decode finished, a
// track ended, the user pressed Stop) is in the ev_ flags until the next
// poll, for the radio queue and the pages to react to.

import std;
import os;
import audio;
import core.carve.carver;
import core.carve.resource;
import core.index.game_index;
import core.awc.file;
import core.awc.decoder;
import core.netfmt;
import gui.game;
import gui.settings;
import gui.stores.favorites;
import gui.audio.text;
import gui.audio.waveform;
import gui.audio.meta_cache;
namespace audioplay;

struct Track {
    index: i32,
    channels: i32,
    rate: i32,
    stream_id: u32,
    at: i64,                 // its samples: pcm[at..at + len], interleaved
    len: i64,
    bin_at: i64,             // its waveform: bins[bin_at..bin_at + bin_count]
    bin_count: i64,
    title: u8[..160],        // a radio song's name and artist, when known
    artist: u8[..160],
}

var tracks: Track[>..];
var pcm: i16[>..];
var bins: Bin[>..];
var selected: i64 = -1;

var open = false;
var loading = false;
var title: u8[>..];
var info: u8[>..];
// The entry shown, and its name as the row has it (index::display, or the
// synthetic "song_..." name of a nested radio AWC).
var current = index::Entry { .. };
var current_name: u8[>..];
var current_archive: u8[>..];
// The entry's favorite state and custom label, which refresh_title reads
// from the favorites store.
var is_favorite = false;
var favorite_label: u8[>..];

var playing = false;
var position = 0.0;
var duration = 0.0;
var auto_play = false;
var auto_start = false;
var volume_percent: f32 = 80.0;
var muted = false;

var ev_loaded = false;
var ev_ended = false;
var ev_user_stopped = false;
// Counts poll() calls: a page not drawn on the previous frame was hidden.
var frame_no: i64 = 0;
// Bumped when a decode fills the track list, so a labeler knows to label it.
var label_generation = 0;

var device = 0;              // 0 not tried, 1 open, -1 failed
var sound = audio::Sound { id: 0 };
var sound_track: i64 = -1;   // the track `sound` holds
var voice = audio::Voice { id: 0 };
var load_generation = 0;
// One decode worker at a time: a newer request cancels the running one and
// starts when it has stopped, so quick switching never piles up decodes.
var decode_thread: i64 = -1;
var decode_gen: i64 = -1;
var cancel_sent: i64 = -1;
// When the requested decode may start: the C#'s 100 ms delay before
// reading, which lets a quick run of selections start only the last one.
var decode_due = -1.0;

struct DecodeJob { gen: i64, path: u8[], entry: carve::Entry, streams: carve::ZStream[] }
struct DecodedTrack { gen: i64, channels: i32, rate: i32, stream_id: u32, bins: Bin[], samples: i16[] }
struct DecodeDone { gen: i64, count: i64, ok: bool, cancelled: bool }
struct CancelDecode { generation: i64 }

// Only the running worker reads this queue; a message for an older
// generation is one whose worker had already finished, and is dropped.
fn decode_cancelled(gen: i64) -> bool {
    let c, got = qpoll<CancelDecode>();
    return got && c.generation == gen;
}

thread_fn decode_worker(job: DecodeJob) {
    var data: u8[>..] = [];
    let ok = carve::read_all(job.path, job.entry, job.streams, data);
    var cancelled = decode_cancelled(job.gen);
    var n = 0;
    if ok && !cancelled {
        let decoded = awc::decode_until(data) {
            if !cancelled && decode_cancelled(job.gen) { cancelled = true; }
            cancelled
        };
        if !cancelled {
            for a in decoded {
                var b: Bin[>..] = [];
                compute_bins(a.channels, a.samples, b);
                qput(DecodedTrack { gen: job.gen, channels: a.channels, rate: a.sample_rate, stream_id: a.stream_id,
                                    bins: copy(b), samples: copy(a.samples) });
                n++;
            }
        }
    }
    qput(DecodeDone { gen: job.gen, count: n, ok: ok, cancelled: cancelled });
}

fn is_open() -> bool { open }
fn has_track() -> bool { selected >= 0 && selected < tracks.len }
fn can_stop() -> bool { playing || position > 0.01 }
fn progress_ratio() -> f64 { if duration > 0.0 { clamp(position / duration, 0.0, 1.0) } else { 0.0 } }

fn track_seconds(t: Track) -> f64 {
    if t.rate > 0 && t.channels > 0 { t.len / ((t.rate * t.channels) as f64) } else { 0.0 }
}

// AudioTrack.Display.
fn track_display(out: u8[>..]&, t: Track) {
    if t.title.len == 0 {
        out.append("Track ");
        two(out, t.index);
    } else {
        out.append(t.title);
        if t.artist.len > 0 { out.append(" - "); out.append(t.artist); }
    }
    format(out, "    ", t.channels, " ch    ");
    netfmt::optional(out, t.rate / 1000.0, 1);
    out.append(" kHz    ");
    netfmt::fixed(out, track_seconds(t), 1);
    out.append(" s");
}

// Opens the preview on an audio entry: AudioPreviewViewModel.LoadRow for
// an audio row. `name` is what the row is called.
fn open_entry(e: index::Entry, name: const u8[:]) {
    open = true;
    current = e;
    current_name.clear();
    current_name.append(name);
    current_archive.clear();
    current_archive.append(index::archive_path(game::ix, e));
    load_volume();
    refresh_title();
    start_decode();
}

fn open_entry(e: index::Entry) {
    let name = index::display(game::ix, e);
    open_entry(e, name);
}

fn start_decode() {
    load_generation++;
    stop_voice();
    release_sound();
    playing = false;
    position = 0.0;
    duration = 0.0;
    loading = true;
    tracks.clear();
    pcm.clear();
    bins.clear();
    selected = -1;
    info.clear();
    info.append("Decoding audio...");

    decode_due = clock() + 0.1;
    cancel_running();
}

fn cancel_running() {
    if decode_thread >= 0 && decode_gen != load_generation && cancel_sent != decode_gen {
        qput(CancelDecode { generation: decode_gen });
        cancel_sent = decode_gen;
    }
}

fn spawn_decode() {
    var path: u8[>..] = [];
    game::archive_file(current, path);
    var carved = index::to_carved(current);
    var table: carve::ZStream[>..] = [];
    if carved.count > 0 {
        table.append(index::streams_of(game::ix, current));
        carved.first = 0;
    }
    decode_gen = load_generation;
    decode_thread = thread_spawn(decode_worker, DecodeJob { gen: load_generation, path: copy(path), entry: carved,
                                                            streams: copy(table) });
}

// Takes what the decode worker sent, advances the position, and notices a
// track that played to its end.
fn poll() {
    ev_loaded = false;
    ev_ended = false;
    ev_user_stopped = false;
    frame_no++;
    scan_poll();
    loop {
        let t, got = qpoll<DecodedTrack>();
        if !got { break; }
        if t.gen != load_generation { continue; }
        tracks.push(Track { index: tracks.len as i32, channels: t.channels, rate: t.rate, stream_id: t.stream_id,
                            at: pcm.len, len: t.samples.len, bin_at: bins.len, bin_count: t.bins.len,
                            title: [], artist: [] });
        pcm.append(t.samples);
        bins.append(t.bins);
    }
    loop {
        let d, got = qpoll<DecodeDone>();
        if !got { break; }
        // The worker posts DecodeDone last, so this wait is short.
        if decode_thread >= 0 { thread_wait(decode_thread); }
        decode_thread = -1;
        if d.gen == load_generation && !d.cancelled { finish_load(d); }
    }
    if decode_due >= 0.0 && decode_thread < 0 && clock() >= decode_due {
        decode_due = -1.0;
        spawn_decode();
    }
    if playing {
        if !audio::playing(voice) {
            finished();
        } else {
            let p = audio::voice_position(voice);
            if p >= 0.0 { position = clamp(p, 0.0, max(0.0, duration)); }
        }
    }
}

fn finish_load(d: DecodeDone) {
    loading = false;
    if !d.ok {
        info.clear();
        info.append("Failed: the entry could not be read");
        return;
    }
    label_generation++;
    select_quiet(if tracks.len > 0 { 0 } else { -1 });
    info.clear();
    format(info, tracks.len, " track(s)    ");
    format_size(info, current.size);
    ev_loaded = true;
    if auto_start && has_track() { play(); }
}

// Selecting without the side effect of starting playback.
fn select_quiet(i: i64) {
    selected = i;
    position = 0.0;
    duration = if has_track() { track_seconds(tracks[i]) } else { 0.0 };
}

// The user picked a track in the list: plays it if something was playing
// or Auto-Start is on.
fn select_track(i: i64) {
    if i == selected { return; }
    select_quiet(i);
    if has_track() && (playing || auto_start) { play(); }
}

// The track whose stream id is `id`, or -1.
fn track_of_stream(id: u32) -> i64 {
    for t, i in tracks { if t.stream_id == id { return i; } }
    return -1;
}

fn ensure_device() -> bool {
    if device == 0 {
        device = if audio::open() { 1 } else { -1 };
        if device < 0 { game::set_status(str("Playback failed: ", audio::error())); }
    }
    return device > 0;
}

// Tests: the mixer without a device.
fn use_offline() -> bool {
    audio::close();
    device = if audio::open_offline() { 1 } else { -1 };
    return device > 0;
}

fn gain() -> f32 { if muted { 0.0 } else { clamp(volume_percent, 0.0, 100.0) / 100.0 } }

fn stop_voice() {
    if voice.id != 0 { audio::stop(voice); }
    voice = audio::Voice { id: 0 };
}

fn release_sound() {
    if sound.id != 0 { audio::release_sound(sound); }
    sound = audio::Sound { id: 0 };
    sound_track = -1;
}

// The mixer takes mono or stereo f32; wider tracks are folded to mono.
fn make_sound(t: Track) -> bool {
    release_sound();
    let src = pcm[t.at..t.at + t.len];
    var f: f32[>..] = [];
    var channels = t.channels;
    if t.channels <= 2 {
        f.resize(src.len, 0.0);
        for s, i in src { f[i] = s / 32768.0; }
    } else {
        let frames = src.len / t.channels;
        f.resize(frames, 0.0);
        for fr in frames {
            var sum = 0.0;
            for c in t.channels { sum += src[fr * t.channels + c]; }
            f[fr] = (sum / (t.channels * 32768.0)) as f32;
        }
        channels = 1;
    }
    sound = audio::create_sound(f, t.rate, max(channels, 1));
    if sound.id == 0 {
        game::set_status(str("Playback failed: ", audio::error()));
        return false;
    }
    sound_track = selected;
    return true;
}

// AudioPlayer.Play(audio, startAt): from `start` seconds when inside the track.
fn start_voice(start: f64) -> bool {
    stop_voice();
    guard has_track() && ensure_device() else { return false; }
    if sound_track != selected || sound.id == 0 {
        guard make_sound(tracks[selected]) else { return false; }
    }
    voice = audio::play(sound, gain());
    if voice.id == 0 {
        game::set_status(str("Playback failed: ", audio::error()));
        return false;
    }
    if start > 0.0 { audio::seek(voice, start); }
    return true;
}

fn play() {
    guard has_track() else { return; }
    let start = if position > 0.05 && position < duration - 0.05 { position } else { 0.0 };
    if start == 0.0 { position = 0.0; }
    playing = start_voice(start);
}

fn pause() {
    guard playing else { return; }
    let p = audio::voice_position(voice);
    if p >= 0.0 { position = clamp(p, 0.0, max(0.0, duration)); }
    stop_voice();
    playing = false;
}

fn stop() {
    stop_voice();
    playing = false;
    position = 0.0;
}

fn stop_from_user() {
    let was_active = can_stop();
    stop();
    if was_active { ev_user_stopped = true; }
}

fn toggle_play() { if playing { pause(); } else { play(); } }

fn seek(seconds: f64) {
    guard has_track() && duration > 0.0 else { return; }
    position = clamp(seconds, 0.0, duration);
    if playing {
        if voice.id != 0 && audio::playing(voice) { audio::seek(voice, position); } else { playing = start_voice(position); }
    }
}

fn preview_scrub(seconds: f64) {
    if duration <= 0.0 { return; }
    position = clamp(seconds, 0.0, duration);
}

// OnPlaybackFinished: Auto-Play goes on to the next track of the archive.
fn finished() {
    stop_voice();
    playing = false;
    position = 0.0;
    ev_ended = true;
    guard open && auto_play && tracks.len > 0 else { return; }
    let next = selected + 1;
    if next >= 0 && next < tracks.len {
        select_quiet(next);
        play();
    }
}

fn step_track(delta: i64) -> bool {
    if tracks.len <= 1 { return false; }
    let cur = if selected < 0 { 0 } else { selected };
    let next = clamp(cur + delta, 0, tracks.len - 1);
    if next == cur { return true; }
    let should_play = playing || auto_start;
    select_quiet(next);
    if should_play { play(); } else { stop(); }
    return true;
}

fn close() {
    load_generation++;
    decode_due = -1.0;
    loading = false;            // a decode closed half way never finishes (its result is dropped)
    cancel_running();
    stop();
    open = false;
}

fn set_volume_percent(v: f32) {
    let c = clamp(v, 0.0, 100.0);
    if c == volume_percent { return; }
    volume_percent = c;
    if muted && c > 0.5 { muted = false; }
    apply_gain();
    save_volume();
}

fn toggle_mute() {
    muted = !muted;
    apply_gain();
    save_volume();
}

fn apply_gain() { if voice.id != 0 { audio::set_voice(voice, gain(), 0.0, 1.0); } }

// volume.txt: "80:False", the percent with at most one decimal and a .NET bool.
fn load_volume() {
    var text: u8[>..] = [];
    guard settings::load("volume.txt", text) else { return; }
    let parts = split(trim(text), ':');
    if parts.len >= 1 {
        let v, ok = parse_flt(parts[0]);
        if ok { volume_percent = clamp(v, 0.0, 100.0) as f32; }
    }
    if parts.len >= 2 {
        if ci_equal(parts[1], "true") { muted = true; }
        if ci_equal(parts[1], "false") { muted = false; }
    }
    apply_gain();
}

fn save_volume() {
    var s: u8[>..] = [];
    netfmt::optional(s, volume_percent, 1);
    s.append(if muted { ":True" } else { ":False" });
    settings::save("volume.txt", s);
}

fn volume_text(out: u8[>..]&) {
    if muted { out.append("Mute"); return; }
    // Math.Round rounds ties to even, as "F0" does.
    netfmt::fixed(out, volume_percent, 0);
    out.push('%');
}

// SuggestedWavName: the entry's name, the track number, ".wav".
fn suggested_wav_name(out: u8[>..]&) {
    var stem: u8[>..] = [];
    if current.name_len > 0 {
        stem.append(index::name(game::ix, current));
    } else {
        stem.append(if current_name.len > 0 { current_name } else { "audio" });
    }
    if has_track() { stem.push('_'); two(stem, selected); }
    safe_stem(out, stem);
    out.append(".wav");
}

fn decoded(t: Track) -> awc::DecodedAudio {
    awc::DecodedAudio { channels: t.channels, sample_rate: t.rate, stream_id: t.stream_id, samples: pcm[t.at..t.at + t.len] }
}

fn export_selected_wav(path: const u8[:]) {
    guard has_track() else { return; }
    var wav: u8[>..] = [];
    let a = decoded(tracks[selected]);
    awc::write_wav(wav, a);
    if write_file(path, wav) {
        game::set_status(str("Exported to ", path));
    } else {
        game::set_status(str("Export failed: cannot write ", path));
    }
}

// Labels the tracks whose stream ids the radio knows as songs.
fn set_track_label(i: i64, song: const u8[:], artist: const u8[:]) {
    guard i >= 0 && i < tracks.len else { return; }
    tracks[i].title.clear();
    tracks[i].title.append(song[..min(song.len, 160)]);
    tracks[i].artist.clear();
    tracks[i].artist.append(artist[..min(artist.len, 160)]);
}

var title_stamp: i64 = -1;

fn is_favorite_stale() -> bool { title_stamp != stores::tags_version }

// UpdateFavoriteState: the title shows the favorite's or custom label
// before the entry's name.
fn refresh_title() {
    title_stamp = stores::tags_version;
    var key: u8[>..] = [];
    key_of(key, current_archive, current.offset);
    let packed, fav = stores::favorite(key);
    let label = if fav { stores::fav_field(packed, stores::FAV_LABEL) } else { stores::label_of(key) };
    is_favorite = fav;
    favorite_label.clear();
    favorite_label.append(label);
    title.clear();
    if label.len > 0 && label != current_name {
        format(title, label, "  [", current_name, "]");
    } else {
        title.append(current_name);
    }
}
