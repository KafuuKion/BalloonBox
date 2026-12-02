import Foundation
import Dispatch

func respond(_ response: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([10]))
}

struct Command: Decodable {
    let op: String
    var x: Int?, y: Int?, radius: Int?, strength: Int?
    var points: [[Int]]?
    var pathBreaks: [Int]?
    var destination: String?
    var photoPath: String?, modelPath: String?
    var modelWidth: Int?, modelHeight: Int?
    var placement: UInt8?
    var pngSHA256: String?, pngNameHint: String?
    var includeProjection: Bool?
    var guided: Bool?
    var restoreOriginal: Bool?
    var clipPolygon: [DepthBrushRecord.Point]?
    var historyIndex: Int?
}

do {
    var args = CommandLine.arguments
    var undoLimit = 0
    if args.count > 2, args[1] == "--undo-limit", let limit = Int(args[2]), limit >= 0 {
        undoLimit = limit
        args.removeSubrange(1...2)
    }
    if args.count == 3, args[1] == "--photo-lens" {
        let lens = try PhotoImportLens.readPhoto(URL(fileURLWithPath:args[2]))
        var metadata: [String:Any] = [:]
        if let mm=lens?.equivalentFocalLengthMM { metadata["equivalentFocalLengthMM"]=mm }
        if let orientation=lens?.exifOrientation { metadata["orientation"]=orientation }
        respond(metadata)
        exit(0)
    }
    guard args.count > 1 else { throw LinuxHEICAuxiliaryError(message:"缺少照片路径。") }
    let url = URL(fileURLWithPath: args[1])
    let record = args.count > 3 ? try DepthBrushRecord.read(URL(fileURLWithPath: args[3])) : nil
    let bytes = try Data(contentsOf: url)
    let identity = try DepthBrushRecord.SourceIdentity(bytes)
    if let record, record.sourceIdentity.heicSHA256 != identity.heicSHA256 {
        throw LinuxHEICAuxiliaryError(message: "所选文件不是这份深度记录使用的原始 HEIC。")
    }
    let still = try LinuxHEICAuxiliary.read(bytes)
    let lens = try PhotoImportLens.readHEIC(url)
    let aspectError = abs(Double(still.width)/Double(still.height) -
                          Double(still.depthPlane?.width ?? 0)/Double(still.depthPlane?.height ?? 1))
    guard (lens?.exifOrientation ?? 1) == 1, aspectError < 2 / Double(still.height) else {
        throw LinuxHEICAuxiliaryError(message: "当前工具无法确认这张照片的主图与深度对齐。")
    }
    let orientation: RelativeDisparityDisplayOrientation = (record?.displayOrientation ?? (args.count > 2 ? Int(args[2]) : nil)) == 6 ? .right : .up
    var grid = try LinuxRelativeDisparityGrid(still, displayedAs: orientation, undoLimit: undoLimit)
    let original = grid.displayRaster()
    if let record { try record.restore(into: &grid) }
    var strokes = record?.strokes ?? []
    var undone = [DepthBrushRecord.Stroke]()
    func recordEdit(_ edit: DepthBrushRecord.Stroke) {
        strokes.append(edit)
        undone.removeAll()
    }
    var activeStroke: DepthBrushRecord.Stroke?
    var picked: UInt8?

    func editTitle(_ edit: DepthBrushRecord.Stroke) -> String {
        if let offset = edit.offset { return "选区深度位移 \(offset.first) → \(offset.last)" }
        if let gradient = edit.gradient { return "两点深度渐变 \(gradient.first) → \(gradient.last)" }
        if edit.restoreOriginal == true { return "恢复原深度" }
        if edit.islandStrengthPercent != nil { return "修相连深度小岛" }
        return "圆刷涂改"
    }

    func historyStart() -> Int { max(0, strokes.count - grid.retainedUndoSteps) }

    func historyTitles() -> [String] {
        strokes.dropFirst(historyStart()).map(editTitle) + undone.reversed().map(editTitle)
    }

    func undoStep() -> (count: Int, bounds: RelativeDisparityRect)? {
        guard let change = grid.undoDisplayEdit(), let edit = strokes.popLast() else { return nil }
        undone.append(edit)
        return change
    }

    func redoStep() -> (count: Int, bounds: RelativeDisparityRect)? {
        guard activeStroke == nil, let edit = undone.last, let change = edit.replay(into: &grid) else { return nil }
        undone.removeLast()
        strokes.append(edit)
        return change
    }

    func jumpHistory(to index: Int) -> [RelativeDisparityRect] {
        // Reuse the exact undo/replay of every operation. Only compose and
        // send one final update, rather than presenting intermediate states.
        var bounds: RelativeDisparityRect?
        while strokes.count != index,
              let change = strokes.count > index ? undoStep() : redoStep() {
            let current = change.bounds
            if let prior = bounds {
                bounds = RelativeDisparityRect(x: min(prior.x.lowerBound, current.x.lowerBound)..<max(prior.x.upperBound, current.x.upperBound),
                                                y: min(prior.y.lowerBound, current.y.lowerBound)..<max(prior.y.upperBound, current.y.upperBound))
            } else {
                bounds = current
            }
        }
        return bounds.map { [$0] } ?? []
    }

    var photo, model: RelativePhotoRGBAFrame?
    var storedProjection = record?.projection
    var coverage = LinuxPhotoRelativeComposite.Coverage.hardDepth
    var placement = RelativePhotoProjectionPlacement(left: 0, top: 0, relativeDisparityCode: 160)

    func preview(changes: [RelativeDisparityRect]? = nil) throws -> [String:Any]? {
        guard let photo, let model else { return nil }
        let margin = coverage != .hardDepth ? 2 : 0
        if let changes, !changes.contains(where: { rect in
            rect.x.overlaps((placement.left-margin)..<(placement.left+model.width+margin))
            && rect.y.overlaps((placement.top-margin)..<(placement.top+model.height+margin))
        }) { return nil }
        let start = DispatchTime.now().uptimeNanoseconds
        let result = try LinuxPhotoRelativeComposite.compose(photo:photo,depth:grid,model:model,
                                                              placement:placement,coverage:coverage,includeModelPatch:true)
        let elapsed = DispatchTime.now().uptimeNanoseconds-start
        var payload: [String:Any] = ["visible":result.visibleModelPixels,"occluded":result.photoOccludedModelPixels,
                                     "guided":coverage != .hardDepth,"edgeEstimates":result.reestimatedEdgePixels,
                                     "composeNs":elapsed]
        if let patch = result.renderedModelPatch {
            payload["patch"] = ["x":patch.left,"y":patch.top,
                                "width":patch.frame.width,"height":patch.frame.height,
                                "rgba":patch.frame.rgba.base64EncodedString()]
        }
        return payload
    }

    func delta(op: String, rectangles: [RelativeDisparityRect], count: Int = 0,
               samples: [UInt8]? = nil) throws {
        let tiles = rectangles.map { rect -> [String: Any] in
            var raster = Data(), mask = Data()
            for y in rect.y {
                for x in rect.x {
                    let code = grid.code(displayX: x, displayY: y)!
                    raster.append(code)
                    mask.append(code == original[y * grid.width + x] ? 0 : 255)
                }
            }
            return ["x": rect.x.lowerBound, "y": rect.y.lowerBound,
                    "width": rect.x.count, "height": rect.y.count,
                    "after": raster.base64EncodedString(), "mask": mask.base64EncodedString()]
        }
        var payload: [String:Any] = ["op": op, "tiles": tiles, "changed": count,
                                     "undoDepth": strokes.count, "redoDepth": undone.count,
                                     "historyStart": historyStart()]
        if ["end", "island", "gradient", "offset", "undo", "redo", "history"].contains(op) {
            payload["historyTitles"] = historyTitles()
        }
        if let samples { payload["samples"] = samples.map(Int.init) }
        if let updated = try preview(changes:rectangles) { payload["composite"] = updated }
        respond(payload)
    }
    let restored = strokes.isEmpty ? original : grid.displayRaster()
    let restoredMask = strokes.isEmpty ? "" : Data(zip(restored, original).map { $0 == $1 ? 0 : 255 }).base64EncodedString()
    var opening: [String:Any] = ["op": "open", "width":grid.width,"height":grid.height,
             "primaryWidth":still.width,"primaryHeight":still.height,
             "after":restored.base64EncodedString(), "mask":restoredMask,
             "undoDepth":strokes.count, "redoDepth":0, "historyStart":historyStart(),
             "historyTitles":historyTitles(), "orientation":orientation.rawValue]
    if let storedProjection { opening["projection"] = storedProjection.payload }
    respond(opening)

    while let line = readLine() {
        do {
            let c = try JSONDecoder().decode(Command.self, from: Data(line.utf8))
            switch c.op {
            case "pick":
                if let x = c.x, let y = c.y, let sample = grid.code(displayX: x, displayY: y) {
                    picked = sample
                    respond(["op": "pick", "x": x, "y": y, "sample": Int(sample)])
                } else { respond(["error": "请在照片范围内取样。"]) }
            case "gradient", "offset":
                guard let points = c.points, points.count == 2, points.allSatisfy({ $0.count == 2 }),
                      let polygon = c.clipPolygon, activeStroke == nil else {
                    throw LinuxHEICAuxiliaryError(message:"先完成选区，再选两个取样位置。")
                }
                let start = DepthBrushRecord.Point(x: points[0][0], y: points[0][1])
                let end = DepthBrushRecord.Point(x: points[1][0], y: points[1][1])
                guard start != end, let first = grid.code(displayX: start.x, displayY: start.y),
                      let last = grid.code(displayX: end.x, displayY: end.y) else {
                    throw LinuxHEICAuxiliaryError(message:"请选择两个不同的照片内样点。")
                }
                let isOffset = c.op == "offset"
                let edit = isOffset ? grid.offsetSelection(polygon, from: first, to: last)
                    : grid.fillGradient(polygon, start: start, end: end, first: first, last: last)
                if let edit {
                    let samples = DepthBrushRecord.Stroke.SamplePair(first: first, last: last)
                    recordEdit(.init(radius: 1, uniformDisparityCode: nil, points: [start, end], clipPolygon: polygon,
                                     gradient: isOffset ? nil : samples, offset: isOffset ? samples : nil))
                    try delta(op: c.op, rectangles: [edit.bounds], count: edit.count, samples: [first, last])
                } else {
                    try delta(op: c.op, rectangles: [], samples: [first, last])
                }
            case "island":
                guard let x=c.x, let y=c.y, let sample=picked, let radius=c.radius, let strength=c.strength,
                      activeStroke == nil else { respond(["op":"island-not-applied","reason":"no-match"]); break }
                let result=grid.selectIsland(at:.init(x:x,y:y),radius:radius,sample:sample,
                                             activeThreshold:storedProjection == nil ? nil : placement.relativeDisparityCode)
                switch result {
                case .enclosed(let points):
                    let clipped = grid.clippedIsland(points, by:c.clipPolygon)
                    if let edit=grid.replaceIsland(clipped,sample:sample,strengthPercent:strength) {
                        recordEdit(.init(radius:radius,uniformDisparityCode:sample,
                                             points:edit.points,islandStrengthPercent:strength))
                        try delta(op:c.op,rectangles:[edit.bounds],count:edit.points.count)
                    } else { respond(["op":"island-not-applied","reason":"weak"]) }
                case .unbounded: respond(["op":"island-not-applied","reason":"unbounded"])
                case .noMatch: respond(["op":"island-not-applied","reason":"no-match"])
                }
            case "begin":
                let restore = c.restoreOriginal == true
                guard let x = c.x, let y = c.y, let radius = c.radius, activeStroke == nil,
                      let target = restore ? .original : picked.map(LinuxRelativeDisparityGrid.BrushTarget.sample) else {
                    try delta(op:c.op,rectangles:[])
                    break
                }
                let point = DepthBrushRecord.Point(x:x,y:y)
                activeStroke = .init(radius:radius,uniformDisparityCode:restore ? nil : picked,points:[point],
                                     restoreOriginal:restore ? true : nil,clipPolygon:c.clipPolygon)
                let rect = grid.beginStroke(x:x,y:y,radius:radius,target:target,clipPolygon:c.clipPolygon)
                try delta(op:c.op,rectangles:rect.map { [$0] } ?? [])
            case "move":
                var rects = [RelativeDisparityRect]()
                let breaks = Set(c.pathBreaks ?? [])
                for (index, point) in (c.points ?? []).enumerated() where point.count == 2 {
                    guard let count = activeStroke?.points.count else { break }
                    let p = DepthBrushRecord.Point(x:point[0],y:point[1])
                    let startsSegment = breaks.contains(index)
                    if startsSegment {
                        if activeStroke?.pathBreaks == nil { activeStroke?.pathBreaks = [] }
                        activeStroke?.pathBreaks?.append(count)
                    }
                    if startsSegment || activeStroke?.points.last != p { activeStroke?.points.append(p) }
                    if let rect = grid.extendStroke(x:p.x,y:p.y,startingNewSegment:startsSegment) { rects.append(rect) }
                }
                try delta(op:c.op,rectangles:rects)
            case "end":
                let count = grid.endStroke()
                if let activeStroke, count > 0 { recordEdit(activeStroke) }
                activeStroke = nil
                try delta(op:c.op,rectangles:[],count:count)
            case "undo":
                let result = undoStep()
                try delta(op:c.op,rectangles:result.map { [$0.bounds] } ?? [],count:result?.count ?? 0)
            case "redo":
                let result = redoStep()
                try delta(op:c.op,rectangles:result.map { [$0.bounds] } ?? [],count:result?.count ?? 0)
            case "history":
                guard let index = c.historyIndex, activeStroke == nil,
                      (historyStart()...(strokes.count + undone.count)).contains(index) else {
                    throw LinuxHEICAuxiliaryError(message:"所选历史步骤现在不可用。")
                }
                let changedBounds = jumpHistory(to: index)
                try delta(op:c.op,rectangles:changedBounds)
            case "projection":
                guard let p=c.photoPath, let m=c.modelPath,
                      let w=c.modelWidth, let h=c.modelHeight, w>0, h>0,
                      let x=c.x, let y=c.y, let code=c.placement,
                      let pngSHA = c.pngSHA256, let pngHint = c.pngNameHint else {
                    throw LinuxHEICAuxiliaryError(message:"缺少摄影预览图层或者位置。")
                }
                photo = try .init(width:grid.width,height:grid.height,rgba:Data(contentsOf:URL(fileURLWithPath:p)))
                model = try .init(width:w,height:h,rgba:Data(contentsOf:URL(fileURLWithPath:m)))
                placement = .init(left:x,top:y,relativeDisparityCode:code)
                storedProjection = .init(sourceNameHint:pngHint,pngSHA256:pngSHA,x:x,y:y,relativeDisparityCode:code)
                respond(["op":c.op,"composite":try preview() ?? [:]])
            case "projection-position":
                guard let x=c.x, let y=c.y, let code=c.placement else {
                    throw LinuxHEICAuxiliaryError(message:"无法更新画面内的投影位置。")
                }
                placement = .init(left:x,top:y,relativeDisparityCode:code)
                storedProjection?.x = x
                storedProjection?.y = y
                storedProjection?.relativeDisparityCode = code
                respond(["op":c.op,"composite":try preview() ?? [:]])
            case "preview-quality":
                coverage = c.guided == true ? .photoGuidedWithSlope : .hardDepth
                respond(["op":c.op,"composite":try preview() ?? [:]])
            case "save":
                guard let path = c.destination, activeStroke == nil else {
                    throw LinuxHEICAuxiliaryError(message: "完成当前笔迹后才能保存记录。")
                }
                let version = strokes.map(\.requiredVersion).max() ?? 1
                let output = DepthBrushRecord(version:version,sourceNameHint:url.lastPathComponent,sourceIdentity:identity,
                                             displayOrientation:orientation.rawValue,strokes:strokes,
                                             projection:c.includeProjection == true ? storedProjection : nil)
                try output.write(URL(fileURLWithPath:path))
                respond(["op":"save", "count":strokes.count])
            default:
                respond(["error": "无法识别深度编辑动作。"])
            }
        } catch { respond(["error": error.localizedDescription]) }
    }
} catch {
    respond(["error": error.localizedDescription])
    exit(1)
}
