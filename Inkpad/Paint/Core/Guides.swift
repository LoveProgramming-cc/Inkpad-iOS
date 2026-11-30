import Foundation

/// A ruler the pen follows (K:core/paint/Guides.kt). "line": strokes run parallel to the line
/// through pts 0 and 1; "circle" / "ellipse": round the centre pts 0; "perspective": toward one of
/// the vanishing points in pts (with fewer than three, upright lines are offered too).
struct Ruler {
    var kind: String
    var pts: [[Double]]

    /// Where the pen at (x, y) is drawn, for a stroke that began at `start`.
    func snapper(_ start: [Double]) -> (Double, Double) -> [Double] {
        let sx = start[0], sy = start[1]
        switch kind {
        case "line":
            let a = pts[0], b = pts[1]
            let dx = b[0] - a[0], dy = b[1] - a[1]
            let len = max(1e-9, hypot(dx, dy))
            let ux = dx / len, uy = dy / len
            return { x, y in let t = (x - sx) * ux + (y - sy) * uy; return [sx + ux * t, sy + uy * t] }
        case "circle":
            let c = pts[0]
            let r = max(1, hypot(sx - c[0], sy - c[1]))
            return { x, y in let a = atan2(y - c[1], x - c[0]); return [c[0] + cos(a) * r, c[1] + sin(a) * r] }
        case "ellipse":
            let c = pts[0]
            let ax = pts[1][0] - c[0], ay = pts[1][1] - c[1]
            let rx = max(1, hypot(ax, ay)), ry = max(1, hypot(pts[2][0] - c[0], pts[2][1] - c[1]))
            let th = atan2(ay, ax)
            let ct = cos(th), st = sin(th)
            func local(_ x: Double, _ y: Double) -> [Double] { let dx = x - c[0], dy = y - c[1]; return [(dx * ct + dy * st) / rx, (-dx * st + dy * ct) / ry] }
            let l0 = local(sx, sy)
            let k = max(0.01, hypot(l0[0], l0[1]))
            return { x, y in
                let l = local(x, y)
                let a = atan2(l[1], l[0])
                let u = cos(a) * k * rx, v = sin(a) * k * ry
                return [c[0] + u * ct - v * st, c[1] + u * st + v * ct]
            }
        default:
            final class Box { var dir: [Double]? }
            let box = Box()
            let choices = pts
            return { x, y in
                let mx = x - sx, my = y - sy
                var d = box.dir
                if d == nil && hypot(mx, my) > 10 {
                    var cands = choices.map { p -> [Double] in
                        let vx = p[0] - sx, vy = p[1] - sy
                        let l = max(1e-9, hypot(vx, vy))
                        return [vx / l, vy / l]
                    }
                    if choices.count < 3 { cands.append([0, 1]) }
                    let ml = hypot(mx, my)
                    var best = Double.greatestFiniteMagnitude
                    for cd in cands {
                        let e = 1 - abs((mx * cd[0] + my * cd[1]) / ml)
                        if e < best { best = e; d = cd }
                    }
                    box.dir = d
                }
                guard let dd = d else { return [x, y] }
                let t = mx * dd[0] + my * dd[1]
                return [sx + dd[0] * t, sy + dd[1] * t]
            }
        }
    }

    static let kinds: [(String, String)] = [("line", "直线尺"), ("circle", "圆形尺"), ("ellipse", "椭圆尺"), ("perspective1", "一点透视"),
                                            ("perspective2", "两点透视"), ("perspective3", "三点透视")]

    /// A ruler of `kind` laid out sensibly on a w × h canvas.
    static func standard(_ kind: String, _ w: Int, _ h: Int) -> Ruler {
        let cx = Double(w) / 2, cy = Double(h) / 2, s = Double(min(w, h)), W = Double(w), H = Double(h)
        switch kind {
        case "line": return Ruler(kind: "line", pts: [[cx - s * 0.3, cy], [cx + s * 0.3, cy]])
        case "circle": return Ruler(kind: "circle", pts: [[cx, cy]])
        case "ellipse": return Ruler(kind: "ellipse", pts: [[cx, cy], [cx + s * 0.3, cy], [cx, cy + s * 0.15]])
        case "perspective1": return Ruler(kind: "perspective", pts: [[cx, cy * 0.8]])
        case "perspective2": return Ruler(kind: "perspective", pts: [[-W * 0.2, cy * 0.8], [W * 1.2, cy * 0.8]])
        default: return Ruler(kind: "perspective", pts: [[-W * 0.2, cy * 0.7], [W * 1.2, cy * 0.7], [cx, H * 2.2]])
        }
    }
}

/// Quick shape: a stroke held still at its end becomes the shape it was meant to be.
enum QuickShape {
    struct Result { let kind: String; let pts: [Sample] }

    static func fit(_ samples: [Sample]) -> Result? {
        if samples.count < 4 { return nil }
        let xs = samples.map { $0.x }, ys = samples.map { $0.y }
        let p = min(1, max(0.15, samples.map { $0.p }.reduce(0, +) / Double(samples.count)))
        let first = samples.first!, last = samples.last!
        let span = hypot(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        if span < 8 { return nil }
        let chord = hypot(last.x - first.x, last.y - first.y)
        var length = 0.0
        for i in 1..<samples.count { length += hypot(samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y) }
        if chord > 0.85 * length { return Result(kind: "line", pts: line(first.x, first.y, last.x, last.y, p)) }
        let closed = chord < 0.18 * span || chord < 0.12 * length
        let corners = simplify(samples.map { [$0.x, $0.y] }, span * 0.06)
        if closed {
            let cx = xs.reduce(0, +) / Double(xs.count), cy = ys.reduce(0, +) / Double(ys.count)
            let rs = samples.map { hypot($0.x - cx, $0.y - cy) }
            let rm = rs.reduce(0, +) / Double(rs.count)
            let spread = (rs.map { ($0 - rm) * ($0 - rm) }.reduce(0, +) / Double(rs.count)).squareRoot() / rm
            let poly = corners.count > 2 && hypot(corners.first![0] - corners.last![0], corners.first![1] - corners.last![1]) < span * 0.2
                ? Array(corners.dropLast()) : corners
            if poly.count == 4 && spread > 0.08 { return Result(kind: "rectangle", pts: polyline(poly + [poly[0]], p)) }
            if poly.count == 3 && spread > 0.12 { return Result(kind: "triangle", pts: polyline(poly + [poly[0]], p)) }
            if spread < 0.09 { return Result(kind: "circle", pts: ellipse(cx, cy, rm, rm, 0, p)) }
            var sxx = 0.0, syy = 0.0, sxy = 0.0
            for s in samples { let dx = s.x - cx, dy = s.y - cy; sxx += dx * dx; syy += dy * dy; sxy += dx * dy }
            let th = 0.5 * atan2(2 * sxy, sxx - syy)
            var a = 0.0, b = 0.0
            for s in samples {
                let dx = s.x - cx, dy = s.y - cy
                a = max(a, abs(dx * cos(th) + dy * sin(th)))
                b = max(b, abs(-dx * sin(th) + dy * cos(th)))
            }
            return Result(kind: "ellipse", pts: ellipse(cx, cy, a * 0.97, b * 0.97, th, p))
        }
        if (3...6).contains(corners.count) { return Result(kind: "polyline", pts: polyline(corners, p)) }
        return nil
    }

    private static func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ p: Double) -> [Sample] {
        let n = max(2, Int(hypot(x1 - x0, y1 - y0) / 3))
        return (0...n).map { let t = Double($0) / Double(n); return Sample(x: x0 + (x1 - x0) * t, y: y0 + (y1 - y0) * t, p: p) }
    }

    private static func polyline(_ pts: [[Double]], _ p: Double) -> [Sample] {
        var out = [Sample]()
        for i in 1..<pts.count {
            let seg = line(pts[i - 1][0], pts[i - 1][1], pts[i][0], pts[i][1], p)
            out += i == 1 ? seg : Array(seg.dropFirst())
        }
        return out
    }

    private static func ellipse(_ cx: Double, _ cy: Double, _ a: Double, _ b: Double, _ th: Double, _ p: Double) -> [Sample] {
        let n = max(24, Int((a + b) * .pi / 3))
        return (0...n).map { k in
            let t = 2 * .pi * Double(k) / Double(n)
            let u = cos(t) * a, v = sin(t) * b
            return Sample(x: cx + u * cos(th) - v * sin(th), y: cy + u * sin(th) + v * cos(th), p: p)
        }
    }

    /// Ramer–Douglas–Peucker: the corners of a line drawn with straight sides.
    static func simplify(_ pts: [[Double]], _ eps: Double) -> [[Double]] {
        if pts.count < 3 { return pts }
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        func go(_ a: Int, _ b: Int) {
            var far = -1, dist = 0.0
            let ax = pts[a][0], ay = pts[a][1], bx = pts[b][0], by = pts[b][1]
            let len = max(1e-9, hypot(bx - ax, by - ay))
            if b - a < 2 { return }
            for i in (a + 1)..<b {
                let d = abs((bx - ax) * (ay - pts[i][1]) - (ax - pts[i][0]) * (by - ay)) / len
                if d > dist { dist = d; far = i }
            }
            if far >= 0 && dist > eps { keep[far] = true; go(a, far); go(far, b) }
        }
        var mid = 0, md = 0.0
        for i in 0..<pts.count { let d = hypot(pts[i][0] - pts[0][0], pts[i][1] - pts[0][1]); if d > md { md = d; mid = i } }
        if mid >= 1 && mid < pts.count - 1 && hypot(pts.last![0] - pts[0][0], pts.last![1] - pts[0][1]) < md * 0.3 {
            keep[mid] = true; go(0, mid); go(mid, pts.count - 1)
        } else { go(0, pts.count - 1) }
        return pts.enumerated().filter { keep[$0.offset] }.map { $0.element }
    }
}
