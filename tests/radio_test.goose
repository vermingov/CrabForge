// AwcMarkerTests, RadioScheduleTests and RadioSimulatorTests: AWC cue
// markers, the config's radio schedule records, the JSON export and the
// offline radio simulator, on synthetic data.

import std;
import binary;
import core.bytes;
import core.hashing.joaat;
import core.awc.file;
import core.awc.decoder;
import core.awc.radio_metadata;
import core.awc.radio_schedule;
import core.awc.radio_export;
import core.awc.radio_sim;
import tests.check;
namespace radio_test;

fn put(b: u8[:], at: i64, v: u64, n: i64) { for i in n { b[at + i] = ((v >> (8 * i)) & 0xFF) as u8; } }

fn zeros(n: i64) -> u8[>..] {
    var b: u8[>..] = [];
    b.push_n(0, n);
    return b;
}

struct M { hash: u32, time: f32, value: u32, flags: u32 }

// BuildAwcWithMarkers: one stream with a format chunk (48000 samples at
// 48 kHz) and a 0xBD chunk of the markers plus `padding` stray bytes.
fn awc_with_markers(markers: const M[:], padding: i64) -> u8[>..] {
    let format_size = 10;
    let marker_size = markers.len * 16 + padding;
    let doff = 16 + 4 + 16;
    let format_at = doff;
    let marker_at = format_at + format_size;
    var buf = zeros(marker_at + marker_size);
    buf[..4].copy_from("ADAT");
    put(buf, 6, 0xFF20, 2);
    put(buf, 8, 1, 4);
    put(buf, 12, doff as u64, 4);
    put(buf, 16, 2 << 29, 4);
    put(buf, 20, (awc::TAG_FORMAT as u64) << 56 | (format_size as u64) << 28 | format_at as u64, 8);
    put(buf, 28, (awc::TAG_MARKERS as u64) << 56 | (marker_size as u64) << 28 | marker_at as u64, 8);
    put(buf, format_at, 48000, 4);
    put(buf, format_at + 8, 48000, 2);
    var time: u8[>..] = [];
    for m, i in markers {
        let at = marker_at + i * 16;
        put(buf, at, m.hash, 4);
        time.clear();
        binary::write_f32le(time, m.time);
        buf[at + 4..at + 8].copy_from(time);
        put(buf, at + 8, m.value, 4);
        put(buf, at + 12, m.flags, 4);
    }
    return buf;
}

fn test_markers() {
    let data = awc_with_markers([M { hash: hashing::joaat("BEAT"), time: 2.0, value: 0, flags: 0 },
                                 M { hash: hashing::joaat("DJ"), time: 0.0, value: 211000, flags: 0 },
                                 M { hash: 0xDEADBEEF, time: 0.0, value: 0, flags: 1 }], 0);
    let f, ok = awc::parse(data, data.len);
    check::that(ok, "markers awc parses");
    let tracks = awc::read_marker_tracks(f, data);
    check::eq(tracks.len, 1, "markers one track");
    for t in tracks {
        check::eq(t.stream_index, 0, "markers stream index");
        check::eq(t.sample_rate, 48000, "markers sample rate");
        check::that(abs(t.duration_seconds - 1.0) < 0.001, "markers duration");
        check::eq(t.markers.len, 3, "markers count");
        // Marker is fixed-size, so a track's markers index.
        if t.markers.len == 3 {
            check::that(awc::known_name(t.markers[0]) == "BEAT", "markers BEAT name");
            check::that(abs(t.markers[0].time_seconds - 2.0) < 0.001, "markers BEAT time");
            check::eq(t.markers[0].value, 0, "markers BEAT value");
            check::that(awc::known_name(t.markers[1]) == "DJ", "markers DJ name");
            check::eq(t.markers[1].value, 211000, "markers DJ value");
            check::eq(awc::known_name(t.markers[2]).len, 0, "markers unknown hash has no name");
            check::eq(t.markers[2].flags, 1, "markers flags");
        }
    }

    check::that(awc::marker_name(hashing::joaat("INTRO")) == "INTRO", "marker name INTRO");
    check::that(awc::marker_name(hashing::joaat("OUTRO")) == "OUTRO", "marker name OUTRO");
    check::that(awc::marker_name(hashing::joaat("CROSSFADE")) == "CROSSFADE", "marker name CROSSFADE");
    for n in ["INTRO_START", "INTRO_END", "OUTRO_START", "OUTRO_END"] {
        check::that(awc::marker_name(hashing::joaat(n)) == n, str("marker name ", n));
    }
    check::eq(awc::marker_name(0xDEADBEEF).len, 0, "marker name unknown");
    let m = awc::Marker { name_hash: hashing::joaat("DJ"), time_seconds: 0.0, raw_param: hashing::joaat("INTRO_START"), value: 123, flags: 0 };
    check::that(awc::param_name(m) == "INTRO_START", "marker param name");

    let padded = awc_with_markers([M { hash: hashing::joaat("BEAT"), time: 1.0, value: 0, flags: 0 }], 8);
    let pf, pok = awc::parse(padded, padded.len);
    let pt = awc::read_marker_tracks(pf, padded);
    var kept = 0;
    for t in pt { kept += t.markers.len; }
    check::that(pok && pt.len == 1 && kept == 1, "markers drop a partial record");
}

// --- schedule ------------------------------------------------------------------

// The config header, a data region (magic first) and an index of the records.
fn wrap(region: const u8[:], keys: const u32[:], offsets: const i64[:]) -> u8[>..] {
    let size = region.len;
    var out = zeros(8 + size + 20 + offsets.len * 8);
    put(out, 0, 1, 4);
    put(out, 4, size as u64, 4);
    out[8..8 + size].copy_from(region);
    let index_at = 8 + size;
    put(out, index_at, 4, 4);
    put(out, index_at + 8, 4, 4);
    put(out, index_at + 16, offsets.len as u64, 4);
    for off, i in offsets {
        put(out, index_at + 20 + i * 8, keys[i], 4);
        put(out, index_at + 24 + i * 8, off as u64, 4);
    }
    return out;
}

fn pool(name: const u8[:], group_id: u32, count: u32, kind_hint: u8) -> u8[>..] {
    var p = zeros(104);
    p[0] = 0x69;
    p[5..5 + name.len].copy_from(name);
    put(p, 72, group_id, 4);
    p[96] = kind_hint;
    put(p, 100, count, 4);
    return p;
}

struct E { name: const u8[:], value: u32 }

fn list(name: const u8[:], entries: const E[:]) -> u8[>..] {
    let count = entries.len + 1;
    var l = zeros(8 + count * 68);
    l[0] = 0x67;
    put(l, 6, count as u64, 2);
    l[8..8 + name.len].copy_from(name);
    put(l, 72, 7, 4);
    for e, i in entries {
        let at = 8 + (i + 1) * 68;
        l[at..at + e.name.len].copy_from(e.name);
        put(l, at + 64, e.value, 4);
    }
    return l;
}

fn region_of(parts: u8[:][:], offsets: i64[>..]&) -> u8[>..] {
    var region = zeros(4);
    put(region, 0, awc::CONFIG_MAGIC, 4);
    for p in parts { offsets.push(region.len); region.append(p); }
    return region;
}

fn schedule_config() -> u8[>..] {
    let a = pool("TEST_FM_SONGS", 0x1234, 2, 0x45);
    let b = pool("HOST_CHATTER", 0x2345, 3, 0x10);
    let l = list("TEST_FM_IDS", [E { name: "TEST_ID_A", value: 7 }, E { name: "TEST_ID_B", value: 9 }]);
    var offsets: i64[>..] = [];
    let region = region_of([a[..], b[..], l[..]], offsets);
    return wrap(region, [0xAAAA0001, 0xAAAA0002, 0xAAAA0003], offsets);
}

fn station_schedule_config() -> u8[>..] {
    var settings = zeros(76);
    settings[0] = 0x11;
    put(settings, 8, 0xB2, 4);
    var ids = zeros(20);
    ids[0] = 0x02;
    put(ids, 8, 2, 4);
    put(ids, 12, 0x2464, 4);
    put(ids, 16, 0x2465, 4);
    var cue = zeros(28);
    cue[0] = 0x13;
    put(cue, 8, 2, 4);
    put(cue, 16, 0x2464, 4);
    put(cue, 20, hashing::joaat("INTRO_START"), 4);
    put(cue, 24, 48000, 4);
    var offsets: i64[>..] = [];
    let region = region_of([settings[..], ids[..], cue[..]], offsets);
    return wrap(region, [hashing::joaat("Core.RadioStation.TEST_FM_MUSIC"), 0xAAAA0002, 0xAAAA0003], offsets);
}

fn test_schedule() {
    let config = schedule_config();
    let pools = awc::parse_named_pools(config);
    let lists = awc::parse_named_lists(config);
    check::eq(pools.len, 2, "schedule pool count");
    for p, i in pools {
        if i == 0 {
            check::that(p.name == "TEST_FM_SONGS", "schedule pool name");
            check::eq(p.count, 2, "schedule pool count field");
            check::that(p.kind == awc::RadioPoolKind.Songs, "schedule pool kind songs");
            check::eq(p.group_id, 0x1234, "schedule pool group id");
            check::eq(p.kind_hint, 0x45, "schedule pool kind hint");
        } else {
            check::that(p.name == "HOST_CHATTER", "schedule second pool name");
            check::that(p.kind == awc::RadioPoolKind.Host, "schedule pool kind host");
        }
    }
    check::eq(lists.len, 1, "schedule list count");
    for l in lists {
        check::that(l.name == "TEST_FM_IDS", "schedule list name");
        check::eq(l.header_value, 7, "schedule list header");
        check::eq(l.entries.len, 2, "schedule list entries");
        for e, i in l.entries {
            if i == 0 {
                check::that(e.name == "TEST_ID_A", "schedule list entry name");
                check::eq(e.value, 7, "schedule list entry value");
            }
        }
    }

    let s = awc::parse_schedule(config, "Core.RadioStation.TEST_FM\nCore.RadioStation.OTHER");
    check::eq(s.stations.len, 2, "schedule stations");
    check::eq(s.station_pools.len, 2, "schedule station pools");
    for sp, i in s.station_pools {
        if i == 0 {
            check::that(sp.station.display_name == "Test FM", "schedule station name");
            check::eq(sp.pools.len, 1, "schedule station pool");
            for p in sp.pools { check::that(p.name == "TEST_FM_SONGS", "schedule station pool name"); }
            check::eq(sp.lists.len, 1, "schedule station list");
        } else {
            check::that(sp.station.display_name == "Other", "schedule other name");
            check::eq(sp.pools.len, 0, "schedule other has no pools");
        }
    }
    check::eq(s.unassigned_pools.len, 1, "schedule unassigned");
    for p in s.unassigned_pools { check::that(p.name == "HOST_CHATTER", "schedule unassigned name"); }

    let empty = awc::parse_schedule(config, "");
    check::eq(empty.stations.len, 0, "schedule without registry has no stations");
    check::eq(empty.unassigned_pools.len, 2, "schedule without registry leaves every pool unassigned");
    check::eq(awc::parse_named_pools(config[..40]).len, 0, "schedule cut config");
}

fn check_class(name: const u8[:], want: awc::RadioPoolKind) {
    check::that(awc::classify_pool_name(name) == want, str("pool kind of ", name));
}

fn test_pool_kinds() {
    check_class("SONGS", awc::RadioPoolKind.Songs);
    check_class("SONGS_W_TRANSITIONS", awc::RadioPoolKind.SongsWithTransitions);
    check_class("FULL_SONG_RADIO", awc::RadioPoolKind.FullSongRadio);
    check_class("RADIO_PRE-SONG", awc::RadioPoolKind.PreSong);
    check_class("HOST_CHATTER", awc::RadioPoolKind.Host);
    check_class("ADS", awc::RadioPoolKind.Ads);
    check_class("NEWS", awc::RadioPoolKind.News);
    check_class("WEATHER", awc::RadioPoolKind.Weather);
    check_class("TEST_JINGLE", awc::RadioPoolKind.Jingles);
    check_class("TEST_ID_01", awc::RadioPoolKind.Idents);
    check_class("TEST_UNKNOWN", awc::RadioPoolKind.Other);
    check_class("", awc::RadioPoolKind.Other);
}

fn test_station_schedules() {
    let config = station_schedule_config();
    let cues = awc::parse_track_cues(config);
    check::eq(cues.len, 1, "cue table count");
    for c in cues {
        check::eq(c.sound_id, 0x2464, "cue table sound id");
        check::eq(c.cues.len, 1, "cue table pairs");
        if c.cues.len == 1 {
            check::eq(c.cues[0].marker_hash, hashing::joaat("INTRO_START"), "cue pair hash");
            check::eq(c.cues[0].sample_offset, 48000, "cue pair offset");
        }
    }
    let schedules = awc::parse_station_schedules(config, "Core.RadioStation.TEST_FM");
    check::eq(schedules.len, 1, "station schedule count");
    for s in schedules {
        check::eq(s.lists.len, 1, "station schedule lists");
        for l in s.lists {
            check::that(l.type_name == "MUSIC", "station list type");
            check::eq(l.group_id, 0xB2, "station list group");
            let want: u32[2] = [0x2464, 0x2465];
            check::that(l.sound_ids[..] == want[..], "station list sound ids");
        }
        check::eq(s.tracks.len, 1, "station cue tracks");
        for t in s.tracks { check::eq(t.sound_id, 0x2464, "station cue track sound id"); }
    }
    check::eq(awc::parse_station_schedules(config, "").len, 0, "station schedules need a registry");
}

fn test_export() {
    let s = awc::parse_schedule(schedule_config(), "Core.RadioStation.TEST_FM");
    var no_schedules: awc::RadioStationSchedule[>..] = [];
    var no_cues: awc::RadioTrackCue[>..] = [];
    var text: u8[>..] = [];
    awc::metadata_json(text, s, no_schedules, no_cues);
    check::that(find(text, "crabforge-radio-metadata-v1") >= 0, "export format");
    check::that(find(text, "TEST_FM_SONGS") >= 0, "export pool name");
    check::that(find(text, ":\\\\") < 0, "export has no paths");
    check::that(find(text, "\"kind\": \"Songs\"") >= 0, "export pool kind as text");
    check::that(find(text, "\"cues\": []") >= 0, "export empty array");

    var markers: awc::Marker[>..] = [];
    markers.push(awc::Marker { name_hash: hashing::joaat("BEAT"), time_seconds: 1.0, raw_param: 0, value: 0, flags: 0 });
    var sources: awc::RadioCueSource[>..] = [];
    sources.push(awc::RadioCueSource { source: "synthetic@0x0",
                                       track: awc::MarkerTrack { stream_index: 0, sample_rate: 48000, duration_seconds: 1.0,
                                                                 markers: copy(markers) } });
    var cue: u8[>..] = [];
    awc::cue_json(cue, sources);
    check::that(find(cue, "crabforge-radio-metadata-v1") >= 0, "cue export format");
    check::that(find(cue, "\"knownName\": \"BEAT\"") >= 0, "cue export marker name");
    check::that(find(cue, "synthetic@0x0") >= 0, "cue export source");
    check::that(find(cue, "\"timeSeconds\": 1,") >= 0, "cue export whole seconds as .NET writes them");
    check::that(find(cue, "paramName") < 0, "cue export leaves out a null param name");
}

// --- simulator -----------------------------------------------------------------

struct Cue { name: const u8[:], seconds: f64 }

// Markers: DJ markers carrying each cue's name hash and sample offset.
fn markers(cues: const Cue[:]) -> awc::MarkerTrack {
    var ms: awc::Marker[>..] = [];
    var last = 0.0;
    for c in cues {
        ms.push(awc::Marker { name_hash: hashing::joaat("DJ"), time_seconds: 0.0, raw_param: hashing::joaat(c.name),
                              value: awc::round_even(c.seconds * 48000.0) as u32, flags: 0 });
        last = max(last, c.seconds);
    }
    return awc::MarkerTrack { stream_index: 0, sample_rate: 48000, duration_seconds: last + 1.0, markers: copy(ms) };
}

fn clip(kind: awc::RadioSimClipKind, seconds: f64) -> awc::RadioSimClip { awc::RadioSimClip { kind: kind, duration_seconds: seconds } }

fn only_hosts(target: f64, seed: u64) -> awc::RadioSimOptions {
    awc::RadioSimOptions { target_duration_seconds: target, host_every_n_songs: 1, ident_every_n_songs: 0, ad_every_n_songs: 0,
                           news_every_n_songs: 0, seed: seed, .. }
}

fn host_event(p: const awc::RadioBroadcastPlan&, clips: const awc::RadioSimClip[:]) -> awc::RadioBroadcastEvent, i64 {
    var found = default<awc::RadioBroadcastEvent>();
    var n = 0;
    for e in p.events { if clips[e.clip].kind == awc::RadioSimClipKind.Host { found = e; n++; } }
    return found, n;
}

fn test_host_placement() {
    var clips: awc::RadioSimClip[>..] = [];
    clips.push(clip(awc::RadioSimClipKind.Song, 30.0));
    clips.push(clip(awc::RadioSimClipKind.Host, 4.0));
    var h = awc::RadioSimHistory { .. };
    let p = awc::build_plan(clips, "", only_hosts(30.0, 7), h) { i =>
        markers([Cue { name: "INTRO_START", seconds: 5.0 }, Cue { name: "INTRO_END", seconds: 15.0 },
                 Cue { name: "OUTRO_START", seconds: 20.0 }, Cue { name: "OUTRO_END", seconds: 28.0 }])
    };
    let e, n = host_event(p, clips);
    check::eq(n, 1, "sim one host");
    check::that(e.ducks_music, "sim host ducks music");
    check::that(e.start_seconds >= 5.0 && e.start_seconds <= 15.0 && e.end_seconds >= 5.0 && e.end_seconds <= 15.0,
                "sim host inside the intro window");

    var outro: awc::RadioSimClip[>..] = [];
    outro.push(clip(awc::RadioSimClipKind.Song, 30.0));
    outro.push(clip(awc::RadioSimClipKind.Host, 4.0));
    var h2 = awc::RadioSimHistory { .. };
    let p2 = awc::build_plan(outro, "", only_hosts(30.0, 3), h2) { i =>
        markers([Cue { name: "OUTRO_START", seconds: 20.0 }, Cue { name: "OUTRO_END", seconds: 28.0 }])
    };
    let e2, n2 = host_event(p2, outro);
    check::eq(n2, 1, "sim one outro host");
    check::that(e2.start_seconds >= 20.0 && e2.start_seconds <= 28.0 && e2.end_seconds >= 20.0 && e2.end_seconds <= 28.0,
                "sim host falls back to the outro window");
}

fn test_history() {
    var clips: awc::RadioSimClip[>..] = [];
    for k in 3 { clips.push(clip(awc::RadioSimClipKind.Song, 5.0)); }
    for k in 2 { clips.push(clip(awc::RadioSimClipKind.Host, 1.0)); }
    var o = only_hosts(120.0, 123);
    o.crossfade_seconds = 0.0;
    o.history_size = 3;
    var h = awc::RadioSimHistory { size: 3, .. };
    let p = awc::build_plan(clips, "", o, h, awc::no_markers);
    var song_ids: i64[>..] = [];
    var host_ids: i64[>..] = [];
    for e in p.events {
        if clips[e.clip].kind == awc::RadioSimClipKind.Song { song_ids.push(e.clip); } else { host_ids.push(e.clip); }
    }
    check::that(song_ids.len > 3, "sim history plays several songs");
    check::that(host_ids.len > 2, "sim history plays several hosts");
    var repeats = 0;
    for i in 1..song_ids.len { if song_ids[i] == song_ids[i - 1] { repeats++; } }
    for i in 1..host_ids.len { if host_ids[i] == host_ids[i - 1] { repeats++; } }
    check::eq(repeats, 0, "sim history prevents immediate repeats");
}

fn test_crossfade() {
    var clips: awc::RadioSimClip[>..] = [];
    for k in 3 { clips.push(clip(awc::RadioSimClipKind.Song, 10.0)); }
    let o = awc::RadioSimOptions { target_duration_seconds: 30.0, crossfade_seconds: 2.0, host_every_n_songs: 0, ident_every_n_songs: 0,
                                   ad_every_n_songs: 0, news_every_n_songs: 0, seed: 5, .. };
    var h = awc::RadioSimHistory { .. };
    let p = awc::build_plan(clips, "", o, h, awc::no_markers);
    check::that(p.events.len >= 2, "sim crossfade plays two songs");
    if p.events.len >= 2 {
        check::that(p.events[1].start_seconds < p.events[0].end_seconds, "sim songs overlap");
        check::that(abs(p.events[1].fade_in_seconds - 2.0) < 0.001, "sim crossfade length");
    }

    var separated: awc::RadioSimClip[>..] = [];
    separated.push(clip(awc::RadioSimClipKind.Song, 10.0));
    separated.push(clip(awc::RadioSimClipKind.Song, 10.0));
    separated.push(clip(awc::RadioSimClipKind.Ident, 2.0));
    let so = awc::RadioSimOptions { target_duration_seconds: 30.0, host_every_n_songs: 0, ident_every_n_songs: 1, ad_every_n_songs: 0,
                                    news_every_n_songs: 0, seed: 9, .. };
    var sh = awc::RadioSimHistory { .. };
    let sp = awc::build_plan(separated, "", so, sh, awc::no_markers);
    var gapless = true;
    for e, i in sp.events {
        if i > 0 && e.start_seconds < sp.events[i - 1].end_seconds - 0.0001 { gapless = false; }
    }
    check::that(gapless, "sim an ident between songs stops the overlap");

    var talk: awc::RadioSimClip[>..] = [];
    talk.push(clip(awc::RadioSimClipKind.Host, 3.0));
    talk.push(clip(awc::RadioSimClipKind.Ad, 5.0));
    let to = awc::RadioSimOptions { target_duration_seconds: 20.0, seed: 1, .. };
    var th = awc::RadioSimHistory { .. };
    let tp = awc::build_plan(talk, "", to, th, awc::no_markers);
    check::that(tp.events.len > 0 && tp.timeline_duration_seconds >= 20.0, "sim without songs plays the rest back to back");
    let bad = awc::RadioSimOptions { target_duration_seconds: -1.0, .. };
    var bh = awc::RadioSimHistory { .. };
    check::eq(awc::build_plan(clips, "", bad, bh, awc::no_markers).events.len, 0, "sim negative target gives an empty plan");
}

// A constant tone appended to `pcm`, as the mixer's source for one clip.
fn tone(pcm: i16[>..]&, rate: i32, seconds: f64, amplitude: f64, channels: i32) -> awc::MixSource {
    let frames = awc::round_even(rate * seconds);
    let at = pcm.len;
    pcm.push_n(awc::round_even(clamp(amplitude, -1.0, 1.0) * 32767.0) as i16, frames * channels);
    return awc::MixSource { channels: channels, sample_rate: rate, at: at, len: pcm.len - at };
}

fn plan_of(events: const awc::RadioBroadcastEvent[:], o: awc::RadioSimOptions) -> awc::RadioBroadcastPlan {
    var end = 0.0;
    for e in events { end = max(end, e.end_seconds); }
    return awc::RadioBroadcastPlan { timeline_duration_seconds: end, options: o, events: events };
}

fn event(start: f64, end: f64, c: i64, fade: f64, ducks: bool) -> awc::RadioBroadcastEvent {
    awc::RadioBroadcastEvent { start_seconds: start, end_seconds: end, clip: c, fade_in_seconds: fade, fade_out_seconds: fade,
                               ducks_music: ducks }
}

fn test_render() {
    var clips: awc::RadioSimClip[>..] = [];
    clips.push(clip(awc::RadioSimClipKind.Song, 1.0));
    var pcm: i16[>..] = [];
    var sources: awc::MixSource[>..] = [];
    sources.push(tone(pcm, 24000, 1.0, 0.25, 1));
    let p = plan_of([event(0.0, 1.0, 0, 0.0, false)], awc::RadioSimOptions { .. });
    let mix = awc::render_mix(p, clips, sources, pcm);
    check::eq(mix.channels, 2, "render stereo");
    check::eq(mix.sample_rate, 48000, "render 48 kHz");
    check::eq(mix.samples.len, 96000, "render length");
    var any = false;
    for v in mix.samples { if v != 0 { any = true; } }
    check::that(any, "render has sound");
    check::that(mix.samples.len > 1 && mix.samples[0] == mix.samples[1], "render upmixes mono");

    var duck_clips: awc::RadioSimClip[>..] = [];
    duck_clips.push(clip(awc::RadioSimClipKind.Song, 2.0));
    duck_clips.push(clip(awc::RadioSimClipKind.Host, 0.5));
    var duck_pcm: i16[>..] = [];
    var duck_sources: awc::MixSource[>..] = [];
    duck_sources.push(tone(duck_pcm, 48000, 2.0, 0.25, 2));
    duck_sources.push(tone(duck_pcm, 48000, 0.5, 0.0, 2));
    let o = awc::RadioSimOptions { music_duck_gain: 0.38, duck_fade_seconds: 0.05, .. };
    let alone = plan_of([event(0.0, 2.0, 0, 0.0, false)], o);
    let talked = plan_of([event(0.0, 2.0, 0, 0.0, false), event(0.5, 1.0, 1, 0.0, true)], o);
    let plain = awc::render_mix(alone, duck_clips, duck_sources, duck_pcm);
    let ducked = awc::render_mix(talked, duck_clips, duck_sources, duck_pcm);
    let at = 36000 * 2;
    check::that(abs(ducked.samples[at] as i64) * 10 < abs(plain.samples[at] as i64) * 6, "render ducks music under a host");
}

fn test_wav() {
    var clips: awc::RadioSimClip[>..] = [];
    clips.push(clip(awc::RadioSimClipKind.Song, 1.0));
    var pcm: i16[>..] = [];
    var sources: awc::MixSource[>..] = [];
    sources.push(tone(pcm, 48000, 1.0, 0.5, 2));
    let p = plan_of([event(0.0, 1.0, 0, 0.1, false)], awc::RadioSimOptions { .. });
    var wav: u8[>..] = [];
    awc::mix_wav_header(wav, awc::mix_data_bytes(p));
    let done = awc::render_blocks(p, clips, sources, pcm) { at, chunk =>
        for v in chunk { let u = (v as i64) & 0xFFFF; wav.push((u & 0xFF) as u8); wav.push((u >> 8) as u8); }
        false
    };
    check::that(done, "wav render finished");
    check::that(wav.len > 44 && wav[..4] == "RIFF" && wav[8..12] == "WAVE", "wav header");
    check::eq(bytes::u32le(wav, 40) as i64, wav.len - 44, "wav data size");
    var any = false;
    for b in wav[44..] { if b != 0 { any = true; } }
    check::that(any, "wav has sound");
}

// RenderWindow_extracts_requested_slice_and_applies_tuning_static.
fn test_window() {
    var clips: awc::RadioSimClip[>..] = [];
    clips.push(clip(awc::RadioSimClipKind.Song, 10.0));
    var pcm: i16[>..] = [];
    var sources: awc::MixSource[>..] = [];
    sources.push(tone(pcm, 48000, 10.0, 16000.0 / 32767.0, 2));
    let p = plan_of([event(0.0, 10.0, 0, 0.0, false)], awc::RadioSimOptions { .. });
    var plain: i16[>..] = [];
    var zapped: i16[>..] = [];
    let a = awc::render_window(p, clips, sources, pcm, 3.0, 2.0, false, plain) { false };
    let b = awc::render_window(p, clips, sources, pcm, 3.0, 2.0, true, zapped) { false };
    check::that(a && b, "window rendered");
    check::eq(plain.len, 2 * 48000 * 2, "window is the requested two seconds of stereo");
    check::eq(zapped.len, plain.len, "static keeps the length");
    var any = false;
    for v in plain { if v != 0 { any = true; } }
    check::that(any, "window has sound");
    check::that(plain[..2000] != zapped[..2000], "tuning static changes the start");
    check::that(plain[20000..] == zapped[20000..], "and only the first 85 ms");
    var tail: i16[>..] = [];
    let c = awc::render_window(p, clips, sources, pcm, 9.0, 60.0, false, tail) { false };
    check::eq(tail.len, 48000 * 2, "a window is cut at the plan's end");
    var none: i16[>..] = [];
    let d = awc::render_window(p, clips, sources, pcm, 12.0, 5.0, false, none) { false };
    check::eq(none.len, 0, "a window past the end is empty");
    var stopped: i16[>..] = [];
    check::that(!awc::render_window(p, clips, sources, pcm, 0.0, 5.0, false, stopped) { true }, "a window can be cancelled");
    check::that(awc::in_window(event(1.0, 4.0, 0, 0.0, false), 3.0, 2.0), "an event running into the window is in it");
    check::that(!awc::in_window(event(1.0, 3.0, 0, 0.0, false), 3.0, 2.0), "an event ending at its start is not");
    check::that(!awc::in_window(event(5.0, 8.0, 0, 0.0, false), 3.0, 2.0), "nor one starting at its end");
}

// Planner_prefers_song_specific_host_clip_when_ForSong_matches.
fn test_song_host() {
    let text = "Midnight DriveGeneric HostSpecific Intro";
    var clips: awc::RadioSimClip[>..] = [];
    clips.push(awc::RadioSimClip { kind: awc::RadioSimClipKind.Song, duration_seconds: 60.0, label: awc::SimText { at: 0, len: 14 }, .. });
    clips.push(awc::RadioSimClip { kind: awc::RadioSimClipKind.Host, duration_seconds: 4.0, label: awc::SimText { at: 14, len: 12 }, .. });
    clips.push(awc::RadioSimClip { kind: awc::RadioSimClipKind.Host, duration_seconds: 4.0, label: awc::SimText { at: 26, len: 14 },
                                   for_song: awc::SimText { at: 0, len: 14 } });
    let seeds: u64[4] = [42, 1, 7, 99];
    for seed in seeds {
        var h = awc::RadioSimHistory { .. };
        let p = awc::build_plan(clips, text, awc::RadioSimOptions { target_duration_seconds: 50.0, host_every_n_songs: 1, seed: seed, .. }, h,
                                awc::no_markers);
        let e, n = host_event(p, clips);
        check::eq(n, 1, "song host: one host line");
        check::eq(e.clip, 2, str("song host: the line made for the song wins, seed ", seed));
    }
    check::that(awc::contains_ci("Midnight Drive (Remix)", "midnight drive"), "song host: names compare ignoring case");
}

fn ::test_radio() {
    radio_test::test_markers();
    radio_test::test_schedule();
    radio_test::test_pool_kinds();
    radio_test::test_station_schedules();
    radio_test::test_export();
    radio_test::test_host_placement();
    radio_test::test_history();
    radio_test::test_crossfade();
    radio_test::test_render();
    radio_test::test_wav();
    radio_test::test_window();
    radio_test::test_song_host();
}
