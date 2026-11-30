import Foundation

/// What is selected: a value 0..255 for each pixel, kept by tiles (K:core/paint/PaintSelection.kt).
/// A tile not kept is wholly unselected, or wholly selected when it is in `full`.
final class PaintSelection {
    let w: Int, h: Int
    private var tiles: [Int: [UInt8]] = [:]
    private var full = Set<Int>()
    private static let FULL = [UInt8](repeating: 255, count: TILE_PX)

    init(_ w: Int, _ h: Int) { self.w = w; self.h = h }

    func value(_ x: Int, _ y: Int) -> Int {
        if x < 0 || y < 0 || x >= w || y >= h { return 0 }
        let k = tileKey(x / TILE, y / TILE)
        if full.contains(k) { return 255 }
        guard let t = tiles[k] else { return 0 }
        return Int(t[(y % TILE) * TILE + x % TILE])
    }

    func set(_ x: Int, _ y: Int, _ v: Int) {
        if x < 0 || y < 0 || x >= w || y >= h { return }
        let k = tileKey(x / TILE, y / TILE)
        if tiles[k] == nil {
            if v == 0 && !full.contains(k) { return }
            tiles[k] = full.remove(k) != nil ? PaintSelection.FULL : [UInt8](repeating: 0, count: TILE_PX)
        }
        if full.remove(k) != nil { tiles[k] = PaintSelection.FULL }
        tiles[k]![(y % TILE) * TILE + x % TILE] = UInt8(min(255, max(0, v)))
    }

    /// The mask of one tile (nil: none of it).
    func tile(_ key: Int) -> [UInt8]? { full.contains(key) ? PaintSelection.FULL : tiles[key] }

    var empty: Bool { full.isEmpty && tiles.values.allSatisfy { t in !t.contains { $0 != 0 } } }

    /// The box [x0, y0, x1, y1] of what is selected, or nil.
    func bounds() -> [Int]? {
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
        for k in full {
            x0 = min(x0, tileX(k) * TILE); y0 = min(y0, tileY(k) * TILE)
            x1 = max(x1, min(w, tileX(k) * TILE + TILE) - 1); y1 = max(y1, min(h, tileY(k) * TILE + TILE) - 1)
        }
        for (k, t) in tiles {
            let bx = tileX(k) * TILE, by = tileY(k) * TILE
            for i in 0..<TILE_PX where t[i] != 0 {
                let x = bx + i % TILE, y = by + i / TILE
                if x < x0 { x0 = x }; if x > x1 { x1 = x }; if y < y0 { y0 = y }; if y > y1 { y1 = y }
            }
        }
        return x1 < 0 ? nil : [x0, y0, x1, y1]
    }

    func copy() -> PaintSelection {
        let s = PaintSelection(w, h)
        s.tiles = tiles; s.full = full
        return s
    }

    func invert() -> PaintSelection {
        let s = PaintSelection(w, h)
        for ty in 0..<((h + TILE - 1) / TILE) {
            for tx in 0..<((w + TILE - 1) / TILE) {
                let k = tileKey(tx, ty)
                if full.contains(k) { continue }
                if let t = tiles[k] { s.tiles[k] = t.map { 255 - $0 } } else { s.full.insert(k) }
            }
        }
        return s
    }

    /// Combine with another: "replace", "add", "subtract" or "intersect".
    func combine(_ other: PaintSelection, _ mode: String) -> PaintSelection {
        if mode == "replace" { return other }
        let out = PaintSelection(w, h)
        for y in 0..<h {
            for x in 0..<w {
                let a = value(x, y), b = other.value(x, y)
                let v: Int
                switch mode { case "add": v = max(a, b); case "subtract": v = mul(a, 255 - b); default: v = mul(a, b) }
                if v != 0 { out.set(x, y, v) }
            }
        }
        return out
    }

    static func all(_ w: Int, _ h: Int) -> PaintSelection {
        let s = PaintSelection(w, h)
        for ty in 0..<((h + TILE - 1) / TILE) { for tx in 0..<((w + TILE - 1) / TILE) { s.full.insert(tileKey(tx, ty)) } }
        return s
    }

    /// The inside of a closed outline ([x, y] pairs), smoothed at its edge.
    static func polygon(_ w: Int, _ h: Int, _ pts: [[Double]], antialias: Bool = true) -> PaintSelection {
        let s = PaintSelection(w, h)
        if pts.count < 3 { return s }
        let minY = max(0, Int(floor(pts.map { $0[1] }.min()!)))
        let maxY = min(h - 1, Int(floor(pts.map { $0[1] }.max()!)))
        if minY > maxY { return s }
        let sub = antialias ? 4 : 1
        var cover = [Int](repeating: 0, count: w)
        var xs = [Double]()
        for y in minY...maxY {
            for i in 0..<w { cover[i] = 0 }
            var lo = w, hi = -1
            for sy in 0..<sub {
                let yy = Double(y) + (Double(sy) + 0.5) / Double(sub)
                xs.removeAll(keepingCapacity: true)
                for i in 0..<pts.count {
                    let a = pts[i], b = pts[(i + 1) % pts.count]
                    if (a[1] <= yy && b[1] > yy) || (b[1] <= yy && a[1] > yy) { xs.append(a[0] + (yy - a[1]) / (b[1] - a[1]) * (b[0] - a[0])) }
                }
                xs.sort()
                var i = 0
                while i + 1 < xs.count {
                    let x0 = xs[i] * Double(sub), x1 = xs[i + 1] * Double(sub)
                    var sx = max(0, Int((x0 - 0.5).rounded(.up)))
                    let end = min(w * sub - 1, Int((x1 - 0.5).rounded(.down)))
                    while sx <= end {
                        let px = sx / sub
                        cover[px] += 1
                        if px < lo { lo = px }; if px > hi { hi = px }
                        sx += 1
                    }
                    i += 2
                }
            }
            if lo <= hi { for x in lo...hi where cover[x] > 0 { s.set(x, y, min(255, cover[x] * 255 / (sub * sub))) } }
        }
        return s
    }

    /// Pixels like the one at (x, y), joined to it (or anywhere, when not `contiguous`): the magic wand.
    static func wand(_ w: Int, _ h: Int, _ sample: (Int, Int) -> UInt32, _ x: Int, _ y: Int, _ tolerance: Double, contiguous: Bool = true) -> PaintSelection {
        var region = Fill.region(w, h, sample, x, y, tolerance, 0, contiguous)
        let s = PaintSelection(w, h)
        if contiguous && x >= 0 && y >= 0 && x < w && y < h { fringe(&region, w, h, sample, sample(x, y)) }
        for i in 0..<(w * h) where region[i] { s.set(i % w, i / w, 255) }
        return s
    }

    /// Take in the soft edge round a region, up to three pixels of it: what fades from the region's
    /// colour into what lies beyond. Left out, it would stay behind as an outline when what is
    /// selected is moved or deleted.
    private static func fringe(_ region: inout [Bool], _ w: Int, _ h: Int, _ sample: (Int, Int) -> UInt32, _ seed: UInt32) {
        func diff(_ c: UInt32) -> Int {
            var m = 0
            for sh: UInt32 in [24, 16, 8, 0] { m = max(m, abs(Int((c >> sh) & 255) - Int((seed >> sh) & 255))) }
            return m
        }
        var edge: [Int] = []
        for i in 0..<(w * h) where region[i] {
            let x = i % w, y = i / w
            if (x > 0 && !region[i - 1]) || (x < w - 1 && !region[i + 1]) || (y > 0 && !region[i - w]) || (y < h - 1 && !region[i + w]) { edge.append(i) }
        }
        for _ in 0..<3 {
            var next: [Int] = []
            for i in edge {
                let x = i % w, y = i / w
                for ny in max(0, y - 1)...min(h - 1, y + 1) {
                    for nx in max(0, x - 1)...min(w - 1, x + 1) {
                        let j = ny * w + nx
                        if region[j] { continue }
                        let c = sample(nx, ny)
                        if c == 0 { continue }
                        let d = diff(c)
                        // Still fading: further on it is even less like the region. (Where it no longer is, something else begins.)
                        var fades = false
                        for qy in max(0, ny - 1)...min(h - 1, ny + 1) {
                            for qx in max(0, nx - 1)...min(w - 1, nx + 1) {
                                let q = sample(qx, qy)
                                if q == 0 || diff(q) > d + 2 { fades = true }
                            }
                        }
                        if fades { region[j] = true; next.append(j) }
                    }
                }
            }
            edge = next
        }
    }

    /// The whole thing painted at (x, y): everything joined to it, whatever its colours, up to where nothing is painted.
    static func thing(_ w: Int, _ h: Int, _ px: [UInt32], _ x: Int, _ y: Int, _ reach: Int = 24) -> PaintSelection {
        let s = PaintSelection(w, h)
        // The nearest paint to the tap: thin lines need no exact aim.
        var at = -1, best = Int.max
        let y0 = max(0, y - reach), y1 = min(h - 1, y + reach), x0 = max(0, x - reach), x1 = min(w - 1, x + reach)
        if y0 > y1 || x0 > x1 { return s }
        for yy in y0...y1 {
            for xx in x0...x1 {
                let d = (xx - x) * (xx - x) + (yy - y) * (yy - y)
                if d < best && d <= reach * reach && px[yy * w + xx] >> 24 >= 8 { best = d; at = yy * w + xx }
            }
        }
        if at < 0 { return s }
        var seen = [Bool](repeating: false, count: w * h)
        var stack = [at]
        seen[at] = true
        while let i = stack.popLast() {
            let cx = i % w, cy = i / w
            s.set(cx, cy, 255)
            for ny in max(0, cy - 1)...min(h - 1, cy + 1) {
                for nx in max(0, cx - 1)...min(w - 1, cx + 1) {
                    let j = ny * w + nx
                    if seen[j] || px[j] >> 24 == 0 { continue }
                    seen[j] = true
                    stack.append(j)
                }
            }
        }
        return s
    }

    /// Where this selection is once what it selects has been moved by `map`.
    func mapped(_ map: Homography) -> PaintSelection {
        let out = PaintSelection(w, h)
        guard let b = bounds() else { return out }
        let x0 = Double(b[0]), y0 = Double(b[1]), x1 = Double(b[2] + 1), y1 = Double(b[3] + 1)
        let xs = [map.x(x0, y0), map.x(x1, y0), map.x(x1, y1), map.x(x0, y1)], ys = [map.y(x0, y0), map.y(x1, y0), map.y(x1, y1), map.y(x0, y1)]
        guard (xs + ys).allSatisfy({ $0.isFinite && abs($0) < 1e8 }) else { return out }
        let inv = map.inverse()
        let dy0 = max(0, Int(floor(ys.min()!))), dy1 = min(h - 1, Int(ys.max()!) + 1), dx0 = max(0, Int(floor(xs.min()!))), dx1 = min(w - 1, Int(xs.max()!) + 1)
        if dy0 > dy1 || dx0 > dx1 { return out }
        for y in dy0...dy1 {
            for x in dx0...dx1 {
                let sx = inv.x(Double(x) + 0.5, Double(y) + 0.5) - 0.5, sy = inv.y(Double(x) + 0.5, Double(y) + 0.5) - 0.5
                if !sx.isFinite || !sy.isFinite || abs(sx) > 1e8 || abs(sy) > 1e8 { continue }
                let ix = Int(floor(sx)), iy = Int(floor(sy))
                let ax = sx - Double(ix), ay = sy - Double(iy)
                let top = Double(value(ix, iy)) * (1 - ax) + Double(value(ix + 1, iy)) * ax
                let low = Double(value(ix, iy + 1)) * (1 - ax) + Double(value(ix + 1, iy + 1)) * ax
                let v = top * (1 - ay) + low * ay
                if v >= 1 { out.set(x, y, min(255, Int(v + 0.5))) }
            }
        }
        return out
    }
}
