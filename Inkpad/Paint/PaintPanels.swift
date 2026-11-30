import SwiftUI

private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

/// A label, a slider and what it stands at, on one line.
struct SliderRow: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let shown: String
    let set: (Double) -> Void

    init(_ label: String, _ value: Double, _ range: ClosedRange<Double>, _ shown: String, _ set: @escaping (Double) -> Void) {
        self.label = label; self.value = value; self.range = range; self.shown = shown; self.set = set
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(tr(label)).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.8).frame(width: 92, alignment: .leading)
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value)) }, set: set), in: range).tint(Theme.accent)
            Text(shown).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
        }
    }
}

private struct Heading<End: View>: View {
    let text: String
    @ViewBuilder var end: End

    var body: some View {
        HStack {
            Text(tr(text)).font(.system(size: 18, weight: .bold))
            Spacer()
            end
        }
    }
}

private struct SmallButtonStyle: ButtonStyle {
    var accent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: accent ? .semibold : .regular))
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .foregroundStyle(accent ? Color.white : Theme.ink)
            .background(accent ? Theme.accent : Color.primary.opacity(0.08), in: Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
    }
}

/// A row that can be the chosen one.
private struct PickRow<Content: View>: View {
    let chosen: Bool
    let pick: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) { content }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(chosen ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A group of rows on a faint card, as settings lists are drawn.
private struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4) }
            VStack(spacing: 0) { content }
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

/// One row of a group: an icon, what it does, and something at its end.
private struct CardRow<End: View>: View {
    let icon: String?
    let text: String
    var enabled = true
    var action: (() -> Void)?
    @ViewBuilder var end: End

    var body: some View {
        let row = HStack(spacing: 12) {
            if let icon { PIcon(icon).foregroundStyle(.primary.opacity(0.75)) }
            Text(tr(text)).font(.system(size: 14)).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            end
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.35)
        if let action { Button(action: action) { row }.buttonStyle(.plain).disabled(!enabled) } else { row }
    }
}

extension CardRow where End == EmptyView {
    init(_ icon: String?, _ text: String, enabled: Bool = true, _ action: @escaping () -> Void) {
        self.init(icon: icon, text: text, enabled: enabled, action: action) { EmptyView() }
    }
}

private func toggleRow(_ icon: String, _ text: String, _ on: Binding<Bool>, enabled: Bool = true) -> some View {
    CardRow(icon: icon, text: text, enabled: enabled) { Toggle("", isOn: on).labelsHidden().tint(Theme.accent).disabled(!enabled) }
}

// MARK: - brushes

struct BrushPanel: View {
    @ObservedObject var ui: PaintUi
    @State private var more = false

    var body: some View {
        let t = ui.isBrushTool ? ui.tool : "paint"
        let b = ui.brush(t)
        Heading(text: ["erase": "橡皮擦", "smudge": "涂抹工具", "blur": "模糊工具"][t] ?? "笔刷") {
            Button(tr("恢复默认")) { ui.resetBrush() }.buttonStyle(SmallButtonStyle())
        }
        // The presets, each with a stroke of itself.
        VStack(spacing: 2) {
            ForEach(ui.brushes.filter { $0.kind == Brush.kindOf(t) }, id: \.id) { p in
                PickRow(chosen: p.id == b.id, pick: { ui.chooseBrush(p.id, t) }) {
                    Text(tr(p.name)).font(.system(size: 14, weight: p.id == b.id ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8).frame(width: 108, alignment: .leading)
                    BrushStroke(brush: p)
                }
            }
        }
        if b.id == Brush.strokeEraser {
            // The stroke eraser has nothing to set but its size: it takes whole strokes.
            Caption(tr("碰到哪一笔就整笔擦掉，适合擦辅助线。只擦这次打开后、在当前图层画的笔画。"))
            Divider()
            SliderRow("大小", b.size, 2...80, "\(Int(b.size)) px") { ui.setSize($0.rounded()) }
        } else {
            Divider()
            SliderRow("大小", log(max(1, b.size)) / log(1000), 0...1, "\(Int(b.size)) px") { ui.setSize(min(1000, max(1, exp($0 * log(1000)).rounded()))) }
            row("不透明度", \.opacity, 0.01...1, b)
            row("硬度", \.hardness, 0...1, b)
            row("流量", \.flow, 0.01...1, b)
            Button { more.toggle() } label: {
                HStack {
                    Text(tr("高级设置")).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Icon("chevron", 16).rotationEffect(.degrees(more ? 180 : 0))
                }
                .contentShape(Rectangle())
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            if more { advanced(b) }
        }
    }

    private func row(_ label: String, _ key: WritableKeyPath<Brush, Double>, _ range: ClosedRange<Double>, _ b: Brush) -> some View {
        SliderRow(label, b[keyPath: key], range, pct(b[keyPath: key])) { v in ui.changeBrush { $0[keyPath: key] = v } }
    }

    private func sub(_ text: String) -> some View { Text(tr(text)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }

    private func flag(_ label: String, _ key: WritableKeyPath<Brush, Bool>, _ b: Brush) -> some View {
        Toggle(isOn: Binding(get: { b[keyPath: key] }, set: { v in ui.changeBrush { $0[keyPath: key] = v } })) { Text(tr(label)).font(.system(size: 14)) }.tint(Theme.accent)
    }

    @ViewBuilder
    private func advanced(_ b: Brush) -> some View {
        Group {
            sub("笔触")
            row("防抖", \.stabilizer, 0...1, b)
            row("笔锋", \.taper, 0...1, b)
            row("间距", \.spacing, 0.02...1, b)
            row("最小大小", \.minSize, 0...1, b)
            row("散布", \.scatter, 0...2, b)
            sub("笔尖形状")
            row("圆度", \.roundness, 0.1...1, b)
            SliderRow("角度", b.angle, 0...180, "\(Int(b.angle))°") { v in ui.changeBrush { $0.angle = v } }
            flag("跟随笔画方向", \.followAngle, b)
        }
        Group {
            sub("压感与倾斜")
            row("压力→大小", \.sizePressure, 0...1, b)
            row("压力→透明", \.opacityPressure, 0...1, b)
            row("倾斜→笔形", \.tilt, 0...1, b)
            sub("质感")
            row("纹理", \.grain, 0...1, b)
            if b.kind == "paint" {
                row("混色", \.mixing, 0...1, b)
                row("湿边", \.wetEdge, 0...1, b)
            }
            flag("叠加（不封顶）", \.buildup, b)
        }
    }
}

/// A short S painted with the brush itself (by the same engine as the canvas), to tell the presets apart.
private struct BrushStroke: View {
    let brush: Brush
    @Environment(\.colorScheme) private var scheme
    @State private var image: CGImage?
    private static var made: [String: CGImage] = [:]

    var body: some View {
        ZStack { if let image { Image(decorative: image, scale: 2).resizable().scaledToFit() } }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .task(id: key) { await draw() }
    }

    private var key: String { "\(brush)\(scheme)" }

    private func draw() async {
        if let hit = Self.made[key] { image = hit; return }
        let b = brush, k = key, c: [Double] = scheme == .dark ? [1, 1, 1] : [0.12, 0.12, 0.14]
        let made = await Task.detached { brushPreview(b, c) }.value
        guard k == key else { return }
        if Self.made.count < 200 { Self.made[k] = made }
        image = made
    }
}

private func brushPreview(_ b: Brush, _ color: [Double]) -> CGImage? {
    let w = 360, h = 64
    let s = Surface(w, h, [:])
    if b.id == Brush.strokeEraser {
        // Two crossing strokes, one of them taken away whole (left as a faint trace).
        for (k, alpha) in [(0, 1.0), (1, 0.18)] {
            var pen = Brush.preset("gpen")
            pen.size = 4; pen.hardness = 1; pen.spacing = 0.05; pen.sizePressure = 0; pen.opacity = alpha; pen.stabilizer = 0; pen.taper = 0
            let p = Painter(s, s.commit(), pen, color, nil, nil, false)
            for i in 0...60 {
                let t = Double(i) / 60
                p.add(Sample(x: Double(w) * (0.05 + 0.9 * t), y: Double(h) / 2 + (k == 0 ? 1 : -1) * sin(t * .pi * 2) * Double(h) * 0.28, p: 1))
            }
            p.finish()
        }
    } else {
        // Every brush shows the mark it makes (an eraser's, a smudge's: the shape of what it takes or moves).
        var m = b
        m.size = min(24, max(5, b.size))
        m.stabilizer = 0
        m.kind = "paint"
        m.mixing = 0
        if b.kind != "paint" { m.opacity = max(0.55, b.opacity) }
        if b.kind == "blur" || b.kind == "smudge" { m.flow = max(0.35, b.flow) }
        let p = Painter(s, s.commit(), m, color, nil, nil, false)
        for i in 0...90 {
            let t = Double(i) / 90
            p.add(Sample(x: Double(w) * (0.05 + 0.9 * t), y: Double(h) / 2 + sin(t * .pi * 2) * Double(h) * 0.22, p: 0.25 + 0.75 * sin(t * .pi)))
        }
        p.finish()
    }
    return cgImage(layerPixels(s.commit(), w, h), w, h)
}

// MARK: - layers

struct LayersPanel: View {
    @ObservedObject var ui: PaintUi
    let rename: () -> Void

    var body: some View {
        let layers = ui.doc.layers
        let idx = ui.layerIndex
        let cur = layers[idx]
        Heading(text: "图层面板") {
            HStack(spacing: 0) {
                tool("plus", "添加图层") { ui.addLayer() }
                tool("duplicate", "复制图层") { ui.duplicateLayer() }
                tool("merge", "向下合并", idx > 0) { ui.mergeDown() }
                tool("trash", "删除图层", layers.count > 1, danger: true) { ui.deleteLayer() }
            }
        }
        // The top layer first, as painting apps list them.
        VStack(spacing: 4) {
            ForEach(layers.reversed(), id: \.lid) { l in
                LayerRow(ui: ui, layer: l, index: layers.firstIndex { $0.lid == l.lid } ?? 0, chosen: l.lid == cur.lid, rename: rename)
            }
        }
        Card(title: cur.name) {
            SliderRow("不透明度", cur.opacity, 0...1, pct(cur.opacity)) { v in ui.setLayer(idx, live: true) { $0.with(opacity: v) } }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            CardRow(icon: nil, text: "混合模式") {
                Dropdown(options: Blend.allCases.map { tr($0.label) }, index: Binding(get: { Blend.allCases.firstIndex(of: cur.blend) ?? 0 }, set: { k in ui.setLayer(idx) { $0.with(blend: Blend.allCases[k]) } }))
            }
            toggleRow("clip", "剪贴蒙版", Binding(get: { cur.clip }, set: { v in ui.setLayer(idx) { $0.with(clip: v) } }), enabled: idx > 0)
            toggleRow("alpha", "锁定透明", Binding(get: { cur.alphaLock }, set: { v in ui.setLayer(idx) { $0.with(alphaLock: v) } }))
        }
        Card {
            CardRow("rename", "重命名", rename)
            CardRow("up", "上移", enabled: idx < layers.count - 1) { ui.moveLayer(1) }
            CardRow("down", "下移", enabled: idx > 0) { ui.moveLayer(-1) }
            CardRow("select", "选取内容") { ui.selectContents() }
            CardRow("eraser", "清空图层") {
                if cur.locked { ui.app.show(tr("图层已锁定")) } else { ui.setLayer(idx) { $0.with(tiles: [:]) } }
            }
        }
    }

    private func tool(_ icon: String, _ label: String, _ enabled: Bool = true, danger: Bool = false, _ fn: @escaping () -> Void) -> some View {
        Button(action: fn) { PIcon(icon).foregroundStyle(danger ? Theme.danger : Theme.ink) }
            .buttonStyle(PillButtonStyle())
            .disabled(!enabled)
            .accessibilityLabel(tr(label))
    }
}

private struct LayerRow: View {
    @ObservedObject var ui: PaintUi
    let layer: Layer
    let index: Int
    let chosen: Bool
    let rename: () -> Void
    @State private var thumb: CGImage?

    private var extra: String {
        [layer.blend != .normal ? tr(layer.blend.label) : nil, layer.opacity < 1 ? pct(layer.opacity) : nil,
         layer.alphaLock ? tr("锁定透明") : nil, layer.clip ? tr("剪贴") : nil].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            if layer.clip { Capsule().fill(Theme.accent).frame(width: 3, height: 36) }
            ZStack {
                Color(white: 0.91)
                if let thumb { Image(decorative: thumb, scale: 1).resizable().scaledToFit() }
            }
            .frame(width: 52, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.15), lineWidth: 1))
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name).font(.system(size: 14, weight: chosen ? .semibold : .regular)).lineLimit(1)
                if !extra.isEmpty { Text(extra).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Button { ui.setLayer(index) { $0.with(locked: !layer.locked) } } label: {
                PIcon("lock", 18).foregroundStyle(layer.locked ? Theme.accent : Color.primary.opacity(0.3))
            }
            .buttonStyle(PillButtonStyle())
            .accessibilityLabel(tr("锁定"))
            Button { ui.setLayer(index) { $0.with(visible: !layer.visible) } } label: {
                PIcon(layer.visible ? "eye" : "eye_off", 18).foregroundStyle(Color.primary.opacity(layer.visible ? 0.8 : 0.35))
            }
            .buttonStyle(PillButtonStyle())
            .accessibilityLabel(tr("显示"))
        }
        .padding(6)
        .background(chosen ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            if chosen { return }
            if ui.transformActive { ui.view?.applyTransform() }
            ui.layerLid = layer.lid
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { ui.layerLid = layer.lid; rename() })
        .task(id: ObjectIdentifier(layer)) {
            try? await Task.sleep(nanoseconds: 120_000_000)
            if Task.isCancelled { return }
            let l = layer, d = ui.doc, w = d.w, h = d.h
            let paper = d.transparent ? argb(255, 255, 255) : d.paperPixel
            thumb = await Task.detached {
                let (px, tw, th) = thumbnail([l.with(opacity: 1, blend: .normal, visible: true, clip: false)], w, h, paper, 104)
                return cgImage(px, tw, th)
            }.value
        }
    }
}

// MARK: - adjustments

struct AdjustPanel: View {
    @ObservedObject var ui: PaintUi
    @State private var kind = "blur"
    @State private var values: [String: Double] = [:]
    @State private var result: [Int: Tile]?
    @State private var basis: Layer?
    @State private var original = false

    private func v(_ k: String, _ d: Double) -> Double { values[k] ?? d }
    private func slider(_ label: String, _ k: String, _ d: Double, _ range: ClosedRange<Double>, _ shown: (Double) -> String = pct) -> some View {
        SliderRow(label, v(k, d), range, shown(v(k, d))) { values[k] = $0 }
    }

    private static let about = [
        "blur": "让整个图层（或选区内）一起变柔和，用来虚化背景、柔化阴影。只想模糊一小块，请用工具栏里的模糊笔。",
        "sharpen": "让边缘和细节更清楚。", "hsb": "整体改变颜色、鲜艳程度和明暗。", "curves": "细调明暗和对比度：拖高变亮，拖低变暗。",
        "balance": "让阴影、中间调、高光偏冷或偏暖。", "invert": "颜色反转，像底片。", "gray": "变成黑白。", "noise": "加上细小的颗粒。",
    ]

    var body: some View {
        Heading(text: "调整") {
            Dropdown(options: Filters.list.map { tr($0.1) }, index: Binding(get: { Filters.list.firstIndex { $0.0 == kind } ?? 0 }, set: {
                kind = Filters.list[$0].0
                values = [:]
                result = nil
                ui.view?.preview(0, nil)
            }))
        }
        Caption(tr(Self.about[kind] ?? ""))
        // What it works on, said plainly.
        HStack(spacing: 6) {
            PIcon("layers", 16).foregroundStyle(Theme.accent)
            Text(trf(ui.selection != nil ? "作用于：图层「%s」的选区内" : "作用于：整个图层「%s」", ui.layer.name)).font(.system(size: 13))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        controls
        HStack(spacing: 8) {
            Button(tr("对比原图")) {
                original.toggle()
                ui.view?.preview(ui.layerIndex, original ? nil : result)
            }
            .buttonStyle(SmallButtonStyle(accent: original))
            .disabled(result == nil)
            Spacer()
            Button(tr("取消")) { ui.panel = nil }.buttonStyle(SmallButtonStyle())
            Button(tr("应用")) { apply() }.buttonStyle(SmallButtonStyle(accent: true)).disabled(result == nil)
        }
        .task(id: trigger) { await work() }
    }

    private var trigger: String {
        let set = values.keys.sorted().map { "\($0)\(values[$0] ?? 0)" }.joined()
        let sel: Int = ui.selection.map { ObjectIdentifier($0).hashValue } ?? 0
        return kind + set + ui.layer.lid + String(sel)
    }

    @ViewBuilder
    private var controls: some View {
        switch kind {
        case "blur": slider("半径", "r", 4, 0.5...60) { String(format: "%.1f", $0) }
        case "sharpen":
            slider("半径", "r", 2, 0.5...20) { String(format: "%.1f", $0) }
            slider("数量", "a", 0.8, 0...3)
        case "hsb":
            slider("色相", "h", 0, -0.5...0.5) { "\(Int($0 * 360))°" }
            slider("饱和度", "s", 0, -1...1)
            slider("亮度", "b", 0, -1...1)
        case "curves":
            Caption(tr("拖动曲线上的点"))
            CurveEditor(ys: [v("c1", 0.25), v("c2", 0.5), v("c3", 0.75)]) { i, y in values["c\(i + 1)"] = y }
        case "balance":
            ForEach([("s", "阴影"), ("m", "中间调"), ("h", "高光")], id: \.0) { k, name in
                Text(tr(name)).font(.system(size: 13, weight: .semibold))
                slider("青 ↔ 红", k + "r", 0, -1...1)
                slider("品红 ↔ 绿", k + "g", 0, -1...1)
                slider("黄 ↔ 蓝", k + "b", 0, -1...1)
            }
        case "noise": slider("数量", "a", 0.1, 0...1)
        default: EmptyView()
        }
    }

    /// The preview follows the sliders, made off the main thread a moment after they stop.
    private func work() async {
        try? await Task.sleep(nanoseconds: 160_000_000)
        if Task.isCancelled { return }
        let l = ui.layer, sel = ui.selection, w = ui.doc.w, h = ui.doc.h, kind = kind, vals = values
        let tiles = await Task.detached { () -> [Int: Tile] in
            func v(_ k: String, _ d: Double) -> Double { vals[k] ?? d }
            return Filters.apply(l.tiles, w, h, sel) { px in
                switch kind {
                case "blur": return Filters.blur(px, w, h, v("r", 4))
                case "sharpen": return Filters.sharpen(px, w, h, v("r", 2), v("a", 0.8))
                case "hsb": return Filters.hsb(px, v("h", 0) * 360, v("s", 0), v("b", 0))
                case "curves": return Filters.curves(px, Filters.curveTable([[0, 0], [0.25, v("c1", 0.25)], [0.5, v("c2", 0.5)], [0.75, v("c3", 0.75)], [1, 1]]))
                case "balance": return Filters.balance(px, [v("sr", 0), v("sg", 0), v("sb", 0)], [v("mr", 0), v("mg", 0), v("mb", 0)], [v("hr", 0), v("hg", 0), v("hb", 0)])
                case "invert": return Filters.invert(px)
                case "gray": return Filters.gray(px)
                case "noise": return Filters.noise(px, w, v("a", 0.1))
                default: return px
                }
            }
        }.value
        if Task.isCancelled || ui.panel != "adjust" { return }
        result = tiles
        basis = l
        original = false
        ui.view?.preview(ui.layerIndex, tiles)
    }

    private func apply() {
        guard let r = result, let l = basis else { return }
        if ui.layer.locked { ui.app.show(tr("图层已锁定")); return }
        ui.view?.preview(0, nil)
        ui.put(r, on: l, in: ui.doc)
        ui.panel = nil
    }
}

/// Three points on the diagonal to drag up and down: shadows, midtones, highlights.
private struct CurveEditor: View {
    let ys: [Double]
    let set: (Int, Double) -> Void
    @State private var which: Int?

    private func draw(_ c: GraphicsContext, _ size: CGSize) {
        let w = Double(size.width), h = Double(size.height)
        for i in 1...3 {
            let f = Double(i) / 4
            var grid = Path()
            grid.move(to: CGPoint(x: w * f, y: 0)); grid.addLine(to: CGPoint(x: w * f, y: h))
            grid.move(to: CGPoint(x: 0, y: h * f)); grid.addLine(to: CGPoint(x: w, y: h * f))
            c.stroke(grid, with: .color(.primary.opacity(0.1)))
        }
        var pts: [[Double]] = [[0, 0]]
        for (i, y) in ys.enumerated() { pts.append([Double(i + 1) / 4, y]) }
        pts.append([1, 1])
        let table = Filters.curveTable(pts)
        var p = Path()
        for x in 0...255 {
            let q = CGPoint(x: w * Double(x) / 255, y: h * (1 - Double(table[x]) / 255))
            if x == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        c.stroke(p, with: .color(Theme.accent), lineWidth: 2)
        for (i, y) in ys.enumerated() {
            let r = CGRect(x: w * Double(i + 1) / 4 - 6, y: h * (1 - y) - 6, width: 12, height: 12)
            c.fill(Path(ellipseIn: r), with: .color(Theme.accent))
        }
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            Canvas { c, size in draw(c, size) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { e in
                let i = which ?? min(2, max(0, Int((e.startLocation.x / w * 4).rounded()) - 1))
                which = i
                let y = Double(1 - e.location.y / h)
                set(i, min(1, max(0, y)))
            }.onEnded { _ in which = nil })
        }
        .aspectRatio(1.4, contentMode: .fit)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - symmetry and rulers

struct SymmetryPanel: View {
    @ObservedObject var ui: PaintUi

    var body: some View {
        let s = ui.symmetry
        Heading(text: "对称") { Toggle("", isOn: $ui.symmetryOn).labelsHidden().tint(Theme.accent) }
        VStack(spacing: 2) {
            ForEach(Symmetry.kinds, id: \.0) { k, label in
                let chosen = ui.symmetryOn && s.kind == k
                PickRow(chosen: chosen, pick: { ui.symmetry.kind = k; ui.symmetryOn = true }) {
                    SymmetryPicture(kind: k, count: s.count)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tr(label)).font(.system(size: 14, weight: chosen ? .semibold : .regular))
                        Text(tr(Symmetry.notes[k] ?? "")).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if chosen { Icon("check_circle", 18).foregroundStyle(Theme.accent) }
                }
            }
        }
        if s.kind == "radial" || s.kind == "kaleido" {
            SliderRow("份数", Double(s.count), 2...16, "\(s.count)") { ui.symmetry.count = Int($0.rounded()) }
        }
        SliderRow("角度", s.angle, 0...180, "\(Int(s.angle))°") { ui.symmetry.angle = $0 }
        HStack {
            Button(tr(ui.editingGuide == "symmetry" ? "完成调整" : "拖动对称轴")) {
                let on = ui.editingGuide != "symmetry"
                ui.symmetryOn = true
                // With the panel gone the handles can be reached.
                ui.panel = nil
                ui.editingGuide = on ? "symmetry" : nil
            }
            .buttonStyle(SmallButtonStyle(accent: ui.editingGuide == "symmetry"))
            Button(tr("居中")) {
                var n = s
                n.cx = Double(ui.doc.w) / 2; n.cy = Double(ui.doc.h) / 2; n.angle = 0
                ui.symmetry = n
            }
            .buttonStyle(SmallButtonStyle())
        }
    }
}

/// A small mark (a hook, so that turned and mirrored copies look different) drawn through a kind of symmetry.
private struct SymmetryPicture: View {
    let kind: String
    let count: Int

    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height
            var sym = Symmetry(cx: w / 2, cy: h / 2)
            sym.kind = kind
            sym.count = min(8, max(2, count))
            for g in sym.guides(w) {
                c.stroke(Path { $0.move(to: CGPoint(x: g[0], y: g[1])); $0.addLine(to: CGPoint(x: g[2], y: g[3])) }, with: .color(Theme.accent.opacity(0.5)))
            }
            let hook = (0...12).map { i -> CGPoint in
                let t = Double(i) / 12
                return CGPoint(x: w * (0.58 + 0.16 * t * t), y: h * (0.42 - 0.28 * t + 0.1 * t * t * t))
            }
            for m in sym.maps() {
                var p = Path()
                p.addLines(hook.map { CGPoint(x: m.x($0.x, $0.y), y: m.y($0.x, $0.y)) })
                c.stroke(p, with: .color(.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
        .frame(width: 40, height: 40)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct RulerPanel: View {
    @ObservedObject var ui: PaintUi
    @State private var chosen = "line"

    private func isOn(_ k: String) -> Bool {
        guard ui.rulerOn, let r = ui.ruler else { return false }
        return k.hasPrefix("perspective") ? r.kind == "perspective" && k.hasSuffix("\(r.pts.count)") : r.kind == k
    }

    var body: some View {
        Heading(text: "尺规") {
            Toggle("", isOn: Binding(get: { ui.rulerOn }, set: { on in
                if on, ui.ruler == nil { ui.ruler = Ruler.standard("line", ui.doc.w, ui.doc.h) }
                ui.rulerOn = on
            })).labelsHidden().tint(Theme.accent)
        }
        Caption(tr("打开后笔画会贴着尺子画"))
        Card {
            ForEach(Ruler.kinds, id: \.0) { k, label in
                CardRow(icon: nil, text: label, action: { ui.ruler = Ruler.standard(k, ui.doc.w, ui.doc.h); ui.rulerOn = true }) {
                    if isOn(k) { Icon("check_circle", 18).foregroundStyle(Theme.accent) }
                }
            }
        }
        Button(tr(ui.editingGuide == "ruler" ? "完成调整" : "拖动尺子的控制点")) {
            let on = ui.editingGuide != "ruler"
            ui.rulerOn = true
            ui.panel = nil
            ui.editingGuide = on ? "ruler" : nil
        }
        .buttonStyle(SmallButtonStyle(accent: ui.editingGuide == "ruler"))
        .disabled(ui.ruler == nil)
    }
}

// MARK: - reference pictures

struct RefPanel: View {
    @ObservedObject var ui: PaintUi
    let add: () -> Void

    var body: some View {
        let refs = ui.doc.refs
        Heading(text: "参考图") { Button(tr("添加图片"), action: add).buttonStyle(SmallButtonStyle()) }
        if refs.isEmpty { Caption(tr("参考图浮在画面上方，可以拖动、缩放，也可以从中取色。参考图随画作保存，但不会被导出。")) }
        Toggle(isOn: $ui.showRef) { Text(tr("显示参考窗口")).font(.system(size: 14)) }.tint(Theme.accent)
        ForEach(Array(refs.enumerated()), id: \.element.id) { i, r in
            PickRow(chosen: i == ui.refIndex, pick: { ui.refIndex = i; ui.showRef = true }) {
                if let img = r.data.image {
                    Image(uiImage: img).resizable().scaledToFill().frame(width: 64, height: 48).clipShape(RoundedRectangle(cornerRadius: 5))
                }
                Text(tr("参考图") + " \(i + 1)").font(.system(size: 14))
                Spacer(minLength: 0)
                Button { ui.doc.removeRef(r); ui.refIndex = 0; ui.objectWillChange.send() } label: { PIcon("trash", 18).foregroundStyle(Theme.danger) }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel(tr("删除"))
            }
        }
    }
}

// MARK: - canvas and the rest

struct MorePanel: View {
    @ObservedObject var ui: PaintUi
    let canvasSize: () -> Void
    let timelapse: () -> Void
    let exportVideo: () -> Void

    var body: some View {
        let doc = ui.doc
        Card(title: tr("画布")) {
            CardRow(icon: "canvas", text: "画布大小", action: canvasSize) { Text(verbatim: "\(doc.w) × \(doc.h)").font(.system(size: 13)).foregroundStyle(.secondary) }
            CardRow("flip", "水平翻转画布") { ui.flipCanvas(true) }
            CardRow("flipv", "垂直翻转画布") { ui.flipCanvas(false) }
            toggleRow("alpha", "透明背景", Binding(get: { doc.transparent }, set: { doc.setCanvas(transparent: $0) }))
        }
        if !doc.transparent {
            Card(title: tr("纸张")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ForEach(paintPapers, id: \.self) { hex in
                            let c = Colors.parseHex(hex)!
                            PaperDot(color: c, on: Colors.hex(doc.bg) == hex) { doc.setCanvas(bg: c) }
                        }
                    }
                    Dropdown(options: PaperTexture.kinds.map { tr($0.1) }, index: Binding(get: { PaperTexture.kinds.firstIndex { $0.0 == doc.paper } ?? 0 }, set: { doc.setCanvas(paper: PaperTexture.kinds[$0].0) }))
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        Card(title: tr("视图")) {
            CardRow("fit_all", "适合屏幕") { ui.view?.fit() }
            CardRow("search", "实际大小（100%）") { ui.view?.actualSize() }
            CardRow("flip", "镜像视图") { ui.view?.flip() }
            CardRow("expand", "全屏") { ui.panel = nil; ui.fullscreen = true }
        }
        Card(title: tr("缩时录像")) {
            toggleRow("film", "录制绘画过程", $ui.record)
            CardRow(icon: "play", text: "播放", enabled: !doc.frames.isEmpty, action: timelapse) { Text(trf("%d 帧", doc.frames.count)).font(.system(size: 13)).foregroundStyle(.secondary) }
            CardRow("export", "导出视频", enabled: doc.frames.count > 1, exportVideo)
            CardRow("trash", "清除录像", enabled: !doc.frames.isEmpty) { doc.frames = []; doc.touch() }
        }
        Card(title: tr("输入")) {
            toggleRow("hand", "手指也能使用工具（没有笔时打开）", $ui.fingerPaint)
            toggleRow("shapes", "画完按住，变成规整图形", $ui.quickShape)
            toggleRow("rotate_cw", "双指旋转画布", $ui.rotateView)
            SliderRow("压感曲线", ui.pressureCurve, 0.3...3, String(format: "%.1f", ui.pressureCurve)) { ui.pressureCurve = $0 }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
        Caption(tr("两指点按撤销，三指点按重做，四指点按全屏；手指长按取色。"))
    }
}

let paintPapers = ["#FFFFFF", "#F7F1E3", "#FFF8E7", "#E8E8E8", "#2B2B2B", "#000000"]

struct PaperDot: View {
    let color: [Double]
    let on: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            Circle().fill(RGB(color).color).frame(width: 32, height: 32)
                .overlay(Circle().strokeBorder(on ? Theme.accent : Color.primary.opacity(0.2), lineWidth: on ? 3 : 1))
        }
        .buttonStyle(.plain)
    }
}
