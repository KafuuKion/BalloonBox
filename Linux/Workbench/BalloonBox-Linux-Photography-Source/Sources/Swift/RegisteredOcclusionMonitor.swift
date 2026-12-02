import Foundation

/// Registration is available from the real associated native planes, not
/// from one sample filename or SHA allowlist. Explicit crop/rotation/mirror
/// needs a calibrated mapping; never silently stretch or rotate one plane.
struct RegisteredPhotoSource {
    let identity: DepthBrushRecord.SourceIdentity
    let still: LinuxHEICAuxiliary.Still
    let orientation: RelativeDisparityDisplayOrientation
    let lens: PhotoImportLens?

    init(_ original: Data, expected: String? = nil, record: DepthBrushRecord? = nil) throws {
        identity = try DepthBrushRecord.SourceIdentity(original)
        guard expected == nil || expected == identity.heicSHA256,
              record == nil || record?.sourceIdentity.heicSHA256 == identity.heicSHA256 else {
            throw PhotoCheckError("照片或深度修正与本次拍摄不一致。")
        }
        lens = try LinuxAppleHDRSource.captureLens(original)
        still = try LinuxHEICAuxiliary.read(original)
        guard still.nativeItemGeometry, still.depthIDs.count == 1, still.hdrGainMaps.count == 1,
              let disparity = still.depthPlane,
              disparity.width * still.height == disparity.height * still.width,
              let gain = still.hdrGainMaps.first, gain.width * still.height == gain.height * still.width,
              lens?.exifOrientation == nil || lens?.exifOrientation == 1,
              let axis = RelativeDisparityDisplayOrientation(rawValue: record?.displayOrientation ?? 1) else {
            throw PhotoCheckError("未能核实原照片、Apple HDR 增益和关联视差的同轴画幅。")
        }
        orientation = axis
    }

    var size: (Int, Int) { orientation.swapsAxes ? (still.height, still.width) : (still.width, still.height) }
}

private struct RegisteredOcclusionMonitor {
    let originalBytes: Data
    let depth: LinuxRelativeDisparityGrid
    let original: LinuxRelativeDisparityGrid?
    let size: (Int, Int)

    init(photo: URL, record: DepthBrushRecord?, pair: Bool) throws {
        originalBytes = try Data(contentsOf: photo)
        let source = try RegisteredPhotoSource(originalBytes, record: record)
        var adjusted = try LinuxRelativeDisparityGrid(source.still, displayedAs: source.orientation)
        // Both mattes use the same authored orientation; the original is the
        // unedited grid, not a second independently opened photograph.
        original = pair ? adjusted : nil
        try record?.restore(into: &adjusted)
        depth = adjusted
        size = source.size
    }

    private func samplesWholeGate(_ w: Int, _ h: Int) -> Bool {
        guard w > 0, h > 0, w <= size.0, h <= size.1 else { return false }
        // A window-sized raster has an integral short edge. The render still
        // uses the original photo gate; only its sample count was rounded.
        if size.0 >= size.1 {
            return h == max(1, (2 * w * size.1 + size.0) / (2 * size.0))
        }
        return w == max(1, (2 * h * size.0 + size.1) / (2 * size.1))
    }

    func render(folder: URL, near: UInt8, far: UInt8, width: Int, height: Int,
                preview: Bool) throws -> (Data, Data?) {
        let capture = try RegisteredPhotoProjection(folder: folder, nearCode: near, farCode: far)
        let w = capture.capture.width, h = capture.capture.height
        if preview {
            guard w == size.0, h == size.1 else {
                throw PhotoCheckError("物体捕捉和照片深度不在同一个画幅。")
            }
        } else {
            // The doubled raster inherits the output's rounded aspect;
            // it is the same gate, with a 2×2 ray grid per monitor pixel.
            let expectedGrid = (w == width && h == height) || (w == 2*width && h == 2*height)
            guard samplesWholeGate(width, height), expectedGrid, w <= size.0, h <= size.1,
                  capture.capture.fixedDepthCalibration == true else {
                throw PhotoCheckError("监看只使用同一原照比例和已登记距离。")
            }
        }
        let repaired = try capture.occlusionPreview(width: width, height: height, photoDepth: depth)
        let before = try original.map { try capture.occlusionPreview(width: width, height: height, photoDepth: $0) }
        return (repaired, before)
    }
}

func exportRegisteredForeground(_ photo: URL, record: DepthBrushRecord?, folder: URL, near: UInt8, far: UInt8,
                                to output: URL) throws -> [String: Any] {
    let source = try RegisteredOcclusionMonitor(photo: photo, record: record, pair: false)
    let capture = try RegisteredPhotoProjection(folder: folder, nearCode: near, farCode: far)
    guard capture.capture.width == source.size.0, capture.capture.height == source.size.1 else {
        throw PhotoCheckError("物体捕捉和照片深度不在同一个画幅。")
    }
    return try capture.writeForeground(photoDepth: source.depth, to: output)
}

private func photoFileVersion(_ photo: URL) throws -> [FileAttributeKey: NSObject] {
    let attributes = try FileManager.default.attributesOfItem(atPath: photo.resolvingSymlinksInPath().path)
    return [.systemNumber, .systemFileNumber, .size, .modificationDate].reduce(into: [:]) {
        $0[$1] = attributes[$1] as? NSObject
    }
}

func runRegisteredOcclusion(_ args: [String], near: UInt8, far: UInt8, width: Int, height: Int) throws {
    let photo = asURL(args[1]), folder = asURL(args[3])
    let record = args[2] == "-" ? nil : try DepthBrushRecord.read(asURL(args[2]))
    let preview = args[0] == "registered-occlusion-preview"
    let live = args.count == 9 && !preview
    var version = live ? try photoFileVersion(photo) : [:]
    let monitor = try RegisteredOcclusionMonitor(photo: photo, record: record,
                                                 pair: args[0] == "registered-occlusion-monitor-pair")
    let output = FileHandle.standardOutput

    func render() throws {
        let (repaired, original) = try monitor.render(folder: folder, near: near, far: far,
                                                       width: width, height: height, preview: preview)
        if live { try output.write(contentsOf: Data("frame\n".utf8)) }
        try output.write(contentsOf: repaired)
        if let original { try output.write(contentsOf: original) }
    }
    if !live {
        try render()
        return
    }

    // Keep only the registered source and small oriented disparity grids.
    // Each request consumes the actual new geometry projection from VTK.
    try output.write(contentsOf: Data("ready\n".utf8))
    while readLine() == "render" {
        do {
            let pendingVersion = try photoFileVersion(photo)
            if pendingVersion != version {
                guard try Data(contentsOf: photo) == monitor.originalBytes else {
                    throw PhotoCheckError("背景原文件已变化，请重联原背景。")
                }
                version = pendingVersion
            }
        } catch {
            try output.write(contentsOf: Data("source-unavailable\n".utf8))
            continue
        }
        do {
            try render()
        } catch {
            let message = error.localizedDescription.components(separatedBy: .newlines).joined(separator: " ")
            try output.write(contentsOf: Data(("error " + message + "\n").utf8))
        }
    }
}
