import Foundation
import simd

struct PhotoMesh: Sendable {
  let positions: [SIMD3<Float>]
  let indices: [UInt32]
  var normals: [SIMD3<Float>]? = nil
  var texcoords: [Int: [SIMD2<Float>]] = [:]
  var vertexColors: [SIMD4<Float>]? = nil
  var reversesWinding = false
}

struct PadInput: Decodable {
  let positions: [[Float]]
  let indices: [UInt32]
  let size: [Float]
}

func vector(_ coordinates: [Float]) -> SIMD3<Float> {
  precondition(coordinates.count == 3 && coordinates.allSatisfy(\.isFinite))
  return SIMD3(coordinates[0], coordinates[1], coordinates[2])
}

func rotation(_ degrees: [Float]) -> simd_quatd {
  let radians = vector(degrees) * (.pi / 180)
  let x = simd_quatf(angle: radians.x, axis: [1, 0, 0])
  let y = simd_quatf(angle: radians.y, axis: [0, 1, 0])
  let z = simd_quatf(angle: radians.z, axis: [0, 0, 1])
  return simd_normalize(simd_quatd(vector: SIMD4<Double>((z * y * x).vector)))
}

struct Waypoint: Codable {
  let name: String
  let centers: [SIMD3<Float>]
  let travelSteps: Int
  let holdSteps: Int
}
let a = CommandLine.arguments
precondition(a.count == 7)
let rawPoints = try Data(contentsOf: URL(fileURLWithPath: a[1]))
let rawIndices = try Data(contentsOf: URL(fileURLWithPath: a[2]))
let points = rawPoints.withUnsafeBytes { buffer -> [SIMD3<Float>] in
  let values = buffer.bindMemory(to: Float.self)
  return stride(from: 0, to: values.count, by: 3).map {
    [values[$0], values[$0 + 1], values[$0 + 2]]
  }
}
let triangles = rawIndices.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
let rawNormals = try Data(contentsOf: URL(fileURLWithPath: a[6]))
let normals = rawNormals.withUnsafeBytes { bytes -> [SIMD3<Float>] in
  let floats = bytes.bindMemory(to: Float.self)
  return stride(from: 0, to: floats.count, by: 3).map {
    [floats[$0], floats[$0 + 1], floats[$0 + 2]]
  }
}
let donut = PhotoMesh(positions: points, indices: triangles, normals: normals)
let exact = ImportedRigidContact(meshes: [donut])
let padData = try JSONDecoder().decode(
  PadInput.self, from: Data(contentsOf: URL(fileURLWithPath: a[3])))
let pad = ImportedRigidContact(meshes: [
  PhotoMesh(positions: padData.positions.map(vector), indices: padData.indices)
])
let radius = 0.75 * Double(simd_reduce_min(vector(padData.size)))
let sides = ["PositiveZ", "Oblique"]
let toolIDs = [UUID(), UUID()]
let origin = SIMD3<Float>(0, 1.15, 0)
let step = Double(Float(1) / 120)
let path = try JSONDecoder().decode(
  [Waypoint].self, from: Data(contentsOf: URL(fileURLWithPath: a[4])))
let rotations = [rotation([0, 0, 0]), rotation([0, 100, 0])]
var world = [
  SIMD3<Float>(0.020820449, 0.012002504, 0.013499192),
  SIMD3<Float>(0.031039586, 0.013702505, -0.003791022),
].map { $0 + origin }
var joint = ImportedDoublePressMembrane(
  toolIDs: toolIDs, mesh: donut, index: exact, jointOpenSupport: true)
func geometries() -> [UUID: ImportedDoublePressMembrane.ToolContact.Geometry] {
  Dictionary(uniqueKeysWithValues: (0..<2).map { i in
    (toolIDs[i], .init(mesh: pad, origin: SIMD3<Double>(world[i])-SIMD3<Double>(origin), orientation: rotations[i]))
  })
}
func contacts(_ state: ImportedDoublePressMembrane) -> [UUID: ImportedDoublePressMembrane
  .ToolContact]
{
  var result: [UUID: ImportedDoublePressMembrane.ToolContact] = [:]
  for i in 0..<2 {
    let id = toolIDs[i]
    if let witness = exact.exteriorContact(
      with: pad, obstacleOrigin: SIMD3<Double>(world[i]) - SIMD3<Double>(origin),
      obstacleRotation: rotations[i], positions: state.collisionPositions,
      loadedPatch: state.presses[id]?.loadedPressPatch)
    {
      result[id] = .init(witness: witness, supportRadius: radius,
                         geometry: .init(mesh: pad, origin: SIMD3<Double>(world[i])-SIMD3<Double>(origin),
                                         orientation: rotations[i]))
    }
  }
  return result
}
var minX = points.map(\.x)
for i in stride(from: 0, to: triangles.count, by: 3) {
  let corners = [Int(triangles[i]), Int(triangles[i + 1]), Int(triangles[i + 2])]
  let lower = corners.map { points[$0].x }.min()!
  for corner in corners { minX[corner] = min(minX[corner], lower) }
}
var checkedResume = false
var heldPauseChecks = 0
var rows = [[String: Any]]()
for (phase, w) in path.enumerated() {
  let start = world
  let end = w.centers.map { $0 + origin }
  var peakActive = 0
  var peakShared = 0
  var sustained = 0
  var longest = 0
  var clearHeldSteps = 0
  var last: [String: Any] = [:]
  for k in 1...(w.travelSteps + w.holdSteps) {
    if k <= w.travelSteps {
      world = (0..<2).map {
        k == w.travelSteps
          ? end[$0] : start[$0] + (Float(k) / Float(w.travelSteps)) * (end[$0] - start[$0])
      }
    }
    let witnesses = contacts(joint)
    if phase == path.count - 1 && k == w.travelSteps {
      let blocked = (0..<2).contains { id in
        exact.hasPlacementPenetration(
          with: pad, obstacleOrigin: SIMD3<Double>(world[id]) - SIMD3<Double>(origin),
          obstacleRotation: rotations[id], positions: joint.collisionPositions)
      }
      precondition(
        !blocked && !joint.collisionPositions.isEmpty,
        "clear resume with residual membrane displacement")
      var reference = joint
      reference.advance(contacts: witnesses, geometries: geometries(), by: step)
      let frozen = joint.checkpoint
      joint.advance(contacts: [:], by: 0)
      precondition(joint.checkpoint == frozen)
      joint.advance(contacts: contacts(joint), geometries: geometries(), by: step)
      precondition(
        joint.checkpoint != frozen && joint.checkpoint == reference.checkpoint
          && joint.surface == reference.surface)
      checkedResume = true
    } else {
      joint.advance(contacts: witnesses, geometries: geometries(), by: step)
    }
    if (phase == 5 || phase == 9) && k > w.travelSteps && joint.contacts.count == 2 {
      if !(0..<2).contains(where: { i in
        exact.hasPlacementPenetration(with: pad, obstacleOrigin: SIMD3<Double>(world[i]) - SIMD3<Double>(origin),
                                      obstacleRotation: rotations[i], positions: joint.collisionPositions)
      }) { clearHeldSteps += 1 }
    }
    let local = toolIDs.map { joint.presses[$0]! }
    let edits = local.map {
      Dictionary(uniqueKeysWithValues: ($0.surface?.edits ?? []).map { ($0.index, $0.position) })
    }
    let shared = Set(edits[0].keys).intersection(edits[1].keys)
    var bothEffective = 0
    var maxDeficit = 0.0
    var bestDistance = 0.0
    var example: [String: Any] = [:]
    for i in shared {
      guard joint.collisionPositions[i] != nil else { continue }
      let actual = joint.collisionPositions[i]!
      let distance = edits.map { simd_distance(SIMD3<Double>(actual), SIMD3<Double>($0[i]!)) }
      let quantization = simd_length(
        SIMD3<Double>(Double(actual.x.ulp), Double(actual.y.ulp), Double(actual.z.ulp)))
      if !joint.finiteCorrectedVertexIDs.contains(i) && distance.min()! > quantization {
        bothEffective += 1
        if distance.min()! > bestDistance {
          bestDistance = distance.min()!
          example = [
            "sourceVertex": i, "distanceToEitherSingleMetres": distance,
            "coordinateULPMetres": quantization,
          ]
        }
      }
      for j in 0..<2 {
        let n = local[j].checkpoint.axis!
        maxDeficit = max(
          maxDeficit, simd_dot(SIMD3<Double>(edits[j][i]!) - SIMD3<Double>(actual), n))
      }
    }
    let published = joint.surface?.edits ?? []
    precondition(
      published.allSatisfy { edit in
        guard let normal = edit.normal else { return false }
        return normal.x.isFinite && normal.y.isFinite && normal.z.isFinite
          && simd_length(normal) > 0
      })
    if maxDeficit > 0 {
      let bound =
        published.map { p in
          simd_length(
            SIMD3<Double>(
              Double(p.position.x.ulp), Double(p.position.y.ulp), Double(p.position.z.ulp)))
        }.max() ?? 0
      precondition(maxDeficit <= bound)
    }
    peakShared = max(peakShared, shared.count)
    if joint.contacts.count == 2 { peakActive = max(peakActive, bothEffective) }
    sustained = k > w.travelSteps && joint.contacts.count == 2 && !shared.isEmpty ? sustained + 1 : 0
    longest = max(longest, sustained)
    last = [
      "witnessExample": example, "bothLiveWitnesses": joint.contacts.count == 2,
      "publishedLocal": edits.map(\.count), "shared": shared.count, "bothEffective": bothEffective,
      "maxDeficitMetres": maxDeficit, "combined": joint.collisionPositions.count,
      "localDisplacement": local.map { $0.checkpoint.displacement },
    ]
    precondition(joint.collisionPositions.count == Set(published.map(\.index)).count)
    precondition(
      joint.collisionPositions.allSatisfy { minX[$0.key] > 0.00672146 && $0.value.x > 0.00672146 })
  }
  let changed = joint.collisionPositions
  var affectedFaces = 0
  var inverted = 0
  for i in stride(from: 0, to: triangles.count, by: 3) {
    let a = Int(triangles[i])
    let b = Int(triangles[i + 1])
    let c = Int(triangles[i + 2])
    if changed[a] == nil && changed[b] == nil && changed[c] == nil { continue }
    affectedFaces += 1
    let restN = simd_cross(points[b] - points[a], points[c] - points[a])
    let va = changed[a] ?? points[a]
    let vb = changed[b] ?? points[b]
    let vc = changed[c] ?? points[c]
    if simd_dot(restN, simd_cross(vb - va, vc - va)) <= 0 { inverted += 1 }
  }
  precondition(inverted == 0)
  let postStepContacts = contacts(joint)
  last["toolContactDepthMetres"] = toolIDs.map { postStepContacts[$0]?.witness.contact.depth ?? 0 }
  last["placementGateBlocksPad"] = (0..<2).map { i in
    exact.hasPlacementPenetration(with: pad, obstacleOrigin: SIMD3<Double>(world[i]) - SIMD3<Double>(origin),
                                  obstacleRotation: rotations[i], positions: joint.collisionPositions)
  }
  if phase == 5 || phase == 9 {
    let blocked = last["placementGateBlocksPad"] as! [Bool]
    let frozen = joint
    joint.advance(contacts: [:], by: 0)
    precondition(frozen.surface == joint.surface && frozen.checkpoint == joint.checkpoint)
    var uninterrupted = frozen
    uninterrupted.advance(contacts: contacts(frozen), geometries: geometries(), by: step)
    var resumed = joint
    resumed.advance(contacts: contacts(joint), geometries: geometries(), by: step)
    let afterStepClear = !(0..<2).contains { i in
      exact.hasPlacementPenetration(with: pad, obstacleOrigin: SIMD3<Double>(world[i])-SIMD3<Double>(origin),
                                    obstacleRotation: rotations[i], positions: resumed.collisionPositions)
    }
    last["clearAfterResumedHeldStep"] = afterStepClear
    let same = resumed.surface == uninterrupted.surface && resumed.checkpoint == uninterrupted.checkpoint &&
               resumed.contacts.count == 2 && afterStepClear
    last["heldResumeThroughOriginalGate"] = !blocked.contains(true) && same
    if !blocked.contains(true) && same { heldPauseChecks += 1 }
    let export = joint.collisionPositions.keys.sorted().map { i -> [Double] in
      let p = joint.collisionPositions[i]!
      return [Double(i),Double(p.x),Double(p.y),Double(p.z)]
    }
    let dump: [String:Any] = ["phase":phase,"positions":export,"padCenters":world.map { p in
      let q = SIMD3<Double>(p)-SIMD3<Double>(origin); return [q.x,q.y,q.z]
    },"padRotations":rotations.map { q in [q.vector.x,q.vector.y,q.vector.z,q.vector.w] }]
    let dest=URL(fileURLWithPath:a[5]).deletingLastPathComponent().appendingPathComponent("hold-\(phase).json")
    try JSONSerialization.data(withJSONObject:dump).write(to:dest)
  }
  last["bothClearHeldSteps"] = clearHeldSteps
  last["finiteCorrectedVertexCount"] = joint.finiteCorrectedVertexIDs.count
  last["finiteFaceContacts"] = joint.finiteFaceContacts.count
  last["affectedTrianglesChecked"] = affectedFaces
  last["localClearResumeCompared"] = checkedResume
  last["phase"] = phase
  last["action"] = w.name
  last["peakIndependentEffectsWithBothWitnesses"] = peakActive
  last["peakShared"] = peakShared
  last["longestConsecutiveHeldStepsWithBothWitnesses"] = longest
  rows.append(last)
}
try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(
  to: URL(fileURLWithPath: a[5]))

// The same pair of held poses is reached with opposite pad arrival orders.
let heldPhases = rows.filter {
  ($0["bothEffective"] as? Int ?? 0) > 0 && $0["bothLiveWitnesses"] as? Bool == true
}
precondition(heldPhases.count == 2 && checkedResume && heldPauseChecks == 2)
for hold in heldPhases {
  let index = hold["phase"] as! Int
  precondition(
    hold["longestConsecutiveHeldStepsWithBothWitnesses"] as? Int == path[index].holdSteps)
  precondition(hold["bothClearHeldSteps"] as? Int == path[index].holdSteps)
  precondition(hold["finiteFaceContacts"] as? Int == 2)
  precondition(hold["heldResumeThroughOriginalGate"] as? Bool == true)
  let remaining = rows[index + 1]["publishedLocal"] as! [Int]
  let removed = heldPhases.first!["phase"] as! Int == index ? 0 : 1
  precondition(remaining[removed] == 0 && remaining[1 - removed] > 0)
  precondition(rows[index + 2]["combined"] as? Int == 0)
}
