import Foundation

/// Adjustments of a layer (K:core/paint/Filters.kt): each works on the layer's pixels and is laid
/// back within the selection (fully where it is selected, partly at its soft edge).
enum Filters {
    static let list: [(String, String)] = [("blur", "高斯模糊"), ("sharpen", "锐化"), ("hsb", "色相 / 饱和度 / 亮度"), ("curves", "曲线"),
                                           ("balance", "色彩平衡"), ("invert", "反相"), ("gray", "去色"), ("noise", "杂色")]

    /// The layer's tiles with `fn` applied to its pixels (a whole-canvas array).
    static func apply(_ tiles: [Int: Tile], _ w: Int, _ h: Int, _ selection: PaintSelection?, _ fn: ([UInt32]) -> [UInt32]) -> [Int: Tile] {
        let before = layerPixels(tiles, w, h)
        var after = fn(before)
        if let sel = selection {
            for i in 0..<after.count {
                let m = sel.value(i % w, i / w)
                if m >= 255 { continue }
                after[i] = m == 0 ? before[i] : lerpPixel(before[i], after[i], m)
            }
        }
        return tilesOf(after, w, h, tiles)
    }

    private static func lerpPixel(_ a: UInt32, _ b: UInt32, _ m: Int) -> UInt32 {
        var out: UInt32 = 0
        for s: UInt32 in [24, 16, 8, 0] {
            let x = Int((a >> s) & 255), y = Int((b >> s) & 255)
            out |= UInt32(x + (y - x) * m / 255) << s
        }
        return out
    }

    /// A gaussian blur of `radius` pixels (three box blurs), premultiplied so edges do not darken.
    static func blur(_ px: [UInt32], _ w: Int, _ h: Int, _ radius: Double) -> [UInt32] {
        if radius < 0.5 { return px }
        let sigma = radius / 2
        let n = 3.0
        let wIdeal = (12 * sigma * sigma / n + 1).squareRoot()
        var wl = Int(wIdeal); if wl % 2 == 0 { wl -= 1 }
        let wu = wl + 2
        let mIdeal = (12 * sigma * sigma - n * Double(wl * wl) - 4 * n * Double(wl) - 3 * n) / Double(-4 * wl - 4)
        let m = Int(mIdeal.rounded())
        var cur = px
        for i in 0..<3 {
            let r = ((i < m ? wl : wu) - 1) / 2
            cur = box(cur, w, h, r, true)
            cur = box(cur, w, h, r, false)
        }
        return cur
    }

    private static func box(_ src: [UInt32], _ w: Int, _ h: Int, _ r: Int, _ across: Bool) -> [UInt32] {
        if r <= 0 { return src }
        var out = [UInt32](repeating: 0, count: src.count)
        let len = across ? w : h, lines = across ? h : w
        let span = 2 * r + 1
        src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for l in 0..<lines {
                    @inline(__always) func at(_ i: Int) -> UInt32 {
                        let k = min(len - 1, max(0, i))
                        return across ? s[l * w + k] : s[k * w + l]
                    }
                    var a0 = 0, a1 = 0, a2 = 0, a3 = 0
                    for i in -r...r { let c = at(i); a0 += Int(c >> 24); a1 += Int((c >> 16) & 255); a2 += Int((c >> 8) & 255); a3 += Int(c & 255) }
                    for i in 0..<len {
                        let v = UInt32(a0 / span) << 24 | UInt32(a1 / span) << 16 | UInt32(a2 / span) << 8 | UInt32(a3 / span)
                        if across { o[l * w + i] = v } else { o[i * w + l] = v }
                        let a = at(i + r + 1), b = at(i - r)
                        a0 += Int(a >> 24) - Int(b >> 24); a1 += Int((a >> 16) & 255) - Int((b >> 16) & 255)
                        a2 += Int((a >> 8) & 255) - Int((b >> 8) & 255); a3 += Int(a & 255) - Int(b & 255)
                    }
                }
            }
        }
        return out
    }

    /// Unsharp mask: the difference from a blurred copy, added back `amount` times.
    static func sharpen(_ px: [UInt32], _ w: Int, _ h: Int, _ radius: Double, _ amount: Double) -> [UInt32] {
        let soft = blur(px, w, h, radius)
        return (0..<px.count).map { i in
            let c = px[i], s = soft[i]
            let a = Int(c >> 24)
            if a == 0 { return 0 }
            func ch(_ sh: UInt32) -> UInt32 {
                let cv = Double((c >> sh) & 255), sv = Double((s >> sh) & 255)
                return UInt32(min(a, max(0, Int((cv + (cv - sv) * amount).rounded()))))
            }
            return UInt32(a) << 24 | ch(16) << 16 | ch(8) << 8 | ch(0)
        }
    }

    /// Each pixel's straight colour through `fn` (r, g, b in 0..1, in place), its alpha kept.
    static func map(_ px0: [UInt32], _ fn: (Int, inout [Double]) -> Void) -> [UInt32] {
        var px = px0
        var c = [0.0, 0.0, 0.0]
        for i in 0..<px.count {
            let p = px[i]
            let a = Int(p >> 24)
            if a == 0 { continue }
            c[0] = Double(unpremul(Int((p >> 16) & 255), a)) / 255
            c[1] = Double(unpremul(Int((p >> 8) & 255), a)) / 255
            c[2] = Double(unpremul(Int(p & 255), a)) / 255
            fn(i, &c)
            func ch(_ v: Double) -> Int { min(255, max(0, Int(v * 255 + 0.5))) }
            px[i] = argb(ch(c[0]), ch(c[1]), ch(c[2]), a)
        }
        return px
    }

    /// Hue turned by `hue` degrees; saturation and brightness moved by -1..1.
    static func hsb(_ px: [UInt32], _ hue: Double, _ sat: Double, _ bright: Double) -> [UInt32] {
        map(px) { _, c in
            var hsv = Colors.toHsv(c[0], c[1], c[2])
            hsv[0] = ((hsv[0] + hue).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            hsv[1] = sat >= 0 ? hsv[1] + (1 - hsv[1]) * sat : hsv[1] * (1 + sat)
            hsv[2] = bright >= 0 ? hsv[2] + (1 - hsv[2]) * bright : hsv[2] * (1 + bright)
            c = Colors.fromHsv(hsv[0], min(1, max(0, hsv[1])), min(1, max(0, hsv[2])))
        }
    }

    /// A curve through `points` (x, y pairs in 0..1) as a table of 256 values (monotone cubic).
    static func curveTable(_ points: [[Double]]) -> [Int] {
        var pts = [[Double]]()
        let sorted = points.sorted { $0[0] < $1[0] }
        if (sorted.first?[0] ?? 1) > 0 { pts.append([0, sorted.first?[1] ?? 0]) }
        pts += sorted
        if (sorted.last?[0] ?? 0) < 1 { pts.append([1, sorted.last?[1] ?? 1]) }
        let n = pts.count
        let xs = pts.map { $0[0] }, ys = pts.map { $0[1] }
        var d = [Double](repeating: 0, count: max(1, n - 1))
        for i in 0..<(n - 1) {
            let dx: Double = max(1e-9, xs[i + 1] - xs[i])
            d[i] = (ys[i + 1] - ys[i]) / dx
        }
        var m = [Double](repeating: 0, count: n)
        for i in 0..<n {
            if i == 0 { m[i] = d[0] } else if i == n - 1 { m[i] = d[n - 2] } else {
                let p: Double = d[i - 1] * d[i]
                m[i] = p <= 0 ? 0 : (d[i - 1] + d[i]) / 2
            }
        }
        for i in 0..<(n - 1) {
            if d[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a: Double = m[i] / d[i], b: Double = m[i + 1] / d[i]
            let s: Double = a * a + b * b
            if s > 9 {
                let t: Double = 3 / s.squareRoot()
                m[i] = t * a * d[i]
                m[i + 1] = t * b * d[i]
            }
        }
        return (0..<256).map { v in
            let x = Double(v) / 255
            var k = 0
            while k < n - 2 && x > xs[k + 1] { k += 1 }
            let hh = max(1e-9, xs[k + 1] - xs[k])
            let t = min(1, max(0, (x - xs[k]) / hh))
            let t2 = t * t, t3 = t2 * t
            let h00: Double = 2 * t3 - 3 * t2 + 1
            let h10: Double = t3 - 2 * t2 + t
            let h01: Double = -2 * t3 + 3 * t2
            let h11: Double = t3 - t2
            let y0: Double = h00 * ys[k] + h10 * hh * m[k]
            let y: Double = y0 + h01 * ys[k + 1] + h11 * hh * m[k + 1]
            return min(255, max(0, Int(y * 255 + 0.5)))
        }
    }

    /// Curves: `all` for every channel, then r, g, b for each (nil: straight).
    static func curves(_ px: [UInt32], _ all: [Int]?, _ r: [Int]? = nil, _ g: [Int]? = nil, _ b: [Int]? = nil) -> [UInt32] {
        let tables = [r, g, b]
        return map(px) { _, c in
            for i in 0..<3 {
                var v = min(255, max(0, Int(c[i] * 255 + 0.5)))
                if let a = all { v = a[v] }
                if let t = tables[i] { v = t[v] }
                c[i] = Double(v) / 255
            }
        }
    }

    /// Colour balance: shifts toward red, green and blue (-1..1 each) in shadows, midtones and highlights.
    static func balance(_ px: [UInt32], _ shadows: [Double], _ mids: [Double], _ highs: [Double]) -> [UInt32] {
        map(px) { _, c in
            let l = (max(c[0], c[1], c[2]) + min(c[0], c[1], c[2])) / 2
            let ws = min(1, max(0, (0.5 - l) * 2)), wh = min(1, max(0, (l - 0.5) * 2))
            let wm = 1 - ws - wh
            for i in 0..<3 { c[i] = min(1, max(0, c[i] + 0.3 * (shadows[i] * ws + mids[i] * wm + highs[i] * wh))) }
        }
    }

    static func invert(_ px: [UInt32]) -> [UInt32] { map(px) { _, c in c[0] = 1 - c[0]; c[1] = 1 - c[1]; c[2] = 1 - c[2] } }

    static func gray(_ px: [UInt32]) -> [UInt32] {
        map(px) { _, c in let y = 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]; c[0] = y; c[1] = y; c[2] = y }
    }

    static func noise(_ px: [UInt32], _ w: Int, _ amount: Double) -> [UInt32] {
        map(px) { i, c in
            let n = (Noise.value(Double(i % w) * 0.9 + 0.31, Double(i / w) * 0.9 + 0.17) - 0.5) * amount
            c[0] += n; c[1] += n; c[2] += n
        }
    }
}

/// Colour conversions for the palette. Hue in degrees, the rest 0..1.
enum Colors {
    static func toHsv(_ r: Double, _ g: Double, _ b: Double) -> [Double] {
        let mx = max(r, g, b), mn = min(r, g, b)
        let d = mx - mn
        var hue: Double
        if d < 1e-9 { hue = 0 }
        else if mx == r { hue = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == g { hue = 60 * ((b - r) / d + 2) }
        else { hue = 60 * ((r - g) / d + 4) }
        hue = (hue + 360).truncatingRemainder(dividingBy: 360)
        return [hue, mx <= 0 ? 0 : d / mx, mx]
    }

    static func fromHsv(_ h: Double, _ s: Double, _ v: Double) -> [Double] {
        let c = v * s
        let hp = ((h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let rgb: (Double, Double, Double)
        switch Int(hp) {
        case 0: rgb = (c, x, 0); case 1: rgb = (x, c, 0); case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c); case 4: rgb = (x, 0, c); default: rgb = (c, 0, x)
        }
        let m = v - c
        return [rgb.0 + m, rgb.1 + m, rgb.2 + m]
    }

    static func hex(_ c: [Double]) -> String {
        String(format: "#%02X%02X%02X", Int(c[0] * 255 + 0.5), Int(c[1] * 255 + 0.5), Int(c[2] * 255 + 0.5))
    }

    static func parseHex(_ s: String) -> [Double]? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, let v = Int(t, radix: 16) else { return nil }
        return [Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255]
    }
}
