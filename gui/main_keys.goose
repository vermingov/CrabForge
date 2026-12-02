// The main window's navigation keys in Explorer, Audio and Radio mode:
// MainWindow.OnWindowKeyDown's block after the Peds keys. With the user's
// bindings (W/S/A/D/Space/M by default):
//   PlayPause    the preview pane plays or stops; a video's pane opens the viewer
//   ToggleMute   the audio pane mutes
//   Right, NextSubItem   the pane takes the keys; Left, PrevSubItem   it gives them back
//   Up, Down, PrevFile, NextFile   the pane's tracks while it has the keys,
//                otherwise the Radio song or bank, Audio entry or Explorer file
// The window saw keys before the focused control did, so an arrow is left
// to the list that has the keys where the C# left it to the control.
// Each key-down event acts, a held key's repeats too, as KeyDown did.

import std;
import gfx;
import ui;
import gui.gate;
import gui.stores.settings_stores;
import gui.explorer.state;
import gui.explorer.actions;
import gui.pages.explorer;
import gui.viewer.video_pane;
import gui.audio.player;
import gui.audio.pane;
import gui.radio.model;
import gui.pages.audio;
import gui.pages.radio;
namespace mainkeys;

// app.goose's modes.
let EXPLORER = 0;
let AUDIO = 4;
let RADIO = 5;

fn bound(slot: i64, key: const u8[:]) -> bool { key == stores::binding_key(slot) }

// Once per frame from the window's keys, after the preset, Ctrl and R keys.
fn keys(ctx: ui::Context, mode: i64) {
    guard mode == EXPLORER || mode == AUDIO || mode == RADIO else { return; }
    // SetAudioPaneActive(false) on IsOpen or IsVideoMode changing: a pane
    // that closed or turned to a video keeps nothing of the keys.
    if !audio_pane(mode) {
        audioplay::pane_active = false;
        audioplay::pane_focus = false;
    }
    guard !gate::keys_blocked() && !ui::wants_keyboard(ctx) else { return; }
    let plain_mask = gfx::MOD_SHIFT | gfx::MOD_CTRL | gfx::MOD_ALT | gfx::MOD_GUI;
    for e in gfx::events() {
        if e.kind != gfx::EVENT_KEY || !e.down || (e.mods & plain_mask) != 0 { continue; }
        let key = gfx::key_name(e.scancode);
        // R renamed before this block in the C#, whatever it is bound to.
        if key == "R" { continue; }
        key_down(mode, key);
    }
}

// The pane is on show with audio in it: AudioPreview.IsOpen && IsAudioMode.
// In Audio and Radio the pane shows only audio.
fn audio_pane(mode: i64) -> bool {
    guard audioplay::is_open() else { return false; }
    guard mode == EXPLORER else { return true; }
    let row = explorer::preview_row();
    return row >= 0 && viewer::is_audio_row(row);
}

// The Explorer's preview column shows a video: AudioPreview.IsVideoMode.
fn video_pane(mode: i64) -> bool {
    guard mode == EXPLORER else { return false; }
    let row = explorer::preview_row();
    return row >= 0 && !viewer::is_audio_row(row);
}

fn key_down(mode: i64, key: const u8[:]) {
    let video = video_pane(mode);
    let audio = audio_pane(mode);
    let pane_open = audio || video;

    if bound(stores::BIND_PLAY_PAUSE, key) && pane_open {
        if video { explorer::open_current(); } else { audioplay::toggle_play(); }
        return;
    }
    if bound(stores::BIND_TOGGLE_MUTE, key) && audio {
        audioplay::toggle_mute();
        return;
    }

    // Which list the keys are in: the C# e.Source.
    let page_focus = !audioplay::pane_has_focus();
    let in_tree = mode == EXPLORER && page_focus && explorer::focus_pane == explorer::PANE_TREE;
    let in_audio_groups = mode == AUDIO && page_focus && audioview::focus == audioview::FOCUS_GROUPS;
    let in_radio_songs = mode == RADIO && page_focus && radioview::focus == radioview::FOCUS_SONGS;
    let radio_list = mode == RADIO && page_focus && (radioview::focus == radioview::FOCUS_BANKS || in_radio_songs ||
        radioview::focus == radioview::FOCUS_STATIONS || radioview::focus == radioview::FOCUS_TRACKS);
    let in_groups = in_tree || in_audio_groups;
    let in_lists = in_groups || radio_list;
    let arrow = key == "Up" || key == "Down" || key == "Left" || key == "Right";

    if key == "Right" || bound(stores::BIND_NEXT_SUB, key) {
        if in_groups && key == "Right" { return; }
        if audio && !audioplay::pane_active { audioplay::activate_pane(); }
        return;
    }
    if key == "Left" || bound(stores::BIND_PREV_SUB, key) {
        if in_groups && key == "Left" { return; }
        if audioplay::pane_active { leave_pane(mode); }
        return;
    }

    let up = bound(stores::BIND_PREV_FILE, key) || key == "Up";
    let down = bound(stores::BIND_NEXT_FILE, key) || key == "Down";
    guard up || down else { return; }
    let delta: i64 = if up { -1 } else { 1 };
    if in_lists && arrow {
        // The control's own arrows: the tree's are the Explorer's (pages/explorer.goose).
        if in_audio_groups { audioview::group_arrow(delta); }
        if radio_list { radioview::list_arrow(delta); }
        return;
    }
    if audioplay::pane_active && audio {
        audioplay::step_track(delta);
        audioplay::track_scroll_to = audioplay::selected;
        return;
    }
    if in_lists { leave_pane(mode); }
    // As the C#: Radio's Songs view takes W/S even from another mode.
    if in_radio_songs || radio::songs_mode { radioview::step_song(delta, mode == RADIO); }
    else if mode == RADIO { radioview::step_bank(delta); }
    else if mode == AUDIO { audioview::step_file(delta); }
    else { explorer::step_file(delta); }
}

// SetAudioPaneActive(false, focusControl: true): the page's list on show
// takes the keys back.
fn leave_pane(mode: i64) {
    audioplay::pane_active = false;
    audioplay::pane_focus = false;
    if mode == EXPLORER { explorer::focus_pane = explorer::PANE_LIST; }
    else if mode == AUDIO { audioview::focus = audioview::FOCUS_LIST; }
    else { radioview::focus_active_list(); }
}
