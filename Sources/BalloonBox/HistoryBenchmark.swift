import CryptoKit
import Darwin
import Foundation
import simd

/// Run in a separate process for each policy so the allocator and peak RSS start afresh.
@MainActor
enum HistoryBenchmark {
    private enum Mode: String { case none, shared, encoded }
    private static let tick: Float = 1 / 120
    private static let titles = ["拖动压具", "环绕相机", "切换HDR", "画一笔深度", "调整动画时点"]
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private struct Memory: Codable {
        let rss: UInt64
        let physicalFootprint: UInt64
        let lifetimePeakRSS: Int
        init() throws {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size else {
                throw OffscreenCheck(step: "read Darwin's current resident size")
            }
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw OffscreenCheck(step: "read process peak RSS") }
            var vm = task_vm_info_data_t()
            let words = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
            var count = mach_msg_type_number_t(words)
            let status = withUnsafeMutablePointer(to: &vm) { p in
                p.withMemoryRebound(to: integer_t.self, capacity: words) { buffer in
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), buffer, &count)
                }
            }
            guard status == KERN_SUCCESS else { throw OffscreenCheck(step: "read current footprint") }
            physicalFootprint = vm.phys_footprint
            rss = info.pti_resident_size
            lifetimePeakRSS = usage.ru_maxrss
        }
    }

    private struct Step: Codable {
        let index: Int
        let action: String
        let previousBoundaryIdentical: Bool
        let membranePointsShareStorage: Bool
        let beforeBytes: Int
        let afterBytes: Int
        let editMS: Double
        let beginAndAuditCaptureEncodeMS: Double
        let endAndAuditCaptureMS: Double
        let encodeAfterMS: Double
        let membraneStep: Int
        let springStep: Int?
        let memory: Memory
    }

    private struct CapturePhase: Encodable {
        let baseline: Memory
        let retained: Memory
        let steps: [Step]
    }

    private struct Jump: Codable {
        let target: Int
        let ms: Double
        let matched: Bool
        let paused: Bool
    }

    private struct DisplayableFrame: Codable {
        let target: Int
        let mode: String
        let hdr: Bool
        let width: Int
        let height: Int
        let jumpMS: Double
        let renderMS: Double
        let jumpToImageMS: Double
        let hasEditedPhotoDepth: Bool
        let hasVisibleSurfaceDepth: Bool
        let incompleteModels: [String]
        let membraneMeshCount: Int
        let avatarMotionTime: Double?
    }

    private struct Receipt: Codable {
        let mode: String
        let pid: Int32
        let inputScene: String
        let inputSHA256: String
        let platformSHA256: String
        let actionCount: Int
        let initialPhysicsSteps: Int
        let collisionWitnessFraction: Double
        let collisionPenetration: Double
        let initialRMS: Double
        let baseline: Memory
        let retained: Memory
        let final: Memory
        let initialFileBytes: Int
        let finalFileBytes: Int
        let retainedEncodedBytes: Int
        let objectCount: Int
        let depthSize: [Int]
        let lastDepthRuns: Int
        let steps: [Step]
        let jumps: [Jump]
        let displayableFrame: DisplayableFrame?
        let replayMS: Double
        let replayMatched: Bool
        let restoredDepthUndoMatched: Bool?
    }

    @MainActor private final class Workspace {
        let scene = SceneState()
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()

        func open(_ doc: SceneDocument) async throws {
            scene.beginDocumentOperation()
            defer { scene.endDocumentOperation() }
            let backdrop = try await PhotoBackground.prepareDocumentPhotography(doc.photography)
            try await scene.open(doc)
            photo.applyDocumentPhotography(backdrop, workspaceCamera: scene.editorCamera,
                                            configuration: doc.checkpoint?.photoConfiguration)
            if let layout = doc.checkpoint?.panelLayout { panels.restoreLayout(layout) }
            try OffscreenCheck.require(scene.unavailableResources.isEmpty && photo.photo != nil &&
                                       scene.vrm.subject != nil && scene.vrm.motion != nil,
                                       "reopen the original V5 USDZ, depth photo, VRM and motion resources")
        }

        func capture() throws -> ProjectHistorySnapshot {
            try ProjectHistorySnapshot.capture(scene: scene, photography: photo, panels: panels)
        }
    }

    private struct Fixtures {
        let shell: UUID
        let platform: UUID
        let avatar: UUID
    }

    static func run(sceneFile: URL, modelURL: URL, mode name: String, output: URL) async throws {
        guard let mode = Mode(rawValue: name) else { throw OffscreenCheck(step: "use none, shared or encoded") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let source = try SceneDocument.read(from: sceneFile)
        try OffscreenCheck.require(source.version == 5 && source.photography?.depthEdits != nil &&
                                   source.avatar?.motion != nil, "load a saved V5 scene with real depth edits and VRMA")
        let work = Workspace()
        try await work.open(source)
        let fixtures = try await addPhysics(work, modelURL)
        let membrane = try OffscreenCheck.value(work.scene.membrane(for: fixtures.shell), "running membrane")
        let witness = try OffscreenCheck.value(membrane.contact, "actual swept membrane/ContactPads collision witness")
        try OffscreenCheck.require(witness.obstacleID == fixtures.platform && membrane.rmsDisplacement > 0,
                                   "the imported prop has contacted and deformed the membrane")
        let startData = try encoder.encode(work.capture().document)
        let start = try JSONDecoder().decode(SceneDocument.self, from: startData)
        try start.write(to: output.appendingPathComponent("initial.balloonbox.json"))
        if mode == .shared {
            work.scene.installActionHistory(photography: work.photo, panels: work.panels)
            work.scene.sceneHistory?.setLimit(50)
        }
        let baseline = try Memory()
        var steps = [Step]()
        var encoded: [(before: Data, after: Data)] = []
        var hashes = [try digestState(start)]
        var beforeLastStrokeDepth: PhotoDepthEdits?
        for index in 1...50 {
            let title = titles[(index - 1) % titles.count]
            let initialTime = now()
            let token = work.scene.sceneHistory?.begin(title)
            let beforeDoc = try work.capture().document
            let before = try encoder.encode(beforeDoc)
            let beforeMS = elapsed(initialTime)
            let editStart = now()
            try apply(index, in: work, fixtures: fixtures)
            let editMS = elapsed(editStart)
            let afterStart = now()
            work.scene.sceneHistory?.end(token, changed: true)
            let document = try work.capture().document
            let afterMS = elapsed(afterStart)
            let encoding = now()
            let data = try encoder.encode(document)
            let encodingMS = elapsed(encoding)
            if index == 49 { beforeLastStrokeDepth = beforeDoc.photography?.depthEdits }
            if [12, 25, 49].contains(index) {
                try data.write(to: output.appendingPathComponent("expected-\(index).json"))
            }
            let previousBoundaryIdentical = try digestState(beforeDoc) == hashes.last
            hashes.append(try digestState(document))
            if mode == .encoded { encoded.append((before, data)) }
            steps.append(try Step(index: index, action: title, previousBoundaryIdentical: previousBoundaryIdentical,
                                  membranePointsShareStorage: sharesMembraneStorage(beforeDoc, document), beforeBytes: before.count,
                                  afterBytes: data.count, editMS: editMS, beginAndAuditCaptureEncodeMS: beforeMS,
                                  endAndAuditCaptureMS: afterMS, encodeAfterMS: encodingMS,
                                  membraneStep: document.checkpoint?.membranes.first?.state.steps ?? 0,
                                  springStep: work.scene.vrm.springStepCount, memory: Memory()))
        }
        let retained = try Memory()
        let capturePhase = CapturePhase(baseline: baseline, retained: retained, steps: steps)
        try encoder.encode(capturePhase).write(to: output.appendingPathComponent("capture-phase.json"), options: .atomic)
        let finalSnapshot = try work.capture().document
        try finalSnapshot.write(to: output.appendingPathComponent("final.balloonbox.json"))
        if mode == .shared {
            try OffscreenCheck.require(work.scene.sceneHistory?.rows.count == 50 && work.scene.sceneHistory?.cursor == 50,
                                       "50 completed edits form exactly 50 history rows")
        }
        var jumps = [Jump]()
        var displayableFrame: DisplayableFrame?
        if mode != .none {
            for target in [49, 12, 0, 25, 50] {
                let begin = now()
                if mode == .shared, let history = work.scene.sceneHistory {
                    try await history.jump(to: target)
                } else {
                    let bytes = target == 0 ? encoded[0].before : encoded[target - 1].after
                    let document = try JSONDecoder().decode(SceneDocument.self, from: bytes)
                    try await work.open(document)
                }
                let latency = elapsed(begin)
                let doc = try work.capture().document
                let matched = try digestState(doc) == hashes[target]
                if !matched {
                    try doc.write(to: output.appendingPathComponent("actual-\(target).json"))
                }
                jumps.append(Jump(target: target, ms: latency, matched: matched, paused: work.scene.isPaused))
            }
        }
        try encoder.encode(jumps).write(to: output.appendingPathComponent("jump-phase.json"), options: .atomic)
        if mode == .shared, let history = work.scene.sceneHistory {
            try await history.jump(to: 25)
            let begin = now()
            try await history.jump(to: 50)
            let latency = elapsed(begin)
            let renderStart = now()
            let photo = work.photo
            let scene = work.scene
            // Same mode, input geometry, sizing and image selection as PhotoPreviewView.
            let frame = try await photo.render(objects: scene.objects,
                longestEdge: photo.isPhotorealistic ? nil : 960, mode: photo.renderMode,
                vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera,
                membraneSurfaces: scene.membraneSurfaces, importedMembranes: scene.importedMembraneSurfaces)
            let image = frame.presentationImage(hdrEnabled: photo.isHDREnabled)
            let untilReady = elapsed(begin)
            displayableFrame = DisplayableFrame(target: 50,
                mode: photo.isPhotorealistic ? "photorealistic" : "preview", hdr: photo.isHDREnabled,
                width: image.width, height: image.height, jumpMS: latency,
                renderMS: elapsed(renderStart), jumpToImageMS: untilReady,
                hasEditedPhotoDepth: frame.photoDepth != nil, hasVisibleSurfaceDepth: frame.depth != nil,
                incompleteModels: frame.incompleteModels, membraneMeshCount: scene.membraneSurfaces.count,
                avatarMotionTime: scene.vrm.motion?.time)
        }
        var depthUndoMatched: Bool?
        if mode == .shared {
            let hadStroke = work.photo.canUndoDepthStroke
            work.photo.undoDepthStroke()
            let depthAfterUndo = try work.capture().document.photography?.depthEdits
            depthUndoMatched = hadStroke && beforeLastStrokeDepth == depthAfterUndo
        }
        // Compare direct reconstruction by running the same user edits and actual fixed solver steps afresh.
        // The replay clock starts after the initial V5 resources and checkpoint have reopened.
        let replay = Workspace()
        try await replay.open(start)
        replay.scene.isPaused = false
        let replayBegin = now()
        for index in 1...50 { try apply(index, in: replay, fixtures: fixtures) }
        let replayMS = elapsed(replayBegin)
        let replayed = try replay.capture().document
        let replayMatched = try digestState(replayed) == hashes[50]
        if !replayMatched { try replayed.write(to: output.appendingPathComponent("replay-actual.json")) }
        let depth = try OffscreenCheck.value(finalSnapshot.photography?.depthEdits, "real edited depth map")
        let receipt = try await Receipt(mode: name, pid: getpid(), inputScene: sceneFile.path,
            inputSHA256: SceneDocument.Resource.fingerprint(of: sceneFile),
            platformSHA256: SceneDocument.Resource.fingerprint(of: modelURL),
            actionCount: steps.count, initialPhysicsSteps: membrane.stepCount,
            collisionWitnessFraction: witness.witnessFraction, collisionPenetration: witness.penetration,
            initialRMS: membrane.rmsDisplacement, baseline: baseline, retained: retained, final: Memory(),
            initialFileBytes: fileSize(output, "initial.balloonbox.json"), finalFileBytes: fileSize(output, "final.balloonbox.json"),
            retainedEncodedBytes: encoded.reduce(0) { $0 + $1.before.count + $1.after.count },
            objectCount: finalSnapshot.objects.count, depthSize: [depth.width, depth.height],
            lastDepthRuns: depth.runs.count, steps: steps, jumps: jumps, displayableFrame: displayableFrame, replayMS: replayMS, replayMatched: replayMatched,
            restoredDepthUndoMatched: depthUndoMatched)
        try encoder.encode(receipt).write(to: output.appendingPathComponent("receipt.json"), options: .atomic)
        try OffscreenCheck.require(replayMatched && depthUndoMatched != false && jumps.allSatisfy(\.matched), "replay and requested history targets match full V5 and physics state")
        print("50 edits, \(mode.rawValue), \(jumps.count) verified jumps; receipt: \(output.path)")
    }

    private static func addPhysics(_ work: Workspace, _ url: URL) async throws -> Fixtures {
        let scene = work.scene
        let avatar = try OffscreenCheck.value(scene.vrm.subject?.id, "loaded avatar")
        let shell = scene.add(.balloon)
        // Reuse the two measured user placements from MembraneSceneCheck's finite
        // shared-edge crossing. Every run must produce its own positive contact witness.
        scene.setPosition([-0.17178909480571747, 1.3756096363067627, 0], for: shell)
        let body = scene.add(.balloon)
        scene.setPosition([5, 2, 0], for: body)
        scene.setFixed(false, for: body)
        let platform = try await scene.importModel(from: url)
        scene.setPosition([-0.19455726, 0.7760324, 0.029721664], for: platform)
        scene.setRotation([0, 0, -42.218273], for: platform)
        scene.setExperimentalMembrane(true, for: shell)
        scene.isPaused = false
        scene.advance(by: tick)
        scene.setRotation([0, 0, -43.52036], for: platform)
        scene.setPosition([-0.20615269, 0.7635408, 0.030638332], for: platform)
        scene.advance(by: tick)
        return Fixtures(shell: shell, platform: platform, avatar: avatar)
    }

    private static func apply(_ index: Int, in work: Workspace, fixtures: Fixtures) throws {
        let cycle = (index - 1) / titles.count
        switch (index - 1) % titles.count {
        case 0:
            let prop = try OffscreenCheck.value(work.scene.workspaceObject(fixtures.platform), "contact prop")
            let delta: Float = cycle.isMultiple(of: 2) ? -0.10 : 0.10
            for sample in 1...6 {
                work.scene.setPosition(prop.position + SIMD3(delta * Float(sample) / 6, 0, 0), for: prop.id)
                work.scene.advance(by: tick)
            }
        case 1:
            var camera = work.scene.editorCamera
            for _ in 0..<5 {
                camera.orbit(yawDelta: 0.008, tiltDelta: 0.0005)
                work.scene.setViewCamera(camera)
            }
        case 2:
            work.photo.setHDREnabled(!work.photo.isHDREnabled)
        case 3:
            let y = Float(0.15) + Float(cycle) * 0.032
            try OffscreenCheck.require(work.photo.beginDepthStroke(.paint(value: 1.2 + Float(cycle) * 0.02, radius: 0.018),
                                                                  at: [0.32, y]), "begin real depth stroke")
            for n in 1...4 { work.photo.moveDepthStroke(to: [0.32 + 0.012 * Float(n), y]) }
            work.photo.finishDepthStroke()
        default:
            work.scene.vrm.setMotionTime(0.6 + Double(cycle) * 0.55, for: fixtures.avatar)
        }
    }

    // Opening from disk, or a collision guard during navigation, can explicitly pause playback.
    // Compare all V5 configuration and integration state while recording the effective pause separately.
    private static func digestState(_ doc: SceneDocument) throws -> String {
        let normalized = SceneDocument(objects: doc.objects, selectedID: doc.selectedID, isPaused: true,
            camera: doc.camera, photography: doc.photography, avatar: doc.avatar, checkpoint: doc.checkpoint)
        return SHA256.hash(data: try encoder.encode(normalized)).map { String(format: "%02x", $0) }.joined()
    }

    private static func sharesMembraneStorage(_ a: SceneDocument, _ b: SceneDocument) -> Bool {
        guard let left = a.checkpoint?.membranes.first?.state.points,
              let right = b.checkpoint?.membranes.first?.state.points, !left.isEmpty else { return false }
        return left.withUnsafeBufferPointer { first in
            right.withUnsafeBufferPointer { second in first.baseAddress == second.baseAddress }
        }
    }

    private static func fileSize(_ dir: URL, _ name: String) throws -> Int {
        try dir.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(_ start: UInt64) -> Double { Double(now() - start) / 1_000_000 }
}
