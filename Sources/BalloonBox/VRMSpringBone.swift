import Foundation
import simd

enum VRMSpringBone {
    enum Failure: LocalizedError {
        case invalidContainer, unsupportedVersion, invalidChain, invalidCollider, invalidPose, invalidCheckpoint
        case invalidForceTarget, invalidAcceleration, overlappingSurfacePins, springPoseRequiresPause, nonRigidSpringPose

        var errorDescription: String? {
            switch self {
            case .invalidContainer: "无法读取VRM弹簧骨描述。"
            case .unsupportedVersion: "无法使用该版本的VRM弹簧骨声明。"
            case .invalidChain: "VRM弹簧骨链的节点、骨长或参数无效。"
            case .invalidCollider: "VRM弹簧骨引用的碰撞器或分组无效。"
            case .invalidPose: "VRM弹簧骨无法使用当前姿势矩阵。"
            case .invalidCheckpoint: "VRM发束存档与当前人物不匹配。"
            case .invalidForceTarget: "请选择可施力的VRM弹簧骨表面。"
            case .invalidAcceleration: "请输入非零方向和有限的非负加速度。"
            case .overlappingSurfacePins: "此锚点会与同一束弹簧骨上已启用的锚点重叠。"
            case .springPoseRequiresPause: "请先暂停此人物的弹簧骨，再调整发束或配饰姿势。"
            case .nonRigidSpringPose: "该骨段的原有缩放会改变骨长，请尝试另一方向。"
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
            let hitRadius: Float
            let subtree: Range<Int>
        }

        fileprivate struct Collider: Sendable {
            enum Shape: Sendable {
                case outside, inside
                /// A node-local unit normal. `start` lies on the plane.
                case plane(SIMD3<Float>)
            }

            let node: Int
            let start: SIMD3<Float>
            let end: SIMD3<Float>
            let radius: Float
            var shape = Shape.outside

            func contact(in pose: [simd_float4x4?], extraRadius: Float = 0) throws -> Contact {
                let matrix = try transform(pose[node])
                switch shape {
                case .outside:
                    let expanded = radius + extraRadius
                    guard expanded.isFinite else { throw Failure.invalidCollider }
                    return Contact(node: node, start: point(matrix, start), end: point(matrix, end), radius: expanded)
                case .inside:
                    // The whole joint sphere stays inside. A joint wider than the collider is held to its axis.
                    let shrunk = max(0, radius - extraRadius)
                    guard shrunk.isFinite else { throw Failure.invalidCollider }
                    return Contact(node: node, start: point(matrix, start), end: point(matrix, end), radius: shrunk, kind: .inside)
                case .plane(let normal):
                    // Normals follow the inverse transpose of the node matrix, as in the extension's reference.
                    let linear = simd_float3x3(columns: (SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
                                                         SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
                                                         SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z)))
                    guard extraRadius.isFinite, let world = unit(linear.inverse.transpose * normal) else {
                        throw Failure.invalidCollider
                    }
                    let origin = point(matrix, start)
                    return Contact(node: node, start: origin, end: origin, radius: extraRadius, kind: .plane(world))
                }
            }
        }

        fileprivate struct Chain: Sendable {
            let center: Int?
            let segments: [Segment]
            let colliders: [Collider]
        }

        private typealias Topology = (order: [Int], parents: [Int?], indices: [Int?], ranges: [Range<Int>?])

        #if BALLOONBOX_OFFSCREEN
        var hasColliderReferences: Bool { chains.contains { !$0.colliders.isEmpty } }
        #endif
        var segmentCount: Int { simulatedJointNodes.count }
        /// glTF node indices of spring segment heads. Each load acts on the associated tail.
        let simulatedJointNodes: [Int]
        fileprivate let chains: [Chain]
        fileprivate let order: [Int]
        fileprivate let nodes: [VRMDocument.Node]
        private let parents: [Int?]
        private let nodeSlots: [Int?]

        init(file: Data, document: VRMDocument) throws {
            let topology = Self.topology(document)
            let rest = Self.matrices(nodes: document.nodes, parents: topology.parents, order: topology.order,
                                     edits: [:], placement: matrix_identity_float4x4)
            var valid: [Chain]
            switch document.version {
            case .modern:
                let source = try Self.describe(file, as: Source.self).extensions?.VRMC_springBone
                valid = try Self.modernChains(source, topology: topology, rest: rest)
            case .legacy:
                let source = try Self.describe(file, as: LegacySource.self).extensions?.VRM?.secondaryAnimation
                valid = try Self.legacyChains(source, nodes: document.nodes, topology: topology, rest: rest)
            }
            // Ancestor chain roots precede chains attached to their descendants.
            valid.sort { $0.segments[0].subtree.lowerBound < $1.segments[0].subtree.lowerBound }
            chains = valid
            simulatedJointNodes = valid.flatMap { $0.segments.map(\.head) }
            order = topology.order
            nodes = document.nodes
            parents = topology.parents
            nodeSlots = topology.indices
        }

        func contacts(for head: Int, pose: [simd_float4x4?]) throws -> [Contact] {
            guard let chain = chains.first(where: { chain in chain.segments.contains { $0.head == head } }) else { return [] }
            return try chain.colliders.map { try $0.contact(in: pose) }
        }

        fileprivate func springSubtree(_ head: Int) -> Range<Int>? {
            chains.lazy.compactMap { $0.segments.first(where: { $0.head == head })?.subtree }.first
        }

        func nearestSpringHead(to node: Int) -> Int? {
            var current: Int? = node
            while let next = current, parents.indices.contains(next) {
                if simulatedJointNodes.contains(next) { return next }
                current = parents[next]
            }
            return nil
        }

        // Bound the translation to one strand. A shared ancestor that would collect
        // a second spring branch does not qualify.
        func commonStrandHead(for joints: [Int]) -> Int? {
            let slots = joints.compactMap { nodeSlots.indices.contains($0) ? nodeSlots[$0] : nil }
            guard slots.count == joints.count, !slots.isEmpty else { return nil }
            let segments = chains.flatMap(\.segments)
            guard let owner = segments.filter({ segment in slots.allSatisfy(segment.subtree.contains) })
                .max(by: { $0.subtree.lowerBound < $1.subtree.lowerBound }) else { return nil }
            let relevant = segments.filter { owner.subtree.contains($0.subtree.lowerBound) }
            guard let tip = relevant.max(by: { $0.subtree.lowerBound < $1.subtree.lowerBound }),
                  relevant.allSatisfy({ $0.subtree.contains(tip.subtree.lowerBound) }) else { return nil }
            return owner.head
        }

        private static func modernChains(_ raw: Source.Extension?, topology: Topology,
                                         rest: [simd_float4x4?]) throws -> [Chain] {
            if let version = raw?.specVersion, version != "1.0" { throw Failure.unsupportedVersion }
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
                    let hitRadius = head.hitRadius ?? 0
                    guard unit(tailInHead) != nil, stiffness.isFinite, stiffness >= 0, power.isFinite,
                          direction.count == 3, direction.allSatisfy(\.isFinite), (0...1).contains(drag),
                          hitRadius.isFinite, hitRadius >= 0 else { throw Failure.invalidChain }
                    let gravity = power * SIMD3(direction[0], direction[1], direction[2])
                    guard finite(gravity) else { throw Failure.invalidChain }
                    segments.append(Segment(head: head.node, tailInHead: tailInHead, stiffness: stiffness,
                                            gravity: gravity, drag: drag, hitRadius: hitRadius, subtree: subtree))
                }
                guard assigned.isDisjoint(with: occupied) else { throw Failure.invalidChain }
                assigned.formUnion(occupied)
                if !segments.isEmpty {
                    let colliders = try Self.groupedColliders(spring.colliderGroups ?? [], source: raw, indices: topology.indices)
                    valid.append(Chain(center: spring.center, segments: segments, colliders: colliders))
                }
            }
            for (index, chain) in valid.enumerated() {
                guard let center = chain.center, let centerIndex = topology.indices[center] else { continue }
                guard !valid.enumerated().contains(where: { other, candidate in
                    other != index && candidate.segments[0].subtree.contains(centerIndex)
                }) else { throw Failure.invalidChain }
            }
            return valid
        }

        private static func legacyChains(_ source: LegacySource.Animation?, nodes: [VRMDocument.Node],
                                         topology: Topology, rest: [simd_float4x4?]) throws -> [Chain] {
            var assigned = Set<Int>()
            var chains: [Chain] = []
            for group in source?.boneGroups ?? [] {
                guard let roots = group.bones, !roots.isEmpty else { continue }
                let stiffness = group.stiffiness ?? 1
                let power = group.gravityPower ?? 0
                let direction = group.gravityDir?.vector ?? [0, -1, 0]
                let gravity = power * direction
                let drag = group.dragForce ?? 0.4
                let hitRadius = group.hitRadius ?? 0
                guard stiffness.isFinite, stiffness >= 0, power.isFinite, finite(direction), finite(gravity),
                      (0...1).contains(drag), hitRadius.isFinite, hitRadius >= 0 else { throw Failure.invalidChain }
                let center = group.center == -1 ? nil : group.center
                // A 0.x center may reference any scene node. The shared solver reads its authored matrix.
                if let center, !topology.indices.indices.contains(center) || topology.indices[center] == nil {
                    throw Failure.invalidChain
                }
                let colliders = try legacyColliders(group.colliderGroups ?? [], groups: source?.colliderGroups ?? [],
                                                   indices: topology.indices)
                for root in roots {
                    guard topology.ranges.indices.contains(root), let range = topology.ranges[root] else {
                        throw Failure.invalidChain
                    }
                    var segments: [Segment] = []
                    // The roots cover these whole subtrees in child order. Each head owns a single rotation.
                    for index in range {
                        let head = topology.order[index]
                        guard assigned.insert(head).inserted, let subtree = topology.ranges[head],
                              let headMatrix = rest[head] else { throw Failure.invalidChain }
                        let tailInHead: SIMD3<Float>
                        if let child = nodes[head].children.first, let childMatrix = rest[child] {
                            tailInHead = point(headMatrix.inverse, position(childMatrix))
                        } else {
                            // Continue the parent-to-leaf direction by 7 cm in the leaf's local frame.
                            guard let parent = topology.parents[head], let parentMatrix = rest[parent],
                                  let axis = unit(-point(headMatrix.inverse, position(parentMatrix))) else {
                                throw Failure.invalidChain
                            }
                            tailInHead = 0.07 * axis
                        }
                        guard unit(tailInHead) != nil else { throw Failure.invalidChain }
                        segments.append(Segment(head: head, tailInHead: tailInHead, stiffness: stiffness,
                                                gravity: gravity, drag: drag, hitRadius: hitRadius, subtree: subtree))
                    }
                    chains.append(Chain(center: center, segments: segments, colliders: colliders))
                }
            }
            return chains
        }

        private static func legacyColliders(_ requested: [Int], groups: [LegacySource.ColliderGroup],
                                            indices: [Int?]) throws -> [Collider] {
            var seen = Set<Int>()
            var colliders: [Collider] = []
            for index in requested where seen.insert(index).inserted {
                guard groups.indices.contains(index), let node = groups[index].node,
                      indices.indices.contains(node), indices[node] != nil else { throw Failure.invalidCollider }
                for sphere in groups[index].colliders ?? [] {
                    let offset = sphere.offset?.vector ?? .zero
                    guard finite(offset) else { throw Failure.invalidCollider }
                    // The 0.x metadata uses left-handed Y-up coordinates for node-local collider offsets.
                    let local: SIMD3<Float> = [offset.x, offset.y, -offset.z]
                    colliders.append(try colliderShape(node: node, start: local, end: local, radius: sphere.radius))
                }
            }
            return colliders
        }

        private static func groupedColliders(_ requested: [Int], source: Source.Extension?, indices: [Int?]) throws -> [Collider] {
            let groups = source?.colliderGroups ?? []
            let shapes = source?.colliders ?? []
            var seen = Set<Int>()
            var resolved: [Collider] = []
            for group in requested {
                guard groups.indices.contains(group) else { throw Failure.invalidCollider }
                for index in groups[group].colliders where seen.insert(index).inserted {
                    guard shapes.indices.contains(index) else { throw Failure.invalidCollider }
                    let collider = shapes[index]
                    guard indices.indices.contains(collider.node), indices[collider.node] != nil else { throw Failure.invalidCollider }
                    if let extended = collider.extended.flatMap({ extendedShape($0, node: collider.node) }) {
                        resolved.append(extended)
                        continue
                    }
                    switch (collider.shape.sphere, collider.shape.capsule) {
                    case (let sphere?, nil):
                        let offset = try colliderVector(sphere.offset)
                        resolved.append(try colliderShape(node: collider.node, start: offset, end: offset, radius: sphere.radius))
                    case (nil, let capsule?):
                        resolved.append(try colliderShape(node: collider.node, start: colliderVector(capsule.offset),
                                                          end: colliderVector(capsule.tail), radius: capsule.radius))
                    default: throw Failure.invalidCollider
                    }
                }
            }
            return resolved
        }

        /// VRMC_springBone_extended_collider 1.0 replaces the base shape. Like three-vrm, an unknown version,
        /// a missing shape or invalid values keep the base shape, which exporters write as the fallback.
        private static func extendedShape(_ extended: Source.Extension.Collider.Extended, node: Int) -> Collider? {
            guard extended.specVersion == "1.0", let shape = extended.shape else { return nil }
            if let sphere = shape.sphere {
                guard let offset = try? colliderVector(sphere.offset),
                      var collider = try? colliderShape(node: node, start: offset, end: offset, radius: sphere.radius) else { return nil }
                if sphere.inside == true { collider.shape = .inside }
                return collider
            }
            if let capsule = shape.capsule {
                guard let offset = try? colliderVector(capsule.offset), let tail = try? colliderVector(capsule.tail),
                      var collider = try? colliderShape(node: node, start: offset, end: tail, radius: capsule.radius) else { return nil }
                if capsule.inside == true { collider.shape = .inside }
                return collider
            }
            if let plane = shape.plane {
                guard let offset = try? colliderVector(plane.offset),
                      let normal = unit((try? colliderVector(plane.normal ?? [0, 0, 1])) ?? .zero) else { return nil }
                return Collider(node: node, start: offset, end: offset, radius: 0, shape: .plane(normal))
            }
            return nil
        }

        private static func colliderVector(_ values: [Float]?) throws -> SIMD3<Float> {
            guard let values else { return .zero }
            guard values.count == 3, values.allSatisfy(\.isFinite) else { throw Failure.invalidCollider }
            return SIMD3(values[0], values[1], values[2])
        }

        private static func colliderShape(node: Int, start: SIMD3<Float>, end: SIMD3<Float>, radius: Float?) throws -> Collider {
            let radius = radius ?? 0
            guard radius.isFinite, radius >= 0 else { throw Failure.invalidCollider }
            return Collider(node: node, start: start, end: end, radius: radius)
        }

        func authoredPose(localEdits: [Int: simd_float4x4] = [:],
                          worldFromModel: simd_float4x4 = matrix_identity_float4x4) -> [simd_float4x4?] {
            Self.matrices(nodes: nodes, parents: parents, order: order, edits: localEdits, placement: worldFromModel)
        }

        private static func describe<T: Decodable>(_ file: Data, as type: T.Type) throws -> T {
            let json = try file.withUnsafeBytes { raw -> Data in
                func word(_ offset: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
                guard raw.count >= 20, word(0) == 0x46546c67, word(4) == 2, Int(word(8)) == raw.count,
                      word(16) == 0x4e4f534a else { throw Failure.invalidContainer }
                let length = Int(word(12))
                guard length.isMultiple(of: 4), length <= raw.count - 20 else { throw Failure.invalidContainer }
                return Data(raw[20..<(20 + length)])
            }
            return try JSONDecoder().decode(type, from: json)
        }

        private static func topology(_ document: VRMDocument) -> Topology {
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

    struct Checkpoint: Codable, Equatable, Sendable {
        struct Tail: Codable, Equatable, Sendable {
            let previous: SIMD3<Float>
            let current: SIMD3<Float>
        }

        struct Chain: Codable, Equatable, Sendable {
            let authoredRootColumns: [SIMD4<Float>]
            let tails: [Tail]

            fileprivate var authoredRoot: simd_float4x4? {
                guard authoredRootColumns.count == 4 else { return nil }
                return try? transform(simd_float4x4(columns: (authoredRootColumns[0], authoredRootColumns[1],
                                                              authoredRootColumns[2], authoredRootColumns[3])))
            }
        }

        let stepCount: Int
        let remainder: Double
        let rebaseOnResume: Bool
        let chains: [Chain?]
        let presentedOrientations: [SIMD4<Float>]?

        init(stepCount: Int, remainder: Double, rebaseOnResume: Bool, chains: [Chain?],
             presentedOrientations: [SIMD4<Float>]? = nil) {
            self.stepCount = stepCount
            self.remainder = remainder
            self.rebaseOnResume = rebaseOnResume
            self.chains = chains
            self.presentedOrientations = presentedOrientations
        }

        var isValid: Bool {
            stepCount >= 0 && (0..<Simulation.step).contains(remainder) && !chains.isEmpty &&
                presentedOrientations?.allSatisfy({ orientation in
                    let squared = simd_length_squared(orientation)
                    return squared.isFinite && squared > 0
                }) != false &&
                chains.allSatisfy { chain in
                    guard let chain else { return stepCount == 0 }
                    return stepCount > 0 && chain.authoredRoot != nil && !chain.tails.isEmpty &&
                        chain.tails.allSatisfy { finite($0.previous) && finite($0.current) }
                }
        }
    }

    struct Contact: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// Keeps tails outside the sphere or capsule.
            case outside
            /// Keeps tails inside the sphere or capsule (VRMC_springBone_extended_collider `inside`).
            case inside
            /// Keeps tails at least `radius` on the side this world-space unit normal points to. `start` lies on the plane.
            case plane(SIMD3<Float>)
        }

        let node: Int
        let start: SIMD3<Float>
        let end: SIMD3<Float>
        let radius: Float
        let kind: Kind

        init(node: Int, start: SIMD3<Float>, end: SIMD3<Float>, radius: Float, kind: Kind = .outside) {
            self.node = node
            self.start = start
            self.end = end
            self.radius = radius
            self.kind = kind
        }

        func nearest(to point: SIMD3<Float>) -> SIMD3<Float> {
            let axis = end - start
            let squared = simd_length_squared(axis)
            guard squared > 0 else { return start }
            return start + axis * min(1, max(0, simd_dot(point - start, axis) / squared))
        }

        func penetration(of triangle: [SIMD3<Float>]) -> Float {
            guard triangle.count == 3 else { return 0 }
            switch kind {
            case .outside: break
            case .inside, .plane:
                // Both allowed regions are convex, so a triangle leaves them first at a corner.
                let depths = triangle.map { vertex -> Float in
                    if case .plane(let normal) = kind { return radius - simd_dot(vertex - start, normal) }
                    return simd_distance(vertex, nearest(to: vertex)) - radius
                }
                let depth = depths.max() ?? 0
                let scale = triangle.reduce(max(radius, simd_reduce_max(simd_abs(start)), simd_reduce_max(simd_abs(end)))) {
                    max($0, simd_reduce_max(simd_abs($1)))
                }
                return depth > 16 * scale.ulp ? depth : 0
            }
            guard radius > 0 else { return 0 }
            let low = simd_min(triangle[0], simd_min(triangle[1], triangle[2]))
            let high = simd_max(triangle[0], simd_max(triangle[1], triangle[2]))
            let capsuleLow = simd_min(start, end) - SIMD3<Float>(repeating: radius)
            let capsuleHigh = simd_max(start, end) + SIMD3<Float>(repeating: radius)
            guard (0..<3).allSatisfy({ low[$0] <= capsuleHigh[$0] && high[$0] >= capsuleLow[$0] }) else { return 0 }

            let a = SIMD3<Double>(triangle[0])
            let b = SIMD3<Double>(triangle[1])
            let c = SIMD3<Double>(triangle[2])
            let p = SIMD3<Double>(start)
            let q = SIMD3<Double>(end)
            let normal = simd_cross(b - a, c - a)
            let normalSquared = simd_length_squared(normal)
            func inside(_ point: SIMD3<Double>) -> Bool {
                simd_dot(simd_cross(b - a, point - a), normal) >= 0 &&
                    simd_dot(simd_cross(c - b, point - b), normal) >= 0 &&
                    simd_dot(simd_cross(a - c, point - c), normal) >= 0
            }

            var distanceSquared = Double.infinity
            if normalSquared > 0 {
                let pHeight = simd_dot(p - a, normal)
                let qHeight = simd_dot(q - a, normal)
                if pHeight != qHeight {
                    let t = pHeight / (pHeight - qHeight)
                    if (0...1).contains(t), inside(p + t * (q - p)) { return radius }
                }
                if inside(p - (pHeight / normalSquared) * normal) {
                    distanceSquared = pHeight * pHeight / normalSquared
                }
                if inside(q - (qHeight / normalSquared) * normal) {
                    distanceSquared = min(distanceSquared, qHeight * qHeight / normalSquared)
                }
            }
            for (from, to) in [(a, b), (b, c), (c, a)] {
                distanceSquared = min(distanceSquared, Self.segmentDistanceSquared(p, q, from, to))
            }
            let depth = Double(radius) - sqrt(distanceSquared)
            let scale = max(radius, simd_reduce_max(simd_abs(low)), simd_reduce_max(simd_abs(high)))
            return depth > Double(16 * scale.ulp) ? Float(depth) : 0
        }

        private static func segmentDistanceSquared(_ a: SIMD3<Double>, _ b: SIMD3<Double>,
                                                   _ c: SIMD3<Double>, _ d: SIMD3<Double>) -> Double {
            func distance(_ point: SIMD3<Double>, to start: SIMD3<Double>, _ end: SIMD3<Double>) -> Double {
                let axis = end - start
                let square = simd_length_squared(axis)
                guard square > 0 else { return simd_length_squared(point - start) }
                let t = min(1, max(0, simd_dot(point - start, axis) / square))
                return simd_length_squared(point - (start + t * axis))
            }
            let boundary = min(distance(a, to: c, d), distance(b, to: c, d),
                               distance(c, to: a, b), distance(d, to: a, b))
            let u = b - a
            let v = d - c
            let offset = a - c
            let uu = simd_dot(u, u)
            let vv = simd_dot(v, v)
            let uv = simd_dot(u, v)
            let determinant = uu * vv - uv * uv
            guard determinant > 0 else { return boundary }
            let alongU = simd_dot(u, offset)
            let alongV = simd_dot(v, offset)
            let s = (uv * alongV - vv * alongU) / determinant
            let t = (uu * alongV - uv * alongU) / determinant
            guard (0...1).contains(s), (0...1).contains(t) else { return boundary }
            return min(boundary, simd_length_squared(offset + s * u - t * v))
        }
    }

    struct Simulation: Sendable {
        struct SurfacePin: Equatable, Sendable {
            struct Contribution: Equatable, Sendable {
                let node: Int
                let weightedPoint: SIMD4<Float>
            }

            enum Binding: Equatable, Sendable {
                case joint(SIMD3<Float>)
                case blended([Contribution])

                var isBlended: Bool {
                    if case .blended = self { return true }
                    return false
                }
            }

            let binding: Binding
            let target: SIMD3<Float>
        }

        private struct ChainState: Sendable {
            let authoredRoot: simd_float4x4
            let tails: [Checkpoint.Tail]
        }

        private struct SolvedFrame {
            let pose: [simd_float4x4?]
            let orientations: [SIMD4<Float>]
        }

        static let step = 1.0 / 120
        private(set) var stepCount = 0
        private(set) var isLocallyPaused = false
        private var externalAccelerations: [Int: SIMD3<Float>] = [:]
        private var surfacePins: [Int: SurfacePin] = [:]
        private var remainder: Double = 0
        private var rebaseOnResume = false
        private var states: [ChainState?]
        private var presentedOrientations: [SIMD4<Float>]?
        private let rig: Rig

        init(rig: Rig) {
            self.rig = rig
            states = Array(repeating: nil, count: rig.chains.count)
        }

        init(rig: Rig, checkpoint: Checkpoint) throws {
            self.init(rig: rig)
            guard checkpoint.isValid, checkpoint.chains.count == rig.chains.count,
                  checkpoint.presentedOrientations.map({ $0.count == rig.segmentCount }) != false else {
                throw Failure.invalidCheckpoint
            }
            states = try zip(rig.chains, checkpoint.chains).map { chain, saved in
                guard let saved else { return nil }
                guard let authoredRoot = saved.authoredRoot, saved.tails.count == chain.segments.count else {
                    throw Failure.invalidCheckpoint
                }
                return ChainState(authoredRoot: authoredRoot, tails: saved.tails)
            }
            stepCount = checkpoint.stepCount
            remainder = checkpoint.remainder
            rebaseOnResume = checkpoint.rebaseOnResume
            presentedOrientations = checkpoint.presentedOrientations
        }

        var checkpoint: Checkpoint {
            let chains = states.map { state -> Checkpoint.Chain? in
                guard let state else { return nil }
                let root = state.authoredRoot.columns
                return Checkpoint.Chain(authoredRootColumns: [root.0, root.1, root.2, root.3], tails: state.tails)
            }
            return Checkpoint(stepCount: stepCount, remainder: remainder, rebaseOnResume: rebaseOnResume,
                              chains: chains, presentedOrientations: presentedOrientations)
        }

        /// Set the world-space acceleration (m/s²) applied to this simulated segment's tail.
        /// A zero vector releases the load. The live input is owned by this simulation.
        mutating func setExternalAcceleration(_ acceleration: SIMD3<Float>, forJointNode node: Int) throws {
            guard rig.simulatedJointNodes.contains(node) else { throw Failure.invalidForceTarget }
            guard finite(acceleration) else { throw Failure.invalidAcceleration }
            externalAccelerations[node] = acceleration == .zero ? nil : acceleration
        }

        mutating func setSurfacePins(_ pins: [Int: SurfacePin], rebase: Bool) throws {
            for (head, pin) in pins {
                guard let subtree = rig.springSubtree(head), finite(pin.target) else { throw Failure.invalidPose }
                switch pin.binding {
                case .joint(let point):
                    guard finite(point) else { throw Failure.invalidPose }
                case .blended(let contributions):
                    guard rig.commonStrandHead(for: contributions.map(\.node)) == head,
                          contributions.allSatisfy({ value in
                              value.weightedPoint.indices.allSatisfy { value.weightedPoint[$0].isFinite }
                          }) else { throw Failure.invalidPose }
                    for other in pins.keys where other != head {
                        guard rig.springSubtree(other)?.overlaps(subtree) == false else {
                            throw Failure.overlappingSurfacePins
                        }
                    }
                }
            }
            if rebase && surfacePins.filter({ !$0.value.binding.isBlended }) != pins.filter({ !$0.value.binding.isBlended }) {
                rebaseOnResume = true
            }
            surfacePins = pins
        }

        /// Pause only this simulation. The next active step can rebase after paused pose edits.
        mutating func setLocallyPaused(_ paused: Bool) {
            isLocallyPaused = paused
            if paused { rebaseOnResume = true }
        }

        func displayedSegment(for node: Int, authored: [simd_float4x4?]) throws -> (head: SIMD3<Float>, tail: SIMD3<Float>)? {
            guard let segment = rig.chains.lazy.flatMap(\.segments).first(where: { $0.head == node }) else { return nil }
            let posed = try displayedPose(authored)
            let head = try transform(posed[node])
            return (position(head), point(head, segment.tailInHead))
        }

        struct SwingDragFrame {
            let head: SIMD3<Float>
            let tail: SIMD3<Float>
            fileprivate let worldToJoint: simd_float4x4
            fileprivate let forward: SIMD3<Float>
            fileprivate let right: SIMD3<Float>
            fileprivate let up: SIMD3<Float>

            /// The same frame with its head and tail scaled about `center`. `angles(toward:)` reads only the direction
            /// from the head, so a point scaled the same way gives the same angles (BX-46).
            func scaled(about center: SIMD3<Float>, by factor: Float) -> Self {
                guard factor != 1 else { return self }
                return Self(head: center + factor * (head - center), tail: center + factor * (tail - center),
                            worldToJoint: worldToJoint, forward: forward, right: right, up: up)
            }

            func angles(toward point: SIMD3<Float>) -> SIMD2<Float>? {
                let world = point - head
                let local = worldToJoint * SIMD4(world, 0)
                guard let direction = VRMSpringBone.unit(SIMD3(local.x, local.y, local.z)) else { return nil }
                return SIMD2(atan2(simd_dot(direction, right), simd_dot(direction, forward)),
                             asin(min(1, max(-1, simd_dot(direction, up))))) * (180 / .pi)
            }
        }

        func swingDragFrame(for node: Int, authored: [simd_float4x4?]) throws -> SwingDragFrame? {
            guard isLocallyPaused, let basis = swingBasis(for: node),
                  let orientation = presentedOrientations?[basis.index],
                  let segment = rig.chains.lazy.flatMap(\.segments).first(where: { $0.head == node }) else { return nil }
            let posed = try displayedPose(authored)
            let head = try transform(posed[node])
            let unrotated = head * simd_float4x4(simd_quatf(vector: orientation).inverse)
            return SwingDragFrame(head: position(head), tail: point(head, segment.tailInHead), worldToJoint: unrotated.inverse,
                                  forward: basis.forward, right: basis.right, up: basis.up)
        }

        func swingAngles(for node: Int) -> SIMD2<Float>? {
            guard let basis = swingBasis(for: node), let stored = presentedOrientations?[basis.index] else { return nil }
            let direction = simd_quatf(vector: stored).act(basis.forward)
            let radians = SIMD2(atan2(simd_dot(direction, basis.right), simd_dot(direction, basis.forward)),
                                asin(min(1, max(-1, simd_dot(direction, basis.up)))))
            return radians * (180 / .pi)
        }

        private func swingBasis(for node: Int)
            -> (index: Int, forward: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>)? {
            for (index, segment) in rig.chains.flatMap(\.segments).enumerated() where segment.head == node {
                guard let forward = unit(segment.tailInHead) else { return nil }
                let seed: SIMD3<Float> = abs(forward.y) < 0.9 ? [0, 1, 0] : [0, 0, 1]
                let right = simd_normalize(simd_cross(seed, forward))
                return (index, forward, right, simd_cross(forward, right))
            }
            return nil
        }

        mutating func setPausedSwing(_ angles: SIMD2<Float>, for node: Int,
                                     authored: [simd_float4x4?]) throws {
            guard isLocallyPaused else { throw Failure.springPoseRequiresPause }
            guard (-180...180).contains(angles.x), (-90...90).contains(angles.y),
                  let basis = swingBasis(for: node), let subtree = rig.springSubtree(node),
                  var orientations = presentedOrientations else { throw Failure.invalidPose }
            let before = try displayedPose(authored, applyMixedPins: false)
            let radians = angles * (.pi / 180)
            let forward = cos(radians.x) * basis.forward + sin(radians.x) * basis.right
            let direction = simd_normalize(cos(radians.y) * forward + sin(radians.y) * basis.up)
            orientations[basis.index] = simd_quatf(from: basis.forward, to: direction).vector
            presentedOrientations = orientations

            // Store the changed tail and its descendants at rest in the same
            // checkpoint space. A resumed step starts with no injected velocity.
            let posed = try displayedPose(authored, applyMixedPins: false)
            for segment in rig.chains.lazy.flatMap(\.segments) where subtree.contains(segment.subtree.lowerBound) {
                let old = try transform(before[segment.head])
                let new = try transform(posed[segment.head])
                let oldLength = simd_distance(position(old), point(old, segment.tailInHead))
                let newLength = simd_distance(position(new), point(new, segment.tailInHead))
                let scale = max(oldLength, simd_reduce_max(simd_abs(position(old))), simd_reduce_max(simd_abs(position(new))))
                guard abs(oldLength - newLength) <= 32 * scale.ulp else { throw Failure.nonRigidSpringPose }
            }
            for (index, chain) in rig.chains.enumerated() {
                guard let saved = states[index], chain.segments.contains(where: { subtree.contains($0.subtree.lowerBound) }) else { continue }
                let worldFromSpace = try chain.center.map { try transform(authored[$0]) } ?? matrix_identity_float4x4
                let root = worldFromSpace.inverse * (try transform(authored[chain.segments[0].head]))
                let oldSpaceToWorld = same(root, saved.authoredRoot)
                    ? worldFromSpace : worldFromSpace * root * saved.authoredRoot.inverse
                let spaceFromWorld = oldSpaceToWorld.inverse
                var tails = saved.tails
                for (i, segment) in chain.segments.enumerated() where subtree.contains(segment.subtree.lowerBound) {
                    var tail = point(try transform(posed[segment.head]), segment.tailInHead)
                    // A rigid pin's own tail is recorded before its kinematic shift.
                    if let pin = surfacePins[segment.head], case .joint(let sample) = pin.binding {
                        let held = try transform(posed[segment.head])
                        var without = self
                        without.surfacePins[segment.head] = nil
                        let unshifted = try without.displayedPose(authored, applyMixedPins: false)
                        let originalHead = try transform(unshifted[segment.head])
                        tail -= point(held, sample) - point(originalHead, sample)
                    }
                    let recorded = point(spaceFromWorld, tail)
                    tails[i] = Checkpoint.Tail(previous: recorded, current: recorded)
                }
                states[index] = ChainState(authoredRoot: saved.authoredRoot, tails: tails)
            }
            rebaseOnResume = true
        }

        /// Draw the captured state without beginning a pause or consuming a fraction of a step.
        func displayedPose(_ pose: [simd_float4x4?], applyMixedPins: Bool = true) throws -> [simd_float4x4?] {
            guard pose.count == rig.nodes.count else { throw Failure.invalidPose }
            guard let presentedOrientations else {
                var preview = self
                return try preview.solve(pose, integrating: false).pose
            }
            var displayed = pose
            var index = 0
            for chain in rig.chains {
                for segment in chain.segments {
                    let head = try transform(displayed[segment.head])
                    let orientation = simd_quatf(vector: presentedOrientations[index])
                    try apply(orientation, to: segment, head: head, inverseHead: head.inverse, pose: &displayed)
                    try applySurfacePin(to: segment, pose: &displayed)
                    index += 1
                }
            }
            if applyMixedPins { try applyBlendedPins(to: &displayed) }
            return displayed
        }

        /// The caller supplies the authored world matrices before spring offsets. Use the result for skinning.
        /// Call for paused edits too, with the global pause flag and without advancing the animation clock.
        mutating func update(pose: [simd_float4x4?], elapsed: Double, isPaused: Bool,
                             refreshPresentation: Bool = true) throws -> [simd_float4x4?] {
            guard pose.count == rig.nodes.count else { throw Failure.invalidPose }
            var next = self
            let frame = try next.updateFrame(pose, elapsed: elapsed, isPaused: isPaused)
            if refreshPresentation || next.stepCount != stepCount { next.presentedOrientations = frame.orientations }
            self = next
            return frame.pose
        }

        private mutating func updateFrame(_ pose: [simd_float4x4?], elapsed: Double, isPaused: Bool) throws -> SolvedFrame {
            if isLocallyPaused, let presentedOrientations {
                return SolvedFrame(pose: try displayedPose(pose), orientations: presentedOrientations)
            }
            if isPaused || isLocallyPaused {
                // Re-express two saved samples only for drawing. Commit their new frame on the first resumed step.
                rebaseOnResume = true
                return try solve(pose, integrating: false)
            }
            if elapsed.isFinite, elapsed > 0 { remainder += min(elapsed, 12 * Self.step) }
            var result: SolvedFrame?
            while remainder >= Self.step {
                result = try solve(pose, integrating: true)
                remainder -= Self.step
                stepCount = stepCount == Int.max ? 1 : stepCount + 1
                rebaseOnResume = false
            }
            if let result { return result }
            return try solve(pose, integrating: false)
        }

        private mutating func solve(_ authored: [simd_float4x4?], integrating: Bool) throws -> SolvedFrame {
            var pose = authored
            var orientations: [SIMD4<Float>] = []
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
                var updated: [Checkpoint.Tail] = []
                for (i, segment) in chain.segments.enumerated() {
                    let head = try transform(pose[segment.head])
                    let pivot = position(head)
                    let neutral = point(head, segment.tailInHead)
                    let length = simd_length(neutral - pivot)
                    guard let neutralAxis = unit(neutral - pivot) else { throw Failure.invalidPose }
                    if surfacePins[segment.head]?.binding.isBlended == false, let prior = presentedOrientations?[orientations.count] {
                        let orientation = simd_quatf(vector: prior)
                        // Keep the held joint's orientation and reset its free tail velocity while pinned.
                        let tail = point(spaceFromWorld, point(head, orientation.act(segment.tailInHead)))
                        if integrating { updated.append(.init(previous: tail, current: tail)) }
                        orientations.append(prior)
                        try apply(orientation, to: segment, head: head, inverseHead: head.inverse, pose: &pose)
                        try applySurfacePin(to: segment, pose: &pose)
                        continue
                    }
                    let colliders = try chain.colliders.map { try $0.contact(in: pose, extraRadius: segment.hitRadius) }
                    let initialTail: SIMD3<Float>
                    if saved == nil, integrating, rebaseOnResume, let prior = presentedOrientations?[orientations.count] {
                        // A paused pose can be edited before the first physics step.
                        initialTail = point(head, simd_quatf(vector: prior).act(segment.tailInHead))
                    } else {
                        initialTail = neutral
                    }
                    let historical = saved.map { point(oldSpaceToWorld, $0.tails[i].current) } ?? initialTail
                    // After a paused manual edit, start integration at the same feasible contact shown by the viewport.
                    var current = historical
                    if integrating && rebaseOnResume && !colliders.isEmpty {
                        current = Self.constrainedTail(historical, pivot: pivot, length: length, fallback: neutralAxis, contacts: colliders)
                    }
                    var candidate = current
                    if integrating {
                        let previous = saved.map { point(oldSpaceToWorld, $0.tails[i].previous) } ?? initialTail
                        candidate += (historical - previous) * (1 - segment.drag)
                        candidate += Float(Self.step) * (neutralAxis * segment.stiffness + segment.gravity)
                        if let acceleration = externalAccelerations[segment.head] {
                            candidate += Float(Self.step * Self.step) * acceleration
                        }
                    }
                    let tail = Self.constrainedTail(candidate, pivot: pivot, length: length, fallback: neutralAxis, contacts: colliders)
                    if integrating {
                        updated.append(Checkpoint.Tail(previous: point(spaceFromWorld, current), current: point(spaceFromWorld, tail)))
                    }

                    let inverseHead = head.inverse
                    guard let direction = unit(point(inverseHead, tail)), let axis = unit(segment.tailInHead) else { throw Failure.invalidPose }
                    let orientation = simd_quatf(from: axis, to: direction)
                    orientations.append(orientation.vector)
                    try apply(orientation, to: segment, head: head, inverseHead: inverseHead, pose: &pose)
                    try applySurfacePin(to: segment, pose: &pose)
                }
                if integrating { states[index] = ChainState(authoredRoot: root, tails: updated) }
            }
            try applyBlendedPins(to: &pose)
            return SolvedFrame(pose: pose, orientations: orientations)
        }

        private func apply(_ orientation: simd_quatf, to segment: Rig.Segment, head: simd_float4x4,
                           inverseHead: simd_float4x4, pose: inout [simd_float4x4?]) throws {
            let worldCorrection = head * simd_float4x4(orientation) * inverseHead
            for slot in segment.subtree {
                let node = rig.order[slot]
                guard let matrix = pose[node] else { throw Failure.invalidPose }
                pose[node] = worldCorrection * matrix
            }
        }

        private func applySurfacePin(to segment: Rig.Segment, pose: inout [simd_float4x4?]) throws {
            guard let pin = surfacePins[segment.head], case .joint(let sample) = pin.binding else { return }
            let joint = try transform(pose[segment.head])
            try translateSubtree(segment.subtree, by: pin.target - point(joint, sample), pose: &pose)
        }

        // Evaluate the same blended point as skinning after its strand has bent.
        // All contributing joints receive one translation, including at a paused edit.
        private func applyBlendedPins(to pose: inout [simd_float4x4?]) throws {
            for (head, pin) in surfacePins {
                guard case .blended(let samples) = pin.binding, let subtree = rig.springSubtree(head) else { continue }
                var sum = SIMD4<Float>.zero
                for sample in samples {
                    sum += try transform(pose[sample.node]) * sample.weightedPoint
                }
                guard sum.w.isFinite, sum.w > 0 else { throw Failure.invalidPose }
                let position = SIMD3(sum.x, sum.y, sum.z) / sum.w
                try translateSubtree(subtree, by: pin.target - position, pose: &pose)
            }
        }

        private func translateSubtree(_ subtree: Range<Int>, by offset: SIMD3<Float>,
                                      pose: inout [simd_float4x4?]) throws {
            guard finite(offset) else { throw Failure.invalidPose }
            for slot in subtree {
                let node = rig.order[slot]
                guard var matrix = pose[node] else { throw Failure.invalidPose }
                matrix.columns.3 += SIMD4(offset, 0)
                guard finite(position(matrix)) else { throw Failure.invalidPose }
                pose[node] = matrix
            }
        }

        private static func constrainedTail(_ candidate: SIMD3<Float>, pivot: SIMD3<Float>, length: Float,
                                            fallback: SIMD3<Float>, contacts: [Contact]) -> SIMD3<Float> {
            let offset = candidate - pivot
            // The length constraint can project even a finite offset whose squared norm overflows Float.
            let direction = unit(offset) ?? unit(offset / max(1, simd_reduce_max(simd_abs(offset)))) ?? fallback
            var tail = pivot + length * direction
            guard !contacts.isEmpty else { return tail }
            // Closest points on capsules can shift after correction. Repeat for mixtures of author-defined shapes.
            for _ in 0..<8 {
                let previous = tail
                for contact in contacts {
                    // The collider's boundary meets the bone-length sphere on a circle around an axis through the pivot.
                    // Move to that rim instead of pushing then normalizing back into the collider near tangencies.
                    guard let (axis, limit) = violatedCap(contact, tail: tail, pivot: pivot, length: length) else { continue }
                    let violating = unit(tail - pivot) ?? fallback
                    let tangent = unit(violating - axis * simd_dot(violating, axis))
                        ?? unit(fallback - axis * simd_dot(fallback, axis))
                    let basis: SIMD3<Float> = abs(axis.x) < abs(axis.y) ? [1, 0, 0] : [0, 1, 0]
                    let around = tangent ?? simd_normalize(simd_cross(axis, basis))
                    tail = pivot + length * (limit * axis + sqrt(max(0, 1 - limit * limit)) * around)
                }
                if tail == previous { break }
            }
            return tail
        }

        /// For a tail that violates `contact`: the axis of the cone of allowed or forbidden tail directions
        /// and the cosine of its rim. An inside or plane contact allows the cone, an outside one forbids it.
        private static func violatedCap(_ contact: Contact, tail: SIMD3<Float>, pivot: SIMD3<Float>,
                                        length: Float) -> (axis: SIMD3<Float>, limit: Float)? {
            let bone = Double(length)
            switch contact.kind {
            case .outside, .inside:
                let center = contact.nearest(to: tail)
                let scale = max(contact.radius, simd_reduce_max(simd_abs(tail)), simd_reduce_max(simd_abs(center)))
                let reach = simd_distance(tail, center)
                let violated = contact.kind == .outside ? reach < contact.radius - 4 * scale.ulp
                                                        : reach > contact.radius + 4 * scale.ulp
                guard violated, let axis = unit(center - pivot) else { return nil }
                let distance = Double(simd_distance(center, pivot))
                let radius = Double(contact.radius)
                // Beyond ±1 the bone-length sphere misses the collider: the axis itself is the nearest allowed direction.
                return (axis, Float(max(-1, min(1, (bone * bone + distance * distance - radius * radius) / (2 * bone * distance)))))
            case .plane(let normal):
                let scale = max(contact.radius, simd_reduce_max(simd_abs(tail)), simd_reduce_max(simd_abs(contact.start)))
                guard simd_dot(tail - contact.start, normal) < contact.radius - 4 * scale.ulp else { return nil }
                let height = Double(simd_dot(pivot - contact.start, normal))
                return (normal, Float(max(-1, min(1, (Double(contact.radius) - height) / bone))))
            }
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
                    let hitRadius: Float?
                }
                let joints: [Joint]
                let center: Int?
                let colliderGroups: [Int]?
            }
            struct Collider: Decodable {
                struct Shape: Decodable {
                    struct Sphere: Decodable { let offset: [Float]?; let radius: Float? }
                    struct Capsule: Decodable { let offset: [Float]?; let tail: [Float]?; let radius: Float? }
                    let sphere: Sphere?
                    let capsule: Capsule?
                }
                /// VRMC_springBone_extended_collider on one collider.
                struct Extended: Decodable {
                    struct Shape: Decodable {
                        struct Sphere: Decodable { let offset: [Float]?; let radius: Float?; let inside: Bool? }
                        struct Capsule: Decodable { let offset: [Float]?; let tail: [Float]?; let radius: Float?; let inside: Bool? }
                        struct Plane: Decodable { let offset: [Float]?; let normal: [Float]? }
                        let sphere: Sphere?
                        let capsule: Capsule?
                        let plane: Plane?
                    }
                    let specVersion: String
                    let shape: Shape?
                }
                private struct Extensions: Decodable {
                    let VRMC_springBone_extended_collider: Extended?
                }
                private enum CodingKeys: String, CodingKey { case node, shape, extensions }

                let node: Int
                let shape: Shape
                let extended: Extended?

                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    node = try c.decode(Int.self, forKey: .node)
                    shape = try c.decode(Shape.self, forKey: .shape)
                    // A malformed extension leaves the base shape, which is its fallback.
                    extended = (try? c.decodeIfPresent(Extensions.self, forKey: .extensions))?.VRMC_springBone_extended_collider
                }
            }
            struct ColliderGroup: Decodable { let colliders: [Int] }
            let specVersion: String
            let springs: [Spring]?
            let colliderGroups: [ColliderGroup]?
            let colliders: [Collider]?
        }
        let extensions: Extensions?
    }

    private struct LegacySource: Decodable {
        struct Extensions: Decodable {
            struct Avatar: Decodable { let secondaryAnimation: Animation? }
            let VRM: Avatar?
        }
        struct Vector: Decodable {
            let x: Float?
            let y: Float?
            let z: Float?

            var vector: SIMD3<Float> { [x ?? 0, y ?? 0, z ?? 0] }
        }
        struct Animation: Decodable {
            struct BoneGroup: Decodable {
                let bones: [Int]?
                let center: Int?
                let stiffiness: Float?
                let gravityPower: Float?
                let gravityDir: Vector?
                let dragForce: Float?
                let hitRadius: Float?
                let colliderGroups: [Int]?
            }
            let boneGroups: [BoneGroup]?
            let colliderGroups: [ColliderGroup]?
        }
        struct ColliderGroup: Decodable {
            struct Sphere: Decodable {
                let offset: Vector?
                let radius: Float?
            }
            let node: Int?
            let colliders: [Sphere]?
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
