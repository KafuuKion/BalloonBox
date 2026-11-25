import Foundation
import Metal
import RealityKit

@main
struct USDZModelCheck {
    @MainActor
    static func main() async {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: check-usdz-model <model.usdz>\n".utf8))
            exit(64)
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("RealityKit import skipped: no Metal device in this process")
            exit(69)
        }
        print("Metal device available without a window: \(device.name)")
        do {
            let scene = SceneState()
            scene.isPaused = true
            let file = URL(fileURLWithPath: CommandLine.arguments[1])
            let id = try await scene.importModel(from: file)
            guard scene.isPaused, scene.selectedObject?.id == id, scene.objects.count == 2,
                  let inserted = scene.selectedObject, case .imported(let model) = inserted.kind else {
                throw PhotoCheckError("Imported object did not enter the paused scene")
            }
            let visual = model.makeEntity()
            let bounds = visual.visualBounds(relativeTo: visual)
            print("SceneState.importModel inserted and selected \(inserted.name)")
            print("SceneObject dimensions (m): \(inserted.size), at \(inserted.position)")
            print("RealityKit clone bounds (m): \(bounds.min) to \(bounds.max)")
            print("Component box proxies: \(model.proxies.count)")
            func inspect(_ node: Entity, path: String) {
                let name = node.name.isEmpty ? "(unnamed)" : node.name
                let current = path + "/" + name
                if node.components[ModelComponent.self] != nil || name.lowercased().contains("mouth") {
                    print("Entity \(current), center=\(node.position(relativeTo: visual))")
                }
                for child in node.children { inspect(child, path: current) }
            }
            inspect(visual, path: "")
        } catch {
            FileHandle.standardError.write(Data("RealityKit import failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
