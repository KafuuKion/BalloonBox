#if os(Linux)
import Foundation

/// Use the original SDR colour and the production registered-photo matte,
/// not the tone-mapped editing proxy or converted HDR output.
func writeRegisteredSDR(photo: Data, record: DepthBrushRecord?, capture: RegisteredPhotoProjection,
                        to output: URL, includeDepth: Bool = false) throws -> [String: Any] {
    let registration = try RegisteredPhotoSource(photo, record: record)
    let source = try LinuxAppleHDRSource.read(photo)
    guard HDRBinary.hasDisplayP3Colorants(source.nativeICC) else {
        throw PhotoCheckError("未核实此照片的原彩色与深度对齐。")
    }
    let orientation = registration.orientation
    var depth = try LinuxRelativeDisparityGrid(registration.still, displayedAs: orientation)
    try record?.restore(into: &depth)
    let base = source.nativeBaseRGB
    let width = orientation.swapsAxes ? base.height : base.width
    let height = orientation.swapsAxes ? base.width : base.height
    guard width == capture.capture.width && height == capture.capture.height,
          abs(Double(width) / Double(height) - Double(depth.width) / Double(depth.height)) < 2 / Double(height) else {
        throw PhotoCheckError("物体彩色、原照片和深度不在同一画幅。")
    }

    var frame = try LinuxAppleHDRPreview(source: source, hdrEnabled: false)
        .render(width: base.width, height: base.height).nativeLinearRGB
    if orientation.swapsAxes {
        let native = frame
        for y in 0..<height {
            for x in 0..<width {
                let src = ((base.height - 1 - x) * base.width + y) * 3, dst = (y * width + x) * 3
                frame[dst] = native[src]; frame[dst + 1] = native[src + 1]; frame[dst + 2] = native[src + 2]
            }
        }
    }
    let result: (scenePixels: Int, hiddenScenePixels: Int, partialEdgePixels: Int)
    let target: URL
    if includeDepth {
        guard capture.capture.foregroundDepthRange == nil, let plane = registration.still.depthPlane else {
            throw PhotoCheckError("保留深度的 SDR HEIC 需要所选物体的实际首击。")
        }
        let composed = try capture.registeredBlend(&frame, width: width, height: height, photoDepth: depth)
        result = (composed.scenePixels, composed.hiddenScenePixels, composed.partialEdgePixels)
        target = output.appendingPathComponent("rgb8.raw")
        try depth.displayRaster(composed.composedSourceDepth).write(to: output.appendingPathComponent("depth.u8"))
        let meta: [String: Any] = ["color": [width, height], "depth": [depth.width, depth.height],
                                   "source": registration.identity.heicSHA256, "item": plane.id]
        try JSONSerialization.data(withJSONObject: meta).write(to: output.appendingPathComponent("registered-sdr.json"))
    } else {
        target = output
        result = try capture.registeredSDRBlend(&frame, width: width, height: height, photoDepth: depth)
    }

    // The handoff to Qt is an upright, full-size SDR sRGB raster. Limit to
    // the sRGB destination gamut only after compositing in linear Display P3.
    @inline(__always)
    func sRGBByte(_ linear: Float) -> UInt8 {
        let v = max(0, min(1, linear))
        let nonlinear = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        return UInt8((nonlinear * 255).rounded())
    }

    let header = includeDepth ? Data() : Data("P6\n\(width) \(height)\n255\n".utf8)
    guard FileManager.default.createFile(atPath: target.path, contents: header) else {
        throw PhotoCheckError("无法准备登记摄影的 SDR 彩色。")
    }
    let file = try FileHandle(forWritingTo: target)
    defer { try? file.close() }
    try file.seekToEnd()
    var row = Data(count: width * 3)
    for y in 0..<height {
        row.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
            for x in 0..<width {
                let index = (y * width + x) * 3, dst = x * 3
                let r = frame[index], g = frame[index + 1], b = frame[index + 2]
                pixels[dst] = sRGBByte(1.224941 * r - 0.224941 * g)
                pixels[dst + 1] = sRGBByte(-0.042057 * r + 1.042057 * g)
                pixels[dst + 2] = sRGBByte(-0.019638 * r - 0.078636 * g + 1.098274 * b)
            }
        }
        try file.write(contentsOf: row)
    }
    return ["publicFrame": [width, height], "scenePixels": result.scenePixels,
            "sceneHidden": result.hiddenScenePixels, "scenePartialOcclusionPixels": result.partialEdgePixels]
}
#endif
