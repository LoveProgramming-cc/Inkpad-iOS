import SwiftUI

/// The tools of the painting screen, in the order the bar shows them.
let paintTools: [(String, String)] = [
    ("paint", "画笔"), ("smudge", "涂抹"), ("blur", "模糊"), ("erase", "橡皮"), ("fill", "油漆桶"), ("lassofill", "套索填充"),
    ("select", "选区"), ("transform", "变换"), ("liquify", "液化"),
]

/// What the painting screen keeps between paintings (brushes changed, colours, how fingers work), apart
/// from the app's own settings, which are left exactly as they were.
@MainActor
enum PaintSettings {
    private static let key = "paint.v1"
    static var map: [String: Any] = {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    }()
    private static var timer: Timer?

    static func set(_ k: String, _ v: Any) {
        map[k] = v
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in Task { @MainActor in write() } }
    }

    static func write() {
        timer?.invalidate()
        timer = nil
        if let data = try? JSONSerialization.data(withJSONObject: map) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// One painting open: its document, its view and its autosave. It keeps a painting as the notebook
/// editor's session keeps a notebook (written off the main thread a moment after each change, never
/// over what a sync brought), and shares nothing with it.
@MainActor
final class PaintSession: ObservableObject, Identifiable {
    let id = UUID()
    private(set) var doc: PaintDocument
    @Published var url: URL
    @Published var tick = 0
    weak var app: AppModel?
    private(set) var ui: PaintUi!
    private(set) var view: PaintView!
    var onEdit: (() -> Void)?

    private var unlisten: (() -> Void)?
    private var saveTimer: Timer?
    private let queue = DispatchQueue(label: "inkpad.paint.save")
    private var signature: String?
    private var refused = 0

    init(url: URL, app: AppModel) throws {
        doc = try fileLock.withLock { try PaintDocument.load(url) }
        self.url = url
        self.app = app
        signature = fileSign(url)
        ui = PaintUi(app: app, session: self)
        view = PaintView(ui: ui)
        ui.view = view
        attach()
    }

    var title: String { url.deletingPathExtension().lastPathComponent }

    private func attach() {
        // Undo keeps what strokes replaced; as much as a tenth of what the device has.
        doc.undoBudget = Int(min(ProcessInfo.processInfo.physicalMemory / 10, 800 << 20))
        unlisten = doc.listen { [weak self] e in
            guard case .state = e else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.tick += 1
                self.ui.objectWillChange.send()
                if self.doc.modified {
                    self.scheduleSave()
                    self.onEdit?()
                }
            }
        }
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.save() }
        }
    }

    var busy: Bool { view.busy }

    func save(wait: Bool = false) {
        saveTimer?.invalidate()
        saveTimer = nil
        guard doc.modified else {
            if wait { queue.sync {} }
            return
        }
        if !wait, busy { scheduleSave(); return }   // not in the middle of a stroke
        if wait { queue.sync {} }
        if changedOnDisk, !busy { try? absorb() }
        let snap = doc.snapshot()
        let target = url, d = doc, force = refused >= 3
        d.savedRev = snap.rev
        let write = { [self] () -> String? in
            fileLock.withLock {
                do {
                    let sign = try PaintDocument.write(snap, to: target, expect: target == self.url && !force ? self.signature : nil)
                    if target == self.url { self.signature = sign }
                    return nil
                } catch is FileChanged {
                    return "changed"
                } catch {
                    return error.localizedDescription
                }
            }
        }
        if wait {
            var result: String?
            queue.sync { result = write() }
            finishSave(d, result)
            if result == "changed", !busy, refused <= 3 { save(wait: true) }
        } else {
            queue.async {
                let result = write()
                DispatchQueue.main.async { self.finishSave(d, result) }
            }
        }
    }

    private func finishSave(_ d: PaintDocument, _ result: String?) {
        guard let result else { refused = 0; return }
        d.savedRev = -1
        if result == "changed" {
            refused += 1
            if d === doc { scheduleSave() }
        } else {
            app?.show(trf("自动保存失败：%s", result))
        }
    }

    func close() {
        view.finishStroke()
        save(wait: true)
        PaintSettings.write()
        unlisten?()
        view.release()
    }

    /// Deleted on another device: let go of it without writing anything.
    func discard() {
        saveTimer?.invalidate()
        unlisten?()
        unlisten = nil
        view.release()
    }

    func moved(to new: URL, sameContent: Bool = true) {
        fileLock.withLock {
            url = new
            doc.url = new
            signature = sameContent ? fileSign(new) : nil
        }
    }

    var changedOnDisk: Bool { fileLock.withLock { fileSign(url) != signature } }

    /// Take in what a sync wrote: read it again, or fold it into the edits made here.
    func absorb() throws {
        let loaded: PaintDocument = try fileLock.withLock {
            let d = try PaintDocument.load(url)
            signature = fileSign(url)
            return d
        }
        if doc.modified {
            view.finishStroke()
            paintMerge(doc, loaded)
            doc.emit(.canvas); doc.emit(.layers); doc.emit(.tiles(nil)); doc.emit(.state)
            scheduleSave()
            return
        }
        unlisten?()
        doc = loaded
        view.setDocument(loaded)
        attach()
        tick += 1
        ui.objectWillChange.send()
    }
}

/// What the painting screen is set to: the tool, its brush and colour, the layer painted on, the
/// symmetry, the ruler and the selection.
@MainActor
final class PaintUi: ObservableObject {
    unowned let app: AppModel
    unowned let session: PaintSession
    weak var view: PaintView?
    var doc: PaintDocument { session.doc }

    @Published var tool = "paint"
    @Published var brushes: [Brush] = Brush.all(PaintSettings.map["paint_brushes"] as? [String: Any])
    private var brushFor: [String: String]
    @Published private(set) var color: [Double]
    @Published var recent: [[Double]]
    @Published var colorSlots: [[Double]]
    @Published private(set) var colorSlot: Int
    private var sizeSlots: [String: [Double]]
    private var sizeSlotOf: [String: Int]

    /// The layer painted on, by its lasting id.
    @Published var layerLid: String

    /// Symmetry turned off also stops moving its axis: nothing of it is left on the canvas.
    @Published var symmetryOn = false { didSet { if !symmetryOn, editingGuide == "symmetry" { editingGuide = nil }; view?.redraw() } }
    @Published var symmetry: Symmetry { didSet { view?.redraw() } }
    @Published var rulerOn = false { didSet { if !rulerOn, editingGuide == "ruler" { editingGuide = nil }; view?.redraw() } }
    @Published var ruler: Ruler? { didSet { view?.redraw() } }
    /// Moving the handles of the symmetry or the ruler, instead of painting.
    @Published var editingGuide: String? { didSet { view?.redraw() } }

    @Published var selection: PaintSelection? { didSet { view?.selectionChanged() } }
    /// Where the selection is on the screen, for its bar.
    @Published var selectionBox: CGRect?
    @Published var selectMode = "lasso"        // thing, lasso, rect, ellipse, wand
    @Published var selectCombine = "replace"   // replace, add, subtract
    @Published var wandTolerance = 0.15

    @Published var fillTolerance: Double { didSet { PaintSettings.set("paint_fill_tol", fillTolerance) } }
    @Published var fillGap: Int { didSet { PaintSettings.set("paint_fill_gap", fillGap) } }
    @Published var fillExpand: Int { didSet { PaintSettings.set("paint_fill_expand", fillExpand) } }
    @Published var fillAll: Bool { didSet { PaintSettings.set("paint_fill_all", fillAll) } }
    @Published var fillContiguous: Bool { didSet { PaintSettings.set("paint_fill_contiguous", fillContiguous) } }

    @Published var liquifyMode = "push"
    @Published var liquifySize = 120.0
    @Published var liquifyStrength = 0.5

    @Published var transformMode = "free" { didSet { view?.redraw() } }
    @Published var transformActive = false

    /// The open panel. Closing the symmetry's or the ruler's ends moving their handles.
    @Published var panel: String? {
        didSet {
            if panel != "symmetry", editingGuide == "symmetry" { editingGuide = nil }
            if panel != "ruler", editingGuide == "ruler" { editingGuide = nil }
            if oldValue == "adjust", panel != "adjust" { view?.preview(0, nil) }
            view?.redraw()
        }
    }
    @Published var fullscreen = false
    @Published var busyText: String?

    @Published var fingerPaint: Bool { didSet { PaintSettings.set("paint_finger", fingerPaint) } }
    @Published var record: Bool { didSet { PaintSettings.set("paint_record", record) } }
    @Published var quickShape: Bool { didSet { PaintSettings.set("paint_quickshape", quickShape) } }
    @Published var rotateView: Bool { didSet { PaintSettings.set("paint_rotate", rotateView) } }
    @Published var pressureCurve: Double { didSet { PaintSettings.set("paint_pressure", pressureCurve) } }

    @Published var showRef = false
    @Published var refIndex = 0
    /// Waiting for a tap on the canvas to take its colour (the eyedropper of the colour panel).
    @Published var picking: (([Double]) -> Void)?

    private var lastLive = -1
    private var lastLiveAt = Date.distantPast

    init(app: AppModel, session: PaintSession) {
        self.app = app
        self.session = session
        let s = PaintSettings.map
        func d(_ k: String, _ v: Double) -> Double { (s[k] as? NSNumber)?.doubleValue ?? v }
        func b(_ k: String, _ v: Bool) -> Bool { (s[k] as? NSNumber)?.boolValue ?? v }
        func list(_ k: String) -> [[Double]] { (s[k] as? [[NSNumber]])?.map { $0.map(\.doubleValue) }.filter { $0.count >= 3 } ?? [] }
        var f = ["paint": "gpen", "smudge": "smudge", "blur": "blur", "erase": "eraser"]
        for (k, v) in (s["paint_brush_for"] as? [String: String]) ?? [:] { f[k] = v }
        brushFor = f
        let c = (s["paint_color"] as? [NSNumber])?.map(\.doubleValue) ?? [0.1, 0.1, 0.12]
        color = c.count >= 3 ? c : [0.1, 0.1, 0.12]
        recent = list("paint_recent")
        let slots = list("paint_color_slots")
        let theSlots = slots.isEmpty ? [c.count >= 3 ? c : [0.1, 0.1, 0.12], [0.85, 0.2, 0.2], [0.15, 0.4, 0.85], [0.98, 0.98, 0.98]] : slots
        colorSlots = theSlots
        colorSlot = min(theSlots.count - 1, max(0, Int(d("paint_color_slot", 0))))
        sizeSlots = ((s["paint_size_slots"] as? [String: [NSNumber]]) ?? [:]).mapValues { $0.map(\.doubleValue) }.filter { $0.value.count == 3 }
        sizeSlotOf = ((s["paint_size_slot"] as? [String: NSNumber]) ?? [:]).mapValues(\.intValue)
        layerLid = session.doc.layers.last!.lid
        symmetry = Symmetry(cx: Double(session.doc.w) / 2, cy: Double(session.doc.h) / 2)
        fillTolerance = d("paint_fill_tol", 0.12)
        fillGap = Int(d("paint_fill_gap", 3))
        fillExpand = Int(d("paint_fill_expand", 2))
        fillAll = b("paint_fill_all", true)
        fillContiguous = b("paint_fill_contiguous", true)
        // On the Mac, and wherever there is no pen, the pointer is the pen already.
        fingerPaint = b("paint_finger", Platform.isPhone)
        record = b("paint_record", true)
        quickShape = b("paint_quickshape", true)
        rotateView = b("paint_rotate", true)
        pressureCurve = d("paint_pressure", 1)
    }

    // MARK: brushes

    var isBrushTool: Bool { tool == "paint" || tool == "smudge" || tool == "blur" || tool == "erase" }

    /// The tool's brush: one of the brushes of its kind.
    func brushId(_ t: String? = nil) -> String {
        let t = t ?? tool
        let kind = Brush.kindOf(t)
        if let id = brushFor[t], brushes.contains(where: { $0.id == id && $0.kind == kind }) { return id }
        switch kind { case "erase": return "eraser"; case "smudge": return "smudge"; case "blur": return "blur"; default: return "gpen" }
    }

    func brush(_ t: String? = nil) -> Brush { brushes.first { $0.id == brushId(t) } ?? brushes[0] }

    func chooseBrush(_ id: String, _ t: String) {
        brushFor[t] = id
        PaintSettings.set("paint_brush_for", brushFor)
        objectWillChange.send()
    }

    /// Change the chosen brush of the tool (its size, opacity...), kept in the settings.
    func changeBrush(_ fn: (inout Brush) -> Void) {
        let id = brushId(isBrushTool ? tool : "paint")
        guard let i = brushes.firstIndex(where: { $0.id == id }) else { return }
        fn(&brushes[i])
        saveBrushes()
    }

    func resetBrush() {
        let id = brushId(isBrushTool ? tool : "paint")
        guard let i = brushes.firstIndex(where: { $0.id == id }) else { return }
        brushes[i] = Brush.preset(id)
        sizeSlots[id] = nil
        sizeSlotOf[id] = nil
        saveSizes()
        saveBrushes()
    }

    private func saveBrushes() {
        var changed: [String: Any] = [:]
        for b in brushes where b != Brush.preset(b.id) { changed[b.id] = b.toJson() }
        PaintSettings.set("paint_brushes", changed)
    }

    // MARK: sizes: three per brush, as the notebook's pen has three widths

    func sizes() -> [Double] {
        let id = brushId()
        if let s = sizeSlots[id] { return s }
        let m = Brush.preset(id).size
        return [max(1, (m * 0.4).rounded()), m, min(1000, (m * 2.5).rounded())]
    }

    func sizeSlot() -> Int { sizeSlotOf[brushId()] ?? 1 }

    func chooseSize(_ i: Int) {
        sizeSlotOf[brushId()] = i
        saveSizes()
        let v = sizes()[i]
        changeBrush { $0.size = v }
    }

    /// The size in the chosen slot changed.
    func setSize(_ v: Double) {
        var l = sizes()
        l[min(2, max(0, sizeSlot()))] = v
        sizeSlots[brushId()] = l
        saveSizes()
        changeBrush { $0.size = v }
    }

    private func saveSizes() {
        PaintSettings.set("paint_size_slots", sizeSlots)
        PaintSettings.set("paint_size_slot", sizeSlotOf)
    }

    // MARK: colour

    func chooseSlot(_ i: Int) {
        guard colorSlots.indices.contains(i) else { return }
        colorSlot = i
        PaintSettings.set("paint_color_slot", i)
        setColor(colorSlots[i])
    }

    func addSlot(_ c: [Double]) {
        colorSlots.append(c)
        chooseSlot(colorSlots.count - 1)
    }

    func removeSlot() {
        guard colorSlots.count > 1 else { return }
        colorSlots.remove(at: min(colorSlot, colorSlots.count - 1))
        chooseSlot(min(colorSlot, colorSlots.count - 1))
    }

    func setColor(_ c: [Double], remember: Bool = false) {
        color = c
        if colorSlots.indices.contains(colorSlot), !near(colorSlots[colorSlot], c) { colorSlots[colorSlot] = c }
        PaintSettings.set("paint_color_slots", colorSlots)
        PaintSettings.set("paint_color", c)
        if remember { rememberColor(c) }
    }

    /// Put a colour first among the recent ones (when a stroke is painted with it).
    func rememberColor(_ c: [Double]) {
        let same = recent.firstIndex { near($0, c) }
        if same == 0 { return }
        if let same { recent.remove(at: same) }
        recent.insert(c, at: 0)
        if recent.count > 16 { recent.removeLast(recent.count - 16) }
        PaintSettings.set("paint_recent", recent)
    }

    func near(_ a: [Double], _ b: [Double], _ by: Double = 0.002) -> Bool { (0..<3).allSatisfy { abs(a[$0] - b[$0]) < by } }

    // MARK: layers

    /// The index of the layer painted on (the top one if it is gone).
    var layerIndex: Int { doc.layers.firstIndex { $0.lid == layerLid } ?? doc.layers.count - 1 }
    var layer: Layer { doc.layers[layerIndex] }

    func setLayer(_ i: Int, live: Bool = false, _ fn: (Layer) -> Layer) {
        let next = doc.layers.enumerated().map { $0.offset == i ? fn($0.element) : $0.element }
        // A slider moving changes one step of undo, not one per move.
        if live, lastLive == i, Date().timeIntervalSince(lastLiveAt) < 0.8 { doc.replaceLayers(next) } else { doc.setLayers(next) }
        lastLive = live ? i : -1
        lastLiveAt = Date()
    }

    func addLayer() {
        let i = layerIndex
        let l = Layer(name: tr("图层") + " \(doc.layers.count + 1)", z: doc.zBetween(doc.layers[i], i + 1 < doc.layers.count ? doc.layers[i + 1] : nil))
        insert(l, at: i + 1)
    }

    func insert(_ l: Layer, at i: Int) {
        var next = doc.layers
        next.insert(l, at: i)
        doc.setLayers(next)
        layerLid = l.lid
    }

    func duplicateLayer() {
        let i = layerIndex, cur = doc.layers[i]
        insert(cur.copy(name: cur.name + " " + tr("副本"), z: doc.zBetween(cur, i + 1 < doc.layers.count ? doc.layers[i + 1] : nil)), at: i + 1)
    }

    func deleteLayer() {
        guard doc.layers.count > 1 else { return }
        let i = layerIndex
        var next = doc.layers
        next.remove(at: i)
        doc.setLayers(next)
        layerLid = next[max(0, i - 1)].lid
    }

    func moveLayer(_ by: Int) {
        let i = layerIndex, to = i + by
        guard doc.layers.indices.contains(to) else { return }
        var list = doc.layers
        let l = list.remove(at: i)
        list.insert(l, at: to)
        list[to] = l.with(z: doc.zBetween(to > 0 ? list[to - 1] : nil, to + 1 < list.count ? list[to + 1] : nil))
        doc.setLayers(list)
    }

    /// Work off the main thread, with a line on the screen saying what it is.
    func background<T>(_ text: String, _ work: @escaping () -> T, _ done: @escaping (T) -> Void) {
        busyText = text
        view?.jobs += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let r = work()
            DispatchQueue.main.async {
                self.view?.jobs -= 1
                self.busyText = nil
                done(r)
            }
        }
    }

    /// The layer painted into the one under it, as it shows (its mode, opacity and clipping).
    func mergeDown() {
        let i = layerIndex
        guard i > 0 else { return }
        let d = doc, below = d.layers[i - 1], top = d.layers[i]
        if below.locked || top.locked { app.show(tr("图层已锁定")); return }
        background(tr("正在合并…"), { () -> [Int: Tile] in
            var out: [Int: Tile] = [:]
            let pair = [below.with(opacity: 1, blend: .normal, visible: true, clip: false), top.with(visible: true)]
            for k in Set(below.tiles.keys).union(top.tiles.keys) {
                var buf = [UInt32](repeating: 0, count: TILE_PX)
                compositeTile(pair, k, &buf)
                if buf.contains(where: { $0 != 0 }) { out[k] = Tile(buf) }
            }
            return out
        }, { [self] out in
            guard d === doc, let bi = d.layers.firstIndex(where: { $0 === below }), let ti = d.layers.firstIndex(where: { $0 === top }) else { return }
            var list = d.layers
            list[bi] = list[bi].with(tiles: out)
            list.remove(at: ti)
            d.setLayers(list)
            layerLid = below.lid
        })
    }

    func selectContents() {
        let l = layer, w = doc.w, h = doc.h
        background(tr("正在选取…"), { () -> PaintSelection in
            let s = PaintSelection(w, h)
            for (k, t) in l.tiles {
                let px = t.px, bx = tileX(k) * TILE, by = tileY(k) * TILE
                for i in 0..<TILE_PX where px[i] >> 24 > 0 { s.set(bx + i % TILE, by + i / TILE, Int(px[i] >> 24)) }
            }
            return s
        }, { [self] s in
            selection = s.empty ? nil : s
            pickTool("select")
        })
    }

    /// The selection filled with the colour in hand, on the layer painted on.
    func fillSelected() {
        guard let sel = selection else { return }
        let l = layer
        if l.locked { app.show(tr("图层已锁定")); return }
        func ch(_ v: Double) -> Int { min(255, max(0, Int(v * 255 + 0.5))) }
        let px = argb(ch(color[0]), ch(color[1]), ch(color[2])), d = doc
        background(tr("正在填充…"), { Filters.apply(l.tiles, d.w, d.h, sel) { [UInt32](repeating: px, count: $0.count) } }, { [self] tiles in
            put(tiles, on: l, in: d)
            rememberColor(color)
        })
    }

    /// New tiles for a layer, if it is still as it was when they were worked out.
    func put(_ tiles: [Int: Tile], on l: Layer, in d: PaintDocument) {
        guard d === doc, let i = d.layers.firstIndex(where: { $0.lid == l.lid }), sameTiles(d.layers[i].tiles, l.tiles) else { return }
        d.setLayers(d.layers.enumerated().map { $0.offset == i ? $0.element.with(tiles: tiles) : $0.element })
        view?.captureFrame()
    }

    /// What is selected on the layer, as a new layer above it (taken off the layer, with `cut`).
    func copyToLayer(cut: Bool) {
        guard let sel = selection, let view else { return }
        let l = layer, d = doc
        if cut, l.locked { app.show(tr("图层已锁定")); return }
        let cutting = view.cutOut(l, sel)
        background(tr("正在处理…"), { () -> ([Int: Tile], [Int: Tile]) in
            let (px, rest) = cutting()
            return (tilesOf(px, d.w, d.h), rest)
        }, { [self] (tiles, rest) in
            guard d === doc, let i = d.layers.firstIndex(where: { $0.lid == l.lid }), sameTiles(d.layers[i].tiles, l.tiles) else { return }
            let nl = Layer(name: l.name + " " + tr("副本"), z: d.zBetween(d.layers[i], i + 1 < d.layers.count ? d.layers[i + 1] : nil), tiles: tiles)
            var list = d.layers
            list.insert(nl, at: i + 1)
            if cut { list[i] = list[i].with(tiles: rest) }
            d.setLayers(list)
            layerLid = nl.lid
        })
    }

    /// The whole canvas mirrored, every layer, as one step.
    func flipCanvas(_ horizontal: Bool) {
        guard view?.busy != true else { return }
        let d = doc, layers = d.layers, w = d.w, h = d.h
        background(tr("正在翻转…"), {
            layers.map { l -> Layer in
                if l.tiles.isEmpty { return l }
                let px = layerPixels(l.tiles, w, h)
                var f = [UInt32](repeating: 0, count: px.count)
                for y in 0..<h { for x in 0..<w { f[y * w + x] = horizontal ? px[y * w + (w - 1 - x)] : px[(h - 1 - y) * w + x] } }
                return l.with(tiles: tilesOf(f, w, h))
            }
        }, { [self] out in
            guard d === doc, sameLayers(d.layers, layers) else { return }
            selection = nil
            d.setLayers(out)
        })
    }

    /// A new size for the canvas: every layer cropped or extended around `anchor` (0…8), or (anchor -1) scaled.
    func resizeCanvas(_ nw: Int, _ nh: Int, _ anchor: Int) {
        guard view?.busy != true else { return }
        let d = doc, layers = d.layers, w = d.w, h = d.h
        let dx = anchor < 0 ? 0 : [0, (nw - w) / 2, nw - w][anchor % 3], dy = anchor < 0 ? 0 : [0, (nh - h) / 2, nh - h][anchor / 3]
        background(tr("正在调整画布…"), {
            layers.map { l -> Layer in
                if l.tiles.isEmpty { return l }
                let px = layerPixels(l.tiles, w, h)
                var n = [UInt32](repeating: 0, count: nw * nh)
                if anchor < 0 {
                    let sx = Double(w) / Double(nw), sy = Double(h) / Double(nh)
                    for y in 0..<nh { for x in 0..<nw { n[y * nw + x] = sample(px, w, h, (Double(x) + 0.5) * sx, (Double(y) + 0.5) * sy) } }
                } else {
                    for y in max(0, dy)..<max(max(0, dy), min(nh, h + dy)) {
                        for x in max(0, dx)..<max(max(0, dx), min(nw, w + dx)) { n[y * nw + x] = px[(y - dy) * w + x - dx] }
                    }
                }
                return l.with(tiles: tilesOf(n, nw, nh))
            }
        }, { [self] out in
            guard d === doc, sameLayers(d.layers, layers) else { return }
            selection = nil
            d.setCanvas(w: nw, h: nh, layers: out)
            symmetry.cx = Double(nw) / 2; symmetry.cy = Double(nh) / 2
            rulerOn = false
            ruler = nil
            view?.fit()
        })
    }

    func toggle(_ p: String) { panel = panel == p ? nil : p }

    func pickTool(_ t: String) {
        // A brush tool tapped again opens its brushes.
        if tool == t, isBrushTool { toggle("brush"); return }
        if transformActive, t != "transform" { view?.applyTransform() }
        tool = t
        if panel == "brush" { panel = nil }
        picking = nil
        if t == "transform" { view?.startTransform() }
    }
}

/// Whether two layers hold the very same tiles (tiles are never changed in place).
func sameTiles(_ a: [Int: Tile], _ b: [Int: Tile]) -> Bool {
    a.count == b.count && a.allSatisfy { k, t in b[k] === t }
}

func sameLayers(_ a: [Layer], _ b: [Layer]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0 === $1 } }
