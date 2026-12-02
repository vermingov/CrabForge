// Which albedo and normal textures a head drawable wears, read from the
// game's face preset resources (sub "7a"), and which head lends its face
// to one that has none: the first linked head of the same body and
// ethnicity.

import std;
import os;
import dictionary;
import core.bytes;
import core.fsutil;
import core.carve.kind;
import core.carve.carver;
import core.carve.resource;
import core.hashing.joaat;
import core.index.game_index;
namespace peds;

struct FaceTextures { albedo: u64, normal: u64 }
struct FaceLink { drawable: u32, textures: FaceTextures }

let FACE_RESOURCE_SUB = "7a";
let HASH_POOL: u32 = 0x4a;
let TAG_TABLE: u32 = 0x101;
let PRESET_TABLE: u32 = 0xf795e8ba;
let DRAWABLE_TAG: u32 = 0x4bfd27dd;

let FACE_SYS_BASE: u64 = 0x50000000;
let DIRECTORY_POINTER = 0x38;
let TAG_STRIDE = 0x18;
let TAG_WORDS = TAG_STRIDE / 4;
let RECORD_STRIDE = 0xb8;
let REF_TYPE_MASK: u64 = 0x3fffff;
let REF_INDEX_SHIFT = 22;
let POOL_REF: u64 = 7;
let RECORD_REF: u64 = 8;
let TAG_REF: u64 = 13;
let RECORD_LOOK_BACK = 0x40;

// A directory row: a table's type, system offset and length. The length
// is the C#'s int, negative when the file says 2^31 or more.
struct FaceDir { kind: u32, offset: i64, length: i64 }

// C# unchecked (int) of a wider value.
fn wrap_i32(v: i64) -> i64 { ((v as! u64) & 0xffffffff) as! u32 as! i32 }

fn directory(sys: const u8[:], out: FaceDir[>..]&) {
    let head = bytes::u64le(sys, DIRECTORY_POINTER);
    if head >> 28 != FACE_SYS_BASE >> 28 { return; }
    var o = (head - FACE_SYS_BASE) as i64;
    while o >= 0 && o + 16 <= sys.len {
        let p = bytes::u64le(sys, o + 8);
        if p >> 28 != FACE_SYS_BASE >> 28 { break; }
        let off = (p - FACE_SYS_BASE) as i64;
        let len = wrap_i32(bytes::u32le(sys, o + 4));
        if off < 0 || off + len > sys.len { break; }
        out.push(FaceDir { kind: bytes::u32le(sys, o), offset: off, length: len });
        o += 16;
    }
}

fn first_dir(dirs: const FaceDir[:], kind: u32) -> FaceDir, i64 {
    for d, i in dirs { if d.kind == kind { return d, i; } }
    return FaceDir { kind: 0, offset: 0, length: 0 }, -1;
}

fn target(dirs: const FaceDir[:], reference: u64) -> i64 {
    let k = (reference & REF_TYPE_MASK) as i64 - 1;
    return if k >= 0 && k < dirs.len { k } else { -1 };
}

fn find_record(sys: const u8[:], dirs: const FaceDir[:], presets: FaceDir, tag_dir: i64, tag_word: i64) -> FaceTextures, bool {
    var q = presets.offset;
    while q + 16 <= presets.offset + presets.length {
        defer q += 8;
        let v = bytes::u64le(sys, q);
        if (v & REF_TYPE_MASK) != TAG_REF || target(dirs, v) != tag_dir { continue; }
        let first = wrap_i32((v >> REF_INDEX_SHIFT) as! i64);
        let count = (bytes::u32le(sys, q + 8) & 0xffff) as i64;
        if tag_word < first || tag_word >= wrap_i32(first + max(count, 1) * TAG_WORDS) { continue; }
        var r = max(presets.offset + 8, q - RECORD_LOOK_BACK);
        while r < q {
            defer r += 8;
            let rv = bytes::u64le(sys, r);
            let rd = target(dirs, rv);
            if (rv & REF_TYPE_MASK) != RECORD_REF || rd < 0 { continue; }
            let records = dirs[rd];
            let n = max(1, wrap_i32(bytes::u32le(sys, r - 8)));
            var at = records.offset + ((rv >> REF_INDEX_SHIFT) as! i64) * 4;
            for k in n {
                if at + 0x20 > records.offset + records.length || at + 0x20 > sys.len { break; }
                let albedo = bytes::u64le(sys, at + 0x10);
                let normal = bytes::u64le(sys, at + 0x18);
                if albedo != 0 { return FaceTextures { albedo: albedo, normal: normal }, true; }
                at += RECORD_STRIDE;
            }
        }
    }
    return FaceTextures { albedo: 0, normal: 0 }, false;
}

// C# FacePresets.Parse: every (head drawable hash, textures) link.
fn parse_face_presets(sys: const u8[:], out: FaceLink[>..]&) {
    if sys.len < DIRECTORY_POINTER + 8 { return; }
    var dirs: FaceDir[>..] = [];
    directory(sys, dirs);
    let pool, p_at = first_dir(dirs, HASH_POOL);
    let tags, tag_dir = first_dir(dirs, TAG_TABLE);
    let presets, s_at = first_dir(dirs, PRESET_TABLE);
    if pool.length == 0 || tags.length == 0 || presets.length == 0 { return; }

    var ent = tags.offset;
    while ent + TAG_STRIDE <= tags.offset + tags.length {
        defer ent += TAG_STRIDE;
        if bytes::u32le(sys, ent) != DRAWABLE_TAG { continue; }
        let value = bytes::u64le(sys, ent + 16);
        let pool_at = pool.offset + ((value >> REF_INDEX_SHIFT) as! i64) * 4;
        if (value & REF_TYPE_MASK) != POOL_REF || pool_at + 4 > pool.offset + pool.length { continue; }
        let drawable = bytes::u32le(sys, pool_at);
        let tex, found = find_record(sys, dirs, presets, tag_dir, (ent - tags.offset) / 4);
        if found { out.push(FaceLink { drawable: drawable, textures: tex }); }
    }
}

// The body and ethnicity of a head name ("..._head_mr1_lat_..."), "gen"
// for a generic one numbered instead.
fn head_key(text: const u8[:]) -> const u8[:], const u8[:], bool {
    let t = split(text, '_');
    var i = 0;
    while i + 2 < t.len {
        let b = t[i + 1];
        if t[i] == "head" && b.len >= 3 && b.len <= 4 && (b[0] == 'm' || b[0] == 'f') && is_digit(b[b.len - 1]) {
            let generic = t[i + 2].len > 0 && is_digit(t[i + 2][0]);
            return b, if generic { "gen" } else { t[i + 2] }, true;
        }
        i++;
    }
    return text[0..0], text[0..0], false;
}

// One donor per (body, ethnicity): Face.text runs.
struct Donor { body_at: i64, body_len: i64, eth_at: i64, eth_len: i64, name_at: i64, name_len: i64 }

root struct FacePresets {
    by_drawable: dictionary<u32, FaceTextures> = dictionary<u32, FaceTextures> {},
    donors: Donor[>..] = [],
    text: u8[>..] = [],
}

fn face_text(f: FacePresets&, at: i64, len: i64) -> const u8[:] { f.text[at..at + len] }

fn find_donor(f: FacePresets&, body: const u8[:], eth: const u8[:]) -> i64 {
    for d, i in f.donors {
        if face_text(f, d.body_at, d.body_len) == body && face_text(f, d.eth_at, d.eth_len) == eth { return i; }
    }
    return -1;
}

fn add_donor(f: FacePresets&, text: const u8[:]) {
    let body, eth, ok = head_key(text);
    if !ok || find_donor(f, body, eth) >= 0 { return; }
    var d = Donor { body_at: f.text.len, body_len: body.len, .. };
    f.text.append(body);
    d.eth_at = f.text.len;
    d.eth_len = eth.len;
    f.text.append(eth);
    d.name_at = f.text.len;
    d.name_len = text.len;
    f.text.append(text);
    f.donors.push(d);
}

// Picks the donors among the index's drawable names: linked heads,
// "head_..." ones first, then by name.
fn link_donors(f: FacePresets&, ix: index::Index&) {
    f.donors.clear();
    f.text.clear();
    var seen = dictionary<const u8[:], bool> {};
    var linked: const u8[:][>..] = [];
    for e in ix.entries {
        if e.tag != "dr" { continue; }
        let n = index::name(ix, e);
        // Only linked heads are kept, so only they need the duplicate test.
        if !f.by_drawable.contains(hashing::joaat(n)) { continue; }
        let b, eth, ok = head_key(n);
        if ok && seen.insert(n, true) { linked.push(n); }
    }
    stable_sort(linked) { a, b =>
        let ha = starts_with(a, "head_");
        let hb = starts_with(b, "head_");
        (ha && !hb) || (ha == hb && compare(a, b) < 0)
    };
    for n in linked { add_donor(f, n); }
}

// C# FacePresets.Load: reads every face preset resource of the index.
fn load_face_presets(f: FacePresets&, ix: index::Index&, game_root: const u8[:]) {
    f.by_drawable.clear();
    var path: u8[>..] = [];
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    var links: FaceLink[>..] = [];
    var archives: i64[>..] = [];
    for e in ix.entries {
        if e.tag.len == 0 && e.sub == FACE_RESOURCE_SUB && e.kind == carve::Kind.Resource && !contains(archives, e.archive) {
            archives.push(e.archive);
        }
    }
    for a in archives {
        path.clear();
        let row = ix.archives[a];
        fsutil::join(path, game_root, ix.names[(row.path_at as i64)..row.path_at as i64 + row.path_len]);
        if !file_exists(path) { continue; }
        for e in ix.entries {
            if e.archive != a || e.tag.len != 0 || e.sub != FACE_RESOURCE_SUB || e.kind != carve::Kind.Resource { continue; }
            if !carve::load(path, index::streams_of(ix, e), sys, gfx, false) { continue; }
            links.clear();
            parse_face_presets(sys, links);
            for l in links { if !f.by_drawable.contains(l.drawable) { f.by_drawable.insert(l.drawable, l.textures); } }
        }
    }
    link_donors(f, ix);
}

fn face_count(f: FacePresets&) -> i64 { f.by_drawable.count }

// The head's own face, or its donor's; `source` gets the head that has it.
fn face_for(f: FacePresets&, head: const u8[:], source: u8[>..]&) -> FaceTextures, bool {
    let own = f.by_drawable.get(hashing::joaat(head));
    if own { source.append(head); return own, true; }
    let body, eth, ok = head_key(head);
    if !ok { return FaceTextures { albedo: 0, normal: 0 }, false; }
    let d = find_donor(f, body, eth);
    if d < 0 { return FaceTextures { albedo: 0, normal: 0 }, false; }
    let donor = f.donors[d];
    let borrowed = f.by_drawable.get(hashing::joaat(face_text(f, donor.name_at, donor.name_len)));
    if borrowed {
        source.append(face_text(f, donor.name_at, donor.name_len));
        return borrowed, true;
    }
    return FaceTextures { albedo: 0, normal: 0 }, false;
}
