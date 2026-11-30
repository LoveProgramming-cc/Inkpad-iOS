import UIKit

/// The canvas of a painting: shows its layers (as 256-pixel tiles, each a layer of its own), and takes
/// the pen and the fingers (K:paint/PaintView.kt).
///
/// The pen paints with the tool chosen. Fingers move, zoom and turn the canvas; two fingers tapped
/// undo, three redo, four show or hide the bars; a finger held still picks a colour.
final class PaintView: UIView, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    unowned let ui: PaintUi
    private(set) var doc: PaintDocument

    // MARK: the view's transform: canvas pixels to view points
    private(set) var zoom = 1.0
    private(set) var angle = 0.0
    private(set) var flipped = false
    private var tx = 0.0, ty = 0.0
    private var matrix = CGAffineTransform.identity
    private var inverse = CGAffineTransform.identity
    private var lastSize = CGSize.zero

    // MARK: what is shown
    private let shadowLayer = CALayer()
    private let checkerLayer = CALayer()
    private let canvasLayer = CALayer()
    private let clipLayer = CALayer()      // over the tiles, clipped to the canvas: the lifted piece, the selection
    private let liftedView = CALayer()
    private let tintLayer = CALayer()
    private let antsWhite = CAShapeLayer(), antsDark = CAShapeLayer()
    private let overlay = PaintOverlay()
    private var tileLayers: [Int: CALayer] = [:]
    private var dirty: Set<Int> = []
    private var below: [Int: [UInt32]] = [:]   // paper and the layers under the one being painted
    private var belowFor = -1
    /// Layers shown in place of the document's (a filter or a transform being tried).
    private var override: (Int, [Int: Tile])?
    private var link: CADisplayLink?

    // MARK: painting
    private var surface: Surface?
    private var surfaceLayer = -1
    private var painter: Painter?
    private var liquify: Liquify?
    private var snap: ((Double, Double) -> [Double])?
    private var raw: [Sample] = []     // the stroke as drawn, for quick shape
    private var shaped = false
    private var lastMoveAt = CGPoint.zero
    private var holdTimer: Timer?
    private var penTouch: UITouch?
    private var penUsed = 0.0
    private var penErasing = false
    private static var penForce: Bool?
    private var forceFirst = 0.0, forceSame = 0
    private var penByFinger = false
    fileprivate var path: [[Double]] = []   // lasso fill, selections
    // The stroke being painted, as it will be kept for the stroke eraser.
    private var recSamples: [Sample] = []
    private var recBrush: Brush?
    private var recBefore: [Int: Tile]?
    // The stroke eraser at work.
    private var strokeErasing = false
    private var strokeErased = false
    private var lastErase: [Double]?
    private var dragStart: [Double]?
    var jobs = 0

    // MARK: transforming
    private var lifted: Lifted?
    private var liftedIndex = -1
    /// Where the lifted box's corners are now (x, y pairs), and where they were when this transform began.
    private(set) var corners: [Double]?
    private var startCorners: [Double]?
    private var again: Moved?
    private var moves: [Moved] = []
    private var grab = -1          // 0..3 a corner, 4 inside, 5 the turning handle
    private var grabFrom: [Double]?
    private var cornersFrom: [Double]?

    // MARK: fingers
    private var fingers: [(touch: UITouch, at: CGPoint)] = []
    private var gZoom = 1.0, gAngle = 0.0, gSpan = 0.0, gTurn = 0.0
    private var gAnchor: [Double]?
    private var tapMax = 0, tapStart = 0.0, tapTravel = 0.0
    private var tapFrom = CGPoint.zero
    fileprivate var picking = false
    fileprivate var pickAt: [Double]?
    private var pickTimer: Timer?
    private var guideGrab = -1
    fileprivate var hover: [Double]?

    // MARK: the selection as shown
    private var selFor: PaintSelection?
    private var selLoops: [[CGPoint]] = []
    private var selBounds: CGRect?

    private var unlisten: (() -> Void)?
    private var toolBefore = "paint"

    init(ui: PaintUi) {
        self.ui = ui
        doc = ui.doc
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 30 / 255, green: 30 / 255, blue: 33 / 255, alpha: 1) : UIColor(red: 222 / 255, green: 222 / 255, blue: 224 / 255, alpha: 1) }
        for l in [shadowLayer, checkerLayer, canvasLayer, clipLayer] { l.anchorPoint = .zero; layer.addSublayer(l) }
        shadowLayer.backgroundColor = UIColor(white: 0, alpha: 0.16).cgColor
        checkerLayer.backgroundColor = UIColor(patternImage: PaintView.checker).cgColor
        clipLayer.masksToBounds = true
        for l in [liftedView, tintLayer] { l.anchorPoint = .zero; clipLayer.addSublayer(l) }
        tintLayer.opacity = 0.4
        tintLayer.magnificationFilter = .linear
        for (s, c) in [(antsWhite, UIColor.white), (antsDark, UIColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1))] {
            s.fillColor = nil
            s.strokeColor = c.cgColor
            s.lineWidth = 1.2
            layer.addSublayer(s)
        }
        antsDark.lineDashPattern = [6, 6]
        overlay.paint = self
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = .clear
        overlay.contentMode = .redraw
        addSubview(overlay)
        let h = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        addGestureRecognizer(h)
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        scroll.delegate = self
        addGestureRecognizer(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.allowedTouchTypes = []
        pinch.delegate = self
        addGestureRecognizer(pinch)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        listen()
        markAll()
        warm(doc)
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let checker: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { c in
        UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        UIColor(white: 0.84, alpha: 1).setFill()
        c.fill(CGRect(x: 0, y: 0, width: 8, height: 8)); c.fill(CGRect(x: 8, y: 8, width: 8, height: 8))
    }

    /// Decode a painting's tiles off the main thread, so that it comes up at once instead of tile by tile.
    private func warm(_ d: PaintDocument) {
        let tiles = d.layers.flatMap { Array($0.tiles.values) }
        if tiles.isEmpty { return }
        DispatchQueue.global(qos: .userInitiated).async { DispatchQueue.concurrentPerform(iterations: tiles.count) { _ = tiles[$0].px } }
    }

    private func listen() {
        unlisten?()
        unlisten = doc.listen { [weak self] e in
            DispatchQueue.main.async { self?.changed(e) }
        }
    }

    private func changed(_ e: PaintEvent) {
        switch e {
        case .tiles(let keys):
            if let keys { dirty.formUnion(keys) } else { markAll() }
            below = [:]
            followMoves()
        case .layers, .canvas:
            markAll()
            below = [:]
            followMoves()
            place()
        default: return
        }
        animate()
    }

    func setDocument(_ d: PaintDocument) {
        cancelStroke()
        endTransform()
        doc = d
        strokeLogs = [:]
        moves = []
        override = nil
        ui.selection = nil
        listen()
        markAll()
        place()
        warm(d)
        animate()
    }

    func release() {
        unlisten?()
        unlisten = nil
        holdTimer?.invalidate()
        pickTimer?.invalidate()
        link?.invalidate()
        link = nil
        strokeLogs = [:]
        moves = []
    }

    var busy: Bool { surface != nil || lifted != nil || jobs > 0 }

    private var cols: Int { (doc.w + TILE - 1) / TILE }
    private var rows: Int { (doc.h + TILE - 1) / TILE }

    private func markAll() {
        for y in 0..<rows { for x in 0..<cols { dirty.insert(tileKey(x, y)) } }
        // Tiles past a canvas made smaller are let go.
        for (k, l) in tileLayers where tileX(k) >= cols || tileY(k) >= rows {
            l.removeFromSuperlayer()
            tileLayers[k] = nil
            dirty.remove(k)
        }
        animate()
    }

    // MARK: - the view transform

    private func quietly(_ fn: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fn()
        CATransaction.commit()
    }

    /// Lay everything out for the transform as it is now.
    private func place() {
        var m = CGAffineTransform.identity
        if flipped { m = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: CGFloat(doc.w), ty: 0) }
        m = m.concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
            .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))
        matrix = m
        inverse = m.inverted()
        quietly {
            let size = CGRect(x: 0, y: 0, width: doc.w, height: doc.h)
            canvasLayer.bounds = size
            clipLayer.bounds = size
            for l in [canvasLayer, clipLayer] { l.position = .zero; l.setAffineTransform(m) }
            shadowLayer.bounds = size
            shadowLayer.position = .zero
            shadowLayer.setAffineTransform(m.concatenating(CGAffineTransform(translationX: 2, y: 3)))
            checkerLayer.isHidden = !doc.transparent
            // The checks keep their size at any zoom.
            checkerLayer.bounds = CGRect(x: 0, y: 0, width: CGFloat(doc.w) * zoom, height: CGFloat(doc.h) * zoom)
            checkerLayer.position = .zero
            checkerLayer.setAffineTransform(CGAffineTransform(scaleX: 1 / zoom, y: 1 / zoom).concatenating(m))
            let over = min(2, 0.75 / zoom), near = zoom >= 2
            for (k, l) in tileLayers { frame(l, k, over, near) }
            placeLifted()
            placeAnts()
        }
        overlay.setNeedsDisplay()
    }

    private func frame(_ l: CALayer, _ k: Int, _ over: Double, _ near: Bool) {
        // Each tile a little over its right and bottom neighbours, so that no seam shows between them;
        // those at the edge are cut where the canvas ends.
        let x = tileX(k) * TILE, y = tileY(k) * TILE
        let w = min(TILE, doc.w - x), h = min(TILE, doc.h - y)
        l.contentsRect = CGRect(x: 0, y: 0, width: Double(w) / Double(TILE), height: Double(h) / Double(TILE))
        l.frame = CGRect(x: Double(x), y: Double(y), width: Double(w) + (x + w < doc.w ? over : 0), height: Double(h) + (y + h < doc.h ? over : 0))
        l.magnificationFilter = near ? .nearest : .linear
        l.minificationFilter = .linear
        // Later tiles over earlier ones.
        l.zPosition = CGFloat(tileY(k) * 64 + tileX(k)) * 0.0001
    }

    func fit() {
        guard bounds.width > 0 else { return }
        // Clear of the bars floating at the top of the canvas (the header is above it).
        let top = 64.0, bottom = 24.0, side = bounds.width < 500 ? 12.0 : 24.0
        zoom = min((bounds.width - 2 * side) / Double(doc.w), (bounds.height - top - bottom) / Double(doc.h))
        angle = 0
        tx = (bounds.width - Double(doc.w) * zoom) / 2
        ty = top + (bounds.height - top - bottom - Double(doc.h) * zoom) / 2
        place()
    }

    private func keeping(_ at: CGPoint, _ fn: () -> Void) {
        let c = toCanvas(at.x, at.y)
        fn()
        place()
        let v = toView(c[0], c[1])
        tx += at.x - v[0]; ty += at.y - v[1]
        place()
    }

    private var middle: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    /// Flipped about the middle of the screen, so the picture stays where it is.
    func flip() { keeping(middle) { flipped.toggle() } }
    func actualSize() { keeping(middle) { zoom = 1 / Double(traitCollection.displayScale) } }
    func zoomBy(_ k: Double) { keeping(middle) { zoom = min(32, max(0.02, zoom * k)) } }

    func toCanvas(_ x: Double, _ y: Double) -> [Double] { let p = CGPoint(x: x, y: y).applying(inverse); return [p.x, p.y] }
    func toView(_ x: Double, _ y: Double) -> [Double] { let p = CGPoint(x: x, y: y).applying(matrix); return [p.x, p.y] }

    override func layoutSubviews() {
        super.layoutSubviews()
        overlay.frame = bounds
        let was = lastSize
        guard was != bounds.size, bounds.width > 0 else { return }
        lastSize = bounds.size
        if was == .zero { fit() } else {
            tx += (bounds.width - was.width) / 2; ty += (bounds.height - was.height) / 2
            place()
        }
        animate()
    }

    func redraw() {
        if lifted != nil { quietly { placeLifted(); placeAnts() } }
        overlay.setNeedsDisplay()
    }

    // MARK: - compositing

    private func layersShown() -> [Layer] {
        guard let o = override else { return doc.layers }
        return doc.layers.enumerated().map { $0.offset == o.0 ? $0.element.with(tiles: o.1) : $0.element }
    }

    /// One tile of the picture as it is to be shown now.
    private func compose(_ key: Int, _ layers: [Layer]) -> [UInt32] {
        var out: [UInt32]
        let paper = doc.paperPixel, tex = doc.texture
        if let s = surface, layers.indices.contains(surfaceLayer) {
            if belowFor != surfaceLayer { below = [:]; belowFor = surfaceLayer }
            if let b = below[key] { out = b } else {
                out = [UInt32](repeating: 0, count: TILE_PX)
                fillPaper(&out, tileX(key), tileY(key), paper, tex)
                compositeTile(layers, key, &out, from: 0, to: surfaceLayer)
                below[key] = out
            }
            compositeTile(layers, key, &out, from: surfaceLayer, to: layers.count, live: [surfaceLayer: s.read(key)])
        } else {
            out = [UInt32](repeating: 0, count: TILE_PX)
            fillPaper(&out, tileX(key), tileY(key), paper, tex)
            compositeTile(layers, key, &out)
        }
        return out
    }

    private func upload(_ key: Int, _ px: [UInt32]) {
        let l: CALayer
        if let have = tileLayers[key] { l = have } else {
            l = CALayer()
            tileLayers[key] = l
            canvasLayer.addSublayer(l)
            frame(l, key, min(2, 0.75 / zoom), zoom >= 2)
        }
        l.contents = cgImage(px, TILE, TILE)
    }

    /// Bring dirty tiles up to date, those on screen first, for at most `budget` seconds.
    private func refresh(_ budget: Double) {
        if dirty.isEmpty { return }
        let start = CACurrentMediaTime()
        let seen = visibleTiles(), layers = layersShown()
        quietly {
            let order: [Int] = Array(dirty.intersection(seen)) + Array(dirty.subtracting(seen))
            for k in order {
                if !seen.contains(k), tileLayers[k] != nil, CACurrentMediaTime() - start > budget / 2 { continue }
                dirty.remove(k)
                upload(k, compose(k, layers))
                if CACurrentMediaTime() - start > budget { break }
            }
        }
    }

    private func visibleTiles() -> Set<Int> {
        let pts = [toCanvas(0, 0), toCanvas(bounds.width, 0), toCanvas(0, bounds.height), toCanvas(bounds.width, bounds.height)]
        let xs = pts.map { $0[0] }, ys = pts.map { $0[1] }
        let x0 = max(0, Int(max(0, xs.min()!)) / TILE), x1 = min(cols - 1, Int(max(-1, min(1e6, xs.max()!))) / TILE)
        let y0 = max(0, Int(max(0, ys.min()!)) / TILE), y1 = min(rows - 1, Int(max(-1, min(1e6, ys.max()!))) / TILE)
        var out: Set<Int> = []
        if x0 <= x1, y0 <= y1 { for y in y0...y1 { for x in x0...x1 { out.insert(tileKey(x, y)) } } }
        return out
    }

    private func animate() {
        guard link == nil, unlisten != nil else { link?.isPaused = false; return }
        let l = CADisplayLink(target: Pulse(self), selector: #selector(Pulse.tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private final class Pulse: NSObject {
        weak var v: PaintView?
        init(_ v: PaintView) { self.v = v }
        @MainActor @objc func tick(_ l: CADisplayLink) { if let v { v.tick() } else { l.invalidate() } }
    }

    private func tick() {
        refresh(surface != nil ? 0.010 : 0.014)
        if dirty.isEmpty { link?.isPaused = true }
    }

    // MARK: - the selection

    func selectionChanged() {
        let sel = ui.selection
        guard selFor !== sel else { return }
        selFor = sel
        quietly {
            tintLayer.contents = nil
            selLoops = []
            selBounds = nil
            placeAnts()
        }
        guard let sel else { return }
        // Its tint and outline are worked out off the main thread; it shows when they are done.
        let dw = doc.w, dh = doc.h
        DispatchQueue.global(qos: .userInitiated).async {
            let sc = max(dw, dh) <= 4096 ? 2 : 4
            let w = (dw + sc - 1) / sc, h = (dh + sc - 1) / sc
            var px = [UInt32](repeating: 0, count: w * h)
            var inside = [Bool](repeating: false, count: w * h)
            var bx0 = w, by0 = h, bx1 = -1, by1 = -1
            for y in 0..<h {
                for x in 0..<w {
                    let v = sel.value(min(dw - 1, x * sc + sc / 2), min(dh - 1, y * sc + sc / 2))
                    if v == 0 { continue }
                    let a = v * 150 / 255
                    px[y * w + x] = UInt32(a) << 24 | UInt32(53 * a / 255) << 16 | UInt32(132 * a / 255) << 8 | UInt32(228 * a / 255)
                    if v >= 128 {
                        inside[y * w + x] = true
                        bx0 = min(bx0, x); bx1 = max(bx1, x); by0 = min(by0, y); by1 = max(by1, y)
                    }
                }
            }
            let image = cgImage(px, w, h)
            let loops = PaintView.outline(inside, w, h, Double(sc))
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selFor === sel else { return }
                self.quietly {
                    self.tintLayer.contents = image
                    self.tintLayer.bounds = CGRect(x: 0, y: 0, width: w * sc, height: h * sc)
                    self.selLoops = loops
                    self.selBounds = bx1 < 0 ? nil : CGRect(x: bx0 * sc, y: by0 * sc, width: (bx1 + 1 - bx0) * sc, height: (by1 + 1 - by0) * sc)
                    self.placeLifted()
                    self.placeAnts()
                }
                // A new selection flashes for a moment, so that it is seen to have been made.
                let flash = CABasicAnimation(keyPath: "opacity")
                flash.fromValue = 1
                flash.toValue = 0.4
                flash.duration = 0.6
                self.tintLayer.add(flash, forKey: "flash")
            }
        }
    }

    /// The edge of a mask as closed outlines (each cell's sides between inside and outside, joined
    /// end to end and straight runs merged), so that dashes run along it unbroken.
    private nonisolated static func outline(_ inside: [Bool], _ w: Int, _ h: Int, _ sc: Double) -> [[CGPoint]] {
        let W = w + 1
        // Out of every corner go at most two edges, clockwise round the inside cells.
        var a = [Int32](repeating: -1, count: W * (h + 1)), b = a
        func edge(_ f: Int, _ t: Int) { if a[f] < 0 { a[f] = Int32(t) } else { b[f] = Int32(t) } }
        for y in 0..<h {
            for x in 0..<w where inside[y * w + x] {
                let c = y * W + x
                if y == 0 || !inside[(y - 1) * w + x] { edge(c, c + 1) }
                if x == w - 1 || !inside[y * w + x + 1] { edge(c + 1, c + W + 1) }
                if y == h - 1 || !inside[(y + 1) * w + x] { edge(c + W + 1, c + W) }
                if x == 0 || !inside[y * w + x - 1] { edge(c + W, c) }
            }
        }
        var out: [[CGPoint]] = []
        func point(_ v: Int) -> CGPoint { CGPoint(x: Double(v % W) * sc, y: Double(v / W) * sc) }
        for start in 0..<a.count {
            while a[start] >= 0 {
                var at = start, dir = 0
                var loop = [point(start)]
                while a[at] >= 0 {
                    let to: Int
                    if b[at] >= 0 { to = Int(b[at]); b[at] = -1 } else { to = Int(a[at]); a[at] = -1 }
                    if to - at != dir, at != start { loop.append(point(at)) }   // a turn
                    dir = to - at
                    at = to
                    if at == start { break }
                }
                out.append(loop)
            }
        }
        return out
    }

    /// Where a transform under way has taken the selection (canvas to canvas), or nil.
    private var selectionMove: Homography? {
        guard let a = startCorners, let b = corners else { return nil }
        return Homography.between(a, b)
    }

    private func transform3D(_ h: Homography) -> CATransform3D {
        var t = CATransform3DIdentity
        t.m11 = h.m[0]; t.m12 = h.m[3]; t.m14 = h.m[6]
        t.m21 = h.m[1]; t.m22 = h.m[4]; t.m24 = h.m[7]
        t.m41 = h.m[2]; t.m42 = h.m[5]
        return t
    }

    private func placeLifted() {
        if let l = lifted, let cs = corners {
            let w = Double(l.bw), h = Double(l.bh)
            liftedView.bounds = CGRect(x: 0, y: 0, width: w, height: h)
            liftedView.position = .zero
            liftedView.transform = transform3D(Homography.between([0, 0, w, 0, w, h, 0, h], cs))
        }
        tintLayer.position = .zero
        tintLayer.transform = selectionMove.map(transform3D) ?? CATransform3DIdentity
    }

    /// The selection's walking edge (marching ants), in view points: the same width at any zoom.
    private func placeAnts() {
        guard ui.selection != nil, !selLoops.isEmpty else {
            antsWhite.path = nil
            antsDark.path = nil
            antsDark.removeAnimation(forKey: "walk")
            if ui.selectionBox != nil { DispatchQueue.main.async { [weak self] in if self?.selLoops.isEmpty != false { self?.ui.selectionBox = nil } } }
            return
        }
        let p = CGMutablePath()
        let move = selectionMove
        for loop in selLoops {
            p.addLines(between: loop.map { q in
                (move.map { CGPoint(x: $0.x(q.x, q.y), y: $0.y(q.x, q.y)) } ?? q).applying(matrix)
            })
            p.closeSubpath()
        }
        antsWhite.path = p
        antsDark.path = p
        if antsDark.animation(forKey: "walk") == nil {
            let walk = CABasicAnimation(keyPath: "lineDashPhase")
            walk.fromValue = 12
            walk.toValue = 0
            walk.duration = 0.72
            walk.repeatCount = .infinity
            walk.isRemovedOnCompletion = false
            antsDark.add(walk, forKey: "walk")
        }
        // Where it is on the screen, for the bar of what can be done with it.
        if let b = selBounds {
            let r = b.applying(matrix)
            let now = ui.selectionBox
            if now == nil || abs(now!.minX - r.minX) > 1 || abs(now!.maxX - r.maxX) > 1 || abs(now!.minY - r.minY) > 1 || abs(now!.maxY - r.maxY) > 1 {
                DispatchQueue.main.async { [weak self] in if self?.ui.selection != nil { self?.ui.selectionBox = r } }
            }
        }
    }

    // MARK: - input

    private func isPen(_ t: UITouch) -> Bool { t.type == .pencil || t.type == .indirectPointer }

    private func pressure(_ t: UITouch) -> Double {
        guard t.type == .pencil, t.maximumPossibleForce > 0 else { return 1 }
        // A pencil without a pressure sensor (the USB-C one) reports the same force all the time.
        let force = Double(t.force)
        if raw.isEmpty { forceFirst = force; forceSame = 0 } else if abs(force - forceFirst) > 0.02 { Self.penForce = true } else { forceSame += 1 }
        if forceSame == 24, Self.penForce == nil { Self.penForce = false }
        if Self.penForce == false { return 0.75 }
        return pow(min(1, max(0, Double(t.force / t.maximumPossibleForce) * 1.6)), ui.pressureCurve)
    }

    private func tilt(_ t: UITouch) -> Double {
        t.type == .pencil ? min(1, max(0, 1 - Double(t.altitudeAngle) / (.pi / 2))) : 0
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: let p = g.location(in: self); hover = penTouch == nil ? toCanvas(p.x, p.y) : nil
        default: hover = nil
        }
        overlay.setNeedsDisplay()
    }

    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        tx += d.x; ty += d.y
        place()
        animate()
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .changed || g.state == .began else { return }
        let k = g.scale
        g.scale = 1
        keeping(g.location(in: self)) { zoom = min(32, max(0.02, zoom * k)) }
        animate()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        switch UIPencilInteraction.preferredTapAction {
        case .ignore: break
        case .showColorPalette, .showInkAttributes: ui.toggle("color")
        default: toggleEraser()
        }
    }

    func toggleEraser() {
        guard penTouch == nil else { return }
        if ui.tool == "erase" { ui.pickTool(toolBefore) } else { toolBefore = ui.tool; ui.pickTool("erase") }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Touching the canvas puts away a panel (not the adjustments: they preview on it).
        if ui.panel != nil, ui.panel != "adjust" { ui.panel = nil }
        let now = CACurrentMediaTime()
        for t in touches {
            let p = t.location(in: self)
            if let pen = penTouch {
                // A second finger down while one finger was working a tool: it was the start of a pinch.
                if penByFinger, !isPen(t) {
                    cancelStroke()
                    grab = -1
                    penTouch = nil
                    dragStart = nil
                    picking = false
                    ui.picking = nil
                    fingers = [(pen, pen.location(in: self)), (t, p)]
                    tapMax = 2; tapStart = now; tapTravel = 1000
                    startGesture()
                    overlay.setNeedsDisplay()
                }
                continue
            }
            let secondary = t.type == .indirectPointer && event?.buttonMask.contains(.secondary) == true
            if isPen(t), !secondary {
                fingers = []
                pickTimer?.invalidate()
                picking = false
                penDown(t, byFinger: false, event)
                continue
            }
            // The pen works the tools and fingers move the canvas, whatever the tool, as in the notebooks;
            // "paint with a finger" gives one finger the tools as well. The colour panel's eyedropper
            // waits for a tap of either.
            if ui.fingerPaint || ui.picking != nil, !secondary, fingers.isEmpty, (event?.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? 1) == 1,
               now - penUsed > 0.4, ui.editingGuide == nil {
                penDown(t, byFinger: true, event)
                continue
            }
            fingerDown(t, p, now)
        }
    }

    private func penDown(_ t: UITouch, byFinger: Bool, _ event: UIEvent?) {
        penTouch = t
        penByFinger = byFinger
        penErasing = false
        hover = nil
        // Only a real pen holds fingers off for a moment after it (a resting hand); a finger painting does not.
        if t.type == .pencil { penUsed = CACurrentMediaTime() }
        let p = t.preciseLocation(in: self)
        if ui.editingGuide != nil, grabGuide(p.x, p.y) { return }
        let c = toCanvas(p.x, p.y)
        begin(c[0], c[1], pressure(t), tilt(t))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pen = penTouch, touches.contains(pen) {
            if pen.type == .pencil { penUsed = CACurrentMediaTime() }
            if guideGrab >= 0 {
                let p = pen.location(in: self)
                moveGuide(p.x, p.y)
            } else {
                for t in event?.coalescedTouches(for: pen) ?? [pen] {
                    let p = t.preciseLocation(in: self)
                    let c = toCanvas(p.x, p.y)
                    move(c[0], c[1], pressure(t), tilt(t))
                }
                flush()
            }
        }
        var moved = false
        for t in touches {
            guard let i = fingers.firstIndex(where: { $0.touch === t }) else { continue }
            let p = t.location(in: self)
            fingers[i].at = p
            tapTravel = max(tapTravel, hypot(p.x - tapFrom.x, p.y - tapFrom.y))
            moved = true
        }
        guard moved, let f = fingers.first?.at else { return }
        if guideGrab >= 0 { moveGuide(f.x, f.y); return }
        if picking {
            pickAt = toCanvas(f.x, f.y)
            overlay.setNeedsDisplay()
            return
        }
        if tapTravel > 10 { pickTimer?.invalidate() }
        if tapTravel > 6 || fingers.count > 1 { gesture() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pen = penTouch, touches.contains(pen) {
            if pen.type == .pencil { penUsed = CACurrentMediaTime() }
            penTouch = nil
            if guideGrab >= 0 { guideGrab = -1 } else {
                // Where the pen was lifted is the stroke's last point. (A pen reports no pressure as it
                // leaves the screen: the stroke keeps the last it had.)
                let p = pen.preciseLocation(in: self)
                let c = toCanvas(p.x, p.y)
                let f = pressure(pen)
                move(c[0], c[1], f > 0.01 ? f : (raw.last?.p ?? 1), tilt(pen))
                end(c[0], c[1])
            }
        }
        fingersUp(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let pen = penTouch, touches.contains(pen) {
            penTouch = nil
            guideGrab = -1
            cancelStroke()
        }
        fingersUp(touches, cancelled: true)
    }

    // MARK: - tools

    private var tool: String { penErasing ? "erase" : ui.picking != nil ? "eyedropper" : ui.tool }

    private func layerOk() -> Bool {
        let l = ui.layer
        if l.locked { ui.app.show(tr("图层已锁定")); return false }
        if !l.visible { ui.app.show(tr("图层已隐藏")); return false }
        return true
    }

    private func begin(_ x: Double, _ y: Double, _ p: Double, _ t: Double) {
        dragStart = [x, y]
        switch tool {
        case "erase": if ui.brushId("erase") == Brush.strokeEraser { beginStrokeErase(x, y) } else { beginBrush(x, y, p, t) }
        case "paint", "smudge", "blur": beginBrush(x, y, p, t)
        case "liquify":
            guard layerOk() else { dragStart = nil; return }
            let idx = ui.layerIndex
            let s = Surface(doc.w, doc.h, doc.layers[idx].tiles)
            surface = s
            surfaceLayer = idx
            below = [:]
            let l = Liquify(s, ui.liquifyMode, ui.liquifySize, ui.liquifyStrength, ui.selection)
            liquify = l
            l.add(x, y, p)
            flush()
        case "lassofill", "select": path = [[x, y]]
        case "transform": grabTransform(x, y)
        case "eyedropper": pickAt = [x, y]; picking = true; overlay.setNeedsDisplay()
        default: break
        }
    }

    private func beginBrush(_ x: Double, _ y: Double, _ p: Double, _ t: Double) {
        guard layerOk() else { dragStart = nil; return }
        let idx = ui.layerIndex
        let l = doc.layers[idx]
        let s = Surface(doc.w, doc.h, l.tiles)
        surface = s
        surfaceLayer = idx
        below = [:]
        let b = ui.brush(tool)
        painter = Painter(s, l.tiles, b, ui.color, ui.symmetryOn ? ui.symmetry : nil, ui.selection, l.alphaLock)
        recSamples = []
        recBrush = b
        recBefore = l.tiles
        snap = ui.rulerOn ? ui.ruler?.snapper([x, y]) : nil
        raw = []
        shaped = false
        lastMoveAt = CGPoint(x: x, y: y)
        move(x, y, p, t)
        flush()
    }

    private func move(_ x0: Double, _ y0: Double, _ p: Double, _ t: Double) {
        var x = x0, y = y0
        if strokeErasing { strokeEraseAt(x, y); return }
        switch tool {
        case "paint", "smudge", "blur", "erase":
            guard let pt = painter, !shaped else { return }
            if let snap { let q = snap(x, y); x = q[0]; y = q[1] }
            let s = Sample(x: x, y: y, p: p, tilt: t)
            raw.append(s)
            recSamples.append(s)
            pt.add(s)
            // Held still at the end: a quick shape, a moment later.
            if ui.quickShape, tool == "paint", hypot(x - lastMoveAt.x, y - lastMoveAt.y) > 3 / zoom {
                lastMoveAt = CGPoint(x: x, y: y)
                holdTimer?.invalidate()
                holdTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.quickShapeNow() }
                }
            }
        case "liquify": liquify?.add(x, y, p)
        case "lassofill": path.append([x, y]); overlay.setNeedsDisplay()
        case "select":
            guard let st = dragStart else { return }
            switch ui.selectMode {
            case "lasso": path.append([x, y])
            case "rect": path = [st, [x, st[1]], [x, y], [st[0], y], st]
            case "ellipse":
                let cx = (st[0] + x) / 2, cy = (st[1] + y) / 2, rx = abs(x - st[0]) / 2, ry = abs(y - st[1]) / 2
                path = (0...64).map { k in let a = 2 * .pi * Double(k) / 64; return [cx + cos(a) * rx, cy + sin(a) * ry] }
            default: break
            }
            overlay.setNeedsDisplay()
        case "transform": dragTransform(x, y)
        case "eyedropper": pickAt = [x, y]; overlay.setNeedsDisplay()
        default: break
        }
    }

    /// Show what was painted since the last frame.
    private func flush() {
        guard let s = surface else { return }
        dirty.formUnion(s.takeDirty())
        animate()
    }

    private func end(_ x: Double, _ y: Double) {
        holdTimer?.invalidate()
        if strokeErasing { strokeErasing = false; dragStart = nil; return }
        switch tool {
        case "paint", "smudge", "blur", "erase":
            painter?.finish()
            commitSurface()
            if tool == "paint" { ui.rememberColor(ui.color) }
        case "liquify": commitSurface()
        case "fill": bucket(x, y)
        case "lassofill":
            let pts = path
            path = []
            let w = doc.w, h = doc.h
            if pts.count > 2 { fillCover { Fill.lasso(w, h, pts) } }
        case "select":
            let pts = path
            path = []
            // A lasso may well end where it began: only a pen that never left the spot has tapped.
            let still = dragStart.map { d in (pts + [[x, y]]).allSatisfy { hypot($0[0] - d[0], $0[1] - d[1]) < 4 / zoom } } ?? false
            if ui.selectMode == "thing" { thing(x, y) }
            else if ui.selectMode == "wand" { wand(x, y) }
            else if still { ui.selection = nil }
            else if pts.count > 2 {
                let made = PaintSelection.polygon(doc.w, doc.h, pts)
                let next = combined(made)
                ui.selection = next.empty ? nil : next
            }
        case "transform": grab = -1
        case "eyedropper":
            picking = false
            let then = ui.picking
            ui.picking = nil
            if let c = pickColor(x, y), c >> 24 > 0 { if let then { then(straight(c)) } else { ui.setColor(straight(c), remember: true) } }
        default: break
        }
        dragStart = nil
        overlay.setNeedsDisplay()
    }

    private func combined(_ made: PaintSelection) -> PaintSelection {
        guard let cur = ui.selection, ui.selectCombine != "replace" else { return made }
        return cur.combine(made, ui.selectCombine)
    }

    private func commitSurface() {
        guard let s = surface else { return }
        let idx = surfaceLayer, brush = recBrush, before = recBefore
        dropSurface()
        if s.changed, doc.layers.indices.contains(idx) {
            let l = doc.layers[idx]
            let touched = Set(s.touched())
            let after = s.commit()
            doc.setLayers(doc.layers.enumerated().map { $0.offset == idx ? l.with(tiles: after) : $0.element }, tiles: touched)
            if let brush, let before, sameTiles(before, l.tiles) {
                record(l.lid, StrokeRec(recSamples, brush, ui.color, ui.symmetryOn ? ui.symmetry : nil, ui.selection, l.alphaLock, before, after))
            }
            captureFrame()
        } else {
            below = [:]
            markAll()
        }
    }

    private func dropSurface() {
        surface = nil
        painter = nil
        liquify = nil
        surfaceLayer = -1
        recBrush = nil
        recBefore = nil
    }

    func finishStroke() {
        holdTimer?.invalidate()
        if surface != nil {
            painter?.finish()
            commitSurface()
        }
        if lifted != nil { applyTransform(wait: true) }   // the painting may be about to close
    }

    private func cancelStroke() {
        holdTimer?.invalidate()
        strokeErasing = false
        path = []
        let had = surface != nil
        dropSurface()
        if had {
            below = [:]
            markAll()
        }
        overlay.setNeedsDisplay()
    }

    /// The pen held still at the end of a stroke: it becomes the shape it was meant to be.
    private func quickShapeNow() {
        guard let pt = painter, !shaped, penTouch != nil, raw.count >= 5, let fit = QuickShape.fit(raw),
              doc.layers.indices.contains(surfaceLayer), let s = surface else { return }
        shaped = true
        let l = doc.layers[surfaceLayer]
        pt.restart()
        var b = pt.brush
        b.stabilizer = 0
        let redo = Painter(s, l.tiles, b, ui.color, ui.symmetryOn ? ui.symmetry : nil, ui.selection, l.alphaLock)
        for q in fit.pts { redo.add(q) }
        redo.finish()
        recSamples = fit.pts
        recBrush = b
        painter = redo
        flush()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let names = ["line": "直线", "circle": "圆", "ellipse": "椭圆", "rectangle": "矩形", "triangle": "三角形"]
        ui.app.show(tr(names[fit.kind] ?? "折线"))
    }

    // MARK: - the stroke eraser

    /// A stroke as painted, to paint it again (deterministically) when one under it is taken away.
    private final class StrokeRec {
        let samples: [Sample], brush: Brush, color: [Double], symmetry: Symmetry?, selection: PaintSelection?, alphaLock: Bool
        let before: [Int: Tile], after: [Int: Tile]
        /// What keeping it holds on to: the tiles it changed.
        let cost: Int

        init(_ samples: [Sample], _ brush: Brush, _ color: [Double], _ symmetry: Symmetry?, _ selection: PaintSelection?, _ alphaLock: Bool,
             _ before: [Int: Tile], _ after: [Int: Tile]) {
            self.samples = samples; self.brush = brush; self.color = color; self.symmetry = symmetry; self.selection = selection; self.alphaLock = alphaLock
            self.before = before; self.after = after
            cost = after.reduce(0) { $0 + (before[$1.key] === $1.value ? 0 : TILE_PX * 4) }
        }
    }

    /// Per layer, versions of the run of strokes painted on it (newest first): a run holds while each
    /// stroke was painted on what the one before it left. Older versions are kept for undo and redo.
    private var strokeLogs: [String: [[StrokeRec]]] = [:]

    /// The strokes that led to `tiles` on a layer, if they were painted here since it was opened.
    private func strokesTo(_ lid: String, _ tiles: [Int: Tile]) -> [StrokeRec]? {
        for v in strokeLogs[lid] ?? [] {
            if let j = v.lastIndex(where: { sameTiles($0.after, tiles) }) { return Array(v[0...j]) }
        }
        return nil
    }

    private func pushLog(_ lid: String, _ list: [StrokeRec]) {
        var q = strokeLogs[lid] ?? []
        q.insert(Array(list.suffix(300)), at: 0)
        if q.count > 30 { q.removeLast(q.count - 30) }
        // Kept within a share of the memory undo may use: old versions go first, then old strokes.
        let budget = doc.undoBudget / 2
        func held() -> Int {
            var seen: Set<ObjectIdentifier> = [], n = 0
            for v in q { for r in v where seen.insert(ObjectIdentifier(r)).inserted { n += r.cost } }
            return n
        }
        while q.count > 1 || q[0].count > 1, held() > budget {
            if q.count > 1 { q.removeLast() } else { q[0] = Array(q[0].suffix(q[0].count - q[0].count / 2)) }
        }
        strokeLogs[lid] = q
    }

    private func record(_ lid: String, _ r: StrokeRec) { pushLog(lid, (strokesTo(lid, r.before) ?? []) + [r]) }

    private func beginStrokeErase(_ x: Double, _ y: Double) {
        guard layerOk() else { dragStart = nil; return }
        let l = ui.layer
        if strokesTo(l.lid, l.tiles)?.isEmpty != false {
            ui.app.show(tr("这一层没有可以整笔擦掉的笔画：笔画橡皮只擦这次打开后、在这一层画的笔画"))
            dragStart = nil
            return
        }
        strokeErasing = true
        strokeErased = false
        lastErase = nil
        strokeEraseAt(x, y)
    }

    /// Take away the newest stroke under the eraser (and those it crosses on the way from the last point).
    private func strokeEraseAt(_ x: Double, _ y: Double) {
        let r = max(ui.brush("erase").size / 2, 10 / zoom)
        let from = lastErase ?? [x, y]
        lastErase = [x, y]
        let steps = max(1, Int(hypot(x - from[0], y - from[1]) / r))
        for k in 1...steps {
            let t = Double(k) / Double(steps)
            let l = ui.layer
            guard let log = strokesTo(l.lid, l.tiles) else { return }
            let px = from[0] + (x - from[0]) * t, py = from[1] + (y - from[1]) * t
            if let hit = log.lastIndex(where: { touches($0, px, py, r) }) { removeStroke(l, log, hit) }
        }
    }

    /// Whether a stroke changed any pixel within `r` of a point.
    private func touches(_ s: StrokeRec, _ x: Double, _ y: Double, _ r: Double) -> Bool {
        let step = max(1, r / 3)
        for dy in stride(from: -r, through: r, by: step) {
            for dx in stride(from: -r, through: r, by: step) where dx * dx + dy * dy <= r * r {
                let px = Int(floor(x + dx)), py = Int(floor(y + dy))
                guard px >= 0, py >= 0, px < doc.w, py < doc.h else { continue }
                let k = tileKey(px / TILE, py / TILE)
                let a = s.after[k], b = s.before[k]
                if a === b { continue }
                let i = (py % TILE) * TILE + px % TILE
                if (a?.px[i] ?? 0) != (b?.px[i] ?? 0) { return true }
            }
        }
        return false
    }

    private func removeStroke(_ l: Layer, _ log: [StrokeRec], _ i: Int) {
        var out = Array(log[0..<i])
        var base = log[i].before
        // The strokes painted after it, painted again on what is left.
        for o in log[(i + 1)...] {
            let s = Surface(doc.w, doc.h, base)
            let pt = Painter(s, base, o.brush, o.color, o.symmetry, o.selection, o.alphaLock)
            for q in o.samples { pt.add(q) }
            pt.finish()
            let after = s.commit()
            out.append(StrokeRec(o.samples, o.brush, o.color, o.symmetry, o.selection, o.alphaLock, base, after))
            base = after
        }
        guard let idx = doc.layers.firstIndex(where: { $0.lid == l.lid }) else { return }
        let next = doc.layers.enumerated().map { $0.offset == idx ? $0.element.with(tiles: base) : $0.element }
        // One stroke of the eraser is one step of undo, however many strokes it takes away.
        if strokeErased { doc.replaceLayers(next) } else { doc.setLayers(next) }
        strokeErased = true
        pushLog(l.lid, out)
    }

    // MARK: - the bucket

    private func bucket(_ x: Double, _ y: Double) {
        guard layerOk(), x >= 0, y >= 0, Int(x) < doc.w, Int(y) < doc.h else { return }
        let layers = doc.layers, idx = ui.layerIndex, w = doc.w, h = doc.h
        let all = ui.fillAll, tol = ui.fillTolerance, gap = ui.fillGap, expand = ui.fillExpand, contiguous = ui.fillContiguous
        fillCover {
            let ref = all ? flatten(layers.filter(\.visible), w, h, 0) : layerPixels(layers[idx].tiles, w, h)
            let region = Fill.region(w, h, { ref[$1 * w + $0] }, Int(x), Int(y), tol, gap, contiguous)
            return Fill.coverage(region, w, h, expand)
        }
    }

    /// Work out a fill's cover off the main thread, then lay the colour on the layer.
    private func fillCover(_ work: @escaping () -> [UInt8]) {
        guard layerOk() else { return }
        let l = ui.layer, color = ui.color, sel = ui.selection, d = doc, w = doc.w, h = doc.h
        ui.background(tr("正在填充…"), { Fill.apply(w, h, l.tiles, work(), color, 1, sel, l.alphaLock) }, { [weak self] (tiles, changed) in
            guard let self, d === self.doc, !changed.isEmpty, let now = d.layers.firstIndex(where: { $0.lid == l.lid }) else { return }
            d.setLayers(d.layers.enumerated().map { $0.offset == now ? $0.element.with(tiles: tiles) : $0.element }, tiles: changed)
            self.ui.rememberColor(color)
            self.captureFrame()
        })
    }

    /// Select the whole thing painted under a tap, on the layer painted on.
    private func thing(_ x: Double, _ y: Double) {
        let l = ui.layer, w = doc.w, h = doc.h
        let cur = ui.selection, combine = ui.selectCombine
        let reach = min(200, max(2, Int(14 / zoom)))
        ui.background(tr("正在选取…"), { () -> PaintSelection in
            let t = PaintSelection.thing(w, h, layerPixels(l.tiles, w, h), Int(floor(x)), Int(floor(y)), reach)
            return cur == nil || combine == "replace" ? t : cur!.combine(t, combine)
        }, { [weak self] sel in
            self?.ui.selection = sel.empty ? nil : sel
            if sel.empty { self?.ui.app.show(tr("这一层的这里没有画东西")) }
        })
    }

    private func wand(_ x: Double, _ y: Double) {
        guard x >= 0, y >= 0, Int(x) < doc.w, Int(y) < doc.h else { return }
        let layers = doc.layers, idx = ui.layerIndex, w = doc.w, h = doc.h
        let all = ui.fillAll, tol = ui.wandTolerance, cur = ui.selection, combine = ui.selectCombine
        ui.background(tr("正在选取…"), { () -> PaintSelection in
            let ref = all ? flatten(layers.filter(\.visible), w, h, 0) : layerPixels(layers[idx].tiles, w, h)
            let made = PaintSelection.wand(w, h, { ref[$1 * w + $0] }, Int(x), Int(y), tol)
            return cur == nil || combine == "replace" ? made : cur!.combine(made, combine)
        }, { [weak self] next in self?.ui.selection = next.empty ? nil : next })
    }

    /// The colour of the picture at (x, y), premultiplied.
    fileprivate func pickColor(_ x: Double, _ y: Double) -> UInt32? {
        guard x >= 0, y >= 0, Int(x) < doc.w, Int(y) < doc.h else { return nil }
        let ix = Int(x), iy = Int(y)
        return compose(tileKey(ix / TILE, iy / TILE), layersShown())[(iy % TILE) * TILE + ix % TILE]
    }

    // MARK: - transform

    /// A piece moved earlier, as it was when first lifted: moved again (nothing else done to the layer or
    /// the selection since), it is the same piece that is placed anew, so nothing of it is left behind
    /// and it does not soften. The selections are put back with undo and redo.
    private struct Moved {
        let lid: String, piece: Lifted, corners: [Double], selected: PaintSelection?
        let before: [Int: Tile], after: [Int: Tile], selBefore: PaintSelection?, selAfter: PaintSelection?
    }

    /// The piece the selection holds, if it was moved here and is still where it was put.
    private func movedPiece(_ l: Layer) -> Moved? {
        moves.last { $0.lid == l.lid && $0.selAfter === ui.selection && ($0.selAfter != nil || $0.selected == nil) && sameTiles($0.after, l.tiles) }
    }

    /// After undo or redo of a move the selection goes where what it selects went.
    private func followMoves() {
        for m in moves.reversed() {
            guard let t = doc.layers.first(where: { $0.lid == m.lid })?.tiles else { continue }
            if m.selAfter != nil, ui.selection === m.selAfter, sameTiles(t, m.before) { ui.selection = m.selBefore; return }
            if m.selBefore != nil, ui.selection === m.selBefore, sameTiles(t, m.after) { ui.selection = m.selAfter; return }
        }
    }

    /// What is selected on a layer, as pixels of the whole canvas, and the layer without it (to be worked
    /// out off the main thread).
    func cutOut(_ l: Layer, _ sel: PaintSelection) -> () -> ([UInt32], [Int: Tile]) {
        let w = doc.w, h = doc.h
        let m = movedPiece(l)
        return {
            let none = [UInt32](repeating: 0, count: w * h)
            guard let piece = m?.piece ?? Lifted.of(l.tiles, w, h, sel) else { return (none, l.tiles) }
            let map = m.map { Homography.between(piece.corners(), $0.corners) } ?? Homography.identity
            return (Lifted(none, piece.px, piece.x0, piece.y0, piece.bw, piece.bh).place(map, w, h), tilesOf(piece.rest, w, h, l.tiles))
        }
    }

    /// Delete what is selected, or what is being transformed, and let go of it.
    func deleteSelected() {
        if let lf = lifted {
            let l = doc.layers.indices.contains(liftedIndex) ? doc.layers[liftedIndex] : nil
            endTransform()
            ui.selection = nil
            if let l { doc.setLayers(doc.layers.map { $0.lid == l.lid ? $0.with(tiles: tilesOf(lf.rest, doc.w, doc.h, l.tiles)) : $0 }) }
        } else {
            guard let sel = ui.selection, layerOk() else { return }
            let l = ui.layer
            let rest = cutOut(l, sel)().1
            ui.selection = nil
            doc.setLayers(doc.layers.map { $0.lid == l.lid ? $0.with(tiles: rest) : $0 })
        }
        captureFrame()
    }

    /// Lift the selection (or the whole layer) to move, scale, turn or distort it.
    @discardableResult
    func startTransform() -> Bool {
        if lifted != nil { return true }
        guard jobs == 0, layerOk() else { return false }
        let idx = ui.layerIndex, l = doc.layers[idx]
        again = movedPiece(l)
        guard let lf = again?.piece ?? Lifted.of(l.tiles, doc.w, doc.h, ui.selection) else {
            ui.app.show(tr("这一层没有可变换的内容"))
            return false
        }
        lifted = lf
        liftedIndex = idx
        corners = again?.corners ?? lf.corners()
        startCorners = corners
        override = (idx, tilesOf(lf.rest, doc.w, doc.h, l.tiles))
        quietly {
            liftedView.contents = cgImage(lf.px, lf.bw, lf.bh)
            liftedView.opacity = Float(l.opacity)
            placeLifted()
        }
        // All at once, or for a moment it would be seen twice.
        markAll()
        refresh(1)
        ui.transformActive = true
        redraw()
        return true
    }

    func flipLifted(_ horizontal: Bool) {
        guard let c = corners else { return }
        corners = horizontal ? [c[2], c[3], c[0], c[1], c[6], c[7], c[4], c[5]] : [c[6], c[7], c[4], c[5], c[2], c[3], c[0], c[1]]
        redraw()
    }

    private func turned(_ cs: [Double], _ deg: Double) -> [Double] {
        let cx = (cs[0] + cs[2] + cs[4] + cs[6]) / 4, cy = (cs[1] + cs[3] + cs[5] + cs[7]) / 4
        let co = cos(deg * .pi / 180), si = sin(deg * .pi / 180)
        var out = cs
        for k in 0..<4 {
            let x = cs[2 * k] - cx, y = cs[2 * k + 1] - cy
            out[2 * k] = cx + x * co - y * si
            out[2 * k + 1] = cy + x * si + y * co
        }
        return out
    }

    func rotateLifted(_ deg: Double) {
        guard let cs = corners else { return }
        corners = turned(cs, deg)
        redraw()
    }

    func applyTransform(wait: Bool = false) {
        guard let lf = lifted, let cs = corners else { return }
        let l = doc.layers.indices.contains(liftedIndex) ? doc.layers[liftedIndex] : nil
        let before = startCorners ?? cs
        // The selection as it was when the piece was first lifted.
        let selBefore = ui.selection
        let selected = again != nil ? again!.selected : selBefore
        let d = doc, w = doc.w, h = doc.h
        let still = (0..<8).allSatisfy { abs(before[$0] - cs[$0]) < 1e-3 }
        if wait || still || l == nil { endTransform() }
        guard let l, !still else { return }   // put back where it was
        let map = Homography.between(lf.corners(), cs)
        let work = { () -> ([Int: Tile], PaintSelection?) in
            let sel = selected?.mapped(map)
            return (tilesOf(lf.place(map, w, h), w, h, l.tiles), sel?.empty == true ? nil : sel)
        }
        let done = { [self] (tiles: [Int: Tile], sel: PaintSelection?) in
            guard d === doc, let now = d.layers.firstIndex(where: { $0.lid == l.lid }) else { return }
            moves.append(Moved(lid: l.lid, piece: lf, corners: cs, selected: selected, before: l.tiles, after: tiles, selBefore: selBefore, selAfter: sel))
            if moves.count > 6 { moves.removeFirst(moves.count - 6) }
            if ui.selection === selBefore { ui.selection = sel }   // the selection moves with what it selected
            d.setLayers(d.layers.enumerated().map { $0.offset == now ? $0.element.with(tiles: tiles) : $0.element })
            captureFrame()
        }
        if wait { let r = work(); done(r.0, r.1); return }
        // It stays shown where it is being put until that is done.
        ui.transformActive = false
        corners = cs
        ui.background(tr("正在变换…"), work, { [weak self] r in
            self?.endTransform()
            done(r.0, r.1)
            self?.refresh(0.2)
        })
    }

    func cancelTransform() { if jobs == 0 { endTransform() } }

    private func endTransform() {
        guard lifted != nil || override != nil else { return }
        lifted = nil
        corners = nil
        startCorners = nil
        again = nil
        override = nil
        liftedIndex = -1
        ui.transformActive = false
        quietly {
            liftedView.contents = nil
            placeLifted()
            placeAnts()
        }
        markAll()
        overlay.setNeedsDisplay()
    }

    private func grabTransform(_ x: Double, _ y: Double) {
        grab = -1
        grabFrom = nil
        guard jobs == 0, lifted != nil || startTransform(), let cs = corners else { return }
        let v = toView(x, y), reach = 26.0
        if ui.transformMode == "free" {
            let t = turnHandle(cs)
            if hypot(v[0] - t[0], v[1] - t[1]) < reach { grab = 5 }
        }
        if grab < 0 {
            for k in 0..<4 {
                let q = toView(cs[2 * k], cs[2 * k + 1])
                if hypot(v[0] - q[0], v[1] - q[1]) < reach { grab = k; break }
            }
        }
        if grab < 0 { grab = 4 }   // anywhere else moves it
        grabFrom = [x, y]
        cornersFrom = cs
    }

    private func dragTransform(_ x: Double, _ y: Double) {
        guard let from = grabFrom, let cs = cornersFrom, lifted != nil else { return }
        let dx = x - from[0], dy = y - from[1]
        var out = cs
        switch grab {
        case 4: for i in 0..<8 { out[i] += i % 2 == 0 ? dx : dy }
        case 5:
            let cx = (cs[0] + cs[2] + cs[4] + cs[6]) / 4, cy = (cs[1] + cs[3] + cs[5] + cs[7]) / 4
            var d = (atan2(y - cy, x - cx) - atan2(from[1] - cy, from[0] - cx)) * 180 / .pi
            // Snap to whole quarter turns near them.
            let q = (d / 90).rounded() * 90
            if abs(d - q) < 3 { d = q }
            out = turned(cs, d)
        case 0...3:
            if ui.transformMode == "distort" { out[2 * grab] += dx; out[2 * grab + 1] += dy } else {
                // Scaled about the opposite corner, keeping its shape.
                let o = (grab + 2) % 4
                let ox = cs[2 * o], oy = cs[2 * o + 1]
                let d0 = hypot(cs[2 * grab] - ox, cs[2 * grab + 1] - oy), d1 = hypot(cs[2 * grab] + dx - ox, cs[2 * grab + 1] + dy - oy)
                let k = d0 < 1e-6 ? 1 : max(0.01, d1 / d0)
                for i in 0..<8 { out[i] = i % 2 == 0 ? ox + (cs[i] - ox) * k : oy + (cs[i] - oy) * k }
            }
        default: return
        }
        corners = out
        redraw()
    }

    fileprivate func turnHandle(_ cs: [Double]) -> [Double] {
        let v = (0..<4).map { toView(cs[2 * $0], cs[2 * $0 + 1]) }
        let mx = (v[0][0] + v[1][0]) / 2, my = (v[0][1] + v[1][1]) / 2
        let cx = v.reduce(0) { $0 + $1[0] } / 4, cy = v.reduce(0) { $0 + $1[1] } / 4
        let d = max(1, hypot(mx - cx, my - cy))
        return [mx + (mx - cx) / d * 36, my + (my - cy) / d * 36]
    }

    // MARK: - the symmetry's and the ruler's handles

    fileprivate func symmetryTurnHandle() -> [Double] {
        let s = ui.symmetry
        let v = toView(s.cx, s.cy)
        // The direction of the axis on the screen, whichever way the canvas is turned or flipped.
        let a = (s.angle - 90) * .pi / 180
        let q = toView(s.cx + cos(a) * 100, s.cy + sin(a) * 100)
        let d = max(1e-6, hypot(q[0] - v[0], q[1] - v[1]))
        return [v[0] + (q[0] - v[0]) / d * 70, v[1] + (q[1] - v[1]) / d * 70]
    }

    private func grabGuide(_ vx: Double, _ vy: Double) -> Bool {
        let reach = 28.0
        guideGrab = -1
        if ui.editingGuide == "symmetry" {
            let t = symmetryTurnHandle(), c = toView(ui.symmetry.cx, ui.symmetry.cy)
            if hypot(vx - t[0], vy - t[1]) < reach { guideGrab = 1 } else if hypot(vx - c[0], vy - c[1]) < reach { guideGrab = 0 }
        } else if ui.editingGuide == "ruler", let r = ui.ruler {
            for (k, p) in r.pts.enumerated() {
                let v = toView(p[0], p[1])
                if hypot(vx - v[0], vy - v[1]) < reach { guideGrab = k; break }
            }
        }
        return guideGrab >= 0
    }

    private func moveGuide(_ vx: Double, _ vy: Double) {
        let c = toCanvas(vx, vy)
        if ui.editingGuide == "symmetry" {
            var s = ui.symmetry
            if guideGrab == 0 {
                s.cx = min(Double(doc.w), max(0, c[0])); s.cy = min(Double(doc.h), max(0, c[1]))
            } else {
                var a = atan2(c[1] - s.cy, c[0] - s.cx) * 180 / .pi + 90
                let q = (a / 45).rounded() * 45
                if abs(a - q) < 4 { a = q }
                s.angle = a
            }
            ui.symmetry = s
        } else if var r = ui.ruler, r.pts.indices.contains(guideGrab) {
            r.pts[guideGrab] = c
            ui.ruler = r
        }
    }

    // MARK: - fingers

    private func fingerDown(_ t: UITouch, _ p: CGPoint, _ now: Double) {
        // A hand resting while the pen writes is no gesture.
        if now - penUsed < 0.25 || t.majorRadius > 90 { return }
        if fingers.isEmpty {
            tapMax = 0; tapStart = now; tapTravel = 0
            tapFrom = p
            if ui.editingGuide != nil, grabGuide(p.x, p.y) {
                fingers = [(t, p)]
                return
            }
            // A finger held still picks the colour under it.
            pickTimer?.invalidate()
            if t.type == .direct {
                pickTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.startPicking() }
                }
            }
        } else { pickTimer?.invalidate() }
        fingers.append((t, p))
        tapMax = max(tapMax, fingers.count)
        startGesture()
    }

    private func fingersUp(_ touches: Set<UITouch>, cancelled: Bool) {
        let had = fingers.count
        fingers.removeAll { touches.contains($0.touch) }
        guard fingers.count != had else { return }
        pickTimer?.invalidate()
        if guideGrab >= 0, fingers.isEmpty { guideGrab = -1; return }
        if picking, fingers.isEmpty {
            picking = false
            if let p = pickAt, let c = pickColor(p[0], p[1]), c >> 24 > 0 { ui.setColor(straight(c), remember: true) }
            overlay.setNeedsDisplay()
            return
        }
        guard fingers.isEmpty else { startGesture(); return }
        // Taps of two, three, four fingers.
        if !cancelled, CACurrentMediaTime() - tapStart < 0.32, tapTravel < 60 {
            switch tapMax {
            case 2: if lifted != nil { cancelTransform() } else if doc.canUndo { undo() }
            case 3: if doc.canRedo { redo() }
            case 4: ui.fullscreen.toggle()
            default: break
            }
        }
        snapAngle()
    }

    func undo() {
        guard surface == nil, jobs == 0 else { return }
        if lifted != nil { cancelTransform(); return }
        if doc.canUndo { doc.undo(); ui.app.show(tr("撤销")) }
    }

    func redo() {
        guard surface == nil, lifted == nil, jobs == 0 else { return }
        if doc.canRedo { doc.redo(); ui.app.show(tr("重做")) }
    }

    private func startPicking() {
        guard fingers.count == 1, penTouch == nil else { return }
        picking = true
        let f = fingers[0].at
        pickAt = toCanvas(f.x, f.y)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        overlay.setNeedsDisplay()
    }

    private var centre: CGPoint {
        let n = CGFloat(max(1, fingers.count))
        return CGPoint(x: fingers.reduce(0) { $0 + $1.at.x } / n, y: fingers.reduce(0) { $0 + $1.at.y } / n)
    }

    private func startGesture() {
        guard !fingers.isEmpty else { return }
        let c = centre
        gAnchor = toCanvas(c.x, c.y)
        gZoom = zoom
        gAngle = angle
        if fingers.count >= 2 {
            let a = fingers[0].at, b = fingers[1].at
            gSpan = hypot(b.x - a.x, b.y - a.y)
            gTurn = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        }
    }

    private func gesture() {
        guard let anchor = gAnchor else { return }
        let c = centre
        if fingers.count >= 2, gSpan > 10 {
            let a = fingers[0].at, b = fingers[1].at
            zoom = min(32, max(0.02, gZoom * hypot(b.x - a.x, b.y - a.y) / gSpan))
            if ui.rotateView { angle = gAngle + (atan2(b.y - a.y, b.x - a.x) * 180 / .pi - gTurn) }
        }
        place()
        // The canvas point that was between the fingers stays between them.
        let v = toView(anchor[0], anchor[1])
        tx += c.x - v[0]; ty += c.y - v[1]
        place()
        animate()
    }

    /// A turn of the canvas near a right angle is made one.
    private func snapAngle() {
        let q = (angle / 90).rounded() * 90
        if abs(angle - q) < 5, angle != q { keeping(middle) { angle = q } }
    }

    // MARK: - previews and the recording

    /// Show `tiles` for layer `index` in place of its own (a filter being tried); nil shows the layer again.
    func preview(_ index: Int, _ tiles: [Int: Tile]?) {
        if tiles == nil, override == nil { return }
        if lifted != nil { return }
        override = tiles.map { (index, $0) }
        markAll()
    }

    /// One frame of the recording: the picture as shown, small, as JPEG (written off the main thread).
    func captureFrame() {
        guard ui.record else { return }
        let d = doc
        DispatchQueue.main.async { [weak self] in
            guard let self, d === self.doc else { return }
            // The tiles shown are up to date once the stroke's tiles have been drawn.
            self.refresh(0.2)
            let k = min(1, 720 / Double(max(d.w, d.h)))
            let size = CGSize(width: max(1, Double(d.w) * k), height: max(1, Double(d.h) * k))
            let tiles = self.tileLayers.compactMap { (key, l) in l.contents.map { (key, $0 as! CGImage) } }
            DispatchQueue.global(qos: .utility).async {
                let f = UIGraphicsImageRendererFormat()
                f.scale = 1
                f.opaque = true
                let jpeg = UIGraphicsImageRenderer(size: size, format: f).jpegData(withCompressionQuality: 0.82) { c in
                    UIColor.white.setFill()
                    c.fill(CGRect(origin: .zero, size: size))
                    c.cgContext.interpolationQuality = .medium
                    for (key, img) in tiles {
                        let r = CGRect(x: Double(tileX(key) * TILE) * k, y: Double(tileY(key) * TILE) * k, width: Double(TILE) * k + 0.5, height: Double(TILE) * k + 0.5)
                        UIImage(cgImage: img).draw(in: r)
                    }
                }
                DispatchQueue.main.async { if d === self.doc { d.addFrame(jpeg) } }
            }
        }
    }
}

/// Premultiplied ARGB pixels as an image.
func cgImage(_ px: [UInt32], _ w: Int, _ h: Int) -> CGImage? {
    let data = px.withUnsafeBytes { Data($0) }
    guard let p = CGDataProvider(data: data as CFData) else { return nil }
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                   provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
}

/// What is drawn over the canvas: the guides, the path being drawn, the handles, the brush's outline.
final class PaintOverlay: UIView {
    weak var paint: PaintView?
    private let accent = UIColor(red: 53 / 255, green: 132 / 255, blue: 228 / 255, alpha: 1)
    private let orange = UIColor(red: 230 / 255, green: 120 / 255, blue: 40 / 255, alpha: 1)

    private func point(_ v: PaintView, _ x: Double, _ y: Double) -> CGPoint { let p = v.toView(x, y); return CGPoint(x: p[0], y: p[1]) }

    private func handle(_ c: CGContext, _ p: CGPoint, _ color: UIColor) {
        c.setFillColor(UIColor.white.cgColor)
        c.fillEllipse(in: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18))
        c.setFillColor(color.cgColor)
        c.fillEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
    }

    private func line(_ c: CGContext, _ a: CGPoint, _ b: CGPoint) {
        c.move(to: a)
        c.addLine(to: b)
        c.strokePath()
    }

    override func draw(_ rect: CGRect) {
        guard let v = paint, let c = UIGraphicsGetCurrentContext() else { return }
        let ui = v.ui, d = v.doc
        c.setLineWidth(1.5)

        if ui.symmetryOn {
            c.setStrokeColor(accent.cgColor)
            c.setLineDash(phase: 0, lengths: [10, 6])
            for g in ui.symmetry.guides(hypot(Double(d.w), Double(d.h))) { line(c, point(v, g[0], g[1]), point(v, g[2], g[3])) }
            c.setLineDash(phase: 0, lengths: [])
            if ui.editingGuide == "symmetry" {
                handle(c, point(v, ui.symmetry.cx, ui.symmetry.cy), accent)
                let h = v.symmetryTurnHandle()
                handle(c, CGPoint(x: h[0], y: h[1]), orange)
            }
        }

        if let r = ui.ruler, ui.rulerOn {
            c.setStrokeColor(orange.cgColor)
            let pts = r.pts.map { point(v, $0[0], $0[1]) }
            switch r.kind {
            case "line":
                // On past the points, over the whole screen.
                let dx = pts[1].x - pts[0].x, dy = pts[1].y - pts[0].y, len = max(1, hypot(dx, dy))
                c.setStrokeColor(orange.withAlphaComponent(0.4).cgColor)
                line(c, CGPoint(x: pts[0].x - dx / len * 4000, y: pts[0].y - dy / len * 4000), CGPoint(x: pts[0].x + dx / len * 4000, y: pts[0].y + dy / len * 4000))
                c.setStrokeColor(orange.cgColor)
                line(c, pts[0], pts[1])
            case "circle":
                c.strokeEllipse(in: CGRect(x: pts[0].x - 6, y: pts[0].y - 6, width: 12, height: 12))
            case "ellipse":
                let o = r.pts[0], ax = r.pts[1], ay = r.pts[2]
                let rx = hypot(ax[0] - o[0], ax[1] - o[1]), ry = hypot(ay[0] - o[0], ay[1] - o[1]), th = atan2(ax[1] - o[1], ax[0] - o[0])
                c.addLines(between: (0...96).map { k in
                    let t = 2 * Double.pi * Double(k) / 96, u = cos(t) * rx, w = sin(t) * ry
                    return point(v, o[0] + u * cos(th) - w * sin(th), o[1] + u * sin(th) + w * cos(th))
                })
                c.strokePath()
            default:
                // Lines from each vanishing point, fanning out over the canvas.
                c.setStrokeColor(orange.withAlphaComponent(0.43).cgColor)
                for p in pts { for k in 0..<12 { for y in [0, Double(d.h)] { line(c, p, point(v, Double(d.w) * Double(k) / 11, y)) } } }
            }
            if ui.editingGuide == "ruler" { for p in pts { handle(c, p, orange) } }
        }

        if v.path.count >= 2 {
            c.addLines(between: v.path.map { point(v, $0[0], $0[1]) })
            if ui.tool == "lassofill" || ui.selectMode == "lasso" { c.closePath() }
            let p = c.path
            c.setStrokeColor(UIColor.white.cgColor)
            c.strokePath()
            if let p { c.addPath(p) }
            c.setStrokeColor(UIColor(white: 0.12, alpha: 1).cgColor)
            c.setLineDash(phase: 0, lengths: [6, 4])
            c.strokePath()
            c.setLineDash(phase: 0, lengths: [])
        }

        if let cs = v.corners, ui.transformActive {
            let q = (0..<4).map { point(v, cs[2 * $0], cs[2 * $0 + 1]) }
            c.setStrokeColor(accent.cgColor)
            c.addLines(between: q)
            c.closePath()
            c.strokePath()
            if ui.transformMode == "free" {
                let t = v.turnHandle(cs)
                line(c, CGPoint(x: (q[0].x + q[1].x) / 2, y: (q[0].y + q[1].y) / 2), CGPoint(x: t[0], y: t[1]))
                handle(c, CGPoint(x: t[0], y: t[1]), UIColor(red: 46 / 255, green: 160 / 255, blue: 90 / 255, alpha: 1))
            }
            for p in q { handle(c, p, accent) }
        }

        if let h = v.hover, ui.isBrushTool || ui.tool == "liquify", ui.picking == nil {
            let r = max(2, (ui.tool == "liquify" ? ui.liquifySize : ui.brush().size) / 2 * v.zoom)
            let p = point(v, h[0], h[1])
            c.setStrokeColor(UIColor(white: 0, alpha: 0.6).cgColor)
            c.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            c.setStrokeColor(UIColor(white: 1, alpha: 0.6).cgColor)
            c.strokeEllipse(in: CGRect(x: p.x - r - 1.5, y: p.y - r - 1.5, width: 2 * r + 3, height: 2 * r + 3))
        }

        if v.picking, let at = v.pickAt, let col = v.pickColor(at[0], at[1]) {
            let p = point(v, at[0], at[1])
            let o = CGPoint(x: p.x, y: p.y - 90)
            let s = straight(col), now = ui.color
            c.setFillColor(UIColor.white.cgColor)
            c.fillEllipse(in: CGRect(x: o.x - 44, y: o.y - 44, width: 88, height: 88))
            c.setFillColor(UIColor(red: s[0], green: s[1], blue: s[2], alpha: 1).cgColor)
            c.fillEllipse(in: CGRect(x: o.x - 38, y: o.y - 38, width: 76, height: 76))
            c.setFillColor(UIColor(red: now[0], green: now[1], blue: now[2], alpha: 1).cgColor)
            c.move(to: o)
            c.addArc(center: o, radius: 38, startAngle: 0, endAngle: .pi, clockwise: false)
            c.fillPath()
        }
    }
}
