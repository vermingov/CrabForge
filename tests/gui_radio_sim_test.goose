// The Radio page's simulator: which playlist tracks it mixes, the now/next
// ticker, a live segment planned, decoded and played on the offline mixer,
// and a mix exported (and one cancelled) to WAV, on a synthetic archive of
// two Opus AWCs.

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
    radiosim::sources.push(radiosim::Source { kind: awc::RadioSimClipKind.Song, seconds: 30.0, label: radio::keep("Song A"), .. });
    radiosim::sources.push(radiosim::Source { kind: awc::RadioSimClipKind.Host, seconds: 4.0, label: radio::keep("Host 1"), .. });
    radiosim::sources.push(radiosim::Source { kind: awc::RadioSimClipKind.Song, seconds: 30.0, label: radio::keep("Song B"), .. });
    radiosim::events.clear();
    radiosim::events.push(awc::RadioBroadcastEvent { start_seconds: 0.0, end_seconds: 30.0, clip: 0, .. });
    radiosim::events.push(awc::RadioBroadcastEvent { start_seconds: 5.0, end_seconds: 9.0, clip: 1, ducks_music: true, .. });
    radiosim::events.push(awc::RadioBroadcastEvent { start_seconds: 27.5, end_seconds: 57.5, clip: 2, .. });
    radiosim::timeline = 125.0;
    radiosim::update_ticker(2.0);
    check::that(radiosim::now_text == "Now: Song A (Song)", str("ticker now: ", radiosim::now_text));
    check::that(radiosim::next_text == "Next: Song B (Song)", str("ticker next: ", radiosim::next_text));
    check::that(radiosim::status == "Live Radio \xc2\xb7 0:02 / 2:05", str("ticker status: ", radiosim::status));
    radiosim::update_ticker(6.0);
    check::that(radiosim::now_text == "Now: Song A \xc2\xb7 Host: Host 1", str("ticker talkover: ", radiosim::now_text));
    radiosim::update_ticker(40.0);
    check::that(radiosim::next_text == "Next: upcoming simulated block", "ticker after the last block");
    radiosim::events.clear();
    radiosim::sources.clear();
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

// One station whose playlist is the song and the host line.
fn station() {
    radio::stations.clear();
    radio::stations.push(radio::Station { key: radio::keep("Core.RadioStation.SIM_FM"), name: radio::keep("Sim FM"), bank_count: 0,
                                          song_count: 0, track_count: 2 });
    radio::clear_station_runs();
    radio::merged_tracks.clear();
    radio::merged_tracks.push(track("Song A", "Song", 20000, false, 0, 0x501));
    radio::merged_tracks.push(track("Host 1", "Host", 3000, true, 1, 0x502));
    radio::merged_at[0] = 0;
    radio::merged_len[0] = 2;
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

fn live() {
    check::that(audioplay::use_offline(), "sim: offline mixer opened");
    radiosim::segment_seconds = 30.0;
    check::that(radiosim::can_simulate() && radiosim::button_text() == "Simulate Radio", "sim: a station can be simulated");
    radiosim::toggle();
    check::that(radiosim::simulating && radiosim::playing_station == 0, "sim: simulating the station");
    check::that(radiosim::button_text() == "Stop Simulation", "sim: the button stops it");
    check::that(radiosim::status == "Preparing simulated broadcast...", "sim: preparing");
    check::eq(radiosim::sources.len, 2, "sim: the song and the host line are mixed");
    let played = wait() { radiosim::voice.id != 0 };
    check::that(played, "sim: the first segment plays");
    check::that(radiosim::events.len > 1 && radiosim::timeline >= 30.0, "sim: the segment's plan");
    var hosts = 0;
    for e in radiosim::events { if e.ducks_music { hosts++; } }
    check::that(hosts > 0, "sim: a host line talks over the music");
    check::that(starts_with(radiosim::now_text, "Now: Song A"), str("sim: now playing ", radiosim::now_text));
    check::that(starts_with(radiosim::status, "Live Radio \xc2\xb7 0:00 / 0:"), str("sim: live status ", radiosim::status));

    // The segment ends: the next one is planned with the history so far.
    let picks = radiosim::history.len;
    check::that(picks > 0, "sim: picks are remembered");
    audio::stop(radiosim::voice);
    radiosim::poll();
    check::that(radiosim::sim_thread >= 0 || radiosim::want_segment, "sim: the next segment is on its way");
    let again = wait() { radiosim::voice.id != 0 };
    check::that(again, "sim: the next segment plays");

    // Another station selected stops the mix.
    radio::selected_station = -1;
    radiosim::poll();
    check::that(!radiosim::simulating && radiosim::playing_station == -1, "sim: a new selection stops it");
    check::that(radiosim::status == "Simulation stopped.", "sim: stopped status");
    check::that(radiosim::voice.id == 0, "sim: its voice is gone");
    check::that(!radiosim::can_simulate() && !radiosim::can_export(), "sim: nothing to simulate without a station");
    let idle = wait() { radiosim::sim_thread < 0 };
    check::that(idle, "sim: the worker finished");
    audio::close();
}

fn export_mix(dir: const u8[:]) {
    radio::selected_station = 0;
    radiosim::export_seconds = 30.0;
    var path: u8[>..] = [];
    fsutil::join(path, dir, "mix.wav");
    radiosim::export_to(path);
    check::that(radiosim::exporting && !radiosim::can_export() && !radiosim::can_simulate(), "export: running");
    let done = wait() { !radiosim::exporting };
    check::that(done, "export: finished");
    check::that(radiosim::status == "Exported simulated mix: mix.wav", str("export: status ", radiosim::status));
    check::that(radiosim::progress == 100.0, "export: progress full");
    var wav: u8[>..] = [];
    check::that(read_file(path, wav), "export: the file is there");
    check::that(wav.len > 44 && wav[..4] == "RIFF" && wav[8..12] == "WAVE", "export: a WAV");
    check::eq(bytes::u32le(wav, 40) as i64, wav.len - 44, "export: data size");
    check::that(wav.len - 44 >= 30 * 48000 * 4, "export: at least the planned length");
    delete_file(path);

    radiosim::export_seconds = 600.0;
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
}

fn ::test_gui_radio_sim() {
    gui_radio_sim_test::classify();
    gui_radio_sim_test::ticker();
    let dir = check::tmp("crabforge_gui_radio_sim");
    make_dir(dir);
    gui_radio_sim_test::archive(dir);
    gui_radio_sim_test::station();
    gui_radio_sim_test::live();
    gui_radio_sim_test::export_mix(dir);
    radio::stations.clear();
    radio::clear_station_runs();
    radio::merged_tracks.clear();
    index::clear_index(game::ix);
}
