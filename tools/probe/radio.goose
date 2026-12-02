// The radio metadata exports of 0.10.0: radio-export (the config's station
// schedule as JSON) and awc-export (one AWC's cue markers as JSON).

import std;
import os;
import core.carve.kind;
import core.carve.carver;
import core.index.asset_category;
import core.index.game_index;
import core.index.cache;
import core.awc.file;
import core.awc.radio_metadata;
import core.awc.radio_schedule;
import core.awc.radio_export;
import tools.probe.common;
namespace probe;

fn in_audio_rpf(i: i64) -> bool {
    var a: u8[>..] = [];
    a.append(archive_of(i));
    to_lower(a);
    return a == "audio.rpf";
}

// The rows matching F, largest first (OrderByDescending(Size)), at most `take`.
fn largest<F>(take: i64) -> i64[>..] {
    var rows: i64[>..] = [];
    for e, i in ix.entries { if F(e, i) { rows.push(i); } }
    stable_sort(rows) { x, y => ix.entries[x].size > ix.entries[y].size };
    if rows.len > take { rows.resize(take); }
    return rows;
}

// Writes `text` to `path`, creating its folder (Directory.CreateDirectory).
fn write_text(path: const u8[:], text: const u8[:]) -> bool {
    var cut = path.len - 1;
    while cut > 0 && path[cut] != '/' && path[cut] != '\\' { cut--; }
    if cut > 0 { index::make_dirs(path[..cut]); }
    return write_file(path, text);
}

fn cmd_radio_export(a: const u8[:][:]) -> i32 {
    load_index(a[1]);
    let out = a[2];
    var registry: u8[>..] = [];
    let texts = largest(40) { e, i =>
        let text_kind = match e.kind { Text => true, _ => false };
        let ui = match e.category { UiText => true, _ => false };
        text_kind && ui && in_audio_rpf(i)
    };
    var data: u8[>..] = [];
    for i in texts {
        data.clear();
        if read_all(i, data) && awc::parse_station_registry(data).len > 0 {
            registry.append(data);
            break;
        }
    }

    let blobs = largest(32) { e, i =>
        let binary = match e.category { Binary => true, _ => false };
        binary && in_audio_rpf(i) && e.size >= 64 * 1024 && e.size <= 64 * 1024 * 1024
    };
    var best: i64 = -1;
    var best_pools = 0;
    var best_data: u8[>..] = [];
    for i in blobs {
        data.clear();
        if !read_all(i, data) { continue; }
        let n = awc::parse_named_pools(data).len;
        if n <= best_pools { continue; }
        best_pools = n;
        best = i;
        best_data.clear();
        best_data.append(data);
    }
    if best < 0 {
        print("no indexed config with named pools found");
        return 1;
    }

    let schedule = awc::parse_schedule(best_data, registry);
    let schedules = awc::parse_station_schedules(best_data, registry);
    let cues = awc::parse_track_cues(best_data);
    var json: u8[>..] = [];
    awc::metadata_json(json, schedule, schedules, cues);
    if !write_text(out, json) { return fail(str("Cannot write '", out, "'.")); }

    print("config ", name_of(best), ": stations ", schedule.stations.len, ", pools ", schedule.pools.len, ", lists ",
          schedule.lists.len);
    var kinds: awc::RadioPoolKind[>..] = [];
    for p in schedule.pools { kinds.push(p.kind); }
    for k in [awc::RadioPoolKind.Songs, awc::RadioPoolKind.SongsWithTransitions, awc::RadioPoolKind.FullSongRadio,
              awc::RadioPoolKind.PreSong, awc::RadioPoolKind.Host, awc::RadioPoolKind.Ads, awc::RadioPoolKind.Idents,
              awc::RadioPoolKind.Jingles, awc::RadioPoolKind.News, awc::RadioPoolKind.Weather, awc::RadioPoolKind.Other] {
        var n = 0;
        for x in kinds { if x == k { n++; } }
        if n == 0 { continue; }
        var line: u8[>..] = [];
        line.append("  ");
        align(line, awc::pool_kind_name(k), -20);
        line.push(' ');
        align(line, n0s(n), 6);
        print(line);
    }
    var matched = 0;
    for sp in schedule.station_pools { matched += sp.pools.len; }
    print("station-matched pools ", n0s(matched), ", unassigned ", n0s(schedule.unassigned_pools.len));
    var lists = 0;
    var tracks = 0;
    for s in schedules { lists += s.lists.len; tracks += s.tracks.len; }
    print("native station lists ", n0s(lists), ", cue tables ", n0s(cues.len), ", station cue tracks ", n0s(tracks));
    print("wrote ", out);
    return 0;
}

// The hex offset of awc-export, with or without "0x".
fn parse_offset(s: const u8[:]) -> u64, bool {
    let t = if s.len >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') { s[2..] } else { s };
    if t.len == 0 { return 0, false; }
    return parse_uint(t, 16);
}

fn cmd_awc_export(a: const u8[:][:]) -> i32 {
    let archive = a[2];
    let offset, ok = parse_offset(a[3]);
    if !ok { return fail("offset must be hex"); }
    let out = a[4];
    var path: u8[>..] = [];
    path.append(a[1]);
    if path.len > 0 && path[path.len - 1] != '/' && path[path.len - 1] != '\\' { path.push('/'); }
    path.append(archive);
    let size = carve::file_size(path);
    if size == 0 { return fail(str("Cannot read '", path, "'.")); }
    if offset >= size { print("not an AWC at this offset"); return 1; }
    let remaining = (size - offset) as i64;
    var header: u8[>..] = [];
    read_file(path, offset as i64, min(remaining, 1 << 20), header);
    let hf, hok = awc::parse(header, remaining);
    if !hok {
        print("not an AWC at this offset");
        return 1;
    }
    let extent = hf.extent;
    if extent <= 0 || extent > 128 * 1024 * 1024 || extent > remaining {
        print("invalid or too-large AWC extent ", n0s(extent));
        return 1;
    }
    var data: u8[>..] = [];
    let got = read_file(path, offset as i64, extent, data);
    let f, fok = awc::parse(data, data.len);
    if got != extent || !fok {
        print("short or invalid AWC payload");
        return 1;
    }
    var source: u8[>..] = [];
    source.append(archive);
    source.append("@0x");
    hex(source, offset);
    var cues: awc::RadioCueSource[>..] = [];
    var markers = 0;
    for t in awc::read_marker_tracks(f, data) {
        markers += t.markers.len;
        cues.push(awc::RadioCueSource { source: copy(source), track: copy(t) });
    }
    var json: u8[>..] = [];
    awc::cue_json(json, cues);
    if !write_text(out, json) { return fail(str("Cannot write '", out, "'.")); }
    print("wrote ", out, ": ", cues.len, " track(s), ", markers, " marker(s)");
    for c in cues {
        print("  stream ", c.track.stream_index, ": ", fs(c.track.duration_seconds, 2), "s @ ", c.track.sample_rate, " Hz, ",
              c.track.markers.len, " marker(s)");
    }
    return 0;
}
