import Foundation

/// A layer's pixels as one array, `w` × `h` (premultiplied ARGB) (K:core/paint/Transform.kt).
func layerPixels(_ tiles: [Int: Tile], _ w: Int, _ h: Int) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: w * h)
    for (k, t) in tiles {
        let bx = tileX(k) * TILE, by = tileY(k) * TILE
        if bx >= w || by >= h || bx < 0 || by < 0 { continue }
        let px = t.px
        let n = min(TILE, w - bx)
        for y in 0..<min(TILE, h - by) {
            out.replaceSubrange(((by + y) * w + bx)..<((by + y) * w + bx + n), with: px[(y * TILE)..<(y * TILE + n)])
        }
    }
    return out
}

/// Tiles from a whole-canvas array (empty tiles left out); those equal to `old`'s are shared.
func tilesOf(_ px: [UInt32], _ w: Int, _ h: Int, _ old: [Int: Tile] = [:]) -> [Int: Tile] {
    var out = [Int: Tile]()
    for ty in 0..<((h + TILE - 1) / TILE) {
        for tx in 0..<((w + TILE - 1) / TILE) {
            var t = [UInt32](repeating: 0, count: TILE_PX)
            let bx = tx * TILE, by = ty * TILE
            let n = min(TILE, w - bx)
            var any = false
            for y in 0..<min(TILE, h - by) {
                let row = px[((by + y) * w + bx)..<((by + y) * w + bx + n)]
                if !any && row.contains(where: { $0 != 0 }) { any = true }
                t.replaceSubrange((y * TILE)..<(y * TILE + n), with: row)
            }
            if !any { continue }
            let key = tileKey(tx, ty)
            if let was = old[key], was.px == t { out[key] = was } else { out[key] = Tile(t) }
        }
    }
    return out
}

/// The premultiplied pixel at (x, y) of `px`, read between pixels (bilinear); 0 outside.
func sample(_ px: [UInt32], _ w: Int, _ h: Int, _ x: Double, _ y: Double) -> UInt32 {
    let fx = x - 0.5, fy = y - 0.5
    let x0 = Int(floor(fx)), y0 = Int(floor(fy))
    let ax = fx - Double(x0), ay = fy - Double(y0)
    @inline(__always) func at(_ i: Int, _ j: Int) -> UInt32 { (i < 0 || j < 0 || i >= w || j >= h) ? 0 : px[j * w + i] }
    let c00 = at(x0, y0), c10 = at(x0 + 1, y0), c01 = at(x0, y0 + 1), c11 = at(x0 + 1, y0 + 1)
    if c00 == c10 && c00 == c01 && c00 == c11 { return c00 }
    var out: UInt32 = 0
    for s: UInt32 in [24, 16, 8, 0] {
        let v = (Double((c00 >> s) & 255) * (1 - ax) + Double((c10 >> s) & 255) * ax) * (1 - ay) +
            (Double((c01 >> s) & 255) * (1 - ax) + Double((c11 >> s) & 255) * ax) * ay
        out |= UInt32(min(255, max(0, Int(v + 0.5)))) << s
    }
    return out
}

/// A projective map of the plane, x' = (a x + b y + c) / (g x + h y + 1), y' = (d x + e y + f) / (...).
struct Homography {
    let m: [Double]
    func x(_ x: Double, _ y: Double) -> Double { (m[0] * x + m[1] * y + m[2]) / (m[6] * x + m[7] * y + 1) }
    func y(_ x: Double, _ y: Double) -> Double { (m[3] * x + m[4] * y + m[5]) / (m[6] * x + m[7] * y + 1) }

    func inverse() -> Homography {
        let a = m[0], b = m[1], c = m[2], d = m[3], e = m[4], f = m[5], g = m[6], h = m[7], i = 1.0
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        let inv = [A / det, -(b * i - c * h) / det, (b * f - c * e) / det,
                   B / det, (a * i - c * g) / det, -(a * f - c * d) / det,
                   C / det, -(a * h - b * g) / det, (a * e - b * d) / det]
        let k = inv[8]
        return Homography(m: (0..<8).map { inv[$0] / k })
    }

    static let identity = Homography(m: [1, 0, 0, 0, 1, 0, 0, 0])

    /// The map taking the four corners `src` (x, y pairs) to `dst`.
    static func between(_ src: [Double], _ dst: [Double]) -> Homography {
        var a = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for k in 0..<4 {
            let x = src[2 * k], y = src[2 * k + 1], u = dst[2 * k], v = dst[2 * k + 1]
            a[2 * k] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            a[2 * k + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        for col in 0..<8 {
            var piv = col
            for r in (col + 1)..<8 where abs(a[r][col]) > abs(a[piv][col]) { piv = r }
            a.swapAt(col, piv)
            let p = a[col][col]
            if abs(p) < 1e-12 { return identity }
            for c in col..<9 { a[col][c] /= p }
            for r in 0..<8 where r != col {
                let f = a[r][col]
                if f != 0 { for c in col..<9 { a[r][c] -= f * a[col][c] } }
            }
        }
        return Homography(m: (0..<8).map { a[$0][8] })
    }

    /// Move by (dx, dy), scale by (sx, sy) and turn by `deg` about (cx, cy).
    static func affine(_ cx: Double, _ cy: Double, _ dx: Double, _ dy: Double, _ sx: Double, _ sy: Double, _ deg: Double) -> Homography {
        let r = deg * .pi / 180
        let c = cos(r), s = sin(r)
        let a = c * sx, b = -s * sy, d = s * sx, e = c * sy
        return Homography(m: [a, b, cx + dx - (a * cx + b * cy), d, e, cy + dy - (d * cx + e * cy), 0, 0])
    }
}

/// What a transform moves: the selected part of a layer (or all of it), lifted off. `rest` is the
/// layer without it; `px` the lifted pixels in the box x0, y0, bw × bh.
final class Lifted {
    let rest: [UInt32], px: [UInt32]
    let x0: Int, y0: Int, bw: Int, bh: Int

    init(_ rest: [UInt32], _ px: [UInt32], _ x0: Int, _ y0: Int, _ bw: Int, _ bh: Int) {
        self.rest = rest; self.px = px; self.x0 = x0; self.y0 = y0; self.bw = bw; self.bh = bh
    }

    static func of(_ tiles: [Int: Tile], _ w: Int, _ h: Int, _ selection: PaintSelection?) -> Lifted? {
        var all = layerPixels(tiles, w, h)
        let box: [Int]
        if let s = selection {
            guard let b = s.bounds() else { return nil }
            box = b
        } else {
            var x0 = w, y0 = h, x1 = -1, y1 = -1
            for y in 0..<h { for x in 0..<w where all[y * w + x] != 0 {
                if x < x0 { x0 = x }; if x > x1 { x1 = x }; if y < y0 { y0 = y }; if y > y1 { y1 = y }
            } }
            if x1 < 0 { return nil }
            box = [x0, y0, x1, y1]
        }
        let bw = box[2] - box[0] + 1, bh = box[3] - box[1] + 1
        var px = [UInt32](repeating: 0, count: bw * bh)
        for y in 0..<bh {
            for x in 0..<bw {
                let gx = box[0] + x, gy = box[1] + y
                let i = gy * w + gx
                let m = selection?.value(gx, gy) ?? 255
                if m == 0 { continue }
                let c = all[i]
                px[y * bw + x] = withAlpha(c, m)
                all[i] = m >= 255 ? 0 : withAlpha(c, 255 - m)
            }
        }
        return Lifted(all, px, box[0], box[1], bw, bh)
    }

    /// The corners of the lifted box, x, y pairs from the top left, clockwise.
    func corners() -> [Double] {
        [Double(x0), Double(y0), Double(x0 + bw), Double(y0), Double(x0 + bw), Double(y0 + bh), Double(x0), Double(y0 + bh)]
    }

    /// The layer with the lifted pixels put down again through `map` (from where they were).
    func place(_ map: Homography, _ w: Int, _ h: Int, smooth: Bool = true) -> [UInt32] {
        var out = rest
        let c = corners()
        let xs = (0..<4).map { map.x(c[2 * $0], c[2 * $0 + 1]) }
        let ys = (0..<4).map { map.y(c[2 * $0], c[2 * $0 + 1]) }
        let dx0 = max(0, Int(floor(xs.min()!))), dx1 = min(w - 1, Int(ceil(xs.max()!)))
        let dy0 = max(0, Int(floor(ys.min()!))), dy1 = min(h - 1, Int(ceil(ys.max()!)))
        if dx0 > dx1 || dy0 > dy1 { return out }
        let inv = map.inverse()
        for y in dy0...dy1 {
            for x in dx0...dx1 {
                let sx = inv.x(Double(x) + 0.5, Double(y) + 0.5) - Double(x0), sy = inv.y(Double(x) + 0.5, Double(y) + 0.5) - Double(y0)
                if sx < -1 || sy < -1 || sx > Double(bw + 1) || sy > Double(bh + 1) || !sx.isFinite || !sy.isFinite { continue }
                let s: UInt32
                if smooth { s = sample(px, bw, bh, sx, sy) } else {
                    let ix = Int(floor(sx)), iy = Int(floor(sy))
                    s = (ix < 0 || iy < 0 || ix >= bw || iy >= bh) ? 0 : px[iy * bw + ix]
                }
                if s != 0 { out[y * w + x] = blendPixel(out[y * w + x], s, 256, .normal) }
            }
        }
        return out
    }
}

/// The liquify brush: pushes, twirls, pinches or swells the pixels under it, in place.
final class Liquify {
    private let surface: Surface
    let mode: String, size: Double, strength: Double
    private let selection: PaintSelection?
    private var last: (Double, Double)?

    init(_ surface: Surface, _ mode: String, _ size: Double, _ strength: Double, _ selection: PaintSelection?) {
        self.surface = surface; self.mode = mode; self.size = size; self.strength = strength; self.selection = selection
    }

    func add(_ x: Double, _ y: Double, _ p: Double) {
        let was = last
        last = (x, y)
        let r = size / 2 * (0.4 + 0.6 * p)
        if mode == "push" {
            guard let w = was else { return }
            let dx = x - w.0, dy = y - w.1
            let d = hypot(dx, dy)
            if d < 0.5 { last = w; return }
            let n = max(1, Int(ceil(d / (r * 0.25))))
            let st = strength
            for k in 1...n {
                let cx = w.0 + dx * Double(k) / Double(n), cy = w.1 + dy * Double(k) / Double(n)
                warp(cx, cy, r) { u, v, f in (u - dx / Double(n) * f * st * 1.6, v - dy / Double(n) * f * st * 1.6) }
            }
        } else {
            let k = strength * 0.08 * p
            let mode = self.mode
            warp(x, y, r) { u, v, f in
                let ox = u - x, oy = v - y
                switch mode {
                case "twirl": let a = f * k * 3; let c = cos(a), s = sin(a); return (x + ox * c - oy * s, y + ox * s + oy * c)
                case "pinch": let s = 1 + f * k; return (x + ox * s, y + oy * s)
                default: let s = 1 - f * k; return (x + ox * s, y + oy * s)
                }
            }
        }
    }

    private func warp(_ cx: Double, _ cy: Double, _ r: Double, _ from: (Double, Double, Double) -> (Double, Double)) {
        let x0 = Int(floor(cx - r)), y0 = Int(floor(cy - r)), x1 = Int(ceil(cx + r)), y1 = Int(ceil(cy + r))
        let pad = max(2, Int(ceil(r)))
        let bw = x1 - x0 + 1 + 2 * pad, bh = y1 - y0 + 1 + 2 * pad
        var src = [UInt32](repeating: 0, count: bw * bh)
        for j in 0..<bh { for i in 0..<bw { src[j * bw + i] = surface.get(x0 - pad + i, y0 - pad + j) } }
        let ya = max(0, y0), yb = min(surface.h - 1, y1), xa = max(0, x0), xb = min(surface.w - 1, x1)
        if ya > yb || xa > xb { return }
        for y in ya...yb {
            for x in xa...xb {
                let d = hypot(Double(x) + 0.5 - cx, Double(y) + 0.5 - cy) / r
                if d >= 1 { continue }
                var f = 1 - d * d
                f *= f
                let sel = selection?.value(x, y) ?? 255
                if sel == 0 { continue }
                f *= Double(sel) / 255
                let q = from(Double(x) + 0.5, Double(y) + 0.5, f)
                surface.set(x, y, sample(src, bw, bh, q.0 - Double(x0 - pad), q.1 - Double(y0 - pad)))
            }
        }
    }

    static let modes: [(String, String)] = [("push", "推动"), ("twirl", "旋转"), ("pinch", "收缩"), ("expand", "膨胀")]
}
