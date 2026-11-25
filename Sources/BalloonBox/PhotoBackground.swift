import AVFoundation
import CoreGraphics
import Foundation
import Observation
import simd

@MainActor
@Observable
final class PhotoBackground {
    struct Frame {
        let image: CGImage
        let incompleteModels: [String]
    }

    struct Reference {
        let point: SIMD2<Float>
        let depth: Float
    }

    private(set) var photo: FixedCameraPhoto?
    private(set) var filename = ""
    private(set) var camera = WorkspaceCamera()
    private(set) var reference: Reference?
    private(set) var registeredScale: Float?
    private(set) var revision = UUID()
    var showsPreview = false

    var previewPhoto: FixedCameraPhoto? { photo ?? (showsPreview ? Self.studioPhoto : nil) }

    var needsDepthScale: Bool { photo?.depth?.accuracy == .relative }

    var depthScale: Float? {
        if photo?.depth?.accuracy == .absolute { return 1 }
        return registeredScale
    }

    var modeLabel: String {
        if photo == nil { return "摄影棚" }
        if photo?.depth != nil {
            if needsDepthScale {
                return registeredScale == nil ? "相对深度待对齐" : "已按参考点对齐相对深度"
            }
            return "使用照片深度"
        }
        return photo?.auxiliaryUnavailable == true ? "辅助图无法使用，按平面显示" : "平面背景"
    }

    func presentVRM(camera: WorkspaceCamera) {
        if photo == nil, !showsPreview { self.camera = camera }
        showsPreview = true
        refresh()
    }

    func load(from url: URL, camera: WorkspaceCamera) async throws {
        let photo = try await Task.detached(priority: .userInitiated) { try FixedCameraPhoto.load(from: url) }.value
        try Task.checkCancellation()
        self.photo = photo
        filename = url.lastPathComponent
        self.camera = camera
        reference = nil
        registeredScale = nil
        showsPreview = true
        refresh()
    }

    func remove() {
        photo = nil
        filename = ""
        reference = nil
        registeredScale = nil
        showsPreview = false
        refresh()
    }

    @discardableResult
    func selectReference(at point: SIMD2<Float>) -> Bool {
        guard needsDepthScale, let photo, let depth = photo.depth,
              point.x >= 0, point.x < 1, point.y >= 0, point.y < 1 else { return false }
        let x = Int(point.x * Float(photo.color.width))
        let y = Int(point.y * Float(photo.color.height))
        guard x < photo.color.width, y < photo.color.height,
              let sample = depth.value(x: x, y: y, colorWidth: photo.color.width, colorHeight: photo.color.height) else { return false }
        reference = Reference(point: point, depth: sample)
        if registeredScale != nil {
            registeredScale = nil
            refresh()
        }
        return true
    }

    @discardableResult
    func alignDepth(referenceMetres: Double?) -> Bool {
        guard needsDepthScale, let referenceMetres, let reference else { return false }
        let scale = Float(referenceMetres) / reference.depth
        guard scale.isFinite, scale > 0 else { return false }
        registeredScale = scale
        refresh()
        return true
    }

    func refresh() { revision = UUID() }

    func render(objects: [SceneObject], longestEdge: Int? = nil, vrm: VRMPhotoSubject? = nil) async throws -> Frame {
        guard let photo = previewPhoto else { throw PhotoCheckError("请先导入照片背景。") }
        let (photoObjects, incompleteModels) = try Self.photoObjects(for: objects)
        let camera = camera
        let depthScale = depthScale
        let sourceEdge = max(photo.color.width, photo.color.height)
        let ratio = min(1, Double(longestEdge ?? sourceEdge) / Double(sourceEdge))
        let width = max(1, Int((Double(photo.color.width) * ratio).rounded()))
        let height = max(1, Int((Double(photo.color.height) * ratio).rounded()))
        let worker = Task.detached(priority: .userInitiated) {
            let avatars = try vrm?.photoObjects() ?? []
            let surface = try projectPhotoObjects(photoObjects + avatars, camera: camera, intrinsics: photo.depth?.intrinsics,
                                                  width: width, height: height)
            try Task.checkCancellation()
            return try composite(photo, surfaces: [surface], depthScale: depthScale).cgImage()
        }
        let image = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        return Frame(image: image, incompleteModels: incompleteModels)
    }

    private static let studioPhoto: FixedCameraPhoto? = {
        let color = CGColor(srgbRed: 0.14, green: 0.18, blue: 0.23, alpha: 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 960, height: 640, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 960, height: 640))
        guard let image = context.makeImage() else { return nil }
        return FixedCameraPhoto(color: image, depth: nil, auxiliaryKind: nil, orientation: .up, auxiliaryUnavailable: false)
    }()

    private static let heart = Result<PhotoMesh, Error> {
        let geometry = try HeartPreviewMesh.loadGeometry()
        let lower = geometry.positions.reduce(SIMD3<Float>(repeating: .infinity), simd_min)
        let upper = geometry.positions.reduce(SIMD3<Float>(repeating: -.infinity), simd_max)
        return PhotoMesh(positions: geometry.positions.map { $0 / (upper - lower) }, indices: geometry.indices)
    }

    private static func photoObjects(for objects: [SceneObject]) throws -> ([PhotoObject], [String]) {
        var projection: [PhotoObject] = []
        var incomplete: [String] = []
        for object in objects {
            try Task.checkCancellation()
            let mesh: PhotoMesh
            let color: SIMD4<UInt8>
            switch object.kind {
            case .balloon:
                mesh = try heart.get()
                color = [240, 69, 84, 255]
            case .sphere:
                mesh = .unitSphere
                color = [76, 166, 184, 255]
            case .box:
                mesh = .unitBox
                color = [105, 130, 176, 255]
            case .imported(let model):
                let geometry = model.photoParts()
                if geometry.isIncomplete { incomplete.append(object.name) }
                projection.append(contentsOf: geometry.parts.map { part in
                    PhotoObject(mesh: part.mesh, position: object.position, size: [1, 1, 1],
                                orientation: object.orientation, color: part.color)
                })
                continue
            }
            projection.append(PhotoObject(mesh: mesh, position: object.position, size: object.size,
                                          orientation: object.orientation, color: color))
        }
        return (projection, incomplete)
    }
}
