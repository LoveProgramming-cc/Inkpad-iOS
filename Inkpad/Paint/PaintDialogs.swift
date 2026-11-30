import SwiftUI

/// The most pixels a painting may have: 4096 × 4096 (its layers and undo have to fit in memory).
let paintMaxArea = 4096 * 4096

struct PaintSpec { let title: String, w: Int, h: Int, bg: [Double], paper: String, transparent: Bool }

/// Sizes offered, by what they are for.
private let sizes: [(String, Int, Int)] = [
    ("正方形", 2048, 2048), ("屏幕横向", 2560, 1600), ("屏幕竖向", 1600, 2560), ("手机壁纸", 1080, 1920),
    ("视频 16:9", 1920, 1080), ("A4 打印", 2480, 3508), ("A5 打印", 1748, 2480), ("大正方形", 4096, 4096),
]

private func limitText(_ w: Int, _ h: Int) -> String? {
    if w < 16 || h < 16 { return tr("边长至少 16 像素") }
    if w > PAINT_MAX_SIDE || h > PAINT_MAX_SIDE { return trf("边长最多 %d 像素", PAINT_MAX_SIDE) }
    if w * h > paintMaxArea { return tr("画布太大：最多约 1680 万像素") }
    return nil
}

/// The head of a dialog: cancel, its name, and what it does.
private struct DialogHead: View {
    let title: String
    let action: String
    var enabled = true
    let run: () -> Void
    @EnvironmentObject private var app: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.system(size: 16, weight: .bold))
                HStack {
                    Button(tr("取消")) { app.dismissDialog() }.buttonStyle(DialogButtonStyle())
                    Spacer()
                    Button(action, action: run).buttonStyle(DialogButtonStyle(suggested: true)).disabled(!enabled).opacity(enabled ? 1 : 0.5)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            Divider()
        }
    }
}

private struct NumberField: View {
    let hint: String
    @Binding var value: String

    var body: some View {
        TextField(hint, text: Binding(get: { value }, set: { value = String($0.filter { "0123456789".contains($0) }.prefix(5)) }))
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// The new painting: its title, its size (by what it is for, or typed), and its paper.
struct NewPaintDialog: View {
    let done: (PaintSpec) -> Void
    @EnvironmentObject private var app: AppModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var title = ""
    @State private var w = "2048"
    @State private var h = "2048"
    @State private var bg: [Double] = [1, 1, 1]
    @State private var paper = "blank"
    @State private var transparent = false

    var body: some View {
        let wi = Int(w) ?? 0, hi = Int(h) ?? 0
        let problem = limitText(wi, hi)
        VStack(spacing: 0) {
            DialogHead(title: tr("新建绘画"), action: tr("创建绘画"), enabled: problem == nil) {
                app.dismissDialog()
                done(PaintSpec(title: title.trimmingCharacters(in: .whitespaces), w: wi, h: hi, bg: bg, paper: paper, transparent: transparent))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField(tr("未命名绘画"), text: $title)
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Text(tr("画布大小")).font(.system(size: 15, weight: .bold))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: sizeClass == .compact ? 3 : 4), spacing: 6) {
                        ForEach(sizes, id: \.0) { name, sw, sh in size(name, sw, sh) }
                    }
                    HStack(spacing: 8) {
                        Text(tr("自定义")).font(.system(size: 13)).foregroundStyle(.secondary)
                        NumberField(hint: tr("宽"), value: $w)
                        Text("×").foregroundStyle(.secondary)
                        NumberField(hint: tr("高"), value: $h)
                        Text("px").font(.system(size: 13)).foregroundStyle(.secondary)
                        Button { (w, h) = (h, w) } label: { Icon("rotate_cw", 18) }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("宽高互换"))
                    }
                    if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(Theme.danger) }
                    Text(tr("纸张")).font(.system(size: 15, weight: .bold))
                    HStack(spacing: 8) {
                        ForEach(paintPapers, id: \.self) { hex in
                            let c = Colors.parseHex(hex)!
                            PaperDot(color: c, on: !transparent && Colors.hex(bg) == hex) { bg = c; transparent = false }
                        }
                        // Transparent: a checkerboard, as transparency shows everywhere.
                        Button { transparent = true } label: {
                            Canvas { c, s in
                                c.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white))
                                let k = s.width / 4
                                for y in 0..<4 { for x in 0..<4 where (x + y) % 2 == 0 { c.fill(Path(CGRect(x: Double(x) * k, y: Double(y) * k, width: k, height: k)), with: .color(Color(white: 0.84))) } }
                            }
                            .frame(width: 32, height: 32)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(transparent ? Theme.accent : Color.primary.opacity(0.2), lineWidth: transparent ? 3 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tr("透明背景"))
                        if transparent { Text(tr("透明背景")).font(.system(size: 13)).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 6) {
                        ForEach(PaperTexture.kinds, id: \.0) { kind, name in
                            cell(paper == kind && !transparent, { paper = kind }) {
                                PaperSample(kind: kind, bg: transparent ? [0.85, 0.85, 0.85] : bg)
                                Text(tr(name)).font(.system(size: 12)).lineLimit(1)
                            }
                            .disabled(transparent)
                            .opacity(transparent ? 0.4 : 1)
                        }
                    }
                }
                .padding(18)
            }
        }
        .background(Theme.windowBg)
    }

    private func cell<C: View>(_ on: Bool, _ pick: @escaping () -> Void, @ViewBuilder _ content: () -> C) -> some View {
        Button(action: pick) {
            VStack(spacing: 4) { content() }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(on ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Theme.accent : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func size(_ name: String, _ sw: Int, _ sh: Int) -> some View {
        let on = w == "\(sw)" && h == "\(sh)"
        let k = 36 / Double(max(sw, sh))
        return cell(on, { w = "\(sw)"; h = "\(sh)" }) {
            // The canvas' shape, to scale.
            RoundedRectangle(cornerRadius: 3).fill(on ? Theme.accent.opacity(0.35) : Color.primary.opacity(0.14))
                .frame(width: Double(sw) * k, height: Double(sh) * k)
                .frame(width: 40, height: 40)
            Text(tr(name)).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            Text(verbatim: "\(sw) × \(sh)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// A patch of a paper, at its real grain.
private struct PaperSample: View {
    let kind: String
    let bg: [Double]
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RGB(bg).color
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
        }
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: "\(kind)\(bg)") {
            let k = kind, c = bg
            image = await Task.detached {
                let base = paperColor(c, false)
                let tex = PaperTexture.of(k)
                return cgImage((0..<160 * 60).map { i in tex?.apply(base, i % 160, i / 160) ?? base }, 160, 60)
            }.value
        }
    }
}

struct CanvasDialog: View {
    @ObservedObject var ui: PaintUi
    @EnvironmentObject private var app: AppModel
    @State private var w: String
    @State private var h: String
    @State private var anchor = 4      // 0..8, row by row; 4 is the middle
    @State private var scale = false

    init(ui: PaintUi) {
        self.ui = ui
        _w = State(initialValue: "\(ui.doc.w)")
        _h = State(initialValue: "\(ui.doc.h)")
    }

    var body: some View {
        let wi = Int(w) ?? 0, hi = Int(h) ?? 0
        let problem = limitText(wi, hi)
        VStack(spacing: 0) {
            DialogHead(title: tr("画布大小"), action: tr("确定"), enabled: problem == nil && (wi != ui.doc.w || hi != ui.doc.h)) {
                app.dismissDialog()
                ui.resizeCanvas(wi, hi, scale ? -1 : anchor)
            }
            VStack(alignment: .leading, spacing: 12) {
                Linked(entries: [(false, tr("裁剪 / 扩展")), (true, tr("缩放图像"))], value: $scale)
                HStack(spacing: 8) {
                    NumberField(hint: tr("宽"), value: $w)
                    Text("×")
                    NumberField(hint: tr("高"), value: $h)
                }
                if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(Theme.danger) }
                if !scale {
                    Caption(tr("原画布放在"))
                    Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                        ForEach(0..<3, id: \.self) { r in
                            GridRow {
                                ForEach(0..<3, id: \.self) { c in
                                    Button { anchor = r * 3 + c } label: {
                                        RoundedRectangle(cornerRadius: 6).fill(anchor == r * 3 + c ? Theme.accent : Color.primary.opacity(0.08)).frame(width: 34, height: 34)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(Theme.windowBg)
    }
}

/// The recording played back.
struct TimelapseDialog: View {
    @ObservedObject var ui: PaintUi
    let export: () -> Void
    @EnvironmentObject private var app: AppModel
    @State private var at = 0
    @State private var playing = true
    @State private var image: UIImage?

    var body: some View {
        let frames = ui.doc.frames
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("缩时录像")).font(.system(size: 18, weight: .bold))
            ZStack {
                Color(white: 0.13)
                if let image { Image(uiImage: image).resizable().scaledToFit() }
            }
            .aspectRatio(Double(ui.doc.w) / Double(ui.doc.h), contentMode: .fit)
            .frame(maxHeight: 460)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 8) {
                Button { playing.toggle() } label: { PIcon(playing ? "pause" : "play") }.buttonStyle(PillButtonStyle()).accessibilityLabel(tr("播放"))
                Slider(value: Binding(get: { Double(at) }, set: { playing = false; at = Int($0.rounded()) }), in: 0...Double(max(1, frames.count - 1))).tint(Theme.accent)
                Text(verbatim: "\(at + 1) / \(frames.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(tr("导出视频")) { app.dismissDialog(); export() }.buttonStyle(DialogButtonStyle()).disabled(frames.count < 2)
                Button(tr("关闭")) { app.dismissDialog() }.buttonStyle(DialogButtonStyle(suggested: true))
            }
        }
        .padding(18)
        .background(Theme.windowBg)
        .task(id: playing) {
            while playing, !frames.isEmpty, !Task.isCancelled {
                // About 20 seconds for the whole of it, at most 30 frames a second.
                let step = max(1, frames.count / 600)
                at = at + step >= frames.count ? 0 : at + step
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        .task(id: at) {
            guard frames.indices.contains(at) else { return }
            // Not kept decoded: there may be thousands of them.
            let data = frames[at].data
            let img = await Task.detached { UIImage(data: data)?.preparingForDisplay() }.value
            if let img, !Task.isCancelled { image = img }
        }
    }
}

/// The reference picture, floating over the painting: dragged by its bar, sized by its corner, tapped for a colour.
struct RefWindow: View {
    @ObservedObject var ui: PaintUi
    @State private var at = CGPoint(x: 24, y: 90)
    @State private var width = 220.0
    @State private var from: CGPoint?
    @State private var fromWidth: Double?

    var body: some View {
        let refs = ui.doc.refs
        let i = min(ui.refIndex, refs.count - 1)
        if i >= 0, let img = refs[i].data.image {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Text(tr("参考图") + (refs.count > 1 ? " \(i + 1)/\(refs.count)" : "")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    if refs.count > 1 {
                        Button { ui.refIndex = (i + 1) % refs.count } label: { Icon("chevron", 14).rotationEffect(.degrees(-90)).frame(width: 30, height: 30) }
                            .buttonStyle(.plain).accessibilityLabel(tr("下一个"))
                    }
                    Button { ui.showRef = false } label: { Icon("close", 14).frame(width: 30, height: 30) }.buttonStyle(.plain).accessibilityLabel(tr("关闭"))
                }
                .padding(.leading, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(DragGesture(coordinateSpace: .global).onChanged { e in
                    let f = from ?? at
                    from = f
                    at = CGPoint(x: f.x + e.translation.width, y: max(0, f.y + e.translation.height))
                }.onEnded { _ in from = nil })
                Image(uiImage: img).resizable().frame(width: width, height: width * img.size.height / max(1, img.size.width))
                    .onTapGesture(coordinateSpace: .local) { p in pick(img, p) }   // a tap takes the colour under it
                    .overlay(alignment: .bottomTrailing) {
                        UnevenRoundedRectangle(topLeadingRadius: 10).fill(Color.black.opacity(0.28)).frame(width: 26, height: 26)
                            .gesture(DragGesture(coordinateSpace: .global).onChanged { e in
                                let f = fromWidth ?? width
                                fromWidth = f
                                width = min(900, max(120, f + e.translation.width))
                            }.onEnded { _ in fromWidth = nil })
                    }
            }
            .frame(width: width)
            .background(Theme.popoverBg)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .offset(x: at.x, y: at.y)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func pick(_ img: UIImage, _ p: CGPoint) {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let k = img.size.width / width
        let one = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: f).image { _ in img.draw(at: CGPoint(x: -p.x * k, y: -p.y * k)) }
        guard let cg = one.cgImage else { return }
        var px: [UInt8] = [0, 0, 0, 0]
        CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        ui.setColor([Double(px[0]) / 255, Double(px[1]) / 255, Double(px[2]) / 255], remember: true)
    }
}
