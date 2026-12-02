// AWC audio containers: the chunk table, header inspection and the
// classifier that sorts AWCs into groups for browsing.
//
// An AWC header is "ADAT", flags, a stream count and the data offset, then
// a table of one 32-bit entry per stream (29-bit id, 3-bit chunk count) and
// the chunk descriptors. The table's start is not stored; it is found by
// scanning for the position where the chunk counts fill the gap to the
// data offset exactly.

import std;
import core.bytes;
import core.hashing.joaat;
namespace awc;

let TAG_DATA: u8 = 0x55;
let TAG_STREAM_FORMAT: u8 = 0x48;
let TAG_FORMAT: u8 = 0x76;
let TAG_MARKERS: u8 = 0xBD;

let FEATURE_NONE: u8 = 0;
let FEATURE_MULTICHANNEL: u8 = 1;
let FEATURE_GRANULAR: u8 = 2;
let FEATURE_MARKERS: u8 = 4;
let FEATURE_SPEECH_CHUNKS: u8 = 8;
let FEATURE_LOW_SAMPLE_RATE: u8 = 16;

struct Chunk { tag: u8, offset: i64, size: i64 }

// One stream's chunks: the run chunks[first..first + count] of its File.
struct Stream { first: i64, count: i64 }

struct File {
    flags: u16,
    extent: i64,
    streams: Stream[],
    stream_ids: u32[],
    chunks: Chunk[],
}

// One 16-byte record of a 0xBD chunk. Radio songs put a cue name's hash in
// raw_param (INTRO_START...) and its sample offset in value.
struct Marker { name_hash: u32, time_seconds: f64, raw_param: u32, value: u32, flags: u32 }

struct MarkerTrack { stream_index: i32, sample_rate: i32, duration_seconds: f64, markers: Marker[] }

let MARKER_NAMES = [
    "INTRO", "OUTRO", "DJ", "BEAT", "ROCKOUT", "FADE", "FADE_IN", "FADE_OUT",
    "CROSSFADE", "TALKOVER", "TALK", "JINGLE", "IDENT", "AD", "NEWS", "WEATHER",
    "MUSIC", "HOST", "TRACK", "SONG", "MARKER", "START", "END", "CUE",
    "INTRO_START", "INTRO_END", "OUTRO_START", "OUTRO_END",
    "DJ_START", "DJ_END", "FADE_START", "FADE_END", "MIX_START", "MIX_END",
    "TRACK_START", "TRACK_END", "SONG_START", "SONG_END",
    "LOOP_START", "LOOP_END", "BEAT_START", "BEAT_END",
    "ROCKOUT_START", "ROCKOUT_END", "TALKOVER_START", "TALKOVER_END",
    "CROSSFADE_START", "CROSSFADE_END",
];

struct StreamInfo { id: u32, payload_bytes: i64, seconds: f32, sample_rate: i32, channels: i32 }

struct Metadata {
    flags: u16,
    stream_count: i32,
    sample_rate: i32,
    max_track_seconds: f32,
    total_duration_seconds: f32,
    features: u8,
}

enum AudioGroup {
    MusicAndStreams,
    MultichannelStems,
    EnginesAndGranular,
    DialogueAndVoice,
    LargeSfxBanks,
    SmallSfxBanks,
    SingleShortSounds,
    Unknown,
}

fn multichannel(f: const File&) -> bool { (f.flags & 0x04) != 0 }

fn stream_chunks(f: const File&, stream: i64) -> const Chunk[:] {
    let s = f.streams[stream];
    return f.chunks[s.first..s.first + s.count];
}

// The marker name whose joaat is `hash`, or "" (the C#'s null). No table:
// the simulator calls this from a worker, which cannot read a global map.
fn marker_name(hash: u32) -> const u8[:] {
    for n in MARKER_NAMES { if hashing::joaat(n) == hash { return n; } }
    return "";
}

fn known_name(m: Marker) -> const u8[:] { marker_name(m.name_hash) }
fn param_name(m: Marker) -> const u8[:] { marker_name(m.raw_param) }

// A 0xBD chunk: fixed 16-byte records of u32 name hash, f32 time (also read
// as the raw u32 param), u32 value, u32 flags. A partial record is dropped.
fn parse_markers(data: const u8[:], c: Chunk, out: Marker[>..]&) {
    if c.tag != TAG_MARKERS || c.size < 16 || c.offset < 0 || c.offset + c.size > data.len { return; }
    for i in c.size / 16 {
        let at = c.offset + i * 16;
        let raw_time = bytes::f32le(data, at + 4);
        let time: f64 = if is_finite(raw_time) && raw_time >= 0.0 && raw_time <= 86400.0 { raw_time } else { 0.0 };
        out.push(Marker { name_hash: bytes::u32le(data, at), time_seconds: time, raw_param: bytes::u32le(data, at + 4),
                          value: bytes::u32le(data, at + 8), flags: bytes::u32le(data, at + 12) });
    }
}

// ReadMarkerTracks: one track per stream that carries a 0xBD chunk, timed by
// its own sample rate, else the file's first, else 48 kHz.
fn read_marker_tracks(f: const File&, data: const u8[:]) -> MarkerTrack[>..] {
    var result: MarkerTrack[>..] = [];
    let infos = read_stream_infos(data);
    var first_rate: i32 = 0;
    for inf in infos { if first_rate <= 0 && inf.sample_rate > 0 { first_rate = inf.sample_rate; } }
    var markers: Marker[>..] = [];
    for i in f.streams.len {
        markers.clear();
        for c in f.stream_chunks(i) { if c.tag == TAG_MARKERS { parse_markers(data, c, markers); } }
        if markers.len == 0 { continue; }
        var rate: i32 = if i < infos.len { infos[i].sample_rate } else { 0 };
        if rate <= 0 { rate = first_rate; }
        if rate <= 0 { rate = 48000; }
        let seconds: f64 = if i < infos.len { infos[i].seconds } else { 0.0 };
        result.push(MarkerTrack { stream_index: i as i32, sample_rate: rate, duration_seconds: seconds, markers: copy(markers) });
    }
    return result;
}

fn has_magic(b: const u8[:]) -> bool { b.len >= 16 && b[..4] == "ADAT" }

// Flags, stream count and data offset, when the fixed header is sane.
fn header(b: const u8[:]) -> u16, i64, i64, bool {
    if !has_magic(b) { return 0, 0, 0, false; }
    let flags = bytes::u16le(b, 6);
    let sc: i64 = bytes::u32le(b, 8);
    let doff: i64 = bytes::u32le(b, 12);
    if sc <= 0 || sc > 4096 || doff < 16 || doff > b.len { return 0, 0, 0, false; }
    return flags, sc, doff, true;
}

fn scan_start(sc: i64, doff: i64) -> i64 { max(16, (doff - sc * 60) & ~1) }

fn chunk_count(b: const u8[:], x: i64, stream: i64) -> i64 { bytes::u32le(b, x + stream * 4) >> 29 }

fn table_at(b: const u8[:], x: i64, sc: i64, doff: i64) -> bool {
    var total = 0;
    for i in sc { total += chunk_count(b, x, i); }
    return total != 0 && x + sc * 4 + total * 8 == doff;
}

fn chunk_at(b: const u8[:], at: i64) -> Chunk {
    let v = bytes::u64le(b, at);
    return Chunk { tag: (v >> 56) as u8, offset: (v & 0x0FFFFFFF) as i64, size: ((v >> 28) & 0x0FFFFFFF) as i64 };
}

fn valid_rate(rate: i64) -> bool { rate >= 8000 && rate <= 96000 }

// Seconds of `samples` at `rate`, in single precision as the C# computed it.
fn track_seconds(samples: u32, rate: i64) -> f32 {
    let r = if valid_rate(rate) { rate } else { 48000 };
    return samples / (r as f32);
}

fn parse(b: const u8[:], available: i64 = 0x7FFFFFFFFFFFFFFF) -> File, bool {
    let flags, sc, doff, ok = header(b);
    if !ok { return File { .. }, false; }
    var x = scan_start(sc, doff);
    while x + sc * 4 <= doff {
        if table_at(b, x, sc, doff) {
            var off = x + sc * 4;
            var extent = doff;
            var fits = true;
            var streams: Stream[>..] = [];
            var ids: u32[>..] = [];
            var chunks: Chunk[>..] = [];
            for i in sc {
                ids.push(bytes::u32le(b, x + i * 4) & 0x1FFFFFFF);
                let n = chunk_count(b, x, i);
                streams.push(Stream { first: chunks.len, count: n });
                for k in n {
                    let c = chunk_at(b, off);
                    off += 8;
                    if c.offset + c.size > available { fits = false; }
                    extent = max(extent, c.offset + c.size);
                    chunks.push(c);
                }
            }
            if fits {
                return File { flags: flags, extent: extent, streams: streams, stream_ids: ids, chunks: chunks }, true;
            }
        }
        x += 2;
    }
    return File { .. }, false;
}

// Header inspection on a prefix of the file (typically <= 64 KB): the
// audio payload need not be present.
fn inspect_header(b: const u8[:], file_size: u64) -> Metadata, bool {
    let flags, sc, doff, ok = header(b);
    if !ok { return Metadata { .. }, false; }
    let multi = (flags & 0x04) != 0;
    var x = scan_start(sc, doff);
    while x + sc * 4 <= doff {
        if !table_at(b, x, sc, doff) { x += 2; continue; }
        var off = x + sc * 4;
        var features = if multi { FEATURE_MULTICHANNEL } else { FEATURE_NONE };
        var stream_count = sc;
        var sample_rate: i64 = 0;
        var max_track: f32 = 0.0;
        var total: f32 = 0.0;
        for i in sc {
            for k in chunk_count(b, x, i) {
                let c = chunk_at(b, off);
                off += 8;
                if c.tag == 0x5A || c.tag == 0xD9 {
                    features |= FEATURE_GRANULAR;
                } else if c.tag == 0xBD {
                    features |= FEATURE_MARKERS;
                } else if c.tag == 0x5C || c.tag == 0xB2 {
                    features |= FEATURE_SPEECH_CHUNKS;
                }

                if c.tag == TAG_FORMAT && c.offset >= doff && c.offset + 10 <= b.len && c.size >= 10 {
                    let rate: i64 = bytes::u16le(b, c.offset + 8);
                    if sample_rate == 0 && valid_rate(rate) { sample_rate = rate; }
                    let dur = track_seconds(bytes::u32le(b, c.offset), rate);
                    if dur > max_track { max_track = dur; }
                    total += dur;
                } else if multi && c.tag == TAG_STREAM_FORMAT && c.offset >= doff && c.offset + 12 <= b.len && c.size >= 12 {
                    let nch: i64 = bytes::u32le(b, c.offset + 8);
                    if nch > 0 && nch <= 64 {
                        stream_count = nch;
                        var ch = 0;
                        while ch < nch && c.offset + 12 + ch * 16 + 12 <= b.len {
                            let at = c.offset + 12 + ch * 16;
                            let rate: i64 = bytes::u16le(b, at + 10);
                            if sample_rate == 0 && valid_rate(rate) { sample_rate = rate; }
                            let dur = track_seconds(bytes::u32le(b, at + 4), rate);
                            if dur > max_track { max_track = dur; }
                            total += dur;
                            ch++;
                        }
                    }
                }
            }
        }
        if sample_rate > 0 && sample_rate <= 32000 { features |= FEATURE_LOW_SAMPLE_RATE; }
        return Metadata {
            flags: flags,
            stream_count: stream_count as i32,
            sample_rate: sample_rate as i32,
            max_track_seconds: max_track,
            total_duration_seconds: total,
            features: features,
        }, true;
    }
    return Metadata { .. }, false;
}

// The ordered 29-bit stream ids, from the header alone.
fn read_stream_ids(header_bytes: const u8[:]) -> u32[>..] {
    var ids: u32[>..] = [];
    for info in read_stream_infos(header_bytes) { ids.push(info.id); }
    return ids;
}

// Per-stream id, payload bytes, duration and sample rate, from the header alone.
fn read_stream_infos(b: const u8[:]) -> StreamInfo[>..] {
    var infos: StreamInfo[>..] = [];
    let flags, sc, doff, ok = header(b);
    if !ok { return infos; }
    let multi = (flags & 0x04) != 0;
    var x = scan_start(sc, doff);
    while x + sc * 4 <= doff {
        if !table_at(b, x, sc, doff) { x += 2; continue; }
        var off = x + sc * 4;
        for i in sc {
            var info = StreamInfo { id: bytes::u32le(b, x + i * 4) & 0x1FFFFFFF, payload_bytes: 0,
                                    seconds: 0.0, sample_rate: 0, channels: 1 };
            for k in chunk_count(b, x, i) {
                let c = chunk_at(b, off);
                off += 8;
                info.payload_bytes += c.size;

                if c.tag == TAG_FORMAT && c.offset >= doff && c.offset + 10 <= b.len && c.size >= 10 {
                    let rate: i64 = bytes::u16le(b, c.offset + 8);
                    if info.sample_rate == 0 && valid_rate(rate) { info.sample_rate = rate as i32; }
                    let dur = track_seconds(bytes::u32le(b, c.offset), rate);
                    if dur > info.seconds { info.seconds = dur; }
                } else if multi && c.tag == TAG_STREAM_FORMAT && c.offset >= doff && c.offset + 12 <= b.len && c.size >= 12 {
                    let nch: i64 = bytes::u32le(b, c.offset + 8);
                    if nch > 0 && nch <= 64 {
                        info.channels = nch as i32;
                        var longest: f32 = 0.0;
                        var ch = 0;
                        while ch < nch && c.offset + 12 + ch * 16 + 12 <= b.len {
                            let at = c.offset + 12 + ch * 16;
                            let rate: i64 = bytes::u16le(b, at + 10);
                            if info.sample_rate == 0 && valid_rate(rate) { info.sample_rate = rate as i32; }
                            let dur = track_seconds(bytes::u32le(b, at + 4), rate);
                            if dur > longest { longest = dur; }
                            ch++;
                        }
                        if longest > info.seconds { info.seconds = longest; }
                    }
                }
            }
            infos.push(info);
        }
        return infos;
    }
    return infos;
}

fn classify(meta: Metadata, file_size: u64) -> AudioGroup {
    let low_rate = (meta.features & FEATURE_LOW_SAMPLE_RATE) != 0;
    if (meta.features & FEATURE_GRANULAR) != 0 { return AudioGroup.EnginesAndGranular; }
    if (meta.features & FEATURE_MULTICHANNEL) != 0 {
        return if meta.stream_count >= 3 { AudioGroup.MultichannelStems } else { AudioGroup.MusicAndStreams };
    }
    if meta.max_track_seconds >= 45.0 && !low_rate { return AudioGroup.MusicAndStreams; }
    if file_size >= 2000000 && meta.stream_count <= 4 && !low_rate { return AudioGroup.MusicAndStreams; }
    if low_rate || ((meta.features & FEATURE_SPEECH_CHUNKS) != 0 && meta.max_track_seconds < 45.0) {
        return AudioGroup.DialogueAndVoice;
    }
    if meta.stream_count >= 10 { return AudioGroup.LargeSfxBanks; }
    if meta.stream_count >= 2 { return AudioGroup.SmallSfxBanks; }
    return AudioGroup.SingleShortSounds;
}

fn label(g: AudioGroup) -> const u8[:] {
    match g {
        MusicAndStreams => "Music & Long Streams",
        MultichannelStems => "Multichannel / Stems",
        EnginesAndGranular => "Engines & Granular",
        DialogueAndVoice => "Dialogue & Voice",
        LargeSfxBanks => "Large SFX Banks (10+)",
        SmallSfxBanks => "Small Banks (2-9)",
        SingleShortSounds => "Single Short Sounds",
        Unknown => "Unclassified Audio",
    }
}

// Segoe MDL2 Assets code points, UTF-8 encoded.
fn glyph(g: AudioGroup) -> const u8[:] {
    match g {
        MusicAndStreams => "\xEE\xA3\x96",
        MultichannelStems => "\xEE\xA4\x8A",
        EnginesAndGranular => "\xEE\xB1\x88",
        DialogueAndVoice => "\xEE\x9C\xA0",
        LargeSfxBanks => "\xEE\xA3\xB1",
        SmallSfxBanks => "\xEE\xA2\xB7",
        SingleShortSounds => "\xEE\x9D\xA7",
        Unknown => "\xEE\xA5\x86",
    }
}

fn description(g: AudioGroup) -> const u8[:] {
    match g {
        MusicAndStreams => "Stereo / 2ch streams, long tracks (>= 45s) or large non-voice streams",
        MultichannelStems => "3+ channel adaptive score stems and surround ambience streams",
        EnginesAndGranular => "AWCs containing granular engine/vehicle loop chunks (0x5A / 0xD9)",
        DialogueAndVoice => "32 kHz voice assets or AWCs carrying speech/animation chunks (0x5C / 0xB2)",
        LargeSfxBanks => "48 kHz sound effect banks with 10 or more tracks",
        SmallSfxBanks => "48 kHz sound banks with 2 to 9 tracks",
        SingleShortSounds => "Single-track 48 kHz SFX and one-shots",
        Unknown => "AWCs whose headers could not be parsed inside the preview prefix",
    }
}
