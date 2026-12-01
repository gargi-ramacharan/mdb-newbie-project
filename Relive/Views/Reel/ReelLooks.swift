import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Colour grades for a reel's photos, made with the iPhone's built-in Core Image filters.
/// Applied once per photo when the reel loads, so playback and export just draw the result.
enum ReelLooks {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func apply(_ look: ReelPlan.Look, to image: UIImage) -> UIImage {
        guard look != .natural, let input = CIImage(image: image) else { return image }
        let output: CIImage?
        switch look {
        case .natural:
            output = input
        case .warm:
            output = tint(saturate(input, by: 1.08, contrast: 1.03), red: 1.07, green: 1.0, blue: 0.9)
        case .cool:
            output = tint(saturate(input, by: 0.95, contrast: 1.04), red: 0.92, green: 0.99, blue: 1.08)
        case .vivid:
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = saturate(input, by: 1.25, contrast: 1.1)
            vibrance.amount = 0.5
            output = vibrance.outputImage
        case .film:
            // Faded, warm and soft in the corners, like a print.
            let fade = CIFilter.photoEffectTransfer()
            fade.inputImage = input
            output = vignette(fade.outputImage, intensity: 0.7)
        case .mono:
            let noir = CIFilter.photoEffectNoir()
            noir.inputImage = input
            output = vignette(noir.outputImage, intensity: 0.4)
        }
        guard let output, let cg = context.createCGImage(output, from: input.extent) else { return image }
        return UIImage(cgImage: cg, scale: image.scale, orientation: .up)
    }

    private static func saturate(_ image: CIImage, by saturation: Float, contrast: Float) -> CIImage {
        let controls = CIFilter.colorControls()
        controls.inputImage = image
        controls.saturation = saturation
        controls.contrast = contrast
        return controls.outputImage ?? image
    }

    /// Multiplies each channel, for warming and cooling.
    private static func tint(_ image: CIImage, red: CGFloat, green: CGFloat, blue: CGFloat) -> CIImage? {
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.rVector = CIVector(x: red, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: green, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: blue, w: 0)
        return matrix.outputImage
    }

    private static func vignette(_ image: CIImage?, intensity: Float) -> CIImage? {
        guard let image else { return nil }
        let filter = CIFilter.vignette()
        filter.inputImage = image
        filter.intensity = intensity
        filter.radius = Float(max(image.extent.width, image.extent.height)) * 0.004
        return filter.outputImage?.cropped(to: image.extent)
    }
}
