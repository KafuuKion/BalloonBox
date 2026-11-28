import Foundation
import simd

@MainActor
enum VRMProjectContainerCheck {
    static func run(posedProject: URL, legacyProject: URL, legacyPose: URL, priorPlaybackPose: URL,
                    output: URL) async throws {
        let source = try await WorkspaceFileDrop.readProject(from: posedProject)
        let state = SceneState()
        try await state.open(source.document)
        let photo = PhotoBackground()
        let panels = WorkspacePanelActions()
        let twist = try OffscreenCheck.value(state.vrm.subjects.first { $0.avatar.version == .modern }, "Twist source")
        let alicia = try OffscreenCheck.value(state.vrm.subjects.first { $0.avatar.version == .legacy }, "Alicia source")
        let anchor = try OffscreenCheck.value(state.vrm.anchors(for: twist.id).first { $0.isEnabled }, "enabled real Twist anchor")
        let node = try OffscreenCheck.value(twist.avatar.springAnchorBinding(anchor.attachment)?.node, "actual hair segment")
        let portablePose = try state.vrm.makePosePreset(for: twist.id, includingSpringPlayback: true)
        let portableSegment = try OffscreenCheck.value(state.vrm.displayedSpringSegment(for: node, actor: twist.id), "posed endpoint")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let portableURL = output.appendingPathComponent("Twist-anchored.bbpose")
        try portablePose.write(to: portableURL)

        var force = VRMLocalSpringForce(attachment: anchor.attachment)
        force.directionInModel = [0, 1, 1]
        force.magnitude = 18
        try state.editVRMLocalSpringForce(force, for: twist.id, action: "设置发束施力")
        var angles = try OffscreenCheck.value(state.vrm.springSwingAngles(for: node, actor: twist.id), "saved swing")
        angles.y += angles.y < 45 ? 10 : -10
        try state.vrm.setSpringSwing(angles, for: node, actor: twist.id)
        let savedSegment = try OffscreenCheck.value(state.vrm.displayedSpringSegment(for: node, actor: twist.id), "project swing")
        try OffscreenCheck.require(savedSegment.tail != portableSegment.tail, "the project and portable pose have different endpoint positions")
        let camera = WorkspaceCamera(focus: (twist.position + alicia.position) / 2 + [0, 0.7, 0],
                                     yaw: 0, tilt: 0.08, distance: 3)
        state.setViewCamera(camera)
        photo.presentVRM(camera: camera)
        let render = try photo.prepareRender(objects: state.objects, mode: .preview, avatars: state.vrm.subjects,
                                            workspaceCamera: camera)
        let frame = try await render.render(longestEdge: 320)
        let preview = try OffscreenCheck.value(ProjectPreviewSnapshot(capturing: frame.image, source: .photography),
                                               "encode the actual saved photography preview").encoded()
        let document = try state.makeProjectDocument(photography: photo, panelLayout: panels.layout)
        try OffscreenCheck.require(document.version == 20 && document.avatars.count == 2 && document.avatars.map(\.resource) ==
                                   source.document.avatars.map(\.resource), "V20 keeps both exact external bookmarks and digests")

        func verifyOriginals(_ records: [SceneDocument.Avatar]) async throws {
            for record in records {
                let path = try record.resource.resolve()
                let scoped = path.startAccessingSecurityScopedResource()
                defer { if scoped { path.stopAccessingSecurityScopedResource() } }
                let digest = try await SceneDocument.Resource.fingerprint(of: path)
                try OffscreenCheck.require((scoped || !record.resource.requiresSecurityScope) && digest == record.resource.sha256,
                                           "the preserved reference resolves to the exact VRM bytes")
            }
        }
        try await verifyOriginals(document.avatars)

        let legacy = try await WorkspaceFileDrop.readProject(from: legacyProject)
        let legacyState = SceneState()
        try await legacyState.open(legacy.document)
        let oldPose = try VRMPosePreset.read(from: legacyPose)
        let manualPlan = try WorkspacePoseDropPlan(preset: oldPose, stage: legacyState.vrm, selectedID: legacyState.selection)
        let legacyTwist = try OffscreenCheck.value(legacyState.vrm.subjects.first { $0.avatar.version == .modern }, "old Twist")
        try OffscreenCheck.require(legacy.document.version < 20 && oldPose.playback == nil &&
                                   manualPlan.compatible.contains { $0.id == legacyTwist.id },
                                   "legacy scene JSON and manual pose are still usable")
        try legacyState.applyVRMPosePreset(oldPose, to: legacyTwist.id)
        let before = try VRMPosePreset.read(from: priorPlaybackPose)
        let previousPlan = try WorkspacePoseDropPlan(preset: before, stage: legacyState.vrm, selectedID: legacyTwist.id)
        let legacyAlicia = try OffscreenCheck.value(legacyState.vrm.subjects.first { $0.avatar.version == .legacy }, "old Alicia")
        try OffscreenCheck.require(previousPlan.preferred?.id == legacyAlicia.id, "existing v2 still matches Alicia")
        try legacyState.applyVRMPosePreset(before, to: legacyAlicia.id)
        try OffscreenCheck.require(legacyState.vrm.isSpringPaused(for: legacyAlicia.id), "existing v2 still pauses only its target")
        print("Opened the V17 legacy project and applied existing manual v1 and Alicia v2 poses.")

        for compressed in [false, true] {
            let file = output.appendingPathComponent(compressed ? "Twist-and-Alicia.bbprojgz" : "Twist-and-Alicia.bbproj")
            let settings = SceneDocumentPanels.SaveSelection(url: file, embedPhoto: false, compressed: compressed)
            try await WorkspaceFileDrop.saveProjectCopy(document, using: settings, originalPhoto: nil, preview: preview)
            let kind = try WorkspaceDroppedFile(file).kind
            try OffscreenCheck.require(kind == .project, "the workspace recognises this file extension")
            let archive = try await WorkspaceFileDrop.readProject(from: file)
            let storedPreview = try ProjectAttachmentArchive.readPreview(from: file)
            try OffscreenCheck.require(archive.isCompressed == compressed && archive.document == document &&
                                       archive.originalPhoto == nil && storedPreview == preview,
                                       "the container round-trips the V20 scene and exact Quick Look member")
            let reopened = SceneState()
            let reopenedPhoto = PhotoBackground()
            let reopenedPanels = WorkspacePanelActions()
            try await reopened.open(archive.document)
            reopened.installActionHistory(photography: reopenedPhoto, panels: reopenedPanels, preferences: nil)
            let history = try OffscreenCheck.value(reopened.sceneHistory, "project action history")
            reopened.selection = alicia.id
            let cursor = history.cursor
            let preset = try VRMPosePreset.read(from: portableURL)
            let plan = try WorkspacePoseDropPlan(preset: preset, stage: reopened.vrm, selectedID: reopened.selection)
            let target = try OffscreenCheck.value(plan.preferred, "target matches the source despite Alicia being selected")
            let aliciaBefore = reopened.vrm.subject(withID: alicia.id)?.edit
            try OffscreenCheck.require(target.id == twist.id && reopened.vrm.localSpringForce(for: twist.id) == force &&
                                       reopened.vrm.localSpringForce(for: alicia.id) == nil,
                                       "prefer the source Twist and preserve its independent project-only force")
            try reopened.applyVRMPosePreset(preset, to: target.id)
            let applied = try reopened.vrm.displayedSpringSegment(for: node, actor: twist.id)
            try OffscreenCheck.require(applied?.tail == portableSegment.tail && reopened.vrm.anchors(for: twist.id) == [anchor] &&
                                       reopened.vrm.isSpringPaused(for: twist.id) && !reopened.vrm.isSpringPaused(for: alicia.id) &&
                                       reopened.vrm.subject(withID: alicia.id)?.edit == aliciaBefore &&
                                       reopened.vrm.localSpringForce(for: twist.id) == force && history.cursor == cursor + 1,
                                       "applying the dropped pose edits only Twist and records one action")
            try await history.undo()
            let undone = try reopened.vrm.displayedSpringSegment(for: node, actor: twist.id)
            try OffscreenCheck.require(undone?.tail == savedSegment.tail && history.cursor == cursor, "one undo restores the project pose")
            try await history.redo()
            let redone = try reopened.vrm.displayedSpringSegment(for: node, actor: twist.id)
            try OffscreenCheck.require(redone?.tail == portableSegment.tail && history.cursor == cursor + 1, "redo restores the portable pose")
            let size = try Data(contentsOf: file).count
            print("\(file.lastPathComponent): \(size) bytes, two exact external originals, Quick Look preview, and actor-scoped pose undo/redo.")
        }
    }
}
