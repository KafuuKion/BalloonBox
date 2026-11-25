import Foundation
import simd

enum VRMSpringBone {
    enum Failure: LocalizedError {
        case invalidContainer, unsupportedVersion, invalidChain, invalidPose

        var errorDescription: String? {
            switch self {
            case .invalidContainer: "无法读取VRM弹簧骨描述。"
            case .unsupportedVersion: "弹簧骨试验支持VRM 1.0。"
            case .invalidChain: "VRM弹簧骨链的节点、骨长或参数无效。"
            case .invalidPose: "VRM弹簧骨无法使用当前姿势矩阵。"
            }
        }
    }

    struct Rig: Sendable {
        fileprivate struct Segment: Sendable {
            let head: Int
            let tailInHead: SIMD3<Float>
            let stiffness: Float
            let gravity: SIMD3<Float>
            let drag: Float
            let subtree: Range<Int>
        }

        fileprivate struct Chain: Sendable {
            let center: Int?
            let segments: [Segment]
        }

        let hasColliderReferences: Bool
        var segmentCount: Int { chains.reduce(0) { $0 + $1.segments.count } }
        fileprivate let chains: [Chain]
        fileprivate let order: [Int]
        fileprivate let nodes: [VRMDocument.Node]
        private let parents: [Int?]

        init(file: Data, document: VRMDocument) throws {
            guard document.version == .modern else { throw Failure.unsupportedVersion }
            let raw = try Self.describe(file)
            if let version = raw?.specVersion, version != "1.0" { throw Failure.unsupportedVersion }
            let topology = Self.topology(document)
            let rest = Self.matrices(nodes: document.nodes, parents: topology.parents, order: topology.order,
                                     edits: [:], placement: matrix_identity_float4x4)
            var assigned = Set<Int>()
            var valid = [Chain]()
            let springs = raw?.springs ?? []
            for spring in springs {
                let joints = spring.joints
                guard let root = joints.first, joints.allSatisfy({ joint in
                    topology.indices.indices.contains(joint.node) && topology.indices[joint.node] != nil
                }) else { throw Failure.invalidChain }
                if let center = spring.center {
                    guard topology.ranges.indices.contains(center), let range = topology.ranges[center],
                          let rootIndex = topology.indices[root.node], range.contains(rootIndex) else { throw Failure.invalidChain }
                }
                var occupied = Set([root.node])
                var segments = [Segment]()
                for (head, tail) in zip(joints, joints.dropFirst()) {
                    guard let subtree = topology.ranges[head.node], let tailIndex = topology.indices[tail.node],
                          head.node != tail.node, subtree.contains(tailIndex),
                          let headMatrix = rest[head.node], let tailMatrix = rest[tail.node] else { throw Failure.invalidChain }
                    var cursor = tail.node
                    while cursor != head.node {
                        guard occupied.insert(cursor).inserted, let parent = topology.parents[cursor] else { throw Failure.invalidChain }
                        cursor = parent
                    }
                    let tailInHead = point(headMatrix.inverse, position(tailMatrix))
                    let stiffness = head.stiffness ?? 1
                    let power = head.gravityPower ?? 0
                    let direction = head.gravityDir ?? [0, -1, 0]
                    let drag = head.dragForce ?? 0.5
                    guard unit(tailInHead) != nil, stiffness.isFinite, stiffness >= 0, power.isFinite,
                          direction.count == 3, direction.allSatisfy(\.isFinite), (0...1).contains(drag) else { throw Failure.invalidChain }
                    let gravity = power * SIMD3(direction[0], direction[1], direction[2])
                    guard finite(gravity) else { throw Failure.invalidChain }
                    segments.append(Segment(head: head.node, tailInHead: tailInHead, stiffness: stiffness,
                                            gravity: gravity, drag: drag, subtree: subtree))
                }
                guard assigned.isDisjoint(with: occupied) else { throw Failure.invalidChain }
                assigned.formUnion(occupied)
                if !segments.isEmpty { valid.append(Chain(center: spring.center, segments: segments)) }
            }
            // Ancestor chain roots precede chains attached to their descendants.
            valid.sort { $0.segments[0].subtree.lowerBound < $1.segments[0].subtree.lowerBound }
            for (index, chain) in valid.enumerated() {
                guard let center = chain.center, let centerIndex = topology.indices[center] else { continue }
                guard !valid.enumerated().contains(where: { other, candidate in
                    other != index && candidate.segments[0].subtree.contains(centerIndex)
                }) else { throw Failure.invalidChain }
            }
            chains = valid
            order = topology.order
            nodes = document.nodes
            parents = topology.parents
            hasColliderReferences = springs.contains { !($0.colliderGroups ?? []).isEmpty }
        }

        func authoredPose(localEdits: [Int: simd_float4x4] = [:],
                          worldFromModel: simd_float4x4 = matrix_identity_float4x4) -> [simd_float4x4?] {
            Self.matrices(nodes: nodes, parents: parents, order: order, edits: localEdits, placement: worldFromModel)
        }

        private static func describe(_ file: Data) throws -> Source.Extension? {
            let json = try file.withUnsafeBytes { raw -> Data in
                func word(_ offset: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
                guard raw.count >= 20, word(0) == 0x46546c67, word(4) == 2, Int(word(8)) == raw.count,
                      word(16) == 0x4e4f534a else { throw Failure.invalidContainer }
                let length = Int(word(12))
                guard length.isMultiple(of: 4), length <= raw.count - 20 else { throw Failure.invalidContainer }
                return Data(raw[20..<(20 + length)])
            }
            return try JSONDecoder().decode(Source.self, from: json).extensions?.VRMC_springBone
        }

        private static func topology(_ document: VRMDocument) -> (
            order: [Int], parents: [Int?], indices: [Int?], ranges: [Range<Int>?]
        ) {
            let count = document.nodes.count
            var order: [Int] = []
            var parents = [Int?](repeating: nil, count: count)
            var indices = [Int?](repeating: nil, count: count)
            var ranges = [Range<Int>?](repeating: nil, count: count)
            var stack = document.sceneRoots.reversed().map { ($0, false) }
            while let (node, leaving) = stack.popLast() {
                if leaving, let start = indices[node] {
                    ranges[node] = start..<order.count
                    continue
                }
                indices[node] = order.count
                order.append(node)
                stack.append((node, true))
                for child in document.nodes[node].children.reversed() {
                    parents[child] = node
                    stack.append((child, false))
                }
            }
            return (order, parents, indices, ranges)
        }

        private static func matrices(nodes: [VRMDocument.Node], parents: [Int?], order: [Int],
                                     edits: [Int: simd_float4x4], placement: simd_float4x4) -> [simd_float4x4?] {
            var result = [simd_float4x4?](repeating: nil, count: nodes.count)
            for node in order {
                let parent = parents[node].flatMap { result[$0] } ?? placement
                result[node] = parent * (edits[node] ?? nodes[node].local)
            }
            return result
        }
    }

    struct Simulation: Sendable {
        private struct TailHistory: Sendable {
            let previous: SIMD3<Float>
            let current: SIMD3<Float>
        }

        private struct ChainState: Sendable {
            let authoredRoot: simd_float4x4
            let tails: [TailHistory]
        }

        static let step = 1.0 / 120
        private(set) var stepCount = 0
        private var remainder: Double = 0
        private var rebaseOnResume = false
        private var states: [ChainState?]
        private let rig: Rig

        init(rig: Rig) {
            self.rig = rig
            states = Array(repeating: nil, count: rig.chains.count)
        }

        /// The caller supplies the authored world matrices before spring offsets. Use the result for skinning.
        /// Call for paused edits too, with the global pause flag and without advancing the animation clock.
        mutating func update(pose: [simd_float4x4?], elapsed: Double, isPaused: Bool) throws -> [simd_float4x4?] {
            guard pose.count == rig.nodes.count else { throw Failure.invalidPose }
            var next = self
            let matrices = try next.updateFrame(pose, elapsed: elapsed, isPaused: isPaused)
            self = next
            return matrices
        }

        private mutating func updateFrame(_ pose: [simd_float4x4?], elapsed: Double, isPaused: Bool) throws -> [simd_float4x4?] {
            if isPaused {
                // Re-express two saved samples only for drawing. Commit their new frame on the first resumed step.
                rebaseOnResume = true
                return try solve(pose, integrating: false)
            }
            if elapsed.isFinite, elapsed > 0 { remainder += min(elapsed, 12 * Self.step) }
            var result: [simd_float4x4?]?
            while remainder >= Self.step {
                result = try solve(pose, integrating: true)
                remainder -= Self.step
                stepCount += 1
                rebaseOnResume = false
            }
            if let result { return result }
            return try solve(pose, integrating: false)
        }

        private mutating func solve(_ authored: [simd_float4x4?], integrating: Bool) throws -> [simd_float4x4?] {
            var pose = authored
            for (index, chain) in rig.chains.enumerated() {
                let worldFromSpace = try chain.center.map { try transform(authored[$0]) } ?? matrix_identity_float4x4
                let spaceFromWorld = worldFromSpace.inverse
                let root = spaceFromWorld * (try transform(authored[chain.segments[0].head]))
                let saved = states[index]
                let oldSpaceToWorld: simd_float4x4
                if rebaseOnResume, let saved, !same(root, saved.authoredRoot) {
                    oldSpaceToWorld = worldFromSpace * root * saved.authoredRoot.inverse
                } else {
                    oldSpaceToWorld = worldFromSpace
                }
                var updated: [TailHistory] = []
                for (i, segment) in chain.segments.enumerated() {
                    let head = try transform(pose[segment.head])
                    let pivot = position(head)
                    let neutral = point(head, segment.tailInHead)
                    let length = simd_length(neutral - pivot)
                    guard let neutralAxis = unit(neutral - pivot) else { throw Failure.invalidPose }
                    let current = saved.map { point(oldSpaceToWorld, $0.tails[i].current) } ?? neutral
                    var candidate = current
                    if integrating {
                        let previous = saved.map { point(oldSpaceToWorld, $0.tails[i].previous) } ?? neutral
                        candidate += (current - previous) * (1 - segment.drag)
                        candidate += Float(Self.step) * (neutralAxis * segment.stiffness + segment.gravity)
                    }
                    let tail = pivot + length * (unit(candidate - pivot) ?? neutralAxis)
                    if integrating {
                        updated.append(TailHistory(previous: point(spaceFromWorld, current), current: point(spaceFromWorld, tail)))
                    }

                    let inverseHead = head.inverse
                    guard let direction = unit(point(inverseHead, tail)), let axis = unit(segment.tailInHead) else { throw Failure.invalidPose }
                    let delta = simd_quatf(from: axis, to: direction)
                    let worldCorrection = head * simd_float4x4(delta) * inverseHead
                    for slot in segment.subtree {
                        let node = rig.order[slot]
                        guard let matrix = pose[node] else { throw Failure.invalidPose }
                        pose[node] = worldCorrection * matrix
                    }
                }
                if integrating { states[index] = ChainState(authoredRoot: root, tails: updated) }
            }
            return pose
        }
    }

    private struct Source: Decodable {
        struct Extensions: Decodable { let VRMC_springBone: Extension? }
        struct Extension: Decodable {
            struct Spring: Decodable {
                struct Joint: Decodable {
                    let node: Int
                    let stiffness: Float?
                    let gravityPower: Float?
                    let gravityDir: [Float]?
                    let dragForce: Float?
                }
                let joints: [Joint]
                let center: Int?
                let colliderGroups: [Int]?
            }
            let specVersion: String
            let springs: [Spring]?
        }
        let extensions: Extensions?
    }

    private static func transform(_ matrix: simd_float4x4?) throws -> simd_float4x4 {
        guard let matrix, [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].allSatisfy({ column in
            column.indices.allSatisfy { column[$0].isFinite }
        }) else { throw Failure.invalidPose }
        let determinant = matrix.determinant
        guard determinant.isFinite, determinant != 0 else { throw Failure.invalidPose }
        return matrix
    }

    private static func same(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool {
        a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 && a.columns.2 == b.columns.2 && a.columns.3 == b.columns.3
    }

    private static func finite(_ v: SIMD3<Float>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }

    private static func unit(_ v: SIMD3<Float>) -> SIMD3<Float>? {
        let length = simd_length(v)
        return length.isFinite && length > 0 ? v / length : nil
    }

    private static func position(_ matrix: simd_float4x4) -> SIMD3<Float> {
        let v = matrix.columns.3
        return [v.x, v.y, v.z]
    }

    private static func point(_ matrix: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let v = matrix * SIMD4(p.x, p.y, p.z, 1)
        return [v.x, v.y, v.z]
    }
}
