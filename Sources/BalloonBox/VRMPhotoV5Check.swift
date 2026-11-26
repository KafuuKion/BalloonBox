import CryptoKit
import Foundation
import simd

@MainActor
enum VRMPhotoV5Check {
    private static let photoSHA = "fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
    private static let modelSHA = "12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2"
    private static let motionSHA = "88123be97c20633b926b911c1904aae3cdc790c5416b39788b753749ba087afb"
    private static let editedDepthSHA = "472036dad45615a6e17ddaf5c494b4a57cdd756915167276fd97343708d54cbf"
    private static let time = 13.33
    private static let hand: SIMD3<Float> = [0, -17, 0]
    private static let expression: Float = 0.67

    private struct FrameReceipt: Encodable, Equatable {
        let width: Int
        let height: Int
        let linearHDRSHA256: String
        let displayedSDRSHA256: String
        let visibleDepthSHA256: String
        let correctedPlateSHA256: String
    }

    private struct Receipt: Encodable {
        let sceneVersion: Int
        let sourceProjectSHA256: String
        let savedProjectSHA256: String
        let photoSHA256: String
        let modelSHA256: String
        let motionSHA256: String
        let motionTimeSeconds: Double
        let leftHandDegrees: SIMD3<Float>
        let leftPeaceFingerDegrees: [String: SIMD3<Float>]
        let rightFistFingerDegrees: [String: SIMD3<Float>]
        let happyExpression: Float
        let meshWithoutGesturesSHA256: String
        let leftPeaceMeshSHA256: String
        let clearedGesturesMeshSHA256: String
        let triangles: Int
        let posedMeshSHA256: String
        let subjectChangedPreviewPixels: Int
        let subjectChangedVisibleDepthPixels: Int
        let correctedCubeDepthMetres: Float
        let preview: FrameReceipt
        let still: FrameReceipt
    }

    static func run(project: URL, model: URL, motion: URL, output: URL) async throws {
        let source = try SceneDocument.read(from: project)
        let photo = try OffscreenCheck.value(source.photography, "read the approved iPhone photography record")
        let configuration = try OffscreenCheck.value(source.checkpoint?.photoConfiguration, "read the approved photography settings")
        let photoURL = try photo.resource.resolve()
        let photoFingerprint = try await SceneDocument.Resource.fingerprint(of: photoURL)
        let modelFingerprint = try await SceneDocument.Resource.fingerprint(of: model)
        let motionFingerprint = try await SceneDocument.Resource.fingerprint(of: motion)
        try OffscreenCheck.require(source.version == 5 && source.avatar == nil && photo.depthEdits != nil &&
                                   photo.resource.sha256 == photoSHA && photoFingerprint == photoSHA &&
                                   modelFingerprint == modelSHA && motionFingerprint == motionSHA &&
                                   configuration.lens?.isEnabled == true && configuration.hdrEnabled == false,
                                   "use the approved version 5 D84 photograph, Twist and cheer motion")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let scene = SceneState()
        try await scene.open(source)
        let photography = try await restorePhotography(source, scene: scene)
        try requirePhotography(photography, scene: scene, source: source, photo: photo, configuration: configuration)
        let photoOnly = try await render(.preview, scene: scene, photography: photography)
        let photoOnlyPixels = try RGBAImage(photoOnly.sdrImage)

        try await scene.importVRM(from: model)
        let id = try OffscreenCheck.value(scene.vrm.subject?.id, "import the original Twist")
        // Put the upper body on the right of the already-framed photo.
        scene.setPosition([0.15, 0.38, 2.12], for: id)
        scene.setRotation([0, -12, 0], for: id)
        try await scene.vrm.loadMotion(from: motion, for: id)
        scene.vrm.setMotionTime(time, for: id)
        let motionOnly = try meshReceipt(scene)
        scene.vrm.setAngle(hand.y, axis: 1, bone: "leftHand")
        scene.vrm.setExpression("happy", weight: expression)
        let baseEdit = try OffscreenCheck.value(scene.vrm.subject?.edit, "read the wrist and expression overlays")
        let basePose = try meshReceipt(scene)
        try OffscreenCheck.require(motionOnly.hash != basePose.hash &&
                                   baseEdit.angles["leftHand"] == hand && baseEdit.expressions["happy"] == expression &&
                                   scene.vrm.supportsHandPose(.left, for: id) && scene.vrm.supportsHandPose(.right, for: id),
                                   "retain the wrist and expression overlays and use Twist's two hand controls")
        scene.vrm.applyHandPose(.peace, side: .left, strength: 1, for: id)
        let leftEdit = try OffscreenCheck.value(scene.vrm.subject?.edit, "read the left peace gesture")
        let leftPose = try meshReceipt(scene)
        let leftBones = Set(VRMHandPose.fingerBones(on: .left, legacy: false))
        let leftAngles = leftEdit.angles.filter { leftBones.contains($0.key) }
        try OffscreenCheck.require(!leftAngles.isEmpty && leftEdit.angles.filter({ !leftBones.contains($0.key) }) == baseEdit.angles &&
                                   leftEdit.expressions == baseEdit.expressions && leftPose.hash != basePose.hash,
                                   "form a left peace gesture on the selected motion frame without changing other edits")

        scene.vrm.applyHandPose(.fist, side: .right, strength: 1, for: id)
        let posedEdit = try OffscreenCheck.value(scene.vrm.subject?.edit, "read both finger gestures")
        let posed = try meshReceipt(scene)
        let rightBones = Set(VRMHandPose.fingerBones(on: .right, legacy: false))
        let rightAngles = posedEdit.angles.filter { rightBones.contains($0.key) }
        let springSteps = try OffscreenCheck.value(scene.vrm.springStepCount, "read the paused spring state")
        try OffscreenCheck.require(!rightAngles.isEmpty && posedEdit.angles.filter({ !rightBones.contains($0.key) }) == leftEdit.angles &&
                                   posedEdit.expressions == baseEdit.expressions && scene.vrm.motion?.time == time &&
                                   posed.hash != leftPose.hash && posed.triangles == 36_470 && springSteps == 0,
                                   "form a right fist while retaining the left peace gesture, the other edits and the absolute motion time")
        let preview = try await render(.preview, scene: scene, photography: photography)
        let still = try await render(photography.renderMode, scene: scene, photography: photography)
        let portraitPixels = try RGBAImage(preview.sdrImage)
        let visiblePixels = (0..<(portraitPixels.width * portraitPixels.height)).count {
            portraitPixels[$0] != photoOnlyPixels[$0]
        }
        let photoOnlyDepth = try OffscreenCheck.value(photoOnly.depth, "record visible depth before importing Twist")
        let combinedDepth = try OffscreenCheck.value(preview.depth, "record the composed visible depth with Twist")
        let depthChanges = zip(photoOnlyDepth.metres, combinedDepth.metres).count { $0 != $1 }
        let cube = Int(Float(combinedDepth.height) * 0.70) * combinedDepth.width + Int(Float(combinedDepth.width) * 0.405)
        let cubeDepth = combinedDepth.metres[cube]
        let beforePreview = try frameReceipt(preview)
        let beforeStill = try frameReceipt(still)
        try PhotoExportSnapshot(frame: preview).writePNG(to: output.appendingPathComponent("combined-preview.png"), includeCaptureMetadata: false)
        try PhotoExportSnapshot(frame: still).writePNG(to: output.appendingPathComponent("combined-still.png"), includeCaptureMetadata: false)
        try OffscreenCheck.require(visiblePixels > 0 && depthChanges > 0 && depthChanges < combinedDepth.metres.count &&
                                   cubeDepth == photoOnlyDepth.metres[cube] && abs(cubeDepth - 1.01) < 0.015,
                                   "Twist contributes visible depth while the real corrected cube remains in the frame (color changes \(visiblePixels), depth changes \(depthChanges), cube \(photoOnlyDepth.metres[cube]) to \(cubeDepth))")

        let saved = try scene.makeProjectDocument(photography: photography)
        let avatar = try OffscreenCheck.value(saved.avatar, "write the avatar into the same version 5 project")
        let selectedMotion = try OffscreenCheck.value(avatar.motion, "write the original VRMA resource and selected time")
        try OffscreenCheck.require(saved.version == 5 && saved.photography == photo &&
                                   saved.checkpoint?.photoConfiguration == configuration &&
                                   saved.camera == source.camera && saved.objects == source.objects && saved.isPaused &&
                                   saved.selectedID == id && avatar.id == id && avatar.resource.sha256 == modelSHA &&
                                   selectedMotion.resource.sha256 == motionSHA && selectedMotion.time == time &&
                                   avatar.angles == posedEdit.angles && avatar.expressions == posedEdit.expressions,
                                   "preserve version 5 photography, the selected VRMA time and all finger, wrist and expression edits")
        let savedURL = output.appendingPathComponent("vrma-photo-v5.balloonbox.json")
        try saved.write(to: savedURL)
        let read = try SceneDocument.read(from: savedURL)
        try OffscreenCheck.require(read == saved, "reread all serialized fields identically")

        let reopened = SceneState()
        try await reopened.open(read)
        let restoredPhoto = try await restorePhotography(read, scene: reopened)
        try requirePhotography(restoredPhoto, scene: reopened, source: source, photo: photo, configuration: configuration)
        let restoredSubject = try OffscreenCheck.value(reopened.vrm.subject, "reopen the live Twist avatar")
        try OffscreenCheck.require(reopened.selection == id && restoredSubject.id == id &&
                                   reopened.vrm.motion?.time == time && restoredSubject.edit == posedEdit &&
                                   reopened.vrm.springStepCount == springSteps && reopened.vrm.springError == nil,
                                   "restore the live selected motion and all finger, wrist and expression edits")
        let restoredPreview = try await render(.preview, scene: reopened, photography: restoredPhoto)
        let restoredStill = try await render(restoredPhoto.renderMode, scene: reopened, photography: restoredPhoto)
        let afterPreview = try frameReceipt(restoredPreview)
        let afterStill = try frameReceipt(restoredStill)
        let restoredMesh = try meshReceipt(reopened)
        try OffscreenCheck.require(beforePreview == afterPreview && beforeStill == afterStill &&
                                   posed.hash == restoredMesh.hash && posed.triangles == restoredMesh.triangles,
                                   "reopen both modes with exact HDR and SDR pixels, visible depth and posed mesh")
        reopened.vrm.applyHandPose(.rest, side: .right, strength: 1, for: id)
        let clearedRight = try meshReceipt(reopened)
        try OffscreenCheck.require(reopened.vrm.subject?.edit == leftEdit && clearedRight.hash == leftPose.hash &&
                                   reopened.vrm.motion?.time == time,
                                   "clear the reopened right fist and recover the exact left peace pose at the same motion time")
        reopened.vrm.applyHandPose(.rest, side: .left, strength: 1, for: id)
        let clearedBoth = try meshReceipt(reopened)
        try OffscreenCheck.require(reopened.vrm.subject?.edit == baseEdit && clearedBoth.hash == basePose.hash &&
                                   reopened.vrm.motion?.time == time && reopened.vrm.springStepCount == springSteps &&
                                   reopened.vrm.springError == nil,
                                   "clear the reopened left gesture and recover the exact motion frame with the wrist and expression edits")

        let photoAfter = try await SceneDocument.Resource.fingerprint(of: photoURL)
        try OffscreenCheck.require(photoAfter == photoFingerprint, "keep the original iPhone HEIC byte-identical")

        let receipt = Receipt(sceneVersion: read.version, sourceProjectSHA256: digest(try Data(contentsOf: project)),
                              savedProjectSHA256: digest(try Data(contentsOf: savedURL)), photoSHA256: photoSHA,
                              modelSHA256: modelSHA, motionSHA256: motionSHA, motionTimeSeconds: time,
                              leftHandDegrees: hand, leftPeaceFingerDegrees: leftAngles, rightFistFingerDegrees: rightAngles,
                              happyExpression: expression, meshWithoutGesturesSHA256: basePose.hash,
                              leftPeaceMeshSHA256: leftPose.hash, clearedGesturesMeshSHA256: clearedBoth.hash,
                              triangles: posed.triangles,
                              posedMeshSHA256: posed.hash, subjectChangedPreviewPixels: visiblePixels,
                              subjectChangedVisibleDepthPixels: depthChanges, correctedCubeDepthMetres: cubeDepth,
                              preview: afterPreview, still: afterStill)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output.appendingPathComponent("vrma-photo-v5.json"), options: .atomic)
        print("Version 5 reopened with the edited iPhone photo, Twist at \(time)s and both hand gestures: \(visiblePixels) visible preview changes, both modes and \(posed.triangles) mesh triangles matched exactly")
    }

    private static func restorePhotography(_ document: SceneDocument, scene: SceneState) async throws -> PhotoBackground {
        let photography = PhotoBackground()
        let prepared = try await PhotoBackground.prepareDocumentPhotography(document.photography)
        photography.applyDocumentPhotography(prepared, workspaceCamera: scene.editorCamera,
                                              configuration: document.checkpoint?.photoConfiguration)
        return photography
    }

    private static func requirePhotography(_ photography: PhotoBackground, scene: SceneState, source: SceneDocument,
                                           photo: SceneDocument.Photography, configuration: SceneDocument.PhotoConfiguration) throws {
        let restored = try photography.makeDocumentPhotography()
        let depth = try OffscreenCheck.value(photography.compositingDepth, "use the actual repaired D84 depth")
        try OffscreenCheck.require(restored == photo && photography.makeDocumentConfiguration() == configuration &&
                                   photography.camera == photo.camera.value && scene.editorCamera == source.camera.value &&
                                   scene.isPaused && photography.showsPreview && photography.isPhotorealistic &&
                                   !photography.isHDREnabled && depth.scale == photo.registeredScale &&
                                   digest(depth.map.values) == editedDepthSHA,
                                   "preserve the real repaired depth, fixed camera, distinct workspace camera, HDR setting and lens")
    }

    private static func render(_ mode: PhotoBackground.RenderMode, scene: SceneState,
                               photography: PhotoBackground) async throws -> PhotoBackground.Frame {
        let frame = try await photography.render(objects: scene.objects, longestEdge: 288, mode: mode,
                                                  vrm: scene.vrm.subject, workspaceCamera: scene.editorCamera)
        try OffscreenCheck.require(scene.isPaused && frame.incompleteModels.isEmpty && !frame.hdrEnabled,
                                   "use the paused complete scene and the saved HDR display setting")
        return frame
    }

    private static func frameReceipt(_ frame: PhotoBackground.Frame) throws -> FrameReceipt {
        let linear = try CameraLensFrame.readLinear(frame.image)
        let sdr = try RGBAImage(frame.sdrImage)
        let visible = try OffscreenCheck.value(frame.depth, "read the composed visible depth")
        let plate = try OffscreenCheck.value(frame.photoDepth, "read the corrected plate depth")
        try OffscreenCheck.require(visible.isRelative && visible.width == frame.image.width &&
                                   visible.height == frame.image.height && digest(plate.map.values) == editedDepthSHA,
                                   "use the same corrected photo under the composed depth")
        return FrameReceipt(width: visible.width, height: visible.height, linearHDRSHA256: digest(linear),
                            displayedSDRSHA256: digest(sdr.bytes), visibleDepthSHA256: digest(visible.metres),
                            correctedPlateSHA256: editedDepthSHA)
    }

    private static func meshReceipt(_ scene: SceneState) throws -> (hash: String, triangles: Int) {
        let subject = try OffscreenCheck.value(scene.vrm.subject, "read the actual posed mesh")
        var hash = SHA256()
        var triangles = 0
        for part in try subject.photoObjects() {
            let coordinates = part.mesh.positions.flatMap { [$0.x, $0.y, $0.z] }
            coordinates.withUnsafeBytes { hash.update(bufferPointer: $0) }
            let indices = part.mesh.indices
            indices.withUnsafeBytes { hash.update(bufferPointer: $0) }
            triangles += indices.count / 3
        }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), triangles)
    }

    private static func digest<T>(_ values: [T]) -> String {
        values.withUnsafeBytes { digest(Data($0)) }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
