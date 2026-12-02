import std;
import core.update.updater;
import core.fsutil;
import tests.check;

fn ::test_update() {
    check::that(update::follows_old_home("origin/goose-port", "https://github.com/vermingov/CrabForge.git"), "git: goose-port branch is an old home");
    check::that(update::follows_old_home("origin/main", "https://github.com/Crab-Port/CrabForge.git"), "git: Crab-Port remote is an old home");
    check::that(update::follows_old_home("up/main", "git@github.com:SKBwastaken/CrabForge.git"), "git: SKBwastaken remote is an old home");
    check::that(update::follows_old_home("", ""), "git: no upstream follows main");
    check::that(!update::follows_old_home("origin/main", "https://github.com/vermingov/CrabForge.git"), "git: vermingov main is followed as is");
    check::that(!update::follows_old_home("origin/my-feature", "https://github.com/someone/CrabForge.git"), "git: another fork's branch is followed as is");
    check::that(update::newer("goose-v0.9.2", "0.9.1"), "update newer patch");
    check::that(update::newer("goose-v1.0", "0.9.9.9"), "update newer major");
    check::that(!update::newer("goose-v0.9.1", "0.9.1"), "update same is not newer");
    check::that(!update::newer("goose-v0.9.0", "0.9.1"), "update older is not newer");
    check::that(update::newer("v0.10.0-rc1", "0.9.1"), "update suffix ignored");
    check::that(!update::newer("goose-vX", "0.9.1"), "update garbage tag");
    let text = """
        [{"tag_name":"v0.9.5","draft":false,"prerelease":false,"html_url":"https://github.com/Crab-Port/CrabForge/releases/tag/v0.9.5","assets":[]},
         {"tag_name":"goose-v0.9.3","draft":false,"prerelease":false,"html_url":"https://github.com/Crab-Port/CrabForge/releases/tag/goose-v0.9.3",
          "assets":[{"name":"CrabForge-goose-linux-x64.tar.gz","browser_download_url":"https://github.com/x/l.tgz"},
                    {"name":"CrabForge-goose-win-x64.zip","browser_download_url":"https://github.com/x/w.zip"}]},
         {"tag_name":"goose-v0.9.4","draft":true,"prerelease":false,"assets":[]},
         {"tag_name":"goose-v0.9.2","draft":false,"prerelease":false,"assets":[]}]
        """;
    var buf: u8[>..] = [];
    buf.append(text);
    var info = update::Info { .. };
    check::that(update::pick_release(buf, "0.9.1", info), "update finds the goose release");
    check::that(info.tag == "goose-v0.9.3", "update picks the newest non-draft goose tag");
    check::that(info.version == "0.9.3", "update version text");
    check::that(info.asset_url.len > 0, "update finds this platform's asset");
    var none = update::Info { .. };
    check::that(!update::pick_release(buf, "0.9.3", none), "update nothing newer");

    // Installing replaces the program's files and brings the archive's folders along.
    let root = check::tmp("crabforge_update_install");
    var src: u8[>..] = [];
    fsutil::join(src, root, "unpacked");
    var dst: u8[>..] = [];
    fsutil::join(dst, root, "app");
    var src_lic: u8[>..] = [];
    fsutil::join(src_lic, src, "licenses");
    for d in [root[..], src[..], src_lic[..], dst[..]] { make_dir(d); }
    let new_exe = str(src, "/crabforge");
    let new_lic = str(src_lic, "/SDL-LICENSE.txt");
    let old_exe = str(dst, "/crabforge");
    assert(write_file(new_exe, "new program") && write_file(new_lic, "licence text") && write_file(old_exe, "old program"));
    check::that(update::install_files(src, dst), "update installs the archive");
    var got: u8[>..] = [];
    check::that(read_file(old_exe, got) && got == "new program", "update replaces the program");
    let installed_lic = str(dst, "/licenses/SDL-LICENSE.txt");
    got.clear();
    check::that(read_file(installed_lic, got) && got == "licence text", "update installs the licenses folder");
    for f in [new_exe[..], new_lic[..], old_exe[..], installed_lic[..]] { delete_file(f); }
    for d in [str(dst, "/licenses")[..], src_lic[..], src[..], dst[..], root[..]] { delete_dir(d); }
}
