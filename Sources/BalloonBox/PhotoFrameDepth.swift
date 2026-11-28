import Foundation

/// Depth of the first visible surface along camera Z. Infinity marks pixels without depth.
struct PhotoFrameDepth: Sendable {
    let width: Int
    let height: Int
    let metres: [Float]
    // One reference point aligns scene units, while the original sensor accuracy remains relative.
    var isRelative = false
    var relativeDepthIsInSceneMetres = false

    static func preview(photo: FixedCameraPhoto, depthScale: Float?, surface: ProjectedSurface,
                        retainVirtualDepth: Bool = false) throws -> Self? {
        let (width, height) = (surface.color.width, surface.color.height)
        guard surface.cameraDepth.count == width * height else {
            throw PhotoCheckError("轻量预览的深度尺寸与画面不一致。")
        }
        // The z-buffer contains fragments accepted by opaque or alpha-mask rasterization.
        // Blended fragments use the first layer with positive coverage, including in front of opaque faces.
        var virtual = surface.cameraDepth
        for (index, fragments) in surface.fragments {
            try Task.checkCancellation()
            for fragment in fragments where fragment.color.w > 0 && fragment.depth > 0 {
                virtual[index] = min(virtual[index], fragment.depth)
            }
        }
        return try composited(photo: photo, depthScale: depthScale, width: width, height: height, virtualDepth: virtual,
                              retainVirtualDepth: retainVirtualDepth)
    }

    static func composited(photo: FixedCameraPhoto, depthScale: Float?, width: Int, height: Int,
                           virtualDepth: [Float],
                           resolvedPhotoRegion: (columns: Range<Int>, rows: Range<Int>)? = nil,
                           retainVirtualDepth: Bool = false) throws -> Self? {
        guard width > 0, height > 0, width <= Int.max / height, virtualDepth.count == width * height else {
            throw PhotoCheckError("摄影深度尺寸与画面不一致。")
        }
        let plate = photo.depth
        let relativeOnly = plate?.accuracy == .relative && depthScale == nil
        // A mixed PSD can still report metric virtual pixels. Leave the
        // unaligned photo pixels empty rather than mixing two distance scales.
        let omitPlate = relativeOnly && retainVirtualDepth && virtualDepth.contains { $0.isFinite && $0 > 0 }
        let scale = depthScale ?? 1
        guard scale > 0 && scale.isFinite else { throw PhotoCheckError("无法使用当前的照片深度比例。") }
        var values = virtualDepth
        var hasSurface = false
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let pixel = y * width + x
                let virtual = values[pixel]
                if let resolvedPhotoRegion, resolvedPhotoRegion.rows.contains(y), resolvedPhotoRegion.columns.contains(x) {
                    hasSurface = hasSurface || virtual.isFinite
                    continue
                }
                var nearest = Float.infinity
                if virtual.isFinite, virtual > 0 {
                    // An unregistered photo has no common distance scale with virtual geometry.
                    if relativeOnly && !retainVirtualDepth { return nil }
                    nearest = virtual
                }
                if !omitPlate, let sample = plate?.value(x: x, y: y, colorWidth: width, colorHeight: height) {
                    let projected = sample * scale
                    if projected.isFinite, projected > 0 { nearest = min(nearest, projected) }
                }
                if values[pixel] != nearest { values[pixel] = nearest }
                if nearest.isFinite { hasSurface = true }
            }
        }
        guard hasSurface else { return nil }
        let isRelative = !omitPlate && plate?.accuracy == .relative
        return Self(width: width, height: height, metres: values, isRelative: isRelative,
                    relativeDepthIsInSceneMetres: isRelative && depthScale != nil)
    }
}
