import Foundation
import zlib

// PNG written and read by the app itself, as the other editions do, so a painting's tiles are the
// same kind of file everywhere (K:core/paint/Png.kt). Pixels in memory are premultiplied ARGB
// (UInt32, alpha in the top byte); a PNG holds straight RGBA, 8 bits a channel.

enum Png {
    private static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    /// `w` × `h` premultiplied ARGB pixels as an RGBA PNG.
    static func encode(_ px: [UInt32], _ w: Int, _ h: Int, level: Int32 = 6) -> Data {
        var raw = [UInt8](repeating: 0, count: (w * 4 + 1) * h)
        var row = [UInt8](repeating: 0, count: w * 4)
        var prev = [UInt8](repeating: 0, count: w * 4)
        var o = 0
        for y in 0..<h {
            for x in 0..<w {
                let c = px[y * w + x]
                let a = Int(c >> 24)
                let i = x * 4
                if a == 0 {
                    row[i] = 0; row[i + 1] = 0; row[i + 2] = 0; row[i + 3] = 0
                } else {
                    row[i] = UInt8(unpremul(Int((c >> 16) & 255), a))
                    row[i + 1] = UInt8(unpremul(Int((c >> 8) & 255), a))
                    row[i + 2] = UInt8(unpremul(Int(c & 255), a))
                    row[i + 3] = UInt8(a)
                }
            }
            // Filter "up": painted tiles are smooth from row to row, and it costs nothing to undo.
            raw[o] = 2; o += 1
            for i in 0..<row.count { raw[o] = row[i] &- prev[i]; o += 1 }
            prev = row
        }
        var out = Data(signature)
        var ihdr = Data(count: 13)
        put32(&ihdr, 0, UInt32(w)); put32(&ihdr, 4, UInt32(h))
        ihdr[8] = 8; ihdr[9] = 6
        chunk(&out, "IHDR", ihdr)
        var len = compressBound(uLong(raw.count))
        var z = [UInt8](repeating: 0, count: Int(len))
        _ = compress2(&z, &len, raw, uLong(raw.count), level)
        chunk(&out, "IDAT", Data(z[0..<Int(len)]))
        chunk(&out, "IEND", Data())
        return out
    }

    struct Decoded { let w: Int; let h: Int; let px: [UInt32] }

    struct Failure: Error { let text: String }

    /// Any 8-bit, non-interlaced PNG (grey, RGB, palette, with or without alpha) as premultiplied ARGB.
    static func decode(_ data: Data) throws -> Decoded {
        let bytes = [UInt8](data)
        guard bytes.count > 8, Array(bytes[0..<8]) == signature else { throw Failure(text: "not a PNG") }
        var at = 8
        var w = 0, h = 0, depth = 0, type = 0, interlace = 0
        var idat = [UInt8]()
        var palette: [UInt8]? = nil
        var trns: [UInt8]? = nil
        loop: while at + 8 <= bytes.count {
            let len = Int(get32(bytes, at))
            let name = String(bytes: bytes[(at + 4)..<(at + 8)], encoding: .isoLatin1) ?? ""
            let d = at + 8
            guard d + len <= bytes.count else { break }
            switch name {
            case "IHDR":
                w = Int(get32(bytes, d)); h = Int(get32(bytes, d + 4))
                depth = Int(bytes[d + 8]); type = Int(bytes[d + 9]); interlace = Int(bytes[d + 12])
            case "PLTE": palette = Array(bytes[d..<(d + len)])
            case "tRNS": trns = Array(bytes[d..<(d + len)])
            case "IDAT": idat.append(contentsOf: bytes[d..<(d + len)])
            case "IEND": break loop
            default: break
            }
            at = d + len + 4
        }
        guard depth == 8, interlace == 0 else { throw Failure(text: "unsupported PNG") }
        let channels: Int
        switch type { case 0: channels = 1; case 2: channels = 3; case 3: channels = 1; case 4: channels = 2; case 6: channels = 4
        default: throw Failure(text: "PNG colour type \(type)") }
        let stride = w * channels
        var raw = [UInt8](repeating: 0, count: (stride + 1) * h)
        var rawLen = uLongf(raw.count)
        let rc = uncompress(&raw, &rawLen, idat, uLong(idat.count))
        guard rc == Z_OK || rc == Z_BUF_ERROR else { throw Failure(text: "damaged PNG") }
        var cur = [UInt8](repeating: 0, count: stride)
        var prev = [UInt8](repeating: 0, count: stride)
        var px = [UInt32](repeating: 0, count: w * h)
        for y in 0..<h {
            let base = y * (stride + 1)
            let filter = raw[base]
            for i in 0..<stride {
                let x = Int(raw[base + 1 + i])
                let a = i >= channels ? Int(cur[i - channels]) : 0
                let b = Int(prev[i])
                let c = i >= channels ? Int(prev[i - channels]) : 0
                let v: Int
                switch filter {
                case 1: v = x + a
                case 2: v = x + b
                case 3: v = x + ((a + b) >> 1)
                case 4: v = x + paeth(a, b, c)
                default: v = x
                }
                cur[i] = UInt8(truncatingIfNeeded: v)
            }
            for x in 0..<w {
                var r = 0, g = 0, bl = 0, al = 255
                let i = x * channels
                switch type {
                case 0:
                    r = Int(cur[i]); g = r; bl = r
                    if let t = trns, t.count >= 2, Int(t[1]) == r { al = 0 }
                case 2: r = Int(cur[i]); g = Int(cur[i + 1]); bl = Int(cur[i + 2])
                case 3:
                    let k = Int(cur[i])
                    if let p = palette, k * 3 + 2 < p.count { r = Int(p[k * 3]); g = Int(p[k * 3 + 1]); bl = Int(p[k * 3 + 2]) }
                    if let t = trns, k < t.count { al = Int(t[k]) }
                case 4: r = Int(cur[i]); g = r; bl = r; al = Int(cur[i + 1])
                default: r = Int(cur[i]); g = Int(cur[i + 1]); bl = Int(cur[i + 2]); al = Int(cur[i + 3])
                }
                px[y * w + x] = al == 0 ? 0 : UInt32(al) << 24 | UInt32(premul(r, al)) << 16 | UInt32(premul(g, al)) << 8 | UInt32(premul(bl, al))
            }
            swap(&cur, &prev)
        }
        return Decoded(w: w, h: h, px: px)
    }

    private static func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
        let p = a + b - c
        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
        return pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
    }

    private static func chunk(_ out: inout Data, _ name: String, _ data: Data) {
        var head = Data(count: 4)
        put32(&head, 0, UInt32(data.count))
        out.append(head)
        let n = Data(name.utf8)
        out.append(n)
        out.append(data)
        var crc = crc32(0, nil, 0)
        n.withUnsafeBytes { crc = crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        data.withUnsafeBytes { b in if b.count > 0 { crc = crc32(crc, b.bindMemory(to: Bytef.self).baseAddress, uInt(b.count)) } }
        var tail = Data(count: 4)
        put32(&tail, 0, UInt32(crc))
        out.append(tail)
    }

    private static func put32(_ b: inout Data, _ at: Int, _ v: UInt32) {
        b[at] = UInt8(v >> 24); b[at + 1] = UInt8((v >> 16) & 255); b[at + 2] = UInt8((v >> 8) & 255); b[at + 3] = UInt8(v & 255)
    }

    private static func get32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }
}

/// v × a / 255, rounded.
@inline(__always) func premul(_ v: Int, _ a: Int) -> Int {
    let t = v * a + 128
    return (t + (t >> 8)) >> 8
}

/// The straight value of a premultiplied channel `v` at alpha `a` (a > 0).
@inline(__always) func unpremul(_ v: Int, _ a: Int) -> Int { min(255, (v * 255 + a / 2) / a) }
