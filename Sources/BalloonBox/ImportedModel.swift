import Foundation
import RealityKit
import simd

struct ImportedModel: Equatable {
    struct BoxProxy {
        let center: SIMD3<Float>
        let halfSize: SIMD3<Float>
    }

    enum LoadError: LocalizedError {
        case unsupportedFile, noGeometry

        var errorDescription: String? {
            switch self {
            case .unsupportedFile: "请选择一个USDZ文件。"
            case .noGeometry: "此USDZ文件没有可用的可见网格。"
            }
        }
    }

    private let id = UUID()
    let name: String
    let size: SIMD3<Float>
    let proxies: [BoxProxy]
    private let content: Entity

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    @MainActor
    static func load(from url: URL) async throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "usdz" else { throw LoadError.unsupportedFile }
        let hasSecurityAccess = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityAccess { url.stopAccessingSecurityScopedResource() } }

        let model = try await Entity(contentsOf: url)
        try Task.checkCancellation()
        let container = Entity()
        container.addChild(model)

        var componentBounds: [BoundingBox] = []
        collectBounds(from: model, relativeTo: container, into: &componentBounds)
        let bounds = componentBounds.reduce(BoundingBox.empty) { $0.union($1) }
        guard !bounds.isEmpty, bounds.extents.indices.allSatisfy({ bounds.extents[$0].isFinite }),
              simd_reduce_max(bounds.extents) > 0 else { throw LoadError.noGeometry }

        // Keep source scale and make the aggregate visual center the editor pivot.
        let centered = Entity()
        container.position = -bounds.center
        centered.addChild(container)
        let proxies = componentBounds.map { box in
            BoxProxy(center: box.center - bounds.center, halfSize: simd_max(box.extents / 2, .init(repeating: 0.001)))
        }
        let name = url.deletingPathExtension().lastPathComponent
        return Self(name: name, size: bounds.extents, proxies: proxies, content: centered)
    }

    @MainActor
    func makeEntity() -> Entity { content.clone(recursive: true) }

    @MainActor
    private static func collectBounds(from node: Entity, relativeTo root: Entity, into bounds: inout [BoundingBox]) {
        // Imported objects use the workspace's contact solver. RealityKit shapes are used for picking.
        node.components.remove(PhysicsBodyComponent.self)
        node.components.remove(PhysicsMotionComponent.self)
        node.components.remove(CollisionComponent.self)
        guard node.isEnabled else { return }
        if let model = node.components[ModelComponent.self] {
            let box = model.mesh.bounds.transformed(by: node.transformMatrix(relativeTo: root))
            if !box.isEmpty, box.min.indices.allSatisfy({ box.min[$0].isFinite && box.max[$0].isFinite }) {
                bounds.append(box)
            }
        }
        for child in node.children {
            collectBounds(from: child, relativeTo: root, into: &bounds)
        }
    }
}
