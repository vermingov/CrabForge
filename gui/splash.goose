// The start-up splash (SplashWindow): the CrabForge logo, 180 px, in the
// middle of the window while the index, the tree and the .ttpf texture
// stores load; the main window's contents take its place once they have.
// The C# showed it in a borderless window of its own before the main one;
// gfx opens one window, so it is drawn in that.

import std;
import gfx;
import ui;
import gui.theme;
namespace splash;

// gui/logo.png at 360 x 360 RGBA8, twice the size it shows at, for
// high-density displays.
let IMAGE = embed_file("splash_360.rgba");
let SIZE: u16 = 360;
let SHOWN: f32 = 180.0;

var tex = gfx::Texture { id: 0 };

fn draw(ctx: ui::Context, w: f32, h: f32) {
    let side: i64 = SIZE;
    if tex.id == 0 && IMAGE.len == side * side * 4 {
        tex = gfx::texture2d(side, side);
        gfx::update_texture(tex, IMAGE);
    }
    if !ui::begin(ctx, "splash", ui::rect(0.0, 0.0, w, h), ui::WINDOW_NO_SCROLLBAR | ui::WINDOW_NO_INPUT | ui::WINDOW_BACKGROUND) {
        ui::end(ctx);
        return;
    }
    ui::fill_rect(ctx, ui::rect(0.0, 0.0, w, h), 0.0, theme::pal.surface);
    if tex.id != 0 {
        let img = ui::Image { texture: tex.id, w: SIZE, h: SIZE, region: [0, 0, SIZE, SIZE] };
        ui::draw_image(ctx, ui::rect(floor((w - SHOWN) * 0.5), floor((h - SHOWN) * 0.5), SHOWN, SHOWN), img, ui::rgb(255, 255, 255));
    }
    ui::end(ctx);
}
