import Foundation

/// Symmetric painting: every dab is laid again at its mirror images (K:core/paint/Symmetry.kt).
struct Symmetry: Equatable {
    var kind = "vertical"
    var cx: Double
    var cy: Double
    var angle = 0.0
    var count = 6

    /// An affine map: x' = a x + c y + e, y' = b x + d y + f.
    struct Map {
        let a, b, c, d, e, f: Double
        var mirrors: Bool { a * d - b * c < 0 }
        func x(_ x: Double, _ y: Double) -> Double { a * x + c * y + e }
        func y(_ x: Double, _ y: Double) -> Double { b * x + d * y + f }
        func angle(_ deg: Double) -> Double {
            let r = deg * .pi / 180
            return atan2(b * cos(r) + d * sin(r), a * cos(r) + c * sin(r)) * 180 / .pi
        }
    }

    /// Every copy of a dab, the dab itself first.
    func maps() -> [Map] {
        var out = [Map(a: 1, b: 0, c: 0, d: 1, e: 0, f: 0)]
        let th = angle * .pi / 180
        switch kind {
        case "vertical": out.append(mirror(th + .pi / 2))
        case "horizontal": out.append(mirror(th))
        case "quad": out.append(mirror(th + .pi / 2)); out.append(mirror(th)); out.append(rotation(.pi))
        case "radial", "kaleido":
            let n = min(32, max(2, count))
            for k in 1..<n { out.append(rotation(2 * .pi * Double(k) / Double(n))) }
            if kind == "kaleido" {
                let m = mirror(th + .pi / 2)
                for k in 0..<n { out.append(compose(rotation(2 * .pi * Double(k) / Double(n)), m)) }
            }
        default: break
        }
        return out
    }

    private func mirror(_ t: Double) -> Map { about(cos(2 * t), sin(2 * t), sin(2 * t), -cos(2 * t)) }
    private func rotation(_ t: Double) -> Map { about(cos(t), sin(t), -sin(t), cos(t)) }
    private func about(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Map {
        Map(a: a, b: b, c: c, d: d, e: cx - (a * cx + c * cy), f: cy - (b * cx + d * cy))
    }
    private func compose(_ p: Map, _ q: Map) -> Map {
        Map(a: p.a * q.a + p.c * q.b, b: p.b * q.a + p.d * q.b, c: p.a * q.c + p.c * q.d, d: p.b * q.c + p.d * q.d,
            e: p.a * q.e + p.c * q.f + p.e, f: p.b * q.e + p.d * q.f + p.f)
    }

    /// The axis lines to show, as segments [x0, y0, x1, y1] of length `len` through the centre.
    func guides(_ len: Double) -> [[Double]] {
        let th = angle * .pi / 180
        func line(_ t: Double) -> [Double] { [cx - cos(t) * len, cy - sin(t) * len, cx + cos(t) * len, cy + sin(t) * len] }
        switch kind {
        case "vertical": return [line(th + .pi / 2)]
        case "horizontal": return [line(th)]
        case "quad": return [line(th), line(th + .pi / 2)]
        default:
            let n = min(32, max(2, count)) * (kind == "kaleido" ? 2 : 1)   // the kaleidoscope's mirrors too
            return (0..<n).map { k in
                let t = th - .pi / 2 + 2 * .pi * Double(k) / Double(n)
                return [cx, cy, cx + cos(t) * len, cy + sin(t) * len]
            }
        }
    }

    static let kinds: [(String, String)] = [("vertical", "左右对称"), ("horizontal", "上下对称"), ("quad", "四向对称"), ("radial", "旋转对称"), ("kaleido", "万花筒")]
    /// What each kind does, in a line.
    static let notes: [String: String] = ["vertical": "画一边，另一边镜像出现", "horizontal": "画上面，下面镜像出现", "quad": "上下左右四份都镜像",
        "radial": "绕中心转着复制，每份方向相同（像风车）", "kaleido": "绕中心复制，相邻两份互为镜像（像雪花）"]
}
