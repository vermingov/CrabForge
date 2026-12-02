// The icons: on Windows the C#'s Segoe glyphs, from the system's own font,
// merged into the text font and moved to sit centred on its line; elsewhere
// Lucide's. Moving a font's glyphs (gui/segoe.goose) is checked on Lucide,
// which every platform has. Runs in-process: font atlases need no gfx.

import std;
import vec;
import ui;
import core.platform;
import gui.theme;
import gui.icons;
import tests.check;
namespace gui_icons_test;

// Lucide and its copy moved 200 units down, in one atlas: each glyph of the
// copy sits that much lower, at the same size.
fn shift_moves_glyphs() {
    var moved: u8[>..] = [];
    check::that(theme::shift_glyphs(theme::LUCIDE, 200, moved), "a TrueType font's glyphs can be moved");
    let hhea, hhea_len = theme::ttf_table(theme::LUCIDE, "hhea");
    check::that(hhea >= 0, "the font has its vertical metrics");
    guard hhea >= 0 else { return; }
    let line = theme::be16s(theme::LUCIDE, hhea + 4) - theme::be16s(theme::LUCIDE, hhea + 6);
    let px: f32 = 40.0;
    let a = ui::create_font_atlas();
    defer ui::destroy(a);
    let range: u32[2] = [icons::FIRST, icons::LAST];
    let star: u32 = 0xe176;
    // An icon font has no '?': the star stands in for a missing glyph.
    let config = ui::FontConfig { fallback_glyph: star };
    let plain = ui::add_font_from_memory(a, theme::LUCIDE, px, config, range);
    let shifted = ui::add_font_from_memory(a, moved, px, config, range);
    check::that(ui::bake(a, 1.0), "the moved font bakes");
    let g0, has0 = ui::find_glyph(plain, star);
    let g1, has1 = ui::find_glyph(shifted, star);
    check::that(has0 && has1, "both have the star");
    let want = 200.0 * px / line;
    check::that(abs((g1.y0 - g0.y0) - want) < 1.0 && abs((g1.y1 - g0.y1) - want) < 1.0,
                str("its glyph is ", want, " px lower: top ", g1.y0 - g0.y0, ", bottom ", g1.y1 - g0.y1));
    check::that(abs(g1.xadvance - g0.xadvance) < 0.01 && abs((g1.x1 - g1.x0) - (g0.x1 - g0.x0)) < 0.01, "and no wider");
}

// Windows: the font is there, the icons are the C#'s codepoints, and a
// glyph that fills the em sits centred on the text's line. Elsewhere none
// is looked for and the icons stay Lucide's.
fn segoe_on_windows() {
    var path: u8[>..] = [];
    if !platform::is_windows() {
        check::that(!theme::segoe_path(path), "no Segoe font is looked for off Windows");
        return;
    }
    check::that(theme::segoe_path(path), "Windows has a Segoe icon font");
    if theme::fonts.atlas.id == 0 { theme::fonts = theme::load_fonts(1.0); }
    check::that(theme::segoe.len > 0, str("it loads and its glyphs move: ", path));
    check::that(icons::FOLDER == "\xee\xa2\xb7", "the folder icon is the C#'s Segoe U+E8B7");
    check::that(icons::STAR == "\xee\x9c\xb5", "and the star U+E735");
    check::that(icons::STAR_OUTLINE == "\xee\x9c\xb4", "the sidebar's outline star U+E734");
    check::that(icons::MODELS == "\xee\x9e\xb8" && icons::MODELS_VEHICLES == "\xee\xa0\x84" && icons::MODELS_WEAPONS == "\xee\x9e\xa8"
                && icons::MODELS_CHARACTERS == "\xee\x9d\xbb" && icons::MODELS_ANIMALS == "\xee\xa3\xbd"
                && icons::MODELS_CLOTHING == "\xee\xa3\x94" && icons::MODELS_AIR_SEA == "\xee\x9c\x89",
                "the Models tab and groups are GlyphFor's U+E7B8, E804, E7A8, E77B, E8FD, E8D4, E709");
    let folder, has_folder = ui::find_glyph(theme::fonts.text, 0xe8b7);
    check::that(has_folder && abs(folder.xadvance - 13.0) < 0.5, "the text font has it, 13 px wide (FontSize 13)");
    let star, has_star = ui::find_glyph(theme::fonts.text, 0xe735);
    let info = ui::info(theme::fonts.text);
    check::that(has_star && abs((star.y0 + star.y1) / 2.0 - info.height / 2.0) < 1.5,
                str("an em-filling glyph sits centred on the text's line: ", (star.y0 + star.y1) / 2.0, " of ", info.height));
}

fn ::test_gui_icons() {
    gui_icons_test::shift_moves_glyphs();
    gui_icons_test::segoe_on_windows();
}
