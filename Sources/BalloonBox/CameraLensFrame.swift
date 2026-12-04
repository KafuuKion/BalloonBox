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

    /// `virtualDepth` is each pixel's nearest virtual surface (`ProjectedSurface.nearestVirtualDepth`), for a photo
    /// whose relative depth is not aligned with the scene.
    static func apply(to image: CGImage, visibleDepth: PhotoFrameDepth? = nil, virtualDepth: [Float]?,
                      photoDepth: ScreenDepth?, depthScale: Float?,
                      lens: CameraLensSettings, extendedOutput: Bool = false,
                      resolvedFocalPixels: Double? = nil, simplifiedBokeh: Bool = false,
                      preparedRelativeRange: ClosedRange<Double>? = nil,
                      opticalCenter: SIMD2<Double> = [0.5, 0.5]) throws -> CGImage {
        guard lens.isEnabled else { return image }
        let width = image.width, height = image.height
        let count = width * height
        let relativeDepth = photoDepth?.accuracy == .relative
        let useRelative = relativeDepth && lens.usesRelativePhotoFocus(hasAlignment: depthScale != nil)
        let inverseRange = useRelative ? (preparedRelativeRange ?? photoDepth.map(relativeInverseRange)) : nil
        let mixed = relativeDepth && depthScale == nil
        let sample: @Sendable (Int, Int, Int) -> (distance: Float, relative: Bool)
        if let visibleDepth {
            guard visibleDepth.width == width, visibleDepth.height == height, visibleDepth.metres.count == count,
                  !mixed else { throw PhotoCheckError("镜头深度与渲染画幅不一致。") }
            let relativeScale = useRelative ? depthScale : nil
            sample = { index, _, _ in
                let metres = visibleDepth.metres[index]
                if let relativeScale { return (metres / relativeScale, true) }
                return (metres, false)
            }
        } else if let virtualDepth, virtualDepth.count == count {
            // Unregistered photos and virtual objects retain independent depth units.
            sample = { index, x, y in
                let recorded = photoDepth?.value(x: x, y: y, colorWidth: width, colorHeight: height)
                let plate = recorded.flatMap { value in depthScale.map { value * $0 } } ?? .infinity
                let object = virtualDepth[index]
                let seesObject = object > 0 && object < plate
                if useRelative {
                    if !seesObject { return (recorded ?? .infinity, true) }
                    if let depthScale { return (object / depthScale, true) }
                }
                return (seesObject ? object : plate, false)
            }
        } else {
            throw PhotoCheckError("镜头深度与渲染画幅不一致。")
        }
        let fx = lens.focalPixels(width: width, height: height, resolvedFocalPixels: resolvedFocalPixels)
        var radii = [Int8](repeating: .min, count: count)

        // Each row is independent; bands of rows run on every core (BX-41 keeps this double-precision step on the CPU).
        let bands = min(height, 64)
        var bandHalo = [Int](repeating: 0, count: bands)
        try Task.checkCancellation()
        radii.withUnsafeMutableBufferPointer { storage in
            let output = UncheckedSendableBuffer(storage)
            bandHalo.withUnsafeMutableBufferPointer { halos in
                let halos = UncheckedSendableBuffer(halos)
                DispatchQueue.concurrentPerform(iterations: bands) { band in
                    var halo = 0
                    for y in (band * height / bands)..<((band + 1) * height / bands) {
                        if Task.isCancelled { return }
                        for x in 0..<width {
                            let index = y * width + x
                            let (distance, relative) = sample(index, x, y)
                            guard distance.isFinite, distance > 0 else { continue }
                            let u = (Double(x) + 0.5) / Double(width)
                            let v = (Double(y) + 0.5) / Double(height)
                            let radius: Double
                            if relative, let inverseRange {
                                let position = relativeProximity(distance, in: inverseRange)
                                radius = lens.relativeRadiusPixels(proximity: mixed ? position : Double(Float(position)), x: u, y: v,
                                                                   width: width, height: height, resolvedFocalPixels: fx,
                                                                   opticalCenter: opticalCenter)
                            } else {
                                radius = lens.metricRadiusPixels(depthMeters: Double(distance), x: u, y: v,
                                                                 width: width, height: height, resolvedFocalPixels: fx,
                                                                 opticalCenter: opticalCenter)
                            }
                            let quantized = CameraLensRender.quantizedRadius(mixed ? Double(Float(radius)) : radius)
                            output.buffer[index] = quantized
                            if quantized != .min { halo = max(halo, abs(Int(quantized))) }
                        }
                    }
                    halos.buffer[band] = halo
                }
            }
        }
        try Task.checkCancellation()
        let halo = bandHalo.max() ?? 0
        guard halo > 0 else { return image }

        let source = try readLinear(image)
        var blurred: [SIMD4<Float>]?
        // BX-41 stage 3: the same kernels on the GPU; a GPU failure other than cancellation blurs this frame on the CPU.
        if let gpu = CameraLensGPU.route() {
            do {
                blurred = try gpu.blur(source, radii: radii, halo: halo, width: width, height: height, lens: lens,
                                       simplified: simplifiedBokeh)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                PhotoGPU.log("lens GPU failed, this frame uses the CPU: \(error)")
            }
        }
        if blurred == nil {
            blurred = if simplifiedBokeh {
                CameraLensRender.approximateBokeh(source, radii: radii, halo: halo, width: width, height: height,
                                                  lens: lens, cancelled: { Task.isCancelled })
            } else {
                CameraLensRender.scatter(source, radii: radii, halo: halo, width: width, height: height,
                                         lens: lens, cancelled: { Task.isCancelled })
            }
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

    static func focus(at point: SIMD2<Double>, visibleDepth: PhotoFrameDepth, photograph: PhotoDepthSnapshot?,
                      lens: CameraLensSettings, previewInputs: PhotoPreviewCache.Inputs,
                      opticalCenter: SIMD2<Double>) -> CameraLensSettings? {
        let (width, height) = (visibleDepth.width, visibleDepth.height)
        guard width > 0, height > 0, (0..<1).contains(point.x), (0..<1).contains(point.y) else { return nil }
        let x = Int(point.x * Double(width)), y = Int(point.y * Double(height))
        let sample = visibleDepth.metres[y * width + x]
        guard sample.isFinite, sample > 0 else { return nil }
        let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
        if let photograph, photograph.map.accuracy == .relative,
           lens.usesRelativePhotoFocus(hasAlignment: photograph.scale != nil) {
            let range = previewInputs.cache.relativeLensRange(for: photograph.map, revision: previewInputs.depthRevision)
            let distance = sample / (photograph.scale ?? 1)
            let proximity = relativeProximity(distance, in: range)
            let renderedProximity = photograph.scale == nil ? proximity : Double(Float(proximity))
            return lens.focused(on: renderedProximity, relative: true, x: u, y: v, width: width, height: height, opticalCenter: opticalCenter)
        }
        return lens.focused(on: Double(sample), relative: false, x: u, y: v, width: width, height: height, opticalCenter: opticalCenter)
    }

    private static func relativeProximity(_ raw: Float, in range: ClosedRange<Double>) -> Double {
        guard range.upperBound > range.lowerBound else { return 0.5 }
        return min(1, max(0, (1 / Double(raw) - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
}
