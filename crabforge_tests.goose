// Runs every CrabForge test: goose crabforge_tests.goose
import os;
import tests.check;
import gui.settings;
import tests.zlib_test;
import tests.fsutil_test;
import tests.netfmt_test;
import tests.rpf9_test;
import tests.carve_test;
import tests.awc_test;
import tests.radio_test;
import tests.shaders_test;
import tests.ttpf_test;
import tests.world_test;
import tests.index_test;
import tests.model_test;
import tests.update_test;
import tests.policy_test;
import tests.peds_test;
import tests.gui_render_test;
import tests.gui_viewer_test;
import tests.gui_stores_test;
import tests.gui_gate_test;
import tests.gui_icons_test;

fn main() {
    // Settings files the GUI tests write go to scratch, never to the user's profile.
    settings::base_override.append(check::tmp("crabforge_tests_data"));
    make_dir(settings::base_override);
    test_zlib();
    test_zlib_cases();
    test_fsutil();
    test_netfmt();
    test_rpf9();
    test_carve();
    test_awc();
    test_radio();
    test_shaders();
    test_ttpf();
    test_world();
    test_index();
    test_model();
    test_update();
    test_policy();
    test_peds();
    test_gui_render();
    test_gui_viewer();
    test_gui_stores();
    test_gui_gate();
    test_gui_icons();
    check::finish();
}
