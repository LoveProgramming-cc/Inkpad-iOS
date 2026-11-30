import Foundation

// A painting: one canvas of pixels in layers, apart from the notebooks and whiteboards
// (K:core/paint/PaintDocument.kt). It shares their file container, library and sync, and nothing of
// their model.
//
// The file is a zip, as a notebook is:
//   document.json   {"format": "inkpaint", "version": 1, "id", "w", "h", "bg", "paper",
//                    "transparent", "mt", "layers": [...], "refs": [...], "gone": [...]}
//   img/N.png       the tiles of the layers and the reference pictures
//   timelapse/N.jpg the recording of the painting, one frame a stroke
//   cover.png, id   as in a notebook
// A notebook reader finds no "inkpad" format there and refuses the file.

let PAINT_FORMAT = "inkpaint"
let PAINT_VERSION = 1
/// Canvases are at most this many pixels on a side.
let PAINT_MAX_SIDE = 8192

/// A picture kept beside the canvas to paint from (not part of the painting).
final class RefImage {
    let data: ImageData
    let id: String
    init(_ data: ImageData, id: String = shortID()) { self.data = data; self.id = id }
}

/// What one undo step puts back.
struct PaintState {
    let layers: [Layer]
    let w: Int, h: Int
    let bg: [Double]
    let paper: String
    let transparent: Bool
}

enum PaintEvent {
    /// Pixels of some tiles changed (nil: maybe all of them).
    case tiles(Set<Int>?)
    /// The list of layers or their settings.
    case layers
    /// Size, paper, background.
    case canvas
    /// The undo or saved state may have changed.
    case state
    case refs
}

final class PaintSnapshot {
    let json: Data
    let images: [Data]
    let frames: [Data]
    private let makeCover: () -> Data
    let rev: Int
    let id: String
    lazy var cover: Data = makeCover()

    init(json: Data, images: [Data], frames: [Data], makeCover: @escaping () -> Data, rev: Int, id: String) {
        self.json = json; self.images = images; self.frames = frames; self.makeCover = makeCover; self.rev = rev; self.id = id
    }
}

final class PaintDocument {
    var id: String = newID()
    private(set) var w: Int
    private(set) var h: Int
    private(set) var bg: [Double] = [1, 1, 1]
    private(set) var paper = "blank"
    private(set) var transparent = false
    private(set) var layers: [Layer] = [Layer(name: tr("图层") + " 1", z: 1)]
    private(set) var refs: [RefImage] = []
    var gone = Set<String>()
    /// The recording, one JPEG a stroke (the app makes them).
    var frames: [ImageData] = []
    var mt = 0.0                      // when size, paper or background were last changed
    private var settingsSign: String?
    var url: URL?
    var sign: String?
    var rev = 0
    var savedRev = 0
    var modified: Bool { rev != savedRev }

    private var undoStack: [PaintState] = []
    private var redoStack: [PaintState] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    /// Bytes kept for undo, past which the oldest steps are let go.
    var undoBudget = 256 * 1024 * 1024
    var undoLimit = 200

    private var listeners: [Int: (PaintEvent) -> Void] = [:]
    private var nextListener = 0

    init(w: Int = 2048, h: Int = 2048) { self.w = w; self.h = h }

    @discardableResult
    func listen(_ fn: @escaping (PaintEvent) -> Void) -> () -> Void {
        let k = nextListener; nextListener += 1
        listeners[k] = fn
        return { [weak self] in self?.listeners.removeValue(forKey: k) }
    }

    func emit(_ e: PaintEvent) { for fn in listeners.values { fn(e) } }

    var paperPixel: UInt32 { paperColor(bg, transparent) }
    var texture: PaperTexture? { transparent ? nil : PaperTexture.of(paper) }

    func state() -> PaintState { PaintState(layers: layers, w: w, h: h, bg: bg, paper: paper, transparent: transparent) }

    // MARK: changes

    /// Put new layers in place, as one step of undo. `tiles`: which tiles changed, if only some did.
    func setLayers(_ next: [Layer], tiles: Set<Int>? = nil) {
        let before = state()
        apply(PaintState(layers: next, w: w, h: h, bg: bg, paper: paper, transparent: transparent))
        push(before)
        if !sameSettings(before.layers, next) { emit(.layers) }
        emit(.tiles(tiles))
        emit(.state)
    }

    /// Put new layers in place as part of the last step of undo (a slider still moving).
    func replaceLayers(_ next: [Layer]) {
        let before = layers
        apply(PaintState(layers: next, w: w, h: h, bg: bg, paper: paper, transparent: transparent))
        rev += 1
        if !sameSettings(before, next) { emit(.layers) }
        emit(.tiles(nil))
        emit(.state)
    }

    private func sameSettings(_ a: [Layer], _ b: [Layer]) -> Bool {
        a.count == b.count && a.indices.allSatisfy { i in
            let x = a[i], y = b[i]
            return x.lid == y.lid && x.name == y.name && x.opacity == y.opacity && x.blend == y.blend && x.visible == y.visible &&
                x.locked == y.locked && x.alphaLock == y.alphaLock && x.clip == y.clip
        }
    }

    fileprivate func restore(_ layers: [Layer], _ w: Int, _ h: Int, _ bg: [Double], _ paper: String, _ transparent: Bool, _ refs: [RefImage]) {
        self.layers = layers
        self.w = w; self.h = h; self.bg = bg; self.paper = paper; self.transparent = transparent
        self.refs = refs
        settingsSign = currentSettingsSign()
    }

    /// Change the canvas itself (size, paper, background), as one step of undo.
    func setCanvas(w: Int? = nil, h: Int? = nil, bg: [Double]? = nil, paper: String? = nil, transparent: Bool? = nil, layers: [Layer]? = nil) {
        let before = state()
        apply(PaintState(layers: layers ?? self.layers, w: w ?? self.w, h: h ?? self.h, bg: bg ?? self.bg, paper: paper ?? self.paper,
                         transparent: transparent ?? self.transparent))
        push(before)
        emit(.canvas)
        emit(.layers)
        emit(.state)
    }

    func addRef(_ data: ImageData) {
        refs.append(RefImage(data))
        touch()
        emit(.refs)
    }

    func removeRef(_ r: RefImage) {
        refs.removeAll { $0 === r }
        gone.insert(r.id)
        touch()
        emit(.refs)
    }

    func addFrame(_ jpeg: Data) {
        frames.append(ImageData(jpeg))
        rev += 1   // kept with the next save, without a step of undo
        // A long painting keeps every other frame: the recording stays short enough to keep.
        if frames.count > 3000 { frames = frames.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element } }
    }

    /// A change that is not undone (references, the recording).
    func touch() {
        rev += 1
        emit(.state)
    }

    private func apply(_ s: PaintState) {
        let was = layers
        layers = s.layers
        w = s.w; h = s.h; bg = s.bg; paper = s.paper; transparent = s.transparent
        // Versions of layers that are no longer here leave tombstones, so that a sync can tell.
        let now = Set(layers.map { $0.id })
        for l in was where !now.contains(l.id) { gone.insert(l.id) }
        for l in layers { gone.remove(l.id) }
    }

    private func push(_ before: PaintState) {
        undoStack.append(before)
        redoStack.removeAll()
        trimUndo()
        rev += 1
    }

    /// Let go of the oldest steps of undo past the limit, or past the memory they may hold.
    private func trimUndo() {
        while undoStack.count > undoLimit { undoStack.removeFirst() }
        var weight = 0
        var counted = Set<ObjectIdentifier>()
        for l in layers { for t in l.tiles.values { counted.insert(ObjectIdentifier(t)) } }
        var keep = 0
        for i in undoStack.indices.reversed() {
            for l in undoStack[i].layers { for t in l.tiles.values where counted.insert(ObjectIdentifier(t)).inserted { weight += t.weight } }
            if weight > undoBudget && keep > 0 { break }
            keep += 1
        }
        if keep < undoStack.count { undoStack.removeFirst(undoStack.count - keep) }
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state())
        apply(s)
        rev += 1
        emitAll()
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state())
        apply(s)
        rev += 1
        emitAll()
    }

    private func emitAll() {
        emit(.canvas); emit(.layers); emit(.tiles(nil)); emit(.state)
    }

    func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// A z between two layers' (or past the end), for a layer put there.
    func zBetween(_ below: Layer?, _ above: Layer?) -> Double {
        switch (below, above) {
        case (nil, nil): return 1
        case (nil, let a?): return a.z - 1
        case (let b?, nil): return b.z + 1
        case (let b?, let a?): return (b.z + a.z) / 2
        }
    }

    // MARK: file

    private func currentSettingsSign() -> String { "\(w)/\(h)/\(bg)/\(paper)/\(transparent)" }

    func stamp() {
        let s = currentSettingsSign()
        if s != settingsSign {
            if settingsSign != nil { mt = Date().timeIntervalSince1970 }
            settingsSign = s
        }
    }

    func snapshot() -> PaintSnapshot {
        stamp()
        var images: [Data] = []
        var index: [ObjectIdentifier: Int] = [:]
        func ref(_ key: AnyObject, _ data: () -> Data) -> Int {
            if let i = index[ObjectIdentifier(key)] { return i }
            images.append(data())
            index[ObjectIdentifier(key)] = images.count - 1
            return images.count - 1
        }
        let ls: [[String: Any]] = layers.map { l in
            let tiles: [[Int]] = l.tiles.keys.sorted().map { k in [tileX(k), tileY(k), ref(l.tiles[k]!) { l.tiles[k]!.png }] }
            return ["id": l.id, "lid": l.lid, "name": l.name, "z": l.z, "opacity": l.opacity, "blend": l.blend.rawValue, "visible": l.visible,
                    "locked": l.locked, "alpha_lock": l.alphaLock, "clip": l.clip, "tiles": tiles]
        }
        let rs: [[String: Any]] = refs.map { r in ["id": r.id, "img": ref(r.data) { r.data.data }] }
        var meta: [String: Any] = ["format": PAINT_FORMAT, "version": PAINT_VERSION, "id": id, "w": w, "h": h, "bg": bg, "paper": paper,
                                   "transparent": transparent, "layers": ls, "refs": rs, "gone": Array(gone.sorted().suffix(20000))]
        if mt != 0 { meta["mt"] = mt }
        let frozen = layers, fw = w, fh = h
        let paperPx = paperPixel != 0 ? paperPixel : argb(255, 255, 255)
        let tex = texture
        let json = (try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])) ?? Data()
        return PaintSnapshot(json: json, images: images, frames: frames.map { $0.data }, makeCover: {
            let (px, cw, ch) = thumbnail(frozen, fw, fh, paperPx, 400, tex)
            return Png.encode(px, cw, ch)
        }, rev: rev, id: id)
    }

    func stale() -> Bool {
        guard let u = url, let s = sign, let now = fileSign(u) else { return false }
        return now != s
    }

    /// Write to its file (or to `to`, which then becomes its file), folding in a sync's version first.
    func save(to: URL? = nil) throws {
        guard let target = to ?? url else { throw ZipError("no file") }
        let snap: PaintSnapshot = try fileLock.withLock {
            if target == url && stale() { try? absorb() }
            let snap = snapshot()
            sign = try Self.write(snap, to: target)
            return snap
        }
        url = target
        savedRev = snap.rev
        emit(.state)
    }

    /// Take in what something else wrote to the file, keeping what was done here since.
    func absorb() throws {
        guard let u = url else { return }
        let other: PaintDocument = try fileLock.withLock {
            let o = try Self.load(u)
            sign = o.sign
            return o
        }
        if paintMerge(self, other) > 0 { emit(.canvas); emit(.layers); emit(.tiles(nil)); emit(.refs) }
        emit(.state)
    }

    /// Whether a zip holds a painting.
    static func isPaint(_ z: ZipReader) -> Bool {
        guard z.has("document.json"), let d = try? z.read("document.json"),
              let meta = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
        return meta["format"] as? String == PAINT_FORMAT
    }

    static func isPaint(_ url: URL) -> Bool {
        guard let z = try? ZipReader(url: url) else { return false }
        return isPaint(z)
    }

    /// Write the file and return its fileSign(); with `expect`, FileChanged if something else wrote it since.
    @discardableResult
    static func write(_ snap: PaintSnapshot, to url: URL, expect: String? = nil) throws -> String? {
        try fileLock.withLock {
            if let expect, fileSign(url) != expect { throw FileChanged() }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let z = try ZipWriter(url: url)
            do {
                try z.add("document.json", snap.json)
                try z.add("id", snap.id, compress: false)
                try z.add("cover.png", snap.cover, compress: false)
                for (i, d) in snap.images.enumerated() { try z.add("img/\(i).png", d, compress: false) }
                for (i, d) in snap.frames.enumerated() { try z.add(String(format: "timelapse/%05d.jpg", i), d, compress: false) }
                try z.finish()
            } catch {
                z.abandon()
                throw error
            }
            return fileSign(url)
        }
    }

    static func load(_ url: URL) throws -> PaintDocument {
        let sign = fileSign(url)
        let doc = try load(ZipReader(url: url))
        doc.url = url
        doc.sign = sign
        return doc
    }

    static func load(_ z: ZipReader) throws -> PaintDocument {
        guard let meta = try JSONSerialization.jsonObject(with: z.read("document.json")) as? [String: Any],
              meta["format"] as? String == PAINT_FORMAT else { throw ZipError(tr("不是 Inkpad 绘画")) }
        if num(meta["version"], 1) > Double(PAINT_VERSION) { throw ZipError(tr("这幅画是用更新的版本画的，请先更新 Inkpad")) }
        var images: [Data] = []
        while z.has("img/\(images.count).png") { images.append(try z.read("img/\(images.count).png")) }
        var tiles: [Int: Tile] = [:]   // one tile used twice is read once
        let doc = PaintDocument(w: Int(num(meta["w"], 2048)), h: Int(num(meta["h"], 2048)))
        doc.id = meta["id"] as? String ?? doc.id
        if let b = meta["bg"] as? [Any], b.count >= 3 { doc.bg = b.prefix(3).map { num($0) } }
        doc.paper = meta["paper"] as? String ?? "blank"
        doc.transparent = meta["transparent"] as? Bool ?? false
        doc.mt = num(meta["mt"])
        let list = (meta["layers"] as? [[String: Any]]) ?? []
        doc.layers = list.map { d in
            var map: [Int: Tile] = [:]
            for t in (d["tiles"] as? [[Any]]) ?? [] where t.count >= 3 {
                let n = Int(num(t[2]))
                guard images.indices.contains(n) else { continue }
                if tiles[n] == nil { tiles[n] = Tile(png: images[n]) }
                map[tileKey(Int(num(t[0])), Int(num(t[1])))] = tiles[n]
            }
            return Layer(lid: d["lid"] as? String ?? shortID(), name: d["name"] as? String ?? "", opacity: num(d["opacity"], 1),
                         blend: Blend.of(d["blend"] as? String), visible: d["visible"] as? Bool ?? true, locked: d["locked"] as? Bool ?? false,
                         alphaLock: d["alpha_lock"] as? Bool ?? false, clip: d["clip"] as? Bool ?? false, z: num(d["z"]), tiles: map,
                         id: d["id"] as? String ?? shortID())
        }.sorted { $0.z != $1.z ? $0.z < $1.z : $0.lid < $1.lid }
        if doc.layers.isEmpty { doc.layers = [Layer(name: tr("图层") + " 1", z: 1)] }
        doc.refs = ((meta["refs"] as? [[String: Any]]) ?? []).compactMap { d in
            let n = Int(num(d["img"], -1))
            return images.indices.contains(n) ? RefImage(ImageData(images[n]), id: d["id"] as? String ?? shortID()) : nil
        }
        doc.gone = Set((meta["gone"] as? [String]) ?? [])
        var i = 0
        while z.has(String(format: "timelapse/%05d.jpg", i)) {
            doc.frames.append(ImageData(try z.read(String(format: "timelapse/%05d.jpg", i))))
            i += 1
        }
        doc.settingsSign = doc.currentSettingsSign()
        return doc
    }

    /// A new painting of `w` × `h` pixels.
    static func create(_ w: Int, _ h: Int, bg: [Double] = [1, 1, 1], paper: String = "blank", transparent: Bool = false) -> PaintDocument {
        let d = PaintDocument(w: min(PAINT_MAX_SIDE, max(16, w)), h: min(PAINT_MAX_SIDE, max(16, h)))
        d.bg = bg
        d.paper = paper
        d.transparent = transparent
        d.settingsSign = d.currentSettingsSign()
        d.rev = 1
        return d
    }
}

/// Fold another version of the same painting into mine. Each version of a layer is kept unless one
/// side has let go of it: a layer painted on one side only comes out as painted there, and one
/// painted on both sides is kept twice (two layers, nothing lost). The canvas settings are those of
/// the side that changed them last. Returns how many things changed in mine.
@discardableResult
func paintMerge(_ mine: PaintDocument, _ theirs: PaintDocument) -> Int {
    mine.stamp()
    theirs.stamp()
    let gone = mine.gone.union(theirs.gone)
    var changed = 0
    let have = Set(mine.layers.map { $0.id })
    let fresh = theirs.layers.filter { !have.contains($0.id) && !gone.contains($0.id) }
    let kept = mine.layers.filter { !gone.contains($0.id) }
    changed += fresh.count + (mine.layers.count - kept.count)
    var w = mine.w, h = mine.h, bg = mine.bg, paper = mine.paper, transparent = mine.transparent
    if theirs.mt > mine.mt {
        w = theirs.w; h = theirs.h; bg = theirs.bg; paper = theirs.paper; transparent = theirs.transparent
        mine.mt = theirs.mt
        changed += 1
    }
    var layers = (kept + fresh).sorted { $0.z != $1.z ? $0.z < $1.z : $0.lid < $1.lid }
    if layers.isEmpty { layers = [Layer(name: tr("图层") + " 1", z: 1)] }
    let refIds = Set(mine.refs.map { $0.id })
    let refs = (mine.refs + theirs.refs.filter { !refIds.contains($0.id) }).filter { !gone.contains($0.id) }
    if refs.count != mine.refs.count { changed += 1 }
    if mine.frames.isEmpty && !theirs.frames.isEmpty { mine.frames.append(contentsOf: theirs.frames) }
    if changed > 0 || gone != mine.gone {
        mine.restore(layers, w, h, bg, paper, transparent, refs)
        mine.gone = gone
        mine.clearHistory()
        mine.rev += 1
    }
    return changed
}
