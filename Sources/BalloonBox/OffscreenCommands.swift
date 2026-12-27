#if BALLOONBOX_OFFSCREEN
import AppKit
import Foundation

/// Command-line diagnostics for the separate offscreen build (`BBOX_OFFSCREEN=1 bash Scripts/build_app.sh`).
/// Every mode runs without an activated application or a visible window, so it never takes focus,
/// except `--onscreen-frame-rate` and `--onscreen-ui-check`, which show the workspace in front for up to a minute.
@MainActor
enum OffscreenCommands {
    /// Returns false when the first argument is not an offscreen command, so the normal app starts.
    static func run(_ arguments: [String]) async -> Bool {
        guard let command = arguments.dropFirst().first, commands.contains(command) else { return false }
        do {
            try await perform(command, arguments)
        } catch {
            FileHandle.standardError.write(Data("BalloonBox check failed: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
        return true
    }

    private static let commands: Set<String> = [
        "--self-check", "--check-packaged-resources",
        "--offscreen-check", "--offscreen-import-check", "--offscreen-layout-check",
        "--offscreen-workspace-navigation-check", "--offscreen-action-history-check", "--onscreen-frame-rate",
        "--onscreen-ui-check",
        "--offscreen-named-camera-view-selection", "--offscreen-object-png-check",
        "--offscreen-fixed-photo-object-edit-check", "--offscreen-prop-rigid-interaction-check",
        "--offscreen-membrane-check", "--offscreen-membrane-photo-check", "--offscreen-notched-ramp-check",
        "--offscreen-imported-balloon-check", "--offscreen-static-balloon-import-check",
        "--offscreen-balloon-surface-check", "--offscreen-balloon-surface-frame-check", "--offscreen-free-balloon-check",
        "--offscreen-carrier-regression-check", "--offscreen-round-open-check", "--offscreen-shell-open-check", "--offscreen-shell-check",
        "--offscreen-live-inflate-audit",
        "--offscreen-project-checkpoint-save", "--offscreen-project-checkpoint-reopen",
        "--offscreen-photo-check", "--offscreen-photo-set-check", "--offscreen-camera-lens-check",
        "--offscreen-photo-export-check", "--offscreen-photo-exif-check", "--offscreen-photo-hdr-read",
        "--offscreen-photo-lighting-check", "--offscreen-photo-shadow-check", "--offscreen-photo-receiver-check",
        "--offscreen-photo-material-light-check", "--offscreen-photo-occlusion-mask-check", "--offscreen-photo-gpu-check",
        "--offscreen-photo-present-check",
        "--offscreen-vrm-photo-check", "--offscreen-vrm-limb-history-check", "--offscreen-vrm-spring-check",
        "--offscreen-vrm-spring-photo", "--offscreen-vrm-spring-collider-check",
    ]

    private static func usage(_ text: String) -> Never {
        FileHandle.standardError.write(Data("Usage: BalloonBox \(text)\n".utf8))
        exit(EXIT_FAILURE)
    }

    private static func perform(_ command: String, _ arguments: [String]) async throws {
        let url = { (index: Int) in URL(fileURLWithPath: arguments[index]) }
        switch command {
        case "--self-check":
            try SceneState.check()
            print("BalloonBox scene check passed")
            fallthrough
        case "--check-packaged-resources":
            try HeartPreviewMesh.validateResource()
            print("BalloonBox preview mesh check passed")

        // Workspace viewport, layout, navigation and history.
        case "--offscreen-check":
            guard arguments.count == 3 else { usage("--offscreen-check <snapshot.png>") }
            try await SceneViewport.runOffscreenCheck(snapshotURL: url(2))
        case "--offscreen-import-check":
            guard arguments.count == 4 else { usage("--offscreen-import-check <ContactPads.usdz> <snapshot.png>") }
            try await SceneViewport.runOffscreenImportCheck(modelURL: url(2), snapshotURL: url(3))
        case "--offscreen-layout-check":
            guard arguments.count <= 3 else { usage("--offscreen-layout-check [window-snapshot.png]") }
            try await WorkspacePanelController.checkWithoutWindow(snapshotURL: arguments.count == 3 ? url(2) : nil)
            try await WorkspacePanelHistoryCheck.run()
        case "--offscreen-workspace-navigation-check":
            // `--open-balloon` adds the Option-left inflation hold on a real Round v11 OPEN balloon (BX-51).
            var rest = Array(arguments.dropFirst(2))
            var openBalloon: URL?
            if let flag = rest.firstIndex(of: "--open-balloon"), flag + 1 < rest.count {
                openBalloon = URL(fileURLWithPath: rest[flag + 1])
                rest.removeSubrange(flag...(flag + 1))
            }
            guard rest.count <= 1, !rest.contains("--open-balloon") else {
                usage("--offscreen-workspace-navigation-check [depth-photo] [--open-balloon <round-v11-handoff.zip>]")
            }
            try await WorkspaceNavigationCheck.run(photoURL: rest.first.map { URL(fileURLWithPath: $0) }, openBalloonURL: openBalloon)
        case "--offscreen-action-history-check":
            guard arguments.count <= 4 else { usage("--offscreen-action-history-check [model.usdz] [depth-photo]") }
            let photo = arguments.count == 4 ? url(3) : nil
            try await ProjectActionHistoryCheck.run(modelURL: arguments.count >= 3 ? url(2) : nil, photoURL: photo)
            if let photo { try await WorkspaceEditorHistoryCheck.run(depthPhoto: photo) }
        case "--onscreen-frame-rate":
            if arguments.count == 5, arguments[3] == "--photo" {
                try await OnscreenFrameRate.run(output: url(2), round: nil, heart: nil, photo: url(4))
                break
            }
            if arguments.count == 5, arguments[3] == "--round-open" {
                try await OnscreenFrameRate.run(output: url(2), round: nil, heart: nil, roundOpen: url(4))
                break
            }
            guard (3...5).contains(arguments.count) else {
                usage("--onscreen-frame-rate <output-directory> [round.usdz] [heart.usdz] | <output-directory> --photo <depth-photo> | <output-directory> --round-open <round-v11-handoff.zip|folder>")
            }
            try await OnscreenFrameRate.run(output: url(2), round: arguments.count >= 4 ? url(3) : nil,
                                            heart: arguments.count == 5 ? url(4) : nil)
        case "--onscreen-ui-check":
            guard (4...5).contains(arguments.count) else {
                usage("--onscreen-ui-check <output-directory> <depth-photo> [hdr-photo]")
            }
            try OnscreenUICheck.run(output: url(2), photo: url(3), hdrPhoto: arguments.count == 5 ? url(4) : nil)
        case "--offscreen-named-camera-view-selection":
            try await ProjectActionHistoryCheck.checkNamedCameraViewSelection()
        case "--offscreen-object-png-check":
            guard arguments.count == 3 else { usage("--offscreen-object-png-check <output-directory>") }
            try await WorkspaceObjectExportCheck.run(to: url(2))
        case "--offscreen-fixed-photo-object-edit-check":
            guard (3...4).contains(arguments.count) else {
                usage("--offscreen-fixed-photo-object-edit-check <output-directory> [depth-photo]")
            }
            try await SceneViewport.checkFixedPhotoObjectEditing(photoURL: arguments.count == 4 ? url(3) : nil, output: url(2))

        // Physics, imported models and membranes.
        case "--offscreen-prop-rigid-interaction-check":
            guard arguments.count <= 3 else { usage("--offscreen-prop-rigid-interaction-check [round-v11-handoff.zip|folder]") }
            try await PropRigidInteractionCheck.run(round: arguments.count == 3 ? url(2) : nil)
        case "--offscreen-round-open-check":
            guard (4...5).contains(arguments.count) else {
                usage("--offscreen-round-open-check <round-v11-handoff.zip|folder> <output-directory> [inside-mesh-prop.usdz]")
            }
            try await RoundOpenInflationCheck.run(source: url(2), output: url(3), meshProp: arguments.count == 5 ? url(4) : nil)
        case "--offscreen-shell-open-check":
            guard (4...5).contains(arguments.count) else {
                usage("--offscreen-shell-open-check <donut-handoff.zip|folder> <output-directory> [inside-mesh-prop.usdz]")
            }
            try await ShellOpenInflationCheck.run(source: url(2), output: url(3), meshProp: arguments.count == 5 ? url(4) : nil)
        case "--offscreen-live-inflate-audit":
            guard arguments.count == 4 else {
                usage("--offscreen-live-inflate-audit <open-balloon.zip|folder> <output-directory>")
            }
            try await SceneViewport.captureLiveInflateAuditOffscreen(source: url(2), output: url(3))
        case "--offscreen-shell-check":
            guard arguments.count == 4 else { usage("--offscreen-shell-check <round-v11-handoff.zip|folder> <output-directory>") }
            try InflationShellCheck.run(round: url(2), output: url(3))
        case "--offscreen-membrane-check":
            guard arguments.count == 4 else { usage("--offscreen-membrane-check <ContactPads.usdz> <output-directory>") }
            try await MembraneSceneCheck.run(modelURL: url(2), outputDirectory: url(3))
        case "--offscreen-membrane-photo-check":
            guard arguments.count == 4 else { usage("--offscreen-membrane-photo-check <ContactPads.usdz> <output-directory>") }
            try await MembranePhotoCheck.run(modelURL: url(2), outputDirectory: url(3))
        case "--offscreen-notched-ramp-check":
            guard arguments.count == 4 else { usage("--offscreen-notched-ramp-check <NotchedRamp.usdz> <output-directory>") }
            try await NotchedRampCheck.run(modelURL: url(2), outputDirectory: url(3))
        case "--offscreen-imported-balloon-check", "--offscreen-static-balloon-import-check":
            guard arguments.count == 5 else { usage("\(command) <asset.usdz> <reference.json> <output-directory>") }
            try await ImportedBalloonCheck.run(asset: url(2), reference: url(3), outputDirectory: url(4),
                                               staticOnly: command == "--offscreen-static-balloon-import-check")

        case "--offscreen-balloon-surface-check":
            guard arguments.count >= 5 else {
                usage("--offscreen-balloon-surface-check <output-directory> <press-prop.usdz> <balloon.usdz> [balloon.usdz ...]")
            }
            try await BalloonSurfaceCheck.run(outputDirectory: url(2), balloons: arguments.dropFirst(4).map {
                URL(fileURLWithPath: $0)
            }, pressProp: url(3))
        case "--offscreen-balloon-surface-frame-check":
            guard arguments.count >= 5 else {
                usage("--offscreen-balloon-surface-frame-check <output-directory> <press-prop.usdz> <balloon.usdz> " +
                      "[balloon.usdz ...]")
            }
            try await BalloonSurfaceCheck.runFrames(outputDirectory: url(2), balloons: arguments.dropFirst(4).map {
                URL(fileURLWithPath: $0)
            }, pressProp: url(3))

        case "--offscreen-free-balloon-check":
            guard arguments.count >= 4 else {
                usage("--offscreen-free-balloon-check <output-directory> <balloon.usdz> [balloon.usdz ...]")
            }
            try await FreeBalloonCheck.run(outputDirectory: url(2), balloons: arguments.dropFirst(3).map {
                URL(fileURLWithPath: $0)
            })

        case "--offscreen-carrier-regression-check":
            guard (5...7).contains(arguments.count) else {
                usage("--offscreen-carrier-regression-check <output-directory> <donut.usdz> <rod.usdz> " +
                      "[round_normal.usdz [WidePad.usdz]]")
            }
            try await CarrierRegressionCheck.run(output: url(2), donut: url(3), rod: url(4),
                                                 roundNormal: arguments.count >= 6 ? url(5) : nil,
                                                 widePad: arguments.count == 7 ? url(6) : nil)

        // Project save and reopen in separate processes.
        case "--offscreen-project-checkpoint-save":
            guard arguments.count == 6 else {
                usage("--offscreen-project-checkpoint-save <ContactPads.usdz> <spring.vrm> <project.json> <output-directory>")
            }
            try await ProjectCheckpointCheck.save(modelURL: url(2), vrmURL: url(3), sceneFile: url(4), outputDirectory: url(5))
        case "--offscreen-project-checkpoint-reopen":
            let expectWrongUSDZ = arguments.count == 5 && arguments[4] == "--expect-wrong-usdz"
            let relinkUSDZ = arguments.count == 6 && arguments[4] == "--relink-physical-usdz"
            guard arguments.count == 4 || expectWrongUSDZ || relinkUSDZ else {
                usage("--offscreen-project-checkpoint-reopen <project.json> <output-directory> [--expect-wrong-usdz | --relink-physical-usdz <exact-usdz-copy>]")
            }
            try await ProjectCheckpointCheck.reopen(sceneFile: url(2), outputDirectory: url(3),
                                                    expectWrongUSDZ: expectWrongUSDZ || relinkUSDZ,
                                                    exactRelinkURL: relinkUSDZ ? url(5) : nil)

        // Photography.
        case "--offscreen-photo-check":
            guard arguments.count >= 4 else { usage("--offscreen-photo-check <fixtures-directory> <output-directory> [model.usdz ...]") }
            try await PhotoBackground.checkWithoutWindow(fixtures: url(2), output: url(3),
                                                         models: arguments.dropFirst(4).map { URL(fileURLWithPath: $0) })
        case "--offscreen-photo-set-check":
            guard arguments.count == 4 else { usage("--offscreen-photo-set-check <PhotoSet.usdz> <output-directory>") }
            try await PhotoSetCheck.run(modelURL: url(2), outputDirectory: url(3))
        case "--offscreen-camera-lens-check":
            guard arguments.count == 4 else { usage("--offscreen-camera-lens-check <depth.heic> <output-directory>") }
            try await CameraLensCheck.run(depthURL: url(2), outputDirectory: url(3))
        case "--offscreen-photo-export-check":
            guard arguments.count == 4 else { usage("--offscreen-photo-export-check <depth.heic> <output-directory>") }
            try await PhotoExportCheck.run(depthURL: url(2), outputDirectory: url(3))
        case "--offscreen-photo-exif-check":
            guard arguments.count == 5 else { usage("--offscreen-photo-exif-check first|off|on <HDR-depth-camera-photo.heic> <output-directory>") }
            try await PhotoExifCheck.run(phase: arguments[2], photoURL: url(3), output: url(4))
        case "--offscreen-photo-hdr-read":
            guard arguments.count == 3 else { usage("--offscreen-photo-hdr-read <exported.heic>") }
            try PhotoHDRCheck.readExport(url: url(2))
        case "--offscreen-photo-lighting-check":
            guard (3...4).contains(arguments.count) else { usage("--offscreen-photo-lighting-check <output-directory> [depth.heic]") }
            try await PhotoLightingCheck.run(output: url(2), depthPhoto: arguments.count == 4 ? url(3) : nil)
        case "--offscreen-photo-shadow-check":
            guard (3...4).contains(arguments.count) else { usage("--offscreen-photo-shadow-check <output-directory> [depth.heic]") }
            try await PhotoShadowCheck.run(outputDirectory: url(2), depthPhoto: arguments.count == 4 ? url(3) : nil)
        case "--offscreen-photo-material-light-check":
            guard (3...4).contains(arguments.count) else { usage("--offscreen-photo-material-light-check <output-directory> [balloon.usdz]") }
            try await PhotoMaterialLightCheck.run(output: url(2), roundModel: arguments.count == 4 ? url(3) : nil)
        case "--offscreen-photo-gpu-check":
            // <output-directory> <round.usdz> [--vrm <model.vrm>] [--photo <depth.heic>] [--cpu-exports] [--gpu-only]
            // [--only <scene-prefix>] [--previews-only] [--open-balloon <handoff.zip|folder>]…
            guard arguments.count >= 4 else {
                usage("--offscreen-photo-gpu-check <output-directory> <round.usdz> [--vrm <model.vrm>] [--photo <depth.heic>] " +
                      "[--cpu-exports] [--gpu-only] [--only <scene-prefix>] [--previews-only] [--open-balloon <handoff.zip|folder>]…")
            }
            func value(_ name: String) -> String? {
                arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
            }
            // --lightweight compares the lightweight preview instead; each --edge-photo adds a balloon behind an
            // in-focus occluding edge of that depth photo, with full-size crops of both devices. --layers compares the
            // full PSD and the object exports (single, merged, batch) read back, with timings and GPU file digests
            // (with --gpu-only, only those digests, for comparing processes).
            // Each --open-balloon (photoreal only) checks that inflatable balloon's walled materials, their history and
            // project file, and its wall tint at Normal and MAX, then compares its pink preset at both on CPU and GPU
            // (with --layers, their PSD and object exports, and that the balloon's layer covers its traced silhouette).
            func values(_ name: String) -> [URL] {
                arguments.indices.filter { arguments[$0] == name && $0 + 1 < arguments.count }
                    .map { URL(fileURLWithPath: arguments[$0 + 1]) }
            }
            try await PhotoGPUCheck.run(output: url(2), roundModel: url(3), vrm: value("--vrm").map(URL.init(fileURLWithPath:)),
                                        photo: value("--photo").map(URL.init(fileURLWithPath:)),
                                        cpuExports: arguments.contains("--cpu-exports"), gpuOnly: arguments.contains("--gpu-only"),
                                        only: value("--only"), previewsOnly: arguments.contains("--previews-only"),
                                        lightweight: arguments.contains("--lightweight"), edgePhotos: values("--edge-photo"),
                                        layers: arguments.contains("--layers"), openBalloons: values("--open-balloon"))
        case "--offscreen-photo-occlusion-mask-check":
            guard arguments.count == 4 else { usage("--offscreen-photo-occlusion-mask-check <depth-photo> <output-directory>") }
            try await PhotoOcclusionMaskCheck.run(photoURL: url(2), output: url(3))
        case "--offscreen-photo-present-check":
            guard arguments.count == 4 else { usage("--offscreen-photo-present-check <depth-photo> <output-directory>") }
            try await PhotoPresentCheck.run(photoURL: url(2), output: url(3))
        case "--offscreen-photo-receiver-check":
            guard (3...4).contains(arguments.count) else { usage("--offscreen-photo-receiver-check <output-directory> [depth.heic]") }
            try await PhotoReceiverCheck.run(outputDirectory: url(2), depthPhoto: arguments.count == 4 ? url(3) : nil)

        // VRM characters.
        case "--offscreen-vrm-photo-check":
            guard (4...5).contains(arguments.count) else {
                usage("--offscreen-vrm-photo-check <fixtures-directory> <output-directory> [depth.heic]")
            }
            try await VRMPhotoCheck.run(fixtures: url(2), output: url(3), depthPhoto: arguments.count == 5 ? url(4) : nil)
        case "--offscreen-vrm-limb-history-check":
            guard arguments.count == 3 else { usage("--offscreen-vrm-limb-history-check <humanoid.vrm>") }
            try await VRMLegPoseCheck.checkHistory(model: url(2))
            try await VRMLegPoseCheck.checkMotionHistory(model: url(2))
            try await VRMLegPoseCheck.checkResize(model: url(2))
            try await VRMLegPoseCheck.checkWorkspaceDrag(model: url(2))
        case "--offscreen-vrm-spring-check":
            guard arguments.count == 4 else { usage("--offscreen-vrm-spring-check <spring.vrm> <output-directory>") }
            try await VRMSpringPhotoCheck.run(modelURL: url(2), output: url(3))
        case "--offscreen-vrm-spring-photo":
            let geometryOnly = arguments.count == 5 && arguments[4] == "--geometry-only"
            guard arguments.count == 4 || geometryOnly else {
                usage("--offscreen-vrm-spring-photo <spring.vrm> <output-directory> [--geometry-only]")
            }
            try await VRMSpringPhotoCheck.runImported(modelURL: url(2), output: url(3), geometryOnly: geometryOnly)
        case "--offscreen-vrm-spring-collider-check":
            guard arguments.count == 5 else {
                usage("--offscreen-vrm-spring-collider-check <model.vrm> <control.vrm> <output-directory>")
            }
            try await VRMSpringColliderPhotoCheck.run(modelURL: url(2), controlURL: url(3), output: url(4))

        default:
            preconditionFailure("unhandled offscreen command \(command)")
        }
    }
}
#endif
