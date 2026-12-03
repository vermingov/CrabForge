// The GUI tests that reach worker threads or the gfx packages, so they run
// only AOT: goose build crabforge_gui_tests.goose -o /tmp/cfgt && /tmp/cfgt
// (crabforge_tests.goose stays runnable in-process with `goose`.)

import os;
import tests.check;
import gui.settings;
import tests.gui_audio_test;
import tests.gui_radio_sim_test;
import tests.gui_click_test;
import tests.gui_render_gpu_test;
import tests.gui_viewer_keys_test;
import tests.gui_peds_keys_test;
import tests.gui_main_keys_test;
import tests.gui_models_test;
import tests.gui_view3d_test;
import tests.gui_preview_fps_test;
import tests.gui_export_all_test;
import tests.gui_page_open_test;
import tests.gui_world_links_test;
import tests.gui_lod_skip_test;
import tests.gui_pacing_test;

fn main() {
    // Settings files these tests write go to scratch, never to the user's profile.
    settings::base_override.append(check::tmp("crabforge_gui_tests_data"));
    make_dir(settings::base_override);
    test_gui_audio();
    test_gui_radio_sim();
    test_gui_click();
    test_gui_render_gpu();
    test_gui_viewer_keys();
    test_gui_peds_keys();
    test_gui_main_keys();
    test_gui_models();
    test_gui_view3d();
    test_gui_preview_fps();
    test_gui_export_all();
    test_gui_page_open();
    test_gui_world_links();
    test_gui_world_entire_map();
    test_gui_lod_skip();
    test_gui_pacing();
    check::finish();
}
