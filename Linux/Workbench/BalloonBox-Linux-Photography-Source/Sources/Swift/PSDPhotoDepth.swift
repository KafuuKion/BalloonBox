#if os(Linux)
import Foundation

/// Output pixel centers in the decoded HEIF primary's cover crop.
/// Used by both the photo color and the associated disparity plane.
struct PSDPhotoCover {
    let sourceWidth, sourceHeight, width, height: Int
    var x = 0.5, y = 0.5

    private var scale: Double {
        max(Double(width) / Double(sourceWidth), Double(height) / Double(sourceHeight))
    }

    func sourceX(_ x: Int) -> Double { sourceCenter(x, output: width, input: sourceWidth, position: self.x) }
    func sourceY(_ y: Int) -> Double { sourceCenter(y, output: height, input: sourceHeight, position: self.y) }

    private func sourceCenter(_ index: Int, output: Int, input: Int, position: Double) -> Double {
        let center = (Double(index) + 0.5 - Double(output) * 0.5) / scale + Double(input - 1) * 0.5
        return center + max(0, Double(input) - Double(output) / scale) * (position - 0.5)
    }
}

enum PSDPhotoDepth {
    static func write(_ original: Data, identity: DepthBrushRecord.SourceIdentity,
                      depthEdit: URL?, width: Int, height: Int, directory: URL,
                      position: (Double, Double) = (0.5, 0.5)) throws {
        let record = try depthEdit.map { try DepthBrushRecord.read($0) }
        if let record, record.sourceIdentity.heicSHA256 != identity.heicSHA256 {
            throw PhotoCheckError("深度修正和这张原背景不同源。")
        }
        // Unsupported original depth must not prevent a color-only export.
        // An explicit correction, on the other hand, must not be dropped.
        // A different aspect needs an actual registration, not stretching.
        guard let still = try? LinuxHEICAuxiliary.read(original), let depth = still.depthPlane,
              depth.width * still.height == depth.height * still.width,
              (try? LinuxAppleHDRSource.usesNativePhotoOrientation(original)) == true,
              let gridOrientation = RelativeDisparityDisplayOrientation(rawValue: record?.displayOrientation ?? 1),
              var grid = try? LinuxRelativeDisparityGrid(still, displayedAs: gridOrientation) else {
            if record != nil {
                throw PhotoCheckError("当前照片深度不能按背景画幅读取；未写出不一致的修正。")
            }
            return
        }
        try record?.restore(into: &grid)
        // Brush coordinates can be authored in a rotated edit pane. Output the
        // repaired native source cells into the *current PSD backdrop* axes.
        // Nearest-cell sampling preserves real codes at depth discontinuities.
        let mapped = PSDPhotoCover(sourceWidth: still.width, sourceHeight: still.height,
                                   width: width, height: height, x: position.0, y: position.1)
        func cell(_ center: Double, in primary: Int, to auxiliary: Int) -> Int {
            min(auxiliary - 1, max(0, Int((center + 0.5) * Double(auxiliary) / Double(primary))))
        }
        let columns = (0..<width).map { cell(mapped.sourceX($0), in: still.width, to: depth.width) }
        var raster = Data(capacity: width * height)
        let native = grid.editedSourceRaster
        for y in 0..<height {
            let base = cell(mapped.sourceY(y), in: still.height, to: depth.height) * depth.width
            for x in columns { raster.append(native[base + x]) }
        }
        let filename = record == nil ? "photo-relative-disparity.u8" : "photo-relative-disparity-edited.u8"
        try raster.write(to: directory.appendingPathComponent(filename), options: .atomic)
    }
}

func prepareRegisteredPSD(source: URL, identity: String, recordURL: URL?,
                          captureDirectory: URL, near: UInt8, far: UInt8) throws {
    let original = try Data(contentsOf: source)
    let record = try recordURL.map(DepthBrushRecord.read)
    let registered = try RegisteredPhotoSource(original, expected: identity, record: record)
    let orientation = registered.orientation, still = registered.still
    var grid = try LinuxRelativeDisparityGrid(still, displayedAs: orientation)
    try record?.restore(into: &grid)
    let projection = try RegisteredPhotoProjection(folder: captureDirectory, nearCode: near, farCode: far,
                                                   colorFile: "scene.rgba")
    let w = projection.capture.width, h = projection.capture.height
    guard (w, h) == (orientation.swapsAxes ? (still.height, still.width) : (still.width, still.height)),
          w * grid.height == h * grid.width else {
        throw PhotoCheckError("分层 PSD 的相机首击和照片深度没有使用同一原画幅。")
    }
    let hdr = try LinuxAppleHDRSource.read(original)
    try LinuxAppleHDRPreview(source: hdr).writePSDBackdrop(width: w, height: h,
        to: captureDirectory.appendingPathComponent("backdrop-linear-p3.rgbf32"), clockwise: orientation == .right)
    try projection.writePSDVisibility(photoDepth: grid,
        to: captureDirectory.appendingPathComponent("photo-visibility.f32"))
    try projection.writePSDOutline(photoDepth: grid,
        to: captureDirectory.appendingPathComponent("photo-outline.f32"))
    // Paint in the same display axes actually used for registration. No
    // reinterpretation as metres or mixing with the virtual depth channel.
    let photo = grid.displayRaster()
    let columns = (0..<w).map { (2*$0+1)*grid.width/(2*w) }
    var raster = Data(capacity: w*h)
    for y in 0..<h {
        let row = ((2*y+1)*grid.height/(2*h))*grid.width
        for x in columns { raster.append(photo[row+x]) }
    }
    let file = record == nil ? "photo-relative-disparity.u8" : "photo-relative-disparity-edited.u8"
    try raster.write(to: captureDirectory.appendingPathComponent(file), options: .atomic)
}
#endif
