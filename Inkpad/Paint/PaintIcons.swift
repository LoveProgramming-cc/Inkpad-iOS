import SwiftUI

// Icons of the painting screen, drawn as the app's own are (24 × 24, a 2-unit line, round ends).
// Where the app has one that fits it is used; these are the rest (K:paint/PaintIcons.kt).

enum PaintIcons {
    static let paths: [String: [String]] = [
        "pipette": ["m2 22 1-1h3l9-9", "M3 21v-3l9-9", "m15 6 3.4-3.4a2.1 2.1 0 1 1 3 3L18 9l.4.4a2.1 2.1 0 1 1-3 3l-3.8-3.8a2.1 2.1 0 1 1 3-3l.4.4Z"],
        "layers": ["M12 2 2 7l10 5 10-5-10-5Z", "m2 17 10 5 10-5", "m2 12 10 5 10-5"],
        "bucket": ["m19 11-8-8-8.6 8.6a2 2 0 0 0 0 2.8l5.2 5.2c.8.8 2 .8 2.8 0L19 11Z", "m5 2 5 5", "M2 13h15", "M22 20a2 2 0 1 1-4 0c0-1.6 1.7-2.4 2-4 .3 1.6 2 2.4 2 4Z"],
        "lassofill": ["M7 22a5 5 0 0 1-2-4", "M3.3 14A6.8 6.8 0 0 1 2 10c0-4.4 4.5-8 10-8s10 3.6 10 8-4.5 8-10 8a12 12 0 0 1-5-1", "M5 18a2 2 0 1 0 0-4 2 2 0 0 0 0 4z", "M9 9h6v4H9z"],
        "smudge": ["M13 4.5 19.5 11 11 19.5 6 21l1.5-5L13 4.5Z", "M10.5 7 17 13.5", "M2.5 21.5c.8-.6 1.6-.9 2.5-.9"],
        "liq_push": ["M3 12h13", "m13 8 4 4-4 4", "M3 6.5c4 0 6 1.5 9 1.5", "M3 17.5c4 0 6-1.5 9-1.5", "M20 5v14"],
        "liq_twirl": ["M12 12a1.5 1.5 0 1 1 1.5 1.5", "M13.5 13.5A3.5 3.5 0 1 1 15.5 10", "M15.5 10A6 6 0 1 1 9 6.6", "M9 6.6A8.5 8.5 0 0 1 20.5 12"],
        "liq_pinch": ["M3 3l5.5 5.5", "M9 4.5V9H4.5", "M21 3l-5.5 5.5", "M15 4.5V9h4.5", "M3 21l5.5-5.5", "M9 19.5V15H4.5", "M21 21l-5.5-5.5", "M15 19.5V15h4.5"],
        "liq_expand": ["M9.5 9.5 3 3", "M3 8V3h5", "M14.5 9.5 21 3", "M16 3h5v5", "M9.5 14.5 3 21", "M3 16v5h5", "M14.5 14.5 21 21", "M21 16v5h-5"],
        "move": ["M12 2v20", "M2 12h20", "m9 5 3-3 3 3", "m9 19 3 3 3-3", "m5 9-3 3 3 3", "m19 9 3 3-3 3"],
        "distort": ["M5 4 19 6 21 20 3 18Z", "M5 4h.01", "M19 6h.01", "M21 20h.01", "M3 18h.01"],
        "blur": ["M12 22a7 7 0 0 0 7-7c0-2-1-3.9-3-5.5s-3.5-4-4-6.5c-.5 2.5-2 4.9-4 6.5C6 11.1 5 13 5 15a7 7 0 0 0 7 7z"],
        "select": ["M5 3a2 2 0 0 0-2 2", "M19 3a2 2 0 0 1 2 2", "M21 19a2 2 0 0 1-2 2", "M5 21a2 2 0 0 1-2-2", "M9 3h1", "M9 21h1", "M14 3h1", "M14 21h1", "M3 9v1", "M21 9v1", "M3 14v1", "M21 14v1"],
        "transform": ["M21 3 9 15", "M12 3H3v18h18v-9", "M16 3h5v5", "M14 15H9v-5"],
        "liquify": ["M2 6c.6.5 1.2 1 2.5 1C7 7 7 5 9.5 5c2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1", "M2 12c.6.5 1.2 1 2.5 1 2.5 0 2.5-2 5-2 2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1", "M2 18c.6.5 1.2 1 2.5 1 2.5 0 2.5-2 5-2 2.6 0 2.4 2 5 2 2.5 0 2.5-2 5-2 1.3 0 1.9.5 2.5 1"],
        "thing": ["M12.034 12.681a.498.498 0 0 1 .647-.647l9 3.5a.5.5 0 0 1-.033.943l-3.444 1.068a1 1 0 0 0-.66.66l-1.067 3.443a.5.5 0 0 1-.943.033z", "M21 11V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h6"],
        "wand": ["m21.64 3.64-1.28-1.28a1.21 1.21 0 0 0-1.72 0L2.36 18.64a1.21 1.21 0 0 0 0 1.72l1.28 1.28a1.2 1.2 0 0 0 1.72 0L21.64 5.36a1.2 1.2 0 0 0 0-1.72Z", "m14 7 3 3", "M5 6v4", "M19 14v4", "M10 2v2", "M7 8H3", "M21 16h-4", "M11 3H9"],
        "adjust": ["M21 4h-7", "M10 4H3", "M21 12h-9", "M8 12H3", "M21 20h-5", "M12 20H3", "M14 2v4", "M8 10v4", "M16 18v4"],
        "symmetry": ["M8 3H5a2 2 0 0 0-2 2v14c0 1.1.9 2 2 2h3", "M16 3h3a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-3", "M12 20v2", "M12 14v2", "M12 8v2", "M12 2v2"],
        "eye": ["M2 12s3-7 10-7 10 7 10 7-3 7-10 7-10-7-10-7Z", "M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0Z"],
        "eye_off": ["M9.9 4.24A9 9 0 0 1 12 4c7 0 10 8 10 8a13 13 0 0 1-1.67 2.68", "M6.61 6.61A13.5 13.5 0 0 0 2 12s3 7 10 7a9.74 9.74 0 0 0 5.39-1.61", "M14.12 14.12a3 3 0 1 1-4.24-4.24", "m2 2 20 20"],
        "lock": ["M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2Z", "M7 11V7a5 5 0 0 1 10 0v4"],
        "film": ["M4 2h16a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2Z", "M7 2v20", "M17 2v20", "M2 12h20", "M2 7h5", "M2 17h5", "M17 17h5", "M17 7h5"],
        "flip": ["M12 3v18", "M8 6 3 12l5 6V6Z", "M16 6l5 6-5 6V6Z"],
        "flipv": ["M3 12h18", "M6 8 12 3l6 5H6Z", "M6 16l6 5 6-5H6Z"],
        "expand": ["M15 3h6v6", "M9 21H3v-6", "M21 3l-7 7", "M3 21l7-7"],
        "merge": ["M8 18 12 22 16 18", "M12 2v20", "M4 8h16"],
        "clip": ["M9 4v8a3 3 0 0 0 6 0", "M5 20h14", "M12 15v5"],
        "alpha": ["M4 4h16v16H4z", "M4 12h8V4", "M12 20v-8h8"],
        "export": ["M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4", "M7 10l5 5 5-5", "M12 15V3"],
        "canvas": ["M3 3h18v18H3z", "M3 9h18", "M9 21V9"],
        "play": ["m6 3 14 9-14 9V3Z"],
        "pause": ["M6 4h4v16H6z", "M14 4h4v16h-4z"],
        "hand": ["M18 11V6a2 2 0 0 0-4 0", "M14 10V4a2 2 0 0 0-4 0v2", "M10 10.5V6a2 2 0 0 0-4 0v8", "M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.86-6-2.34l-3.6-3.6a2 2 0 0 1 2.83-2.82L7 15"],
    ]

    private static var built: [String: Lucide.Glyph] = [:]
    static func glyph(_ name: String) -> Lucide.Glyph? {
        if let g = built[name] { return g }
        guard let p = paths[name] else { return Lucide.icon(name) }
        let g = Lucide.Glyph(path: Lucide.build(p), fill: false)
        built[name] = g
        return g
    }

    /// Tools and the icon each is shown with.
    static func tool(_ t: String) -> String {
        switch t {
        case "erase": return "eraser"
        case "fill": return "bucket"
        case "smudge", "blur", "lassofill", "select", "transform", "liquify": return t
        default: return "brush"
        }
    }
}

struct PIcon: View {
    let name: String
    var size: CGFloat = 20

    init(_ name: String, _ size: CGFloat = 20) { self.name = name; self.size = size }

    var body: some View {
        Group {
            if let g = PaintIcons.glyph(name) { Lucide.outline(g, size: size).fill(.foreground) } else { Color.clear }
        }
        .frame(width: size, height: size)
    }
}
