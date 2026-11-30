import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct PaintHost: UIViewRepresentable {
    let view: PaintView
    func makeUIView(context: Context) -> PaintView { view }
    func updateUIView(_ v: PaintView, context: Context) {}
}

private struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// The painting screen: the editor's blue header and floating pills round a canvas of pixels
/// (K:paint/PaintScreen.kt).
struct PaintScreen: View {
    @ObservedObject var session: PaintSession
    @ObservedObject var ui: PaintUi
    @EnvironmentObject var app: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }

    @State private var shared: SharedFile?
    @State private var asking: Ask?
    @State private var askText = ""
    @State private var pickRef = false
    @State private var refItem: PhotosPickerItem?

    private enum Ask: String, Identifiable { case painting, layer; var id: String { rawValue } }

    init(session: PaintSession) {
        self.session = session
        ui = session.ui
    }

    private var doc: PaintDocument { session.doc }

    var body: some View {
        VStack(spacing: 0) {
            if !ui.fullscreen { header }
            ZStack {
                PaintHost(view: session.view).ignoresSafeArea(.container, edges: .bottom)
                if ui.fullscreen { leaveFullscreen } else { floating }
                if ui.showRef, !doc.refs.isEmpty { RefWindow(ui: ui) }
                if let t = ui.busyText { StatusPill(text: t).allowsHitTesting(false) }
            }
            .background { shortcuts }
        }
        .background(Color(Theme.canvasUI))
        .statusBarHidden()
        .sheet(item: $shared) { ShareSheet(items: [$0.url]) }
        .photosPicker(isPresented: $pickRef, selection: $refItem, matching: .images)
        .onChange(of: refItem) { _, item in
            guard let item else { return }
            refItem = nil
            Task { await addRef(item) }
        }
        .alert(tr(asking == .layer ? "图层名称" : "重命名"), isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { a in
            TextField(tr("名称"), text: $askText)
            Button(tr("取消"), role: .cancel) {}
            Button(tr("确定")) { answer(a) }
        }
    }

    private func ask(_ a: Ask) {
        askText = a == .layer ? ui.layer.name : session.title
        asking = a
    }

    private func answer(_ a: Ask) {
        let name = askText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if a == .layer {
            ui.setLayer(ui.layerIndex) { $0.with(name: name) }
            return
        }
        ui.view?.finishStroke()
        session.save(wait: true)
        do {
            session.moved(to: try app.store.rename(session.url, name))
            doc.touch()   // the cover shows the name
        } catch {
            app.alert = error.localizedDescription
        }
    }

    private func addRef(_ item: PhotosPickerItem) async {
        // Kept as it came if the system can read it; anything else is not a picture.
        guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) else {
            app.show(tr("无法读取图片"))
            return
        }
        let plain = data.starts(with: [0x89, 0x50, 0x4e, 0x47]) || data.starts(with: [0xff, 0xd8])
        // Other devices cannot read HEIC: it goes in as a JPEG.
        doc.addRef(ImageData(plain ? data : img.jpegData(compressionQuality: 0.9) ?? data))
        ui.refIndex = doc.refs.count - 1
        ui.showRef = true
    }

    private func export(_ kind: PaintExport.Kind) {
        ui.view?.finishStroke()
        let job = PaintExport.job(kind, doc, session.title)
        ui.background(tr("正在导出…"), { Result { try job() } }, { r in
            switch r {
            case .success(let url): shared = SharedFile(url: url)
            case .failure(let e): app.alert = tr("导出失败") + "\n" + e.localizedDescription
            }
        })
    }

    private func canvasSize() {
        ui.panel = nil
        app.present(CanvasDialog(ui: ui), width: 420, height: nil)
    }

    private func leave() {
        ui.view?.finishStroke()
        app.closeEditor()
    }

    // MARK: header

    private var rule: some View { Rectangle().fill(.white.opacity(0.28)).frame(width: 1, height: 22).padding(.horizontal, 6) }

    private var header: some View {
        VStack(spacing: 0) {
            headerRow.modifier(ClearsWindowControls())
            if compact {
                ScrollView(.horizontal, showsIndicators: false) { toolGroup.padding(.horizontal, 8) }
                    .frame(height: 44)
                    .padding(.bottom, 4)
            }
        }
        .background(Theme.header.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.18)).frame(height: 1).offset(y: 1) }
        .zIndex(1)
    }

    private var headerRow: some View {
        HStack(spacing: 2) {
            Button { leave() } label: { Icon("home") }
                .buttonStyle(HeaderButtonStyle())
                .accessibilityLabel(tr("文稿库"))
            PopButton { close in
                MenuList(items: [
                    MenuItem(tr("重命名…"), "rename") { ask(.painting) },
                    MenuItem(tr("画布大小…"), "fit_all") { canvasSize() },
                    .line,
                    MenuItem(tr("立即保存"), "check_circle") {
                        session.save(wait: true)
                        app.show(tr("已保存"))
                    },
                ], close: close)
            } label: {
                HStack(spacing: 4) {
                    Text(session.title).font(.system(size: 16.5, weight: .semibold)).lineLimit(1)
                    Icon("chevron", 14)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: compact ? 92 : 200)
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(HeaderButtonStyle())
            .accessibilityLabel(tr("绘画版"))
            if !compact { rule }
            Spacer(minLength: 2)
            if !compact {
                ViewThatFits(in: .horizontal) {
                    toolGroup
                    ScrollView(.horizontal, showsIndicators: false) { toolGroup }
                }
                Spacer(minLength: 6)
            }
            if !compact {
                panelButton("symmetry", "symmetry", "对称", on: ui.symmetryOn)
                panelButton("ruler", "ruler", "尺规", on: ui.rulerOn)
                panelButton("ref", "image", "参考图", on: ui.showRef)
                rule
            }
            panelButton("layers", "layers", "图层面板")
            panelButton("adjust", "adjust", "调整")
            PopButton { close in
                MenuList(items: [
                    MenuItem(tr("导出为 PNG"), "image") { export(.png) },
                    MenuItem(tr("导出为 JPG"), "image") { export(.jpg) },
                    MenuItem(tr("导出为 PSD（保留图层）"), "duplicate") { export(.psd) },
                    .line,
                    MenuItem(tr("导出缩时视频"), "camera") { exportVideo() },
                    MenuItem(tr("分享绘画文件"), "cover") {
                        ui.view?.finishStroke()
                        session.save(wait: true)
                        DispatchQueue.main.async { shared = SharedFile(url: session.url) }
                    },
                ], close: close)
            } label: { Icon("share") }
                .buttonStyle(HeaderButtonStyle())
                .accessibilityLabel(tr("导出"))
            panelButton("more", "more", "更多")
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
    }

    private func exportVideo() {
        if doc.frames.count < 2 { app.show(tr("还没有录像")) } else { export(.mp4) }
    }

    private func panelButton(_ panel: String, _ icon: String, _ label: String, on: Bool = false) -> some View {
        Button { ui.toggle(panel) } label: { PIcon(icon) }
            .buttonStyle(HeaderButtonStyle(checked: on || ui.panel == panel))
            .accessibilityLabel(tr(label))
            .accessibilityIdentifier("paint-" + panel)
    }

    private var toolGroup: some View {
        HStack(spacing: 3) {
            ForEach(paintTools, id: \.0) { t, label in
                Button { ui.pickTool(t) } label: { PIcon(PaintIcons.tool(t)) }
                    .buttonStyle(HeaderButtonStyle(checked: ui.tool == t))
                    .accessibilityLabel(tr(label))
                    .accessibilityIdentifier("paint-tool-" + t)
            }
            if compact {
                Rectangle().fill(.white.opacity(0.28)).frame(width: 1, height: 22).padding(.horizontal, 4)
                panelButton("symmetry", "symmetry", "对称", on: ui.symmetryOn)
                panelButton("ruler", "ruler", "尺规", on: ui.rulerOn)
                panelButton("ref", "image", "参考图", on: ui.showRef)
            }
        }
        .padding(3)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    // MARK: bars floating over the canvas

    private var leaveFullscreen: some View {
        VStack {
            HStack {
                Pill { Button { ui.fullscreen = false } label: { PIcon("expand") }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("退出全屏")) }
                Spacer()
            }
            Spacer()
        }
        .padding(10)
    }

    private var floating: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Pill {
                        Button { ui.view?.undo() } label: { Icon("undo") }
                            .buttonStyle(PillButtonStyle())
                            .disabled(!doc.canUndo && !ui.transformActive)
                            .accessibilityLabel(tr("撤销"))
                        Button { ui.view?.redo() } label: { Icon("redo") }
                            .buttonStyle(PillButtonStyle())
                            .disabled(!doc.canRedo)
                            .accessibilityLabel(tr("重做"))
                    }
                    PaintOptions(ui: ui).frame(maxWidth: .infinity)
                    // Balances the history pill, so that the options sit in the middle.
                    if !compact { Color.clear.frame(width: 90, height: 1) }
                }
                if ui.picking != nil {
                    Pill {
                        PIcon("pipette", 18).padding(.leading, 6)
                        Text(tr("点按画面上的颜色")).font(.system(size: 14)).padding(.horizontal, 8)
                        Button { ui.picking = nil } label: { Text(tr("取消")).font(.system(size: 14)) }.buttonStyle(PillButtonStyle(wide: true))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            if ui.selection != nil, !ui.transformActive, ui.panel == nil { PaintSelectionBar(ui: ui) }
            if let p = ui.panel { panel(p) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func panel(_ p: String) -> some View {
        // The editor's popover, as a card that stays while the canvas behind it is looked at.
        ViewThatFits(in: .vertical) {
            panelBody(p)
            ScrollView { panelBody(p) }
        }
        .frame(width: p == "layers" ? 330 : 350)
        .background(Theme.popoverBg, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.black.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        .foregroundStyle(Theme.ink)
        .padding(.top, p == "brush" ? 60 : 6)
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: p == "brush" ? .top : .topTrailing)
    }

    private func panelBody(_ p: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch p {
            case "brush": BrushPanel(ui: ui)
            case "layers": LayersPanel(ui: ui) { ask(.layer) }
            case "adjust": AdjustPanel(ui: ui)
            case "symmetry": SymmetryPanel(ui: ui)
            case "ruler": RulerPanel(ui: ui)
            case "ref": RefPanel(ui: ui) { pickRef = true }
            case "color": PaintPalette(ui: ui, add: false) { ui.panel = nil }
            default: MorePanel(ui: ui, canvasSize: canvasSize, timelapse: {
                ui.panel = nil
                app.present(TimelapseDialog(ui: ui) { export(.mp4) }, width: 640, height: nil)
            }, exportVideo: exportVideo)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Keys, for the Mac and an iPad with a keyboard.
    @ViewBuilder
    private var shortcuts: some View {
        Group {
            key("z", .command) { ui.view?.undo() }
            key("z", [.command, .shift]) { ui.view?.redo() }
            key("s", .command) { session.save(wait: true); app.show(tr("已保存")) }
            key("a", .command) { ui.selection = PaintSelection.all(doc.w, doc.h); ui.pickTool("select") }
            key("d", .command) { ui.selection = nil }
            key("0", .command) { ui.view?.fit() }
            key("=", .command) { ui.view?.zoomBy(1.25) }
            key("-", .command) { ui.view?.zoomBy(0.8) }
            key(.escape, []) { escape() }
            key(.return, []) { if ui.transformActive { ui.view?.applyTransform(); ui.tool = "select" } }
            key(.delete, []) { if ui.selection != nil || ui.transformActive { ui.view?.deleteSelected() } }
        }
        Group {
            key("b", []) { ui.tool = "paint" }
            key("e", []) { ui.view?.toggleEraser() }
            key("[", []) { ui.setSize(max(1, (ui.brush().size / 1.15).rounded(.down))) }
            key("]", []) { ui.setSize(min(1000, (ui.brush().size * 1.15).rounded(.up))) }
        }
    }

    private func key(_ k: KeyEquivalent, _ m: EventModifiers, _ fn: @escaping () -> Void) -> some View {
        Button("") { if asking == nil, app.dialog == nil { fn() } }.keyboardShortcut(k, modifiers: m).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func escape() {
        if ui.picking != nil { ui.picking = nil } else if ui.panel != nil { ui.panel = nil }
        else if ui.transformActive { ui.view?.cancelTransform() } else { ui.selection = nil }
    }
}

// MARK: - the options

/// The pill over the canvas with what the tool in hand is set to (as the editor's options pill).
private struct PaintOptions: View {
    @ObservedObject var ui: PaintUi

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Pill { content(true) }
            Pill { content(false) }
            ScrollView(.horizontal, showsIndicators: false) { Pill { content(false) }.padding(.horizontal, 4).padding(.bottom, 16) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(tr(text)).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).fixedSize().padding(.horizontal, 8)
    }

    private func slider(_ label: String, _ value: Double, _ range: ClosedRange<Double>, _ shown: String, _ width: CGFloat, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(tr(label)).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.75)).fixedSize()
            Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value)) }, set: set), in: range).tint(Theme.accent).frame(width: width)
            Text(shown).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 40, alignment: .leading).fixedSize()
        }
        .padding(.horizontal, 5)
    }

    private func wide(_ icon: String?, _ text: String, checked: Bool = false, danger: Bool = false, _ fn: @escaping () -> Void) -> some View {
        Button(action: fn) {
            HStack(spacing: 5) {
                if let icon { PIcon(icon, 18) }
                Text(tr(text)).font(.system(size: 14)).fixedSize()
            }
            .foregroundStyle(danger ? Theme.danger : Theme.ink)
        }
        .buttonStyle(PillButtonStyle(checked: checked, wide: true))
    }

    @ViewBuilder
    private func content(_ hint: Bool) -> some View {
        let b = ui.brush()
        switch ui.tool {
        case "paint", "smudge", "blur", "erase":
            Button { ui.toggle("brush") } label: {
                HStack(spacing: 4) {
                    PIcon(PaintIcons.tool(ui.tool))
                    Text(tr(b.name)).font(.system(size: 14)).fixedSize()
                    Icon("chevron", 14)
                }
                .foregroundStyle(Theme.accentText)
            }
            .buttonStyle(PillButtonStyle(tint: Theme.accent, wide: true))
            .accessibilityIdentifier("paint-brushes")
            PillSeparator()
            SizeSlots(ui: ui)
            if b.id != Brush.strokeEraser {
                PillSeparator()
                slider("不透明度", b.opacity, 0.01...1, "\(Int((b.opacity * 100).rounded()))%", 90) { v in ui.changeBrush { $0.opacity = v } }
            }
            if ui.tool == "paint" {
                PillSeparator()
                PaintColors(ui: ui)
            }
        case "fill":
            slider("容差", ui.fillTolerance, 0...0.6, "\(Int(ui.fillTolerance * 100))%", 70) { ui.fillTolerance = $0 }
            slider("闭合间隙", Double(ui.fillGap), 0...20, "\(ui.fillGap) px", 64) { ui.fillGap = Int($0.rounded()) }
            slider("扩展", Double(ui.fillExpand), 0...8, "\(ui.fillExpand) px", 54) { ui.fillExpand = Int($0.rounded()) }
            PillSeparator()
            Dropdown(options: [tr("参考所有图层"), tr("仅当前图层")], index: Binding(get: { ui.fillAll ? 0 : 1 }, set: { ui.fillAll = $0 == 0 }))
            Dropdown(options: [tr("连续"), tr("全部同色")], index: Binding(get: { ui.fillContiguous ? 0 : 1 }, set: { ui.fillContiguous = $0 == 0 }))
            PillSeparator()
            PaintColors(ui: ui)
        case "lassofill":
            if hint { note("圈出一块区域，松开笔即用当前颜色填满"); PillSeparator() }
            PaintColors(ui: ui)
        case "select":
            ForEach([("thing", "thing", "选中整个对象"), ("lasso", "lasso", "套索"), ("rect", "lasso_rect", "矩形"), ("ellipse", "shape_ellipse", "椭圆"), ("wand", "wand", "魔棒")], id: \.0) { m, icon, label in
                Button { ui.selectMode = m } label: { PIcon(icon) }
                    .buttonStyle(PillButtonStyle(checked: ui.selectMode == m))
                    .accessibilityLabel(tr(label))
                    .accessibilityIdentifier("paint-select-" + m)
            }
            PillSeparator()
            let modes = ["replace", "add", "subtract"]
            Dropdown(options: [tr("新选区"), tr("加选"), tr("减选")], index: Binding(get: { modes.firstIndex(of: ui.selectCombine) ?? 0 }, set: { ui.selectCombine = modes[$0] }))
            if ui.selectMode == "wand" { slider("容差", ui.wandTolerance, 0...0.6, "\(Int(ui.wandTolerance * 100))%", 80) { ui.wandTolerance = $0 } }
            if hint {
                PillSeparator()
                note(["thing": "用笔点一下画好的东西，整个选中", "lasso": "用笔圈出要选的部分", "rect": "用笔拖出一个矩形", "ellipse": "用笔拖出一个椭圆"][ui.selectMode] ?? "用笔点一下，选中颜色相近的一片")
            }
            if ui.selection == nil { wide(nil, "全选") { ui.selection = PaintSelection.all(ui.doc.w, ui.doc.h) } }
        case "transform":
            wide("move", "移动缩放旋转", checked: ui.transformMode == "free") { ui.transformMode = "free" }
            wide("distort", "透视扭曲", checked: ui.transformMode == "distort") { ui.transformMode = "distort" }
            PillSeparator()
            if hint {
                note(ui.transformMode == "distort" ? "拖四个角，各自移动（做透视、贴合）" : "拖内容移动 · 拖角缩放 · 拖圆点旋转")
                PillSeparator()
            }
            Button { ui.view?.flipLifted(true) } label: { PIcon("flip") }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("水平翻转"))
            Button { ui.view?.flipLifted(false) } label: { PIcon("flipv") }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("垂直翻转"))
            Button { ui.view?.rotateLifted(90) } label: { Icon("rotate_cw") }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("旋转 90°"))
            PillSeparator()
            wide("trash", "删除", danger: true) { ui.view?.deleteSelected(); ui.tool = "select" }
            PillSeparator()
            wide(nil, "取消") { ui.view?.cancelTransform(); ui.tool = ui.selection == nil ? "paint" : "select" }
            Button { ui.view?.applyTransform(); ui.tool = ui.selection == nil ? "paint" : "select" } label: {
                Text(tr("完成")).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accentText).fixedSize()
            }
            .buttonStyle(PillButtonStyle(tint: Theme.accent, wide: true))
            .accessibilityIdentifier("paint-transform-done")
        default:
            ForEach(Liquify.modes, id: \.0) { m, label in
                wide("liq_" + m, label, checked: ui.liquifyMode == m) { ui.liquifyMode = m }
            }
            PillSeparator()
            slider("大小", log(ui.liquifySize) / log(1000), 0...1, "\(Int(ui.liquifySize)) px", 100) { ui.liquifySize = min(1000, max(1, exp($0 * log(1000)))) }
            slider("强度", ui.liquifyStrength, 0.05...1, "\(Int(ui.liquifyStrength * 100))%", 90) { ui.liquifyStrength = $0 }
        }
    }
}

/// Three sizes for the brush in hand, as the notebook pen's three widths: tap one to use it, tap it again to set it.
private struct SizeSlots: View {
    @ObservedObject var ui: PaintUi

    var body: some View {
        let sizes = ui.sizes()
        ForEach(0..<3, id: \.self) { i in
            let look = min(7.5, max(1, 1 + 6.5 * log(max(1, sizes[i])) / log(300)))
            if i == ui.sizeSlot() {
                PopButton { _ in SizePanel(ui: ui) } label: { Mark(kind: .weight(look)) }
                    .buttonStyle(PillButtonStyle(checked: true))
                    .accessibilityLabel(tr("大小"))
            } else {
                Button { ui.chooseSize(i) } label: { Mark(kind: .weight(look)) }
                    .buttonStyle(PillButtonStyle())
                    .accessibilityLabel(tr("大小"))
            }
        }
    }
}

private struct SizePanel: View {
    @ObservedObject var ui: PaintUi

    var body: some View {
        let v = ui.brush().size
        Panel(title: tr("大小")) {
            HStack {
                Button { ui.setSize(min(1000, max(1, v - (v > 20 ? 2 : 1)))) } label: { Icon("minus", 16) }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("减小"))
                Slider(value: Binding(get: { log(max(1, v)) / log(1000) }, set: { ui.setSize(min(1000, max(1, exp($0 * log(1000)).rounded()))) })).tint(Theme.accent)
                Button { ui.setSize(min(1000, max(1, v + (v >= 20 ? 2 : 1)))) } label: { Icon("plus", 16) }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("增大"))
            }
            Text(verbatim: "\(Int(v)) px").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// The colours in hand, as the notebook pen's: tap one to use it, tap it again to change it, + adds one.
private struct PaintColors: View {
    @ObservedObject var ui: PaintUi

    var body: some View {
        ForEach(ui.colorSlots.indices, id: \.self) { i in
            if i == ui.colorSlot {
                PopButton { close in PaintPalette(ui: ui, add: false, close: close).padding(12) } label: { Swatch(color: RGB(ui.colorSlots[i]), chevron: true) }
                    .buttonStyle(PillButtonStyle(checked: true, round: true))
                    .accessibilityLabel(tr("颜色"))
            } else {
                Button { ui.chooseSlot(i) } label: { Swatch(color: RGB(ui.colorSlots[i])) }.buttonStyle(PillButtonStyle(round: true))
            }
        }
        if ui.colorSlots.count < 9 {
            PopButton { close in PaintPalette(ui: ui, add: true, close: close).padding(12) } label: { Icon("plus", 16) }
                .buttonStyle(PillButtonStyle(round: true))
                .accessibilityLabel(tr("添加颜色"))
        }
    }
}

/// The notebook's colour panel for the painting: its palette, a colour of one's own, the colours lately used and the eyedropper.
struct PaintPalette: View {
    @ObservedObject var ui: PaintUi
    let add: Bool
    let close: () -> Void
    @State private var custom = false
    @State private var mine: [Double] = [0, 0, 0]

    private func choose(_ c: [Double]) {
        if add { ui.addSlot(c) } else { ui.setColor(c) }
        close()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr(add ? "添加颜色" : "颜色")).font(.system(size: 18, weight: .bold))
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(0..<4, id: \.self) { row in
                    GridRow {
                        ForEach(0..<5, id: \.self) { col in
                            let i = row * 5 + col
                            if i < palette.count {
                                Button { choose(palette[i].list) } label: { Swatch(color: palette[i], size: 26) }
                                    .buttonStyle(PillButtonStyle(checked: !add && ui.near(ui.color, palette[i].list, 0.02), round: true))
                            } else if i == palette.count {
                                Button { mine = add ? [0.2, 0.4, 0.8] : ui.color; custom.toggle() } label: { ColorWheel(size: 26) }
                                    .buttonStyle(PillButtonStyle(checked: custom, round: true))
                                    .accessibilityLabel(tr("自定义颜色"))
                                    .accessibilityIdentifier("paint-custom-color")
                            }
                        }
                    }
                }
            }
            if custom {
                ColorField(color: Binding(get: { mine }, set: { mine = $0; if !add { ui.setColor($0) } }))
                if add {
                    Button { choose(mine) } label: { Text(tr("添加")).frame(maxWidth: .infinity) }.buttonStyle(DialogButtonStyle(suggested: true))
                }
            }
            if !ui.recent.isEmpty, !custom {
                Caption(tr("最近使用"))
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 4), count: 5), alignment: .leading, spacing: 4) {
                    ForEach(Array(ui.recent.prefix(10).enumerated()), id: \.offset) { _, c in
                        Button { choose(c) } label: { Swatch(color: RGB(c), size: 24) }.buttonStyle(PillButtonStyle(round: true))
                    }
                }
            }
            Divider()
            Button {
                close()
                ui.picking = { c in if add { ui.addSlot(c) } else { ui.setColor(c, remember: true) } }
            } label: { HStack(spacing: 12) { PIcon("pipette"); Text(tr("从画面取色")) } }
                .buttonStyle(RowStyle())
            if !add, ui.colorSlots.count > 1 {
                Button {
                    ui.removeSlot()
                    close()
                } label: { Text(tr("删除此颜色")).foregroundStyle(Theme.danger) }
                    .buttonStyle(RowStyle())
            }
        }
        .frame(width: 240)
    }
}

/// A colour of one's own: a square of saturation and value, the hues under it, and the colour as it is written.
private struct ColorField: View {
    @Binding var color: [Double]
    @State private var hsv: [Double] = [0, 0, 0]   // kept apart: the hue of a grey cannot be read back
    @State private var text = ""

    private func set(_ v: [Double]) {
        hsv = v
        color = Colors.fromHsv(v[0] * 360, v[1], v[2])
        text = Colors.hex(color)
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [.white, Color(hue: hsv[0], saturation: 1, brightness: 1)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 20, height: 20).shadow(radius: 1)
                        .position(x: CGFloat(hsv[1]) * w, y: CGFloat(1 - hsv[2]) * h)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let sx = Double(v.location.x / w), vy = Double(v.location.y / h)
                    set([hsv[0], Swift.min(1, Swift.max(0, sx)), Swift.min(1, Swift.max(0, 1 - vy))])
                })
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            GeometryReader { g in
                let w = g.size.width
                LinearGradient(colors: (0...12).map { Color(hue: Double($0) / 12, saturation: 1, brightness: 1) }, startPoint: .leading, endPoint: .trailing)
                    .clipShape(Capsule())
                    .overlay { Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 22, height: 22).shadow(radius: 1).position(x: 11 + hsv[0] * (w - 22), y: 12) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in let t = Double((v.location.x - 11) / (w - 22)); set([min(0.999, max(0, t)), hsv[1], hsv[2]]) })
            }
            .frame(height: 24)
            HStack {
                RoundedRectangle(cornerRadius: 8).fill(RGB(color).color).frame(width: 34, height: 34)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.2), lineWidth: 1))
                TextField("#RRGGBB", text: $text)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .onChange(of: text) { _, t in
                        if let c = Colors.parseHex(t), Colors.hex(color) != Colors.hex(c) {
                            color = c
                            let h = Colors.toHsv(c[0], c[1], c[2])
                            hsv = [h[0] / 360, h[1], h[2]]
                        }
                    }
            }
        }
        .onAppear {
            let h = Colors.toHsv(color[0], color[1], color[2])
            hsv = [h[0] / 360, h[1], h[2]]
            text = Colors.hex(color)
        }
    }
}

/// What can be done with a selection, just under it (over it when there is no room below), kept on the screen.
private struct PaintSelectionBar: View {
    @ObservedObject var ui: PaintUi
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { g in
            let box = ui.selectionBox
            let wide = size.width > g.size.width - 20
            let x = wide ? 10 : min(max(10, (box?.midX ?? g.size.width / 2) - size.width / 2), g.size.width - size.width - 10)
            let under = (box?.maxY ?? g.size.height) + 12
            let over = (box?.minY ?? g.size.height) - size.height - 12
            let y = box != nil && under + size.height <= g.size.height - 10 ? max(64, under) : over >= 60 && box != nil ? over : g.size.height - size.height - 18
            Group {
                if wide { ScrollView(.horizontal, showsIndicators: false) { bar.padding(.bottom, 16) }.frame(width: g.size.width - 20) } else { bar }
            }
            .offset(x: x, y: y)
            .opacity(size == .zero ? 0 : 1)
            .background { bar.fixedSize().hidden().background(GeometryReader { b in Color.clear.onAppear { size = b.size }.onChange(of: b.size) { _, s in size = s } }) }
        }
    }

    private func item(_ text: String, muted: Bool = false, _ fn: @escaping () -> Void) -> some View {
        Button(action: fn) { Text(tr(text)).font(.system(size: 14)).foregroundStyle(muted ? Color.secondary : Theme.ink).fixedSize() }
            .buttonStyle(PillButtonStyle(wide: true))
    }

    private var bar: some View {
        Pill {
            Button { ui.view?.deleteSelected() } label: {
                HStack(spacing: 5) {
                    PIcon("trash", 18)
                    Text(tr("删除")).font(.system(size: 14, weight: .semibold)).fixedSize()
                }
                .foregroundStyle(Theme.danger)
            }
            .buttonStyle(PillButtonStyle(wide: true))
            PillSeparator()
            item("反选") { let s = ui.selection?.invert(); ui.selection = s?.empty == true ? nil : s }
            Button { ui.fillSelected() } label: {
                HStack(spacing: 5) {
                    Swatch(color: RGB(ui.color), size: 18)
                    Text(tr("填充")).font(.system(size: 14)).fixedSize()
                }
            }
            .buttonStyle(PillButtonStyle(wide: true))
            item("复制到新图层") { ui.copyToLayer(cut: false) }
            item("剪切到新图层") { ui.copyToLayer(cut: true) }
            PillSeparator()
            item("变换") { ui.pickTool("transform") }
            item("调整") { ui.toggle("adjust") }
            PillSeparator()
            item("取消选择", muted: true) { ui.selection = nil }
        }
    }
}
