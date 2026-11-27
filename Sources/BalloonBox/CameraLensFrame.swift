import CoreGraphics
import Foundation
import simd

// The photographic lens reads the visible pinhole surface. It never writes back
// depth, resource metadata, or the registered pose of a supplied photograph.
enum CameraLensFrame {
    private static let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.floatComponents.rawValue |
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)

    static func intrinsics(_ lens: CameraLensSettings, fixedPhoto: Bool, recorded: PhotoIntrinsics?,
                           width: Int, height: Int, equivalentFocalLengthMM: Double? = nil) -> PhotoIntrinsics? {
        if let recorded { return recorded }
        if let equivalentFocalLengthMM,
           let intrinsics = WorkspaceCamera.intrinsics(equivalentFocalLengthMM: equivalentFocalLengthMM,
                                                       width: width, height: height) { return intrinsics }
        guard lens.isEnabled, !fixedPhoto, width > 0, height > 0 else { return nil }
        let focal = Float(lens.focalPixels(width: width, height: height))
        return PhotoIntrinsics(focal: SIMD2(focal / Float(width), focal / Float(height)), center: SIMD2(repeating: 0.5))
    }

    static func apply(to image: CGImage, surface: ProjectedSurface, photoDepth: ScreenDepth?, depthScale: Float?,
                      lens: CameraLensSettings, extendedOutput: Bool = false,
                      resolvedFocalPixels: Double? = nil, simplifiedBokeh: Bool = false,
                      preparedRelativeRange: ClosedRange<Double>? = nil) throws -> CGImage {
        guard lens.isEnabled else { return image }
        let width = image.width, height = image.height
        let count = width * height
        guard surface.cameraDepth.count == count else { throw PhotoCheckError("镜头深度与渲染画幅不一致。") }
        let relativeDepth = photoDepth?.accuracy == .relative
        let useRelative = relativeDepth && lens.usesRelativePhotoFocus(hasAlignment: depthScale != nil)
        let inverseRange = useRelative ? (preparedRelativeRange ?? photoDepth.map(relativeInverseRange)) : nil
        let mixed = relativeDepth && depthScale == nil
        let fx = lens.focalPixels(width: width, height: height, resolvedFocalPixels: resolvedFocalPixels)
        var radii = [Int8](repeating: .min, count: count)
        var halo = 0

        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let index = y * width + x
                let recorded = photoDepth?.value(x: x, y: y, colorWidth: width, colorHeight: height)
                let plateDistance = recorded.flatMap { value in depthScale.map { value * $0 } } ?? .infinity
                let opaque = surface.cameraDepth[index]
                // Alpha-mask rejection already took place in the projector. A
                // visible blend uses its nearest covered front surface here.
                let blend = surface.fragments[index]?.lazy.filter { $0.color.w > 0 }.map(\.depth).min() ?? .infinity
                let objectDistance = min(opaque, blend)
                let seesObject = objectDistance > 0 && objectDistance < plateDistance
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let radius: Double
                if let inverseRange {
                    if seesObject && mixed {
                        // Unregistered photo depths cannot order virtual objects. The
                        // compositor places objects in front, and their focus remains metric.
                        radius = lens.metricRadiusPixels(depthMeters: Double(objectDistance), x: u, y: v,
                                                         width: width, height: height, resolvedFocalPixels: fx)
                    } else {
                        let raw = seesObject ? depthScale.map { objectDistance / $0 } : recorded
                        guard let raw, raw.isFinite, raw > 0 else { continue }
                        let position = relativeProximity(raw, in: inverseRange)
                        // Registered relative maps have historically used Float normalized proximity.
                        radius = lens.relativeRadiusPixels(proximity: mixed ? position : Double(Float(position)), x: u, y: v,
                                                           width: width, height: height, resolvedFocalPixels: fx)
                    }
                } else {
                    let metres = seesObject ? objectDistance : plateDistance
                    guard metres.isFinite, metres > 0 else { continue }
                    radius = lens.metricRadiusPixels(depthMeters: Double(metres), x: u, y: v,
                                                     width: width, height: height, resolvedFocalPixels: fx)
                }
                let quantized = CameraLensRender.quantizedRadius(mixed ? Double(Float(radius)) : radius)
                radii[index] = quantized
                if quantized != .min { halo = max(halo, abs(Int(quantized))) }
            }
        }
        guard halo > 0 else { return image }

        let source = try readLinear(image)
        let blurred = if simplifiedBokeh {
            CameraLensRender.approximateBokeh(source, radii: radii, halo: halo, width: width, height: height,
                                              lens: lens, cancelled: { Task.isCancelled })
        } else {
            CameraLensRender.scatter(source, radii: radii, halo: halo, width: width, height: height,
                                     lens: lens, cancelled: { Task.isCancelled })
        }
        guard let blurred else { throw CancellationError() }
        let master = try makeLinearImage(blurred, width: width, height: height)
        if extendedOutput { return master }
        return try RGBAImage(master).cgImage()
    }

    static func readLinear(_ image: CGImage) throws -> [SIMD4<Float>] {
        let width = image.width, height = image.height
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 32, bytesPerRow: width * 16, space: workingSpace, bitmapInfo: bitmapInfo.rawValue) else { return false }
            context.setEDRTargetHeadroom(0)
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw PhotoCheckError("无法读取线性镜头像素。") }
        return pixels
    }

    static func makeLinearImage(_ pixels: [SIMD4<Float>], width: Int, height: Int) throws -> CGImage {
        let bytes = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128,
                bytesPerRow: width * 16, space: workingSpace, bitmapInfo: bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("无法生成线性镜头画面。")
        }
        return image
    }

    static func relativeInverseRange(_ depth: ScreenDepth) -> ClosedRange<Double> {
        let values = depth.values.compactMap { value -> Double? in
            value.isFinite && value > 0 ? 1 / Double(value) : nil
        }.sorted()
        guard !values.isEmpty else { return 0...0 }
        let tail = (values.count - 1) / 100
        return values[tail]...values[values.count - 1 - tail]
    }

    private static func relativeProximity(_ raw: Float, in range: ClosedRange<Double>) -> Double {
        guard range.upperBound > range.lowerBound else { return 0.5 }
        return min(1, max(0, (1 / Double(raw) - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
}
