// Buckets items by the square cells their bounding circles overlap, so the
// world view finds the blocks near a point without walking all of them.

import std;
import math;
import vec;
import dictionary;
namespace world;

struct GridCell { x: i32, y: i32 }

fn hash(c: GridCell) -> u64 { hash_combine(::hash(c.x), ::hash(c.y)) }

struct CellSpan { first: i64, count: i64 }

// A cell's items are `items[first..first + count]`, in the order given.
root struct MapGrid<T> {
    cell_size: f32 = 1.0,
    cells: dictionary<GridCell, CellSpan> = dictionary<GridCell, CellSpan> {},
    items: T[>..] = [],
}

struct CellHit { cell: GridCell, item: i64 }
struct CellDistance { cell: GridCell, d: f32 }

// shortcut: an item spanning more cells than this per axis is dropped where
// the C# would loop for hours; raise it if real bounds ever get that big.
let MAX_CELL_SPAN = 4096;

// .NET's saturating float-to-int cast, after the floor.
fn cell_coord(v: f32) -> i32 {
    let f = floor(v);
    if is_nan(f) { return 0; }
    if f >= 2147483648.0 { return 2147483647; }
    if f <= -2147483648.0 { return -2147483648; }
    return f as i32;
}

fn cell_of<T>(g: MapGrid<T>&, p: float2) -> GridCell {
    GridCell { x: cell_coord(p.x / g.cell_size), y: cell_coord(p.y / g.cell_size) }
}

struct ItemCells { item: i64, lo: GridCell, hi: GridCell }

// shortcut: grids whose occupied cells span more than this many cells (the
// bounding box of every item) fill by sorting their cell hits instead of
// counting them in a dense table; raise it if real maps ever get that wide.
let DENSE_CELLS: i64 = 1 << 20;

// Fills `g` from `items`; `F(item)` gives an item's bounds (centre xyz,
// radius w). Items with a non-finite x, y or radius are left out. A cell's
// items keep the order given; cells lie in `g.items` by x, then y.
fn build<T, F>(g: MapGrid<T>&, items: const T[:], cell_size: f32) {
    g.cell_size = cell_size;
    g.cells.clear();
    g.items.clear();
    var spans: ItemCells[>..] = [];
    var x0: i64 = 0x7fffffff;
    var y0: i64 = 0x7fffffff;
    var x1: i64 = -0x80000000;
    var y1: i64 = -0x80000000;
    for item, i in items {
        let b: float4 = F(item);
        if !is_finite(b.x) || !is_finite(b.y) || !is_finite(b.w) { continue; }
        let lo = cell_of(g, float2 { b.x - b.w, b.y - b.w });
        let hi = cell_of(g, float2 { b.x + b.w, b.y + b.w });
        if hi.x as i64 - lo.x > MAX_CELL_SPAN || hi.y as i64 - lo.y > MAX_CELL_SPAN { continue; }
        spans.push(ItemCells { item: i, lo: lo, hi: hi });
        x0 = min(x0, lo.x as i64);
        y0 = min(y0, lo.y as i64);
        x1 = max(x1, hi.x as i64);
        y1 = max(y1, hi.y as i64);
    }
    if spans.len == 0 { return; }
    let w = x1 - x0 + 1;
    let h = y1 - y0 + 1;
    if w > DENSE_CELLS || h > DENSE_CELLS || w * h > DENSE_CELLS {
        fill_sorted(g, items, spans);
        return;
    }
    // Counts per cell, then each cell's next slot in g.items.
    var next: i64[>..] = [];
    next.resize(w * h, 0);
    for s in spans {
        for x: i64 in s.lo.x..s.hi.x as i64 + 1 {
            for y: i64 in s.lo.y..s.hi.y as i64 + 1 { next[(x - x0) * h + y - y0] += 1; }
        }
    }
    var at: i64 = 0;
    var k: i64 = 0;
    while k < next.len {
        let n = next[k];
        if n > 0 { g.cells.insert(GridCell { x: (x0 + k / h) as i32, y: (y0 + k % h) as i32 }, CellSpan { first: at, count: n }); }
        next[k] = at;
        at += n;
        k++;
    }
    g.items.resize(at, items[spans[0].item]);
    for s in spans {
        for x: i64 in s.lo.x..s.hi.x as i64 + 1 {
            for y: i64 in s.lo.y..s.hi.y as i64 + 1 {
                let c = (x - x0) * h + y - y0;
                g.items[next[c]] = items[s.item];
                next[c] += 1;
            }
        }
    }
}

fn fill_sorted<T>(g: MapGrid<T>&, items: const T[:], spans: const ItemCells[:]) {
    var hits: CellHit[>..] = [];
    for s in spans {
        for x: i64 in s.lo.x..s.hi.x as i64 + 1 {
            for y: i64 in s.lo.y..s.hi.y as i64 + 1 {
                hits.push(CellHit { cell: GridCell { x: x as i32, y: y as i32 }, item: s.item });
            }
        }
    }
    stable_sort(hits) { a, b => a.cell.x < b.cell.x || (a.cell.x == b.cell.x && a.cell.y < b.cell.y) };
    for h in hits {
        g.cells.update(h.cell, CellSpan { first: g.items.len, count: 0 }) { it.count += 1; };
        g.items.push(items[h.item]);
    }
}

fn cell_count<T>(g: MapGrid<T>&) -> i64 { g.cells.count }

fn items_of<T>(g: MapGrid<T>&, cell: GridCell) -> const T[:] {
    let s = g.cells.get(cell);
    if s { return g.items[s.first..s.first + s.count]; }
    return g.items[0..0];
}

fn grid_contains<T>(g: MapGrid<T>&, cell: GridCell, p: float3) -> bool {
    cell_of(g, float2 { p.x, p.y }) == cell
}

fn cell_distance<T>(g: MapGrid<T>&, cell: GridCell, p: float2) -> f32 {
    let x0: f32 = cell.x * g.cell_size;
    let y0: f32 = cell.y * g.cell_size;
    let dx = max(max(x0 - p.x, 0.0), p.x - (x0 + g.cell_size));
    let dy = max(max(y0 - p.y, 0.0), p.y - (y0 + g.cell_size));
    return sqrt(dx * dx + dy * dy);
}

// The occupied cells within `radius` of `p`, nearest first.
fn cells_within<T>(g: MapGrid<T>&, p: float2, radius: f32) -> GridCell[>..] {
    let lo = cell_of(g, float2 { p.x - radius, p.y - radius });
    let hi = cell_of(g, float2 { p.x + radius, p.y + radius });
    var found: CellDistance[>..] = [];
    for x: i64 in lo.x..hi.x as i64 + 1 {
        for y: i64 in lo.y..hi.y as i64 + 1 {
            let cell = GridCell { x: x as i32, y: y as i32 };
            if !g.cells.contains(cell) { continue; }
            let d = cell_distance(g, cell, p);
            if d <= radius { found.push(CellDistance { cell: cell, d: d }); }
        }
    }
    stable_sort(found) { a, b => a.d < b.d };
    var out: GridCell[>..] = [];
    for f in found { out.push(f.cell); }
    return out;
}
