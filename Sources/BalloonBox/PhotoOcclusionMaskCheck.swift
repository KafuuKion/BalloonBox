#if BALLOONBOX_OFFSCREEN
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers
import zlib

/// BX-39 on a real depth photo: one balloon behind an out-of-focus occluding edge and one behind an
/// in-focus edge, then painted hide and reveal, history, project round trip and the PSD layer mask.
@MainActor
enum PhotoOcclusionMaskCheck {
    private struct Edge {
        let name: String
        /// Normalized photo point on the occluding edge, at its nearer side.
        let point: SIMD2<Float>
        let nearDepth: Float
        let farDepth: Float
        let mapDepth: Float
    }

    static func run(photoURL: URL, output: URL) async throws {
        try OffscreenCheck.require(NSApplication.shared.setActivationPolicy(.prohibited), "no application activation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let state = SceneState()
        state.isPaused = true
        let photography = PhotoBackground()
        let suite = "BalloonBox.OcclusionMask.\(UUID())"
        let preferences = try OffscreenCheck.value(UserDefaults(suiteName: suite), "isolated preferences")
        defer { preferences.removePersistentDomain(forName: suite) }
        let panels = WorkspacePanelActions(presets: WorkspaceLayoutPresets(preferences: preferences))
        state.installActionHistory(photography: photography, panels: panels, preferences: preferences)
        let history = try OffscreenCheck.value(state.sceneHistory, "installed history")

        let camera = WorkspaceCamera(focus: .zero, yaw: 0, tilt: 0, distance: 6)
        try await photography.load(from: photoURL, camera: camera, applyCameraExif: false)
        let source = try OffscreenCheck.value(photography.photo, "loaded photo")
        let original = try OffscreenCheck.value(source.depth, "photo depth")
        // Any depth photo: put the median depth 6 m away so a built-in balloon covers a few hundred pixels.
        let valid = original.values.filter { $0.isFinite && $0 > 0 }.sorted()
        try OffscreenCheck.require(!valid.isEmpty, "valid photo depth")
        let median = valid[valid.count / 2]
        let referenceCell = try OffscreenCheck.value(original.values.indices.min {
            let a = original.values[$0], b = original.values[$1]
            let da = a.isFinite ? abs(a - median) : .infinity, db = b.isFinite ? abs(b - median) : .infinity
            return da < db
        }, "a median-depth sample")
        let subject = SIMD2((Float(referenceCell % original.width) + 0.5) / Float(original.width),
                            (Float(referenceCell / original.width) + 0.5) / Float(original.height))
        try OffscreenCheck.require(photography.selectReference(at: subject) && photography.alignDepth(referenceMetres: 6),
                                   "align the relative depth")
        let scale = try OffscreenCheck.value(photography.depthScale, "depth scale")

        let model = PhotoDefocusModel.estimate(color: source.color, depth: original)
        var report: [String: Any] = ["photo": photoURL.lastPathComponent,
                                     "colorSize": [source.color.width, source.color.height],
                                     "depthSize": [original.width, original.height]]
        if let model {
            report["defocusModel"] = ["focusProximity": model.focus, "gainPerProximity": model.gain, "sharpness": model.sharpness,
                                      "analysisLongEdge": model.analysisLongEdge,
                                      "proximity": [model.proximity.lowerBound, model.proximity.upperBound]]
        }
        let measured = try OffscreenCheck.value(model, "a measurable depth of field in the photo")

        // Occluding edges: going down each column, the first far-to-near jump. The nearer side hides what
        // lies behind it. Keep edges with room for a balloon between the occluder and the background.
        let renderEdge = 1344
        var candidates: [Edge] = []
        for column in stride(from: Float(0.08), through: 0.92, by: 0.01) {
            let x = min(original.width - 1, Int(column * Float(original.width)))
            for y in Int(0.12 * Float(original.height))..<Int(0.86 * Float(original.height)) {
                let far = original.values[y * original.width + x]
                let near = original.values[(y + 2) * original.width + x]
                guard far.isFinite, near.isFinite, far > 0, near > 0, near < 0.75 * far else { continue }
                if (far - near) * scale > 1.2 {
                    let point = SIMD2(column, (Float(y + 2) + 0.5) / Float(original.height))
                    candidates.append(Edge(name: "", point: point, nearDepth: near * scale, farDepth: far * scale, mapDepth: near))
                }
                break
            }
        }
        func sigma(_ edge: Edge) -> Float { measured.sigma(mapDepth: edge.mapDepth, renderLongEdge: renderEdge) }
        let blurredCandidate = try OffscreenCheck.value(candidates.max { sigma($0) < sigma($1) }, "an occluding edge")
        let blurred = Edge(name: "blurred", point: blurredCandidate.point, nearDepth: blurredCandidate.nearDepth,
                           farDepth: blurredCandidate.farDepth, mapDepth: blurredCandidate.mapDepth)
        let sharpCandidate = try OffscreenCheck.value(candidates.filter { sigma($0) == 0 && abs($0.point.x - blurred.point.x) > 0.2 }
            .max { $0.farDepth / $0.nearDepth < $1.farDepth / $1.nearDepth }, "an in-focus occluding edge")
        let sharp = Edge(name: "sharp", point: sharpCandidate.point, nearDepth: sharpCandidate.nearDepth,
                         farDepth: sharpCandidate.farDepth, mapDepth: sharpCandidate.mapDepth)
        let blurredSigma = measured.sigma(mapDepth: blurred.mapDepth, renderLongEdge: renderEdge)
        let sharpSigma = measured.sigma(mapDepth: sharp.mapDepth, renderLongEdge: renderEdge)
        report["edges"] = [blurred, sharp].map { edge in
            ["name": edge.name, "point": [edge.point.x, edge.point.y], "nearMetres": edge.nearDepth,
             "farMetres": edge.farDepth,
             "sigmaAt1344": measured.sigma(mapDepth: edge.mapDepth, renderLongEdge: renderEdge)]
        }
        try OffscreenCheck.require(blurredSigma > 2 * max(0.5, sharpSigma),
                                   "the out-of-focus occluder measures blurrier than the in-focus one")

        // Two balloons centered on the edges, behind the occluder and in front of what it covers.
        let first = try OffscreenCheck.value(state.objects.first?.id, "built-in balloon")
        let second = state.add(.balloon)
        let size = PhotoPreviewSize(source.color).limited(to: renderEdge)
        let request = try photography.prepareRender(objects: state.objects, avatars: [])
        let geometry = try PhotoCameraGeometry(camera: photography.renderingCamera(workspaceCamera: nil),
                                               intrinsics: request.projectionIntrinsics(for: size),
                                               width: size.width, height: size.height)
        func place(_ id: UUID, on edge: Edge) {
            let pixel = SIMD2(Double(edge.point.x) * Double(size.width), Double(edge.point.y) * Double(size.height))
            let direction = geometry.direction(for: pixel)
            let depth = Double(edge.nearDepth) + 0.6
            let position = geometry.eye + depth / simd_dot(direction, geometry.forward) * direction
            state.setPosition(SIMD3<Float>(position), for: id)
        }
        place(first, on: blurred)
        place(second, on: sharp)

        func render(captureLayers: Bool = false, longestEdge: Int = renderEdge) async throws -> PhotoBackground.Frame {
            let request = try photography.prepareRender(objects: state.objects, avatars: [])
            return try await request.render(longestEdge: longestEdge, captureLayers: captureLayers)
        }
        func pixels(_ frame: PhotoBackground.Frame) throws -> [SIMD4<Float>] {
            try CameraLensFrame.readLinear(frame.image)
        }

        // Hard (strength 0), automatic, and the two limits painted over each whole balloon.
        photography.setOcclusionBlurStrength(0)
        let hardFrame = try await render()
        photography.setOcclusionBlurStrength(1)
        let softFrame = try await render()
        let (hard, soft) = (try pixels(hardFrame), try pixels(softFrame))
        func paintWhole(_ mode: PhotoOcclusionMask.Mode) {
            for (id, edge) in [(first, blurred), (second, sharp)] {
                photography.beginOcclusionStroke(on: id, mode: mode, diameter: 0.5, hardness: 1, opacity: 1, at: edge.point)
                photography.finishOcclusionStroke()
            }
        }
        paintWhole(.reveal)
        let open = try pixels(try await render())
        for id in [first, second] { photography.clearOcclusionMask(for: id) }
        // The photograph itself, through the same pipeline.
        let plate = try pixels(try await photography.prepareRender(objects: [], avatars: []).render(longestEdge: renderEdge))
        for id in [first, second] { photography.clearOcclusionMask(for: id) }
        try OffscreenCheck.require(photography.occlusionSettings.masks.isEmpty, "clearing leaves no mask")

        // The occlusion along each balloon's center column: 1 photo, 0 balloon.
        func profile(_ image: [SIMD4<Float>], _ edge: Edge) -> [(row: Int, occlusion: Float)] {
            let x = Int(edge.point.x * Float(size.width)), center = Int(edge.point.y * Float(size.height))
            var values: [(Int, Float)] = []
            for y in max(0, center - 40)..<min(size.height, center + 40) {
                let i = y * size.width + x
                let axis = open[i] - plate[i]
                let length = simd_dot(axis, axis)
                guard length > 1e-4 else { continue }
                values.append((y, min(1, max(0, simd_dot(image[i] - open[i], plate[i] - open[i]) / length))))
            }
            return values
        }
        func transition(_ values: [(row: Int, occlusion: Float)]) -> Int {
            values.filter { $0.occlusion > 0.05 && $0.occlusion < 0.95 }.count
        }
        // The photograph's own edge across the same column: rows between 10% and 90% of its luminance step.
        func photoEdgeRows(_ edge: Edge) -> Int {
            let x = Int(edge.point.x * Float(size.width)), center = Int(edge.point.y * Float(size.height))
            let rows = Array(max(0, center - 30)..<min(size.height, center + 30))
            let luma = rows.map { simd_dot(SIMD3(plate[$0 * size.width + x].x, plate[$0 * size.width + x].y,
                                                  plate[$0 * size.width + x].z), SIMD3(0.2126, 0.7152, 0.0722)) }
            let before = luma.prefix(10).reduce(0, +) / 10, after = luma.suffix(10).reduce(0, +) / 10
            return luma.filter { value in
                let t = (value - before) / (after - before)
                return t > 0.1 && t < 0.9
            }.count
        }
        report["photoEdgeRows"] = ["blurred": photoEdgeRows(blurred), "sharp": photoEdgeRows(sharp)]
        let widths = ["blurredHard": transition(profile(hard, blurred)), "blurredAuto": transition(profile(soft, blurred)),
                      "sharpHard": transition(profile(hard, sharp)), "sharpAuto": transition(profile(soft, sharp))]
        report["transitionRows"] = widths
        report["profiles"] = [blurred, sharp].map { edge in
            ["edge": edge.name,
             "hard": profile(hard, edge).map { [Double($0.row), Double($0.occlusion)] },
             "auto": profile(soft, edge).map { [Double($0.row), Double($0.occlusion)] }]
        }
        let sharpBox = box(around: sharp.point, radius: 30, size: size)
        let sharpChanged = count(in: sharpBox, width: size.width) { hard[$0] != soft[$0] }
        report["sharpEdgeChangedPixels"] = sharpChanged
        let blurredChanged = count(in: box(around: blurred.point, radius: 30, size: size), width: size.width) { hard[$0] != soft[$0] }
        report["blurredEdgeChangedPixels"] = blurredChanged
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"))
        try OffscreenCheck.require(widths["blurredAuto"]! >= widths["blurredHard"]! + 2 && blurredChanged > 100,
                                   "the matte is soft behind the out-of-focus occluder")
        try OffscreenCheck.require(widths["sharpAuto"]! == widths["sharpHard"]! && sharpChanged == 0,
                                   "the matte stays crisp behind the in-focus occluder")

        // Preview tiers: the fluid tier keeps hard depth edges; the saved photograph does not depend on the tier.
        let fluid = try pixels(try await photography.prepareRender(objects: state.objects, avatars: [])
            .render(longestEdge: renderEdge, editingQuality: .fast))
        try OffscreenCheck.require(fluid == hard, "the fluid tier keeps the hard occlusion edge")
        let exported = try CameraLensFrame.readLinear(try await photography.prepareRender(objects: state.objects, avatars: [])
            .exportSnapshot(captureLayers: false).image)
        let exportedSize = PhotoPreviewSize(source.color)
        let blurredExport = box(around: blurred.point, radius: 90, size: exportedSize)
        photography.setOcclusionBlurStrength(0)
        let exportedHard = try CameraLensFrame.readLinear(try await photography.prepareRender(objects: state.objects, avatars: [])
            .exportSnapshot(captureLayers: false).image)
        photography.setOcclusionBlurStrength(1)
        let exportChanged = count(in: blurredExport, width: exportedSize.width) { exported[$0] != exportedHard[$0] }
        try OffscreenCheck.require(exportChanged > 900, "the full-size export softens the out-of-focus edge")
        report["exportBlurredEdgeChangedPixels"] = exportChanged
        // The photoreal renderer applies the same matte to its traced pixels.
        photography.setPhotorealistic(true)
        let realEdge = 672
        let realSize = PhotoPreviewSize(source.color).limited(to: realEdge)
        photography.setOcclusionBlurStrength(0)
        let realHard = try pixels(try await render(longestEdge: realEdge))
        photography.setOcclusionBlurStrength(1)
        let realSoft = try pixels(try await render(longestEdge: realEdge))
        photography.setPhotorealistic(false)
        let realBlurred = count(in: box(around: blurred.point, radius: 20, size: realSize), width: realSize.width) { realHard[$0] != realSoft[$0] }
        let realSharp = count(in: box(around: sharp.point, radius: 20, size: realSize), width: realSize.width) { realHard[$0] != realSoft[$0] }
        report["photoreal"] = ["blurredEdgeChangedPixels": realBlurred, "sharpEdgeChangedPixels": realSharp]
        try OffscreenCheck.require(realBlurred > 40 && realSharp == 0, "the photoreal renderer softens only the out-of-focus edge")

        // Paint: hide a strip of the visible part of the sharp balloon; reveal where the subject hides it.
        func stroke(_ mode: PhotoOcclusionMask.Mode, on id: UUID, from start: SIMD2<Float>, to end: SIMD2<Float>,
                    diameter: Float) async throws -> (before: [SIMD4<Float>], after: [SIMD4<Float>]) {
            let before = try pixels(try await render())
            let token = history.begin("涂写遮挡蒙版")
            try OffscreenCheck.require(history.owns(token), "begin a mask stroke row")
            try OffscreenCheck.require(photography.beginOcclusionStroke(on: id, mode: mode, diameter: diameter,
                                                                        hardness: 0.8, opacity: 1, at: start),
                                       "start a \(mode) stroke")
            for step in 1...8 { photography.moveOcclusionStroke(to: start + (end - start) * Float(step) / 8) }
            photography.finishOcclusionStroke()
            try OffscreenCheck.require(history.end(token, changed: true), "record the stroke")
            return (before, try pixels(try await render()))
        }
        func footprint(_ start: SIMD2<Float>, _ end: SIMD2<Float>, diameter: Float, pixel: Int) -> Float {
            let p = SIMD2(Float(pixel % size.width) + 0.5, Float(pixel / size.width) + 0.5)
            let a = start * SIMD2(Float(size.width), Float(size.height)), b = end * SIMD2(Float(size.width), Float(size.height))
            let t = simd_length_squared(b - a) > 0 ? min(1, max(0, simd_dot(p - a, b - a) / simd_length_squared(b - a))) : 0
            return simd_distance(p, a + t * (b - a)) - diameter * Float(min(size.width, size.height)) / 2
        }
        let short = Float(min(size.width, size.height))
        let hideStart = sharp.point - SIMD2(0.012, 0.035), hideEnd = sharp.point + SIMD2(0.012, -0.035)
        let hideDiameter: Float = 0.02
        let hidden = try await stroke(.hide, on: second, from: hideStart, to: hideEnd, diameter: hideDiameter)
        let hideChanged = (0..<hidden.after.count).filter { hidden.after[$0] != hidden.before[$0] }
        let hideOutside = hideChanged.filter { footprint(hideStart, hideEnd, diameter: hideDiameter, pixel: $0) > 1 }
        try OffscreenCheck.require(hideChanged.count > 50 && hideOutside.isEmpty, "hide changes exactly the painted strip")
        let revealStart = sharp.point + SIMD2(-0.012, 0.03), revealEnd = sharp.point + SIMD2(0.012, 0.03)
        let revealDiameter: Float = 0.025
        let revealed = try await stroke(.reveal, on: second, from: revealStart, to: revealEnd, diameter: revealDiameter)
        let revealChanged = (0..<revealed.after.count).filter { revealed.after[$0] != revealed.before[$0] }
        let revealOutside = revealChanged.filter { footprint(revealStart, revealEnd, diameter: revealDiameter, pixel: $0) > 1 }
        try OffscreenCheck.require(revealChanged.count > 50 && revealOutside.isEmpty, "reveal changes exactly the painted strip")
        report["paint"] = ["hideChangedPixels": hideChanged.count, "hideOutsideFootprint": hideOutside.count,
                           "revealChangedPixels": revealChanged.count, "revealOutsideFootprint": revealOutside.count,
                           "brushDiameterPixels": [hideDiameter * short, revealDiameter * short]]
        // A feathered mask softens the painted edges too.
        let featherToken = history.begin("调整遮挡蒙版羽化")
        photography.setOcclusionFeather(0.004, for: second)
        try OffscreenCheck.require(history.end(featherToken, changed: true), "record the feather")
        let painted = try await render()
        let paintedPixels = try pixels(painted)

        // History: undo the feather, the reveal and the hide; then redo all three.
        try history.undoNow()
        try history.undoNow()
        let afterTwoUndos = try pixels(try await render())
        try OffscreenCheck.require(afterTwoUndos == hidden.after, "undo returns to the hide stroke")
        try history.undoNow()
        let afterThreeUndos = try pixels(try await render())
        try OffscreenCheck.require(afterThreeUndos == hidden.before && photography.occlusionSettings.masks.isEmpty,
                                   "undo removes the first stroke")
        try history.redoNow()
        try history.redoNow()
        try history.redoNow()
        let afterRedo = try pixels(try await render())
        try OffscreenCheck.require(afterRedo == paintedPixels, "redo restores the painted mask")

        // Project round trip: the mask and strength are optional keys of the photo record.
        photography.setOcclusionBlurStrength(1.5)
        let saved = try await render()
        let document = try state.makeHistoryDocument(photography: photography, panelLayout: nil)
        let projectURL = output.appendingPathComponent("occlusion-mask.balloonbox")
        try document.write(to: projectURL)
        let json = try String(contentsOf: projectURL, encoding: .utf8)
        try OffscreenCheck.require(json.contains("\"occlusionMasks\"") && json.contains("\"occlusionBlur\""),
                                   "the project writes the painted mask and strength")
        let read = try SceneDocument.read(from: projectURL)
        let reopened = PhotoBackground()
        let restored = try await PhotoBackground.prepareDocumentPhotography(read.photography)
        reopened.applyDocumentPhotography(restored, workspaceCamera: camera, configuration: read.checkpoint?.photoConfiguration)
        try OffscreenCheck.require(reopened.occlusionSettings == photography.occlusionSettings, "reopen keeps the masks")
        let reopenedFrame = try await reopened.prepareRender(objects: state.objects, avatars: [])
            .render(longestEdge: renderEdge)
        let (reopenedPixels, savedPixels) = (try pixels(reopenedFrame), try pixels(saved))
        try OffscreenCheck.require(reopenedPixels == savedPixels, "reopen renders the same photograph")
        // Without the feature, the record keeps its earlier keys only.
        for id in [first, second] {
            photography.clearOcclusionMask(for: id)
            photography.setOcclusionFeather(0, for: id)
        }
        photography.setOcclusionBlurStrength(1)
        let plain = try JSONEncoder().encode(try OffscreenCheck.value(photography.makeDocumentPhotography(), "plain record"))
        let plainText = String(decoding: plain, as: UTF8.self)
        try OffscreenCheck.require(!plainText.contains("occlusion"), "an unpainted photo writes no occlusion keys")
        let older = try JSONDecoder().decode(SceneDocument.Photography.self, from: plain)
        try OffscreenCheck.require(older.occlusionMasks == nil && older.occlusionBlur == nil, "an older record reads as automatic")
        reopened.applyDocumentPhotography(restored, workspaceCamera: camera, configuration: read.checkpoint?.photoConfiguration)

        // PSD: each balloon layer's editable mask recomposites to the merged photograph.
        struct Recomposite {
            var maximum: Float = 0
            var mismatched: [Int] = []
            var softMaskPixels: [String: Int] = [:]
            var samples: [[String: Any]] = []
        }
        func recomposite(_ frame: PhotoBackground.Frame, name: String) throws -> Recomposite {
            let url = output.appendingPathComponent(name + ".psd")
            let export = try OffscreenCheck.value(frame.layerExport, "PSD layers")
            try export.writePSD(to: url, master: frame.image, projection: frame.projectionIntrinsics)
            let psd = try PSDReader(url: url)
            try OffscreenCheck.require(psd.width == size.width && psd.height == size.height, "PSD canvas size")
            var rebuilt = [SIMD4<Float>](repeating: .zero, count: size.width * size.height)
            var result = Recomposite()
            for layer in psd.layers where !layer.hidden {
                for y in layer.bounds.top..<layer.bounds.bottom {
                    for x in layer.bounds.left..<layer.bounds.right {
                        let local = (y - layer.bounds.top) * layer.bounds.width + x - layer.bounds.left
                        let alpha = (layer.channels[-1]?[local] ?? 1) * (layer.channels[-2]?[local] ?? 1)
                        if let mask = layer.channels[-2]?[local], mask > 0.05, mask < 0.95 {
                            result.softMaskPixels[layer.name, default: 0] += 1
                        }
                        guard alpha > 0 else { continue }
                        let color = SIMD4(layer.channels[0]![local], layer.channels[1]![local], layer.channels[2]![local], 1)
                        let i = y * size.width + x
                        rebuilt[i] = color * alpha + rebuilt[i] * (1 - alpha)
                    }
                }
            }
            for i in rebuilt.indices {
                let merged = psd.merged[i]
                let difference = simd_reduce_max(simd_abs(SIMD3(rebuilt[i].x - merged.x, rebuilt[i].y - merged.y,
                                                                rebuilt[i].z - merged.z)))
                let relative = difference / max(0.05, simd_reduce_max(simd_abs(SIMD3(merged.x, merged.y, merged.z))))
                result.maximum = max(result.maximum, relative)
                if relative > 0.01 { result.mismatched.append(i) }
            }
            for i in result.mismatched.prefix(4) {
                let x = i % size.width, y = i / size.width
                var sample: [String: Any] = ["x": x, "y": y, "merged": [psd.merged[i].x, psd.merged[i].y, psd.merged[i].z],
                                             "rebuilt": [rebuilt[i].x, rebuilt[i].y, rebuilt[i].z]]
                for layer in psd.layers where (layer.bounds.left..<layer.bounds.right).contains(x) &&
                    (layer.bounds.top..<layer.bounds.bottom).contains(y) {
                    let local = (y - layer.bounds.top) * layer.bounds.width + x - layer.bounds.left
                    sample[layer.name] = layer.channels.keys.sorted().map { [Double($0), Double(layer.channels[$0]![local])] }
                }
                result.samples.append(sample)
            }
            return result
        }
        // The same scene without the feature, for the exporter's own baseline.
        let baselineOcclusion = reopened.occlusionSettings
        for id in [first, second] {
            reopened.clearOcclusionMask(for: id)
            reopened.setOcclusionFeather(0, for: id)
        }
        reopened.setOcclusionBlurStrength(0)
        let baselineFrame = try await reopened.prepareRender(objects: state.objects, avatars: [])
            .render(longestEdge: renderEdge, captureLayers: true)
        let baseline = try recomposite(baselineFrame, name: "baseline")
        reopened.applyDocumentPhotography(restored, workspaceCamera: camera, configuration: read.checkpoint?.photoConfiguration)
        try OffscreenCheck.require(reopened.occlusionSettings == baselineOcclusion, "restore the painted state for the PSD")
        let psdFrame = try await reopened.prepareRender(objects: state.objects, avatars: [])
            .render(longestEdge: renderEdge, captureLayers: true)
        let layered = try recomposite(psdFrame, name: "occlusion-mask")
        let hardPixels = try pixels(baselineFrame), softPixels = try pixels(psdFrame)
        let mismatchedChanged = layered.mismatched.filter { hardPixels[$0] != softPixels[$0] }.count
        report["psd"] = ["softMaskPixels": layered.softMaskPixels, "maxRelativeRecompositeDifference": layered.maximum,
                         "mismatchedPixels": layered.mismatched.count, "mismatchedWhereMatteChanged": mismatchedChanged,
                         "baselineMaxRelativeDifference": baseline.maximum, "baselineMismatchedPixels": baseline.mismatched.count,
                         "baselineSoftMaskPixels": baseline.softMaskPixels,
                         "firstMismatches": layered.samples]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("report.json"))
        try OffscreenCheck.require(mismatchedChanged == 0, "the PSD layer masks recomposite to the photograph where the matte changed")
        let firstName = state.objects.first { $0.id == first }!.name, secondName = state.objects.first { $0.id == second }!.name
        try OffscreenCheck.require((layered.softMaskPixels[firstName] ?? 0) > (baseline.softMaskPixels[firstName] ?? 0) + 100 &&
                                   (layered.softMaskPixels[secondName] ?? 0) > (baseline.softMaskPixels[secondName] ?? 0),
                                   "the blurred edge and the feathered paint reach the PSD masks")
        let maximum = layered.maximum
        let softMaskPixels = layered.softMaskPixels

        // Images to read: crops of both edges, hard against automatic, and the painted result.
        func crop(_ frame: PhotoBackground.Frame, _ edge: Edge, _ name: String) throws {
            let image = frame.sdrImage
            let half = 60
            let x = Int(edge.point.x * Float(image.width)), y = Int(edge.point.y * Float(image.height))
            let rect = CGRect(x: max(0, x - half), y: max(0, y - half), width: 2 * half, height: 2 * half)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let cropped = try OffscreenCheck.value(image.cropping(to: rect), "crop \(name)")
            try writePNG(cropped, scale: 4, to: output.appendingPathComponent(name + ".png"))
        }
        try crop(hardFrame, blurred, "blurred-edge-hard")
        try crop(softFrame, blurred, "blurred-edge-auto")
        try crop(hardFrame, sharp, "sharp-edge-hard")
        try crop(softFrame, sharp, "sharp-edge-auto")
        try crop(painted, sharp, "sharp-edge-painted")
        try writePNG(softFrame.sdrImage, scale: 0.5, to: output.appendingPathComponent("frame-auto.png"))
        try writePNG(painted.sdrImage, scale: 0.5, to: output.appendingPathComponent("frame-painted.png"))

        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("report.json"))
        print("BalloonBox occlusion mask check passed: \(output.path)")
        print(String(decoding: try JSONSerialization.data(withJSONObject: [
            "transitionRows": widths, "paint": report["paint"]!, "psd": ["softMaskPixels": softMaskPixels,
            "maxRelativeRecompositeDifference": maximum], "edges": report["edges"]!, "defocusModel": report["defocusModel"]!,
            "sharpEdgeChangedPixels": sharpChanged, "blurredEdgeChangedPixels": blurredChanged,
            "photoEdgeRows": report["photoEdgeRows"]!, "photoreal": report["photoreal"]!,
            "exportBlurredEdgeChangedPixels": exportChanged,
        ], options: [.sortedKeys]), as: UTF8.self))
    }

    private static func box(around point: SIMD2<Float>, radius: Int, size: PhotoPreviewSize) -> PhotoPixelBounds {
        let x = Int(point.x * Float(size.width)), y = Int(point.y * Float(size.height))
        return PhotoPixelBounds(top: max(0, y - radius), left: max(0, x - radius),
                                bottom: min(size.height, y + radius), right: min(size.width, x + radius))
    }

    private static func count(in bounds: PhotoPixelBounds, width: Int, where test: (Int) -> Bool) -> Int {
        var total = 0
        for y in bounds.top..<bounds.bottom {
            for x in bounds.left..<bounds.right where test(y * width + x) { total += 1 }
        }
        return total
    }

    private static func writePNG(_ image: CGImage, scale: Double, to url: URL) throws {
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw OffscreenCheck(step: "PNG context")
        }
        context.interpolationQuality = scale > 1 ? .none : .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw OffscreenCheck(step: "PNG destination")
        }
        CGImageDestinationAddImage(destination, scaled, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write \(url.lastPathComponent)")
    }
}

/// Reads BalloonBox's own 32-bit PSD: layer records, ZIP channels and masks.
private struct PSDReader {
    struct Layer {
        let name: String
        let bounds: PhotoPixelBounds
        let hidden: Bool
        var channels: [Int16: [Float]] = [:]
    }

    private(set) var layers: [Layer] = []
    private(set) var merged: [SIMD4<Float>] = []
    private(set) var width = 0
    private(set) var height = 0
    private var channelCount = 0
    private let data: Data
    private var offset = 0

    init(url: URL) throws {
        data = try Data(contentsOf: url)
        guard data.prefix(4) == Data("8BPS".utf8) else { throw OffscreenCheck(step: "PSD signature") }
        channelCount = Int(try u32(at: 12) >> 16)
        height = Int(try u32(at: 14))
        width = Int(try u32(at: 18))
        offset = 26
        offset += 4 + Int(try u32(at: offset))      // Color mode data
        offset += 4 + Int(try u32(at: offset))      // Image resources
        let sectionEnd = offset + 4 + Int(try u32(at: offset))
        offset += 12                                // Section, empty layer info and global mask lengths
        guard data[offset..<(offset + 8)] == Data("8BIMLr32".utf8) else { throw OffscreenCheck(step: "PSD Lr32") }
        offset += 12
        let count = abs(Int(Int16(bitPattern: UInt16(try u32Bytes(2)))))
        var records: [(Layer, [(Int16, Int)])] = []
        for _ in 0..<count {
            let top = Int(Int32(bitPattern: try u32Bytes(4))), left = Int(Int32(bitPattern: try u32Bytes(4)))
            let bottom = Int(Int32(bitPattern: try u32Bytes(4))), right = Int(Int32(bitPattern: try u32Bytes(4)))
            let channelCount = Int(try u32Bytes(2))
            var channels: [(Int16, Int)] = []
            for _ in 0..<channelCount {
                let id = Int16(bitPattern: UInt16(try u32Bytes(2)))
                channels.append((id, Int(try u32Bytes(4))))
            }
            offset += 8                             // Blend signature and mode
            offset += 2
            let flags = data[data.startIndex + offset]
            offset += 2
            let extraLength = Int(try u32Bytes(4))
            let extraEnd = offset + extraLength
            let maskLength = Int(try u32Bytes(4))
            offset += maskLength                    // Mask record
            let rangesLength = Int(try u32Bytes(4))
            offset += rangesLength                  // Blending ranges
            let nameLength = Int(data[data.startIndex + offset])
            var name = String(decoding: data[(data.startIndex + offset + 1)..<(data.startIndex + offset + 1 + nameLength)], as: UTF8.self)
            offset += (nameLength + 1 + 3) / 4 * 4
            while offset < extraEnd {
                let key = String(decoding: data[(data.startIndex + offset + 4)..<(data.startIndex + offset + 8)], as: UTF8.self)
                offset += 8
                let length = Int(try u32Bytes(4))
                if key == "luni" {
                    let units = Int(try u32(at: offset))
                    var characters: [UInt16] = []
                    for index in 0..<units {
                        let at = data.startIndex + offset + 4 + 2 * index
                        characters.append(UInt16(data[at]) << 8 | UInt16(data[at + 1]))
                    }
                    name = String(decoding: characters, as: UTF16.self)
                }
                offset += length + (length % 2)
            }
            offset = extraEnd
            let bounds = PhotoPixelBounds(top: top, left: left, bottom: bottom, right: right)
            records.append((Layer(name: name, bounds: bounds, hidden: flags & 2 != 0), channels))
        }
        for (record, channels) in records {
            var layer = record
            for (id, length) in channels {
                let compression = try u32Bytes(2)
                let payload = data[(data.startIndex + offset)..<(data.startIndex + offset + length - 2)]
                offset += length - 2
                guard compression == 2 else { throw OffscreenCheck(step: "PSD ZIP channel") }
                layer.channels[id] = try Self.inflateFloats(payload, count: layer.bounds.width * layer.bounds.height)
            }
            layers.append(layer)
        }
        guard offset <= sectionEnd else { throw OffscreenCheck(step: "PSD section length") }
        offset = sectionEnd
        guard try u32Bytes(2) == 2 else { throw OffscreenCheck(step: "PSD merged ZIP") }
        let planes = try Self.inflateFloats(data[(data.startIndex + offset)...], count: channelCount * width * height)
        let area = width * height
        merged = (0..<area).map { index in
            SIMD4(planes[index], planes[area + index], planes[2 * area + index],
                  channelCount > 3 ? planes[3 * area + index] : 1)
        }
    }

    private func u32(at position: Int) throws -> UInt32 {
        guard position + 4 <= data.count else { throw OffscreenCheck(step: "PSD truncated") }
        let start = data.startIndex + position
        return data[start..<(start + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private mutating func u32() throws -> UInt32 {
        let value = try u32(at: offset)
        offset += 4
        return value
    }

    private mutating func u32Bytes(_ count: Int) throws -> UInt32 {
        guard offset + count <= data.count else { throw OffscreenCheck(step: "PSD truncated") }
        let start = data.startIndex + offset
        offset += count
        return data[start..<(start + count)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func inflateFloats(_ payload: Data, count: Int) throws -> [Float] {
        var output = [UInt8](repeating: 0, count: count * 4)
        var length = uLongf(output.count)
        let status = payload.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                uncompress(destination.bindMemory(to: Bytef.self).baseAddress, &length,
                           source.bindMemory(to: Bytef.self).baseAddress, uLong(payload.count))
            }
        }
        guard status == Z_OK, Int(length) == output.count else { throw OffscreenCheck(step: "PSD inflate") }
        return (0..<count).map { index in
            let bits = UInt32(output[4 * index]) << 24 | UInt32(output[4 * index + 1]) << 16 |
                UInt32(output[4 * index + 2]) << 8 | UInt32(output[4 * index + 3])
            return Float(bitPattern: bits)
        }
    }
}
#endif
