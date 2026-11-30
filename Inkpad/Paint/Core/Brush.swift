import Foundation

/// A brush: how a stroke is laid down as a row of dabs (K:core/paint/Brush.kt).
///
/// `kind` says what a dab does: "paint" lays colour, "erase" takes paint away, "smudge" drags the
/// paint under it along, "blur" softens it. Sizes are in canvas pixels; the rest run 0..1.
struct Brush: Equatable {
    var id: String
    var name: String
    var kind = "paint"
    var size = 10.0
    var opacity = 1.0
    var flow = 1.0
    var hardness = 1.0
    var spacing = 0.08
    var sizePressure = 0.6
    var opacityPressure = 0.0
    var minSize = 0.05
    var grain = 0.0
    var grainScale = 1.6
    var mixing = 0.0
    var wetEdge = 0.0
    var roundness = 1.0
    var angle = 0.0
    var followAngle = false
    var scatter = 0.0
    var buildup = false
    var tilt = 0.0
    var stabilizer = 0.0
    var taper = 0.0

    func toJson() -> [String: Any] {
        ["id": id, "name": name, "kind": kind, "size": size, "opacity": opacity, "flow": flow, "hardness": hardness, "spacing": spacing,
         "size_pressure": sizePressure, "opacity_pressure": opacityPressure, "min_size": minSize, "grain": grain, "grain_scale": grainScale,
         "mixing": mixing, "wet_edge": wetEdge, "roundness": roundness, "angle": angle, "follow_angle": followAngle, "scatter": scatter,
         "buildup": buildup, "tilt": tilt, "stabilizer": stabilizer, "taper": taper]
    }

    /// The same brush with the settings a person changed (`d`, as written by toJson).
    func withJson(_ d: [String: Any]) -> Brush {
        func n(_ k: String, _ v: Double) -> Double { (d[k] as? NSNumber)?.doubleValue ?? v }
        func b(_ k: String, _ v: Bool) -> Bool { (d[k] as? Bool) ?? v }
        var o = self
        o.size = n("size", size); o.opacity = n("opacity", opacity); o.flow = n("flow", flow); o.hardness = n("hardness", hardness)
        o.spacing = n("spacing", spacing); o.sizePressure = n("size_pressure", sizePressure); o.opacityPressure = n("opacity_pressure", opacityPressure)
        o.minSize = n("min_size", minSize); o.grain = n("grain", grain); o.grainScale = n("grain_scale", grainScale); o.mixing = n("mixing", mixing)
        o.wetEdge = n("wet_edge", wetEdge); o.roundness = n("roundness", roundness); o.angle = n("angle", angle)
        o.followAngle = b("follow_angle", followAngle); o.scatter = n("scatter", scatter); o.buildup = b("buildup", buildup)
        o.tilt = n("tilt", tilt); o.stabilizer = n("stabilizer", stabilizer); o.taper = n("taper", taper)
        return o
    }

    var label: String { tr(name) }

    /// The brushes there are, in the order they are offered.
    static let presets: [Brush] = [
        Brush(id: "pencil", name: "铅笔", size: 6, hardness: 0.85, spacing: 0.1, sizePressure: 0.35, opacityPressure: 0.85, grain: 0.65, grainScale: 1.4, tilt: 0.8, stabilizer: 0.1),
        Brush(id: "gpen", name: "G 笔", size: 10, hardness: 1, spacing: 0.05, sizePressure: 1, minSize: 0.04, stabilizer: 0.35),
        Brush(id: "liner", name: "勾线笔", size: 4, hardness: 1, spacing: 0.05, sizePressure: 0.25, minSize: 0.4, stabilizer: 0.45),
        Brush(id: "pen", name: "圆头笔", size: 14, hardness: 0.95, spacing: 0.06, sizePressure: 0.5),
        Brush(id: "marker", name: "马克笔", size: 36, opacity: 0.55, hardness: 0.75, spacing: 0.06, sizePressure: 0.15, minSize: 0.6),
        Brush(id: "soft", name: "柔边圆刷", size: 60, opacity: 1, flow: 0.35, hardness: 0, spacing: 0.06, sizePressure: 0.3, opacityPressure: 0.7),
        Brush(id: "airbrush", name: "喷枪", size: 140, flow: 0.06, hardness: 0, spacing: 0.05, sizePressure: 0, opacityPressure: 1, buildup: true),
        Brush(id: "spray", name: "喷溅", size: 80, flow: 0.9, hardness: 0.8, spacing: 0.12, sizePressure: 0.4, minSize: 0.03, grain: 0.2, scatter: 1.4),
        Brush(id: "watercolor", name: "水彩", size: 60, opacity: 0.6, flow: 0.22, hardness: 0.45, spacing: 0.08, sizePressure: 0.4, opacityPressure: 0.5,
              grain: 0.35, grainScale: 6, mixing: 0.35, wetEdge: 0.55),
        Brush(id: "oil", name: "油画", size: 40, opacity: 1, flow: 0.9, hardness: 0.8, spacing: 0.06, sizePressure: 0.5, grain: 0.25, grainScale: 2.5,
              mixing: 0.6, roundness: 0.7, followAngle: true),
        Brush(id: "flat", name: "平头笔", size: 30, hardness: 0.95, spacing: 0.04, sizePressure: 0.6, roundness: 0.22, angle: 45),
        Brush(id: "crayon", name: "蜡笔", size: 18, hardness: 0.7, spacing: 0.1, sizePressure: 0.4, opacityPressure: 0.4, grain: 0.85, grainScale: 2.2),
        Brush(id: "smudge", name: "涂抹", kind: "smudge", size: 40, opacity: 0.7, hardness: 0.3, spacing: 0.08, sizePressure: 0.3, opacityPressure: 0.8),
        Brush(id: "softsmudge", name: "柔和涂抹", kind: "smudge", size: 80, opacity: 0.45, hardness: 0, spacing: 0.08, sizePressure: 0.2, opacityPressure: 0.8),
        Brush(id: "strongsmudge", name: "强力涂抹", kind: "smudge", size: 30, opacity: 0.95, hardness: 0.7, spacing: 0.06, sizePressure: 0.4, opacityPressure: 0.3),
        Brush(id: "grainsmudge", name: "颗粒涂抹", kind: "smudge", size: 50, opacity: 0.7, hardness: 0.5, spacing: 0.08, sizePressure: 0.3, opacityPressure: 0.6, grain: 0.6, grainScale: 2.2),
        Brush(id: "blur", name: "模糊", kind: "blur", size: 50, opacity: 0.7, hardness: 0.2, spacing: 0.15, sizePressure: 0.2, opacityPressure: 0.6),
        Brush(id: "softblur", name: "强模糊", kind: "blur", size: 100, opacity: 1, hardness: 0, spacing: 0.12, sizePressure: 0.1, opacityPressure: 0.3),
        Brush(id: "fineblur", name: "细部模糊", kind: "blur", size: 20, opacity: 0.6, hardness: 0.5, spacing: 0.15, sizePressure: 0.4, opacityPressure: 0.6),
        Brush(id: "eraser", name: "硬橡皮", kind: "erase", size: 30, hardness: 0.95, spacing: 0.06, sizePressure: 0.2),
        Brush(id: "strokeeraser", name: "笔画橡皮", kind: "erase", size: 12, hardness: 1, spacing: 0.1, sizePressure: 0),
        Brush(id: "softeraser", name: "软橡皮", kind: "erase", size: 80, flow: 0.4, hardness: 0, spacing: 0.06, sizePressure: 0.2, opacityPressure: 0.6),
        Brush(id: "pencileraser", name: "铅笔橡皮", kind: "erase", size: 10, hardness: 0.85, spacing: 0.1, sizePressure: 0.35, opacityPressure: 0.7, grain: 0.6, grainScale: 1.4),
        Brush(id: "airbrusheraser", name: "喷枪橡皮", kind: "erase", size: 120, flow: 0.06, hardness: 0, spacing: 0.05, sizePressure: 0, opacityPressure: 1, buildup: true),
        Brush(id: "lineeraser", name: "勾线橡皮", kind: "erase", size: 6, hardness: 1, spacing: 0.05, sizePressure: 0.6, minSize: 0.3, stabilizer: 0.35),
    ]

    /// The eraser that takes away whole strokes (the app does it).
    static let strokeEraser = "strokeeraser"

    /// What a brush tool does to paint: the kind of the brushes it offers.
    static func kindOf(_ tool: String) -> String { ["erase", "smudge", "blur"].contains(tool) ? tool : "paint" }

    static func preset(_ id: String) -> Brush { presets.first { $0.id == id } ?? presets[0] }

    /// The presets with what was changed in them (`saved`: id → settings).
    static func all(_ saved: [String: Any]?) -> [Brush] {
        presets.map { b in (saved?[b.id] as? [String: Any]).map { b.withJson($0) } ?? b }
    }
}
