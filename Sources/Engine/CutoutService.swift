import UIKit
import CoreImage
import Vision

/// Finds the main subject of a photo on the device (Apple Vision; people only before iOS 17) and lifts it from the background.
/// Nothing is uploaded and nothing costs money.
enum CutoutService {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// Black and white mask the size of `image`: white is the subject. Nil if no subject was found.
    static func subjectMask(for image: CGImage) async -> CIImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CIImage?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: maskSync(for: image))
            }
        }
    }

    /// The subject with a transparent background, same pixel size as `image`. Nil if no subject was found.
    static func cutout(_ image: CGImage) async -> CGImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: cutoutSync(image))
            }
        }
    }

    private static func cutoutSync(_ image: CGImage) -> CGImage? {
        guard #available(iOS 17.0, *) else {
            guard let mask = personMask(for: image) else { return nil }
            let source = CIImage(cgImage: image)
            let clear = CIImage(color: .clear).cropped(to: source.extent)
            let out = source.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: mask])
            return ciContext.createCGImage(out, from: source.extent)
        }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty else { return debugCutout(image) }
            let buffer = try result.generateMaskedImage(
                ofInstances: result.allInstances,
                from: handler,
                croppedToInstancesExtent: false
            )
            let ci = CIImage(cvPixelBuffer: buffer)
            return ciContext.createCGImage(ci, from: ci.extent)
        } catch {
            return debugCutout(image)
        }
    }

    private static func maskSync(for image: CGImage) -> CIImage? {
        guard #available(iOS 17.0, *) else { return personMask(for: image) }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let result = request.results?.first, !result.allInstances.isEmpty else { return debugMask(image) }
            let buffer = try result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
            return CIImage(cvPixelBuffer: buffer)
        } catch {
            return debugMask(image)
        }
    }

    /// iOS 16 has no general subject finder, so Apple's person segmentation (people only) stands in.
    /// Returns a grey mask the size of `image`, or nil when no person is found.
    private static func personMask(for image: CGImage) -> CIImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let buffer = request.results?.first?.pixelBuffer else { return nil }
        let red = CIVector(x: 1, y: 0, z: 0, w: 0)
        let small = CIImage(cvPixelBuffer: buffer).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": red, "inputGVector": red, "inputBVector": red,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        // An empty mask means nobody was found.
        let average = small.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: small.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        ciContext.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                         format: .RGBA8, colorSpace: nil)
        guard pixel[0] > 1 else { return nil }
        return small.transformed(by: CGAffineTransform(scaleX: CGFloat(image.width) / small.extent.width,
                                                       y: CGFloat(image.height) / small.extent.height))
    }

    /// Extra sentence for "nothing found" messages on systems that can only find people.
    static var olderSystemNote: String {
        if #available(iOS 17.0, *) { return "" }
        return " On iOS 16, only people can be detected."
    }

    #if DEBUG
    /// The CI simulator has no Neural Engine, so Vision cannot find a subject there. For store screenshots only, a mask made offline
    /// for the sample portrait stands in. Release builds do not contain this code.
    private static func debugMask(_ image: CGImage) -> CIImage? {
        guard let mask = DebugMasks.current else { return nil }
        let ci = CIImage(cgImage: mask)
        let scaled = ci.transformed(by: CGAffineTransform(
            scaleX: CGFloat(image.width) / ci.extent.width, y: CGFloat(image.height) / ci.extent.height))
        return scaled
    }

    private static func debugCutout(_ image: CGImage) -> CGImage? {
        guard let mask = debugMask(image) else { return nil }
        let source = CIImage(cgImage: image)
        let clear = CIImage(color: .clear).cropped(to: source.extent)
        let out = source.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: mask])
        return ciContext.createCGImage(out, from: source.extent)
    }
    #else
    private static func debugMask(_ image: CGImage) -> CIImage? { nil }
    private static func debugCutout(_ image: CGImage) -> CGImage? { nil }
    #endif
}
