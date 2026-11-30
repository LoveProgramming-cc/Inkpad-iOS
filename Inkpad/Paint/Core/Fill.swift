import Foundation

/// The paint bucket (K:core/paint/Fill.kt). The region is found on a reference (the whole picture,
/// or one layer) and the colour is laid on the layer being painted. A gap in the line art up to
/// `gap` pixels wide does not let the colour run out; `expand` grows the result under the lines.
enum Fill {
    @inline(__always) static func alike(_ a: UInt32, _ b: UInt32, _ tol: Int) -> Bool {
        abs(Int(a >> 24) - Int(b >> 24)) <= tol && abs(Int((a >> 16) & 255) - Int((b >> 16) & 255)) <= tol &&
            abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)) <= tol && abs(Int(a & 255) - Int(b & 255)) <= tol
    }

    /// The pixels the bucket fills from (x, y): true for each one in the region.
    static func region(_ w: Int, _ h: Int, _ sample: (Int, Int) -> UInt32, _ x: Int, _ y: Int, _ tolerance: Double, _ gap: Int,
                       _ contiguous: Bool = true) -> [Bool] {
        var out = [Bool](repeating: false, count: w * h)
        if x < 0 || y < 0 || x >= w || y >= h { return out }
        let tol = Int(min(1, max(0, tolerance)) * 255)
        let seed = sample(x, y)
        var wall = [Bool](repeating: false, count: w * h)
        for j in 0..<h { for i in 0..<w { wall[j * w + i] = !alike(sample(i, j), seed, tol) } }
        if !contiguous {
            for i in 0..<(w * h) { out[i] = !wall[i] }
            return out
        }
        var closed = wall
        var didClose = false
        if gap > 0 {
            closed = within(wall, w, h, gap)
            if closed[y * w + x] { closed = wall } else { didClose = true }
        }
        flood(closed, w, h, x, y, &out)
        if didClose { grow(&out, wall, w, h, gap + 1) }
        return out
    }

    /// Pixels within `r` of a true one (a chamfer distance, capped).
    static func within(_ src: [Bool], _ w: Int, _ h: Int, _ r: Int) -> [Bool] {
        let cap = min(250, r * 3 + 3)
        var d = src.map { $0 ? 0 : cap }
        d.withUnsafeMutableBufferPointer { d in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    var v = d[i]
                    if v == 0 { continue }
                    if x > 0 { v = min(v, d[i - 1] + 3) }
                    if y > 0 {
                        v = min(v, d[i - w] + 3)
                        if x > 0 { v = min(v, d[i - w - 1] + 4) }
                        if x < w - 1 { v = min(v, d[i - w + 1] + 4) }
                    }
                    d[i] = v
                }
            }
            for y in stride(from: h - 1, through: 0, by: -1) {
                for x in stride(from: w - 1, through: 0, by: -1) {
                    let i = y * w + x
                    var v = d[i]
                    if v == 0 { continue }
                    if x < w - 1 { v = min(v, d[i + 1] + 3) }
                    if y < h - 1 {
                        v = min(v, d[i + w] + 3)
                        if x < w - 1 { v = min(v, d[i + w + 1] + 4) }
                        if x > 0 { v = min(v, d[i + w - 1] + 4) }
                    }
                    d[i] = v
                }
            }
        }
        let lim = r * 3
        return d.map { $0 <= lim }
    }

    /// Fill `out` with the 4-connected open pixels reached from (x, y).
    private static func flood(_ wall: [Bool], _ w: Int, _ h: Int, _ x: Int, _ y: Int, _ out: inout [Bool]) {
        if wall[y * w + x] { return }
        var stack = [y * w + x]
        while let i = stack.popLast() {
            if out[i] { continue }
            let yy = i / w
            var l = i % w, r = l
            while l > 0 && !wall[yy * w + l - 1] && !out[yy * w + l - 1] { l -= 1 }
            while r < w - 1 && !wall[yy * w + r + 1] && !out[yy * w + r + 1] { r += 1 }
            for xx in l...r { out[yy * w + xx] = true }
            for ny in [yy - 1, yy + 1] where ny >= 0 && ny < h {
                var xx = l
                while xx <= r {
                    let j = ny * w + xx
                    if !wall[j] && !out[j] {
                        stack.append(j)
                        while xx <= r && !wall[ny * w + xx] && !out[ny * w + xx] { xx += 1 }
                    } else { xx += 1 }
                }
            }
        }
    }

    /// Grow the region by up to `steps` pixels, only into pixels that are not lines.
    private static func grow(_ region: inout [Bool], _ wall: [Bool], _ w: Int, _ h: Int, _ steps: Int) {
        var edge = [Int]()
        for i in 0..<region.count where region[i] {
            let x = i % w, y = i / w
            if (x > 0 && !region[i - 1]) || (x < w - 1 && !region[i + 1]) || (y > 0 && !region[i - w]) || (y < h - 1 && !region[i + w]) { edge.append(i) }
        }
        for _ in 0..<steps {
            var next = [Int]()
            for i in edge {
                let x = i % w, y = i / w
                for (ok, j) in [(x > 0, i - 1), (x < w - 1, i + 1), (y > 0, i - w), (y < h - 1, i + w)] where ok {
                    if !region[j] && !wall[j] { region[j] = true; next.append(j) }
                }
            }
            if next.isEmpty { return }
            edge = next
        }
    }

    /// How much of each pixel the fill covers, 0..255: the region grown by `expand`, with a soft edge.
    static func coverage(_ region: [Bool], _ w: Int, _ h: Int, _ expand: Int, antialias: Bool = true) -> [UInt8] {
        let grown = expand > 0 ? within(region, w, h, expand) : region
        var out = grown.map { $0 ? UInt8(255) : 0 }
        if antialias {
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    if grown[i] { continue }
                    var n = 0
                    if x > 0 && grown[i - 1] { n += 1 }
                    if x < w - 1 && grown[i + 1] { n += 1 }
                    if y > 0 && grown[i - w] { n += 1 }
                    if y < h - 1 && grown[i + w] { n += 1 }
                    if n > 0 { out[i] = UInt8(n * 50) }
                }
            }
        }
        return out
    }

    /// The layer's tiles with `color` (straight r, g, b 0..1, at `opacity`) laid where `cover` says,
    /// within the selection if there is one. Returns the new tiles and which of them changed.
    static func apply(_ w: Int, _ h: Int, _ tiles: [Int: Tile], _ cover: [UInt8], _ color: [Double], _ opacity: Double,
                      _ selection: PaintSelection?, _ alphaLock: Bool) -> ([Int: Tile], Set<Int>) {
        let s = Surface(w, h, tiles)
        func ch(_ v: Double) -> Int { min(255, max(0, Int(v * 255 + 0.5))) }
        let r = ch(color[0]), g = ch(color[1]), b = ch(color[2])
        for ty in 0..<((h + TILE - 1) / TILE) {
            for tx in 0..<((w + TILE - 1) / TILE) {
                let key = tileKey(tx, ty)
                let sel = selection?.tile(key)
                if selection != nil && sel == nil { continue }
                let ys = (ty * TILE)..<min(h, ty * TILE + TILE), xs = (tx * TILE)..<min(w, tx * TILE + TILE)
                var any = false
                outer: for y in ys { for x in xs where cover[y * w + x] != 0 { any = true; break outer } }
                if !any { continue }
                if alphaLock && s.read(key) == nil { continue }
                s.write(key) { out in
                    for y in ys {
                        for x in xs {
                            var k = Double(cover[y * w + x]) * opacity
                            if k <= 0 { continue }
                            let i = (y - ty * TILE) * TILE + (x - tx * TILE)
                            if let sl = sel { k = k * Double(sl[i]) / 255 }
                            let a = min(255, max(0, Int(k)))
                            if a == 0 { continue }
                            let d = out[i]
                            if alphaLock {
                                let da = Int(d >> 24), inv = 255 - a
                                let nr = mul(Int((d >> 16) & 255), inv) + mul(mul(r, da), a)
                                let ng = mul(Int((d >> 8) & 255), inv) + mul(mul(g, da), a)
                                let nb = mul(Int(d & 255), inv) + mul(mul(b, da), a)
                                out[i] = UInt32(da) << 24 | UInt32(nr) << 16 | UInt32(ng) << 8 | UInt32(nb)
                            } else {
                                out[i] = blendPixel(d, argb(r, g, b, a), 256, .normal)
                            }
                        }
                    }
                }
            }
        }
        let changed = s.touched()
        return (s.commit(), changed)
    }

    /// The cover of a closed outline (the lasso fill).
    static func lasso(_ w: Int, _ h: Int, _ pts: [[Double]]) -> [UInt8] {
        let sel = PaintSelection.polygon(w, h, pts)
        var out = [UInt8](repeating: 0, count: w * h)
        guard let b = sel.bounds() else { return out }
        for y in b[1]...b[3] { for x in b[0]...b[2] { out[y * w + x] = UInt8(sel.value(x, y)) } }
        return out
    }
}
