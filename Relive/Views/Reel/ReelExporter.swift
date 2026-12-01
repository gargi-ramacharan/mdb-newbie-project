import AVFoundation
import UIKit

/// Writes a reel to an MP4 (1080 x 1920, 30 fps, H.264, no sound), drawing every frame with
/// the same renderer the player uses.
enum ReelExporter {
    enum ExportError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let reason): "The video couldn't be made. \(reason)"
            }
        }
    }

    static let fps: Int32 = 30

    static func export(_ renderer: ReelRenderer, name: String,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try write(renderer, name: name, progress: progress)
        }.value
    }

    private static func write(_ renderer: ReelRenderer, name: String,
                              progress: @Sendable (Double) -> Void) throws -> URL {
        let safe = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safe.isEmpty ? "trip" : safe)-highlights.mp4")
        try? FileManager.default.removeItem(at: url)

        let width = Int(ReelAssets.canvas.width), height = Int(ReelAssets.canvas.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ])
        guard writer.canAdd(input) else { throw ExportError.failed("The video writer refused its settings.") }
        writer.add(input)
        guard writer.startWriting() else { throw ExportError.failed(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)

        let frames = Int((renderer.duration * Double(fps)).rounded(.up))
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            guard let pool = adaptor.pixelBufferPool else { throw ExportError.failed("No frame buffers.") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw ExportError.failed("Couldn't make a frame.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                // Bitmap contexts count up from the bottom; the renderer draws top-down like UIKit.
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
                renderer.draw(at: Double(frame) / Double(fps), in: context)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                throw ExportError.failed(writer.error?.localizedDescription ?? "A frame was refused.")
            }
            if frame % 15 == 0 { progress(Double(frame) / Double(frames)) }
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw ExportError.failed(writer.error?.localizedDescription ?? "")
        }
        progress(1)
        return url
    }
}
