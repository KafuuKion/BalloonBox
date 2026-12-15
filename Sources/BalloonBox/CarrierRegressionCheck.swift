#if BALLOONBOX_OFFSCREEN
import Foundation
import simd

/// The asset-gated carrier paths that share contact and membrane code with the generic shell:
/// the Donut P r866 open local press, sealed air chamber and two-pad trial, and the Round Normal H
/// paired-wall force and anchor. The 24 mm press and the two pads are boxes written as GLB into the
/// output directory; the rod and both balloons are the user's files. Expected numbers are the
/// recorded Donut chamber values (Experiments/FiniteTriangleContact) and the 2 mm Round preview.
@MainActor
enum CarrierRegressionCheck {
    private static let step: Float = 1 / 120
    private static let centre: SIMD3<Float> = [0, 1.15, 0]
    /// The ring plane of the Donut's centred frame, where the hole is narrowest.
    private static let ringY = 0.012002505
    private static let tubeX = 0.0175
    private static let identity = simd_quatd(angle: 0, axis: [0, 1, 0])

    static func run(output: URL, donut: URL, rod: URL, roundNormal: URL?, widePad: URL?) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let press = output.appendingPathComponent("press-24mm.glb")
        let pad = output.appendingPathComponent("pad-10x10x4mm.glb")
        try writeBox(half: [0.012, 0.012, 0.012], to: press)
        try writeBox(half: [0.005, 0.005, 0.002], to: pad)
        try await rodPress(donut: donut, rod: rod, output: output)
        try await chamber(donut: donut, press: press, output: output)
        try await twoPads(donut: donut, pad: pad, output: output)
        if let roundNormal {
            try await round(roundNormal, box: pad, output: output)
            if let widePad {
                try await heldPad(round: roundNormal, widePad: widePad)
            } else {
                print("Round Normal held pad: no WidePad given; skipped")
            }
        }
        print("BalloonBox carrier regression check passed")
    }

    // MARK: Donut open press, BX-23 and BX-38 with the rod

    private static func rodPress(donut: URL, rod: URL, output: URL) async throws {
        let scene = emptyScene()
        let (id, _) = try await loadDonut(scene, donut)
        let rodID = try await scene.importModel(from: rod)
        let shell = try value(rigidContact(scene, id), "the Donut's contact index")
        let rodShape = try value(rigidContact(scene, rodID), "the rod's contact index")
        try require(simd_distance(try object(scene, rodID).size, [0.004, 0.004, 0.014]) < 1e-6, "a 4 × 14 mm rod")
        func overlaps(_ local: SIMD3<Double>) -> Bool {
            shell.hasPlacementPenetration(with: rodShape, obstacleOrigin: local, obstacleRotation: identity)
        }
        func world(_ local: SIMD3<Double>) -> SIMD3<Float> { centre + SIMD3<Float>(local) }
        func surface() -> ImportedMembraneSurface? { scene.importedMembraneSurfaces[id] }

        // Independent geometry: where the rod (long axis Z) first meets the hole wall along +X.
        let wall = try tangent(from: 0, to: 0.02) { overlaps([$0, ringY, 0]) }
        func through(_ x: Double, _ sample: Int) -> SIMD3<Double> { [x, ringY, -0.03 + 0.06 * Double(sample) / 120] }
        let offsetX = wall + 0.0001
        let expectedOnset = try value((0...120).first { overlaps(through(offsetX, $0)) }, "the offset path meets the wall")

        scene.setImportedMembrane(true, for: id)
        scene.setPosition(world(through(0, 60)), for: rodID)
        scene.isPaused = false
        try require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty, "BX-23: a rod in the central hole is no crossing")
        for sample in 0...120 {
            scene.setPosition(world(through(0, sample)), for: rodID)
            scene.advance(by: step)
            try require(surface() == nil, "the through-hole pass leaves the membrane at rest (sample \(sample))")
        }
        var onset: Int?
        var anchors: [SIMD3<Double>] = []
        for sample in 0...60 {
            scene.setPosition(world(through(offsetX, sample)), for: rodID)
            scene.advance(by: step)
            if let pressed = surface() {
                onset = onset ?? sample
                anchors.append(pressed.anchor)
            }
        }
        let slide = simd_distance(anchors.first ?? .zero, anchors.last ?? .zero)
        try require(onset == expectedOnset && anchors.count == 61 - expectedOnset && slide > 0.0005,
                    "the open press starts at the first real overlap (\(String(describing: onset)) vs \(expectedOnset)) and follows the rod")
        print("Donut open press: onset sample \(expectedOnset), anchor slid \(fmt(slide * 1e3)) mm, peak \(fmt((surface()?.amplitude ?? 0) * 1e6)) µm")

        // BB-D24: the rod left where the running press reached resumes in place after pausing, undo and
        // reopening, though the single patch only clears vertices and face centres and the curved rod
        // still crosses its triangles. On the 1 mm track the 9 mm line contact outruns the 3 mm patch.
        try await resumesInPlace(scene, balloon: id, rod: rodID, deeper: world(through(offsetX + 0.0001, 60)),
                                 output: output, name: "0.1 mm")
        let clear = world([0.1, ringY, 0])
        scene.setPosition(clear, for: rodID)
        for _ in 0..<120 { scene.advance(by: step) }
        try require(surface() == nil, "withdrawing the rod returns the rest membrane")
        let wideX = wall + 0.001
        for sample in 0...60 {
            scene.setPosition(world(through(wideX, sample)), for: rodID)
            scene.advance(by: step)
        }
        try require(surface() != nil && !scene.isPaused, "the rod presses along the 1 mm track while running")
        print("Donut 1 mm track: peak \(fmt((surface()?.amplitude ?? 0) * 1e6)) µm")
        try await resumesInPlace(scene, balloon: id, rod: rodID, deeper: world(through(wideX + 0.0001, 60)),
                                 output: output, name: "1 mm")

        // BX-38: a rod out of physics stops pressing and is never a crossing; back in physics it is one again.
        scene.setPosition(world(through(offsetX, 60)), for: rodID)
        for _ in 0..<30 { scene.advance(by: step) }
        try require(surface() != nil, "the rod presses again")
        scene.setPhysicsEnabled(false, for: rodID)
        for _ in 0..<120 { scene.advance(by: step) }
        try require(surface() == nil, "BX-38: the rod out of physics no longer presses")
        let deep = world([wall + 0.003, ringY, 0])
        scene.isPaused = true
        scene.setPosition(deep, for: rodID)
        scene.isPaused = false
        try require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty, "BX-38: a rod out of physics 3 mm deep blocks nothing")
        scene.isPaused = true
        scene.setPhysicsEnabled(true, for: rodID)
        scene.isPaused = false
        try require(scene.isPaused && scene.penetrationHighlightIDs == [id, rodID] && scene.physicsHold?.blocksResume == true &&
                    scene.workspaceObject(rodID)?.position == deep,
                    "BX-23: back in physics the same pose is a crossing, highlighted on both, blocking resume, pose kept")
        scene.setPosition(clear, for: rodID)
        scene.isPaused = false
        try require(!scene.isPaused && scene.placementPenetrationIDs.isEmpty, "moving the rod clear allows resume")
    }

    /// The rod presses while running. Saved with half a step pending, the reopened press resumes with the
    /// rod in place and steps like the running scene. Paused in place it is still that press; pushed 0.1 mm
    /// deeper it is a crossing (BX-23), also after reopening, until undone or moved back.
    private static func resumesInPlace(_ scene: SceneState, balloon id: UUID, rod: UUID, deeper: SIMD3<Float>,
                                       output: URL, name: String) async throws {
        let held = try value(scene.workspaceObject(rod)?.position, "the rod's running pose")
        scene.advance(by: step / 2)
        let file = output.appendingPathComponent("donut-rod-\(name.filter(\.isNumber)).bbproj")
        try scene.makeDocument(includingCheckpoint: true).write(to: file)
        let reopened = emptyScene()
        try await reopened.open(SceneDocument.read(from: file))
        try require(reopened.isPaused && scene.importedMembraneSurfaces[id] != nil &&
                    reopened.importedMembraneSurfaces[id] == scene.importedMembraneSurfaces[id] &&
                    reopened.penetrationHighlightIDs.isEmpty,
                    "\(name): reopening restores the pressed Donut, paused and not flagged")
        reopened.isPaused = false
        try require(!reopened.isPaused, "\(name): the reopened press resumes with the rod in place")
        for tick in 0..<30 {
            for state in [scene, reopened] { state.advance(by: tick == 0 ? step / 2 : step) }
            try require(reopened.importedMembraneSurfaces[id] == scene.importedMembraneSurfaces[id],
                        "\(name): the reopened press continues alike at step \(tick)")
        }
        try require(reopened.makeDocument(includingCheckpoint: true).checkpoint ==
                    scene.makeDocument(includingCheckpoint: true).checkpoint, "\(name): both keep the same running press")

        scene.isPaused = true
        scene.recheckPlacementWithoutReuse()
        try require(scene.penetrationHighlightIDs.isEmpty, "\(name): pausing leaves the running press unflagged")
        let pressed = scene.historyState()
        scene.setPosition(deeper, for: rod)
        scene.isPaused = false
        try require(scene.isPaused && scene.penetrationHighlightIDs == [id, rod] && scene.physicsHold?.blocksResume == true,
                    "\(name): a paused push 0.1 mm deeper is highlighted on both and blocks resume")
        let deepFile = output.appendingPathComponent("donut-rod-\(name.filter(\.isNumber))-deeper.bbproj")
        try scene.makeDocument(includingCheckpoint: true).write(to: deepFile)
        let deep = emptyScene()
        try await deep.open(SceneDocument.read(from: deepFile))
        deep.isPaused = false
        try require(deep.isPaused && deep.penetrationHighlightIDs == [id, rod], "\(name): reopened, the deeper push still blocks resume")
        scene.restoreHistory(pressed, camera: scene.editorCamera)
        try require(scene.revalidatePlacementAfterHistoryRestore().isEmpty && scene.workspaceObject(rod)?.position == held,
                    "\(name): undoing the paused push restores the running press, unflagged")
        scene.setPosition(deeper, for: rod)
        scene.recheckPlacementWithoutReuse()
        try require(scene.penetrationHighlightIDs == [id, rod], "\(name): the paused push is flagged again")
        scene.setPosition(held, for: rod)
        scene.isPaused = false
        try require(!scene.isPaused, "\(name): moved back to its running pose, the rod resumes in place")
        for _ in 0..<30 { scene.advance(by: step) }
        try require(scene.importedMembraneSurfaces[id] != nil && !scene.isPaused, "\(name): the press keeps running")
        print("Donut \(name) track: paused, undone and reopened in place resume; 0.1 mm deeper blocks resume")
    }

    // MARK: Donut sealed air chamber with the 24 mm press

    private static func chamber(donut: URL, press: URL, output: URL) async throws {
        let scene = emptyScene()
        let (id, rest) = try await loadDonut(scene, donut)
        let toolID = try await scene.importModel(from: press)
        func tool(_ x: Double) -> SIMD3<Float> { centre + SIMD3<Float>(SIMD3(x, ringY, 0)) }
        scene.setPosition(tool(0.045), for: toolID)
        scene.setImportedMembrane(true, for: id)
        let ready = try scene.makeDocument(includingCheckpoint: true)
        func hold() {
            scene.isPaused = false
            for tick in 1...20 {
                scene.setPosition(tool(0.045 - 0.006 * Double(tick) / 20), for: toolID)
                scene.advance(by: step)
            }
            for _ in 0..<52 { scene.advance(by: step) }
            scene.isPaused = true
        }
        let far = try value(rest.positions.indices.min { rest.positions[$0].x < rest.positions[$1].x }, "the far wall")
        func farOutward() -> Double {
            let moved = scene.importedMembraneSurfaces[id]?.edits.last { $0.index == far }?.position ?? rest.positions[far]
            return Double(rest.positions[far].x - moved.x)
        }

        hold()
        let openPress = scene.importedMembraneSurfaces[id]?.amplitude ?? 0
        try require(scene.setImportedAirChamberSealed(true, for: id), "seal the open press at its current volume")
        let open = try value(scene.importedAirState(for: id), "the open pressed volume")
        try await scene.open(ready)
        try require(scene.setImportedAirChamberSealed(true, for: id), "seal the chamber at rest")
        let charge = try value(scene.importedAirState(for: id), "the sealed rest volume")
        hold()
        let sealed = try value(scene.importedAirState(for: id), "the sealed pressed state")
        let sealedPress = scene.importedMembraneSurfaces[id]?.amplitude ?? 0
        let outward = farOutward()
        print("Donut chamber: rest \(fmt(charge.volume * 1e6, 6)) mL; open \(fmt(open.volume * 1e6, 6)) mL; sealed " +
              "\(fmt(sealed.volume * 1e6, 6)) mL at +\(fmt(sealed.gaugePressure, 1)) Pa, far wall +\(fmt(outward * 1e3, 4)) mm; " +
              "local press \(fmt(openPress * 1e3, 6)) / \(fmt(sealedPress * 1e3, 6)) mm")
        // Recorded 2026-11-26: 45.573563, 44.942053 and 45.257533 mL, +0.708 kPa, 1.740 mm far, 2.280 mm local.
        try require(abs(charge.volume * 1e6 - 45.573563) < 1e-6 && abs(open.volume * 1e6 - 44.942053) < 1e-6 &&
                    abs(sealed.volume * 1e6 - 45.257533) < 1e-6 && abs(sealed.gaugePressure - 708) < 1 &&
                    abs(outward * 1e3 - 1.740) < 1e-3 && abs(openPress * 1e3 - 2.280) < 1e-3 && sealedPress == openPress,
                    "the open and sealed chamber keep their recorded volumes, pressure and far-wall motion")
        try require(scene.workspaceObject(id)?.position == centre, "the Donut centre stays fixed")

        // A paused edit of the press, saved as a sealed checkpoint, continues identically after reopening.
        scene.setPosition(tool(0.0393), for: toolID)
        let file = output.appendingPathComponent("donut-sealed-chamber.bbproj")
        try scene.makeDocument(includingCheckpoint: true).write(to: file)
        scene.isPaused = false
        scene.advance(by: step)
        scene.isPaused = true
        let next = try scene.makeDocument(includingCheckpoint: true)
        let reopened = emptyScene()
        try await reopened.open(SceneDocument.read(from: file))
        try require(reopened.isPaused && reopened.importedAirChamberIsSealed(for: id) &&
                    reopened.importedAirState(for: id) == sealed, "reopen the sealed gas state")
        reopened.isPaused = false
        reopened.advance(by: step)
        reopened.isPaused = true
        try require(reopened.makeDocument(includingCheckpoint: true).checkpoint == next.checkpoint &&
                    reopened.importedMembraneSurfaces[id] == scene.importedMembraneSurfaces[id],
                    "the reopened sealed chamber takes the same next step")
        scene.setPosition(tool(0.045), for: toolID)
        scene.isPaused = false
        for _ in 0..<96 { scene.advance(by: step) }
        let released = try value(scene.importedAirState(for: id), "the released chamber")
        try require(abs(released.volume - (charge.chargeVolume ?? 0)) < 1e-10 && abs(released.gaugePressure) < 1,
                    "releasing the press returns to the trapped volume")
    }

    // MARK: Donut two-pad trial, sealed opposed press

    private static func twoPads(donut: URL, pad: URL, output: URL) async throws {
        let scene = emptyScene()
        let (id, _) = try await loadDonut(scene, donut)
        let pads = [try await scene.importModel(from: pad), try await scene.importModel(from: pad)]
        let shell = try value(rigidContact(scene, id), "the Donut's contact index")
        let padShape = try value(rigidContact(scene, pads[0]), "the pad's contact index")
        let face = try tangent(from: 0.05, to: 0) {
            shell.hasPlacementPenetration(with: padShape, obstacleOrigin: [tubeX, ringY, $0], obstacleRotation: identity)
        }
        func pose(_ index: Int, gap: Double) -> SIMD3<Float> {
            centre + SIMD3<Float>(SIMD3(tubeX, ringY, (index == 0 ? 1 : -1) * (face + gap)))
        }
        for index in pads.indices { scene.setPosition(pose(index, gap: 0.001), for: pads[index]) }
        scene.setImportedMembrane(true, for: id)
        try require(scene.configureDoublePressTrial(for: id, tools: pads), "bind both pads to the two-pad trial")
        scene.isPaused = false
        try require(!scene.isPaused, "start the trial from clear pads")

        func move(_ which: [Int], gap: Double) {
            let starts = which.map { scene.workspaceObject(pads[$0])?.position ?? .zero }
            for tick in 1...20 {
                for (index, start) in zip(which, starts) {
                    let end = pose(index, gap: gap)
                    scene.setPosition(tick == 20 ? end : start + Float(tick) / 20 * (end - start), for: pads[index])
                }
                scene.advance(by: step)
            }
        }
        func tick(_ count: Int) { for _ in 0..<count { scene.advance(by: step) } }
        func sides() -> [Int] {
            let trial = scene.doublePressPrototype(for: id)
            return pads.map { trial?.presses[$0]?.surface?.edits.count ?? 0 }
        }
        func anchorsOpposed() -> Bool {
            let trial = scene.doublePressPrototype(for: id)
            return (trial?.presses[pads[0]]?.checkpoint.anchor?.z ?? 0) > 0 && (trial?.presses[pads[1]]?.checkpoint.anchor?.z ?? 0) < 0
        }
        move([0], gap: -0.0001); tick(72)
        let alone = sides()
        move([1], gap: -0.0001); tick(96)
        let both = sides()
        let disjoint = scene.doublePressPrototype(for: id)?.hasOverlappingEdits == false && anchorsOpposed()
        // Both pads held where the running trial left them: pausing is no crossing, physics resumes in place.
        scene.isPaused = true
        scene.recheckPlacementWithoutReuse()
        let heldFlags = scene.penetrationHighlightIDs
        scene.isPaused = false
        try require(heldFlags.isEmpty && !scene.isPaused, "two pads held in place pause and resume (flagged \(heldFlags.count))")
        move([0], gap: 0.001); tick(132)
        let remaining = sides()
        move([1], gap: 0.001); tick(132)
        print("Donut two pads: first alone \(alone), both \(both), first released \(remaining), rest \(sides())")
        try require(alone[0] > 0 && alone[1] == 0 && both.allSatisfy { $0 > 0 } && disjoint &&
                    remaining[0] == 0 && remaining[1] > 0 && sides() == [0, 0],
                    "two pads press opposite walls independently and release one at a time")

        // Sealed: both pads compress the trapped air; save mid-rebound and continue identically.
        scene.isPaused = true
        try require(scene.setImportedAirChamberSealed(true, for: id, requireJointTrial: true), "seal the two-pad trial at rest")
        scene.isPaused = false
        move([0, 1], gap: -0.0001); tick(96)
        let squeezed = try value(scene.importedAirState(for: id), "the sealed two-pad state")
        print("Donut sealed two pads: \(fmt(squeezed.volume * 1e6, 6)) mL at +\(fmt(squeezed.gaugePressure, 3)) Pa")
        try require(squeezed.gaugePressure > 0 && squeezed.volume < (squeezed.chargeVolume ?? 0),
                    "both pads raise the sealed pressure")
        scene.setPhysicsEnabled(false, for: pads[0])
        tick(132)
        let singlyLoaded = sides()
        try require(singlyLoaded[0] == 0 && singlyLoaded[1] > 0 && scene.importedAirChamberIsSealed(for: id),
                    "leaving physics unloads only the disabled pad and keeps the chamber sealed")
        scene.setPhysicsEnabled(true, for: pads[0])
        tick(96)
        try require(sides().allSatisfy { $0 > 0 }, "the pad rejoins its original sealed trial")
        move([0, 1], gap: 0.001); tick(1)
        scene.advance(by: step / 2)
        let file = output.appendingPathComponent("donut-sealed-two-pads.bbproj")
        try scene.makeDocument(includingCheckpoint: true).write(to: file)
        scene.advance(by: step / 2)
        let reopened = emptyScene()
        try await reopened.open(SceneDocument.read(from: file))
        reopened.isPaused = false
        try require(!reopened.isPaused, "resume the reopened two-pad rebound")
        reopened.advance(by: step / 2)
        try require(reopened.importedAirState(for: id) == scene.importedAirState(for: id) &&
                    reopened.importedMembraneSurfaces[id] == scene.importedMembraneSurfaces[id] &&
                    reopened.makeDocument(includingCheckpoint: true).checkpoint == scene.makeDocument(includingCheckpoint: true).checkpoint,
                    "the reopened sealed two-pad rebound continues exactly")
        try await checkBoundPadEdits(in: reopened, balloon: id, pads: pads)
    }

    /// The last press state is still rebounding. Exiting physics pauses this pad only.
    /// Releasing its fixed pose ends the assignment. Both edits must round-trip independently.
    private static func checkBoundPadEdits(in scene: SceneState, balloon: UUID, pads: [UUID]) async throws {
        scene.isPaused = true
        let photo = PhotoBackground(), panels = WorkspacePanelActions()
        scene.installActionHistory(photography: photo, panels: panels)
        let history = try value(scene.sceneHistory, "the two-pad history")
        let before = try scene.makeDocument(includingCheckpoint: true)
        func check(_ state: SceneState, fixed: Bool, enabled: Bool, bound: Bool) throws {
            let pad = try object(state, pads[0])
            let other = try object(state, pads[1])
            let owner = try object(state, balloon)
            let assignments = state.doublePressTrialToolIDs(for: balloon)
            try require(pad.fixed == fixed && pad.physicsEnabled == enabled && other.fixed && other.physicsEnabled &&
                        owner.fixed && owner.physicsEnabled && assignments == (bound ? pads : []),
                        "the untouched pad and balloon keep their switches through edit and restore")
        }
        func reopen() async throws -> SceneState {
            let data = try scene.makeDocument(includingCheckpoint: true).encodedJSON()
            let restored = emptyScene()
            try await restored.open(try JSONDecoder().decode(SceneDocument.self, from: data))
            return restored
        }
        scene.editPhysicsEnabled(false, for: pads[0])
        try check(scene, fixed: true, enabled: false, bound: true)
        let off = try await reopen()
        try check(off, fixed: true, enabled: false, bound: true)
        try await history.undo()
        try check(scene, fixed: true, enabled: true, bound: true)
        scene.editFixed(false, for: pads[0])
        try check(scene, fixed: false, enabled: true, bound: false)
        let released = try await reopen()
        try check(released, fixed: false, enabled: true, bound: false)
        try await history.undo()
        try check(scene, fixed: true, enabled: true, bound: true)
        try require(before.checkpoint == scene.makeDocument(includingCheckpoint: true).checkpoint,
                    "undoing a pad release restores the original chamber and both presses")
        try await history.redo()
        try check(scene, fixed: false, enabled: true, bound: false)
    }

    // MARK: Round Normal H paired-wall force and anchor

    private static func round(_ url: URL, box: URL, output: URL) async throws {
        let scene = emptyScene()
        let id = try await scene.importModel(from: url, asBalloon: true)
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind, model.isExactRoundNormalCarrier else {
            print("Round Normal: not the pinned H carrier (\(RoundNormalH.carrierSHA256.prefix(8))…); skipped")
            return
        }
        scene.setPosition(centre, for: id)
        let balloon = try object(scene, id)
        let rest = try value(SceneState.balloonShell(for: balloon)?.surface.mesh, "the Round shell")
        let half = balloon.size / 2
        scene.selection = id
        func pick(from origin: SIMD3<Float>, along direction: SIMD3<Float>) async throws -> WorkspaceSurfacePicker.Hit {
            let hit = try value(await WorkspaceSurfacePicker.pick(in: scene, origin: origin, direction: direction, visibleIDs: [id]),
                                "pick the Round's outer wall")
            try require(hit.objectID == id, "the pick lands on the Round")
            return hit
        }
        func peak() -> Double {
            (scene.importedMembraneSurfaces[id]?.edits ?? []).reduce(0) {
                max($0, Double(simd_distance($1.position, rest.positions[$1.index])))
            }
        }
        /// Both walls take one displacement and the mouth roll stays authored.
        func pairedWallsAgree() -> Bool {
            var moved: [Int: SIMD3<Float>] = [:]
            for edit in scene.importedMembraneSurfaces[id]?.edits ?? [] {
                moved[edit.index] = edit.position - rest.positions[edit.index]
            }
            return !moved.isEmpty && moved.allSatisfy { index, shift in
                guard let outer = RoundNormalBodyPairing.outerVertex(forPaired: index),
                      let inner = RoundNormalBodyPairing.innerVertex(forOuter: outer) else { return false }
                return simd_distance(moved[outer] ?? .zero, shift) < 1e-7 && simd_distance(moved[inner] ?? .zero, shift) < 1e-7
            }
        }

        let forceHit = try await pick(from: centre + [-half.x - 0.05, 0, 0], along: [1, 0, 0])
        try require(scene.stageImportedSurfaceForcePick(forceHit), "stage a force on the outer wall")
        let forcePick = try value(scene.pendingSurfaceForcePick, "the staged Round force point")
        try require(scene.setImportedSurfaceForce(.init(anchor: forcePick.anchor, footprint: .roundPreview,
                                                        localDirection: forcePick.frame.localInward,
                                                        load: .roundPeakMetres(0.002)), on: id), "apply the 2 mm Round force")
        scene.clearImportedSurfaceForcePick(on: id)
        scene.isPaused = false
        for _ in 0..<240 { scene.advance(by: step) }
        let pushed = peak()
        try require(abs(pushed - 0.002) < 1e-5 && pairedWallsAgree(), "the Round force reaches 2 mm on both walls (\(pushed))")

        // BX-38: a box over the force area stops it only while it takes part in physics.
        let boxID = try await scene.importModel(from: box)
        scene.setPosition(SIMD3<Float>(forceHit.point), for: boxID)
        for _ in 0..<240 { scene.advance(by: step) }
        let blocked = peak()
        scene.setPhysicsEnabled(false, for: boxID)
        for _ in 0..<240 { scene.advance(by: step) }
        let freed = peak()
        print("Round force: \(fmt(pushed * 1e3, 4)) mm; box in physics \(fmt(blocked * 1e3, 4)) mm; out of physics \(fmt(freed * 1e3, 4)) mm")
        try require(blocked < 1e-4 && abs(freed - 0.002) < 1e-5, "BX-38: only a box in physics covers the Round force")
        scene.isPaused = true
        scene.isPaused = false
        try require(!scene.isPaused, "BX-38: the crossing box out of physics blocks nothing")
        scene.isPaused = true
        scene.setPhysicsEnabled(true, for: boxID)
        scene.isPaused = false
        try require(scene.isPaused && scene.penetrationHighlightIDs == [id, boxID], "BX-23: back in physics the box blocks resume")
        scene.removeObjectFromScene(boxID)
        scene.selection = id

        // An anchor on the front wall pulled 1 mm out holds its material point on the target.
        let anchorHit = try await pick(from: centre + [0, 0, half.z + 0.05], along: [0, 0, -1])
        try require(scene.addSurfaceAnchor(at: anchorHit), "add an anchor on the outer wall")
        let target = SIMD3<Double>(anchorHit.point) + [0, 0, 0.001]
        try require(scene.moveSurfaceAnchor(on: id, to: target), "pull the anchor 1 mm")
        let anchor = try value(scene.importedSurfaceAnchor(on: id), "the Round anchor")
        func residual(_ state: SceneState) -> Double {
            var positions: [Int: SIMD3<Float>] = [:]
            for edit in state.importedMembraneSurfaces[id]?.edits ?? [] { positions[edit.index] = edit.position }
            let source = anchor.source
            let point = (0..<3).reduce(SIMD3<Double>.zero) { sum, lane in
                sum + source.barycentric[lane] * SIMD3<Double>(positions[source.corners[lane]] ?? rest.positions[source.corners[lane]])
            }
            return simd_distance(point, SIMD3<Double>(target - SIMD3<Double>(centre)))
        }
        let anchored = residual(scene)
        print("Round anchor: material point \(fmt(anchored * 1e9, 2)) nm from its target; force \(fmt(peak() * 1e3, 4)) mm")
        try require(anchored < 1e-6 && pairedWallsAgree(), "the anchor holds its point with both walls together")

        // Save and reopen: the force and anchor continue alike.
        scene.isPaused = true
        let file = output.appendingPathComponent("round-force-anchor.bbproj")
        try scene.makeDocument(includingCheckpoint: true).write(to: file)
        let reopened = emptyScene()
        try await reopened.open(SceneDocument.read(from: file))
        try require(reopened.importedMembraneSurfaces[id] == scene.importedMembraneSurfaces[id],
                    "reopening restores the Round force and anchor")
        for state in [scene, reopened] {
            state.isPaused = false
            for _ in 0..<30 { state.advance(by: step) }
        }
        try require(reopened.importedMembraneSurfaces[id] == scene.importedMembraneSurfaces[id] && residual(reopened) < 1e-6,
                    "the reopened Round continues exactly")
    }

    // MARK: Round Normal H held by the original WidePad, in and out of physics (BX-38)

    /// The pad stands beside the Round's front-wall anchor, as in V20, and is dragged 0.5 mm past tangency
    /// along its wide-face normal while physics runs. In physics it holds a press; a pad or Round out of
    /// physics neither presses nor is pressed, and back in physics the same pose is a crossing (BX-23).
    private static func heldPad(round url: URL, widePad: URL) async throws {
        let scene = emptyScene()
        let roundID = try await scene.importModel(from: url, asBalloon: true)
        guard case .imported(let model)? = scene.workspaceObject(roundID)?.kind, model.isExactRoundNormalCarrier else {
            print("Round Normal held pad: not the pinned H carrier; skipped")
            return
        }
        let padID = try await scene.importModel(from: widePad)
        guard case .imported(let padModel)? = scene.workspaceObject(padID)?.kind,
              padModel.sceneResource?.sha256 == RoundPadRefinement.widePadSHA256 else {
            print("Round Normal held pad: not the original WidePad (\(RoundPadRefinement.widePadSHA256.prefix(8))…); skipped")
            return
        }
        scene.setPosition(centre, for: roundID)
        let balloon = try object(scene, roundID)
        let rest = try value(SceneState.balloonShell(for: balloon)?.surface.mesh, "the Round shell")
        scene.selection = roundID
        let hit = try value(await WorkspaceSurfacePicker.pick(in: scene, origin: centre + [0, 0, balloon.size.z / 2 + 0.05],
                                                              direction: [0, 0, -1], visibleIDs: [roundID]),
                            "pick the Round's front wall")
        try require(hit.objectID == roundID && scene.addSurfaceAnchor(at: hit), "anchor the Round's front wall")
        let anchored = scene.importedMembraneSurfaces[roundID]

        // The pad's -X edge 1 mm beside the anchor, its wide faces along Z; 0.5 mm clear of the front wall.
        let half = try object(scene, padID).size / 2
        let local = SIMD3<Double>(hit.point) - SIMD3<Double>(centre) + SIMD3(Double(half.x) + 0.001, 0, 0)
        let shell = try value(rigidContact(scene, roundID), "the Round's contact index")
        let padShape = try value(rigidContact(scene, padID), "the pad's contact index")
        let anchoredPositions = Dictionary((anchored?.edits ?? []).map { ($0.index, $0.position) }, uniquingKeysWith: { _, last in last })
        let tangentZ = try tangent(from: local.z + 0.02, to: local.z - 0.01) {
            shell.hasPlacementPenetration(with: padShape, obstacleOrigin: [local.x, local.y, $0], obstacleRotation: identity,
                                          positions: anchoredPositions)
        }
        func pad(_ push: Double) -> SIMD3<Float> { centre + SIMD3<Float>(SIMD3(local.x, local.y, tangentZ - push)) }
        let start = pad(-0.0005)
        scene.setPosition(start, for: padID)
        /// The outer wall's highest point under the pad's footprint, on the displayed (refined or coarse) surface.
        func frontZ() -> Double {
            let shown = scene.importedMembraneSurfaces[roundID]
            let mesh = shown?.roundPad?.displayedMesh() ?? shown?.deform(rest) ?? rest
            return mesh.positions.reduce(-Double.infinity) { top, point in
                abs(Double(point.x) - local.x) < Double(half.x) && abs(Double(point.y) - local.y) < Double(half.y)
                    ? max(top, Double(point.z)) : top
            }
        }
        let restFront = frontZ()
        func drag() async throws {
            scene.beginManipulation(for: padID)
            // Wait for the refinement that a pad placed beside the anchor prepares, as a user's pause would.
            let begun = ContinuousClock.now
            while scene.readyRoundPadRefinements[roundID] == nil, ContinuousClock.now - begun < .seconds(20) {
                try await Task.sleep(for: .milliseconds(20))
            }
            for event in 1...10 {
                scene.setPosition(pad(-0.0005 + 0.0001 * Double(event)), for: padID)
                scene.advance(by: step)
            }
            scene.endManipulation(for: padID)
            for _ in 0..<30 { scene.advance(by: step) }
        }
        func resumes() -> Bool {
            scene.isPaused = false
            return !scene.isPaused
        }

        scene.isPaused = false
        try await drag()
        let held = restFront - frontZ()
        try require(!scene.isPaused && scene.penetrationHighlightIDs.isEmpty && held > 0.0002,
                    "in physics the WidePad holds a press while running (\(held))")
        scene.setPhysicsEnabled(false, for: padID)
        scene.advance(by: step)
        try require(scene.importedMembraneSurfaces[roundID] == anchored && !scene.isPaused,
                    "BX-38: the held pad leaving physics releases the Round")
        scene.isPaused = true
        scene.setPhysicsEnabled(true, for: padID)
        try require(!resumes() && scene.penetrationHighlightIDs == [roundID, padID],
                    "BX-23: the pad back in physics inside the released Round blocks resume")
        scene.setPosition(start, for: padID)
        try require(resumes(), "moved clear, the pad lets physics resume")

        scene.setPhysicsEnabled(false, for: padID)
        try await drag()
        let padOut = restFront - frontZ()
        try require(scene.importedMembraneSurfaces[roundID] == anchored && !scene.isPaused && scene.penetrationHighlightIDs.isEmpty,
                    "BX-38: a WidePad out of physics presses nothing (\(padOut))")
        scene.isPaused = true
        scene.setPosition(start, for: padID)
        scene.setPhysicsEnabled(true, for: padID)
        try require(resumes(), "the pad rejoins physics clear of the Round")

        scene.setPhysicsEnabled(false, for: roundID)
        try await drag()
        let roundOut = restFront - frontZ()
        try require(scene.importedMembraneSurfaces[roundID] == anchored && !scene.isPaused && scene.penetrationHighlightIDs.isEmpty,
                    "BX-38: a Round out of physics is not pressed (\(roundOut))")
        scene.isPaused = true
        scene.setPhysicsEnabled(true, for: roundID)
        try require(!resumes() && scene.penetrationHighlightIDs == [roundID, padID],
                    "BX-23: the Round back in physics around the pad blocks resume")
        scene.setPosition(start, for: padID)
        try require(resumes(), "moved clear, physics resumes")
        print("Round Normal held pad (WidePad \(RoundPadRefinement.widePadSHA256.prefix(8))…): pushed 0.5 mm, " +
              "in physics \(fmt(held * 1e3, 4)) mm; pad out of physics \(fmt(padOut * 1e3, 4)) mm; " +
              "Round out of physics \(fmt(roundOut * 1e3, 4)) mm")
    }

    // MARK: Helpers

    /// The default Heart sits at the Donut's origin. Since BX-23 judges preview balloons against props
    /// (`ba062bb`), it would flag every nearby tool, so each scene starts without it.
    private static func emptyScene() -> SceneState {
        let scene = SceneState()
        scene.isPaused = true
        if let heart = scene.selection { scene.removeObjectFromScene(heart) }
        return scene
    }

    private static func loadDonut(_ scene: SceneState, _ url: URL) async throws -> (UUID, PhotoMesh) {
        let id = try await scene.importModel(from: url, asBalloon: true)
        scene.setPosition(centre, for: id)
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind, let mesh = model.donutCarrierMesh,
              mesh.indices.count == 911_240 * 3, scene.workspaceObject(id)?.fixed == true else {
            throw OffscreenCheck(step: "load the exact Donut P r866 (\(ImportedModel.donutCarrierSHA256.prefix(8))…) as a fixed balloon")
        }
        return (id, mesh)
    }

    private static func rigidContact(_ scene: SceneState, _ id: UUID) -> ImportedRigidContact? {
        guard case .imported(let model)? = scene.workspaceObject(id)?.kind else { return nil }
        return model.rigidContact
    }

    /// The last clear coordinate before `hits` turns true, walking from `clear` towards `inside`.
    private static func tangent(from clear: Double, to inside: Double, _ hits: (Double) -> Bool) throws -> Double {
        let direction: Double = inside > clear ? 1 : -1
        let first = try value(stride(from: clear, through: inside, by: direction * 1e-4).first(where: hits), "reach the wall")
        var lo = first - direction * 1e-4, hi = first
        for _ in 0..<48 {
            let middle = (lo + hi) / 2
            if hits(middle) { hi = middle } else { lo = middle }
        }
        return lo
    }

    private static func object(_ scene: SceneState, _ id: UUID) throws -> SceneObject {
        try value(scene.workspaceObject(id), "read the scene object")
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ step: String) throws {
        guard try condition() else { throw OffscreenCheck(step: step) }
    }

    private static func value<Value>(_ value: Value?, _ step: String) throws -> Value {
        try OffscreenCheck.value(value, step)
    }

    private static func fmt(_ value: Double, _ digits: Int = 3) -> String { String(format: "%.\(digits)f", value) }

    /// A closed box centred on its origin with outward faces, as a binary glTF.
    private static func writeBox(half h: SIMD3<Float>, to url: URL) throws {
        let corners: [SIMD3<Float>] = [[-1, -1, -1], [1, -1, -1], [1, 1, -1], [-1, 1, -1],
                                       [-1, -1, 1], [1, -1, 1], [1, 1, 1], [-1, 1, 1]].map { $0 * h }
        let indices: [UInt32] = [0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7, 0, 4, 7, 0, 7, 3,
                                 1, 2, 6, 1, 6, 5, 0, 1, 5, 0, 5, 4, 3, 7, 6, 3, 6, 2]
        var binary = Data()
        for corner in corners {
            for value in [corner.x, corner.y, corner.z] { withUnsafeBytes(of: value.bitPattern.littleEndian) { binary.append(contentsOf: $0) } }
        }
        for index in indices { withUnsafeBytes(of: index.littleEndian) { binary.append(contentsOf: $0) } }
        let json: [String: Any] = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
            "meshes": [["primitives": [["attributes": ["POSITION": 0], "indices": 1]]]],
            "accessors": [
                ["bufferView": 0, "componentType": 5126, "count": 8, "type": "VEC3",
                 "min": [-h.x, -h.y, -h.z].map(Double.init), "max": [h.x, h.y, h.z].map(Double.init)],
                ["bufferView": 1, "componentType": 5125, "count": indices.count, "type": "SCALAR"],
            ],
            "bufferViews": [["buffer": 0, "byteOffset": 0, "byteLength": 96],
                            ["buffer": 0, "byteOffset": 96, "byteLength": 4 * indices.count]],
            "buffers": [["byteLength": binary.count]],
        ]
        var text = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        while !text.count.isMultiple(of: 4) { text.append(0x20) }
        var glb = Data()
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { glb.append(contentsOf: $0) } }
        word(0x4654_6C67); word(2); word(UInt32(28 + text.count + binary.count))
        word(UInt32(text.count)); word(0x4E4F_534A); glb.append(text)
        word(UInt32(binary.count)); word(0x004E_4942); glb.append(binary)
        try glb.write(to: url, options: .atomic)
    }
}
#endif
