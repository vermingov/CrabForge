// The auto-updater shared by the CLI and the GUI (the C# Updater.cs, for
// the Goose builds).
//
// Two ways to be out of date, checked in this order:
// * a newer GitHub release on the Goose line: tags `goose-v<version>` on
//   vermingov/CrabForge, with the archive
//   for this platform attached;
// * running from a git checkout whose branch is behind its upstream: then
//   updating is a fast-forward and rebuilding with goose. A checkout that
//   still follows the old homes (the `goose-port` branch, or Crab-Port /
//   SKBwastaken remotes) follows `main` of REPOSITORY instead.
//
// Goose has no networking, so the network is `curl` and the repository is
// `git`, both run as subprocesses. Files are replaced in place: renaming
// over a running executable is allowed on Linux, and on Windows the running
// one is first renamed to `.old` (deleted at the next start).

import std;
import os;
import json;
import core.fsutil;
import core.platform;
namespace update;

let VERSION = "1.2.0";
let REPOSITORY = "vermingov/CrabForge";
let RELEASES_PAGE = "https://github.com/vermingov/CrabForge/releases";
let TAG_PREFIX = "goose-v";
let MAIN_URL = "https://github.com/vermingov/CrabForge.git";
let MAIN_BRANCH = "main";

struct Info {
    found: bool = false,
    git: bool = false,            // update by git pull + rebuild rather than a release archive
    version: u8[..32] = [],
    tag: u8[..64] = [],
    page: u8[..256] = [],
    asset_url: u8[..512] = [],
    git_root: u8[..1024] = [],
    behind: i64 = 0,              // commits, in git mode
    git_target: u8[..16] = [],    // the ref to fast-forward to: @{u} or FETCH_HEAD
}

fn asset_name() -> const u8[:] {
    if platform::is_windows() { "CrabForge-goose-win-x64.zip" } else { "CrabForge-goose-linux-x64.tar.gz" }
}

// "goose-v0.9.1", "v1.2" or "1.2.3.4-rc1" as four numbers (missing parts
// are 0, a suffix after '-' or '+' is ignored). False for anything else.
fn parse_version(text: const u8[:]) -> i64[4], bool {
    var s = text;
    if starts_with(s, TAG_PREFIX) { s = s[TAG_PREFIX.len..]; }
    if s.len > 0 && (s[0] == 'v' || s[0] == 'V') { s = s[1..]; }
    var cut = s.len;
    for c, i in s { if c == '-' || c == '+' { cut = i; break; } }
    s = s[..cut];
    var parts: i64[4] = [0; 4];
    let fields = split(s, '.');
    if fields.len == 0 || fields.len > 4 { return parts, false; }
    for f, i in fields {
        let v, ok = parse_int(f);
        if !ok || v < 0 { return parts, false; }
        parts[i] = v;
    }
    return parts, true;
}

fn newer(candidate: const u8[:], current: const u8[:]) -> bool {
    let a, aok = parse_version(candidate);
    let b, bok = parse_version(current);
    if !aok || !bok { return false; }
    for i in 4 {
        if a[i] != b[i] { return a[i] > b[i]; }
    }
    return false;
}

fn dirname(path: const u8[:]) -> const u8[:] {
    var i = path.len;
    while i > 0 && path[i - 1] != '/' && path[i - 1] != '\\' { i--; }
    return if i > 1 { path[..i - 1] } else { path[..i] };
}

// The checkout the running program was built from: the executable's folder
// or one of its parents holding both `.git` and `crabforge_gui.goose`.
fn find_git_root(out: u8[>..]&) -> bool {
    var exe: u8[>..] = [];
    if !platform::exe_path(exe) { return false; }
    var dir: u8[>..] = [];
    dir.append(dirname(exe));
    var probe: u8[>..] = [];
    for i in 8 {
        probe.clear();
        fsutil::join(probe, dir, ".git");
        let has_git = is_dir(probe) || file_exists(probe);
        probe.clear();
        fsutil::join(probe, dir, "crabforge_gui.goose");
        if has_git && file_exists(probe) {
            out.append(dir);
            return true;
        }
        let parent = dirname(dir);
        if parent.len == 0 || parent.len == dir.len { break; }
        var next: u8[>..] = [];
        next.append(parent);
        dir.clear();
        dir.append(next);
    }
    return false;
}

fn temp_file(name: const u8[:]) -> u8[>..] {
    var dir: u8[>..] = [];
    platform::temp_dir(dir);
    var out: u8[>..] = [];
    fsutil::join(out, dir, name);
    return out;
}

// Fetches `url` into `path` with curl. False on any failure.
fn download(url: const u8[:], path: const u8[:]) -> bool {
    let args = ["curl", "-fsL", "--max-time", "600", "-H", "User-Agent: CrabForge-Updater",
                "-H", "Accept: application/vnd.github+json", "-o", path, url];
    return platform::run(args) == 0;
}

// Picks the newest non-draft, non-prerelease release on the Goose line from
// the GitHub API's release list, filling `info` when it is newer than `current`.
fn pick_release(text: u8[:], current: const u8[:], info: Info&) -> bool {
    var doc: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root, err = json::parse(text, doc, decoded);
    guard root else { return false; }
    var best: u8[..64] = [];
    json::each(root) { rel =>
        let tag, has_tag = json::as_string(json::member(rel, "tag_name"));
        let draft, d_ok = json::as_bool(json::member(rel, "draft"));
        let pre, p_ok = json::as_bool(json::member(rel, "prerelease"));
        if has_tag && starts_with(tag, TAG_PREFIX) && !draft && !pre && tag.len <= 64 {
            let v, vok = parse_version(tag);
            if vok && newer(tag, current) && (best.len == 0 || newer(tag, best)) {
                best.clear();
                best.append(tag);
                info.tag.clear();
                info.tag.append(tag);
                info.version.clear();
                info.version.append(tag[TAG_PREFIX.len..min(tag.len, TAG_PREFIX.len + 32)]);
                info.page.clear();
                let page, page_ok = json::as_string(json::member(rel, "html_url"));
                info.page.append(if page_ok && starts_with(page, "https://github.com/") && page.len <= 256 { page } else { RELEASES_PAGE });
                info.asset_url.clear();
                let assets = json::member(rel, "assets");
                if assets {
                    json::each(assets) { a =>
                        let name, n_ok = json::as_string(json::member(a, "name"));
                        let url, u_ok = json::as_string(json::member(a, "browser_download_url"));
                        if n_ok && u_ok && name == asset_name() && url.len <= 512 {
                            info.asset_url.append(url);
                        }
                    };
                }
            }
        }
    };
    if best.len == 0 { return false; }
    info.found = true;
    return true;
}

fn read_trimmed_int(path: const u8[:]) -> i64 {
    var text: u8[>..] = [];
    if !read_file(path, text) { return 0; }
    let n, ok = parse_int(trim(text));
    return if ok { n } else { 0 };
}

// A git command's output, trimmed; empty when it fails.
fn git_output(args: const u8[:][:], out: u8[>..]&) {
    let path = temp_file("crabforge-git-out.txt");
    var text: u8[>..] = [];
    if platform::run(args, path) == 0 && read_file(path, text) { out.append(trim(text)); }
    delete_file(path);
}

// Whether the checkout follows a branch or remote the project has left:
// the `goose-port` branch, or the Crab-Port and SKBwastaken repositories.
fn follows_old_home(upstream: const u8[:], remote_url: const u8[:]) -> bool {
    return upstream.len == 0 || ends_with(upstream, "/goose-port") ||
           find(remote_url, "Crab-Port/") >= 0 || find(remote_url, "SKBwastaken/") >= 0;
}

// The ref to update to: the upstream branch, or FETCH_HEAD holding
// REPOSITORY's main for a checkout that follows an old home. Empty when
// nothing could be fetched.
fn git_target(root: const u8[:], out: u8[>..]&) {
    var upstream: u8[>..] = [];
    git_output(["git", "-C", root, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], upstream);
    var remote_url: u8[>..] = [];
    let slash = find(upstream, "/");
    if slash > 0 {
        let key = str("remote.", upstream[..slash], ".url");
        git_output(["git", "-C", root, "config", "--get", key], remote_url);
    }
    if follows_old_home(upstream, remote_url) {
        if platform::run(["git", "-C", root, "fetch", "--quiet", MAIN_URL, MAIN_BRANCH]) == 0 { out.append("FETCH_HEAD"); }
        return;
    }
    if platform::run(["git", "-C", root, "fetch", "--quiet"]) == 0 { out.append("@{u}"); }
}

fn git_behind(root: const u8[:], target: const u8[:]) -> i64 {
    if target.len == 0 { return 0; }
    let out = temp_file("crabforge-git-behind.txt");
    let range = str("HEAD..", target);
    let count = ["git", "-C", root, "rev-list", "--count", range];
    if platform::run(count, out) != 0 { return 0; }
    let n = read_trimmed_int(out);
    delete_file(out);
    return n;
}

// Looks for an update to `current`. Never fails loudly: no network, no curl
// or no git simply means no update found.
fn check(current: const u8[:]) -> Info {
    var info = Info { .. };
    var root: u8[>..] = [];
    let in_git = find_git_root(root);
    let list = temp_file("crabforge-releases.json");
    var text: u8[>..] = [];
    let url = str("https://api.github.com/repos/", REPOSITORY, "/releases?per_page=30");
    if download(url, list) && read_file(list, text) {
        pick_release(text, current, info);
    }
    delete_file(list);
    if !info.found && in_git {
        var target: u8[>..] = [];
        git_target(root, target);
        let behind = git_behind(root, target);
        if behind > 0 {
            info.found = true;
            info.git = true;
            info.behind = behind;
            info.git_target.append(target);
            info.tag.clear();
            format(info.tag, "git (+", behind, " commit", if behind == 1 { "" } else { "s" }, ")");
            info.page.append(RELEASES_PAGE);
        }
    }
    if in_git && root.len <= 1024 { info.git_root.append(root); }
    return info;
}

// Moves `from` over `to`, keeping the old file as `to.old` when the OS will
// not replace a running executable.
fn replace_file(from: const u8[:], to: const u8[:]) -> bool {
    if rename_file(from, to) { return true; }
    let old = str(to, ".old");
    delete_file(old);
    if !rename_file(to, old) { return false; }
    return rename_file(from, to);
}

// Deletes the `.old` executables a previous update left behind.
fn clean_old(app_dir: const u8[:]) {
    var names: u8[>..] = [];
    if !list_dir(app_dir, names) { return; }
    var path: u8[>..] = [];
    each_split(names, '\n') {
        if ends_with(it, ".old") {
            path.clear();
            fsutil::join(path, app_dir, it);
            delete_file(path);
        }
    };
}

fn app_dir(out: u8[>..]&) -> bool {
    var exe: u8[>..] = [];
    if !platform::exe_path(exe) { return false; }
    out.append(dirname(exe));
    return true;
}

// Installs the update. `progress(text)` reports each step. Returns an
// error message, empty on success; the caller then restarts.
fn apply<F>(info: const Info&) -> u8[>..] {
    var err: u8[>..] = [];
    var dir: u8[>..] = [];
    if !app_dir(dir) { err.append("cannot find the program's folder"); return err; }

    if info.git {
        let root = info.git_root;
        F("Pulling the latest changes with git...");
        let merge = ["git", "-C", root, "merge", "--ff-only", info.git_target];
        if platform::run(merge) != 0 { err.append("git update failed (local changes or a diverged branch?)"); return err; }
        var exe: u8[>..] = [];
        platform::exe_path(exe);
        for target in ["crabforge_gui", "crabforge"] {
            F(str("Building ", target, "..."));
            let src = str(root, "/", target, ".goose");
            let staged = str(dir, "/", target, ".new");
            let build = ["goose", "build", src, "-o", staged];
            if platform::run(build) != 0 { err.append(str("goose build of ", target, " failed")); return err; }
            var final_name: u8[>..] = [];
            fsutil::join(final_name, dir, target);
            if platform::is_windows() { final_name.append(".exe"); }
            if !replace_file(str(staged, if platform::is_windows() { ".exe" } else { "" }), final_name) && !replace_file(staged, final_name) {
                err.append(str("cannot replace ", final_name));
                return err;
            }
        }
        return err;
    }

    if info.asset_url.len == 0 {
        err.append(str("no ", asset_name(), " in release ", info.tag, "; open ", info.page));
        return err;
    }
    // Staged inside the program's folder so the final renames stay on one volume.
    var stage: u8[>..] = [];
    fsutil::join(stage, dir, ".update");
    make_dir(stage);
    var archive: u8[>..] = [];
    fsutil::join(archive, stage, asset_name());
    F(str("Downloading ", info.tag, "..."));
    if !download(info.asset_url, archive) { err.append("download failed"); return err; }
    var unpacked: u8[>..] = [];
    fsutil::join(unpacked, stage, "files");
    make_dir(unpacked);
    F("Unpacking...");
    // tar reads .tar.gz everywhere and .zip on Windows 10 and later (bsdtar).
    let untar = ["tar", "-xf", archive, "-C", unpacked];
    if platform::run(untar) != 0 { err.append("cannot unpack the update"); return err; }
    var names: u8[>..] = [];
    if !list_dir(unpacked, names) { err.append("the update archive is empty"); return err; }
    let ok = install_files(unpacked, dir);
    delete_file(archive);
    if !ok { err.append("cannot replace the program's files (is the folder writable?)"); }
    return err;
}

// Moves an unpacked release into the program's folder `dir`: its files, and
// the files of its folders (licenses/), making those folders as needed.
// False when a file could not be replaced.
// shortcut: folders one level deep, as the release archives have; recurse if they nest deeper.
fn install_files(unpacked: const u8[:], dir: const u8[:]) -> bool {
    var failed = false;
    fn move_files(src: const u8[:], dst: const u8[:]) {
        var files: u8[>..] = [];
        if !list_dir(src, files) { failed = true; return; }
        var a: u8[>..] = [];
        var b: u8[>..] = [];
        each_split(files, '\n') {
            if it.len > 0 && !failed {
                a.clear();
                fsutil::join(a, src, it);
                b.clear();
                fsutil::join(b, dst, it);
                if !is_dir(a) && !replace_file(a, b) { failed = true; }
            }
        };
    }
    move_files(unpacked, dir);
    var names: u8[>..] = [];
    if !list_dir(unpacked, names) { return false; }
    var from: u8[>..] = [];
    var to: u8[>..] = [];
    each_split(names, '\n') {
        if it.len > 0 && !failed {
            from.clear();
            fsutil::join(from, unpacked, it);
            if is_dir(from) {
                to.clear();
                fsutil::join(to, dir, it);
                if !is_dir(to) { make_dir(to); }
                move_files(from, to);
            }
        }
    };
    return !failed;
}

// Starts the updated program; the caller exits right after.
fn restart(args: const u8[:][:]) -> bool {
    var exe: u8[>..] = [];
    if !platform::exe_path(exe) { return false; }
    var argv: (const u8[:])[>..] = [];
    argv.push(exe);
    for a in args { argv.push(a); }
    return platform::spawn(argv, "", false) >= 0;
}
