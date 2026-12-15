import Foundation
import simd

struct ImportedMembraneSurface: Equatable, Sendable {
    struct VertexEdit: Equatable, Sendable {
        let index: Int
        let position: SIMD3<Float>
        let normal: SIMD3<Float>?
    }

    struct AuthoringLayers: OptionSet, Sendable {
        let rawValue: UInt8
        static let force = Self(rawValue: 1)
        static let sculpt = Self(rawValue: 2)
    }

    let anchor: SIMD3<Double>
    let amplitude: Double
    let supportRadius: Double
    let edits: [VertexEdit]
    let authoringLayers: AuthoringLayers
    let roundPad: RoundPadRefinement.Frame?

    init(anchor: SIMD3<Double>, amplitude: Double, supportRadius: Double, edits: [VertexEdit],
         authoringLayers: AuthoringLayers = [], roundPad: RoundPadRefinement.Frame? = nil) {
        self.anchor = anchor
        self.amplitude = amplitude
        self.supportRadius = supportRadius
        self.edits = edits
        self.authoringLayers = authoringLayers
        self.roundPad = roundPad
    }

    /// Apply the edits that fall on one part. A multi-part shell numbers its vertices
    /// part after part, so `vertexOffset` is the number of vertices in earlier parts.
    func deform(_ original: PhotoMesh, vertexOffset: Int = 0) -> PhotoMesh {
        var positions = original.positions
        var normals = original.normals
        let range = vertexOffset..<(vertexOffset + positions.count)
        for edit in edits where range.contains(edit.index) {
            let index = edit.index - vertexOffset
            positions[index] = edit.position
            if let normal = edit.normal, normals?.indices.contains(index) == true {
                normals?[index] = normal
            }
        }
        return PhotoMesh(positions: positions, indices: original.indices, normals: normals,
                         texcoords: original.texcoords, vertexColors: original.vertexColors,
                         reversesWinding: original.reversesWinding)
    }

    /// Whether both are the same published surface: equal fields and one edit storage, which is
    /// decided without reading the edits. Equal edits in separate storage do not count, so a false
    /// result only means "compare or rebuild".
    static func isSamePublication(_ a: Self?, _ b: Self?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.anchor == b.anchor && a.amplitude == b.amplitude && a.supportRadius == b.supportRadius &&
            a.authoringLayers == b.authoringLayers && a.edits.sharesStorage(with: b.edits) && a.roundPad == b.roundPad
    }
}

extension Array {
    /// Whether both arrays use one storage buffer, and so hold the same elements. While either is
    /// alive its buffer cannot be reused for another array.
    func sharesStorage(with other: Self) -> Bool {
        guard count == other.count else { return false }
        guard !isEmpty else { return true }
        return withUnsafeBufferPointer { mine in other.withUnsafeBufferPointer { $0.baseAddress == mine.baseAddress } }
    }
}

struct ImportedLocalMembrane {
    struct ChamberCheckpoint: Codable, Equatable, Sendable {
        let chargeVolume: Double
        let amplitude: Double
        let velocity: Double

        var isValid: Bool {
            chargeVolume.isFinite && chargeVolume > 0 && velocity.isFinite &&
                amplitude.isFinite && abs(amplitude) <= DonutAirChamber.expansionAmplitudeLimit * Double(SceneObject.scaleRange.upperBound)
        }
    }

    struct AirState: Codable, Equatable, Sendable {
        let referenceVolume: Double
        let chargeVolume: Double?
        let pressOnlyVolume: Double
        let volume: Double
        let gaugePressure: Double
        let amplitude: Double
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        let anchor: SIMD3<Double>?
        let axis: SIMD3<Double>?
        let supportRadius: Double
        let displacement: Double
        let velocity: Double
        let chamber: ChamberCheckpoint?
        /// A generic shell's conforming press. The single-patch fields above stay at rest.
        let sheet: ImportedSheetPress.State?
        /// The prop the single patch pressed under on its last running step, where it stood in the
        /// balloon frame (BB-D24); nil at rest. Optional: earlier files have none, earlier readers
        /// ignore the key. A conforming press keeps its own in `sheet`.
        let runningTool: ImportedSheetPress.State.Contact?

        init(anchor: SIMD3<Double>?, axis: SIMD3<Double>?, supportRadius: Double,
             displacement: Double, velocity: Double, chamber: ChamberCheckpoint? = nil,
             sheet: ImportedSheetPress.State? = nil, runningTool: ImportedSheetPress.State.Contact? = nil) {
            self.anchor = anchor
            self.axis = axis
            self.supportRadius = supportRadius
            self.displacement = displacement
            self.velocity = velocity
            self.chamber = chamber
            self.sheet = sheet
            self.runningTool = runningTool
        }

        static let rest = Self(anchor: nil, axis: nil, supportRadius: 0, displacement: 0, velocity: 0)

        var isValid: Bool {
            guard chamber?.isValid != false else { return false }
            if let runningTool {
                guard anchor != nil, sheet == nil, runningTool.hasFinitePose, runningTool.clearanceMetres == nil
                else { return false }
            }
            if let sheet { return sheet.isValid && !sheet.motions.isEmpty && chamber == nil && withSheet(nil) == .rest }
            guard let anchor, let axis else { return withChamber(nil) == .rest }
            let radius = Float(supportRadius)
            return (0..<3).allSatisfy { Float(anchor[$0]).isFinite } &&
                abs(simd_length_squared(axis) - 1) <= 1e-8 &&
                radius.isFinite && radius > 0 && displacement.isFinite &&
                (0...supportRadius / 2).contains(displacement) && velocity.isFinite
        }

        func withChamber(_ chamber: ChamberCheckpoint?) -> Self {
            Self(anchor: anchor, axis: axis, supportRadius: supportRadius, displacement: displacement,
                 velocity: velocity, chamber: chamber, sheet: sheet, runningTool: runningTool)
        }

        func withSheet(_ sheet: ImportedSheetPress.State?) -> Self {
            Self(anchor: anchor, axis: axis, supportRadius: supportRadius, displacement: displacement,
                 velocity: velocity, chamber: chamber, sheet: sheet, runningTool: runningTool)
        }

        func withRunningTool(_ runningTool: ImportedSheetPress.State.Contact?) -> Self {
            Self(anchor: anchor, axis: axis, supportRadius: supportRadius, displacement: displacement,
                 velocity: velocity, chamber: chamber, sheet: sheet, runningTool: runningTool)
        }

        func hasSamePressGeometry(as other: Self) -> Bool {
            anchor == other.anchor && axis == other.axis && supportRadius == other.supportRadius &&
                displacement == other.displacement
        }
    }

    struct PatchVertex {
        let index: Int
        let position: SIMD3<Double>
        let normal: SIMD3<Double>?
        let weight: Double
        let gradient: SIMD3<Double>
    }

    struct StaticBearing {
        struct Key: Equatable {
            let balloonModelID: UUID
            let balloonPose: MembranePose
            let toolID: UUID
            let toolModelID: UUID
            let toolPose: MembranePose
        }

        let key: Key
        let contact: ImportedRigidContact.SurfaceContact
    }

    static let responseRate = 30.0
    private static let chamberResponseRate = 20.0
    private static let ambientPressure = 101_325.0
    private static let chamberRestTolerance = 1e-9
    private let mesh: PhotoMesh
    private let index: ImportedRigidContact
    /// A generic shell conforms to any prop instead of the Donut prototype's single radial patch,
    /// which moves its paired inner and outer walls together under a small pad.
    private var sheetPress: ImportedSheetPress?
    private var sheetMismatch = false
    private var patch: [PatchVertex] = []
    private var chamber: DonutAirChamber?
    private var chamberVolumeFunction: SIMD2<Double>?
    private(set) var checkpoint: Checkpoint
    private(set) var surface: ImportedMembraneSurface?
    private var patchPositions: [Int: SIMD3<Float>] = [:]
    /// Moved vertices for the narrow-phase queries. A conforming press builds them on demand.
    var collisionPositions: [Int: SIMD3<Float>] { sheetPress?.collisionPositions ?? patchPositions }
    var staticBearing: StaticBearing?
    var isBoundToMesh: Bool {
        guard !sheetMismatch, checkpoint.anchor == nil || !patch.isEmpty else { return false }
        guard let parameters = checkpoint.chamber else { return true }
        guard let chamber else { return false }
        return abs(parameters.amplitude) <= amplitudeLimit(in: chamber) && airState != nil
    }

    var loadedPressPatch: ImportedRigidContact.LoadedPressPatch? {
        guard checkpoint.displacement > 0, let anchor = checkpoint.anchor, let axis = checkpoint.axis else { return nil }
        return ImportedRigidContact.LoadedPressPatch(anchor: anchor, axis: axis, radius: checkpoint.supportRadius)
    }

    var activePressVertices: [PatchVertex] {
        checkpoint.displacement > 0 ? patch : []
    }

    var localVolumeField: DonutAirChamber.LocalField? {
        let active = activePressVertices
        guard let axis = checkpoint.axis, !active.isEmpty else { return nil }
        return DonutAirChamber.LocalField(axis: axis, amplitudes: active.map {
            (index: $0.index, amplitude: $0.weight * checkpoint.displacement)
        })
    }

    var airState: AirState? {
        guard let chamber, let parameters = checkpoint.chamber, let function = chamberVolumeFunction else { return nil }
        return Self.airState(in: chamber, function: function, parameters: parameters)
    }

    /// With `sheet`, the membrane is a generic shell's conforming press; `scale` is the shell's surface scale.
    init(mesh: PhotoMesh, indexedBy index: ImportedRigidContact, checkpoint: Checkpoint = .rest,
         chamber: DonutAirChamber? = nil, sheet: ImportedSurfaceForce.Adjacency? = nil, scale: Double = 0) {
        self.mesh = mesh
        self.index = index
        if let sheet, chamber == nil, checkpoint.withSheet(nil) == .rest {
            let saved = checkpoint.isValid ? checkpoint.sheet : nil
            sheetPress = ImportedSheetPress(mesh: mesh, index: index, sheet: sheet, scale: scale, restoring: saved)
            sheetMismatch = sheetPress == nil || (checkpoint.sheet != nil && saved == nil)
            self.checkpoint = .rest
            surface = sheetPress?.surface
            return
        }
        sheetMismatch = checkpoint.sheet != nil
        self.checkpoint = checkpoint.isValid && checkpoint.sheet == nil ? checkpoint : .rest
        if let anchor = self.checkpoint.anchor {
            patch = makePatch(at: anchor, radius: self.checkpoint.supportRadius)
        }
        if let chamber, self.checkpoint.chamber != nil {
            self.chamber = chamber
            chamberVolumeFunction = volumeFunction(in: chamber)
        } else if let chamber {
            setAirChamber(chamber)
            return
        }
        rebuildSurface()
    }

    @discardableResult
    mutating func setAirChamber(_ chamber: DonutAirChamber?) -> Bool {
        guard let chamber else {
            self.chamber = nil
            chamberVolumeFunction = nil
            checkpoint = checkpoint.withChamber(nil)
            rebuildSurface()
            return true
        }
        if self.chamber != nil, checkpoint.chamber != nil { return airState != nil }
        let function = volumeFunction(in: chamber)
        let parameters = checkpoint.chamber ?? ChamberCheckpoint(chargeVolume: function.x, amplitude: 0, velocity: 0)
        guard parameters.isValid, abs(parameters.amplitude) <= amplitudeLimit(in: chamber),
              Self.airState(in: chamber, function: function, parameters: parameters) != nil else {
            return false
        }
        self.chamber = chamber
        chamberVolumeFunction = function
        checkpoint = checkpoint.withChamber(parameters)
        rebuildSurface()
        return true
    }

    /// A generic shell's press conforms to every prop it meets, rather than to one deepest contact.
    var conforms: Bool { sheetPress != nil }

    /// Whether the running press last followed this prop at this pose (balloon frame): a conforming
    /// press's contacts (BB-D23), or the prop the single patch last pressed under (BB-D24).
    func pressFollows(_ id: UUID, origin: SIMD3<Double>, rotation: simd_quatd) -> Bool {
        if let sheetPress { return sheetPress.follows(id, origin: origin, rotation: rotation) }
        guard let tool = checkpoint.runningTool, tool.tool == id else { return false }
        return tool.matches(origin: origin, rotation: rotation)
    }

    /// What an open force or sculpt layer must stay clear of: a conforming press's edited bounds, or the
    /// single-patch press's support sphere.
    enum PressedExtent {
        case edited(ImportedRigidContact.Bounds)
        case patch(ImportedMembraneSurface)
    }

    /// The press as of its published display; nil while it shows nothing.
    var pressedExtent: PressedExtent? {
        guard let surface else { return nil }
        return sheetPress.map { .edited($0.editBounds) } ?? .patch(surface)
    }

    /// The press after the latest step, for a layer tested within the same frame: a conforming press
    /// gives its current edited bounds without building its display. Nil while it shows nothing.
    mutating func steppedExtent() -> PressedExtent? {
        guard sheetPress != nil else { return surface.map { .patch($0) } }
        return sheetPress?.pressedBounds().map { .edited($0) }
    }

    /// Build a conforming press's display after a frame's steps; only the last step of a frame is shown.
    mutating func publishDisplay() {
        guard sheetPress != nil else { return }
        sheetPress?.publishDisplay()
        surface = sheetPress?.surface
    }

    /// What a project saves. A conforming press keeps its single-patch fields at rest.
    var persistentCheckpoint: Checkpoint {
        sheetPress.map { Checkpoint.rest.withSheet($0.state) } ?? checkpoint
    }

    /// Where the press pushes the shell (local metres) and its largest displacement.
    var pressSummary: (anchor: SIMD3<Double>, displacement: Double)? {
        if let sheetPress {
            return sheetPress.contactCenter.map { ($0, sheetPress.largestDisplacement) }
        }
        return checkpoint.anchor.map { ($0, checkpoint.displacement) }
    }

    /// A conforming press's step. Its display (`surface`) waits for `publishDisplay` after the frame's steps.
    mutating func advance(tools: [ImportedSheetPress.Tool], by seconds: Double) {
        guard sheetPress != nil else { return }
        // In place, so the press's per-vertex arrays are not copied every step.
        sheetPress?.advance(tools: tools, by: seconds)
        staticBearing = nil
    }

    /// A single-patch step. `tool` is the prop that gave `contact`, in the balloon frame; while the patch
    /// stays loaded under it, it is kept as the running pose (BB-D24).
    mutating func advance(contact: ImportedRigidContact.SurfaceContact?, supportRadius: Double, by seconds: Double,
                          tool: ImportedSheetPress.State.Contact? = nil) {
        guard seconds.isFinite, seconds > 0 else { return }
        let previous = checkpoint
        let previousPatch = chamber == nil ? [] : patch
        advancePress(contact: contact, supportRadius: supportRadius, by: seconds)
        checkpoint = checkpoint.withRunningTool(contact != nil && checkpoint.anchor != nil ? tool : nil)
        let pressChanged = !checkpoint.hasSamePressGeometry(as: previous)
        if let chamber, let parameters = checkpoint.chamber {
            let cachedFunction = pressChanged ? nil : chamberVolumeFunction
            let function = cachedFunction ?? volumeFunction(in: chamber)
            guard function.x.isFinite, function.x > 0, function.y.isFinite,
                  let updated = Self.stepChamber(parameters, in: chamber, function: function,
                                                 amplitudeLimit: amplitudeLimit(in: chamber), by: seconds) else {
                checkpoint = previous
                patch = previousPatch
                return
            }
            chamberVolumeFunction = function
            checkpoint = checkpoint.withChamber(updated)
        }
        if pressChanged || checkpoint.chamber?.amplitude != previous.chamber?.amplitude { rebuildSurface() }
    }

    private mutating func advancePress(contact: ImportedRigidContact.SurfaceContact?, supportRadius: Double,
                                      by seconds: Double) {
        if contact?.contact.depth == 0, loadedPressPatch != nil {
            // Do not unload an already deformed patch when the tool is still bearing on it.
            checkpoint = Checkpoint(anchor: checkpoint.anchor, axis: checkpoint.axis,
                                    supportRadius: checkpoint.supportRadius, displacement: checkpoint.displacement,
                                    velocity: 0, chamber: checkpoint.chamber)
            return
        }
        let rate = Self.responseRate
        let decay = exp(-rate * seconds)
        var anchor = checkpoint.anchor
        var axis = checkpoint.axis
        var radius = checkpoint.supportRadius
        var target = 0.0
        if let witness = contact {
            let hit = witness.contact
            let length = simd_length(hit.normal)
            if length.isFinite, length > 0, hit.depth.isFinite, hit.depth >= 0,
               Float(supportRadius).isFinite, Float(supportRadius) > 0 {
                let normal = hit.normal / length
                let follow = 1 - decay
                anchor = anchor.map { $0 + follow * (witness.supportPoint - $0) } ?? witness.supportPoint
                radius = radius > 0 ? radius + follow * (supportRadius - radius) : supportRadius
                let blended = axis.map { $0 + follow * (witness.supportAxis - $0) } ?? witness.supportAxis
                let blendedLength = simd_length(blended)
                let direction = blendedLength > 0 ? blended / blendedLength : witness.supportAxis
                axis = direction

                // Residual penetration is measured on the displaced mesh. Add its already-applied motion at the same source point.
                let required = hit.point - witness.restPoint + hit.depth * normal
                target = min(radius / 2, max(0, simd_dot(required, direction)))
            }
        }
        guard let anchor, let axis else { return }

        // The closed-form critically damped spring keeps velocity in the checkpoint.
        let offset = checkpoint.displacement - target
        let slope = checkpoint.velocity + rate * offset
        let next = target + (offset + slope * seconds) * decay
        let velocity = (checkpoint.velocity - rate * slope * seconds) * decay
        guard next.isFinite, velocity.isFinite else {
            settlePress()
            return
        }
        // The compact field's maximum gradient is below 2 / radius; the clamp keeps its Jacobian positive.
        let displacement = max(0, min(radius / 2, next))
        let quiet = radius * 1e-6
        if target == 0, displacement <= quiet, abs(velocity) <= rate * quiet {
            settlePress()
            return
        }
        let updated = Checkpoint(anchor: anchor, axis: axis, supportRadius: radius, displacement: displacement,
                                 velocity: displacement == next ? velocity : 0, chamber: checkpoint.chamber)
        guard updated.isValid else {
            settlePress()
            return
        }
        let patchMoved = anchor != checkpoint.anchor || radius != checkpoint.supportRadius
        if patchMoved {
            patch = makePatch(at: anchor, radius: radius)
            guard !patch.isEmpty else {
                settlePress()
                return
            }
        }
        checkpoint = updated
    }

    private func volumeFunction(in chamber: DonutAirChamber) -> SIMD2<Double> {
        guard let axis = checkpoint.axis, checkpoint.displacement > 0 else {
            return SIMD2(chamber.referenceVolume, chamber.referenceExpansionDerivative)
        }
        let local = patch.map { (index: $0.index, amplitude: $0.weight * checkpoint.displacement) }
        return chamber.volumeFunction(localAxis: axis, localAmplitudes: local)
    }

    static func airState(in chamber: DonutAirChamber, function: SIMD2<Double>,
                         parameters: ChamberCheckpoint?) -> AirState? {
        let amplitude = parameters?.amplitude ?? 0
        let volume = function.x + function.y * amplitude
        guard function.x.isFinite, function.x > 0, volume.isFinite, volume > 0 else { return nil }
        let pressure = parameters.map { Self.pressure(chargeVolume: $0.chargeVolume, volume: volume) } ?? 0
        guard pressure.isFinite else { return nil }
        return AirState(referenceVolume: chamber.referenceVolume, chargeVolume: parameters?.chargeVolume,
                        pressOnlyVolume: function.x, volume: volume, gaugePressure: pressure, amplitude: amplitude)
    }

    private static func pressure(chargeVolume: Double, volume: Double) -> Double {
        // Isothermal fixed gas amount, measured relative to the ambient pressure at sealing.
        ambientPressure * ((chargeVolume - volume) / volume)
    }

    static func stepChamber(_ remembered: ChamberCheckpoint, in chamber: DonutAirChamber,
                            function: SIMD2<Double>, amplitudeLimit limit: Double,
                            by seconds: Double) -> ChamberCheckpoint? {
        // The prototype's wall mode uses the neutral gas tangent as its elastic stiffness (N/m).
        let derivative = chamber.referenceExpansionDerivative
        let stiffness = Self.ambientPressure * derivative * derivative / chamber.referenceVolume
        let minimumVolume = function.x * Double.ulpOfOne
        let volumeLimit = function.y == 0 ? 0 : (minimumVolume - function.x) / function.y
        let lower = function.y > 0 ? max(-limit, volumeLimit) : -limit
        let upper = function.y < 0 ? min(limit, volumeLimit) : limit
        func balance(at amplitude: Double) -> Double {
            let volume = max(minimumVolume, function.x + function.y * amplitude)
            let gasForce = Self.pressure(chargeVolume: remembered.chargeVolume, volume: volume) * function.y
            return stiffness * amplitude - gasForce
        }
        let equilibrium: Double
        if balance(at: 0) == 0 {
            equilibrium = 0
        } else if balance(at: lower) >= 0 {
            equilibrium = lower
        } else if balance(at: upper) <= 0 {
            equilibrium = upper
        } else {
            // dV/da is constant for the two single-axis fields; the residual is monotone.
            var left = lower
            var right = upper
            for _ in 0..<36 {
                let middle = (left + right) / 2
                if balance(at: middle) > 0 { right = middle } else { left = middle }
            }
            equilibrium = (left + right) / 2
        }
        let rate = Self.chamberResponseRate
        let decay = exp(-rate * seconds)
        let offset = remembered.amplitude - equilibrium
        let slope = remembered.velocity + rate * offset
        let next = equilibrium + (offset + slope * seconds) * decay
        let velocity = (remembered.velocity - rate * slope * seconds) * decay
        guard next.isFinite, velocity.isFinite else { return nil }
        let amplitude = min(upper, max(lower, next))
        let getsQuiet = equilibrium == 0 && abs(amplitude) <= Self.chamberRestTolerance &&
            abs(velocity) <= rate * Self.chamberRestTolerance
        let updated = ChamberCheckpoint(chargeVolume: remembered.chargeVolume,
                                        amplitude: getsQuiet ? 0 : amplitude,
                                        velocity: getsQuiet || amplitude != next ? 0 : velocity)
        return Self.airState(in: chamber, function: function, parameters: updated) == nil ? nil : updated
    }

    func amplitudeLimit(in chamber: DonutAirChamber) -> Double {
        let limit = chamber.amplitudeLimit
        guard let anchor = checkpoint.anchor, checkpoint.displacement > 0,
              simd_distance(anchor, chamber.expansionCenter) < checkpoint.supportRadius + chamber.patchRadius
        else { return limit }
        // Each compact gradient peaks at 8/(3√3 × radius). Bound their sum when they overlap.
        let compactReciprocalMaximumGradient = 3 * sqrt(3.0) / 8
        let pressFraction = checkpoint.displacement / checkpoint.supportRadius
        return min(limit, (0.99 * compactReciprocalMaximumGradient - pressFraction) * chamber.patchRadius)
    }

    private func makePatch(at anchor: SIMD3<Double>, radius: Double) -> [PatchVertex] {
        let sourceNormals = mesh.normals
        return index.vertexIndices(near: anchor, radius: radius).compactMap { vertexIndex in
            let position = SIMD3<Double>(mesh.positions[vertexIndex])
            let relative = (position - anchor) / radius
            let remaining = 1 - simd_length_squared(relative)
            guard remaining > 0 else { return nil }
            let normal = sourceNormals.flatMap { $0.indices.contains(vertexIndex) ? SIMD3<Double>($0[vertexIndex]) : nil }
            return PatchVertex(index: vertexIndex, position: position, normal: normal,
                               weight: remaining * remaining, gradient: (-4 * remaining / radius) * relative)
        }
    }

    private mutating func settlePress() {
        checkpoint = Checkpoint.rest.withChamber(checkpoint.chamber)
        patch = []
    }

    private mutating func rebuildSurface() {
        // A bearing is only valid for the collision surface it was found on.
        staticBearing = nil
        if let chamber, let amplitude = checkpoint.chamber?.amplitude, amplitude != 0 {
            rebuildSealedSurface(chamber, amplitude: amplitude)
            return
        }
        guard let anchor = checkpoint.anchor, let axis = checkpoint.axis, checkpoint.displacement > 0,
              !patch.isEmpty else {
            surface = nil
            patchPositions = [:]
            return
        }
        let push = checkpoint.displacement * axis
        let edits = patch.compactMap { vertex -> ImportedMembraneSurface.VertexEdit? in
            let position = SIMD3<Float>(vertex.position + vertex.weight * push)
            guard position != SIMD3<Float>(vertex.position) else { return nil }
            let normal = vertex.normal.flatMap { rest -> SIMD3<Float>? in
                // Transform the authored normal by the inverse transpose of the local displacement gradient.
                let denominator = 1 + simd_dot(vertex.gradient, push)
                let displaced = rest - (simd_dot(push, rest) / denominator) * vertex.gradient
                let length = simd_length(displaced)
                return length.isFinite && length > 0 ? SIMD3<Float>(displaced / length) : nil
            }
            return ImportedMembraneSurface.VertexEdit(index: vertex.index, position: position, normal: normal)
        }
        surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: anchor, amplitude: checkpoint.displacement,
                                                               supportRadius: checkpoint.supportRadius, edits: edits)
        patchPositions = Dictionary(uniqueKeysWithValues: edits.map { ($0.index, $0.position) })
    }

    private mutating func rebuildSealedSurface(_ chamber: DonutAirChamber, amplitude: Double) {
        let pressPush = checkpoint.displacement * (checkpoint.axis ?? .zero)
        let chamberPush = amplitude * DonutAirChamber.expansionAxis
        func edit(at index: Int, press: PatchVertex?, chamberWeight: Double,
                  chamberGradient: SIMD3<Double>) -> ImportedMembraneSurface.VertexEdit? {
            Self.sealedVertexEdit(mesh: mesh, index: index, press: press, pressPush: pressPush,
                                  chamberWeight: chamberWeight, chamberGradient: chamberGradient, chamberPush: chamberPush)
        }

        let local = checkpoint.displacement > 0 ? patch : []
        var edits: [ImportedMembraneSurface.VertexEdit] = []
        edits.reserveCapacity(local.count + chamber.activeExpansionIndices.count)
        var pending = local.makeIterator()
        var press = pending.next()
        for vertexIndex in chamber.activeExpansionIndices {
            while let vertex = press, vertex.index < vertexIndex {
                if let changed = edit(at: vertex.index, press: vertex, chamberWeight: 0, chamberGradient: .zero) {
                    edits.append(changed)
                }
                press = pending.next()
            }
            let overlap = press.flatMap { $0.index == vertexIndex ? $0 : nil }
            let field = chamber.expansionWeightAndGradient(at: vertexIndex)
            if let changed = edit(at: vertexIndex, press: overlap, chamberWeight: field.weight,
                                  chamberGradient: field.gradient) {
                edits.append(changed)
            }
            if overlap != nil { press = pending.next() }
        }
        while let vertex = press {
            if let changed = edit(at: vertex.index, press: vertex, chamberWeight: 0, chamberGradient: .zero) {
                edits.append(changed)
            }
            press = pending.next()
        }
        surface = edits.isEmpty ? nil : ImportedMembraneSurface(anchor: checkpoint.anchor ?? .zero,
                                                               amplitude: checkpoint.displacement,
                                                               supportRadius: checkpoint.supportRadius, edits: edits)
        patchPositions = Dictionary(uniqueKeysWithValues: edits.map { ($0.index, $0.position) })
    }

    static func sealedVertexEdit(mesh: PhotoMesh, index: Int, press: PatchVertex?, pressPush: SIMD3<Double>,
                                 chamberWeight: Double, chamberGradient: SIMD3<Double>,
                                 chamberPush: SIMD3<Double>) -> ImportedMembraneSurface.VertexEdit? {
        let original = mesh.positions[index]
        let pressWeight = press?.weight ?? 0
        let position = SIMD3<Float>(SIMD3<Double>(original) + pressWeight * pressPush + chamberWeight * chamberPush)
        guard position != original else { return nil }
        let normal = mesh.normals.flatMap { source -> SIMD3<Float>? in
            guard source.indices.contains(index) else { return nil }
            let pressGradient = press?.gradient ?? .zero
            let rest = SIMD3<Double>(source[index])
            // Invert the transpose of the combined two rank-one displacement gradients.
            let a = 1 + simd_dot(pressGradient, pressPush)
            let b = simd_dot(chamberGradient, pressPush)
            let c = simd_dot(pressGradient, chamberPush)
            let d = 1 + simd_dot(chamberGradient, chamberPush)
            let determinant = a * d - b * c
            guard determinant.isFinite, determinant > 0 else { return nil }
            let e = simd_dot(pressPush, rest)
            let f = simd_dot(chamberPush, rest)
            let displaced = rest - ((d * e - b * f) / determinant) * pressGradient -
                ((a * f - c * e) / determinant) * chamberGradient
            let length = simd_length(displaced)
            return length.isFinite && length > 0 ? SIMD3<Float>(displaced / length) : nil
        }
        return ImportedMembraneSurface.VertexEdit(index: index, position: position, normal: normal)
    }

}
