// Radio metadata as JSON (RadioExport.cs): the schedule records of the game
// config, and the cue markers of AWCs. Laid out as System.Text.Json wrote it
// indented, with camelCase names and null members left out.

import std;
import json;
import core.awc.file;
import core.awc.radio_metadata;
import core.awc.radio_schedule;
namespace awc;

let RADIO_EXPORT_FORMAT = "crabforge-radio-metadata-v1";

// The marker track found in `source` ("archive@0xOFFSET").
struct RadioCueSource { source: u8[], track: MarkerTrack }

// An indented JSON writer: values go after a key or as array items.
struct JsonText { depth: i64 = 0, first: bool = true, after_key: bool = false, text: u8[>..] = [] }

fn jw_place(j: JsonText&) {
    if j.after_key { j.after_key = false; return; }
    if j.text.len > 0 {
        if !j.first { j.text.push(','); }
        j.text.push('\n');
        for i in j.depth { j.text.append("  "); }
    }
    j.first = false;
}

fn jw_key(j: JsonText&, k: const u8[:]) {
    jw_place(j);
    json::format_string(j.text, k);
    j.text.append(": ");
    j.after_key = true;
}

fn jw_open(j: JsonText&, c: u8) { jw_place(j); j.text.push(c); j.depth++; j.first = true; }

fn jw_close(j: JsonText&, c: u8) {
    j.depth--;
    if !j.first {
        j.text.push('\n');
        for i in j.depth { j.text.append("  "); }
    }
    j.text.push(c);
    j.first = false;
}

fn string_value(j: JsonText&, s: const u8[:]) { jw_place(j); json::format_string(j.text, s); }
fn int_value(j: JsonText&, v: i64) { jw_place(j); json::format_int(j.text, v); }

// .NET writes a whole double without a fraction ("1", not "1.0").
fn number_value(j: JsonText&, v: f64) {
    jw_place(j);
    if is_finite(v) && v == floor(v) && abs(v) < 9007199254740992.0 { json::format_int(j.text, v as! i64); }
    else { json::format_number(j.text, v); }
}

fn station_json(j: JsonText&, s: const RadioStation&) {
    jw_open(j, '{');
    jw_key(j, "key"); string_value(j, s.key);
    jw_key(j, "displayName"); string_value(j, s.display_name);
    jw_close(j, '}');
}

fn pool_json(j: JsonText&, p: const RadioNamedPool&) {
    jw_open(j, '{');
    jw_key(j, "key"); int_value(j, p.key);
    jw_key(j, "name"); string_value(j, p.name);
    jw_key(j, "count"); int_value(j, p.count);
    jw_key(j, "groupId"); int_value(j, p.group_id);
    jw_key(j, "flags"); int_value(j, p.flags);
    jw_key(j, "kindHint"); int_value(j, p.kind_hint);
    jw_key(j, "kind"); string_value(j, pool_kind_name(p.kind));
    jw_close(j, '}');
}

fn list_json(j: JsonText&, l: const RadioNamedList&) {
    jw_open(j, '{');
    jw_key(j, "key"); int_value(j, l.key);
    jw_key(j, "name"); string_value(j, l.name);
    jw_key(j, "headerValue"); int_value(j, l.header_value);
    jw_key(j, "entries");
    jw_open(j, '[');
    for e in l.entries {
        jw_open(j, '{');
        jw_key(j, "name"); string_value(j, e.name);
        jw_key(j, "value"); int_value(j, e.value);
        jw_close(j, '}');
    }
    jw_close(j, ']');
    jw_close(j, '}');
}

fn track_cue_json(j: JsonText&, t: const RadioTrackCue&) {
    jw_open(j, '{');
    jw_key(j, "key"); int_value(j, t.key);
    jw_key(j, "soundId"); int_value(j, t.sound_id);
    jw_key(j, "cues");
    jw_open(j, '[');
    for c in t.cues {
        jw_open(j, '{');
        jw_key(j, "markerHash"); int_value(j, c.marker_hash);
        jw_key(j, "sampleOffset"); int_value(j, c.sample_offset);
        jw_close(j, '}');
    }
    jw_close(j, ']');
    jw_close(j, '}');
}

fn marker_track_json(j: JsonText&, t: const MarkerTrack&) {
    jw_open(j, '{');
    jw_key(j, "streamIndex"); int_value(j, t.stream_index);
    jw_key(j, "sampleRate"); int_value(j, t.sample_rate);
    jw_key(j, "durationSeconds"); number_value(j, t.duration_seconds);
    jw_key(j, "markers");
    jw_open(j, '[');
    for m in t.markers {
        jw_open(j, '{');
        jw_key(j, "nameHash"); int_value(j, m.name_hash);
        let known = known_name(m);
        if known.len > 0 { jw_key(j, "knownName"); string_value(j, known); }
        jw_key(j, "timeSeconds"); number_value(j, m.time_seconds);
        jw_key(j, "rawParam"); int_value(j, m.raw_param);
        jw_key(j, "value"); int_value(j, m.value);
        jw_key(j, "flags"); int_value(j, m.flags);
        let param = param_name(m);
        if param.len > 0 { jw_key(j, "paramName"); string_value(j, param); }
        jw_close(j, '}');
    }
    jw_close(j, ']');
    jw_close(j, '}');
}

fn cue_sources_json(j: JsonText&, cues: const RadioCueSource[:]) {
    jw_open(j, '[');
    for c in cues {
        jw_open(j, '{');
        jw_key(j, "source"); string_value(j, c.source);
        jw_key(j, "track"); marker_track_json(j, c.track);
        jw_close(j, '}');
    }
    jw_close(j, ']');
}

// RadioMetadataExporter.ToCueJson(BuildCues(cues)).
fn cue_json(out: u8[>..]&, cues: const RadioCueSource[:]) {
    var j = JsonText { .. };
    jw_open(j, '{');
    jw_key(j, "format"); string_value(j, RADIO_EXPORT_FORMAT);
    jw_key(j, "cues"); cue_sources_json(j, cues);
    jw_close(j, '}');
    out.append(j.text);
}

fn pools_json(j: JsonText&, pools: const RadioNamedPool[:]) {
    jw_open(j, '[');
    for p in pools { pool_json(j, p); }
    jw_close(j, ']');
}

fn lists_json(j: JsonText&, lists: const RadioNamedList[:]) {
    jw_open(j, '[');
    for l in lists { list_json(j, l); }
    jw_close(j, ']');
}

// RadioMetadataExporter.ToJson(Build(schedule, stationSchedules, trackCues)).
fn metadata_json(out: u8[>..]&, s: const RadioSchedule&, schedules: const RadioStationSchedule[:], track_cues: const RadioTrackCue[:]) {
    var j = JsonText { .. };
    jw_open(j, '{');
    jw_key(j, "format"); string_value(j, RADIO_EXPORT_FORMAT);
    jw_key(j, "stations");
    jw_open(j, '[');
    for sp in s.station_pools {
        jw_open(j, '{');
        jw_key(j, "station"); station_json(j, sp.station);
        jw_key(j, "pools"); pools_json(j, sp.pools);
        jw_key(j, "lists"); lists_json(j, sp.lists);
        jw_close(j, '}');
    }
    jw_close(j, ']');
    jw_key(j, "stationSchedules");
    jw_open(j, '[');
    for ss in schedules {
        jw_open(j, '{');
        jw_key(j, "station"); station_json(j, ss.station);
        jw_key(j, "lists");
        jw_open(j, '[');
        for l in ss.lists {
            jw_open(j, '{');
            jw_key(j, "settingsKey"); int_value(j, l.settings_key);
            jw_key(j, "listKey"); int_value(j, l.list_key);
            jw_key(j, "listKind"); int_value(j, l.list_kind);
            jw_key(j, "type"); string_value(j, l.type_name);
            jw_key(j, "groupId"); int_value(j, l.group_id);
            jw_key(j, "soundIds");
            jw_open(j, '[');
            for id in l.sound_ids { int_value(j, id); }
            jw_close(j, ']');
            jw_close(j, '}');
        }
        jw_close(j, ']');
        jw_key(j, "tracks");
        jw_open(j, '[');
        for t in ss.tracks { track_cue_json(j, t); }
        jw_close(j, ']');
        jw_close(j, '}');
    }
    jw_close(j, ']');
    jw_key(j, "unassignedPools"); pools_json(j, s.unassigned_pools);
    jw_key(j, "lists"); lists_json(j, s.lists);
    jw_key(j, "trackCues");
    jw_open(j, '[');
    for t in track_cues { track_cue_json(j, t); }
    jw_close(j, ']');
    jw_key(j, "cues"); jw_open(j, '['); jw_close(j, ']');
    jw_close(j, '}');
    out.append(j.text);
}
