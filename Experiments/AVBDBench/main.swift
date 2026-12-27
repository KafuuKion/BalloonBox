import CoreGraphics
import Foundation
import simd
import BalloonAVBD

@main
struct AVBDBenchMain {
    typealias Vec3 = SIMD3<Double>
    typealias Vec3f = SIMD3<Float>

    static func main() throws {
        setbuf(stdout, nil)
        let args = CommandLine.arguments
        let suite = argValue("--suite", in: args) ?? "phase0"
        let outPath = argValue("--out", in: args) ?? "/tmp/balloonbox-avbd-out"
        let assetsDir = argValue("--assets", in: args)
            ?? "/Users/kion/.gemini/antigravity/brain/ae763b08-81fd-42b8-a4fe-cbb963045740/scratch/assets"
        let torusPath = argValue("--torus", in: args)
            ?? "/Users/kion/Documents/Dev/BalloonBox/Docs/Refactor/Evidence/torus.usdz"

        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let cacheDir = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp"))
            .appendingPathComponent("balloonbox-avbd-mesh-cache")

        print("=== BalloonBox AVBD 3D Physics Benchmark (suite: \(suite)) ===")
        print("Output dir: \(outURL.path)")

        let roundZip = URL(fileURLWithPath: assetsDir).appendingPathComponent("Round-v11-OPEN.zip")
        let donutZip = URL(fileURLWithPath: assetsDir).appendingPathComponent("Donut-D20-v5-OPEN.zip")
        let trebleZip = URL(fileURLWithPath: assetsDir).appendingPathComponent("Treble-OPEN.zip")
        let torusURL = URL(fileURLWithPath: torusPath)

        let torusBVH = try BenchAssetLoader.loadTorusUSDZ(at: torusURL)
        print(String(format: "[Torus USDZ] verts=%d tris=%d vol=%.3f mL radius=%.1f mm",
                     torusBVH.vertices.count, torusBVH.triangles.count,
                     torusBVH.closedVolume * 1e6, torusBVH.boundingRadius * 1e3))

        let roundLoaded = try BenchAssetLoader.loadRoundV11Asset(zipURL: roundZip, targetColumns: 36, targetRings: 42)
        let donutLoaded = try BenchAssetLoader.loadShellFamilyAsset(
            familyName: "Donut-D20-v5-OPEN", zipURL: donutZip,
            pEntrySuffix: "P-candidate-D20-normalized-v5.npz",
            nEntrySuffix: "N-candidate-D20-normalized-v5.npz",
            maxEntrySuffix: "MAX-candidate-D20-normalized-v5.npz",
            dEntrySuffix: "D-candidate-D20-normalized-v5.npz",
            targetNodes: 2300, cacheDir: cacheDir
        )
        let trebleLoaded = try BenchAssetLoader.loadShellFamilyAsset(
            familyName: "Treble-OPEN", zipURL: trebleZip,
            pEntrySuffix: "P/approved.npz",
            nEntrySuffix: "N/approved.npz",
            maxEntrySuffix: "MAX/approved.npz",
            dEntrySuffix: "D/approved.npz",
            targetNodes: 2800, cacheDir: cacheDir
        )

        let roundAsset = roundLoaded.asset
        let donutAsset = donutLoaded.asset
        let trebleAsset = trebleLoaded.asset

        if suite == "profile" {
            print("\n=== Micro-Profile: Round & Donut ===")
            for asset in [roundAsset, donutAsset] {
                let w = WorldV2(floorY: 0.0)
                let sh = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir)
                w.add(shell: sh)
                sh.targetAirStd = asset.puffedAir * 5.0
                sh.inflationRate = asset.puffedAir * 10.0
                var tot = 0.0, occ = 0.0, brd = 0.0, slv = 0.0, dua = 0.0, iters = 0, pts = 0, ees = 0, pairs = 0
                for _ in 0..<20 {
                    let d = w.step(dt: 1.0 / 60.0)
                    tot += d.solveTimeMs; occ += d.msOcc; brd += d.msBroad; slv += d.msSolve; dua += d.msDual
                    iters += d.iterationsCompleted; pts = max(pts, d.selfPTContacts); ees = max(ees, d.selfEEContacts); pairs = max(pairs, d.selfPairsTested)
                }
                print(String(format: "  %@: total=%.2f ms (occ=%.2f broad=%.2f solve=%.2f dual=%.2f) | iters=%.1f PT=%d EE=%d pairs=%d",
                             asset.name as NSString, tot/20, occ/20, brd/20, slv/20, dua/20, Double(iters)/20, pts, ees, pairs))
            }
            return
        }
        if suite == "neckdiag" {
            let w = WorldV2(floorY: nil)
            let s = ShellInstanceV2(asset: roundAsset, attached: true, initialAirStd: roundAsset.puffedAir)
            w.add(shell: s)
            let targetAir = roundAsset.puffedAir * 8.0
            s.targetAirStd = targetAir
            s.inflationRate = (targetAir - roundAsset.puffedAir) * 2.5
            func dumpRings(_ tag: String, _ d: AVBDSolver.StepDiagnostics?) {
                var str = "[\(tag)]"
                if let d = d { str += String(format: " P=%.0f PT=%d EE=%d disp=%.3fmm", s.lastPressure, d.selfPTContacts, d.selfEEContacts, d.maxVertexDispMeters*1e3) }
                for r in [0, 1, 2, 4, 6, 8, 12] {
                    let lo = r * 24, hi = min(s.positions.count, lo + 24)
                    var mr = 0.0, my = 0.0
                    for i in lo..<hi { mr += hypot(s.positions[i].x, s.positions[i].z); my += s.positions[i].y }
                    mr /= Double(hi - lo); my /= Double(hi - lo)
                    str += String(format: " | r%d:(R=%.1f,y=%.1f)", r, mr*1e3, my*1e3)
                }
                print(str)
            }
            dumpRings("rest", nil)
            for f in 0..<45 {
                let d = w.step(dt: 1.0/60.0)
                if f == 0 || f == 10 || f == 25 || f == 44 { dumpRings("inf\(f)", d) }
            }
            let yTop = s.positions.reduce(-Double.infinity) { max($0, $1.y) }
            w.add(body: RigidBodyV2(shape: .plane(normal: Vec3(0,-1,0), offset: -(yTop - 0.017)), fixed: true))
            for f in 0..<90 {
                let d = w.step(dt: 1.0/60.0)
                if f == 0 || f == 4 || f == 15 || f == 40 || f == 89 { dumpRings("plt\(f)", d) }
            }
            return
        }
        if suite == "phase0" || suite == "all" {
            try runPhase0Verification(
                roundAsset: roundAsset, donutAsset: donutAsset, trebleAsset: trebleAsset,
                torusBVH: torusBVH, outURL: outURL
            )
        }
        if suite == "phase1" || suite == "all" {
            try runPhase1Suite(
                roundAsset: roundAsset, donutAsset: donutAsset, trebleAsset: trebleAsset,
                torusBVH: torusBVH, outURL: outURL
            )
        }
    }

    // MARK: - Phase 0: Asset Contract, NegW == 0, Winding Number & Real 1:1 Scale Self-Contact/Free-Neck Spike

    static func runPhase0Verification(
        roundAsset: BalloonShellAssetV2,
        donutAsset: BalloonShellAssetV2,
        trebleAsset: BalloonShellAssetV2,
        torusBVH: StaticTriangleMeshBVH,
        outURL: URL
    ) throws {
        print("\n--- [Phase 0.1] Asset Contract, Quality & NegW == 0 Loop Upsampler ---")
        let families = [roundAsset, donutAsset, trebleAsset]
        for a in families {
            let q = a.qualityReport
            let up = a.upsampler
            // Benchmark skinning speed on real LoopUpsampler
            let coarseF = a.restPositions.map { Vec3f(Float($0.x), Float($0.y), Float($0.z)) }
            var fineP: [Vec3f] = []
            var fineN: [Vec3f] = []
            let t0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<10 {
                up.applyPositions(coarseF, into: &fineP)
                up.computeSmoothNormals(fineP, into: &fineN)
            }
            let skinMs = (CFAbsoluteTimeGetCurrent() - t0) * 100.0
            print(String(
                format: "  %-18@ | V=%4d F=%4d Colors=%2d NonManifold=%d MinAng=%4.1f° | FineV=%6d NegW=%d MinW=%.5f MaxRowErr=%.1e | Skin+Norm=%.2f ms",
                a.name as NSString, q.vertexCount, q.triangleCount, q.colorCount, q.nonManifoldEdgeCount,
                q.minInteriorAngleDegrees, up.fineCount, up.negWeightCount, up.minWeight, up.maxRowSumError, skinMs
            ))
            precondition(up.negWeightCount == 0, "FATAL: NegW != 0 on \(a.name)!")
        }

        // Render 4-panel 3D Shaded + Wireframe views for Round, Donut, and Treble (with 3x Eye-Hole Closeup!)
        for asset in families {
            let world = WorldV2(floorY: 0.0)
            let shell = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir)
            world.add(shell: shell)
            let frame = world.renderFrame(for: shell)
            try render4PanelInspection(
                frame: frame,
                triangles: asset.upsampler.fineTriangles,
                titleTag: "p0_asset_\(asset.name)",
                isTrebleCloseup: asset.name.contains("Treble"),
                outURL: outURL
            )
        }

        print("\n--- [Phase 0.2] Generalized Winding Number (Donut Exterior Hole vs True Cavity) ---")
        // Compute Donut P bounding box to locate exact exterior through-hole center vs ring tube cavity
        var dMin = Vec3(repeating: .infinity), dMax = Vec3(repeating: -.infinity)
        for p in donutAsset.restPositions { dMin = simd_min(dMin, p); dMax = simd_max(dMax, p) }
        let dCenter = 0.5 * (dMin + dMax)
        let dExt = dMax - dMin
        // Donut P neck extends below the ring; the exterior through-hole sits at ~67% height of total bbox!
        let holeY = dMin.y + dExt.y * 0.67
        let qHoleCenter = Vec3(dCenter.x, holeY, dCenter.z)
        let qRightTube = Vec3(dCenter.x + dExt.x * 0.34, holeY, dCenter.z)
        let qFarExt = Vec3(dCenter.x + dExt.x * 1.5, holeY, dCenter.z)

        let wHole = WindingNumberQuery.evaluate(
            at: qHoleCenter, positions: donutAsset.restPositions,
            triangles: donutAsset.triangles, lipRing: donutAsset.lipRing, capSign: donutAsset.lipCapSign
        )
        let wTube = WindingNumberQuery.evaluate(
            at: qRightTube, positions: donutAsset.restPositions,
            triangles: donutAsset.triangles, lipRing: donutAsset.lipRing, capSign: donutAsset.lipCapSign
        )
        let wFar = WindingNumberQuery.evaluate(
            at: qFarExt, positions: donutAsset.restPositions,
            triangles: donutAsset.triangles, lipRing: donutAsset.lipRing, capSign: donutAsset.lipCapSign
        )
        // Check torus prop scaled 0.14x (~5.5 mm radius, strictly inside Donut P's open through-hole air!)
        let holeTorusVerts = torusBVH.vertices.map { qHoleCenter + $0 * 0.14 }
        let occHole = WindingNumberQuery.occupiedVolumeForMesh(
            propVertices: holeTorusVerts, propVolume: torusBVH.closedVolume * pow(0.14, 3),
            positions: donutAsset.restPositions, triangles: donutAsset.triangles,
            lipRing: donutAsset.lipRing, capSign: donutAsset.lipCapSign
        )
        print(String(
            format: "  Donut W(exterior hole)=%.6f | W(ring tube cavity)=%.6f | W(far)=%.6f | Hole prop occupiedVol=%.4f mL",
            wHole, wTube, wFar, occHole * 1e6
        ))

        print("\n--- [Phase 0.3] Free-Balloon Virtual Cap Conservation (Correction 5: Zero Drift/Spin) ---")
        do {
            var gradV: [Vec3] = []
            _ = GasCavity.computeVolumeAndGradient(
                positions: roundAsset.restPositions, triangles: roundAsset.triangles,
                lipRing: roundAsset.lipRing, capSign: roundAsset.lipCapSign, into: &gradV
            )
            var sumF = Vec3.zero
            var sumT = Vec3.zero
            for i in 0..<roundAsset.restPositions.count {
                sumF += gradV[i]
                sumT += simd_cross(roundAsset.restPositions[i], gradV[i])
            }
            print(String(format: "  Free-cap |sum(gradV)| = %.3e | |sum(x x gradV)| = %.3e (must be ~0!)",
                         simd_length(sumF), simd_length(sumT)))
        }

        print("\n--- [Phase 0.4] Spike 5 Corrected: 17 mm Penetration Untangle + Zero Contact-Pressure Ping-Pong ---")
        try runUntangleRampTest(asset: roundAsset, outURL: outURL, tag: "p0_spike5_round_17mm")

        print("\n--- [Phase 0.5] Real 1:1 Scale Free-Neck Top-Plate Inflation (Suspended vs Floor-Supported, Correction 4) ---")
        try runTopPlateFreeNeckTest(asset: roundAsset, floorY: nil, outURL: outURL, tag: "p0_freeneck_round_suspended")
        try runTopPlateFreeNeckTest(asset: roundAsset, floorY: -0.002, outURL: outURL, tag: "p0_freeneck_round_floor")

        print("\n--- [Phase 0.6] Real 1:1 Scale Donut + Treble + Real torus.usdz PT/EE Self-Contact Wrap-Drag-Reinflate ---")
        try runTorusWrapDragReinflate(asset: donutAsset, torusBVH: torusBVH, outURL: outURL, tag: "p0_donut_torus_wrap")
        try runTorusWrapDragReinflate(asset: trebleAsset, torusBVH: torusBVH, outURL: outURL, tag: "p0_treble_torus_wrap")
    }

    // MARK: - Phase 1 Full 3-Family Benchmark Suite

    static func runPhase1Suite(
        roundAsset: BalloonShellAssetV2,
        donutAsset: BalloonShellAssetV2,
        trebleAsset: BalloonShellAssetV2,
        torusBVH: StaticTriangleMeshBVH,
        outURL: URL
    ) throws {
        print("\n=== Running Phase 1 Full 3-Family Benchmark Suite ===")
        // 1. Free-air full cycle D -> P -> N -> MAX -> P -> D for all 3 families
        for asset in [roundAsset, donutAsset, trebleAsset] {
            try runFullCycleTest(asset: asset, outURL: outURL)
        }
        // 2. BX-52 Large Flat Wall vs Small Box Corner
        try runBX52WallVsCornerTest(asset: roundAsset, outURL: outURL)
        // 3. BX-53 Top-plate free-neck + pressure release synchronous neck contraction for Donut & Treble
        try runTopPlateFreeNeckTest(asset: donutAsset, floorY: nil, outURL: outURL, tag: "p1_freeneck_donut_suspended")
        try runTopPlateFreeNeckTest(asset: trebleAsset, floorY: nil, outURL: outURL, tag: "p1_freeneck_treble_suspended")
        // 4. Two balloons pressing together (with 60 fps MP4!)
        try runTwoBalloonsTest(asset: roundAsset, outURL: outURL)
        // 5. Free-floating (!attached, zero-g) conservation test (Correction 5 end-to-end)
        try runFreeFloatingConservationTest(asset: roundAsset)
        // 6. Traversal-order invariance test (reversed triangles!)
        try runOrderInvarianceTest(asset: roundAsset)
    }

    // MARK: - Test Scenarios

    static func runUntangleRampTest(asset: BalloonShellAssetV2, outURL: URL, tag: String) throws {
        let world = WorldV2(floorY: nil)
        let shell = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir)
        world.add(shell: shell)
        // Smoothly inflate to ~8x P volume over 30 frames, then settle 15 frames
        let targetAir = asset.puffedAir * 8.0
        shell.targetAirStd = targetAir
        shell.inflationRate = (targetAir - asset.puffedAir) * 2.5
        for _ in 0..<45 { _ = world.step(dt: 1.0 / 60.0) }

        let yTop = shell.positions.reduce(-Double.infinity) { max($0, $1.y) }
        let plateY = yTop - 0.017 // Teleport plate 17 mm INSIDE the balloon!
        let plate = RigidBodyV2(shape: .plane(normal: Vec3(0, -1, 0), offset: -plateY), fixed: true)
        world.add(body: plate)

        let framesDir = outURL.appendingPathComponent("_\(tag)_frames")
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let renderer = Renderer3D(width: 600, height: 600)
        let cam = Renderer3D.Camera(
            eye: Vec3f(0.0, Float(yTop * 0.55), Float(yTop * 2.1)),
            target: Vec3f(0.0, Float(yTop * 0.50), 0.0),
            fovYDeg: 36
        )

        var framesToClear = 60
        var maxDispMM = 0.0
        var restMaxDispMM = 0.0
        var finalPenMM = 0.0
        var msList: [Double] = []

        for f in 0..<90 {
            let prevPos = shell.positions
            let diag = world.step(dt: 1.0 / 60.0)
            msList.append(diag.solveTimeMs)
            let curTop = shell.positions.reduce(-Double.infinity) { max($0, $1.y) }
            let penMM = max(0.0, (curTop - plateY) * 1000.0)
            let dispMM = diag.maxVertexDispMeters * 1000.0
            maxDispMM = max(maxDispMM, dispMM)
            if penMM < 0.1 && framesToClear == 60 { framesToClear = f + 1 }
            if f >= 65 { restMaxDispMM = max(restMaxDispMM, dispMM) }
            if f == 89 {
                var worstI = 0, worstD = 0.0
                for i in 0..<shell.positions.count {
                    let dd = simd_distance(shell.positions[i], prevPos[i]) * 1000.0
                    if dd > worstD { worstD = dd; worstI = i }
                }
                let wp = shell.positions[worstI]
                print(String(format: "    [Spike5 f89 worst] v=%d pos=(%.1f,%.1f,%.1f)mm d=%.4fmm PT=%d EE=%d",
                             worstI, wp.x*1e3, wp.y*1e3, wp.z*1e3, worstD, diag.selfPTContacts, diag.selfEEContacts))
            }
            finalPenMM = penMM

            let rf = world.renderFrame(for: shell)
            renderer.clear()
            renderer.drawFloorGrid(y: 0, extent: Float(yTop), step: 0.05, camera: cam)
            renderer.drawHorizontalPlate(y: Float(plateY), halfExtent: Float(yTop * 0.8), color: Vec3f(0.82, 0.22, 0.25), camera: cam)
            renderer.drawMesh(Renderer3D.MeshDraw(
                positions: rf.displayPositions, normals: rf.displayNormals,
                triangles: asset.upsampler.fineTriangles, thickness: rf.wallThicknessMeters,
                baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                drawWireframe: false, wireColor: .zero
            ), camera: cam)
            try renderer.savePNG(to: framesDir.appendingPathComponent(String(format: "frame_%04d.png", f)))
        }
        let mp4 = outURL.appendingPathComponent("\(tag)_60fps.mp4")
        try Renderer3D.encodeMP4(frameDir: framesDir, outMP4: mp4, fps: 60)
        try? FileManager.default.removeItem(at: framesDir)

        msList.sort()
        let medMs = msList[msList.count / 2]
        print(String(
            format: "  [%@] clearFrame=%d/90 | finalPen=%.4f mm | peakDisp=%.2f mm | restDisp(f65..90)=%.4f mm/frame | medTime=%.2f ms/frame",
            tag, framesToClear, finalPenMM, maxDispMM, restMaxDispMM, medMs
        ))
    }

    static func runTopPlateFreeNeckTest(
        asset: BalloonShellAssetV2,
        floorY: Double?,
        outURL: URL,
        tag: String
    ) throws {
        let world = WorldV2(floorY: floorY)
        let shell = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir)
        world.add(shell: shell)

        let pTop = shell.positions.reduce(-Double.infinity) { max($0, $1.y) }
        let pHeight = max(pTop, 0.10)
        // Realistic 1:1 ceiling height (~25 cm for Round ~38 cm normal balloon) so balloon presses deeply
        // into the top plate without physically forcing a 35 cm sphere into a 16 cm gap!
        let plateY = max(pHeight * 2.15, 0.25)
        let plate = RigidBodyV2(shape: .plane(normal: Vec3(0, -1, 0), offset: -plateY), fixed: true)
        world.add(body: plate)

        // Identify neck vertices (lowest 15% of P height above lip ring)
        let neckIndices = (0..<asset.restPositions.count).filter { i in
            asset.lipPinWeight[i] < 0.5 && asset.restPositions[i].y > 0.002 && asset.restPositions[i].y < pHeight * 0.22
        }

        func measureNeck() -> (meanR: Double, heightSpan: Double) {
            guard !neckIndices.isEmpty else { return (0, 0) }
            var sumR = 0.0, maxY = 0.0
            for i in neckIndices {
                let p = shell.positions[i]
                sumR += sqrt(p.x * p.x + p.z * p.z)
                maxY = max(maxY, p.y)
            }
            return (sumR / Double(neckIndices.count), maxY)
        }

        let framesDir = outURL.appendingPathComponent("_\(tag)_frames")
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let renderer = Renderer3D(width: 600, height: 600)
        let viewH = Float(max(plateY * 1.3, 0.30))
        let cam = Renderer3D.Camera(
            eye: Vec3f(viewH * 1.65, viewH * 0.55, viewH * 0.95),
            target: Vec3f(0, viewH * 0.42, 0),
            fovYDeg: 38
        )

        let neckStart = measureNeck()
        var neckPeakR = neckStart.meanR
        var neckPeakH = neckStart.heightSpan
        var maxDispMM = 0.0
        var maxPenMM = 0.0
        var msList: [Double] = []

        // Phase A (90 frames): Inflate smoothly from P to ~12 L (realistic Normal range!) under top plate
        // Phase B (45 frames): Remove top plate & observe synchronous neck shortening + thinning!
        let targetInflatedAir = min(asset.normalAir * 0.85, max(asset.puffedAir * 18.0, 0.010))
        var peakFrame: ShellRenderFrame?

        for f in 0..<135 {
            if f < 90 {
                let t = Double(f) / 89.0
                shell.targetAirStd = asset.puffedAir + (targetInflatedAir - asset.puffedAir) * t
                shell.inflationRate = (targetInflatedAir - asset.puffedAir) * 1.5
            } else if f == 90 {
                peakFrame = world.renderFrame(for: shell)
                world.remove(id: plate.id) // Release top plate!
            }
            let diag = world.step(dt: 1.0 / 60.0)
            msList.append(diag.solveTimeMs)
            maxDispMM = max(maxDispMM, diag.maxVertexDispMeters * 1000.0)
            if f < 90 {
                let curTop = shell.positions.reduce(-Double.infinity) { max($0, $1.y) }
                maxPenMM = max(maxPenMM, max(0.0, (curTop - plateY) * 1000.0))
                let nm = measureNeck()
                neckPeakR = max(neckPeakR, nm.meanR)
                neckPeakH = max(neckPeakH, nm.heightSpan)
            }

            let rf = world.renderFrame(for: shell)
            renderer.clear()
            renderer.drawFloorGrid(y: Float(floorY ?? 0.0), extent: viewH, step: 0.05, camera: cam)
            if f < 90 {
                renderer.drawHorizontalPlate(y: Float(plateY), halfExtent: viewH * 0.7, camera: cam)
            }
            renderer.drawMesh(Renderer3D.MeshDraw(
                positions: rf.displayPositions, normals: rf.displayNormals,
                triangles: asset.upsampler.fineTriangles, thickness: rf.wallThicknessMeters,
                baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                drawWireframe: false, wireColor: .zero
            ), camera: cam)
            try renderer.savePNG(to: framesDir.appendingPathComponent(String(format: "frame_%04d.png", f)))
        }
        let neckAfterRelease = measureNeck()
        let mp4 = outURL.appendingPathComponent("\(tag)_60fps.mp4")
        try Renderer3D.encodeMP4(frameDir: framesDir, outMP4: mp4, fps: 60)
        try? FileManager.default.removeItem(at: framesDir)

        if let pf = peakFrame {
            try render4PanelInspection(
                frame: pf, triangles: asset.upsampler.fineTriangles,
                titleTag: "\(tag)_peak", isTrebleCloseup: asset.name.contains("Treble"),
                outURL: outURL, plateY: Float(plateY)
            )
        }

        msList.sort()
        print(String(
            format: "  [%@] Vol=%.2f L P=%.0f Pa | Neck R: %.1f -> %.1f -> %.1f mm | Neck H: %.1f -> %.1f -> %.1f mm | maxPen=%.2f mm | maxDisp=%.2f mm | med=%.2f ms/frame",
            tag, shell.lastVolume * 1000.0, shell.lastPressure,
            neckStart.meanR * 1e3, neckPeakR * 1e3, neckAfterRelease.meanR * 1e3,
            neckStart.heightSpan * 1e3, neckPeakH * 1e3, neckAfterRelease.heightSpan * 1e3,
            maxPenMM, maxDispMM, msList[msList.count / 2]
        ))
    }

    /// Real 1:1 Scale BX-50 + Native.md Trajectory:
    /// Donut/Treble + real `torus.usdz` inside cavity -> deflate wrap -> 35% reopen -> lateral drag 20 mm & back -> 30% -> reinflate to normal!
    static func runTorusWrapDragReinflate(
        asset: BalloonShellAssetV2,
        torusBVH: StaticTriangleMeshBVH,
        outURL: URL,
        tag: String
    ) throws {
        let world = WorldV2(floorY: 0.0)
        let shell = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir)
        world.add(shell: shell)

        // Smoothly inflate to ~4x P over 25 frames so cavity has ample room for scaled torus.usdz
        let airN = asset.puffedAir * 4.5
        shell.targetAirStd = airN
        shell.inflationRate = (airN - asset.puffedAir) * 3.0
        for _ in 0..<30 { _ = world.step(dt: 1.0 / 60.0) }

        // Find a guaranteed interior cavity point (W > 0.8) inside the inflated shell!
        var sMin = Vec3(repeating: .infinity), sMax = Vec3(repeating: -.infinity)
        for p in shell.positions { sMin = simd_min(sMin, p); sMax = simd_max(sMax, p) }
        let sCenter = 0.5 * (sMin + sMax)
        let sExt = sMax - sMin
        let candidateOffsets: [Vec3] = [
            Vec3(sExt.x * 0.30, sExt.y * 0.14, 0.0),
            Vec3(-sExt.x * 0.30, sExt.y * 0.14, 0.0),
            Vec3(0.0, sExt.y * 0.10, 0.0),
            Vec3(0.0, -sExt.y * 0.05, 0.0),
            Vec3.zero,
        ]
        var propStart = sCenter
        for off in candidateOffsets {
            let cand = sCenter + off
            let w = WindingNumberQuery.evaluate(
                at: cand, positions: shell.positions, triangles: asset.triangles,
                lipRing: asset.lipRing, capSign: asset.lipCapSign
            )
            if w > 0.8 { propStart = cand; break }
        }

        // Scale torus.usdz to 0.35x (13.6 mm radius, per Evidence.md cavity fit!) so it starts cleanly inside!
        let fitTorusBVH = torusBVH.scaled(by: 0.35)
        let torusProp = RigidBodyV2(
            shape: .mesh(fitTorusBVH),
            position: propStart,
            mass: 0.025,
            localInertia: Vec3(repeating: 1e-5),
            fixed: false,
            gravity: Vec3(0, -0.8, 0),
            frictionCoefficient: 0.25
        )
        torusProp.insideShellID = shell.id
        world.add(body: torusProp)

        let framesDir = outURL.appendingPathComponent("_\(tag)_frames")
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let renderer = Renderer3D(width: 600, height: 600)
        let viewScale = Float(max(simd_reduce_max(sExt) * 1.4, 0.35))
        let cam = Renderer3D.Camera(
            eye: Vec3f(viewScale * 0.55, Float(sCenter.y) + viewScale * 0.25, viewScale * 1.55),
            target: Vec3f(Float(sCenter.x), Float(sCenter.y), Float(sCenter.z)),
            fovYDeg: 38
        )

        let hashChecker = FlatSpatialHashContact()
        let airD = asset.deflatedAir
        let air35 = airD + 0.35 * (airN - airD)
        let air30 = airD + 0.30 * (airN - airD)

        var msList: [Double] = []
        var maxPenMM = 0.0
        var propInsideCount = 0
        var totalFrames = 0
        var selfInterDeflate = 0
        var selfInterReinflate = 0
        var maxPairsTested = 0

        func stepAndRender(_ frameIdx: Int) throws {
            let diag = world.step(dt: 1.0 / 60.0)
            msList.append(diag.solveTimeMs)
            maxPenMM = max(maxPenMM, diag.maxObstaclePenetrationMeters * 1000.0)
            maxPairsTested = max(maxPairsTested, diag.selfPairsTested)
            let wProp = WindingNumberQuery.evaluate(
                at: torusProp.position, positions: shell.positions, triangles: asset.triangles,
                lipRing: asset.lipRing, capSign: asset.lipCapSign
            )
            if wProp > 0.5 { propInsideCount += 1 }
            totalFrames += 1

            let rf = world.renderFrame(for: shell)
            renderer.clear()
            renderer.drawFloorGrid(y: 0, extent: viewScale, step: 0.05, camera: cam)
            // Render torus prop (visible through wireframe / cutout or outside)
            let tWorldV = fitTorusBVH.vertices.map {
                let wp = torusProp.position + torusProp.rotation.act($0)
                return Vec3f(Float(wp.x), Float(wp.y), Float(wp.z))
            }
            let tNormals = Renderer3D.computeVertexNormals(tWorldV, fitTorusBVH.triangles)
            renderer.drawMesh(Renderer3D.MeshDraw(
                positions: tWorldV, normals: tNormals, triangles: fitTorusBVH.triangles,
                thickness: nil, baseColor: Vec3f(0.18, 0.52, 0.92), isCrystalLatex: false,
                drawWireframe: false, wireColor: .zero
            ), camera: cam)
            renderer.drawMesh(Renderer3D.MeshDraw(
                positions: rf.displayPositions, normals: rf.displayNormals,
                triangles: asset.upsampler.fineTriangles, thickness: rf.wallThicknessMeters,
                baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                drawWireframe: true, wireColor: Vec3f(0.60, 0.16, 0.36)
            ), camera: cam)
            try renderer.savePNG(to: framesDir.appendingPathComponent(String(format: "frame_%04d.png", frameIdx)))
        }

        var fIdx = 0
        // Stage 1 (35 frames): Deflate from N to D (wrapping torus!)
        shell.inflationRate = (airN - airD) * 2.5
        shell.targetAirStd = airD
        for _ in 0..<35 { try stepAndRender(fIdx); fIdx += 1 }
        selfInterDeflate = hashChecker.countSelfIntersections(positions: shell.positions, triangles: asset.triangles)

        // Stage 2 (15 frames): Reinflate to 35%
        shell.targetAirStd = air35
        for _ in 0..<15 { try stepAndRender(fIdx); fIdx += 1 }

        // Stage 3 (20 frames): Simulate reopen + lateral drag 20 mm & return (2 mm/frame x 10 + back x 10)
        torusProp.dragging = true
        for _ in 0..<10 {
            torusProp.destination = (torusProp.position + Vec3(0.002, 0, 0), torusProp.rotation)
            try stepAndRender(fIdx); fIdx += 1
        }
        for _ in 0..<10 {
            torusProp.destination = (torusProp.position + Vec3(-0.002, 0, 0), torusProp.rotation)
            try stepAndRender(fIdx); fIdx += 1
        }
        torusProp.dragging = false
        torusProp.velocity = .zero

        // Stage 4 (10 frames): Deflate to 30%
        shell.targetAirStd = air30
        for _ in 0..<10 { try stepAndRender(fIdx); fIdx += 1 }

        // Stage 5 (40 frames): Reinflate back to Normal & hold!
        shell.targetAirStd = airN
        for _ in 0..<40 { try stepAndRender(fIdx); fIdx += 1 }
        selfInterReinflate = hashChecker.countSelfIntersections(positions: shell.positions, triangles: asset.triangles)

        let mp4 = outURL.appendingPathComponent("\(tag)_60fps.mp4")
        try Renderer3D.encodeMP4(frameDir: framesDir, outMP4: mp4, fps: 60)
        try? FileManager.default.removeItem(at: framesDir)

        msList.sort()
        let medMs = msList[msList.count / 2]
        let p95Ms = msList[Int(Double(msList.count - 1) * 0.95)]
        print(String(
            format: "  [%@] propInside=%d/%d | maxObsPen=%.3f mm | selfInter(deflate)=%d selfInter(reinflate)=%d | maxPairs=%d | med=%.2f ms p95=%.2f ms",
            tag, propInsideCount, totalFrames, maxPenMM, selfInterDeflate, selfInterReinflate, maxPairsTested, medMs, p95Ms
        ))
    }

    static func runFullCycleTest(asset: BalloonShellAssetV2, outURL: URL) throws {
        let world = WorldV2(floorY: nil)
        let shell = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.deflatedAir)
        world.add(shell: shell)
        var maxDispMM = 0.0
        var maxJumpNear12L = 0.0
        var msList: [Double] = []
        let stages: [(String, Double)] = [
            ("P", asset.puffedAir),
            ("N", asset.normalAir),
            ("MAX", asset.maxAir),
            ("P2", asset.puffedAir),
            ("D2", asset.deflatedAir)
        ]
        var stateFrames: [(String, ShellRenderFrame)] = []
        let framesDir = outURL.appendingPathComponent("_p1_cycle_\(asset.name)_frames")
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let renderer = Renderer3D(width: 560, height: 560)
        var fIdx = 0
        for (label, tgt) in stages {
            shell.targetAirStd = tgt
            shell.inflationRate = max(abs(tgt - shell.airStd) * 1.8, 0.001)
            for _ in 0..<30 {
                let d = world.step(dt: 1.0 / 60.0)
                msList.append(d.solveTimeMs)
                let dm = d.maxVertexDispMeters * 1000.0
                maxDispMM = max(maxDispMM, dm)
                if shell.lastVolume >= 0.009 && shell.lastVolume <= 0.015 {
                    maxJumpNear12L = max(maxJumpNear12L, dm)
                }
                let rf = world.renderFrame(for: shell)
                var bMin = Vec3f(repeating: .infinity), bMax = Vec3f(repeating: -.infinity)
                for p in rf.displayPositions { bMin = simd_min(bMin, p); bMax = simd_max(bMax, p) }
                let cen = 0.5 * (bMin + bMax)
                let diag = max(simd_length(bMax - bMin), 0.14)
                let cam = Renderer3D.Camera(eye: cen + Vec3f(diag * 0.65, diag * 0.15, diag * 1.35), target: cen, fovYDeg: 36)
                renderer.clear()
                renderer.drawFloorGrid(y: 0, extent: diag, step: 0.05, camera: cam)
                renderer.drawMesh(Renderer3D.MeshDraw(
                    positions: rf.displayPositions, normals: rf.displayNormals,
                    triangles: asset.upsampler.fineTriangles, thickness: rf.wallThicknessMeters,
                    baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                    drawWireframe: false, wireColor: .zero
                ), camera: cam)
                try renderer.savePNG(to: framesDir.appendingPathComponent(String(format: "frame_%04d.png", fIdx)))
                fIdx += 1
            }
            if label == "P" || label == "N" || label == "MAX" || label == "D2" {
                stateFrames.append((label, world.renderFrame(for: shell)))
            }
        }
        try Renderer3D.encodeMP4(
            frameDir: framesDir,
            outMP4: outURL.appendingPathComponent("p1_cycle_\(asset.name)_60fps.mp4"),
            fps: 60
        )
        try? FileManager.default.removeItem(at: framesDir)

        // Render 2x2 Crystal Latex 4-state sheet (D / P / N / MAX) showing live h ~ 1/lambda^2 wall thickness!
        if stateFrames.count == 4 {
            let orderIdx = [3, 0, 1, 2] // D, P, N, MAX
            let panelSize = 480
            var panels: [CGImage] = []
            for idx in orderIdx {
                let rf = stateFrames[idx].1
                let pr = Renderer3D(width: panelSize, height: panelSize)
                var bMin = Vec3f(repeating: .infinity), bMax = Vec3f(repeating: -.infinity)
                for p in rf.displayPositions { bMin = simd_min(bMin, p); bMax = simd_max(bMax, p) }
                let cen = 0.5 * (bMin + bMax)
                let diag = max(simd_length(bMax - bMin), 0.12)
                let cam = Renderer3D.Camera(eye: cen + Vec3f(diag * 0.45, diag * 0.12, diag * 1.40), target: cen, fovYDeg: 36)
                pr.clear()
                pr.drawFloorGrid(y: 0, extent: diag, step: 0.05, camera: cam)
                pr.drawMesh(Renderer3D.MeshDraw(
                    positions: rf.displayPositions, normals: rf.displayNormals,
                    triangles: asset.upsampler.fineTriangles, thickness: rf.wallThicknessMeters,
                    baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                    drawWireframe: false, wireColor: .zero
                ), camera: cam)
                if let img = pr.makeCGImage() { panels.append(img) }
            }
            try Renderer3D.saveGrid2x2(
                images: panels,
                to: outURL.appendingPathComponent("p1_crystal4state_\(asset.name).png")
            )
        }

        msList.sort()
        print(String(
            format: "  [FullCycle %@] maxDisp=%.2f mm | jump12L=%.2f mm | med=%.2f ms/frame | finalVol=%.3f L | hRange=[%.1f, %.1f] um",
            asset.name, maxDispMM, maxJumpNear12L, msList[msList.count / 2],
            shell.lastVolume * 1000.0, shell.lastMinThickness * 1e6, shell.lastMaxThickness * 1e6
        ))
    }

    static func runBX52WallVsCornerTest(asset: BalloonShellAssetV2, outURL: URL) throws {
        // Panel A: Small 36 mm cube pressing side of inflated Round (tight corner wrap + smooth exit)
        // Panel B: Large flat vertical wall pressing side of inflated Round (very round gas-supported arc!)
        // Panel C/D: Tier-1 Realtime vs Tier-2 Photorealistic Refine comparison on small corner!
        func makeInflated() -> (WorldV2, ShellInstanceV2, Double, Double) {
            let w = WorldV2(floorY: nil)
            let s = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir)
            w.add(shell: s)
            s.targetAirStd = asset.puffedAir * 10.0
            s.inflationRate = asset.puffedAir * 25.0
            for _ in 0..<35 { _ = w.step(dt: 1.0 / 60.0) }
            var sMaxX = -Double.infinity, sMidY = 0.0
            for p in s.positions { sMaxX = max(sMaxX, p.x); sMidY += p.y }
            sMidY /= Double(s.positions.count)
            return (w, s, sMaxX, sMidY)
        }

        // 1. Small box corner (Tier-1 + Tier-2 refine)
        let (wBox, sBox, maxX1, midY1) = makeInflated()
        let smallBox = RigidBodyV2(
            shape: .box(halfExtents: Vec3(0.018, 0.018, 0.018)),
            position: Vec3(maxX1 + 0.025, midY1, 0),
            fixed: true
        )
        wBox.add(body: smallBox)
        for k in 0..<35 {
            smallBox.position.x = (maxX1 + 0.025) - 0.048 * (Double(k) / 34.0)
            _ = wBox.step(dt: 1.0 / 60.0)
        }
        let rfBoxT1 = wBox.renderFrame(for: sBox)
        let dRefine = wBox.refineForStill(maxIterations: 50, timeBudgetMs: 120.0)
        let rfBoxT2 = wBox.renderFrame(for: sBox)

        // 2. Large flat vertical wall
        let (wWall, sWall, maxX2, midY2) = makeInflated()
        let wallBox = RigidBodyV2(
            shape: .box(halfExtents: Vec3(0.010, 0.25, 0.25)),
            position: Vec3(maxX2 + 0.015, midY2, 0),
            fixed: true
        )
        wWall.add(body: wallBox)
        for k in 0..<35 {
            wallBox.position.x = (maxX2 + 0.015) - 0.052 * (Double(k) / 34.0)
            _ = wWall.step(dt: 1.0 / 60.0)
        }
        let rfWall = wWall.renderFrame(for: sWall)

        let pSize = 480
        let cam1 = Renderer3D.Camera(eye: Vec3f(0.0, Float(midY1), Float(maxX1 * 4.2)), target: Vec3f(0.0, Float(midY1), 0.0), fovYDeg: 35)
        let camClose = Renderer3D.Camera(eye: Vec3f(Float(smallBox.position.x), Float(midY1), Float(maxX1 * 1.9)), target: Vec3f(Float(smallBox.position.x - 0.01), Float(midY1), 0.0), fovYDeg: 32)

        func drawScene(rf: ShellRenderFrame, box: RigidBodyV2, half: Vec3f, cam: Renderer3D.Camera, wire: Bool) -> CGImage {
            let r = Renderer3D(width: pSize, height: pSize)
            r.clear()
            r.drawBox(center: Vec3f(Float(box.position.x), Float(box.position.y), Float(box.position.z)), half: half, camera: cam)
            r.drawMesh(Renderer3D.MeshDraw(
                positions: rf.displayPositions, normals: rf.displayNormals,
                triangles: asset.upsampler.fineTriangles, thickness: rf.wallThicknessMeters,
                baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                drawWireframe: wire, wireColor: Vec3f(0.55, 0.15, 0.35)
            ), camera: cam)
            return r.makeCGImage()!
        }

        let panels = [
            drawScene(rf: rfWall, box: wallBox, half: Vec3f(0.010, 0.25, 0.25), cam: cam1, wire: false),
            drawScene(rf: rfBoxT1, box: smallBox, half: Vec3f(0.018, 0.018, 0.018), cam: cam1, wire: false),
            drawScene(rf: rfBoxT1, box: smallBox, half: Vec3f(0.018, 0.018, 0.018), cam: camClose, wire: true),
            drawScene(rf: rfBoxT2, box: smallBox, half: Vec3f(0.018, 0.018, 0.018), cam: camClose, wire: true),
        ]
        try Renderer3D.saveGrid2x2(images: panels, to: outURL.appendingPathComponent("p1_bx52_wall_vs_corner_tier2.png"))
        print(String(format: "  [BX-52 Wall vs Corner + Tier-2 Refine] refineIters=%d refineMs=%.1f ms | Saved p1_bx52_wall_vs_corner_tier2.png",
                     dRefine.iterationsCompleted, dRefine.solveTimeMs))
    }

    static func runTwoBalloonsTest(asset: BalloonShellAssetV2, outURL: URL) throws {
        let world = WorldV2(floorY: 0.0)
        let s1 = ShellInstanceV2(asset: asset, position: Vec3(-0.055, 0, 0), attached: true, initialAirStd: asset.puffedAir)
        let s2 = ShellInstanceV2(asset: asset, position: Vec3(0.055, 0, 0), attached: true, initialAirStd: asset.puffedAir)
        s1.targetAirStd = asset.puffedAir * 14.0; s1.inflationRate = asset.puffedAir * 26.0
        s2.targetAirStd = asset.puffedAir * 14.0; s2.inflationRate = asset.puffedAir * 26.0
        world.add(shell: s1)
        world.add(shell: s2)
        let framesDir = outURL.appendingPathComponent("_p1_two_balloons_frames")
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let renderer = Renderer3D(width: 600, height: 600)
        let cam = Renderer3D.Camera(eye: Vec3f(0.0, 0.14, 0.56), target: Vec3f(0.0, 0.11, 0.0), fovYDeg: 38)
        var msList: [Double] = []
        for f in 0..<75 {
            let d = world.step(dt: 1.0 / 60.0)
            msList.append(d.solveTimeMs)
            let rf1 = world.renderFrame(for: s1)
            let rf2 = world.renderFrame(for: s2)
            renderer.clear()
            renderer.drawFloorGrid(y: 0, extent: 0.30, step: 0.05, camera: cam)
            renderer.drawMesh(Renderer3D.MeshDraw(
                positions: rf1.displayPositions, normals: rf1.displayNormals,
                triangles: asset.upsampler.fineTriangles, thickness: rf1.wallThicknessMeters,
                baseColor: Vec3f(0.95, 0.45, 0.65), isCrystalLatex: true,
                drawWireframe: false, wireColor: .zero
            ), camera: cam)
            renderer.drawMesh(Renderer3D.MeshDraw(
                positions: rf2.displayPositions, normals: rf2.displayNormals,
                triangles: asset.upsampler.fineTriangles, thickness: rf2.wallThicknessMeters,
                baseColor: Vec3f(0.42, 0.72, 0.96), isCrystalLatex: true,
                drawWireframe: false, wireColor: .zero
            ), camera: cam)
            try renderer.savePNG(to: framesDir.appendingPathComponent(String(format: "frame_%04d.png", f)))
        }
        try Renderer3D.encodeMP4(frameDir: framesDir, outMP4: outURL.appendingPathComponent("p1_two_balloons_60fps.mp4"), fps: 60)
        try? FileManager.default.removeItem(at: framesDir)
        msList.sort()
        print(String(format: "  [Two Balloons] med=%.2f ms/frame | V1=%.2f L V2=%.2f L",
                     msList[msList.count / 2], s1.lastVolume * 1000.0, s2.lastVolume * 1000.0))
    }

    static func runFreeFloatingConservationTest(asset: BalloonShellAssetV2) throws {
        let world = WorldV2(floorY: nil)
        let shell = ShellInstanceV2(asset: asset, attached: false, initialAirStd: asset.puffedAir)
        shell.gravity = .zero
        shell.targetAirStd = asset.puffedAir * 6.0
        shell.inflationRate = asset.puffedAir * 12.0
        world.add(shell: shell)

        func centerOfMass() -> Vec3 {
            var num = Vec3.zero, den = 0.0
            for i in 0..<shell.positions.count {
                let m = asset.vertexMasses[i]
                num += m * shell.positions[i]
                den += m
            }
            return num / max(den, 1e-12)
        }
        let com0 = centerOfMass()
        for _ in 0..<45 { _ = world.step(dt: 1.0 / 60.0) }
        let com1 = centerOfMass()
        let driftMM = simd_distance(com0, com1) * 1000.0
        print(String(format: "  [Free-Floating !attached] CoM drift after 6x inflation = %.4f mm (Vol=%.2f L)",
                     driftMM, shell.lastVolume * 1000.0))
    }

    static func runOrderInvarianceTest(asset: BalloonShellAssetV2) throws {
        // Shuffle triangle ordering and verify identical trajectory!
        var shuffledTris = asset.triangles
        var shuffledMu = asset.triangleShearModulus
        let order = (0..<shuffledTris.count).reversed()
        shuffledTris = order.map { asset.triangles[$0] }
        shuffledMu = order.map { asset.triangleShearModulus[$0] }

        let assetShuf = BalloonShellAssetV2(
            name: asset.name + "-shuf",
            restPositions: asset.restPositions,
            triangles: shuffledTris,
            lipRing: asset.lipRing,
            lipPinWeight: asset.lipPinWeight,
            restThickness: asset.restThickness,
            triangleShearModulus: shuffledMu,
            gentJm: asset.gentJm,
            gentAlphaTail: asset.gentAlphaTail,
            bendingModulus: asset.bendingModulus,
            density: asset.density,
            deflatedAir: asset.deflatedAir,
            puffedAir: asset.puffedAir,
            normalAir: asset.normalAir,
            maxAir: asset.maxAir,
            subdivisionLevels: 1
        )
        let w1 = WorldV2(floorY: 0.0)
        let w2 = WorldV2(floorY: 0.0)
        let sh1 = ShellInstanceV2(asset: asset, attached: true, initialAirStd: asset.puffedAir * 4.0)
        let sh2 = ShellInstanceV2(asset: assetShuf, attached: true, initialAirStd: asset.puffedAir * 4.0)
        w1.add(shell: sh1); w2.add(shell: sh2)
        for _ in 0..<25 {
            _ = w1.step(dt: 1.0 / 60.0)
            _ = w2.step(dt: 1.0 / 60.0)
        }
        var maxDiff = 0.0
        for i in 0..<sh1.positions.count {
            maxDiff = max(maxDiff, simd_distance(sh1.positions[i], sh2.positions[i]))
        }
        print(String(format: "  [Order Invariance] Reversed-triangle max vertex diff = %.4f mm", maxDiff * 1000.0))
    }

    // MARK: - 4-Panel 3D Inspection Renderer (Front, Side, 45°, 3x Treble Eye-Hole / Neck Closeup)

    static func render4PanelInspection(
        frame: ShellRenderFrame,
        triangles: [SIMD3<Int32>],
        titleTag: String,
        isTrebleCloseup: Bool,
        outURL: URL,
        plateY: Float? = nil
    ) throws {
        var bMin = Vec3f(repeating: .infinity), bMax = Vec3f(repeating: -.infinity)
        for p in frame.displayPositions { bMin = simd_min(bMin, p); bMax = simd_max(bMax, p) }
        let center = 0.5 * (bMin + bMax)
        let ext = bMax - bMin
        let diag = max(simd_length(ext), 0.10)

        let closeTarget: Vec3f
        let closeEye: Vec3f
        if isTrebleCloseup {
            // 3x closeup aimed dead-center on Treble upper loop eye-hole!
            closeTarget = Vec3f(bMin.x + ext.x * 0.66, bMin.y + ext.y * 0.87, center.z)
            closeEye = closeTarget + Vec3f(0.0, 0.005, diag * 0.42)
        } else {
            // 3x closeup aimed at neck-shoulder transition!
            closeTarget = Vec3f(center.x, bMin.y + ext.y * 0.22, center.z)
            closeEye = closeTarget + Vec3f(diag * 0.35, 0.02, diag * 0.52)
        }

        let cams: [(Renderer3D.Camera, Bool)] = [
            (Renderer3D.Camera(eye: center + Vec3f(0, 0, diag * 1.45), target: center, fovYDeg: 36), false),
            (Renderer3D.Camera(eye: center + Vec3f(diag * 1.45, 0, 0), target: center, fovYDeg: 36), false),
            (Renderer3D.Camera(eye: center + Vec3f(diag * 1.05, diag * 0.35, diag * 1.05), target: center, fovYDeg: 36), true),
            (Renderer3D.Camera(eye: closeEye, target: closeTarget, fovYDeg: 30), true),
        ]

        let r = Renderer3D(width: 512, height: 512)
        var imgs: [CGImage] = []
        for (cam, wire) in cams {
            r.clear()
            r.drawFloorGrid(y: 0, extent: diag, step: 0.05, camera: cam)
            if let py = plateY {
                r.drawHorizontalPlate(y: py, halfExtent: diag * 0.65, camera: cam)
            }
            r.drawMesh(Renderer3D.MeshDraw(
                positions: frame.displayPositions,
                normals: frame.displayNormals,
                triangles: triangles,
                thickness: frame.wallThicknessMeters,
                baseColor: Vec3f(0.95, 0.45, 0.65),
                isCrystalLatex: true,
                drawWireframe: wire,
                wireColor: Vec3f(0.55, 0.14, 0.32)
            ), camera: cam)
            if let img = r.makeCGImage() { imgs.append(img) }
        }
        try Renderer3D.saveGrid2x2(images: imgs, to: outURL.appendingPathComponent("\(titleTag)_4view.png"))
    }

    static func argValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }
}
