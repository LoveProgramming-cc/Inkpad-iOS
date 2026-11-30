import Foundation

// Pixels of a painting (K:core/paint/Raster.kt): layers made of 256 × 256 tiles of premultiplied
// ARGB. A tile, once part of a layer, never changes: painting makes new tiles for the parts it
// touches and a new version of the layer, sharing every other tile. So undo keeps only what a
// stroke changed, and a tile written to the file once is not encoded again.

let TILE = 256
let TILE_PX = TILE * TILE

@inline(__always) func tileKey(_ tx: Int, _ ty: Int) -> Int { (tx << 32) | (ty & 0xffff_ffff) }
@inline(__always) func tileX(_ key: Int) -> Int { key >> 32 }
@inline(__always) func tileY(_ key: Int) -> Int { Int(Int32(truncatingIfNeeded: key)) }

/// A tile's pixels, read from its PNG the first time they are wanted; its PNG, made the first time it is.
final class Tile {
    private var pixels: [UInt32]?
    private var encoded: Data?
    private let lock = NSLock()

    init(_ px: [UInt32]) { pixels = px }
    init(png: Data) { encoded = png }

    var px: [UInt32] {
        lock.lock(); defer { lock.unlock() }
        if let p = pixels { return p }
        var out = [UInt32](repeating: 0, count: TILE_PX)
        if let data = encoded, let d = try? Png.decode(data) {
            if d.w == TILE && d.h == TILE { out = d.px } else {
                for y in 0..<min(TILE, d.h) { for x in 0..<min(TILE, d.w) { out[y * TILE + x] = d.px[y * d.w + x] } }
            }
        }
        pixels = out
        return out
    }

    var png: Data {
        lock.lock()
        if let e = encoded { lock.unlock(); return e }
        let p = pixels ?? []
        lock.unlock()
        let e = Png.encode(p, TILE, TILE)
        lock.lock(); encoded = e; lock.unlock()
        return e
    }

    /// Bytes this tile holds in memory.
    var weight: Int { lock.lock(); defer { lock.unlock() }; return pixels == nil ? 0 : TILE_PX * 4 }
}

/// How a layer is put on what is under it. The names are those of the file; `psd` is Photoshop's key.
enum Blend: String, CaseIterable {
    case normal, multiply, screen, overlay, darken, lighten, dodge, burn, add, soft, hard, difference

    var psd: String {
        switch self {
        case .normal: return "norm"; case .multiply: return "mul "; case .screen: return "scrn"; case .overlay: return "over"
        case .darken: return "dark"; case .lighten: return "lite"; case .dodge: return "div "; case .burn: return "idiv"
        case .add: return "lddg"; case .soft: return "sLit"; case .hard: return "hLit"; case .difference: return "diff"
        }
    }

    var label: String {
        switch self {
        case .normal: return "正常"; case .multiply: return "正片叠底"; case .screen: return "滤色"; case .overlay: return "叠加"
        case .darken: return "变暗"; case .lighten: return "变亮"; case .dodge: return "颜色减淡"; case .burn: return "颜色加深"
        case .add: return "线性减淡（添加）"; case .soft: return "柔光"; case .hard: return "强光"; case .difference: return "差值"
        }
    }

    static func of(_ key: String?) -> Blend { Blend(rawValue: key ?? "") ?? .normal }
}

/// One layer, as it is at one moment. Changing anything makes a new version (`with`) with an id of
/// its own; `lid` stays the same for the layer's whole life.
final class Layer {
    let lid: String
    let name: String
    let opacity: Double
    let blend: Blend
    let visible: Bool
    let locked: Bool
    let alphaLock: Bool
    let clip: Bool
    let z: Double
    let tiles: [Int: Tile]
    let id: String

    init(lid: String = shortID(), name: String, opacity: Double = 1, blend: Blend = .normal, visible: Bool = true, locked: Bool = false,
         alphaLock: Bool = false, clip: Bool = false, z: Double = 0, tiles: [Int: Tile] = [:], id: String = shortID()) {
        self.lid = lid; self.name = name; self.opacity = opacity; self.blend = blend; self.visible = visible; self.locked = locked
        self.alphaLock = alphaLock; self.clip = clip; self.z = z; self.tiles = tiles; self.id = id
    }

    func with(name: String? = nil, opacity: Double? = nil, blend: Blend? = nil, visible: Bool? = nil, locked: Bool? = nil,
              alphaLock: Bool? = nil, clip: Bool? = nil, z: Double? = nil, tiles: [Int: Tile]? = nil) -> Layer {
        Layer(lid: lid, name: name ?? self.name, opacity: opacity ?? self.opacity, blend: blend ?? self.blend, visible: visible ?? self.visible,
              locked: locked ?? self.locked, alphaLock: alphaLock ?? self.alphaLock, clip: clip ?? self.clip, z: z ?? self.z, tiles: tiles ?? self.tiles)
    }

    /// A new layer with the same pixels and settings (a duplicate is a layer of its own).
    func copy(name: String, z: Double) -> Layer {
        Layer(name: name, opacity: opacity, blend: blend, visible: visible, locked: false, alphaLock: alphaLock, clip: clip, z: z, tiles: tiles)
    }

    func pixel(_ x: Int, _ y: Int) -> UInt32 {
        if x < 0 || y < 0 { return 0 }
        guard let t = tiles[tileKey(x / TILE, y / TILE)] else { return 0 }
        return t.px[(y % TILE) * TILE + x % TILE]
    }
}

/// A short random id, as layers and references carry.
func shortID() -> String {
    let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    return String((0..<10).map { _ in chars[Int.random(in: 0..<chars.count)] })
}

/// A layer being painted on: tiles are copied when first written, the rest shared.
final class Surface {
    let w: Int, h: Int
    private var tiles: [Int: Tile]
    private(set) var own: [Int: [UInt32]] = [:]
    private var dirty = Set<Int>()

    init(_ w: Int, _ h: Int, _ base: [Int: Tile]) { self.w = w; self.h = h; tiles = base }

    var tilesX: Int { (w + TILE - 1) / TILE }
    var tilesY: Int { (h + TILE - 1) / TILE }

    /// Pixels of a tile for reading; nil where the layer is empty.
    func read(_ key: Int) -> [UInt32]? { own[key] ?? tiles[key]?.px }

    /// Change a tile's pixels in place (made if it was empty).
    @inline(__always) func write(_ key: Int, _ body: (inout [UInt32]) -> Void) {
        dirty.insert(key)
        if own[key] == nil { own[key] = tiles[key]?.px ?? [UInt32](repeating: 0, count: TILE_PX) }
        body(&own[key]!)
    }

    func get(_ x: Int, _ y: Int) -> UInt32 {
        if x < 0 || y < 0 || x >= w || y >= h { return 0 }
        guard let t = read(tileKey(x / TILE, y / TILE)) else { return 0 }
        return t[(y % TILE) * TILE + x % TILE]
    }

    func set(_ x: Int, _ y: Int, _ c: UInt32) {
        if x < 0 || y < 0 || x >= w || y >= h { return }
        write(tileKey(x / TILE, y / TILE)) { $0[(y % TILE) * TILE + x % TILE] = c }
    }

    var changed: Bool { !own.isEmpty }
    func touched() -> Set<Int> { Set(own.keys) }

    func takeDirty() -> Set<Int> { defer { dirty.removeAll() }; return dirty }

    /// Put the tiles back as they were in `base` (a stroke undone while being drawn).
    func reset(_ base: [Int: Tile]) {
        dirty.formUnion(own.keys)
        own.removeAll()
        tiles = base
    }

    /// The tiles as they are now: those written become new tiles; empty ones are left out.
    func commit() -> [Int: Tile] {
        var out = tiles
        for (k, px) in own {
            if px.allSatisfy({ $0 == 0 }) { out.removeValue(forKey: k) } else { out[k] = Tile(px) }
        }
        return out
    }
}

// MARK: - compositing

/// The paper under every layer, premultiplied; 0 for a transparent canvas.
func paperColor(_ bg: [Double], _ transparent: Bool) -> UInt32 {
    if transparent { return 0 }
    func c(_ v: Double) -> UInt32 { UInt32(min(1, max(0, v)) * 255 + 0.5) }
    return 255 << 24 | c(bg[0]) << 16 | c(bg[1]) << 8 | c(bg[2])
}

/// a × b / 255, rounded.
@inline(__always) func mul(_ a: Int, _ b: Int) -> Int {
    let t = a * b + 128
    return (t + (t >> 8)) >> 8
}

/// A premultiplied pixel scaled by k/256.
@inline(__always) func scale(_ c: UInt32, _ k: Int) -> UInt32 {
    if k >= 256 { return c }
    if k <= 0 { return 0 }
    let k = UInt32(k)
    return ((c >> 24) * k >> 8) << 24 | (((c >> 16) & 255) * k >> 8) << 16 | (((c >> 8) & 255) * k >> 8) << 8 | ((c & 255) * k >> 8)
}

/// A pixel's alpha scaled by m/255 (all channels, as it is premultiplied).
@inline(__always) func withAlpha(_ c: UInt32, _ m: Int) -> UInt32 { m >= 255 ? c : (m <= 0 ? 0 : scale(c, m + (m >> 7))) }

/// Put `src` (premultiplied ARGB, the layer's opacity `op` in 0..256 still to be applied) over `dst`.
@inline(__always) func blendPixel(_ dst: UInt32, _ src0: UInt32, _ op: Int, _ mode: Blend) -> UInt32 {
    var src = src0
    if op < 256 { src = scale(src, op) }
    let sa = Int(src >> 24)
    if sa == 0 { return dst }
    let da = Int(dst >> 24)
    if mode == .normal || da == 0 {
        if sa == 255 { return src }
        let k = 255 - sa
        let a = sa + mul(da, k)
        let r = Int((src >> 16) & 255) + mul(Int((dst >> 16) & 255), k)
        let g = Int((src >> 8) & 255) + mul(Int((dst >> 8) & 255), k)
        let b = Int(src & 255) + mul(Int(dst & 255), k)
        return UInt32(a) << 24 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }
    // The W3C formula: Cs(1 - ab) + Cb(1 - as) + as·ab·B(Cb/ab, Cs/as), all premultiplied.
    let ao = sa + da - mul(sa, da)
    var out = UInt32(ao) << 24
    for shift: UInt32 in [16, 8, 0] {
        let cs = Int((src >> shift) & 255)
        let cb = Int((dst >> shift) & 255)
        let b = mix(mode, unpremul(cb, da), unpremul(cs, sa))
        let v = mul(cs, 255 - da) + mul(cb, 255 - sa) + mul(mul(sa, da), b)
        out |= UInt32(min(255, max(0, v))) << shift
    }
    return out
}

/// The blend function on straight channels 0..255.
private func mix(_ mode: Blend, _ b: Int, _ s: Int) -> Int {
    switch mode {
    case .normal: return s
    case .multiply: return mul(b, s)
    case .screen: return b + s - mul(b, s)
    case .overlay: return b < 128 ? mul(2 * b, s) : 255 - mul(2 * (255 - b), 255 - s)
    case .darken: return min(b, s)
    case .lighten: return max(b, s)
    case .dodge: return b == 0 ? 0 : (s >= 255 ? 255 : min(255, b * 255 / (255 - s)))
    case .burn: return b >= 255 ? 255 : (s <= 0 ? 0 : 255 - min(255, (255 - b) * 255 / s))
    case .add: return min(255, b + s)
    case .hard: return s < 128 ? mul(2 * s, b) : 255 - mul(2 * (255 - s), 255 - b)
    case .soft:
        let cb = Double(b) / 255, cs = Double(s) / 255
        let d = cb <= 0.25 ? ((16 * cb - 12) * cb + 4) * cb : cb.squareRoot()
        let r = cs <= 0.5 ? cb - (1 - 2 * cs) * cb * (1 - cb) : cb + (2 * cs - 1) * (d - cb)
        return Int(r * 255 + 0.5)
    case .difference: return abs(b - s)
    }
}

/// Composite one tile of the layers (bottom first) onto `out`, which holds what is under them.
/// `live` gives the pixels of a layer being painted on in place of its own tiles (by layer index).
/// Hidden layers are skipped; a clipping layer shows only where the layer it clips to (the nearest
/// one under it that does not clip) has paint.
func compositeTile(_ layers: [Layer], _ key: Int, _ out: inout [UInt32], from: Int = 0, to: Int? = nil,
                   live: [Int: [UInt32]?] = [:], base: [UInt32]? = nil) {
    let to = to ?? layers.count
    var clipBase: [UInt32]? = base
    var clipBaseShown = true
    if from > 0 && from < layers.count && layers[from].clip {
        var b = from - 1
        while b > 0 && layers[b].clip { b -= 1 }
        clipBase = live.keys.contains(b) ? live[b]! : layers[b].tiles[key]?.px
        clipBaseShown = layers[b].visible
    }
    guard from < to else { return }
    for i in from..<to {
        let layer = layers[i]
        let px = live.keys.contains(i) ? live[i]! : layer.tiles[key]?.px
        if !layer.clip { clipBase = px; clipBaseShown = layer.visible }
        guard layer.visible, let src = px else { continue }
        if layer.clip && (!clipBaseShown || clipBase == nil) { continue }
        let op = Int(min(1, max(0, layer.opacity)) * 256 + 0.5)
        if op <= 0 { continue }
        let mask = layer.clip ? clipBase : nil
        let mode = layer.blend
        src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                if let m = mask {
                    m.withUnsafeBufferPointer { mk in
                        for p in 0..<TILE_PX {
                            var c = s[p]
                            if c == 0 { continue }
                            c = withAlpha(c, Int(mk[p] >> 24))
                            if c == 0 { continue }
                            o[p] = blendPixel(o[p], c, op, mode)
                        }
                    }
                } else {
                    for p in 0..<TILE_PX {
                        let c = s[p]
                        if c == 0 { continue }
                        o[p] = blendPixel(o[p], c, op, mode)
                    }
                }
            }
        }
    }
}

/// The whole picture as premultiplied ARGB, `w` × `h`, with its paper (0 alpha if transparent).
func flatten(_ layers: [Layer], _ w: Int, _ h: Int, _ paper: UInt32, _ texture: PaperTexture? = nil) -> [UInt32] {
    var out = [UInt32](repeating: 0, count: w * h)
    var tile = [UInt32](repeating: 0, count: TILE_PX)
    for ty in 0..<((h + TILE - 1) / TILE) {
        for tx in 0..<((w + TILE - 1) / TILE) {
            fillPaper(&tile, tx, ty, paper, texture)
            compositeTile(layers, tileKey(tx, ty), &tile)
            let n = min(TILE, w - tx * TILE)
            for y in 0..<TILE {
                let py = ty * TILE + y
                if py >= h { break }
                out.replaceSubrange((py * w + tx * TILE)..<(py * w + tx * TILE + n), with: tile[(y * TILE)..<(y * TILE + n)])
            }
        }
    }
    return out
}

/// A tile of plain paper, with its texture.
func fillPaper(_ tile: inout [UInt32], _ tx: Int, _ ty: Int, _ paper: UInt32, _ texture: PaperTexture?) {
    guard let t = texture, paper != 0 else {
        for i in 0..<TILE_PX { tile[i] = paper }
        return
    }
    for y in 0..<TILE { for x in 0..<TILE { tile[y * TILE + x] = t.apply(paper, tx * TILE + x, ty * TILE + y) } }
}

/// A scaled-down copy of the picture, at most `side` pixels on its longer side (box filtered).
func thumbnail(_ layers: [Layer], _ w: Int, _ h: Int, _ paper: UInt32, _ side: Int, _ texture: PaperTexture? = nil) -> ([UInt32], Int, Int) {
    shrink(flatten(layers, w, h, paper, texture), w, h, side)
}

func shrink(_ full: [UInt32], _ w: Int, _ h: Int, _ side: Int) -> ([UInt32], Int, Int) {
    let s = max(1.0, Double(max(w, h)) / Double(side))
    let ow = max(1, Int(Double(w) / s)), oh = max(1, Int(Double(h) / s))
    var out = [UInt32](repeating: 0, count: ow * oh)
    for oy in 0..<oh {
        for ox in 0..<ow {
            let x0 = Int(Double(ox) * s), x1 = max(x0 + 1, min(w, Int(Double(ox + 1) * s)))
            let y0 = Int(Double(oy) * s), y1 = max(y0 + 1, min(h, Int(Double(oy + 1) * s)))
            var a = 0, r = 0, g = 0, b = 0, n = 0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let c = full[y * w + x]
                    a += Int(c >> 24); r += Int((c >> 16) & 255); g += Int((c >> 8) & 255); b += Int(c & 255); n += 1
                }
            }
            out[oy * ow + ox] = UInt32(a / n) << 24 | UInt32(r / n) << 16 | UInt32(g / n) << 8 | UInt32(b / n)
        }
    }
    return (out, ow, oh)
}

/// Paper with a grain: the paper's colour darkened a little by a fixed noise.
final class PaperTexture {
    let kind: String
    private let strength: Double

    init(_ kind: String) {
        self.kind = kind
        switch kind { case "sketch": strength = 0.10; case "watercolor": strength = 0.16; case "canvas": strength = 0.14; default: strength = 0 }
    }

    func apply(_ paper: UInt32, _ x: Int, _ y: Int) -> UInt32 {
        let k = min(255, max(0, 255 - Int(value(x, y) * strength * 255)))
        return (paper >> 24) << 24 | UInt32(mul(Int((paper >> 16) & 255), k)) << 16 | UInt32(mul(Int((paper >> 8) & 255), k)) << 8 | UInt32(mul(Int(paper & 255), k))
    }

    /// 0..1: how much darker the paper is at (x, y).
    func value(_ x: Int, _ y: Int) -> Double {
        let x = Double(x), y = Double(y)
        switch kind {
        case "canvas":
            // A weave: threads across and down.
            let a = (sin(x * 0.9) * 0.5 + 0.5) * (sin(y * 0.9 + sin(x * 0.11)) * 0.5 + 0.5)
            return 0.6 * a + 0.4 * Noise.value(x / 3, y / 3)
        case "watercolor": return 0.55 * Noise.fbm(x / 22, y / 22) + 0.45 * Noise.value(x / 2, y / 2)
        default: return Noise.value(x / 1.6, y / 1.6)
        }
    }

    static let kinds: [(String, String)] = [("blank", "无纹理"), ("sketch", "素描纸"), ("watercolor", "水彩纸"), ("canvas", "画布")]
    static func of(_ paper: String) -> PaperTexture? { ["sketch", "watercolor", "canvas"].contains(paper) ? PaperTexture(paper) : nil }
}

/// Value noise: the same everywhere (and on every device), for paper grain and brush texture.
enum Noise {
    @inline(__always) private static func hash(_ x: Int, _ y: Int) -> Double {
        let xi = UInt32(truncatingIfNeeded: x), yi = UInt32(truncatingIfNeeded: y)
        var h = xi &* 374761393 &+ yi &* 668265263
        h = (h ^ (h >> 13)) &* 1274126177
        h = h ^ (h >> 16)
        return Double(h & 0xffff) / 65535
    }

    static func value(_ x: Double, _ y: Double) -> Double {
        let xf = x.rounded(.down), yf = y.rounded(.down)
        let xi = Int(xf), yi = Int(yf)
        let fx = x - xf, fy = y - yf
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let a = hash(xi, yi), b = hash(xi + 1, yi), c = hash(xi, yi + 1), d = hash(xi + 1, yi + 1)
        return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
    }

    static func fbm(_ x: Double, _ y: Double) -> Double { 0.5 * value(x, y) + 0.3 * value(x * 2.1, y * 2.1) + 0.2 * value(x * 4.3, y * 4.3) }
}

/// A straight-alpha colour as premultiplied ARGB.
func argb(_ r: Int, _ g: Int, _ b: Int, _ a: Int = 255) -> UInt32 {
    UInt32(a) << 24 | UInt32(premul(r, a)) << 16 | UInt32(premul(g, a)) << 8 | UInt32(premul(b, a))
}

/// A premultiplied pixel as straight 0..1 r, g, b (black where it is empty).
func straight(_ c: UInt32) -> [Double] {
    let a = Int(c >> 24)
    if a == 0 { return [0, 0, 0] }
    return [Double(unpremul(Int((c >> 16) & 255), a)) / 255, Double(unpremul(Int((c >> 8) & 255), a)) / 255, Double(unpremul(Int(c & 255), a)) / 255]
}
