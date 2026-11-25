import AppKit
import Metal
import RealityKit

@MainActor
enum VRMNativeMaterialCapture {
    static func render(entities: [Entity], camera: WorkspaceCamera, width: Int, height: Int) async throws -> RGBAImage {
        guard width > 0, height > 0, let device = MTLCreateSystemDefaultDevice() else {
            throw PhotoCheckError("无法创建RealityKit离屏材质测试的Metal渲染目标。")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw PhotoCheckError("无法分配RealityKit离屏材质测试纹理。")
        }

        let renderer = try RealityRenderer()
        let eye = PerspectiveCamera()
        eye.camera.fieldOfViewInDegrees = WorkspaceCamera.fieldOfViewDegrees
        eye.look(at: camera.focus, from: camera.eye, relativeTo: nil)
        renderer.activeCamera = eye
        renderer.cameraSettings.colorBackground = .color(color([0.12, 0.15, 0.19]).cgColor)
        renderer.extendedDynamicRangeOutput = false

        let copies = entities.map { entity in
            let copy = entity.clone(recursive: true)
            copy.setTransformMatrix(entity.transformMatrix(relativeTo: nil), relativeTo: nil)
            return copy
        }
        renderer.entities.append(contentsOf: copies)
        renderer.entities.append(contentsOf: [
            eye,
            light(from: [-3, 4, 5], intensity: 2250, color: [1, 0.93, 0.89]),
            light(from: [4, 2, 1], intensity: 950, color: [0.85, 0.92, 1]),
            light(from: [0, 3, -4], intensity: 1800, color: [0.79, 0.88, 1]),
        ])

        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        try await withCheckedThrowingContinuation { (rendered: CheckedContinuation<Void, any Error>) in
            do {
                try renderer.updateAndRender(deltaTime: 0, cameraOutput: output, onComplete: { _ in
                    rendered.resume()
                })
            } catch {
                rendered.resume(throwing: error)
            }
        }
        withExtendedLifetime(renderer) {}

        let rowBytes = width * 4
        var bgra = [UInt8](repeating: 0, count: rowBytes * height)
        bgra.withUnsafeMutableBytes { pixels in
            texture.getBytes(pixels.baseAddress!, bytesPerRow: rowBytes,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        var image = RGBAImage(width: width, height: height)
        for pixel in 0..<(width * height) {
            let offset = pixel * 4
            image[pixel] = [bgra[offset + 2], bgra[offset + 1], bgra[offset], bgra[offset + 3]]
        }
        return image
    }

    private static func light(from position: SIMD3<Float>, intensity: Float, color rgb: SIMD3<Double>) -> DirectionalLight {
        let light = DirectionalLight()
        light.light = DirectionalLightComponent(color: color(rgb), intensity: intensity)
        light.look(at: [0, 0.8, 0], from: position, relativeTo: nil)
        return light
    }

    private static func color(_ rgb: SIMD3<Double>) -> NSColor {
        NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
    }
}
