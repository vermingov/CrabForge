// The offline radio simulator: plans a continuous station broadcast from
// songs, host lines, idents, ads and news, then mixes it to 48 kHz stereo.
//
// Songs crossfade into each other; a host line talks over a song inside its
// INTRO (else OUTRO) marker window with the music ducked under it; idents,
// ads and news play on their own between songs. A history keeps recent
// picks of each kind from repeating.

import std;
import math;
import core.awc.file;
import core.awc.decoder;
namespace awc;

enum RadioSimClipKind { Song, Host, Ident, Ad, News }

// A run of the text handed to build_plan; empty by default.
struct SimText { at: i64 = 0, len: i64 = 0 }

// A clip is known by its index in the caller's list; the caller keeps its
// source. `label` names it; a host line's `for_song` names the song it
// introduces (empty: any song).
struct RadioSimClip { kind: RadioSimClipKind, duration_seconds: f64, label: SimText = SimText { .. }, for_song: SimText = SimText { .. } }

fn sim_text(text: const u8[:], t: SimText) -> const u8[:] {
    if t.at < 0 || t.len <= 0 || t.at + t.len > text.len { return text[0..0]; }
    return text[t.at..t.at + t.len];
}

struct RadioSimOptions {
    target_duration_seconds: f64 = 900.0,
    crossfade_seconds: f64 = 2.5,
    host_every_n_songs: i64 = 2,
    ident_every_n_songs: i64 = 3,
    ad_every_n_songs: i64 = 5,
    news_every_n_songs: i64 = 8,
    music_duck_gain: f32 = 0.38,
    duck_fade_seconds: f64 = 0.35,
    history_size: i64 = 8,
    seed: u64 = 0,
}

// `clip` indexes the clip list the plan was built from.
struct RadioBroadcastEvent { start_seconds: f64, end_seconds: f64, clip: i64, fade_in_seconds: f64, fade_out_seconds: f64,
                             ducks_music: bool }

struct RadioBroadcastPlan { timeline_duration_seconds: f64, options: RadioSimOptions, events: RadioBroadcastEvent[] }

struct RadioSimPick { kind: RadioSimClipKind, clip: i64 }

// The last `size` picks of each kind, oldest first.
struct RadioSimHistory { size: i64 = 8, picks: RadioSimPick[>..] = [] }

fn sim_kind_name(k: RadioSimClipKind) -> const u8[:] {
    match k { Song => "Song", Host => "Host", Ident => "Ident", Ad => "Ad", News => "News" }
}

fn event_seconds(e: RadioBroadcastEvent) -> f64 { max(0.0, e.end_seconds - e.start_seconds) }

fn history_contains(h: const RadioSimHistory&, kind: RadioSimClipKind, clip: i64) -> bool {
    for p in h.picks { if p.kind == kind && p.clip == clip { return true; } }
    return false;
}

fn history_add(h: RadioSimHistory&, kind: RadioSimClipKind, clip: i64) {
    if h.size <= 0 { return; }
    h.picks.push(RadioSimPick { kind: kind, clip: clip });
    var n = 0;
    for p in h.picks { if p.kind == kind { n++; } }
    var drop = n - h.size;
    var kept: RadioSimPick[>..] = [];
    for p in h.picks {
        if p.kind == kind && drop > 0 { drop--; } else { kept.push(p); }
    }
    h.picks.clear();
    h.picks.append(kept);
}

// The latest pick of `kind`, or -1.
fn history_last(h: const RadioSimHistory&, kind: RadioSimClipKind) -> i64 {
    var last: i64 = -1;
    for p in h.picks { if p.kind == kind { last = p.clip; } }
    return last;
}

fn usable(c: RadioSimClip) -> bool { c.duration_seconds > 0.0 }

// A random clip of `pool` not in the history; when all are, any but the
// last one played; then any.
fn pick(clips: const RadioSimClip[:], pool: const i64[:], r: rng&, h: RadioSimHistory&) -> i64 {
    if pool.len == 0 { return -1; }
    let kind = clips[pool[0]].kind;
    var available: i64[>..] = [];
    for c in pool { if !history_contains(h, clips[c].kind, c) { available.push(c); } }
    if available.len == 0 {
        let last = history_last(h, kind);
        for c in pool { if c != last { available.push(c); } }
        if available.len == 0 { available.append(pool); }
    }
    let chosen = available[r.rand_int(available.len)];
    history_add(h, clips[chosen].kind, chosen);
    return chosen;
}

// PickHostForSong: a host line made for this song (either name containing
// the other, ignoring case) when there is one, else a line for any song.
fn pick_host_for_song(clips: const RadioSimClip[:], text: const u8[:], hosts: const i64[:], song: i64, r: rng&,
                      h: RadioSimHistory&) -> i64 {
    if hosts.len == 0 { return -1; }
    let title = sim_text(text, clips[song].label);
    var targeted: i64[>..] = [];
    var generic: i64[>..] = [];
    for c in hosts {
        let target = sim_text(text, clips[c].for_song);
        if trim(target).len == 0 { generic.push(c); }
        else if contains_ci(title, target) || contains_ci(target, title) { targeted.push(c); }
    }
    if targeted.len > 0 { return pick(clips, targeted, r, h); }
    return pick(clips, if generic.len > 0 { generic[..] } else { hosts }, r, h);
}

fn fold_ascii(c: u8) -> u8 { if c >= 'a' && c <= 'z' { c - 32 } else { c } }

// Contains(needle, OrdinalIgnoreCase) for ASCII text; an empty needle is in anything.
fn contains_ci(hay: const u8[:], needle: const u8[:]) -> bool {
    if needle.len > hay.len { return false; }
    for start in hay.len - needle.len + 1 {
        var i = 0;
        while i < needle.len && fold_ascii(hay[start + i]) == fold_ascii(needle[i]) { i++; }
        if i == needle.len { return true; }
    }
    return false;
}

// MarkerWindow: the named cue pair as plan seconds, when both are there in order.
fn marker_window(m: const MarkerTrack&, song_start: f64, start_name: const u8[:], end_name: const u8[:]) -> f64, f64, bool {
    var start = -1.0;
    var end = -1.0;
    let rate: f64 = if m.sample_rate > 0 { m.sample_rate } else { 48000.0 };
    for k in m.markers {
        var name = param_name(k);
        if name.len == 0 { name = known_name(k); }
        if name == start_name { start = k.value / rate; } else if name == end_name { end = k.value / rate; }
    }
    if start < 0.0 || end < 0.0 || end <= start { return 0.0, 0.0, false; }
    return song_start + start, song_start + end, true;
}

// FindHostStart: inside the song's intro (else outro) window, ending by the
// window's end when it fits; without markers a little into the song.
fn find_host_start(song: RadioSimClip, markers: const MarkerTrack&, song_start: f64, host_seconds: f64) -> f64 {
    let song_end = song_start + song.duration_seconds;
    if markers.sample_rate > 0 {
        var ws, we, ok = marker_window(markers, song_start, "INTRO_START", "INTRO_END");
        if !ok { ws, we, ok = marker_window(markers, song_start, "OUTRO_START", "OUTRO_END"); }
        if ok {
            var start = max(ws, song_start) + 0.05;
            if host_seconds <= we - ws { start = min(start, max(ws, we - host_seconds)); }
            return clamp(start, song_start, song_end);
        }
    }
    let fallback = song_start + min(3.0, max(0.25, song.duration_seconds * 0.08));
    return clamp(fallback, song_start, song_end);
}

fn add_separator(clips: const RadioSimClip[:], c: i64, events: RadioBroadcastEvent[>..]&, cursor: f64&, o: const RadioSimOptions&) {
    let start: f64 = cursor;
    let d = clips[c].duration_seconds;
    let fade = min(o.crossfade_seconds, d / 4.0);
    events.push(RadioBroadcastEvent { start_seconds: start, end_seconds: start + d, clip: c, fade_in_seconds: fade,
                                      fade_out_seconds: fade, ducks_music: false });
    cursor = max(start, start + d);
}

fn finish_plan(events: RadioBroadcastEvent[>..]&, o: RadioSimOptions) -> RadioBroadcastPlan {
    stable_sort(events) { a, b => a.start_seconds < b.start_seconds };
    var end = 0.0;
    for e in events { end = max(end, e.end_seconds); }
    return RadioBroadcastPlan { timeline_duration_seconds: end, options: o, events: copy(events) };
}

// BuildPlan. F(i) gives song i's cue markers (an empty track for none); it
// is asked only for songs the plan picks, since it may read the song's AWC.
fn build_plan<F>(clips: const RadioSimClip[:], text: const u8[:], options: RadioSimOptions, h: RadioSimHistory&) -> RadioBroadcastPlan {
    var o = options;
    var events: RadioBroadcastEvent[>..] = [];
    // The C# threw on these; an empty plan is what a caller can show.
    if o.target_duration_seconds < 0.0 || o.crossfade_seconds < 0.0 || o.history_size < 0 { return finish_plan(events, o); }
    o.music_duck_gain = clamp(o.music_duck_gain, 0.0, 1.0);
    o.duck_fade_seconds = max(0.0, o.duck_fade_seconds);

    var r = rng { o.seed };
    var songs: i64[>..] = [];
    var hosts: i64[>..] = [];
    var idents: i64[>..] = [];
    var ads: i64[>..] = [];
    var news: i64[>..] = [];
    for c, i in clips {
        if !usable(c) { continue; }
        match c.kind {
            Song => songs.push(i),
            Host => hosts.push(i),
            Ident => idents.push(i),
            Ad => ads.push(i),
            News => news.push(i),
        }
    }

    var cursor = 0.0;
    var guard_n = 0;
    if songs.len == 0 {
        // AddStandaloneFallback: back-to-back hosts, idents, ads and news.
        var pool: i64[>..] = [];
        pool.append(hosts);
        pool.append(idents);
        pool.append(ads);
        pool.append(news);
        while pool.len > 0 && cursor < o.target_duration_seconds && guard_n < 10000 {
            guard_n++;
            let c = pick(clips, pool, r, h);
            if c < 0 { break; }
            add_separator(clips, c, events, cursor, o);
        }
        return finish_plan(events, o);
    }

    var first_song = true;
    var separator_since_song = false;
    var since_host = if o.host_every_n_songs > 0 { o.host_every_n_songs - 1 } else { 0 };
    var since_ident = 0;
    var since_ad = 0;
    var since_news = 0;
    while cursor < o.target_duration_seconds && guard_n < 10000 {
        guard_n++;
        let s = pick(clips, songs, r, h);
        if s < 0 { break; }
        let song = clips[s];

        var song_start = cursor;
        let crossfade = min(o.crossfade_seconds, song.duration_seconds / 4.0);
        if !first_song && !separator_since_song { song_start = max(0.0, cursor - crossfade); }
        let song_end = song_start + song.duration_seconds;
        events.push(RadioBroadcastEvent { start_seconds: song_start, end_seconds: song_end, clip: s, fade_in_seconds: crossfade,
                                          fade_out_seconds: crossfade, ducks_music: false });
        cursor = max(cursor, song_end);
        first_song = false;
        separator_since_song = false;
        since_host++;
        since_ident++;
        since_ad++;
        since_news++;

        if hosts.len > 0 && o.host_every_n_songs > 0 && since_host >= o.host_every_n_songs {
            let hc = pick_host_for_song(clips, text, hosts, s, r, h);
            if hc >= 0 {
                let d = clips[hc].duration_seconds;
                let markers = F(s);
                let host_start = find_host_start(song, markers, song_start, d);
                let fade = min(o.duck_fade_seconds, d / 4.0);
                events.push(RadioBroadcastEvent { start_seconds: host_start, end_seconds: host_start + d, clip: hc,
                                                  fade_in_seconds: fade, fade_out_seconds: fade, ducks_music: true });
                cursor = max(cursor, host_start + d);
            }
            since_host = 0;
        }
        if idents.len > 0 && o.ident_every_n_songs > 0 && since_ident >= o.ident_every_n_songs {
            let c = pick(clips, idents, r, h);
            if c >= 0 { add_separator(clips, c, events, cursor, o); separator_since_song = true; }
            since_ident = 0;
        }
        if ads.len > 0 && o.ad_every_n_songs > 0 && since_ad >= o.ad_every_n_songs {
            let c = pick(clips, ads, r, h);
            if c >= 0 { add_separator(clips, c, events, cursor, o); separator_since_song = true; }
            since_ad = 0;
        }
        if news.len > 0 && o.news_every_n_songs > 0 && since_news >= o.news_every_n_songs {
            let c = pick(clips, news, r, h);
            if c >= 0 { add_separator(clips, c, events, cursor, o); separator_since_song = true; }
            since_news = 0;
        }
    }
    return finish_plan(events, o);
}

fn no_markers(i: i64) -> MarkerTrack { MarkerTrack { .. } }

// --- mixing ----------------------------------------------------------------------

// Clip i's decoded audio for the mixer: pcm[at..at + len], interleaved;
// len 0 when it could not be decoded (the clip is left silent).
struct MixSource { channels: i32, sample_rate: i32, at: i64, len: i64 }

let MIX_RATE = 48000;
let MIX_BLOCK = 4096;

fn smooth(t: f64) -> f64 { 0.5 - 0.5 * cos(PI * clamp(t, 0.0, 1.0)) }

fn mix_frames(seconds: f64) -> i64 { max(0, ceil(max(0.0, seconds) * MIX_RATE) as! i64) }

// Math.Round: to the nearest integer, ties to the even one.
fn round_even(v: f64) -> i64 {
    let f = floor(v);
    var n = f as! i64;
    let d = v - f;
    if d > 0.5 || (d == 0.5 && n % 2 != 0) { n++; }
    return n;
}

// ToPcm: clamped to [-1, 1], scaled and rounded.
fn to_pcm(sample: f32) -> i16 { round_even(clamp(sample, -1.0, 1.0) * 32767.0) as i16 }

// BuildDuckBlock: the music gain per frame, dipping to the duck gain under
// each host line with a raised-cosine ramp either side.
fn duck_block(plan: const RadioBroadcastPlan&, clips: const RadioSimClip[:], start_frame: i64, duck: f32[:]) {
    for &g in duck { g = 1.0; }
    let start_time = start_frame / (MIX_RATE as f64);
    let end_time = (start_frame + duck.len) / (MIX_RATE as f64);
    let fade = max(1.0 / MIX_RATE, plan.options.duck_fade_seconds);
    let target: f64 = clamp(plan.options.music_duck_gain, 0.0, 1.0);
    for e in plan.events {
        if !e.ducks_music || clips[e.clip].kind != RadioSimClipKind.Host { continue; }
        let down_start = max(0.0, e.start_seconds - fade);
        let up_end = e.end_seconds + fade;
        if up_end <= start_time || down_start >= end_time { continue; }
        for i in duck.len {
            let t = (start_frame + i) / (MIX_RATE as f64);
            var g = 1.0;
            if t >= down_start && t < e.start_seconds { g = 1.0 + (target - 1.0) * smooth((t - down_start) / fade); }
            else if t >= e.start_seconds && t < e.end_seconds { g = target; }
            else if t >= e.end_seconds && t < up_end { g = target + (1.0 - target) * smooth((t - e.end_seconds) / fade); }
            if g < duck[i] { duck[i] = g as f32; }
        }
    }
}

// MixBlock: every event overlapping the chunk, resampled linearly from its
// source, faded in and out, songs ducked, summed into left and right.
fn mix_block(plan: const RadioBroadcastPlan&, clips: const RadioSimClip[:], sources: const MixSource[:], pcm: const i16[:],
             start_frame: i64, left: f32[:], right: f32[:], duck: f32[:]) {
    let count = left.len;
    for &v in left { v = 0.0; }
    for &v in right { v = 0.0; }
    duck_block(plan, clips, start_frame, duck);
    let start_time = start_frame / (MIX_RATE as f64);
    let end_time = (start_frame + count) / (MIX_RATE as f64);
    for e in plan.events {
        if e.end_seconds <= start_time || e.start_seconds >= end_time { continue; }
        if e.clip < 0 || e.clip >= sources.len { continue; }
        let src = sources[e.clip];
        if src.at < 0 || src.len < 0 || src.at + src.len > pcm.len { continue; }
        let samples = pcm[src.at..src.at + src.len];
        let channels: i64 = clamp(src.channels, 1, 2);
        let max_index = samples.len / channels - 1;
        if max_index < 0 { continue; }
        let event_start = round_even(e.start_seconds * MIX_RATE);
        let event_end = round_even(e.end_seconds * MIX_RATE);
        let from = max(start_frame, event_start);
        let to = min(start_frame + count, event_end);
        if to <= from { continue; }
        let duration = max(1.0 / MIX_RATE, event_seconds(e));
        let fade_in = min(e.fade_in_seconds, duration);
        let fade_out = min(e.fade_out_seconds, duration);
        let source_rate: f64 = if src.sample_rate > 0 { src.sample_rate } else { MIX_RATE };
        let song = clips[e.clip].kind == RadioSimClipKind.Song;
        for frame in from..to {
            let local = frame - start_frame;
            let t = (frame - event_start) / (MIX_RATE as f64);
            if t < 0.0 || t >= duration { continue; }
            var fade = 1.0;
            if fade_in > 0.0 && t < fade_in { fade *= smooth(t / fade_in); }
            let remain = duration - t;
            if fade_out > 0.0 && remain < fade_out { fade *= smooth(remain / fade_out); }
            let pos = t * source_rate;
            let i0 = min(pos as! i64, max_index);
            let i1 = min(i0 + 1, max_index);
            let frac = pos - i0;
            let p0 = i0 * channels;
            let p1 = i1 * channels;
            let l = samples[p0] * (1.0 - frac) + samples[p1] * frac;
            let r = if channels == 1 { l } else { samples[p0 + 1] * (1.0 - frac) + samples[p1 + 1] * frac };
            var gain = fade / 32767.0;
            if song { gain *= duck[local]; }
            left[local] += (l * gain) as f32;
            right[local] += (r * gain) as f32;
        }
    }
}

// Mixes `frames` frames of the plan from `first`, in blocks, handing each
// chunk's interleaved stereo PCM to F(offset from first, pcm); F returns
// true to stop early (a cancel).
fn render_range<F>(plan: const RadioBroadcastPlan&, clips: const RadioSimClip[:], sources: const MixSource[:], pcm: const i16[:],
                   first: i64, frames: i64) -> bool {
    var left: f32[>..] = [];
    var right: f32[>..] = [];
    var duck: f32[>..] = [];
    var chunk: i16[>..] = [];
    var done: i64 = 0;
    while done < frames {
        let count = min(MIX_BLOCK, frames - done);
        left.resize(count, 0.0);
        right.resize(count, 0.0);
        duck.resize(count, 1.0);
        mix_block(plan, clips, sources, pcm, first + done, left, right, duck);
        chunk.clear();
        for i in count { chunk.push(to_pcm(left[i])); chunk.push(to_pcm(right[i])); }
        if F(done, chunk) { return false; }
        done += count;
    }
    return true;
}

fn render_blocks<F>(plan: const RadioBroadcastPlan&, clips: const RadioSimClip[:], sources: const MixSource[:], pcm: const i16[:]) -> bool {
    return render_range(plan, clips, sources, pcm, 0, mix_frames(plan.timeline_duration_seconds), F);
}

// GetEventsInWindow: whether the event plays at some time in [start, start + seconds).
fn in_window(e: RadioBroadcastEvent, start: f64, seconds: f64) -> bool {
    let s = max(0.0, start);
    return e.end_seconds > s && e.start_seconds < s + max(0.0, seconds);
}

// RenderWindow: `seconds` of the plan from `start` (cut at its end) as 48 kHz
// stereo, with the tuning static over its first 85 ms when `tuning`. F as
// for render_range; empty when cancelled or outside the plan.
fn render_window<F>(plan: const RadioBroadcastPlan&, clips: const RadioSimClip[:], sources: const MixSource[:], pcm: const i16[:],
                    start: f64, seconds: f64, tuning: bool, out: i16[>..]&) -> bool {
    out.clear();
    let first = mix_frames(max(0.0, start));
    let plan_frames = mix_frames(plan.timeline_duration_seconds);
    var frames = mix_frames(max(0.0, seconds));
    if first >= plan_frames || frames == 0 { return true; }
    frames = min(frames, plan_frames - first);
    let finished = render_range(plan, clips, sources, pcm, first, frames) { at, chunk =>
        out.append(chunk);
        F()
    };
    if !finished { out.clear(); return false; }
    if tuning { tuning_static(out); }
    return true;
}

let TUNING_SECONDS = 0.085;

// ApplyTuningStatic: a burst of high-passed white noise under a sine
// envelope over the first 85 ms, with the music fading in under it.
fn tuning_static(stereo: i16[:]) {
    let frames = min(stereo.len / 2, (MIX_RATE * TUNING_SECONDS) as! i64);
    var r = rng { 0x52414449 };
    var lp: f32 = 0.0;
    for i in frames {
        let t = i / (frames as f64);
        let env = sin(PI * t);
        let white = (r.rand_flt() * 2.0 - 1.0) as f32;
        lp = lp * 0.65 + white * 0.35;
        let burst = (white - lp) * (0.26 * env) as f32;
        let fade = smooth(t);
        let l = (stereo[i * 2] / 32767.0 * fade) as f32 + burst;
        let rr = (stereo[i * 2 + 1] / 32767.0 * fade) as f32 + burst * 0.92;
        stereo[i * 2] = to_pcm(l);
        stereo[i * 2 + 1] = to_pcm(rr);
    }
}

// Render: the whole plan as 48 kHz stereo.
fn render_mix(plan: const RadioBroadcastPlan&, clips: const RadioSimClip[:], sources: const MixSource[:], pcm: const i16[:]) -> DecodedAudio {
    var samples: i16[>..] = [];
    let done = render_blocks(plan, clips, sources, pcm) { at, chunk => samples.append(chunk); false };
    return DecodedAudio { channels: 2, sample_rate: MIX_RATE, stream_id: 0, samples: copy(samples) };
}

// The 44-byte header of a 16-bit stereo 48 kHz WAV holding `data_bytes`.
fn mix_wav_header(out: u8[>..]&, data_bytes: i64) {
    out.append("RIFF");
    put_le(out, (36 + data_bytes) as u64, 4);
    out.append("WAVEfmt ");
    put_le(out, 16, 4);
    put_le(out, 1, 2);
    put_le(out, 2, 2);
    put_le(out, MIX_RATE, 4);
    put_le(out, MIX_RATE * 4, 4);
    put_le(out, 4, 2);
    put_le(out, 16, 2);
    out.append("data");
    put_le(out, data_bytes as u64, 4);
}

fn put_le(out: u8[>..]&, v: u64, n: i64) { for i in n { out.push(((v >> (8 * i)) & 0xFF) as u8); } }

fn mix_data_bytes(plan: const RadioBroadcastPlan&) -> i64 { mix_frames(plan.timeline_duration_seconds) * 4 }
