// Bindings to native/platform.c (listed in each root's .build sidecar).

import std;
import os;
namespace platform;

extern fn cf_stat(path: const u8&, size: i64&, mtime_ns: i64&) -> i32;

struct FileInfo { size: i64, mtime_ns: i64 }

// False for a missing path or one that is not a regular file.
fn stat(path: const u8[:]) -> FileInfo, bool {
    var z: u8[>..] = [];
    z.append(path);
    z.push(0);
    var info = FileInfo { size: 0, mtime_ns: 0 };
    let ok = cf_stat(z[0], info.size, info.mtime_ns) != 0;
    return info, ok;
}

extern fn cf_spawn(argv: const u8&, argc: i64, out_path: const u8&, hidden: i32) -> i64;
extern fn cf_wait(handle: i64, blocking: i32) -> i32;
extern fn cf_kill(handle: i64);
extern fn cf_exe_path(out: u8&, cap: i64) -> i32;

// Starts args[0] (looked up on PATH) with the rest as its arguments, its
// output and errors written to `out_path` when that is not empty. A handle,
// or -1 when it could not start. `hidden` keeps a console window from
// appearing on Windows.
fn spawn(args: const u8[:][:], out_path: const u8[:] = "", hidden: bool = true) -> i64 {
    if args.len == 0 { return -1; }
    var buf: u8[>..] = [];
    for a in args { buf.append(a); buf.push(0); }
    var path: u8[>..] = [];
    path.append(out_path);
    path.push(0);
    return cf_spawn(buf[0], args.len, path[0], if hidden { 1 } else { 0 });
}

// The exit code; waits unless `blocking` is false, when -1 means still running.
fn wait(handle: i64, blocking: bool = true) -> i32 { cf_wait(handle, if blocking { 1 } else { 0 }) }
fn kill(handle: i64) { cf_kill(handle); }

// Runs a program to completion: its exit code, or -1 when it could not start.
fn run(args: const u8[:][:], out_path: const u8[:] = "") -> i32 {
    let h = spawn(args, out_path);
    return if h < 0 { -1 } else { wait(h) };
}

// The running executable's full path.
fn exe_path(out: u8[>..]&) -> bool {
    var buf: u8[4096] = [0; 4096];
    let n = cf_exe_path(buf[0], 4096);
    if n <= 0 { return false; }
    out.append(buf[..n]);
    return true;
}

extern fn cf_is_windows() -> i32;
fn is_windows() -> bool { cf_is_windows() != 0 }

extern fn cf_physical_memory() -> i64;
// The machine's physical memory in bytes; 0 when unknown.
fn physical_memory() -> i64 { cf_physical_memory() }

extern fn cf_list_dir_raw(path: const u8&, out: u8[>..]&) -> i32;

// The directory's entries in the file system's own order, hidden ones left
// out, as lines "d<name>" (a directory or a link to one) and "f<name>";
// false when it cannot be read.
fn list_dir_raw(path: const u8[:], out: u8[>..]&) -> bool {
    var z: u8[>..] = [];
    z.append(path);
    z.push(0);
    return cf_list_dir_raw(z[0], out) != 0;
}

// A writable folder for temporary files, without a trailing separator.
fn temp_dir(out: u8[>..]&) {
    if is_windows() {
        if env("TEMP", out) && out.len > 0 { return; }
        out.clear();
        env("LOCALAPPDATA", out);
        return;
    }
    if env("TMPDIR", out) && out.len > 0 { return; }
    out.clear();
    out.append("/tmp");
}
