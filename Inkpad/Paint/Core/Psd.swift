import Foundation

/// A painting as a Photoshop file, layers and all (K:core/paint/Psd.kt): names, opacity, blend modes,
/// clipping and hidden layers come across; the paper (unless the canvas is transparent) becomes a
/// layer at the bottom. Channels are packed with PackBits, as Photoshop writes them.
enum Psd {
    private struct Rec { let name: String; let px: [UInt32]?; let opacity: Double; let blend: String; let clip: Bool; let visible: Bool; let box: [Int] }

    static func write(_ layers: [Layer], _ w: Int, _ h: Int, _ paper: UInt32, _ texture: PaperTexture?) -> Data {
        var o = Data()
        o.append(contentsOf: Array("8BPS".utf8)); o.be16(1); o.append(Data(count: 6))
        o.be16(3); o.be32(h); o.be32(w); o.be16(8); o.be16(3)
        o.be32(0)   // colour mode data
        o.be32(0)   // image resources

        var recs: [Rec] = []
        if paper != 0 {
            var px = [UInt32](repeating: paper, count: w * h)
            if let t = texture { for y in 0..<h { for x in 0..<w { px[y * w + x] = t.apply(paper, x, y) } } }
            recs.append(Rec(name: tr("背景"), px: px, opacity: 1, blend: "norm", clip: false, visible: true, box: [0, 0, w, h]))
        }
        for l in layers {
            let box = contentBox(l, w, h)
            recs.append(Rec(name: l.name, px: box == nil ? nil : layerPixels(l.tiles, w, h), opacity: l.opacity, blend: l.blend.psd,
                            clip: l.clip, visible: l.visible, box: box ?? [0, 0, 0, 0]))
        }

        // Each layer's channels, packed: alpha (-1), then red, green, blue.
        let packed: [[Data]] = recs.map { r in
            let bw = r.box[2] - r.box[0], bh = r.box[3] - r.box[1]
            return (0..<4).map { c in
                guard bw > 0, bh > 0, let px = r.px else { return Data([0, 0]) }
                return channel(px, w, r.box, c)
            }
        }

        var d = Data()
        d.be16(recs.count)
        for (i, r) in recs.enumerated() {
            d.be32(r.box[1]); d.be32(r.box[0]); d.be32(r.box[3]); d.be32(r.box[2])
            d.be16(4)
            for (c, id) in [-1, 0, 1, 2].enumerated() {
                d.be16(id & 0xffff)
                d.be32(packed[i][c].count)
            }
            d.append(contentsOf: Array("8BIM".utf8)); d.append(contentsOf: Array(r.blend.utf8))
            d.append(UInt8(min(1, max(0, r.opacity)) * 255 + 0.5))
            d.append(r.clip ? 1 : 0)
            d.append(r.visible ? 0 : 2)
            d.append(0)
            var e = Data()
            e.be32(0)   // no layer mask
            e.be32(0)   // no blending ranges
            // The name: a Pascal string padded to 4, then the same in Unicode ('luni').
            let ascii = Array(r.name.unicodeScalars.map { $0.value >= 32 && $0.value <= 126 ? UInt8($0.value) : UInt8(ascii: "_") }.prefix(255))
            e.append(UInt8(ascii.count)); e.append(contentsOf: ascii)
            var n = 1 + ascii.count
            while n % 4 != 0 { e.append(0); n += 1 }
            let units = Array(r.name.utf16)
            var uni = Data()
            for u in units { uni.be16(Int(u)) }
            var ulen = 4 + uni.count
            let pad = ulen % 2
            ulen += pad
            e.append(contentsOf: Array("8BIMluni".utf8)); e.be32(ulen)
            e.be32(units.count); e.append(uni)
            if pad == 1 { e.append(0) }
            d.be32(e.count); d.append(e)
        }
        for ch in packed { for b in ch { d.append(b) } }
        if d.count % 2 != 0 { d.append(0) }

        o.be32(4 + d.count + 4)   // the layer and mask section
        o.be32(d.count)
        o.append(d)
        o.be32(0)                 // no global layer mask

        // The flattened picture, for readers that do not read layers.
        let flat = flatten(layers, w, h, paper == 0 ? argb(255, 255, 255) : paper, texture)
        var rows: [Data] = []
        var row = [UInt8](repeating: 0, count: w)
        for c in 1...3 {
            let sh = UInt32(24 - 8 * c)
            for y in 0..<h {
                for x in 0..<w {
                    let p = flat[y * w + x]
                    let a = Int(p >> 24)
                    row[x] = a == 0 ? 255 : UInt8(unpremul(Int((p >> sh) & 255), a))
                }
                rows.append(packBits(row))
            }
        }
        o.be16(1)
        for r in rows { o.be16(r.count) }
        for r in rows { o.append(r) }
        return o
    }

    /// The box of the layer's tiles that hold paint, clipped to the canvas.
    private static func contentBox(_ l: Layer, _ w: Int, _ h: Int) -> [Int]? {
        if l.tiles.isEmpty { return nil }
        var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
        for k in l.tiles.keys {
            x0 = min(x0, tileX(k) * TILE); y0 = min(y0, tileY(k) * TILE)
            x1 = max(x1, min(w, tileX(k) * TILE + TILE)); y1 = max(y1, min(h, tileY(k) * TILE + TILE))
        }
        return x1 <= x0 || y1 <= y0 ? nil : [x0, y0, x1, y1]
    }

    /// One channel of a layer's box (0 alpha, 1 red, 2 green, 3 blue), packed row by row.
    private static func channel(_ px: [UInt32], _ w: Int, _ box: [Int], _ c: Int) -> Data {
        let bw = box[2] - box[0], bh = box[3] - box[1]
        var rows: [Data] = []
        rows.reserveCapacity(bh)
        var row = [UInt8](repeating: 0, count: bw)
        let sh = UInt32(max(0, 24 - 8 * c))
        for y in 0..<bh {
            for x in 0..<bw {
                let p = px[(box[1] + y) * w + box[0] + x]
                let a = Int(p >> 24)
                row[x] = c == 0 ? UInt8(a) : (a == 0 ? 0 : UInt8(unpremul(Int((p >> sh) & 255), a)))
            }
            rows.append(packBits(row))
        }
        var out = Data()
        out.be16(1)
        for r in rows { out.be16(r.count) }
        for r in rows { out.append(r) }
        return out
    }

    /// PackBits: runs of a byte, and stretches of others, at most 128 at a time.
    static func packBits(_ src: [UInt8]) -> Data {
        var out = [UInt8]()
        out.reserveCapacity(src.count / 4 + 16)
        var i = 0
        let n = src.count
        while i < n {
            var run = 1
            while i + run < n && run < 128 && src[i + run] == src[i] { run += 1 }
            if run >= 2 {
                out.append(UInt8(257 - run))   // -(run - 1) as a byte
                out.append(src[i])
                i += run
                continue
            }
            var lit = 1
            while i + lit < n && lit < 128 {
                if i + lit + 1 < n && src[i + lit] == src[i + lit + 1] { break }
                lit += 1
            }
            out.append(UInt8(lit - 1))
            out.append(contentsOf: src[i..<(i + lit)])
            i += lit
        }
        return Data(out)
    }

    /// PackBits unpacked (for tests).
    static func unpackBits(_ src: [UInt8], _ size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size)
        var i = 0, o = 0
        while i < src.count && o < size {
            let n = Int(Int8(bitPattern: src[i])); i += 1
            if n >= 0 {
                let k = min(n + 1, size - o, src.count - i)
                for j in 0..<k { out[o + j] = src[i + j] }
                i += n + 1; o += n + 1
            } else if n != -128 {
                let v = src[i]; i += 1
                for _ in 0..<(1 - n) where o < size { out[o] = v; o += 1 }
            }
        }
        return out
    }
}

private extension Data {
    mutating func be16(_ v: Int) { append(UInt8((v >> 8) & 255)); append(UInt8(v & 255)) }
    mutating func be32(_ v: Int) { append(UInt8((v >> 24) & 255)); append(UInt8((v >> 16) & 255)); append(UInt8((v >> 8) & 255)); append(UInt8(v & 255)) }
}
