// The radio schedule records of the indexed game config: named pools
// (kind 0x69), named lists (0x67), cue tables (0x13) and the native station
// settings (0x11) with their sound-id lists (0x02 / 0x8F). The record
// layouts are observed, not documented; each parser skips what does not fit.

import std;
import dictionary;
import core.bytes;
import core.hashing.joaat;
import core.awc.radio_metadata;
namespace awc;

enum RadioPoolKind { Songs, SongsWithTransitions, FullSongRadio, PreSong, Host, Ads, Idents, Jingles, News, Weather, Other }

struct RadioNamedPool { key: u32, name: u8[], count: i32, group_id: u32, flags: u32, kind_hint: u8, kind: RadioPoolKind }
struct RadioNamedListEntry { name: u8[], value: u32 }
struct RadioNamedList { key: u32, name: u8[], header_value: u32, entries: RadioNamedListEntry[] }
struct RadioCuePair { marker_hash: u32, sample_offset: u32 }
struct RadioTrackCue { key: u32, sound_id: u32, cues: RadioCuePair[] }
struct RadioStationTrackList { settings_key: u32, list_key: u32, list_kind: u8, type_name: u8[], group_id: u32, sound_ids: u32[] }
struct RadioStationSchedule { station: RadioStation, lists: RadioStationTrackList[], tracks: RadioTrackCue[] }

struct RadioStationPools { station: RadioStation, pools: RadioNamedPool[], lists: RadioNamedList[] }

struct RadioSchedule {
    stations: RadioStation[],
    pools: RadioNamedPool[],
    lists: RadioNamedList[],
    station_pools: RadioStationPools[],
    unassigned_pools: RadioNamedPool[],
}

fn pool_kind_name(k: RadioPoolKind) -> const u8[:] {
    match k {
        Songs => "Songs",
        SongsWithTransitions => "SongsWithTransitions",
        FullSongRadio => "FullSongRadio",
        PreSong => "PreSong",
        Host => "Host",
        Ads => "Ads",
        Idents => "Idents",
        Jingles => "Jingles",
        News => "News",
        Weather => "Weather",
        Other => "Other",
    }
}

// ReadFixedString: up to `max_len` bytes at `offset`, cut at the first NUL,
// decoded as Encoding.ASCII did (bytes above 0x7F become '?') and trimmed.
fn read_fixed_string(span: const u8[:], offset: i64, max_len: i64) -> u8[>..] {
    var s: u8[>..] = [];
    if offset < 0 || offset >= span.len { return s; }
    let field = span[offset..offset + min(max_len, span.len - offset)];
    var end = position(field, 0);
    if end < 0 { end = field.len; }
    for c in trim(field[..end]) { s.push(if c > 0x7F { '?' } else { c }); }
    return s;
}

fn printable(name: const u8[:]) -> bool {
    for c in name { if c < 0x20 || c > 0x7E { return false; } }
    return true;
}

// Kind 0x69, 104 bytes: name at +5 (64 bytes), group id at +0x48, flags at
// +0x4C, kind hint at +0x60, count at +0x64.
fn parse_named_pools(game_config: const u8[:]) -> RadioNamedPool[>..] {
    var result: RadioNamedPool[>..] = [];
    let records, ok = try_parse_indexed_config(game_config);
    if !ok { return result; }
    for r in records {
        if r.kind != 0x69 || r.length < 104 { continue; }
        let span = game_config[r.data_offset..r.data_offset + r.length];
        let name = read_fixed_string(span, 5, 64);
        if name.len < 1 || !printable(name) { continue; }
        let count = bytes::u32le(span, 100) as! i32;
        if count < 0 { continue; }
        result.push(RadioNamedPool { key: r.key, name: copy(name), count: count, group_id: bytes::u32le(span, 72),
                                     flags: bytes::u32le(span, 76), kind_hint: span[96], kind: classify_pool_name(name) });
    }
    return result;
}

// Kind 0x67: u16 element count at +6, the list's 64-byte name at +8, then
// count-1 entries of a 64-byte name and a u32 value (68 bytes each).
fn parse_named_lists(game_config: const u8[:]) -> RadioNamedList[>..] {
    var result: RadioNamedList[>..] = [];
    let records, ok = try_parse_indexed_config(game_config);
    if !ok { return result; }
    var entries: RadioNamedListEntry[>..] = [];
    for r in records {
        if r.kind != 0x67 || r.length < 8 { continue; }
        let span = game_config[r.data_offset..r.data_offset + r.length];
        let count: i64 = bytes::u16le(span, 6);
        if count < 1 || 8 + count * 68 > span.len { continue; }
        let list_name = read_fixed_string(span, 8, 64);
        if list_name.len < 1 || !printable(list_name) { continue; }
        entries.clear();
        for i in 1..count {
            let at = 8 + i * 68;
            let entry_name = read_fixed_string(span, at, 64);
            if entry_name.len == 0 { continue; }
            entries.push(RadioNamedListEntry { name: copy(entry_name), value: bytes::u32le(span, at + 64) });
        }
        let header: u32 = if span.len >= 0x4C { bytes::u32le(span, 0x48) } else { 0 };
        result.push(RadioNamedList { key: r.key, name: copy(list_name), header_value: header, entries: copy(entries) });
    }
    return result;
}

fn parse_schedule(game_config: const u8[:], registry_text: const u8[:]) -> RadioSchedule {
    var stations: RadioStation[>..] = [];
    if trim(registry_text).len > 0 { stations = parse_station_registry(registry_text); }
    let pools = parse_named_pools(game_config);
    let lists = parse_named_lists(game_config);
    var station_pools: RadioStationPools[>..] = [];
    var assigned = dictionary<u32, bool> {};
    var p: RadioNamedPool[>..] = [];
    var l: RadioNamedList[>..] = [];
    for s in stations {
        p.clear();
        l.clear();
        for pool in pools { if record_targets_station(pool.name, s) { p.push(copy(pool)); assigned.insert(pool.key, true); } }
        for list in lists { if record_targets_station(list.name, s) { l.push(copy(list)); } }
        station_pools.push(RadioStationPools { station: copy(s), pools: copy(p), lists: copy(l) });
    }
    var unassigned: RadioNamedPool[>..] = [];
    for pool in pools { if !assigned.contains(pool.key) { unassigned.push(copy(pool)); } }
    return RadioSchedule { stations: copy(stations), pools: copy(pools), lists: copy(lists),
                           station_pools: copy(station_pools), unassigned_pools: copy(unassigned) };
}

// Kind 0x13: a 12-byte header with the pair count at +8, then pairs of
// (u32 marker hash, u32 sample offset); the first pair is (0, sound id).
fn track_cue(game_config: const u8[:], r: IndexedConfigRecord) -> RadioTrackCue, bool {
    var cues: RadioCuePair[>..] = [];
    if r.kind != 0x13 || r.length < 20 { return RadioTrackCue { .. }, false; }
    let span = game_config[r.data_offset..r.data_offset + r.length];
    let count: i64 = bytes::u32le(span, 8) as! i32;
    if count < 1 || count > 100000 || 12 + count * 8 > span.len { return RadioTrackCue { .. }, false; }
    if bytes::u32le(span, 12) != 0 { return RadioTrackCue { .. }, false; }
    for i in 1..count {
        let at = 12 + i * 8;
        cues.push(RadioCuePair { marker_hash: bytes::u32le(span, at), sample_offset: bytes::u32le(span, at + 4) });
    }
    return RadioTrackCue { key: r.key, sound_id: bytes::u32le(span, 16), cues: copy(cues) }, true;
}

fn parse_track_cues(game_config: const u8[:]) -> RadioTrackCue[>..] {
    var result: RadioTrackCue[>..] = [];
    let records, ok = try_parse_indexed_config(game_config);
    if !ok { return result; }
    for r in records {
        let cue, valid = track_cue(game_config, r);
        if valid { result.push(copy(cue)); }
    }
    return result;
}

let SCHEDULE_TYPES = ["MUSIC", "IDENT", "ADS", "NEWS", "WEATHER", "HOST", "JINGLE"];

// ParseStationSchedules: each station's settings records (kind 0x11, keyed
// by joaat("<station key>_<TYPE>"), plus "RADIO_<id>_ADS") resolved to the
// sound-id list right after them, or to the list inline in the record; then
// the cue table of every sound id that has one.
fn parse_station_schedules(game_config: const u8[:], registry_text: const u8[:]) -> RadioStationSchedule[>..] {
    var result: RadioStationSchedule[>..] = [];
    if trim(registry_text).len == 0 { return result; }
    let records, ok = try_parse_indexed_config(game_config);
    if !ok { return result; }
    let stations = parse_station_registry(registry_text);
    // Each sound id's first valid cue table in index order, as its record.
    var cue_of = dictionary<u32, IndexedConfigRecord> {};
    for r in records {
        let cue, valid = track_cue(game_config, r);
        if valid && !cue_of.contains(cue.sound_id) { cue_of.insert(cue.sound_id, r); }
    }
    var ordered = copy(records);
    stable_sort(ordered) { a, b => a.data_offset < b.data_offset };
    var pos_of = dictionary<u32, i64> {};
    for r, i in ordered { if !pos_of.contains(r.key) { pos_of.insert(r.key, i); } }

    var lists: RadioStationTrackList[>..] = [];
    var tracks: RadioTrackCue[>..] = [];
    var seen = dictionary<u32, bool> {};
    var name: u8[>..] = [];
    for s in stations {
        lists.clear();
        tracks.clear();
        seen.clear();
        for c in SCHEDULE_TYPES.len + 1 {
            name.clear();
            if c < SCHEDULE_TYPES.len { format(name, s.key, "_", SCHEDULE_TYPES[c]); }
            else { format(name, "RADIO_", station_identifier(s.key), "_ADS"); }
            let type_name = if c < SCHEDULE_TYPES.len { SCHEDULE_TYPES[c] } else { "ADS" };
            let settings_key = hashing::joaat(name);
            let pos = pos_of.get(settings_key);
            guard pos else { continue; }
            let settings = ordered[pos];
            if settings.kind != 0x11 || settings.length < 12 { continue; }
            let next = if pos + 1 < ordered.len { ordered[pos + 1] } else { default<IndexedConfigRecord>() };
            let list_key, list_kind, ids, found = read_track_list(game_config, settings, next);
            if !found { continue; }
            lists.push(RadioStationTrackList { settings_key: settings_key, list_key: list_key, list_kind: list_kind,
                                               type_name: type_name, group_id: bytes::u32le(game_config, settings.data_offset + 8),
                                               sound_ids: copy(ids) });
            for id in ids {
                let r = cue_of.get(id);
                if r && seen.insert(id, true) {
                    let cue, valid = track_cue(game_config, r);
                    tracks.push(copy(cue));
                }
            }
        }
        result.push(RadioStationSchedule { station: copy(s), lists: copy(lists), tracks: copy(tracks) });
    }
    return result;
}

// A u32 count and `count` u32 ids at span[at..], when they fit.
fn read_ids(span: const u8[:], at: i64, ids: u32[>..]&) -> bool {
    let count: i64 = bytes::u32le(span, at) as! i32;
    if count <= 0 || count > 100000 || at + 4 + count * 4 > span.len { return false; }
    for i in count { ids.push(bytes::u32le(span, at + 4 + i * 4)); }
    return true;
}

// TryReadTrackList: the 0x02 / 0x8F record after the settings, else a list
// inline in the settings after a 0xFFFFFFFF marker at +0x44.
fn read_track_list(data: const u8[:], settings: IndexedConfigRecord, next: IndexedConfigRecord) -> u32, u8, u32[>..], bool {
    var ids: u32[>..] = [];
    if next.length >= 12 && (next.kind == 0x02 || next.kind == 0x8F) {
        if read_ids(data[next.data_offset..next.data_offset + next.length], 8, ids) { return next.key, next.kind, ids, true; }
    }
    if settings.length >= 0x4C {
        let span = data[settings.data_offset..settings.data_offset + settings.length];
        if bytes::u32le(span, 0x44) != 0xFFFFFFFF { return 0, 0, ids, false; }
        if read_ids(span, 0x48, ids) { return settings.key, settings.kind, ids, true; }
    }
    return 0, 0, ids, false;
}

// ClassifyPoolName: the pool's role from the words in its name.
fn classify_pool_name(name: const u8[:]) -> RadioPoolKind {
    if trim(name).len == 0 { return RadioPoolKind.Other; }
    let song_word = has_word(name, "SONG") || has_word(name, "SONGS");
    if song_word && contains_ascii_ci(name, "TRANSITION") { return RadioPoolKind.SongsWithTransitions; }
    if song_word && (has_word(name, "PRE") || contains_ascii_ci(name, "PRE-")) { return RadioPoolKind.PreSong; }
    if has_word(name, "FULL") && song_word { return RadioPoolKind.FullSongRadio; }
    if song_word || has_word(name, "MUSIC") || has_word(name, "TRACK") || has_word(name, "TRACKS") { return RadioPoolKind.Songs; }
    if has_word(name, "HOST") || has_word(name, "CHATTER") || has_word(name, "DJ") || contains_ascii_ci(name, "TALK") {
        return RadioPoolKind.Host;
    }
    if has_word(name, "AD") || has_word(name, "ADS") || contains_ascii_ci(name, "ADVERT") || contains_ascii_ci(name, "COMMERCIAL") {
        return RadioPoolKind.Ads;
    }
    if has_word(name, "NEWS") { return RadioPoolKind.News; }
    if has_word(name, "WEATHER") { return RadioPoolKind.Weather; }
    if has_word(name, "JINGLE") { return RadioPoolKind.Jingles; }
    if has_word(name, "IDENT") || has_word(name, "ID") || contains_ascii_ci(name, "STINGER") { return RadioPoolKind.Idents; }
    return RadioPoolKind.Other;
}

// StationIdentifier: the key without "Core.RadioStation.".
fn station_identifier(key: const u8[:]) -> const u8[:] {
    let p = STATION_PREFIX;
    if key.len >= p.len && find_ascii_ci(key[..p.len], p, 0) == 0 { return key[p.len..]; }
    return key;
}

// RecordTargetsStation: a long station token anywhere in the record's
// letters and digits, a short one only as a whole word.
fn record_targets_station(record_name: const u8[:], s: const RadioStation&) -> bool {
    if trim(record_name).len == 0 { return false; }
    var record: u8[>..] = [];
    normalize_label_token(record, record_name);
    return names_station(record_name, record, station_identifier(s.key)) || names_station(record_name, record, s.display_name);
}

fn names_station(record_name: const u8[:], record: const u8[:], candidate: const u8[:]) -> bool {
    var token: u8[>..] = [];
    normalize_label_token(token, candidate);
    if token.len >= 5 { return find(record, token) >= 0; }
    return token.len > 0 && has_word(record_name, candidate);
}
