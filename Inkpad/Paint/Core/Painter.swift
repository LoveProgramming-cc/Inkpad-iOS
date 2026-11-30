import Foundation

/// One sample of the pen, in canvas pixels; `tilt` 0 upright .. 1 lying flat (K:core/paint/Painter.kt).
struct Sample {
    var x: Double, y: Double, p: Double, tilt: Double = 0
}

/// Smoothing of the hand's tremor: the line follows the pen as a weight on a string follows the hand.
final class Stabilizer {
    private let amount: Double
    private var sx = 0.0, sy = 0.0, sp = 0.0, st = 0.0
    private var started = false
    private var last: Sample?

    init(_ amount: Double) { self.amount = amount }

    func push(_ s: Sample) -> [Sample] {
        last = s
        if !started || amount <= 0.001 {
            started = true
            sx = s.x; sy = s.y; sp = s.p; st = s.tilt
            return [s]
        }
        let k = 1.0 - min(1, max(0, amount)) * 0.93
        sx += (s.x - sx) * k; sy += (s.y - sy) * k
        sp += (s.p - sp) * max(k, 0.35); st += (s.tilt - st) * k
        return [Sample(x: sx, y: sy, p: sp, tilt: st)]
    }

    /// The rest of the way to where the pen was lifted.
    func finish() -> [Sample] {
        guard let end = last, amount > 0.001 else { return [] }
        let x0 = sx, y0 = sy, p0 = sp
        return (1...6).map { i in
            let t = Double(i) / 6
            return Sample(x: x0 + (end.x - x0) * t, y: y0 + (end.y - y0) * t, p: p0 + (end.p - p0) * t, tilt: end.tilt)
        }
    }
}

/// A small fixed random sequence (the same strokes scatter the same way).
struct SeededRandom {
    private var s: UInt64
    init(_ seed: UInt64) { s = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double(s >> 11) / Double(1 << 53)
    }
}

/// Lays a stroke of `brush` on a layer being painted (`surface`, which started as `orig`).
///
/// A painting brush keeps how much of each pixel the stroke covers (0..1) and works out the pixel
/// from the layer as it was before the stroke, so that a stroke never darkens where it crosses
/// itself beyond its opacity (unless the brush builds up). A brush that picks up the paint under
/// it, smudges or blurs works on the pixels directly.
final class Painter {
    private let surface: Surface
    private let orig: [Int: Tile]
    let brush: Brush
    private let selection: PaintSelection?
    private let alphaLock: Bool
    private let w: Int, h: Int
    private let cr: Int, cg: Int, cb: Int
    private let maps: [Symmetry.Map]
    private let masked: Bool
    private var mask: [Int: [Float]] = [:]
    private let stab: Stabilizer
    private var prev: Sample?
    private var left = 0.0
    private var travelled = 0.0
    private var dirAngle: Double
    private var rnd = SeededRandom(42)
    private var carry: [[Double]]
    private var patches: [[Float]?]
    private var patchSide = 0
    private(set) var dabs = 0

    init(_ surface: Surface, _ orig: [Int: Tile], _ brush: Brush, _ color: [Double], _ symmetry: Symmetry?, _ selection: PaintSelection?, _ alphaLock: Bool) {
        self.surface = surface; self.orig = orig; self.brush = brush; self.selection = selection; self.alphaLock = alphaLock
        w = surface.w; h = surface.h
        func ch(_ v: Double) -> Int { Int(min(1, max(0, v)) * 255 + 0.5) }
        cr = ch(color[0]); cg = ch(color[1]); cb = ch(color[2])
        maps = symmetry?.maps() ?? [Symmetry.Map(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)]
        masked = brush.kind == "erase" || (brush.kind == "paint" && brush.mixing <= 0.001)
        stab = Stabilizer(brush.stabilizer)
        dirAngle = brush.angle
        carry = Array(repeating: [Double(cr) / 255, Double(cg) / 255, Double(cb) / 255, 1], count: maps.count)
        patches = Array(repeating: nil, count: maps.count)
    }

    func add(_ s: Sample) { for q in stab.push(s) { walk(q) } }

    func finish() {
        for q in stab.finish() { walk(q) }
        if dabs == 0, let p = prev { dab(p.x, p.y, p.p, p.tilt) }
    }

    /// Start the stroke again from nothing (a quick shape replaces what was drawn).
    func restart() {
        surface.reset(orig)
        mask.removeAll()
        prev = nil; left = 0; travelled = 0; dabs = 0
        carry = Array(repeating: [Double(cr) / 255, Double(cg) / 255, Double(cb) / 255, 1], count: maps.count)
        patches = Array(repeating: nil, count: maps.count)
    }

    /// The diameter of a dab at pressure `p` and tilt `tilt`.
    func diameter(_ p: Double, _ tilt: Double = 0) -> Double {
        let f = 1 - brush.sizePressure * (1 - min(1, max(0, p)))
        var d = brush.size * max(brush.minSize, f)
        if brush.tilt > 0 { d *= 1 + brush.tilt * 2.5 * min(1, max(0, tilt)) }
        if brush.taper > 0 { d *= 0.15 + 0.85 * min(1, travelled / (brush.taper * brush.size + 1e-9)) }
        return max(0.5, d)
    }

    private func walk(_ s: Sample) {
        guard let a = prev else {
            prev = s
            dab(s.x, s.y, s.p, s.tilt)
            left = step(s.p, s.tilt)
            return
        }
        let dx = s.x - a.x, dy = s.y - a.y
        let seg = hypot(dx, dy)
        if seg < 1e-6 { prev = Sample(x: a.x, y: a.y, p: max(a.p, s.p), tilt: s.tilt); return }
        if brush.followAngle { dirAngle = atan2(dy, dx) * 180 / .pi }
        var pos = 0.0
        while seg - pos >= left {
            pos += left
            let t = pos / seg
            let p = a.p + (s.p - a.p) * t
            let tilt = a.tilt + (s.tilt - a.tilt) * t
            travelled += left
            dab(a.x + dx * t, a.y + dy * t, p, tilt)
            left = step(p, tilt)
        }
        left -= seg - pos
        travelled += seg - pos
        prev = s
    }

    private func step(_ p: Double, _ tilt: Double) -> Double { max(0.4, brush.spacing * diameter(p, tilt)) }

    private func dab(_ x0: Double, _ y0: Double, _ p: Double, _ tilt: Double) {
        dabs += 1
        let d = diameter(p, tilt)
        var x = x0, y = y0
        if brush.scatter > 0 {
            let r = brush.scatter * d * 0.5 * rnd.next().squareRoot()
            let t = rnd.next() * 2 * .pi
            x += cos(t) * r; y += sin(t) * r
        }
        let alpha = 1 - brush.opacityPressure * (1 - min(1, max(0, p)))
        let dScaled = brush.scatter > 0 ? d * (0.35 + 0.65 * rnd.next()) : d
        for (i, m) in maps.enumerated() {
            let ang = m.angle(dirAngle)
            let mx = m.x(x, y), my = m.y(x, y)
            if masked { maskDab(mx, my, dScaled / 2, alpha, ang) }
            else if brush.kind == "smudge" { smudgeDab(i, mx, my, dScaled / 2, alpha * brush.opacity, ang) }
            else if brush.kind == "blur" { blurDab(mx, my, dScaled / 2, alpha * brush.opacity, ang) }
            else { wetDab(i, mx, my, dScaled / 2, alpha, ang) }
        }
    }

    /// How much a dab of radius `r` at (cx, cy) covers the pixel whose middle is (px, py).
    @inline(__always) private func coverage(_ px: Double, _ py: Double, _ cx: Double, _ cy: Double, _ r: Double, _ ca: Double, _ sa: Double) -> Double {
        let dx = px - cx, dy = py - cy
        let u = dx * ca + dy * sa
        var v = -dx * sa + dy * ca
        if brush.roundness < 0.999 { v /= max(0.05, brush.roundness) }
        var rr = r
        var shrink = 1.0
        if rr < 0.75 { shrink = (rr / 0.75) * (rr / 0.75); rr = 0.75 }
        let dist = (u * u + v * v).squareRoot()
        if dist >= rr + 0.5 { return 0 }
        var c: Double
        if brush.hardness >= 0.98 { c = min(1, max(0, rr - dist + 0.5)) } else {
            let inner = rr * brush.hardness
            if dist <= inner { c = 1 } else if dist >= rr { c = 0 } else {
                let t = (dist - inner) / (rr - inner)
                c = 1 - t * t * (3 - 2 * t)
            }
        }
        if brush.wetEdge > 0 {
            let e = min(1, max(0, dist / rr))
            c *= (1 - brush.wetEdge) + brush.wetEdge * (0.35 + 0.65 * e * e)
        }
        if brush.grain > 0 {
            let g = Noise.value(px / brush.grainScale, py / brush.grainScale)
            c *= min(1, max(0, 1 - brush.grain + brush.grain * (g * 1.9 - 0.45)))
        }
        return c * shrink
    }

    /// Run `fn` for each tile the box x0..x1, y0..y1 (pixels, inclusive) touches, with the box's part in it.
    private func eachTile(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ fn: (Int, Int, Int, Int, Int, Int, Int) -> Void) {
        let ax0 = max(0, x0), ay0 = max(0, y0), ax1 = min(w - 1, x1), ay1 = min(h - 1, y1)
        if ax0 > ax1 || ay0 > ay1 { return }
        for ty in (ay0 / TILE)...(ay1 / TILE) {
            for tx in (ax0 / TILE)...(ax1 / TILE) {
                let bx = tx * TILE, by = ty * TILE
                fn(tileKey(tx, ty), bx, by, max(ax0, bx), max(ay0, by), min(ax1, bx + TILE - 1), min(ay1, by + TILE - 1))
            }
        }
    }

    // MARK: painting and erasing through the stroke's coverage

    private func maskDab(_ cx: Double, _ cy: Double, _ r: Double, _ alpha: Double, _ angle: Double) {
        let ext = r / max(0.05, min(1, brush.roundness)) + 1
        let ca = cos(angle * .pi / 180), sa = sin(angle * .pi / 180)
        let flow = brush.flow, opacity = brush.opacity, buildup = brush.buildup, erase = brush.kind == "erase"
        eachTile(Int(floor(cx - ext)), Int(floor(cy - ext)), Int(ceil(cx + ext)), Int(ceil(cy + ext))) { key, bx, by, ax, ay, zx, zy in
            let sel = selection?.tile(key)
            if selection != nil && sel == nil { return }
            let base = orig[key]?.px
            if alphaLock && base == nil { return }
            if erase && base == nil { return }
            var m = mask.removeValue(forKey: key) ?? [Float](repeating: 0, count: TILE_PX)
            surface.write(key) { out in
                for y in ay...zy {
                    for x in ax...zx {
                        let c = coverage(Double(x) + 0.5, Double(y) + 0.5, cx, cy, r, ca, sa) * alpha
                        if c <= 0 { continue }
                        let i = (y - by) * TILE + (x - bx)
                        let was = Double(m[i])
                        let now = buildup ? was + flow * c * (1 - was) : (c > was ? was + flow * (c - was) : was)
                        if now <= was { continue }
                        m[i] = Float(now)
                        var k = now * opacity
                        if let s = sel { k *= Double(s[i]) / 255 }
                        out[i] = paintPixel(base?[i] ?? 0, k)
                    }
                }
            }
            mask[key] = m
        }
    }

    /// The layer's pixel `b` (as it was before the stroke) with the stroke on it at strength `k`.
    @inline(__always) private func paintPixel(_ b: UInt32, _ k: Double) -> UInt32 {
        let a = min(255, max(0, Int(k * 255 + 0.5)))
        if a == 0 { return b }
        if brush.kind == "erase" { return scale(b, 256 - (a + (a >> 7))) }
        if alphaLock { return lockMix(b, cr, cg, cb, a) }
        return blendPixel(b, argb(cr, cg, cb, a), 256, .normal)
    }

    /// Colour (r, g, b) laid at `a` over `b` keeping `b`'s alpha.
    @inline(__always) private func lockMix(_ b: UInt32, _ r: Int, _ g: Int, _ bl: Int, _ a: Int) -> UInt32 {
        let ba = Int(b >> 24)
        if ba == 0 { return b }
        let inv = 255 - a
        let nr = mul(Int((b >> 16) & 255), inv) + mul(mul(r, ba), a)
        let ng = mul(Int((b >> 8) & 255), inv) + mul(mul(g, ba), a)
        let nb = mul(Int(b & 255), inv) + mul(mul(bl, ba), a)
        return UInt32(ba) << 24 | UInt32(min(255, nr)) << 16 | UInt32(min(255, ng)) << 8 | UInt32(min(255, nb))
    }

    // MARK: brushes that work on the pixels directly

    /// A wet brush: picks up some of the colour under it, and lays what it carries.
    private func wetDab(_ copy: Int, _ cx: Double, _ cy: Double, _ r: Double, _ alpha: Double, _ angle: Double) {
        var c = carry[copy]
        var sr = 0.0, sg = 0.0, sb = 0.0, sa = 0.0
        for k in 0..<9 {
            let t = Double(k) * 2.399963, rad = r * 0.7 * ((Double(k) + 0.5) / 9).squareRoot()
            let px = surface.get(Int(floor(cx + cos(t) * rad)), Int(floor(cy + sin(t) * rad)))
            sa += Double(px >> 24) / 255; sr += Double((px >> 16) & 255) / 255; sg += Double((px >> 8) & 255) / 255; sb += Double(px & 255) / 255
        }
        sr /= 9; sg /= 9; sb /= 9; sa /= 9
        let mix = brush.mixing
        let pick = mix * sa
        c[0] = c[0] * (1 - pick) + (sa > 0 ? sr / sa : 0) * pick
        c[1] = c[1] * (1 - pick) + (sa > 0 ? sg / sa : 0) * pick
        c[2] = c[2] * (1 - pick) + (sa > 0 ? sb / sa : 0) * pick
        let reload = 0.12 * (1 - mix)
        c[0] += (Double(cr) / 255 - c[0]) * reload; c[1] += (Double(cg) / 255 - c[1]) * reload; c[2] += (Double(cb) / 255 - c[2]) * reload
        carry[copy] = c
        func ch(_ v: Double) -> Int { min(255, max(0, Int(v * 255))) }
        let pr = ch(c[0]), pg = ch(c[1]), pb = ch(c[2])
        let ext = r / max(0.05, min(1, brush.roundness)) + 1
        let ca = cos(angle * .pi / 180), sn = sin(angle * .pi / 180)
        let strength = brush.opacity * brush.flow * alpha
        eachTile(Int(floor(cx - ext)), Int(floor(cy - ext)), Int(ceil(cx + ext)), Int(ceil(cy + ext))) { key, bx, by, ax, ay, zx, zy in
            let sel = selection?.tile(key)
            if selection != nil && sel == nil { return }
            if alphaLock && surface.read(key) == nil { return }
            surface.write(key) { out in
                for y in ay...zy {
                    for x in ax...zx {
                        var k = coverage(Double(x) + 0.5, Double(y) + 0.5, cx, cy, r, ca, sn) * strength
                        if k <= 0 { continue }
                        let i = (y - by) * TILE + (x - bx)
                        if let s = sel { k *= Double(s[i]) / 255 }
                        let a = min(255, max(0, Int(k * 255 + 0.5)))
                        if a == 0 { continue }
                        let b = out[i]
                        out[i] = alphaLock ? lockMix(b, pr, pg, pb, a) : blendPixel(b, argb(pr, pg, pb, a), 256, .normal)
                    }
                }
            }
        }
    }

    /// Smudge: what was under the last dab is laid down here, and what is here is taken along.
    private func smudgeDab(_ copy: Int, _ cx: Double, _ cy: Double, _ r: Double, _ strength: Double, _ angle: Double) {
        let side = Int(ceil(brush.size)) + 3
        if patchSide != side { patchSide = side; patches = Array(repeating: nil, count: maps.count) }
        let half = side / 2
        let ca = cos(angle * .pi / 180), sn = sin(angle * .pi / 180)
        let ix = Int(floor(cx)), iy = Int(floor(cy))
        guard var patch = patches[copy] else {
            var p = [Float](repeating: 0, count: side * side * 4)
            for j in 0..<side {
                for i in 0..<side {
                    let px = surface.get(ix - half + i, iy - half + j)
                    let o = (j * side + i) * 4
                    p[o] = Float(px >> 24); p[o + 1] = Float((px >> 16) & 255); p[o + 2] = Float((px >> 8) & 255); p[o + 3] = Float(px & 255)
                }
            }
            patches[copy] = p
            return
        }
        let lock = alphaLock
        eachTile(ix - half, iy - half, ix - half + side - 1, iy - half + side - 1) { key, bx, by, ax, ay, zx, zy in
            let sel = selection?.tile(key)
            if selection != nil && sel == nil { return }
            surface.write(key) { out in
                for y in ay...zy {
                    for x in ax...zx {
                        let pi = ((y - iy + half) * side + (x - ix + half)) * 4
                        if pi < 0 || pi + 3 >= patch.count { continue }
                        var k = coverage(Double(x) + 0.5, Double(y) + 0.5, cx, cy, r, ca, sn) * strength
                        let i = (y - by) * TILE + (x - bx)
                        let b = out[i]
                        if k > 0 {
                            if let s = sel { k *= Double(s[i]) / 255 }
                            let ba = Double(b >> 24), br = Double((b >> 16) & 255), bg = Double((b >> 8) & 255), bb = Double(b & 255)
                            let na = lock ? ba : ba + (Double(patch[pi]) - ba) * k
                            let nr = br + (Double(patch[pi + 1]) - br) * k
                            let ng = bg + (Double(patch[pi + 2]) - bg) * k
                            let nb = bb + (Double(patch[pi + 3]) - bb) * k
                            let a = min(255, max(0, Int(na)))
                            out[i] = UInt32(a) << 24 | UInt32(min(a, max(0, Int(nr)))) << 16 | UInt32(min(a, max(0, Int(ng)))) << 8 | UInt32(min(a, max(0, Int(nb))))
                        }
                        let now = out[i]
                        let keep = Float(0.55 + 0.4 * strength)
                        patch[pi] = patch[pi] * keep + Float(now >> 24) * (1 - keep)
                        patch[pi + 1] = patch[pi + 1] * keep + Float((now >> 16) & 255) * (1 - keep)
                        patch[pi + 2] = patch[pi + 2] * keep + Float((now >> 8) & 255) * (1 - keep)
                        patch[pi + 3] = patch[pi + 3] * keep + Float(now & 255) * (1 - keep)
                    }
                }
            }
        }
        patches[copy] = patch
    }

    /// Blur: each pixel under the dab moves toward the average around it.
    private func blurDab(_ cx: Double, _ cy: Double, _ r: Double, _ strength: Double, _ angle: Double) {
        let ext = r + 1
        let rb = max(1, Int(r / 5))
        let ca = cos(angle * .pi / 180), sn = sin(angle * .pi / 180)
        let x0 = Int(floor(cx - ext)), y0 = Int(floor(cy - ext)), x1 = Int(ceil(cx + ext)), y1 = Int(ceil(cy + ext))
        let bw = x1 - x0 + 1 + 2 * rb, bh = y1 - y0 + 1 + 2 * rb
        var src = [UInt32](repeating: 0, count: bw * bh)
        for j in 0..<bh { for i in 0..<bw { src[j * bw + i] = surface.get(x0 - rb + i, y0 - rb + j) } }
        let stepK = max(1, rb / 2)
        let lock = alphaLock
        eachTile(x0, y0, x1, y1) { key, bx, by, ax, ay, zx, zy in
            let sel = selection?.tile(key)
            if selection != nil && sel == nil { return }
            if surface.read(key) == nil { return }
            surface.write(key) { out in
                for y in ay...zy {
                    for x in ax...zx {
                        var k = coverage(Double(x) + 0.5, Double(y) + 0.5, cx, cy, r, ca, sn) * strength
                        if k <= 0 { continue }
                        let i = (y - by) * TILE + (x - bx)
                        if let s = sel { k *= Double(s[i]) / 255 }
                        var sa = 0, sr = 0, sg = 0, sb = 0, n = 0
                        let lx = x - x0 + rb, ly = y - y0 + rb
                        for dy in stride(from: -rb, through: rb, by: stepK) {
                            for dx in stride(from: -rb, through: rb, by: stepK) {
                                let c = src[(ly + dy) * bw + lx + dx]
                                sa += Int(c >> 24); sr += Int((c >> 16) & 255); sg += Int((c >> 8) & 255); sb += Int(c & 255); n += 1
                            }
                        }
                        let b = out[i]
                        let ba = Int(b >> 24), br = Int((b >> 16) & 255), bg = Int((b >> 8) & 255), bb = Int(b & 255)
                        let na = lock ? ba : Int(Double(ba) + Double(sa / n - ba) * k)
                        let a = min(255, max(0, na))
                        let nr = min(a, max(0, Int(Double(br) + Double(sr / n - br) * k)))
                        let ng = min(a, max(0, Int(Double(bg) + Double(sg / n - bg) * k)))
                        let nb = min(a, max(0, Int(Double(bb) + Double(sb / n - bb) * k)))
                        out[i] = UInt32(a) << 24 | UInt32(nr) << 16 | UInt32(ng) << 8 | UInt32(nb)
                    }
                }
            }
        }
    }
}
