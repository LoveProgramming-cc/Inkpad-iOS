import AVFoundation
import UIKit

/// A painting written out as a picture, a layered PSD, or its recording as a video.
enum PaintExport {
    enum Kind: String { case png, jpg, psd, mp4 }

    struct Failure: LocalizedError { let errorDescription: String? }

    /// The work, to be done off the main thread, on the painting as it is now.
    @MainActor
    static func job(_ kind: Kind, _ doc: PaintDocument, _ title: String) -> () throws -> URL {
        let layers = doc.layers, w = doc.w, h = doc.h, tex = doc.texture
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(title + "." + kind.rawValue)
        switch kind {
        case .png:
            let paper = doc.paperPixel
            return {
                try Png.encode(flatten(layers, w, h, paper, tex), w, h).write(to: url)
                return url
            }
        case .jpg:
            // A JPEG has no transparency: a transparent painting goes on its paper colour.
            let paper = paperColor(doc.bg, false)
            return {
                guard let img = cgImage(flatten(layers, w, h, paper, tex), w, h), let data = UIImage(cgImage: img).jpegData(compressionQuality: 0.92) else { throw Failure(errorDescription: "JPEG") }
                try data.write(to: url)
                return url
            }
        case .psd:
            let paper = doc.transparent ? 0 : doc.paperPixel
            return {
                try Psd.write(layers, w, h, paper, tex).write(to: url)
                return url
            }
        case .mp4:
            let frames = doc.frames.map(\.data)
            return {
                try video(frames, url)
                return url
            }
        }
    }

    /// The recording as an H.264 video, 30 frames a second, at most 30 seconds long.
    private static func video(_ frames: [Data], _ url: URL) throws {
        guard frames.count > 1, let last = UIImage(data: frames[frames.count - 1])?.cgImage else { throw Failure(errorDescription: tr("还没有录像")) }
        try? FileManager.default.removeItem(at: url)
        // Every frame is drawn at the size of the last (the canvas may have changed size since the first).
        let w = max(2, last.width & ~1), h = max(2, last.height & ~1), fps = 30
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: w * h * 4],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure(errorDescription: "AVAssetWriter") }
        writer.startSession(atSourceTime: .zero)
        let step = max(1, Double(frames.count) / Double(fps * 30))
        var picks = Array(stride(from: 0, to: Double(frames.count), by: step)).map { Int($0) }
        if picks.last != frames.count - 1 { picks.append(frames.count - 1) }
        // The last picture held for a second and a half, as recordings end.
        picks += [Int](repeating: frames.count - 1, count: fps * 3 / 2)
        for (n, k) in picks.enumerated() {
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing { throw writer.error ?? Failure(errorDescription: "AVAssetWriter") }
                Thread.sleep(forTimeInterval: 0.005)
            }
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let b = buffer,
                      let img = UIImage(data: frames[k])?.cgImage else { throw Failure(errorDescription: "CVPixelBuffer") }
                CVPixelBufferLockBaseAddress(b, [])
                let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                c?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                CVPixelBufferUnlockBaseAddress(b, [])
                adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: CMTimeScale(fps)))
            }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { throw writer.error ?? Failure(errorDescription: "AVAssetWriter") }
    }
}
