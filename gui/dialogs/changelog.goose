// ChangelogDialog: the release notes, newest first.

import std;
import ui;
import gui.theme;
import gui.stores.changelog;
import gui.dialogs.common;
namespace dialogs;

// A release card's measures (RfCard, CornerRadius 6, Padding 12, Margin
// 0,0,0,10): the version badge row, then (Spacing 6) its highlights
// (Margin 2,4,0,0), each a "-" column 14 wide and the text, Margin 0,2.
let CARD_PAD: f32 = 13.0;
let CARD_GAP: f32 = 10.0;

// The badge's 11 px line in Cascadia Mono (ascent + descent 2380/2048 em),
// not our monospace font's taller one, and its Padding 2 above and below.
fn badge_h() -> f32 { 11.0 * 2380.0 / 2048.0 + 4.0 }

fn highlight_w(card_w: f32) -> f32 { card_w - 2.0 * CARD_PAD - 2.0 - 14.0 }

fn measure_card(r: stores::Release, card_w: f32) -> f32 {
    var h = 2.0 * CARD_PAD + badge_h() + 6.0 + 4.0;
    for line in stores::HIGHLIGHTS[r.first..r.first + r.count] { h += 4.0 + wrapped_h(theme::fonts.text, line, highlight_w(card_w), LINE_H); }
    return h;
}

// The cards' heights, kept while the width and font stay: wrapping every
// release's notes twice a frame cost most of a core while the dialog was open.
var heights: f32[>..] = [];
var heights_w: f32 = -1.0;
var heights_font = ui::Font { id: 0 };

fn card_h(i: i64, card_w: f32) -> f32 {
    if card_w != heights_w || theme::fonts.text != heights_font || heights.len != stores::RELEASES.len {
        heights.clear();
        for r in stores::RELEASES { heights.push(measure_card(r, card_w)); }
        heights_w = card_w;
        heights_font = theme::fonts.text;
    }
    return heights[i];
}

fn release_card(ctx: ui::Context, i: i64, w: f32) {
    let h = card_h(i, w);
    let r = stores::RELEASES[i];
    ui::layout_space_begin(ctx, ui::STATIC, h, 64);
    ui::layout_space_push(ctx, ui::rect(0.0, 0.0, w, h));
    card(ctx, theme::pal.card, 6.0);
    // The badge: the version on RfAccent (CornerRadius 4, Padding 6,2), white 11 px mono.
    let mono = theme::fonts.mono;
    let bh = badge_h();
    let bw = ui::text_width(mono, r.version) + 12.0;
    ui::layout_space_push(ctx, ui::rect(CARD_PAD, CARD_PAD, bw, bh));
    let bs, br = ui::widget(ctx);
    if bs != ui::WIDGET_INVALID {
        ui::fill_rect(ctx, br, 4.0, theme::pal.accent);
        theme::text_at(ctx, br.x + 6.0, br, r.version, mono, theme::WHITE);
    }
    let small = theme::fonts.small;
    let dw = ui::text_width(small, r.date);
    ui::layout_space_push(ctx, ui::rect(w - CARD_PAD - dw, CARD_PAD, dw, bh));
    let ds, dr = ui::widget(ctx);
    if ds != ui::WIDGET_INVALID { theme::text_at(ctx, dr.x, dr, r.date, small, theme::pal.subtle); }
    let bold = theme::fonts.semibold13;
    ui::layout_space_push(ctx, ui::rect(CARD_PAD + bw + 8.0, CARD_PAD, w - 2.0 * CARD_PAD - bw - 8.0 - dw - 4.0, bh));
    let ts, tr = ui::widget(ctx);
    if ts != ui::WIDGET_INVALID {
        var t: u8[>..] = [];
        fit_text(t, bold, r.title, tr.w);
        theme::text_at(ctx, tr.x, tr, t, bold, theme::pal.text);
    }
    let f = theme::fonts.text;
    let tw = highlight_w(w);
    var y = CARD_PAD + bh + 6.0 + 4.0;
    for line in stores::HIGHLIGHTS[r.first..r.first + r.count] {
        let lh = wrapped_h(f, line, tw, LINE_H);
        ui::layout_space_push(ctx, ui::rect(CARD_PAD + 2.0, y + 2.0, 14.0, ui::info(f).height));
        text(ctx, "-", theme::fonts.bold, theme::pal.accent);
        ui::layout_space_push(ctx, ui::rect(CARD_PAD + 16.0, y + 2.0, tw, lh));
        wrapped(ctx, line, f, theme::pal.text, LINE_H);
        y += lh + 4.0;
    }
    ui::layout_space_end(ctx);
}

// ChangelogDialog.axaml: 540 by 520, a DockPanel (Margin 16): the title and
// its line (Spacing 2, Margin 0,0,0,12) at the top, Close (Margin 0,12,0,0)
// at the bottom, the release cards scrolling between.
fn draw_changelog(ctx: ui::Context, w: f32, h: f32) {
    let dw: f32 = 540.0;
    let dh = min(520.0, h - 40.0);
    if !begin_fixed(ctx, "What's New in CrabForge", w, h, dw, dh) { end_closed(ctx); return; }
    var s = stack(ctx, 16.0, 16.0, dw, 2.0);
    text_row(ctx, s, "What's New in CrabForge", theme::fonts.title, theme::pal.text);
    text_row(ctx, s, "Recent highlights, performance improvements, and fixes.", theme::fonts.text, theme::pal.subtle);
    let list_h = dh - s.y - 12.0 - 12.0 - theme::DIALOG.h - 16.0;
    let card_w = s.w;
    var content_h: f32 = 0.0;
    for i in stores::RELEASES.len { content_h += card_h(i, card_w) + CARD_GAP; }
    gap(ctx, 12.0);
    ui::layout_space_begin(ctx, ui::STATIC, list_h, 1);
    ui::layout_space_push(ctx, ui::rect(s.x, 0.0, card_w, list_h));
    let area = ui::widget_bounds(ctx);
    scroll_wheel(ctx, "changelog_list", area, content_h);
    var st = ui::style(ctx);
    st.window.group_padding = float2 { 0.0, 0.0 };
    ui::push_style(ctx, st);
    if ui::group_begin(ctx, "changelog_list", ui::WINDOW_NO_SCROLLBAR) {
        for i in stores::RELEASES.len {
            release_card(ctx, i, card_w);
            gap(ctx, CARD_GAP);
        }
        ui::group_end(ctx);
    }
    ui::pop_style(ctx);
    scroll_thumb(ctx, "changelog_list", area, content_h);
    ui::layout_space_end(ctx);
    s.y += 12.0 + list_h;
    s.spacing = 0.0;
    let labels = ["Close"];
    let b = button_row(ctx, s, 12.0, "", labels, true);
    if b == 0 || escape() || enter() { close(ctx); }
    end(ctx);
}
