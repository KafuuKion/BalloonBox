import SwiftUI

@main
struct BalloonBoxEntry {
    @MainActor
    static func main() async {
        let arguments = CommandLine.arguments
        do {
            switch arguments.dropFirst().first {
            #if BALLOONBOX_PAIRED_WALL_QA
            case "--offscreen-paired-wall-experiment":
                guard arguments.count == 6, ["write","read"].contains(arguments[5]) else {
                    throw PhotoCheckError("需要原 Donut USDZ、确切内外夹具目录、私有输出目录和 write 或 read。")
                }
                try await PairedWallNativeCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                    inputs: URL(fileURLWithPath: arguments[3]), output: URL(fileURLWithPath: arguments[4]),
                    phase: arguments[5])
            case "--offscreen-oblique-wall-project":
                guard arguments.count == 7, ["write","read"].contains(arguments[6]) else {
                    throw OffscreenCheck(step:"expected original Donut, fixtures, original slide, private output and write/read")
                }
                let inputs = URL(fileURLWithPath: arguments[3])
                let output = URL(fileURLWithPath: arguments[5])
                if arguments[6] == "write" {
                    try await ObliquePairedWallNativeCheck.run(donut: URL(fileURLWithPath: arguments[2]), inputs: inputs,
                        slideFolder: URL(fileURLWithPath: arguments[4]), output: output, writeProjectProof: true)
                } else {
                    try await ObliquePairedWallNativeCheck.readProjectProof(inputs: inputs, output: output)
                }
            case "--offscreen-oblique-actors-project":
                guard arguments.count == 10 else {
                    throw OffscreenCheck(step: "expected Donut, jaw fixtures, slide, output, actor project, Alicia, Twist and write/read")
                }
                let inputs = URL(fileURLWithPath: arguments[3])
                let output = URL(fileURLWithPath: arguments[5])
                switch arguments[9] {
                case "write":
                    let actorInputs = ObliquePairedWallNativeCheck.ActorInputs(
                        project: URL(fileURLWithPath: arguments[6]), alicia: URL(fileURLWithPath: arguments[7]),
                        twist: URL(fileURLWithPath: arguments[8]))
                    try await ObliquePairedWallNativeCheck.run(donut: URL(fileURLWithPath: arguments[2]), inputs: inputs,
                        slideFolder: URL(fileURLWithPath: arguments[4]), output: output, writeProjectProof: true,
                        actorInputs: actorInputs)
                case "read":
                    try await ObliquePairedWallNativeCheck.readProjectProof(inputs: inputs, output: output, requiresActors: true)
                default:
                    throw OffscreenCheck(step: "expected write or read")
                }
            case "--offscreen-oblique-side-project":
                guard arguments.count == 7 else {
                    throw OffscreenCheck(step: "expected original V20, real route, actor evidence, output and write/read")
                }
                try await ObliquePairedWallNativeCheck.verifySideProject(input: URL(fileURLWithPath: arguments[2]),
                    routeFile: URL(fileURLWithPath: arguments[3]), actorReference: URL(fileURLWithPath: arguments[4]),
                    output: URL(fileURLWithPath: arguments[5]), phase: arguments[6])
            case "--offscreen-oblique-paired-wall-experiment":
                let continueToRelease = arguments.count == 7 && arguments[6] == "--unpaired-and-release"
                guard arguments.count == 6 || continueToRelease else {
                    throw PhotoCheckError("需要原 Donut USDZ、原斜入夹具目录、真滑移轨迹目录及私有输出目录，可加 --unpaired-and-release。")
                }
                try await ObliquePairedWallNativeCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                    inputs: URL(fileURLWithPath: arguments[3]), slideFolder: URL(fileURLWithPath: arguments[4]),
                    output: URL(fileURLWithPath: arguments[5]), continueToRelease: continueToRelease)
            #endif
            case "--offscreen-prop-rigid-interaction-check":
                try PropRigidInteractionCheck.run()
            case "--offscreen-prop-rod-check":
                guard arguments.count == 4 else {
                    throw OffscreenCheck(step: "expected --offscreen-prop-rod-check <ContactRod_4mm.usdz> <output-directory>")
                }
                try await PropFixingCheck.runRod(rod: URL(fileURLWithPath: arguments[2]),
                                                 output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-prop-fixing-check":
                guard arguments.count == 6 else {
                    throw OffscreenCheck(step: "expected --offscreen-prop-fixing-check <Donut.usdz> <DonutWidePress.usdz> <ContactRod_4mm.usdz> <output-directory>")
                }
                try await PropFixingCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                             press: URL(fileURLWithPath: arguments[3]),
                                             rod: URL(fileURLWithPath: arguments[4]),
                                             output: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-history-placement-integration":
                guard arguments.count == 5 else {
                    throw PhotoCheckError("需要Donut、圆头杆USDZ和输出目录。")
                }
                try await HistoryPlacementIntegrationCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                              rod: URL(fileURLWithPath: arguments[3]),
                                                              output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-exif-history-integration":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和输出目录。") }
                try await ExifActionIntegrationCheck.run(source: URL(fileURLWithPath: arguments[2]),
                                                        output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-d84-membrane-depth-check":
                guard (4...5).contains(arguments.count) else { throw PhotoCheckError("需要D84原片、验收输出目录，可附原版Round P USDZ。") }
                try await D84MembraneDepthCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                    output: URL(fileURLWithPath: arguments[3]),
                                                    modelURL: arguments.dropFirst(4).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-named-camera-view-selection":
                try await ProjectActionHistoryCheck.checkNamedCameraViewSelection()
            case "--offscreen-action-history-check":
                let model = arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) }
                let photo = arguments.dropFirst(3).first.map { URL(fileURLWithPath: $0) }
                try await ProjectActionHistoryCheck.run(modelURL: model, photoURL: photo)
                if let photo { try await WorkspaceEditorHistoryCheck.run(depthPhoto: photo) }
            case "--offscreen-object-png-check":
                guard arguments.count == 3 else { throw PhotoCheckError("需要所选物体导出的验收目录。") }
                try await WorkspaceObjectExportCheck.run(to: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-photo-preview-size-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和输出目录。") }
                try await PhotoPreviewDeliveryCheck.runPreviewSizing(photoURL: URL(fileURLWithPath: arguments[2]),
                                                                      output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-preview-quality-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要V5项目和输出目录。") }
                try await PhotoPreviewDeliveryCheck.runQuality(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                               output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-history-benchmark":
                guard arguments.count == 6 else {
                    throw PhotoCheckError("需要V5项目、碰撞压具USDZ、保留模式和输出目录。")
                }
                try await HistoryBenchmark.run(sceneFile: URL(fileURLWithPath: arguments[2]),
                                               modelURL: URL(fileURLWithPath: arguments[3]), mode: arguments[4],
                                               output: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-joint-project-save":
                guard arguments.count == 7, let order = DonutHeldProjectCheck.Order(rawValue: arguments[5]) else {
                    throw OffscreenCheck(step: "expected Donut, pad, route, front-first or oblique-first, and output directory")
                }
                try await DonutHeldProjectCheck.write(donut: URL(fileURLWithPath: arguments[2]),
                    pad: URL(fileURLWithPath: arguments[3]), trajectory: URL(fileURLWithPath: arguments[4]),
                    order: order, output: URL(fileURLWithPath: arguments[6]))
            case "--offscreen-joint-project-reopen":
                guard arguments.count == 7, let order = DonutHeldProjectCheck.Order(rawValue: arguments[5]) else {
                    throw OffscreenCheck(step: "expected project, reference, route, front-first or oblique-first, and output JSON")
                }
                try await DonutHeldProjectCheck.read(project: URL(fileURLWithPath: arguments[2]),
                    reference: URL(fileURLWithPath: arguments[3]), trajectory: URL(fileURLWithPath: arguments[4]),
                    order: order, output: URL(fileURLWithPath: arguments[6]))
            case "--self-check":
                try SceneState.check()
                print("BalloonBox scene check passed")
                try HeartPreviewMesh.validateResource()
                print("BalloonBox preview mesh check passed")
            case "--offscreen-donut-combined-contact-start-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-combined-contact-start-check <Donut.usdz> <rod.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutCombinedContactStartCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                             rod: URL(fileURLWithPath: arguments[3]),
                                                             output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-donut-combined-motion-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-combined-motion-check <Donut.usdz> <rod.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutCombinedMotionCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                       rod: URL(fileURLWithPath: arguments[3]),
                                                       output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-donut-rigid-rotation-check":
                guard arguments.count == 6 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-rigid-rotation-check <Donut.usdz> <rod.usdz> <RotationExactTracks.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutRigidRotationCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                     rod: URL(fileURLWithPath: arguments[3]),
                                                     tracks: URL(fileURLWithPath: arguments[4]),
                                                     output: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-donut-double-press-check":
                guard arguments.count == 6 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-double-press-check <Donut.usdz> <press.usdz> <OpposedPadPoses.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutDoublePressCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                    pad: URL(fileURLWithPath: arguments[3]),
                                                    positions: URL(fileURLWithPath: arguments[4]),
                                                    output: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-donut-noncoaxial-check", "--offscreen-donut-joint-support-check":
                let jointOpenSupport = arguments[1] == "--offscreen-donut-joint-support-check"
                guard (6...7).contains(arguments.count), !jointOpenSupport || arguments.count == 7 else {
                    throw OffscreenCheck(step: "expected \(arguments[1]) <Donut.usdz> <press.usdz> <ObliquePoses.json> <output> <trajectory.json>")
                }
                try await DonutNoncoaxialCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                   pad: URL(fileURLWithPath: arguments[3]),
                                                   positions: URL(fileURLWithPath: arguments[4]),
                                                   output: URL(fileURLWithPath: arguments[5]),
                                                   trajectory: arguments.dropFirst(6).first.map { URL(fileURLWithPath: $0) },
                                                   jointOpenSupport: jointOpenSupport)
            case "--offscreen-donut-sealed-opposed-check":
                guard (6...7).contains(arguments.count) else {
                    throw OffscreenCheck(step: "expected --offscreen-donut-sealed-opposed-check <Donut.usdz> <press.usdz> <OpposedPadPoses.json> <output> [<version4-project>]")
                }
                try await DonutSealedOpposedCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                     pad: URL(fileURLWithPath: arguments[3]),
                                                     positions: URL(fileURLWithPath: arguments[4]),
                                                     output: URL(fileURLWithPath: arguments[5]),
                                                     legacy: arguments.dropFirst(6).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-donut-sealed-resume-check":
                guard arguments.count == 5 else { throw PhotoCheckError("需要V8封闭试验项目、原回执和输出目录。") }
                try await DonutSealedResumeCheck.run(project: URL(fileURLWithPath: arguments[2]),
                                                     receipt: URL(fileURLWithPath: arguments[3]),
                                                     output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-donut-placement-gate-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-placement-gate-check <Donut.usdz> <rod.usdz> <output>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutPlacementGateCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                      rod: URL(fileURLWithPath: arguments[3]),
                                                      output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-donut-history-placement-check":
                guard arguments.count == 4 else {
                    throw OffscreenCheck(step: "expected --offscreen-donut-history-placement-check <Donut.usdz> <rod.usdz>")
                }
                try await DonutPlacementGateCheck.runHistoryPlacement(
                    donut: URL(fileURLWithPath: arguments[2]), rod: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-donut-component-containment-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-component-containment-check <Donut.usdz> <two-components.usdz> <output>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutComponentContainmentCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                             fixture: URL(fileURLWithPath: arguments[3]),
                                                             output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-fixed-photo-object-edit-check":
                guard (3...4).contains(arguments.count) else {
                    throw OffscreenCheck(step: "expected output directory and optional original depth HEIC")
                }
                try await SceneViewport.checkFixedPhotoObjectEditing(
                    photoURL: arguments.dropFirst(3).first.map { URL(fileURLWithPath: $0) },
                    output: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-layout-check":
                try WorkspacePanelController.checkWithoutWindow()
                try await WorkspacePanelHistoryCheck.run()
            case "--offscreen-workspace-navigation-check":
                guard arguments.count <= 3 else { throw OffscreenCheck(step: "expected optional depth photo for the focus check") }
                try await WorkspaceNavigationCheck.run(photoURL: arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-membrane-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-membrane-check <ContactPads.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await MembraneSceneCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-membrane-photo-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-membrane-photo-check <ContactPads.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await MembranePhotoCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-notched-ramp-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-notched-ramp-check <NotchedRamp.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await NotchedRampCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                               outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-photo-v5-check":
                guard arguments.count == 6 else { throw PhotoCheckError("需要版本5项目、Twist原件、VRMA文件和输出目录。") }
                try await VRMPhotoV5Check.run(project: URL(fileURLWithPath: arguments[2]),
                                               model: URL(fileURLWithPath: arguments[3]),
                                               motion: URL(fileURLWithPath: arguments[4]),
                                               output: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-vrm-arm-pose-check":
                guard arguments.count == 5 else { throw PhotoCheckError("需要Twist原件、VRMA文件和输出目录。") }
                try await VRMArmPoseCheck.run(model: URL(fileURLWithPath: arguments[2]), motion: URL(fileURLWithPath: arguments[3]),
                                              output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-vrm-limb-history-check":
                guard arguments.count == 3 else { throw PhotoCheckError("需要带手臂和双腿骨骼的VRM原件。") }
                try await VRMLegPoseCheck.checkHistory(model: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-vrm-leg-pose-check":
                guard arguments.count == 5 else { throw PhotoCheckError("需要Twist原件、VRMA文件和输出目录。") }
                try await VRMLegPoseCheck.run(model: URL(fileURLWithPath: arguments[2]), motion: URL(fileURLWithPath: arguments[3]),
                                              output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-vrm-pose-library-check":
                guard arguments.count == 5 else { throw PhotoCheckError("需要Twist原件、VRMA文件和输出目录。") }
                try await VRMPoseLibraryCheck.run(model: URL(fileURLWithPath: arguments[2]), motion: URL(fileURLWithPath: arguments[3]),
                                                  output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-vrm-photo-camera-look-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要Twist原件和输出目录。") }
                try await VRMPhotoCameraLookCheck.run(model: URL(fileURLWithPath: arguments[2]),
                                                     output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-photo-check":
                guard (4...5).contains(arguments.count) else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-vrm-photo-check <fixtures-directory> <output-directory> [depth.heic]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await VRMPhotoCheck.run(fixtures: URL(fileURLWithPath: arguments[2]), output: URL(fileURLWithPath: arguments[3]),
                                             depthPhoto: arguments.dropFirst(4).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-vrm-project-container-check":
                guard arguments.count == 7 else { throw PhotoCheckError("需要双人物摆姿项目、旧项目、v1 和 v2 姿势及输出目录。") }
                try await VRMProjectContainerCheck.run(posedProject: URL(fileURLWithPath: arguments[2]),
                                                       legacyProject: URL(fileURLWithPath: arguments[3]),
                                                       legacyPose: URL(fileURLWithPath: arguments[4]),
                                                       priorPlaybackPose: URL(fileURLWithPath: arguments[5]),
                                                       output: URL(fileURLWithPath: arguments[6]))
            case "--offscreen-vrm-tail-drag-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await SceneViewport.runSpringTailDragOffscreen(project: URL(fileURLWithPath: arguments[2]),
                                                                  output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-paused-posing-check":
                guard (4...5).contains(arguments.count) else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await VRMWorkspaceCheck.checkPausedSpringPosing(project: URL(fileURLWithPath: arguments[2]),
                    output: URL(fileURLWithPath: arguments[3]), checkNative: arguments.dropFirst(4).first == "--native")
            case "--offscreen-vrm-local-force-check":
                guard (4...5).contains(arguments.count) else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await VRMWorkspaceCheck.checkActorLocalForce(project: URL(fileURLWithPath: arguments[2]),
                    output: URL(fileURLWithPath: arguments[3]), checkNative: arguments.dropFirst(4).first == "--native")
            case "--offscreen-vrm-anchor-contact-check":
                guard (4...5).contains(arguments.count) else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await VRMWorkspaceCheck.checkAnchorContact(project: URL(fileURLWithPath: arguments[2]),
                    output: URL(fileURLWithPath: arguments[3]), checkNativeOutline: arguments.dropFirst(4).first == "--native-outline")
            case "--offscreen-vrm-blended-anchor-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await VRMWorkspaceCheck.checkBlendedAnchor(project: URL(fileURLWithPath: arguments[2]),
                                                              output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-anchor-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await VRMWorkspaceCheck.checkSurfaceAnchors(project: URL(fileURLWithPath: arguments[2]),
                                                               output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-actor-playback-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要真实双人物项目和输出目录。") }
                try await VRMWorkspaceCheck.checkActorPlayback(project: URL(fileURLWithPath: arguments[2]),
                                                              output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-workspace-check":
                guard (5...6).contains(arguments.count) else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-vrm-workspace-check <Twist.vrm> <spring-colliders.vrm> <output-directory> [Alicia.vrm]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await VRMWorkspaceCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                springURL: URL(fileURLWithPath: arguments[3]),
                                                outputDirectory: URL(fileURLWithPath: arguments[4]),
                                                aliciaURL: arguments.dropFirst(5).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-vrm-material-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-vrm-material-check <Twist.vrm> <material-1.vrm> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await VRMMaterialCheck.run(twistURL: URL(fileURLWithPath: arguments[2]),
                                               fixtureURL: URL(fileURLWithPath: arguments[3]),
                                               outputDirectory: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-vrm-spring-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-vrm-spring-check <model.vrm> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await VRMSpringPhotoCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                  output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-vrm-spring-photo":
                let geometryOnly = arguments.count == 5 && arguments[4] == "--geometry-only"
                guard arguments.count == 4 || geometryOnly else {
                    throw PhotoCheckError("需要带弹簧骨的VRM原件和输出目录，可选--geometry-only。")
                }
                try await VRMSpringPhotoCheck.runImported(modelURL: URL(fileURLWithPath: arguments[2]),
                                                         output: URL(fileURLWithPath: arguments[3]),
                                                         geometryOnly: geometryOnly)
            case "--offscreen-vrm-spring-collider-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-vrm-spring-collider-check <model.vrm> <control.vrm> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await VRMSpringColliderPhotoCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                          controlURL: URL(fileURLWithPath: arguments[3]),
                                                          output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-photo-check":
                guard arguments.count >= 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-check <fixtures-directory> <output-directory> [model.usdz ...]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoBackground.checkWithoutWindow(fixtures: URL(fileURLWithPath: arguments[2]),
                                                             output: URL(fileURLWithPath: arguments[3]),
                                                             models: arguments.dropFirst(4).map { URL(fileURLWithPath: $0) })
            case "--offscreen-real-photo-depth-check":
                let fullEdge = arguments.count == 5 && arguments[4] == "--transformed-full-edge"
                guard arguments.count == 4 || fullEdge else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-real-photo-depth-check <photo.heic> <output-directory> [--transformed-full-edge]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoBackground.checkRealPhotoDepthWithoutWindow(photo: URL(fileURLWithPath: arguments[2]),
                    output: URL(fileURLWithPath: arguments[3]), transformedFullEdge: fullEdge)
            case "--offscreen-camera-lens-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-camera-lens-check <depth.heic> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await CameraLensCheck.run(depthURL: URL(fileURLWithPath: arguments[2]),
                                             outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-depth-lasso":
                guard (4...5).contains(arguments.count) else {
                    throw PhotoCheckError("需要D84原片、套索输出目录，以及可选的镜像视差夹具。")
                }
                try await PhotoDepthLassoCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                    output: URL(fileURLWithPath: arguments[3]))
                if arguments.count == 5 {
                    try await PhotoDepthLassoCheck.checkOriented(photoURL: URL(fileURLWithPath: arguments[4]))
                }
            case "--offscreen-photo-depth-selection-cutout":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和扣除选区输出目录。") }
                try await PhotoDepthSelectionCutoutCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                             output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-depth-refinement":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和深度编辑输出目录。") }
                try await PhotoDepthRefinementCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                        output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-depth-transition":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和深度柔化输出目录。") }
                try await PhotoDepthTransitionCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                        output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-depth-gradient":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和深度渐变输出目录。") }
                try await PhotoDepthGradientCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                       output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-corrected-alignment-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要已修正的D84项目和重对齐输出目录。") }
                try await PhotoDepthGradientCheck.runRealignedProject(project: URL(fileURLWithPath: arguments[2]),
                                                                      output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-depth-selection-gradient":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和深度联合验收目录。") }
                try await PhotoDepthSelectionGradientCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                                output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-depth-export-write", "--offscreen-depth-export-read":
                guard arguments.count == 4 else { throw PhotoCheckError("需要iPhone原片和导出目录。") }
                let photo = URL(fileURLWithPath: arguments[2])
                let output = URL(fileURLWithPath: arguments[3])
                if arguments[1] == "--offscreen-depth-export-write" {
                    try await PhotoDepthExportCheck.write(photoURL: photo, outputDirectory: output)
                } else {
                    try await PhotoDepthExportCheck.read(photoURL: photo, outputDirectory: output)
                }
            case "--offscreen-depth-only-write", "--offscreen-depth-only-read":
                guard arguments.count == 3 else { throw PhotoCheckError("需要深度对照片的输出目录。") }
                let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
                if arguments[1] == "--offscreen-depth-only-write" {
                    try await PhotoDepthOnlyControl.write(to: output)
                } else {
                    try PhotoDepthOnlyControl.read(from: output)
                }
            case "--offscreen-photo-exif-check":
                guard arguments.count == 5 else { throw PhotoCheckError("需要检查阶段、照片原件和导出目录。") }
                try await PhotoExifCheck.run(phase: arguments[2], photoURL: URL(fileURLWithPath: arguments[3]),
                                             output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-photo-hdr-read":
                guard arguments.count == 3 else { throw PhotoCheckError("需要已导出的HDR HEIC文件路径。") }
                try PhotoHDRCheck.readExport(url: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-photo-hdr-full":
                guard arguments.count == 4 else { throw PhotoCheckError("需要场景存档路径和HDR HEIC输出路径。") }
                try await PhotoHDRCheck.fullResolution(projectURL: URL(fileURLWithPath: arguments[2]),
                                                       outputURL: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-camera-import-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要iPhone实拍照片和验收输出目录。") }
                try await PhotoCameraImportCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                     outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-hdr-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-hdr-check <iPhone.heic> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoHDRCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                            outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-integration-check":
                guard arguments.count == 4 else { throw PhotoCheckError("需要D84照片原件和输出目录。") }
                try await CameraPhotoIntegrationCheck.run(photoURL: URL(fileURLWithPath: arguments[2]),
                                                          outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-depth-tool-history":
                guard arguments.count == 3 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-depth-tool-history <D84-photo.heic>\n".utf8))
                    exit(2)
                }
                try await PhotoDepthEditCheck.runEditorHistory(photoURL: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-photo-depth-edit-save":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-depth-edit-save <photo.heic> <project.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoDepthEditCheck.save(photoURL: URL(fileURLWithPath: arguments[2]),
                    sceneFile: URL(fileURLWithPath: arguments[3]), output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-photo-depth-edit-reopen":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-depth-edit-reopen <project.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoDepthEditCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                    output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-export-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-export-check <depth.heic> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoExportCheck.run(depthURL: URL(fileURLWithPath: arguments[2]),
                                               outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-lighting-check":
                guard (3...4).contains(arguments.count) else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-lighting-check <output-directory> [depth.heic]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoLightingCheck.run(output: URL(fileURLWithPath: arguments[2]),
                                                  depthPhoto: arguments.dropFirst(3).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-photo-lighting-hdr-check":
                guard arguments.count == 5 else { throw PhotoCheckError("需要D84照片、Round P原版USDZ及输出目录。") }
                try await PhotoLightingCheck.runHDR(photoURL: URL(fileURLWithPath: arguments[2]),
                                                     filmURL: URL(fileURLWithPath: arguments[3]),
                                                     output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-photo-shadow-check":
                guard (3...4).contains(arguments.count) else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-shadow-check <output-directory> [depth.heic]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoShadowCheck.run(outputDirectory: URL(fileURLWithPath: arguments[2]),
                                                depthPhoto: arguments.dropFirst(3).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-photo-receiver-check":
                guard (3...4).contains(arguments.count) else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-receiver-check <output-directory> [depth.heic]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoReceiverCheck.run(outputDirectory: URL(fileURLWithPath: arguments[2]),
                                                  depthPhoto: arguments.dropFirst(3).first.map { URL(fileURLWithPath: $0) })
            case "--offscreen-photo-set-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-set-check <PhotoSet.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoSetCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                            outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-transmission-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-transmission-check <Round_P_Open_Static.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoTransmissionCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                     outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-reflection-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-reflection-check <Round_P_Open_Static.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoReflectionCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                   outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-round-p-pink-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-round-p-pink-check <Round_P_Open_Static.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoRoundPinkCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-membrane-shadow-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-membrane-shadow-check <Round_P_Open_Static.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoMembraneShadowCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                       outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-donut-camera-check":
                guard arguments.count == 4 || arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-camera-check <Donut.usdz> <output-directory> [<depth.heic>]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutCameraCheck.run(asset: URL(fileURLWithPath: arguments[2]),
                                               output: URL(fileURLWithPath: arguments[3]),
                                               depthPhoto: arguments.count == 5 ? URL(fileURLWithPath: arguments[4]) : nil)
            case "--offscreen-donut-rigid-contact-check":
                guard arguments.count == 7 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-rigid-contact-check <Donut.usdz> <rod.usdz> <ExactTracks.json> <ContactPads.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutRigidContactCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                    rod: URL(fileURLWithPath: arguments[3]),
                                                    tracks: URL(fileURLWithPath: arguments[4]),
                                                    platform: URL(fileURLWithPath: arguments[5]),
                                                    output: URL(fileURLWithPath: arguments[6]))
            case "--offscreen-donut-imported-membrane-check":
                guard arguments.count == 6 || arguments.count == 7 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-imported-membrane-check <Donut.usdz> <rod.usdz> <ExactTracks.json> <output-directory> [TwoStage-r866.json]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutImportedMembraneCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                         rod: URL(fileURLWithPath: arguments[3]),
                                                         tracks: URL(fileURLWithPath: arguments[4]),
                                                         output: URL(fileURLWithPath: arguments[5]),
                                                         evidence: arguments.count == 7 ? URL(fileURLWithPath: arguments[6]) : nil)
            case "--offscreen-donut-wide-hold-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-wide-hold-check <Donut.usdz> <press.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutAirChamberCheck.runWideHold(donut: URL(fileURLWithPath: arguments[2]),
                                                          press: URL(fileURLWithPath: arguments[3]),
                                                          output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-donut-air-chamber-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-donut-air-chamber-check <Donut.usdz> <press.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await DonutAirChamberCheck.run(donut: URL(fileURLWithPath: arguments[2]),
                                                  press: URL(fileURLWithPath: arguments[3]),
                                                  output: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-surface-observation-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-surface-observation-check <Round.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SurfaceObservationCheck.run(asset: URL(fileURLWithPath: arguments[2]),
                                                      output: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-surface-anchor-check":
                guard arguments.count == 3 else {
                    throw OffscreenCheck(step: "expected --offscreen-surface-anchor-check <Donut.usdz>")
                }
                try await SceneViewport.runSurfaceAnchorCheck(asset: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-photo-area-light-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-area-light-check <Round_P_Open_Static.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoAreaLightCheck.run(modelURL: URL(fileURLWithPath: arguments[2]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-photo-ground-light-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-photo-ground-light-check <input-directory> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await PhotoGroundLightCheck.run(inputDirectory: URL(fileURLWithPath: arguments[2]),
                                                    outputDirectory: URL(fileURLWithPath: arguments[3]))
            case "--offscreen-check":
                guard arguments.count == 3 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-check <snapshot.png>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneViewport.runOffscreenCheck(snapshotURL: URL(fileURLWithPath: arguments[2]))
            case "--offscreen-import-check":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-import-check <ContactPads.usdz> <snapshot.png>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneViewport.runOffscreenImportCheck(
                    modelURL: URL(fileURLWithPath: arguments[2]), snapshotURL: URL(fileURLWithPath: arguments[3])
                )
            case "--offscreen-imported-balloon-check", "--offscreen-static-balloon-import-check":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox \(arguments[1]) <asset.usdz> <reference.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await ImportedBalloonCheck.run(asset: URL(fileURLWithPath: arguments[2]),
                                                   reference: URL(fileURLWithPath: arguments[3]),
                                                   outputDirectory: URL(fileURLWithPath: arguments[4]),
                                                   staticOnly: arguments[1] == "--offscreen-static-balloon-import-check")
            case "--offscreen-scene-document-save":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-document-save <Heart.usdz> <scene.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneDocumentCheck.save(asset: URL(fileURLWithPath: arguments[2]),
                                                  sceneFile: URL(fileURLWithPath: arguments[3]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-scene-document-reopen":
                guard arguments.count == 4 || (arguments.count == 5 && arguments[4] == "--expect-missing") else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-document-reopen <scene.json> <output-directory> [--expect-missing]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneDocumentCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                    outputDirectory: URL(fileURLWithPath: arguments[3]),
                                                    expectMissing: arguments.count == 5)
            case "--offscreen-scene-photo-save":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-photo-save <depth.heic> <scene.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await ScenePhotoDocumentCheck.save(photoURL: URL(fileURLWithPath: arguments[2]),
                                                       sceneFile: URL(fileURLWithPath: arguments[3]),
                                                       outputDirectory: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-scene-photo-reopen":
                guard arguments.count == 4 || (arguments.count == 5 && arguments[4] == "--expect-missing") else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-photo-reopen <scene.json> <output-directory> [--expect-missing]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await ScenePhotoDocumentCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                         outputDirectory: URL(fileURLWithPath: arguments[3]),
                                                         expectMissing: arguments.count == 5)
            case "--offscreen-scene-lighting-save":
                guard arguments.count == 5 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-lighting-save <photo.png> <scene.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneLightingDocumentCheck.save(photoURL: URL(fileURLWithPath: arguments[2]),
                                                           sceneFile: URL(fileURLWithPath: arguments[3]),
                                                           outputDirectory: URL(fileURLWithPath: arguments[4]))
            case "--offscreen-scene-lighting-reopen":
                guard arguments.count == 4 || (arguments.count == 5 && arguments[4] == "--expect-wrong-photo") else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-lighting-reopen <scene.json> <output-directory> [--expect-wrong-photo]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneLightingDocumentCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                             outputDirectory: URL(fileURLWithPath: arguments[3]),
                                                             expectWrongPhoto: arguments.count == 5)
            case "--offscreen-scene-area-light-save":
                guard arguments.count == 6 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-area-light-save <Round.usdz> <photo.png> <project.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneAreaLightDocumentCheck.save(model: URL(fileURLWithPath: arguments[2]), photo: URL(fileURLWithPath: arguments[3]),
                                                          project: URL(fileURLWithPath: arguments[4]), output: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-scene-area-light-reopen":
                guard arguments.count == 4 || (arguments.count == 5 && arguments[4] == "--expect-wrong-photo") else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-area-light-reopen <project.json> <output-directory> [--expect-wrong-photo]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneAreaLightDocumentCheck.reopen(project: URL(fileURLWithPath: arguments[2]), output: URL(fileURLWithPath: arguments[3]),
                                                            wrongPhoto: arguments.count == 5)
            case "--offscreen-project-checkpoint-save":
                guard arguments.count == 6 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-project-checkpoint-save <prop.usdz> <avatar.vrm> <project.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await ProjectCheckpointCheck.save(modelURL: URL(fileURLWithPath: arguments[2]),
                                                       vrmURL: URL(fileURLWithPath: arguments[3]),
                                                       sceneFile: URL(fileURLWithPath: arguments[4]),
                                                       outputDirectory: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-project-checkpoint-reopen":
                let expectWrongUSDZ = arguments.count == 5 && arguments[4] == "--expect-wrong-usdz"
                let relinkUSDZ = arguments.count == 6 && arguments[4] == "--relink-physical-usdz"
                guard arguments.count == 4 || expectWrongUSDZ || relinkUSDZ else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-project-checkpoint-reopen <project.json> <output-directory> [--expect-wrong-usdz | --relink-physical-usdz <exact-usdz-copy>]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await ProjectCheckpointCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                         outputDirectory: URL(fileURLWithPath: arguments[3]),
                                                         expectWrongUSDZ: expectWrongUSDZ || relinkUSDZ,
                                                         exactRelinkURL: relinkUSDZ ? URL(fileURLWithPath: arguments[5]) : nil)
            case "--offscreen-scene-vrm-save":
                guard arguments.count == 7 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-vrm-save <Twist.vrm> <prop.usdz> <photo.heic> <scene.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneVRMDocumentCheck.save(vrmURL: URL(fileURLWithPath: arguments[2]),
                                                      usdzURL: URL(fileURLWithPath: arguments[3]),
                                                      photoURL: URL(fileURLWithPath: arguments[4]),
                                                      sceneFile: URL(fileURLWithPath: arguments[5]),
                                                      outputDirectory: URL(fileURLWithPath: arguments[6]))
            case "--offscreen-scene-vrm-reopen":
                guard arguments.count == 4 || (arguments.count == 5 && arguments[4] == "--expect-missing") else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-vrm-reopen <scene.json> <output-directory> [--expect-missing]\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneVRMDocumentCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                        outputDirectory: URL(fileURLWithPath: arguments[3]),
                                                        expectMissing: arguments.count == 5)
            case "--offscreen-scene-resource-relink":
                guard arguments.count == 6 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-resource-relink <scene.json> <wrong.usdz> <replacement.usdz> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneRelinkCheck.relink(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                  wrongURL: URL(fileURLWithPath: arguments[3]),
                                                  replacementURL: URL(fileURLWithPath: arguments[4]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[5]))
            case "--offscreen-scene-resource-reopen":
                guard arguments.count == 4 else {
                    FileHandle.standardError.write(Data("Usage: BalloonBox --offscreen-scene-resource-reopen <scene.json> <output-directory>\n".utf8))
                    exit(EXIT_FAILURE)
                }
                try await SceneRelinkCheck.reopen(sceneFile: URL(fileURLWithPath: arguments[2]),
                                                  outputDirectory: URL(fileURLWithPath: arguments[3]))
            default:
                BalloonBoxApp.main()
            }
        } catch {
            FileHandle.standardError.write(Data("BalloonBox check failed: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}

struct BalloonBoxApp: App {
    @NSApplicationDelegateAdaptor(WorkspaceDocumentOpenEvents.self) private var documentOpenEvents

    var body: some Scene {
        Window("BalloonBox", id: "workspace") {
            BalloonWorkspaceView(documentOpenEvents: documentOpenEvents)
                .frame(minWidth: 850, minHeight: 560)
        }
        .defaultSize(width: 1200, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            WorkspaceUndoCommands()
            WorkspaceFocusCommands()
            WorkspaceProjectFileCommands()
        }

        Settings {
            WorkspaceNavigationSettings()
        }
    }
}
