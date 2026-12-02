#if os(Linux)
import BBLinuxCrypto
import Foundation

/// Standalone depth editor file, not the .bbproj format. Coordinates refer to the
/// displayed grid of one exact source; there are no pixels or absolute paths here.
struct DepthBrushRecord: Codable {
    struct SourceIdentity: Codable {
        let heicSHA256: String

        init(_ image: Data) throws {
            guard let context = bb_sha256_create() else { throw LinuxHEICAuxiliaryError(message: "无法计算照片指纹。") }
            defer { bb_sha256_destroy(context) }
            var digest = [UInt8](repeating: 0, count: 32)
            guard image.withUnsafeBytes({ bb_sha256_update(context, $0.baseAddress, $0.count) }),
                  bb_sha256_finish(context, &digest) else { throw LinuxHEICAuxiliaryError(message: "无法计算照片指纹。") }
            heicSHA256 = digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    typealias Point = RelativeDisparityPoint

    struct Stroke: Codable {
        let radius: Int
        let uniformDisparityCode: UInt8?
        var points: [Point]
        var islandStrengthPercent: Int? = nil
        var restoreOriginal: Bool? = nil
        var clipPolygon: [Point]? = nil
        struct SamplePair: Codable {
            let first: UInt8
            let last: UInt8
        }
        var gradient: SamplePair? = nil
        var offset: SamplePair? = nil
        // Index of the first point after each visit to the blank area. The
        // whole gesture remains one history step, including after reopen.
        var pathBreaks: [Int]? = nil

        var requiredVersion: Int {
            if radius == 0 { return 8 }
            if pathBreaks != nil { return 7 }
            if offset != nil { return 6 }
            if gradient != nil { return 5 }
            if clipPolygon != nil { return 4 }
            return restoreOriginal == true ? 3 : islandStrengthPercent == nil ? 1 : 2
        }

        /// A redo and a file reopen use the same already-authored coordinates,
        /// captured code and strength. Do not reselect an island from the preview.
        func replay(into grid: inout LinuxRelativeDisparityGrid)
        -> (count: Int, bounds: RelativeDisparityRect)? {
            if let samples = gradient ?? offset {
                guard let clipPolygon, points.count == 2, gradient == nil || offset == nil,
                      uniformDisparityCode == nil, islandStrengthPercent == nil, restoreOriginal != true else { return nil }
                if offset != nil {
                    return grid.offsetSelection(clipPolygon, from: samples.first, to: samples.last)
                }
                return grid.fillGradient(clipPolygon, start: points[0], end: points[1],
                                         first: samples.first, last: samples.last)
            }
            let target: LinuxRelativeDisparityGrid.BrushTarget
            if restoreOriginal == true {
                guard uniformDisparityCode == nil, islandStrengthPercent == nil else { return nil }
                target = .original
            } else {
                guard let code = uniformDisparityCode else { return nil }
                if let strength = islandStrengthPercent {
                    return grid.replaceIsland(points, sample: code,
                                              strengthPercent: strength).map { ($0.points.count, $0.bounds) }
                }
                target = .sample(code)
            }
            guard let first = points.first else { return nil }
            _ = grid.beginStroke(x: first.x, y: first.y, radius: radius, target: target, clipPolygon: clipPolygon)
            let breaks = Set(pathBreaks ?? [])
            for index in points.indices.dropFirst() {
                let point = points[index]
                _ = grid.extendStroke(x: point.x, y: point.y, startingNewSegment: breaks.contains(index))
            }
            return grid.completeStroke()
        }
    }

    struct Projection: Codable {
        let sourceNameHint: String
        let pngSHA256: String
        var x: Int, y: Int
        var relativeDisparityCode: UInt8

        var payload: [String:Any] {
            ["sourceNameHint":sourceNameHint,"pngSHA256":pngSHA256,"x":x,"y":y,
             "relativeDisparityCode":Int(relativeDisparityCode)]
        }
    }

    let version: Int
    let sourceNameHint: String
    let sourceIdentity: SourceIdentity
    let displayOrientation: Int
    let strokes: [Stroke]
    let projection: Projection?

    static func read(_ url: URL) throws -> Self {
        let record = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard (1...8).contains(record.version), [1, 6].contains(record.displayOrientation) else {
            throw LinuxHEICAuxiliaryError(message: "不支持这份深度笔刷记录。")
        }
        return record
    }

    func write(_ url: URL) throws {
        guard url.lastPathComponent.hasSuffix(".depth-edit.json") else {
            throw LinuxHEICAuxiliaryError(message: "深度笔刷记录须使用 .depth-edit.json 后缀。")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    func restore(into grid: inout LinuxRelativeDisparityGrid) throws {
        for stroke in strokes {
            guard stroke.requiredVersion <= version, !stroke.points.isEmpty, stroke.radius >= 0, stroke.radius <= max(grid.width, grid.height),
                  stroke.points.allSatisfy({ (0..<grid.width).contains($0.x) && (0..<grid.height).contains($0.y) }),
                  stroke.pathBreaks?.allSatisfy({ $0 > 0 && $0 < stroke.points.count }) ?? true else {
                throw LinuxHEICAuxiliaryError(message: "深度笔刷记录包含无法恢复的路径。")
            }
            if stroke.islandStrengthPercent != nil {
                guard stroke.replay(into: &grid)?.count == stroke.points.count else {
                    throw LinuxHEICAuxiliaryError(message: "源照片的局部修正状态与记录不一致。")
                }
            } else if stroke.replay(into: &grid) == nil {
                throw LinuxHEICAuxiliaryError(message: "源照片的笔迹状态与记录不一致。")
            }
        }
    }
}
#endif
