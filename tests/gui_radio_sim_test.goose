// Live Radio on the Radio page: which playlist tracks it mixes, the now /
// next ticker, a station's hour planned and its minute windows played on the
// offline mixer, Skip, zapping between stations, the shared ads, and a mix
// exported (and one cancelled) to WAV, on a synthetic archive of two Opus
// AWCs.

import std;
import os;
import audio;
import core.bytes;
import core.fsutil;
import core.carve.kind;
import core.index.game_index;
import core.index.asset_category;
import core.awc.radio_sim;
import gui.game;
import gui.audio.player;
import gui.radio.types;
import gui.radio.model;
import gui.radio.sim;
import tests.check;
import tests.awc_test;
namespace gui_radio_sim_test;

fn track(title: const u8[:], kind: const u8[:], ms: i32, chatter: bool, row: i64, stream: u32) -> radio::Track {
    radio::Track { number: 1, title: radio::keep(title), artist: radio::keep(""), kind: radio::keep(kind), duration_ms: ms,
                   size_bytes: 0, archive: radio::keep("x.rpf"), bank: if row >= 0 { radio::ref_of_row(row) } else { radio::Ref { .. } },
                   playable: row >= 0, stream_id: stream, stream_index: 0, chatter: chatter }
}

fn kind_is(t: radio::Track, want: awc::RadioSimClipKind, what: const u8[:]) {
    let k, known = radiosim::classify(t);
    check::that(known && k == want, str("sim kind: ", what));
}

fn classify() {
    kind_is(track("A", "Song", 1, false, -1, 0), awc::RadioSimClipKind.Song, "song");
    kind_is(track("A", "Host", 1, true, -1, 0), awc::RadioSimClipKind.Host, "host line");
    kind_is(track("A", "Ad", 1, true, -1, 0), awc::RadioSimClipKind.Ad, "ad");
    kind_is(track("Station ident 2", "Chatter", 1, true, -1, 0), awc::RadioSimClipKind.Ident, "an ident by its title");
    kind_is(track("Chatter / Ad 03", "Chatter", 1, true, -1, 0), awc::RadioSimClipKind.Ident, "other chatter as an ident");
    let k, known = radiosim::classify(track("A", "Other", 1, false, -1, 0));
    check::that(!known, "sim kind: an unknown kind is left out");
}

fn ticker() {
    radiosim::sources.clear();
    radiosim::events.clear();
    radiosim::broadcasts.clear();
    radiosim::sources.push(radiosim::Source { kind: awc::RadioSimClipKind.Song, seconds: 30.0, label: radio::keep("Song A"), .. });
    radiosim::sources.push(radiosim::Source { kind: awc::RadioSimClipKind.Host, seconds: 4.0, label: radio::keep("Host 1"), .. });
    radiosim::sources.push(radiosim::Source { kind: awc::RadioSimClipKind.Song, seconds: 30.0, label: radio::keep("Song B"), .. });
    radiosim::events.push(awc::RadioBroadcastEvent { start_seconds: 0.0, end_seconds: 30.0, clip: 0, .. });
    radiosim::events.push(awc::RadioBroadcastEvent { start_seconds: 5.0, end_seconds: 9.0, clip: 1, ducks_music: true, .. });
    radiosim::events.push(awc::RadioBroadcastEvent { start_seconds: 27.5, end_seconds: 57.5, clip: 2, .. });
    radiosim::broadcasts.push(radiosim::Broadcast { key: 1, src_at: 0, src_len: 3, ev_at: 0, ev_len: 3, timeline: 57.5, planned: true,
                                                    stale: false });
    radiosim::cur = 0;
    radiosim::playing_station = -1;
    radiosim::update_ticker(3.0);
    check::that(radiosim::now_text == "Now: Song A (Song)", str("ticker now: ", radiosim::now_text));
    check::that(radiosim::next_text == "Next: Song B (Song)", str("ticker next: ", radiosim::next_text));
    check::that(radiosim::status == "Radio \xc2\xb7 0:03 / 0:30", str("ticker status: ", radiosim::status));
    check::that(radiosim::track_progress == 10.0, "ticker track progress");
    radiosim::update_ticker(6.0);
    check::that(radiosim::now_text == "Now: Song A \xc2\xb7 Host: Host 1", str("ticker talkover: ", radiosim::now_text));
    radiosim::update_ticker(40.0);
    check::that(radiosim::next_text == "Next: looping broadcast", "ticker after the last song");
    check::that(radiosim::status == "Radio \xc2\xb7 0:12 / 0:30", str("ticker in the second song: ", radiosim::status));
    radiosim::cur = -1;
    radiosim::events.clear();
    radiosim::sources.clear();
    radiosim::broadcasts.clear();
    radiosim::status.clear();
}

fn add_entry(name: const u8[:], offset: u64, size: u64) {
    let at, n = index::add_text(game::ix, name);
    game::ix.entries.push(index::Entry { archive: 0, offset: offset, size: size, kind: carve::Kind.Audio,
        category: index::Category.Audio, name_at: at, name_len: n, first_stream: 0, stream_count: 0, .. });
}

// x.rpf: a song AWC (stream 0x501) at 0 and a host line's (0x502) at 0x4000.
fn archive(dir: const u8[:]) {
    var packets: u8[][>..] = [];
    var tone: i16[>..] = [];
    encode_tone(10, packets, tone);
    var body: u8[>..] = [];
    pack_blocks(packets, body);
    var file: u8[>..] = [];
    file.append(build_opus_awc(body, 10 * 960, 0x501));
    let second = 0x4000;
    while file.len < second { file.push(0); }
    file.append(build_opus_awc(body, 10 * 960, 0x502));
    var path: u8[>..] = [];
    fsutil::join(path, dir, "x.rpf");
    check::that(write_file(path, file), "sim archive written");
    index::clear_index(game::ix);
    let pa, pn = index::add_text(game::ix, "x.rpf");
    game::ix.archives.push(index::Archive { path_at: pa, path_len: pn, length: file.len, stamp: 0, first_entry: 0, entry_count: 2 });
    add_entry("song", 0, second as u64);
    add_entry("host", second as u64, (file.len - second) as u64);
    game::root.clear();
    game::root.append(dir);
}

fn add_station(key: const u8[:], name: const u8[:], tracks: i64) {
    radio::stations.push(radio::Station { key: radio::keep(key), name: radio::keep(name), bank_count: 0, song_count: 0,
                                          track_count: tracks });
}

// Sim FM plays the song, the host line and an ad; Two FM the song alone;
// Empty FM has nothing.
fn stations() {
    radio::stations.clear();
    add_station("Core.RadioStation.SIM_FM", "Sim FM", 3);
    add_station("Core.RadioStation.TWO_FM", "Two FM", 1);
    add_station("Core.RadioStation.EMPTY_FM", "Empty FM", 0);
    radio::clear_station_runs();
    // No host-labeled banks: a station's playlist is built without them.
    radio::host_loaded = true;
    radio::host_tracks.clear();
    radio::merged_tracks.clear();
    radio::merged_tracks.push(track("Song A", "Song", 20000, false, 0, 0x501));
    radio::merged_tracks.push(track("Host 1", "Host", 3000, true, 1, 0x502));
    radio::merged_tracks.push(track("Ad 1", "Ad", 4000, true, 1, 0x502));
    radio::merged_tracks.push(track("Song B", "Song", 25000, false, 0, 0x501));
    radio::merged_at[0] = 0;
    radio::merged_len[0] = 3;
    radio::merged_at[1] = 3;
    radio::merged_len[1] = 1;
    radio::station_search.resize(0);
    radio::apply_station_filter();
    radio::selected_station = 0;
}

fn wait<F>() -> bool {
    for k in 500 {
        radiosim::poll();
        if F() { return true; }
        sleep_ms(10);
    }
    return false;
}

fn station_index(name: const u8[:]) -> i64 {
    for s, i in radio::stations { if radio::txt(s.name) == name { return i; } }
    return -1;
}

fn live() {
    check::that(audioplay::use_offline(), "live: offline mixer opened");
    radiosim::poll();
    check::that(radiosim::can_simulate() && radiosim::button_text() == "Tune In", "live: a station can be tuned in");
    check::that(radiosim::can_zap(), "live: stations to zap between");
    radiosim::toggle();
    check::that(radiosim::simulating && radiosim::playing_station == 0, "live: on the air");
    check::that(radiosim::button_text() == "Stop Radio", "live: the button stops it");
    check::that(radiosim::status == "Tuning station...", str("live: tuning ", radiosim::status));
    let played = wait() { radiosim::voice.id != 0 };
    check::that(played, "live: the first window plays");
    guard played else { radiosim::stop(); audio::close(); return; }
    let b = radiosim::broadcasts[radiosim::cur];
    check::that(b.planned && b.timeline >= 3600.0, "live: an hour-long broadcast is planned");
    check::that(radiosim::window_start >= 0.0 && radiosim::window_start < 30.0, str("live: the clock's place ", radiosim::window_start));
    check::that(starts_with(radiosim::now_text, "Now: "), str("live: now playing ", radiosim::now_text));
    check::that(starts_with(radiosim::status, "Sim FM \xc2\xb7 0:"), str("live: status ", radiosim::status));
    var ads = 0;
    for s in radiosim::sources[b.src_at..b.src_at + b.src_len] { if s.kind == awc::RadioSimClipKind.Ad { ads++; } }
    check::eq(ads, 2, "live: the station's ad, and again from the shared pool");

    // Skip: the station's clock moves to its next song.
    let before = radiosim::position();
    radiosim::skip();
    check::that(radiosim::status == "Tuning Sim FM...", str("live: skip tunes again ", radiosim::status));
    let skipped = wait() { radiosim::voice.id != 0 && radiosim::window_thread < 0 && !radiosim::want_window };
    check::that(skipped, "live: skipped");
    check::that(radiosim::window_start > before + 1.0, str("live: skip moves on to ", radiosim::window_start));
    var at_song = false;
    for e in radiosim::cur_events() {
        if radiosim::clip_source(e).kind == awc::RadioSimClipKind.Song && abs(e.start_seconds - radiosim::window_start) < 0.5 {
            at_song = true;
        }
    }
    check::that(at_song, "live: skip lands on a song's start");

    // The window ends: the next minute follows.
    let first_window = radiosim::window_start;
    audio::stop(radiosim::voice);
    radiosim::poll();
    check::that(radiosim::want_window || radiosim::window_thread >= 0, "live: the next window is on its way");
    let next = wait() { radiosim::voice.id != 0 && radiosim::window_thread < 0 && !radiosim::want_window };
    check::that(next, "live: the next window plays");
    check::that(abs(radiosim::window_start - (first_window + 60.0)) < 0.001, str("live: a minute on ", radiosim::window_start));

    // Zapping: Next > tunes the next station with something to play.
    radiosim::zap(1);
    check::eq(radio::selected_station, station_index("Two FM"), "live: Next > selects the next station");
    check::that(radiosim::status == "Tuning Two FM...", str("live: zap status ", radiosim::status));
    check::that(radiosim::request.tuning, "live: a zap asks for the tuning static");
    let sim_fm = radiosim::cur;
    let planned = wait() { radiosim::cur != sim_fm };
    check::that(planned, "live: a new station's plan is the ticker's once it is built");
    let zapped = wait() { radiosim::voice.id != 0 && radiosim::playing_station == radio::selected_station && radiosim::window_thread < 0 };
    check::that(zapped, "live: the next station plays");
    check::eq(radiosim::broadcasts.len, 2, "live: each station has its broadcast");
    let two = radiosim::cur;
    radiosim::zap(1);
    check::eq(radio::selected_station, station_index("Sim FM"), "live: Next > skips a station with nothing and wraps");
    check::that(radiosim::cur != two && radiosim::cur >= 0, "live: a station planned before is the ticker's plan at once");
    check::eq(radiosim::playing_station, radio::selected_station, "live: and the status names it at once");
    let back = wait() { radiosim::voice.id != 0 && radiosim::playing_station == radio::selected_station && radiosim::window_thread < 0 };
    check::that(back, "live: back on the first station");
    check::eq(radiosim::broadcasts.len, 2, "live: its broadcast is kept");
    radiosim::set_include_ads(false);
    for x in radiosim::broadcasts { check::that(x.stale, "live: the ads toggle plans every station again"); }

    // A station without a playlist, picked in the list, stops the radio.
    radio::selected_station = station_index("Empty FM");
    radiosim::poll();
    check::that(!radiosim::simulating && radiosim::playing_station == -1, "live: a station with nothing stops it");
    check::that(radiosim::status == "Simulation stopped.", "live: stopped status");
    check::that(radiosim::voice.id == 0, "live: its voice is gone");
    radiosim::start(false);
    check::that(radiosim::status == "No playable songs for Empty FM." && !radiosim::simulating, str("live: nothing to tune ", radiosim::status));
    radio::selected_station = -1;
    radiosim::start(false);
    check::that(radiosim::status == "Select a station first.", "live: tuning needs a station");
    let idle = wait() { radiosim::window_thread < 0 };
    check::that(idle, "live: the worker finished");
    radiosim::set_include_ads(true);
    audio::close();
}

fn export_mix(dir: const u8[:]) {
    radio::selected_station = 0;
    radiosim::export_seconds[1] = 30.0;
    radiosim::export_length = 1;
    var path: u8[>..] = [];
    fsutil::join(path, dir, "mix.wav");
    radiosim::export_to(path);
    check::that(radiosim::exporting && !radiosim::can_export() && !radiosim::can_simulate() && !radiosim::can_zap(), "export: running");
    let done = wait() { !radiosim::exporting };
    check::that(done, "export: finished");
    check::that(radiosim::status == "Exported simulated mix: mix.wav", str("export: status ", radiosim::status));
    check::that(radiosim::progress == 100.0, "export: progress full");
    var wav: u8[>..] = [];
    check::that(read_file(path, wav), "export: the file is there");
    check::that(wav.len > 44 && wav[..4] == "RIFF" && wav[8..12] == "WAVE", "export: a WAV");
    check::eq(bytes::u32le(wav, 40) as i64, wav.len - 44, "export: data size");
    check::that(wav.len - 44 >= 30 * 48000 * 4, "export: at least the chosen length");
    delete_file(path);

    radiosim::export_seconds[1] = 600.0;
    radiosim::export_to(path);
    radiosim::cancel_export();
    check::that(radiosim::status == "Cancelling export...", "export: cancelling");
    let stopped = wait() { !radiosim::exporting };
    check::that(stopped, "export: cancelled run ends");
    check::that(radiosim::status == "Simulation export cancelled." && radiosim::progress == 0.0, str("export: cancelled status ", radiosim::status));
    delete_file(path);

    radio::selected_station = -1;
    radiosim::export_to(path);
    check::that(radiosim::status == "No playable station songs to export." && !radiosim::exporting, "export: needs a station");
    radiosim::status.clear();
    radiosim::export_seconds[1] = 1800.0;
    radiosim::export_length = 0;
}

fn ::test_gui_radio_sim() {
    gui_radio_sim_test::classify();
    gui_radio_sim_test::ticker();
    let dir = check::tmp("crabforge_gui_radio_sim");
    make_dir(dir);
    gui_radio_sim_test::archive(dir);
    gui_radio_sim_test::stations();
    gui_radio_sim_test::live();
    gui_radio_sim_test::export_mix(dir);
    radio::stations.clear();
    radio::clear_station_runs();
    radio::station_view.clear();
    radio::merged_tracks.clear();
    index::clear_index(game::ix);
}
