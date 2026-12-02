// What the viewer shows, read and decoded off the main thread: the C#
// LoadEntryAsync and LoadTextureAsync, each run as a worker that posts its
// results. A result carries the load's generation; the viewer drops those
// of a load it has moved past (the C# cancellation token).

import std;
import os;
import dictionary;
import core.fsutil;
import core.netfmt;
import core.carve.carver;
import core.carve.resource;
import core.index.game_index;
import core.index.asset_category;
import core.awc.decoder;
import core.video.bk2;
import core.ttpf.store;
import core.ttpf.texture;
import core.ttpf.decoder;
import core.ttpf.format;
import core.model.mesh;
import core.model.drawable;
import core.model.texture_dictionary;
import core.model.texture_catalog;
import core.model.embedded_textures;
import core.model.gltf_export;
import core.world.map_placement;
import core.imaging.png;
import gui.render.mesh_data;
import gui.render.gpu;
import gui.viewer.logic;
import gui.viewer.png_decode;
namespace viewer;

let MODE_NONE = 0;
let MODE_MODEL = 1;
let MODE_IMAGE = 2;
let MODE_AUDIO = 3;
let MODE_VIDEO = 4;
let MODE_TEXT = 5;
let MODE_SHADER = 6;

let JOB_ENTRY = 0;      // an index entry, whatever it holds
let JOB_DICT = 1;       // texture `pick` of a texture dictionary entry
let JOB_TTPF = 2;       // the texture whose hash is `hash` in the TTPF store at `path`
let JOB_GLB = 3;        // a model entry's shown meshes written to `out` as GLB
let JOB_MESHES = 4;     // a model entry's shown meshes sent to the 3D view again

// `streams` are the entry's own, so `entry.first_stream` is 0 in a job.
// For a model, `pick` is the 3D view's generation its meshes are sent for,
// `root` and `index_generation` say which texture catalog it needs, and
// `show`, `slots` and `textured_only` are the mesh panel's choices
// (ApplyMeshFilter, CycleMeshTextureAsync): per mesh, shown or not, and -1
// for its own texture, k for its k-th texture slot, past the slots for none.
struct LoadJob {
    gen: i64,
    job: i64,
    path: u8[],
    out: u8[],
    entry: index::Entry,
    streams: carve::ZStream[],
    pick: i64,
    hash: u64,
    root: u8[],
    index_generation: i64,
    show: u8[],
    slots: i64[],
    textured_only: bool,
}

// The end of a load. `rgba` is width * height pixels for an image; `data`
// the entry's bytes where an export or a later view needs them.
struct Loaded {
    gen: i64,
    job: i64,
    mode: i64,
    info: u8[],
    text: u8[],
    data: u8[],
    width: u32,
    height: u32,
    mip: u32,
    rgba: u8[],
}

struct LoadedTrack { gen: i64, index: i64, channels: i32, rate: i32, stream_id: u32, samples: i16[] }

struct LoadedDictTexture { gen: i64, index: i64, name: u8[..128], width: u32, height: u32, format: u8[..32] }

// A sub-mesh of a loaded model; with `update`, what a filter job found it
// textured with now.
struct LoadedMesh { gen: i64, index: i64, triangles: i64, vertices: i64, shader: u32, slots: i64, textured: bool, update: bool }

struct LoadedPlacement { gen: i64, portals: i32, rooms: u32[], sets: u32[], entities: world::MapEntity[] }

fn post(job: const LoadJob&, mode: i64, info: const u8[:], text: const u8[:]) {
    qput(Loaded { gen: job.gen, job: job.job, mode: mode, info: info, text: text, data: [], width: 0, height: 0,
                  mip: 0, rgba: [] });
}

fn failed(job: const LoadJob&, why: const u8[:]) { post(job, MODE_TEXT, str("Failed: ", why), why); }

fn carved(job: const LoadJob&) -> carve::Entry { index::to_carved(job.entry) }

// TextureDictionary.Read sorted by name, ignoring case, as the C# list was.
fn sorted_dictionary(r: carve::Res, out: model::EmbeddedTexture[>..]&) {
    var found = dictionary<i64, model::EmbeddedTexture> {};
    model::read_texture_dictionary(r, found);
    found.each() { k, v => out.push(v); };
    sort(out) { a, b =>
        var x: u8[..128] = [];
        var y: u8[..128] = [];
        x.append(a.name);
        y.append(b.name);
        to_lower(x);
        to_lower(y);
        compare(x, y) < 0
    };
}

fn post_dict_pick(job: const LoadJob&, r: carve::Res, list: const model::EmbeddedTexture[:], pick: i64) {
    guard pick >= 0 && pick < list.len else { return; }
    let t = list[pick];
    var rgba: u8[>..] = [];
    let w, h, mip, ok = model::decode_embedded(r, t, 0, rgba);
    var info: u8[>..] = [];
    format(info, list.len, " textures    ", t.name, "    ");
    if !ok {
        info.append("cannot be decoded");
        qput(Loaded { gen: job.gen, job: JOB_DICT, mode: MODE_IMAGE, info: copy(info), text: [], data: [], width: 0,
                      height: 0, mip: 0, rgba: [] });
        return;
    }
    format(info, t.width, "x", t.height, "    ", ttpf::dxgi_name(t.dxgi));
    qput(Loaded { gen: job.gen, job: JOB_DICT, mode: MODE_IMAGE, info: copy(info), text: [], data: [], width: w,
                  height: h, mip: mip, rgba: copy(rgba) });
}

fn load_dict_pick(job: const LoadJob&) {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    guard carve::load(job.path, job.streams, sys, gfx, true) else { failed(job, "cannot read the resource"); return; }
    let r = carve::Res { sys: sys, gfx: gfx };
    var list: model::EmbeddedTexture[>..] = [];
    sorted_dictionary(r, list);
    post_dict_pick(job, r, list, job.pick);
}

// LoadTextureAsync.
fn load_ttpf(job: const LoadJob&) {
    var s = ttpf::TtpfStore { .. };
    let err = ttpf::open(job.path, s);
    guard err.len == 0 else { failed(job, err); return; }
    var at = -1;
    for t, i in s.textures { if at < 0 && t.hash == job.hash { at = i; } }
    guard at >= 0 else { failed(job, "texture not in the store"); return; }
    let t = s.textures[at];
    var size: u8[>..] = [];
    format(size, t.width, " x ", t.height, "  ", ttpf::format_name(t));
    if !ttpf::decodable(t) {
        post(job, MODE_TEXT, size, str(ttpf::hash_hex(t), "\n", size, "\n\nNot decodable (BCPack or unsupported tile mode)."));
        return;
    }
    var d = ttpf::DecodedTexture { .. };
    let derr = ttpf::decode(s, t, 0, d);
    guard derr.len == 0 else { failed(job, derr); return; }
    if d.mip != 0 { format(size, "  (shown mip ", d.mip, ")"); }
    qput(Loaded { gen: job.gen, job: JOB_TTPF, mode: MODE_IMAGE, info: copy(size), text: [], data: [], width: d.width,
                  height: d.height, mip: d.mip, rgba: copy(d.rgba) });
}

fn load_placement(job: const LoadJob&) -> bool {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    if !carve::load(job.path, job.streams, sys, gfx, false) { return false; }
    var mp = world::MapPlacement { .. };
    if !world::parse_placement(carve::Res { sys: sys, gfx: gfx }, mp) { return false; }
    qput(LoadedPlacement { gen: job.gen, portals: mp.portal_count, rooms: copy(mp.rooms), sets: copy(mp.entity_sets),
                           entities: copy(mp.entities) });
    return true;
}

// A mesh's texture slots (MeshLayerItem's): every streamed hash its shader
// names, then its texture parameters' hashes, each once, none zero.
fn slot_hashes(set: const model::MeshSet&, m: const model::Mesh&, out: u64[>..]&) {
    out.clear();
    for h in model::hashes_of(set, m) { if h != 0 && !contains(out, h) { out.push(h); } }
    for p in model::params_of(set, m) { if p.hash != 0 && !contains(out, p.hash) { out.push(p.hash); } }
}

fn load_model(job: const LoadJob&, raw: u8[>..]&, catalog: const model::TextureCatalog?) -> bool {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    if !carve::load(job.path, job.streams, sys, gfx, true) { return false; }
    var set = model::MeshSet { .. };
    model::extract_meshes(carve::Res { sys: sys, gfx: gfx }, set, catalog);
    if set.meshes.len == 0 {
        raw.append(sys);
        raw.append(gfx);
        return false;
    }
    send_meshes(set, job.pick);
    var slots: u64[>..] = [];
    for m, i in set.meshes {
        slot_hashes(set, m, slots);
        qput(LoadedMesh { gen: job.gen, index: i, triangles: m.index_count / 3, vertices: m.vertex_count,
                          shader: m.shader, slots: slots.len, textured: m.texture >= 0, update: false });
    }
    post(job, MODE_MODEL, "", "");
    return true;
}

// The meshes to the viewer's 3D view (gui/render), which uploads them.
fn send_meshes(set: const model::MeshSet&, generation: i64) {
    var d = render::MeshData {};
    render::add_mesh_set(d, set);
    qput(render::message(d, render::VIEW_MODEL, render::SINGLE_KEY, 0, generation));
}

// CycleMeshTextureAsync's choice per mesh: its own texture (-1), the k-th
// texture slot decoded from the catalog (none when it cannot be), or none.
fn apply_slots(job: const LoadJob&, set: model::MeshSet&, catalog: const model::TextureCatalog?) {
    var slots: u64[>..] = [];
    for i in set.meshes.len {
        let choice = if i < job.slots.len { job.slots[i] } else { -1 };
        if choice < 0 { continue; }
        slot_hashes(set, set.meshes[i], slots);
        var t: i64 = -1;
        if choice < slots.len && catalog { t = model::catalog_texture(catalog, set, slots[choice]); }
        set.meshes[i].texture = t;
        set.meshes[i].texture_cutout = false;
    }
}

// ApplyMeshFilter: the meshes shown, and with Textured meshes only, only
// those with a texture.
fn keep_shown(job: const LoadJob&, set: model::MeshSet&) {
    var keep: model::Mesh[>..] = [];
    for m, i in set.meshes {
        let shown = i < job.show.len && job.show[i] != 0;
        if shown && (!job.textured_only || m.texture >= 0) { keep.push(m); }
    }
    set.meshes.clear();
    set.meshes.append(keep);
}

fn read_model(job: const LoadJob&, set: model::MeshSet&, catalog: const model::TextureCatalog?) -> bool {
    var sys: u8[>..] = [];
    var gfx: u8[>..] = [];
    if !carve::load(job.path, job.streams, sys, gfx, true) { return false; }
    model::extract_meshes(carve::Res { sys: sys, gfx: gfx }, set, catalog);
    return true;
}

// The mesh panel's state to the 3D view, after a visibility change or a
// texture slot cycled; each mesh's texture state goes back for the info line.
fn load_meshes(job: const LoadJob&, catalog: const model::TextureCatalog?) {
    var set = model::MeshSet { .. };
    guard read_model(job, set, catalog) else { failed(job, "cannot read the resource"); return; }
    apply_slots(job, set, catalog);
    for m, i in set.meshes {
        qput(LoadedMesh { gen: job.gen, index: i, triangles: 0, vertices: 0, shader: 0, slots: 0, textured: m.texture >= 0,
                          update: true });
    }
    keep_shown(job, set);
    send_meshes(set, job.pick);
    post(job, MODE_MODEL, "", "");
}

// GltfExport.WriteGlb of the meshes the panel shows, textures as chosen.
fn load_glb(job: const LoadJob&, catalog: const model::TextureCatalog?) {
    var set = model::MeshSet { .. };
    guard read_model(job, set, catalog) else { failed(job, "cannot read the resource"); return; }
    apply_slots(job, set, catalog);
    keep_shown(job, set);
    let err = model::write_glb(set, job.out);
    if err.len > 0 { post(job, MODE_MODEL, "", str("Export failed: ", err)); return; }
    post(job, MODE_MODEL, "", str("Exported to ", job.out));
}

fn bk2_text(out: u8[>..]&, data: const u8[:]) {
    let v, ok = video::parse_bk2(data, data.len as u64);
    let tracks = video::read_audio_track_ids(data);
    if !ok { out.append("Bink 2 video (header not recognised)"); return; }
    format(out, "Bink 2 video\n\nResolution   ", v.width, " x ", v.height, "\nFrames       ");
    index::format_n0(out, v.frames);
    out.append("\nFrame rate   ");
    netfmt::optional(out, video::fps(v), 2);
    out.append(" fps\nDuration     ");
    netfmt::fixed(out, video::seconds(v), 1);
    out.append(" s\nSize         ");
    format_size(out, data.len as u64);
    if tracks.len > 0 {
        format(out, "\nAudio tracks ", tracks.len, " (IDs: ");
        for t, i in tracks {
            if i > 0 { out.append(", "); }
            format(out, t);
        }
        out.push(')');
    }
}

fn load_entry(job: const LoadJob&, catalog: const model::TextureCatalog?) {
    let e = job.entry;
    if (e.tag == "it" || e.tag == "mp") && load_placement(job) { return; }
    if e.tag == "td" {
        var sys: u8[>..] = [];
        var gfx: u8[>..] = [];
        if carve::load(job.path, job.streams, sys, gfx, true) {
            let r = carve::Res { sys: sys, gfx: gfx };
            var list: model::EmbeddedTexture[>..] = [];
            sorted_dictionary(r, list);
            if list.len > 0 {
                for t, i in list {
                    var f: u8[..32] = [];
                    f.append(ttpf::dxgi_name(t.dxgi)[..min(32, ttpf::dxgi_name(t.dxgi).len)]);
                    qput(LoadedDictTexture { gen: job.gen, index: i, name: t.name, width: t.width, height: t.height,
                                             format: f });
                }
                post_dict_pick(job, r, list, 0);
                return;
            }
        }
    }
    var data: u8[>..] = [];
    if index::is_model(e.category) && load_model(job, data, catalog) { return; }
    if data.len == 0 {
        var table: carve::ZStream[>..] = [];
        table.append(job.streams);
        guard carve::read_all(job.path, carved(job), table, data) else { failed(job, "cannot read the entry"); return; }
    }
    var info: u8[>..] = [];
    match e.kind {
        Audio => {
            let tracks = awc::decode(data);
            for t, i in tracks {
                qput(LoadedTrack { gen: job.gen, index: i, channels: t.channels, rate: t.sample_rate,
                                   stream_id: t.stream_id, samples: copy(t.samples) });
            }
            format(info, tracks.len, " track(s)    ");
            format_size(info, data.len as u64);
            post(job, MODE_AUDIO, info, "");
            return;
        },
        Video => {
            var text: u8[>..] = [];
            bk2_text(text, data);
            format_size(info, data.len as u64);
            qput(Loaded { gen: job.gen, job: JOB_ENTRY, mode: MODE_VIDEO, info: copy(info), text: copy(text), data: copy(data),
                          width: 0, height: 0, mip: 0, rgba: [] });
            return;
        },
        Shader => {
            qput(Loaded { gen: job.gen, job: JOB_ENTRY, mode: MODE_SHADER, info: [], text: [], data: copy(data), width: 0,
                          height: 0, mip: 0, rgba: [] });
            return;
        },
        Png => {
            var rgba: u8[>..] = [];
            let w, h, ok = decode_png(data, rgba);
            if ok {
                format(info, w, " x ", h, "  PNG");
                qput(Loaded { gen: job.gen, job: JOB_ENTRY, mode: MODE_IMAGE, info: copy(info), text: [], data: copy(data),
                              width: w, height: h, mip: 0, rgba: copy(rgba) });
                return;
            }
        },
        Xml, Text => {
            format_size(info, data.len as u64);
            qput(Loaded { gen: job.gen, job: JOB_ENTRY, mode: MODE_TEXT, info: copy(info),
                          text: data[..min(data.len, MAX_TEXT_BYTES)], data: copy(data), width: 0, height: 0, mip: 0,
                          rgba: [] });
            return;
        },
        _ => {},
    }
    var hex: u8[>..] = [];
    hex_dump(data, hex);
    info.append("Binary Hex Dump (first ");
    index::format_n0(info, min(data.len, HEX_BYTES));
    info.append(" of ");
    index::format_n0(info, data.len);
    info.append(" bytes)");
    qput(Loaded { gen: job.gen, job: JOB_ENTRY, mode: MODE_TEXT, info: copy(info), text: copy(hex), data: copy(data), width: 0,
                  height: 0, mip: 0, rgba: [] });
}

thread_fn load_worker(job: LoadJob) {
    match job.job {
        JOB_DICT => load_dict_pick(job),
        JOB_TTPF => load_ttpf(job),
        _ => load_entry(job, null),
    }
}

// Whether a job needs the texture catalog, so goes to model_worker: model
// entries, their mesh filter and their GLB export.
fn is_model_job(job: const LoadJob&) -> bool {
    job.job == JOB_GLB || job.job == JOB_MESHES || (job.job == JOB_ENTRY && index::is_model(job.entry.category))
}

// The one worker that keeps a texture catalog (MainViewModel.GetCatalogAsync):
// built from the game folder's .ttpf stores on the first model job, again
// when the game folder or its index changes. Jobs it finds queued behind a
// newer load are dropped, as the C# cancelled them; exports never are.
thread_fn model_worker() {
    var catalog = model::TextureCatalog { keep_blocks: true, .. };
    var catalog_root: u8[>..] = [];
    var catalog_generation: i64 = -1;
    var queued: LoadJob[>..] = [];
    loop {
        queued.clear();
        let first = qget<LoadJob>();
        queued.push(copy(first));
        loop {
            let more, got = qpoll<LoadJob>();
            if !got { break; }
            queued.push(copy(more));
        }
        var newest: i64 = -1;
        for j in queued { if j.job != JOB_GLB { newest = max(newest, j.gen); } }
        var last_filter = -1;
        var k = 0;
        for j in queued {
            if j.job == JOB_MESHES && j.gen == newest { last_filter = k; }
            k++;
        }
        k = 0;
        for j in queued {
            let wanted = j.job == JOB_GLB || (j.gen == newest && (j.job != JOB_MESHES || k == last_filter));
            k++;
            if !wanted { continue; }
            if j.root.len > 0 && (j.index_generation != catalog_generation || catalog_root != j.root) {
                catalog_root.clear();
                catalog_root.append(j.root);
                model::build_catalog(catalog, catalog_root);
                catalog_generation = j.index_generation;
            }
            match j.job {
                JOB_GLB => load_glb(j, catalog),
                JOB_MESHES => load_meshes(j, catalog),
                _ => load_entry(j, catalog),
            }
        }
    }
}
