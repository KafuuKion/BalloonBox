import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import Synchronization

/// BX-41 stage 2: the lightweight preview on the GPU. A Metal render pipeline rasterizes the same projection,
/// colours and materials as `rasterizePhotoObjects`; the preview's hard shadows trace stage 1's acceleration
/// structures (`previewShadowedSurface`); a kernel composites the photo with its depth (`compositeLinear`); and the
/// BX-39 occlusion matte (colour edge refinement BB-D26, the photo's blur, painted masks and feather) runs as kernels
/// over the virtual layer's projected region. One command buffer per frame, read back once.
/// Blended materials append their fragments to per-pixel lists that the composite sorts as the CPU does (BB-D27).
/// PSD and object-export layers are captured in the same frame (`previewLayers`, PhotoGPULayerShader.swift); a lens
/// on unaligned relative depth keeps the CPU.
final class PhotoGPUPreview: @unchecked Sendable {
    let gpu: PhotoGPU
    private let device: MTLDevice
    private let raster: MTLRenderPipelineState
    /// The same raster with each draw's layer owner in a third target.
    private let rasterLayers: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let transparent: MTLRenderPipelineState
    private let transparentDepthState: MTLDepthStencilState
    private let transparentOpenState: MTLDepthStencilState
    private let kernels: [String: MTLComputePipelineState]
    private let geometries = Mutex<[GeometryKey: RasterGeometry]>([:])
    private let plates = Mutex<[PlateEntry]>([])
    /// Blended fragments the last frame of each size needed, for the next frame's list capacity.
    private let fragmentHints = Mutex<[Int: Int]>([:])
    /// Layer pool entries the last capture of each size needed.
    private let layerHints = Mutex<[Int: Int]>([:])
    private let pool: ScratchPool

    private struct GeometryKey: Hashable {
        let id: UUID?
        let ordinal: Int
    }

    private final class RasterGeometry: @unchecked Sendable {
        let mesh: PhotoMesh
        let positions: MTLBuffer
        let indices: MTLBuffer
        let normals: MTLBuffer?
        let texcoords: [MTLBuffer?]
        let colors: MTLBuffer?
        /// Mesh-space tangents for a normal map (`PhotoMesh.shadingTangents`), and the texture coordinate set they follow.
        let tangents: MTLBuffer?
        let tangentSet: Int?
        /// The normal map's UV transform the tangents were derived under (the authored ones ignore it).
        let tangentTransform: PhotoTextureTransform
        let faceCount: Int
        /// Local bounds of the vertices, for the frame's conservative projected region.
        let lower: SIMD3<Float>
        let upper: SIMD3<Float>

        init(mesh: PhotoMesh, positions: MTLBuffer, indices: MTLBuffer, normals: MTLBuffer?, texcoords: [MTLBuffer?],
             colors: MTLBuffer?, tangents: MTLBuffer?, tangentSet: Int?, tangentTransform: PhotoTextureTransform, faceCount: Int) {
            self.mesh = mesh
            self.positions = positions
            self.indices = indices
            self.normals = normals
            self.texcoords = texcoords
            self.colors = colors
            self.tangents = tangents
            self.tangentSet = tangentSet
            self.tangentTransform = tangentTransform
            self.faceCount = faceCount
            var lower = SIMD3<Float>(repeating: .infinity), upper = SIMD3<Float>(repeating: -.infinity)
            for point in mesh.positions {
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
            self.lower = lower
            self.upper = upper
        }

        var resources: [MTLResource] {
            [positions, indices] + [normals, colors, tangents].compactMap { $0 } + texcoords.compactMap { $0 }
        }
    }

    private struct PlateEntry: @unchecked Sendable {
        let image: CGImage
        let width: Int
        let height: Int
        let buffer: MTLBuffer
    }

    private static let kernelNames = [
        "previewShadowNodes", "previewShadowApply", "previewComposite", "matteSeedVirtual", "matteJumpFlood", "matteHard",
        "matteGuideBlocks", "matteBlockBox", "matteGuideCoefficients", "matteGuideFilter", "matteGuideSharpen",
        "matteSeedOccluder", "matteSigma", "matteTableRows", "matteTableColumns", "matteBlurBox", "matteBlurFinish",
        "matteMaskOwner", "matteMaskSpread", "matteMaskCombine", "matteApply", "previewMaskFragments",
        "matteForegroundBlocks", "matteCoverage", "previewLayers", "previewLayerSource",
    ]

    private init(gpu: PhotoGPU) throws {
        self.gpu = gpu
        device = gpu.device
        pool = ScratchPool(device: gpu.device)
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let started = ContinuousClock.now
        // Stage 1's records and helpers come first; this library leaves the tracer's own library untouched.
        // The tracer's source carries the shared layer records (`PhotoGPULayerShader.common`).
        let library = try device.makeLibrary(source: PhotoGPUShader.source + PhotoGPUPreviewShader.source +
                                             PhotoGPULayerShader.preview, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "BalloonBox preview raster"
        descriptor.vertexFunction = library.makeFunction(name: "previewVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "previewFragment")
        guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil else { throw PhotoGPUError("缺少预览光栅函数") }
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        descriptor.colorAttachments[1].pixelFormat = .r32Float
        descriptor.depthAttachmentPixelFormat = .depth32Float
        raster = try device.makeRenderPipelineState(descriptor: descriptor)
        let owned = MTLRenderPipelineDescriptor()
        owned.label = "BalloonBox preview raster with layer owners"
        owned.vertexFunction = descriptor.vertexFunction
        owned.fragmentFunction = library.makeFunction(name: "previewLayerFragment")
        guard owned.fragmentFunction != nil else { throw PhotoGPUError("缺少图层光栅函数") }
        owned.colorAttachments[0].pixelFormat = .rgba16Float
        owned.colorAttachments[1].pixelFormat = .r32Float
        owned.colorAttachments[2].pixelFormat = .r32Sint
        owned.depthAttachmentPixelFormat = .depth32Float
        rasterLayers = try device.makeRenderPipelineState(descriptor: owned)
        let depth = MTLDepthStencilDescriptor()
        // Reversed depth NEAR / z: nearer is larger. An exact tie keeps the earlier surface.
        depth.depthCompareFunction = .greater
        depth.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: depth) else { throw PhotoGPUError("无法创建深度测试") }
        depthState = state
        // Blended fragments go to per-pixel lists. A depth-writing draw tests against its own triangles only.
        let lists = MTLRenderPipelineDescriptor()
        lists.label = "BalloonBox preview blended fragments"
        lists.vertexFunction = descriptor.vertexFunction
        lists.fragmentFunction = library.makeFunction(name: "previewTransparentFragment")
        guard lists.fragmentFunction != nil else { throw PhotoGPUError("缺少透明片元函数") }
        lists.depthAttachmentPixelFormat = .depth32Float
        transparent = try device.makeRenderPipelineState(descriptor: lists)
        let writes = MTLDepthStencilDescriptor()
        // `depth <= transparentDepth`: an equal depth passes, in reversed depth too.
        writes.depthCompareFunction = .greaterEqual
        writes.isDepthWriteEnabled = true
        let open = MTLDepthStencilDescriptor()
        open.depthCompareFunction = .always
        open.isDepthWriteEnabled = false
        guard let writing = device.makeDepthStencilState(descriptor: writes),
              let opened = device.makeDepthStencilState(descriptor: open) else { throw PhotoGPUError("无法创建透明深度测试") }
        transparentDepthState = writing
        transparentOpenState = opened
        var kernels: [String: MTLComputePipelineState] = [:]
        for name in Self.kernelNames {
            guard let function = library.makeFunction(name: name) else { throw PhotoGPUError("缺少\(name)") }
            kernels[name] = try device.makeComputePipelineState(function: function)
        }
        self.kernels = kernels
        PhotoGPU.log("compiled the preview for \(device.name) in \(Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())) ms")
    }

    /// Compiled once per process. The system shader cache makes a later launch's compile a few milliseconds.
    private static let instance: PhotoGPUPreview? = {
        guard let gpu = PhotoGPU.shared else { return nil }
        do {
            return try PhotoGPUPreview(gpu: gpu)
        } catch {
            PhotoGPU.log("GPU preview unavailable, previews use the CPU: \(error)")
            return nil
        }
    }()

    private static let compileStarted = Atomic<Bool>(false)

    /// Starts compiling before the first preview needs it (a loaded photo, a shown preview).
    static func prewarm() {
        guard compileStarted.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged else { return }
        Task.detached(priority: .userInitiated) { _ = instance }
        CameraLensGPU.prewarm()
        PhotoFramePresenter.prewarm()
    }

    /// The GPU renders a lightweight preview, PSD layers and a lens on unaligned relative depth included. The device
    /// does not depend on timing: a frame that arrives while the library compiles waits for it, so frames of one
    /// scene never alternate between devices.
    static func route(objects: [PhotoObject]) -> PhotoGPUPreview? {
        #if BALLOONBOX_OFFSCREEN
        if PhotoGPU.diagnosticPreference.withLock({ $0 }) == .cpu { return nil }
        #endif
        for object in objects {
            guard let material = object.material else { continue }
            if material.alphaMode != .blend && material.toon?.writesTransparentDepth == true {
                // Only blended VRM 0.x materials write transparent depth; anything else keeps the CPU's rules.
                PhotoGPU.log("preview CPU: depth-writing material that does not blend")
                return nil
            }
            for texture in [material.baseColorTexture, material.toon?.shadeTexture, material.emission?.texture,
                            material.toon?.rim?.texture, material.normalMap?.texture, material.toon?.shiftTexture].compactMap({ $0 })
            where !(0..<4).contains(texture.texCoord) {
                PhotoGPU.log("preview CPU: texture coordinate set \(texture.texCoord)")
                return nil
            }
        }
        return instance
    }
}

// MARK: - Scratch memory

/// Buffers and targets of finished frames, reused by later ones of similar size. A drag at 960 pixels otherwise
/// allocates and wires about a hundred megabytes of scratch memory per frame.
private final class ScratchPool: @unchecked Sendable {
    private let device: MTLDevice
    private let lock = NSLock()
    private var buffers: [MTLBuffer] = []
    private var textures: [MTLTexture] = []
    private static let budget = 384 << 20
    private static let largest = 96 << 20

    init(device: MTLDevice) { self.device = device }

    func buffer(_ length: Int, shared: Bool = false) throws -> MTLBuffer {
        let length = max(16, length)
        let mode: MTLResourceOptions = shared ? .storageModeShared : .storageModePrivate
        lock.lock()
        if let index = buffers.indices.filter({ buffers[$0].length >= length && buffers[$0].length <= 2 * length + (1 << 20) &&
            buffers[$0].storageMode == (shared ? .shared : .private) }).min(by: { buffers[$0].length < buffers[$1].length }) {
            let buffer = buffers.remove(at: index)
            lock.unlock()
            return buffer
        }
        lock.unlock()
        // Round up so later frames of a slightly different region fit.
        let rounded = length <= 1 << 20 ? length : (length + (1 << 20) - 1) & ~((1 << 20) - 1)
        guard let buffer = device.makeBuffer(length: rounded, options: mode) else {
            throw PhotoGPUError("无法分配\(length)字节的GPU缓冲")
        }
        return buffer
    }

    func texture(_ format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage) throws -> MTLTexture {
        lock.lock()
        if let index = textures.firstIndex(where: { $0.pixelFormat == format && $0.width == width && $0.height == height &&
            $0.usage == usage }) {
            let texture = textures.remove(at: index)
            lock.unlock()
            return texture
        }
        lock.unlock()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw PhotoGPUError("无法分配\(width)×\(height)的预览画面") }
        return texture
    }

    /// Returns resources the GPU no longer uses. Large or excess ones are released.
    func recycle(buffers returned: [MTLBuffer], textures returnedTextures: [MTLTexture]) {
        lock.lock()
        defer { lock.unlock() }
        buffers = (returned.filter { $0.length <= Self.largest } + buffers)
        textures = (returnedTextures.filter { $0.allocatedSize <= Self.largest } + textures)
        var total = 0
        buffers = buffers.filter { buffer in
            total += buffer.length
            return total <= Self.budget
        }
        textures = textures.filter { texture in
            total += texture.allocatedSize
            return total <= Self.budget
        }
    }
}

// MARK: - Records shared with the shaders

private struct PreviewFrameUniforms {
    var right: SIMD4<Float> = .zero
    var up: SIMD4<Float> = .zero
    var forward: SIMD4<Float> = .zero
    var eye: SIMD4<Float> = .zero
    var lens: SIMD4<Float> = .zero
    var center: SIMD4<Float> = .zero
    var toScreen: SIMD4<Float> = .zero
    var toCamera: SIMD4<Float> = .zero
    var keyView: SIMD4<Float> = .zero
    var keyWorld: SIMD4<Float> = .zero
    var key: SIMD4<Float> = .zero
    var fill: SIMD4<Float> = .zero
    var light: SIMD4<Float> = .zero
    var counts: SIMD4<UInt32> = .zero
}

private struct PreviewDrawRecord {
    var offset: SIMD4<Float> = .zero
    var size: SIMD4<Float> = .zero
    var orientation: SIMD4<Float> = .zero
    var swatch: SIMD4<Float> = .zero
    var albedo: SIMD4<Float> = .zero
    var info: SIMD4<UInt32> = .zero
}

private struct CompositeUniforms {
    var size: SIMD4<UInt32> = .zero
    var scale: SIMD4<Float> = .zero
}

/// `TransparentDraw` of the shader.
private struct TransparentDrawRecord {
    var key: UInt32 = 0
    var flags: UInt32 = 0
    var capacity: UInt32 = 0
    var width: UInt32 = 0
}

/// `FragmentNode` of the shader.
private let fragmentNodeStride = 32

private struct MatteUniforms {
    var region: SIMD4<Int32> = .zero
    var size: SIMD4<UInt32> = .zero
    var depth: SIMD4<Float> = .zero
    var model: SIMD4<Float> = .zero
    var proximity: SIMD4<Float> = .zero
    var guide: SIMD4<Int32> = .zero
    var blocks: SIMD4<Int32> = .zero
    var jump: SIMD4<Int32> = .zero
    var foreground: SIMD4<Int32> = .zero
}

/// What the layer kernel reads of the matte (`previewLayers`): its uniforms, the hard and final mattes, and the
/// automatic matte with the foreground estimate that `matteApply` decontaminates with (BB-D30).
private struct LayerMatte {
    let uniforms: MatteUniforms
    let hard: MTLBuffer
    let soft: MTLBuffer
    let alpha: MTLBuffer
    let lanes: MTLBuffer?
}

private func vector4(_ value: SIMD3<Double>, _ w: Float = 0) -> SIMD4<Float> { SIMD4(SIMD3<Float>(value), w) }

// MARK: - Frame

extension PhotoGPUPreview {
    struct Request {
        let objects: [PhotoObject]
        let frame: PhotoCameraGeometry
        let lighting: PhotoLighting?
        let shadows: Bool
        let sceneCache: PhotoRaySceneCache?
        let photo: FixedCameraPhoto
        let depthScale: Float?
        let preparedPlate: LinearPhotoImage?
        let occlusion: PhotoOcclusionRefinement
        let recordsDepth: Bool
        /// Layer owners (`PhotoLayerCapture.indices`) when the frame captures PSD layers.
        var layerOwners: [UUID: Int32]? = nil
        /// Read back each pixel's nearest virtual depth (`ProjectedSurface.nearestVirtualDepth`), which a lens on
        /// unaligned relative depth focuses with.
        var recordsVirtualDepth = false
    }

    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var failure: Error?
        private var continuation: CheckedContinuation<Void, Error>?

        func attach(_ buffer: MTLCommandBuffer) {
            buffer.addCompletedHandler { [self] completed in
                let error: Error? = completed.status == .error ? completed.error ?? PhotoGPUError("命令缓冲失败") : nil
                lock.lock()
                done = true
                failure = error
                let waiting = continuation
                continuation = nil
                lock.unlock()
                if let waiting { if let error { waiting.resume(throwing: error) } else { waiting.resume() } }
            }
        }

        func wait() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if done {
                    let result = failure
                    lock.unlock()
                    if let result { continuation.resume(throwing: result) } else { continuation.resume() }
                } else {
                    self.continuation = continuation
                    lock.unlock()
                }
            }
        }
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ name: String, width: Int, height: Int = 1, depth: Int = 1,
                          _ arguments: (MTLComputeCommandEncoder) -> Void) {
        guard width > 0, height > 0, depth > 0, let pipeline = kernels[name] else { return }
        encoder.setComputePipelineState(pipeline)
        arguments(encoder)
        let w = pipeline.threadExecutionWidth
        let group = height == 1 && depth == 1
            ? MTLSize(width: min(pipeline.maxTotalThreadsPerThreadgroup, w * 4), height: 1, depth: 1)
            : MTLSize(width: w, height: max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / w)), depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: depth), threadsPerThreadgroup: group)
    }

    /// The plate at this size, kept on the GPU for the last two photos and sizes.
    private func plateBuffer(_ photo: FixedCameraPhoto, prepared: LinearPhotoImage?, width: Int, height: Int) throws -> MTLBuffer {
        if let cached = plates.withLock({ $0.first { $0.image === photo.color && $0.width == width && $0.height == height } }) {
            return cached.buffer
        }
        let image = try prepared.flatMap { $0.width == width && $0.height == height ? $0 : nil }
            ?? LinearPhotoImage(photo.color, width: width, height: height)
        let buffer = try image.withUnsafeStorage { pixels -> MTLBuffer in
            guard let buffer = device.makeBuffer(bytes: pixels.baseAddress!, length: pixels.count * 8, options: .storageModeShared) else {
                throw PhotoGPUError("无法上传照片")
            }
            return buffer
        }
        plates.withLock { entries in
            entries.insert(PlateEntry(image: photo.color, width: width, height: height, buffer: buffer), at: 0)
            if entries.count > 2 { entries.removeLast(entries.count - 2) }
        }
        return buffer
    }

    private func geometry(for object: PhotoObject, key: GeometryKey, previous: [GeometryKey: RasterGeometry]) throws -> RasterGeometry {
        let mesh = object.mesh
        // Tangents only for a normal-mapped material with normals, as `PhotoObject.worldTangents` gives them.
        let tangentSet = object.material.flatMap { material in
            material.isOutlineHull || mesh.normals == nil ? nil : material.normalMap?.texture.texCoord
        }
        let tangentTransform = tangentSet == nil ? .identity : object.material?.normalMap?.texture.transform ?? .identity
        if let saved = previous[key], saved.mesh == mesh, saved.tangentSet == tangentSet,
           saved.tangentTransform == tangentTransform { return saved }
        let vertexCount = mesh.positions.count
        let faces = mesh.indices.count / 3
        let positions = try gpu.makeBuffer(mesh.positions)
        let indices: MTLBuffer
        if let saved = previous[key], saved.mesh.indices == mesh.indices {
            indices = saved.indices
        } else {
            indices = try gpu.makeBuffer(Array(mesh.indices.prefix(faces * 3)))
        }
        let normals = try mesh.normals.flatMap { $0.count == vertexCount ? try gpu.makeBuffer($0) : nil }
        var texcoords: [MTLBuffer?] = [nil, nil, nil, nil]
        var colors: MTLBuffer?
        if object.material != nil {
            for set in 0..<4 {
                if let coords = mesh.texcoords[set], coords.count == vertexCount { texcoords[set] = try gpu.makeBuffer(coords) }
            }
            if let vertexColors = mesh.vertexColors, vertexColors.count == vertexCount { colors = try gpu.makeBuffer(vertexColors) }
        }
        let tangents = try tangentSet.flatMap { set in
            try mesh.shadingTangents(texCoord: set, transform: tangentTransform).flatMap { $0.count == vertexCount ? try gpu.makeBuffer($0) : nil }
        }
        return RasterGeometry(mesh: mesh, positions: positions, indices: indices, normals: normals, texcoords: texcoords,
                              colors: colors, tangents: tangents, tangentSet: tangentSet,
                              tangentTransform: tangentTransform, faceCount: faces)
    }

    private struct Draw {
        var record: PreviewDrawRecord
        let geometry: RasterGeometry
        let objectID: UUID?
        /// The index in the rasterizer's object list with outline hulls: a fragment's surface index.
        var surfaceIndex = 0
        var blends = false
        var writesDepth = false
        var queue: Int?
        /// The layer owner of a captured object, else -1.
        var owner: Int32 = -1
    }

    private struct FragmentLists {
        let heads: MTLBuffer
        let nodes: MTLBuffer
        let counter: MTLBuffer
        let capacity: Int
        let maskOfKey: MTLBuffer
        /// The draw of each fragment key.
        let keyedDraws: [Int]
    }

    /// Pixels the draws can cover: each object's local box projected, the whole frame if a box reaches behind the
    /// near plane. It contains the CPU matte's `covered` bounds, so the matte at every present pixel is the same.
    private static func projectedBounds(_ draws: [Draw], frame: PhotoCameraGeometry) -> PhotoPixelBounds {
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        let whole = PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width)
        var bounds = PhotoPixelBounds(top: height, left: width, bottom: 0, right: 0)
        for draw in draws {
            let lower = draw.geometry.lower, upper = draw.geometry.upper
            guard lower.x <= upper.x else { continue }
            let record = draw.record
            let orientation = simd_quatf(vector: record.orientation)
            let size = SIMD3(record.size.x, record.size.y, record.size.z)
            for corner in 0..<8 {
                let local = SIMD3(corner & 1 == 0 ? lower.x : upper.x, corner & 2 == 0 ? lower.y : upper.y,
                                  corner & 4 == 0 ? lower.z : upper.z)
                let offset = SIMD3<Double>(SIMD3(record.offset.x, record.offset.y, record.offset.z) + orientation.act(local * size))
                let view = frame.viewPoint(offset)
                guard view.z >= PhotoCameraGeometry.nearDepth, view.x.isFinite, view.y.isFinite else { return whole }
                let pixel = frame.project(view)
                guard pixel.x.isFinite, pixel.y.isFinite else { return whole }
                bounds = PhotoPixelBounds(top: min(bounds.top, Int(floor(pixel.y)) - 1), left: min(bounds.left, Int(floor(pixel.x)) - 1),
                                          bottom: max(bounds.bottom, Int(ceil(pixel.y)) + 2), right: max(bounds.right, Int(ceil(pixel.x)) + 2))
            }
        }
        return bounds.intersection(whole)
    }

    /// The lightweight preview frame: the composited colour and, when requested, its visible depth and the nearest
    /// virtual depth.
    func render(_ request: Request) async throws -> (image: LinearPhotoImage, depth: PhotoFrameDepth?, virtualDepth: [Float]?) {
        let result = try await render(request, matteOnly: false)
        guard let image = result.image else { throw PhotoGPUError("预览没有画面") }
        return (image, result.depth, result.virtualDepth)
    }

    /// Each pixel's nearest virtual surface with any coverage (`ProjectedSurface.nearestVirtualDepth`), from the
    /// lightweight raster of the same objects: what a photoreal frame's lens focuses on over unaligned relative depth.
    func nearestVirtualDepth(objects: [PhotoObject], frame: PhotoCameraGeometry, photo: FixedCameraPhoto,
                             plate: LinearPhotoImage?) async throws -> [Float] {
        var request = Request(objects: objects, frame: frame, lighting: nil, shadows: false, sceneCache: nil, photo: photo,
                              depthScale: nil, preparedPlate: plate,
                              occlusion: PhotoOcclusionRefinement(settings: PhotoOcclusionSettings(), model: nil),
                              recordsDepth: false)
        request.recordsVirtualDepth = true
        guard let depth = try await render(request, matteOnly: false).virtualDepth else { throw PhotoGPUError("预览没有虚拟深度") }
        return depth
    }

    private struct Rendered {
        var image: LinearPhotoImage?
        var depth: PhotoFrameDepth?
        var matte: PhotoOcclusionMatte?
        /// Set when the blended fragments overflowed their list: the count the frame needs.
        var neededFragments: Int?
        /// PSD layer records, the plate under them and the nearest virtual depth, when the request captures layers.
        var layers: PhotoLayerPixels?
        var plate: LinearPhotoImage?
        var virtualDepth: [Float]?
        /// Set when the layer pool overflowed: the entries the frame needs.
        var neededLayerEntries: Int?
    }

    /// A frame whose blended fragments or layer records overflow their buffers renders again with room for all.
    private func render(_ request: Request, matteOnly: Bool) async throws -> Rendered {
        var capacity: Int?
        var layerCapacity: Int?
        for _ in 0..<4 {
            let result = try await render(request, matteOnly: matteOnly, fragmentCapacity: capacity, layerCapacity: layerCapacity)
            if let needed = result.neededFragments {
                PhotoGPU.log("preview: \(needed) blended fragments overflowed the list, rendering again")
                capacity = needed + needed / 8 + 1024
            } else if let needed = result.neededLayerEntries {
                PhotoGPU.log("preview: \(needed) layer entries overflowed the pool, rendering again")
                layerCapacity = needed + needed / 8 + 1024
            } else {
                return result
            }
        }
        throw PhotoGPUError("透明片元或图层记录过多")
    }

    /// The preview frame and its PSD layers (`compositePreview` with a layer capture): the per-pixel records with
    /// the matte applied, the plate, the depth layer and the objects' own sources, written into `capture`.
    func render(_ request: Request, capture: PhotoLayerCapture, sourceObjects: [PhotoObject],
                lighting: PhotoLighting?) async throws -> (image: LinearPhotoImage, depth: PhotoFrameDepth?, virtualDepth: [Float]?) {
        var request = request
        request.layerOwners = capture.indices
        let started = ContinuousClock.now
        let result = try await render(request, matteOnly: false)
        guard let image = result.image, let layers = result.layers, let plate = result.plate else {
            throw PhotoGPUError("预览没有图层")
        }
        let frame = request.frame
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        // Aligned depth keeps the visible depth; otherwise the virtual layer's own depth (`PhotoFrameDepth.preview`).
        let registered: PhotoFrameDepth?
        if let depth = result.depth, request.depthScale != nil, request.photo.depth != nil {
            registered = depth
        } else {
            registered = try PhotoFrameDepth.composited(photo: request.photo, depthScale: request.depthScale, width: width,
                                                        height: height, virtualDepth: result.virtualDepth ?? [],
                                                        retainVirtualDepth: true)
        }
        let cpu = try projectedLayerSourcesOnCPU(sourceObjects, frame: frame, lighting: lighting, owners: capture.indices)
        let bounds = cpu.bounds
        var parts: [UUID: [PhotoObject]] = [:]
        for object in sourceObjects {
            if let id = object.objectID, bounds[id] != nil { parts[id, default: []].append(object) }
        }
        let sources = PhotoLayerSources(bounds: bounds) { [self, parts] subject, region, needsSource, emit in
            guard let objects = parts[subject], !region.isEmpty else { return }
            let values: [SIMD4<Float>]
            do {
                values = try isolatedSource(objects, frame: frame, lighting: lighting, region: region)
            } catch {
                // A layer whose GPU source fails (cancellation aside) rasterizes it on the CPU.
                if error is CancellationError || Task.isCancelled { throw error }
                PhotoGPU.log("preview layer source on the CPU: \(error)")
                try cpu.visit(subject, region, needsSource, emit)
                return
            }
            for y in region.top..<region.bottom {
                try Task.checkCancellation()
                for x in region.left..<region.right where needsSource(x, y) {
                    let value = values[(y - region.top) * region.width + x - region.left]
                    if value.w > 0 { emit(x, y, value) }
                }
            }
        }
        capture.result.withLock {
            $0 = .init(pixels: layers, background: plate, depth: registered, sources: sources)
        }
        if PhotoGPU.logsTimings {
            PhotoGPU.log("preview layers \(width)x\(height): \(layers.mixtures.count) mixed pixels, total " +
                         String(format: "%.1f ms", (ContinuousClock.now - started) / .milliseconds(1)))
        }
        return (image, result.depth, request.recordsVirtualDepth ? result.virtualDepth : nil)
    }

    private struct DrawSet {
        let objects: [PhotoObject]
        let shading: PhotoLighting.Shading?
        let uniforms: PreviewFrameUniforms
        let emitterBuffer: MTLBuffer
        let draws: [Draw]
        let materialBuffer: MTLBuffer
        let objectBuffer: MTLBuffer
        let textureBuffer: MTLBuffer
        let textureResources: [MTLResource]
    }

    /// The frame's uniforms, and the geometry, materials and draws in the CPU rasterizer's order. An isolated layer
    /// source leaves the geometry cache to the frames.
    // swiftlint:disable:next function_body_length
    private func prepareDraws(_ sourceObjects: [PhotoObject], frame: PhotoCameraGeometry, lighting: PhotoLighting?,
                              layerOwners: [UUID: Int32]?, updatesCache: Bool) throws -> DrawSet {
        gpu.releaseUnusedTextures()
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        let objects = photoObjectsWithOutlines(sourceObjects, frame: frame)
        let shading = lighting.map { PhotoLighting.Shading($0, camera: frame) }

        // Frame uniforms.
        var uniforms = PreviewFrameUniforms()
        uniforms.right = vector4(frame.right)
        uniforms.up = vector4(frame.up)
        uniforms.forward = vector4(frame.forward)
        uniforms.eye = vector4(frame.eye)
        uniforms.lens = SIMD4(Float(frame.dimensions.x), Float(frame.dimensions.y), Float(frame.focal.x), Float(frame.focal.y))
        uniforms.center = SIMD4(Float(frame.center.x), Float(frame.center.y), 0, 0)
        func matrix(_ orientation: CGImagePropertyOrientation) -> SIMD4<Float> {
            let x = orientation.orientPhotoOffset([1, 0]), y = orientation.orientPhotoOffset([0, 1])
            return SIMD4(Float(x.x), Float(x.y), Float(y.x), Float(y.y))
        }
        uniforms.toScreen = matrix(frame.screenOrientation)
        uniforms.toCamera = matrix(frame.screenOrientation.inversePhotoOrientation)
        uniforms.light = vector4(simd_normalize(SIMD3<Double>(-0.35, 0.65, -0.68)))
        var emitters: [GPUEmitterRecord] = []
        if let shading {
            uniforms.keyView = vector4(shading.direction, 1)
            uniforms.keyWorld = vector4(shading.worldDirection, shading.hasKeyLight ? 1 : 0)
            uniforms.key = vector4(shading.keyRadiance)
            uniforms.fill = vector4(shading.fillRadiance)
            emitters = shading.emitters.map { emitter in
                let kind: Float = switch emitter.kind {
                case .directional: 0
                case .point: 1
                case .area: 2
                }
                return GPUEmitterRecord(radiance: vector4(emitter.radiance, kind),
                                        worldDirection: vector4(emitter.worldDirection, emitter.castsShadows ? 1 : 0),
                                        viewDirection: vector4(emitter.viewDirection, Float(emitter.radius)),
                                        worldPosition: vector4(emitter.worldPosition), viewPosition: vector4(emitter.viewPosition),
                                        worldAxis: vector4(emitter.worldAxis), viewAxis: vector4(emitter.viewAxis))
            }
        }
        uniforms.counts = SIMD4(UInt32(emitters.count), UInt32(width), UInt32(height), 0)
        let emitterBuffer = try gpu.makeBuffer(emitters)

        // Geometry, materials and draws in the CPU rasterizer's order.
        let previous = geometries.withLock { $0 }
        var next: [GeometryKey: RasterGeometry] = [:]
        var ordinals: [UUID?: Int] = [:]
        var draws: [Draw] = []
        try GPUMaterialRecord.checkLayout()
        try GPUTextureEntry.checkLayout()
        var materials: [GPUMaterialRecord] = []
        var objectRecords: [GPUObjectRecord] = []
        var textureEntries: [GPUTextureEntry] = []
        var textureSlots: [String: Int32] = [:]
        var textureResources: [MTLResource] = []
        /// `data` reads the texture unconverted, as a normal map's values are (`PhotoTexture.sampleData`).
        func slot(_ texture: PhotoTexture?, data: Bool = false) throws -> Int32 {
            guard let texture else { return -1 }
            let sampler = PhotoGPU.samplerIndex(texture)
            let key = "\(ObjectIdentifier(texture.image).hashValue)-\(sampler)\(data ? "-data" : "")\(PhotoGPU.transformKey(texture.transform))"
            if let index = textureSlots[key] { return index }
            let decoded = try gpu.texture(for: texture.image)
            guard let resource = data ? decoded.makeTextureView(pixelFormat: .rgba8Unorm) : decoded else {
                throw PhotoGPUError("无法创建VRM法线纹理")
            }
            let index = Int32(textureEntries.count)
            textureEntries.append(GPUTextureEntry(texture: resource.gpuResourceID, sampler: gpu.samplers[sampler].gpuResourceID,
                                                  transform: texture.transform))
            textureResources.append(resource)
            textureSlots[key] = index
            return index
        }
        for (surfaceIndex, object) in objects.enumerated()
        where object.mesh.indices.count >= 3 && (object.material != nil || object.color.w == .max) {
            try Task.checkCancellation()
            let ordinal = ordinals[object.objectID, default: 0]
            ordinals[object.objectID] = ordinal + 1
            let key = GeometryKey(id: object.objectID, ordinal: ordinal)
            let geometry = try geometry(for: object, key: key, previous: previous)
            next[key] = geometry
            var record = PreviewDrawRecord()
            record.offset = vector4(SIMD3<Double>(object.position) - frame.eye)
            record.size = SIMD4(object.size, 0)
            record.orientation = object.orientation.vector
            let swatch = SIMD3<Double>(Double(object.color.x), Double(object.color.y), Double(object.color.z)) / 255
            record.swatch = vector4(swatch)
            record.albedo = vector4(SIMD3(PhotoLighting.linear(swatch.x), PhotoLighting.linear(swatch.y), PhotoLighting.linear(swatch.z)))
            var flags: UInt32 = 0
            if geometry.normals != nil, object.size.x != 0, object.size.y != 0, object.size.z != 0 { flags |= 1 }
            if object.mesh.reversesWinding { flags |= 2 }
            var materialIndex: UInt32 = 0
            if let material = object.material {
                flags |= 4
                materialIndex = UInt32(materials.count)
                var m = GPUMaterialRecord()
                m.baseColorFactor = material.baseColorFactor
                var bits: UInt32 = 0
                if material.doubleSided { bits |= 1 << 0 }
                if let toon = material.toon {
                    bits |= 1 << 1
                    m.shade = SIMD4(toon.shadeColorFactor, toon.toony)
                    if toon.writesTransparentDepth { bits |= 1 << 3 }
                }
                if material.isOutlineHull { bits |= 1 << 2 }
                if let outline = material.outline {
                    bits |= 1 << 4
                    m.outline = SIMD4(outline.color, outline.lightingMix)
                }
                if let emission = material.emission {
                    bits |= 1 << 6
                    m.emission = SIMD4(emission.factor, 0)
                }
                m.params = SIMD4(material.alphaCutoff, material.toon?.shift ?? 0, 0, 0)
                m.textures = SIMD4(try slot(material.baseColorTexture), try slot(material.toon?.shadeTexture),
                                   try slot(material.emission?.texture), try slot(material.toon?.matcap?.texture))
                m.sets = SIMD4(UInt32(material.baseColorTexture?.texCoord ?? 0), UInt32(material.toon?.shadeTexture?.texCoord ?? 0),
                               UInt32(material.emission?.texture?.texCoord ?? 0), 0)
                bits |= try m.setRim(of: material) { try slot($0) }
                if let map = material.normalMap, geometry.tangents != nil {
                    m.normalTextures = SIMD4(try slot(map.texture, data: true), Int32(map.texture.texCoord), 0, 0)
                    m.normalMap = SIMD4(map.scale, 0, 0, 0)
                }
                if let map = material.toon?.shiftTexture {
                    m.shiftTextures = SIMD4(try slot(map, data: true), Int32(map.texCoord), 0, 0)
                    m.shiftScale = SIMD4(material.toon?.shiftScale ?? 1, 0, 0, 0)
                }
                m.modes.x = bits
                m.modes.y = switch material.alphaMode {
                case .opaque: 0
                case .mask: 1
                case .blend: 2
                }
                materials.append(m)
            }
            record.info = SIMD4(flags, materialIndex, UInt32(geometry.faceCount), UInt32(object.mesh.positions.count))
            objectRecords.append(GPUObjectRecord(
                positions: geometry.positions.gpuAddress, indices: geometry.indices.gpuAddress,
                normals: geometry.normals?.gpuAddress ?? 0,
                texcoord0: geometry.texcoords[0]?.gpuAddress ?? 0, texcoord1: geometry.texcoords[1]?.gpuAddress ?? 0,
                texcoord2: geometry.texcoords[2]?.gpuAddress ?? 0, texcoord3: geometry.texcoords[3]?.gpuAddress ?? 0,
                colors: geometry.colors?.gpuAddress ?? 0, faceRoles: 0, tangents: geometry.tangents?.gpuAddress ?? 0,
                surface: 0, opaqueSurface: 0,
                faceCount: UInt32(geometry.faceCount), vertexCount: UInt32(object.mesh.positions.count)))
            var draw = Draw(record: record, geometry: geometry, objectID: object.objectID, surfaceIndex: surfaceIndex)
            if let owners = layerOwners, let id = object.objectID, let owner = owners[id] { draw.owner = owner }
            if let material = object.material, material.alphaMode == .blend {
                draw.blends = true
                draw.writesDepth = material.toon?.writesTransparentDepth == true
                draw.queue = material.authorTransparentDepthQueue
            }
            draws.append(draw)
        }
        if updatesCache { geometries.withLock { $0 = next } }
        let materialBuffer = try gpu.makeBuffer(materials)
        let objectBuffer = try gpu.makeBuffer(objectRecords)
        let textureBuffer = try gpu.makeBuffer(textureEntries)
        return DrawSet(objects: objects, shading: shading, uniforms: uniforms, emitterBuffer: emitterBuffer, draws: draws,
                       materialBuffer: materialBuffer, objectBuffer: objectBuffer, textureBuffer: textureBuffer,
                       textureResources: textureResources)
    }

    /// Draws `selected` into colour and depth targets, and with `owners` each pixel's layer owner.
    private func encodeRaster(_ commands: MTLCommandBuffer, _ selected: [(offset: Int, element: Draw)], prepared: DrawSet,
                              width: Int, height: Int, owners: Bool,
                              target: (MTLPixelFormat, MTLTextureUsage) throws -> MTLTexture) throws
        -> (color: MTLTexture, depth: MTLTexture, owner: MTLTexture?) {
        let colorUsage: MTLTextureUsage = [.renderTarget, .shaderRead, .shaderWrite]
        var uniforms = prepared.uniforms
        let colorTarget = try target(.rgba16Float, colorUsage)
        let depthTarget = try target(.r32Float, [.renderTarget, .shaderRead, .shaderWrite])
        let ownerTarget = owners ? try target(.r32Sint, [.renderTarget, .shaderRead]) : nil
        let zBuffer = try target(.depth32Float, [.renderTarget])
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTarget
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[1].texture = depthTarget
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].clearColor = MTLClearColor(red: .infinity, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[1].storeAction = .store
        if let ownerTarget {
            pass.colorAttachments[2].texture = ownerTarget
            pass.colorAttachments[2].loadAction = .clear
            pass.colorAttachments[2].clearColor = MTLClearColor(red: -1, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[2].storeAction = .store
        }
        pass.depthAttachment.texture = zBuffer
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw PhotoGPUError("无法编码预览光栅") }
        encoder.setRenderPipelineState(owners ? rasterLayers : raster)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        encoder.useResources(prepared.textureResources, usage: .read, stages: .fragment)
        encoder.useResources(selected.flatMap(\.element.geometry.resources), usage: .read, stages: .fragment)
        encoder.setVertexBuffer(prepared.emitterBuffer, offset: 0, index: 5)
        encoder.setVertexBuffer(prepared.materialBuffer, offset: 0, index: 6)
        encoder.setFragmentBuffer(prepared.materialBuffer, offset: 0, index: 3)
        encoder.setFragmentBuffer(prepared.textureBuffer, offset: 0, index: 4)
        encoder.setFragmentBuffer(prepared.emitterBuffer, offset: 0, index: 5)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 0)
        for (index, draw) in selected {
            var record = draw.record
            encoder.setVertexBytes(&record, length: MemoryLayout<PreviewDrawRecord>.stride, index: 1)
            encoder.setFragmentBytes(&record, length: MemoryLayout<PreviewDrawRecord>.stride, index: 1)
            encoder.setVertexBuffer(draw.geometry.positions, offset: 0, index: 2)
            encoder.setVertexBuffer(draw.geometry.indices, offset: 0, index: 3)
            encoder.setVertexBuffer(draw.geometry.normals ?? draw.geometry.positions, offset: 0, index: 4)
            encoder.setFragmentBuffer(prepared.objectBuffer, offset: index * MemoryLayout<GPUObjectRecord>.stride, index: 2)
            if owners {
                var owner = draw.owner
                encoder.setFragmentBytes(&owner, length: MemoryLayout<Int32>.stride, index: 7)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.geometry.faceCount * 3)
        }
        encoder.endEncoding()
        return (colorTarget, depthTarget, ownerTarget)
    }

    // swiftlint:disable:next function_body_length
    private func render(_ request: Request, matteOnly: Bool, fragmentCapacity: Int?, layerCapacity: Int?) async throws -> Rendered {
        let started = ContinuousClock.now
        let frame = request.frame
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        let prepared = try prepareDraws(request.objects, frame: frame, lighting: request.lighting,
                                        layerOwners: request.layerOwners, updatesCache: true)
        let objects = prepared.objects, shading = prepared.shading, draws = prepared.draws
        var uniforms = prepared.uniforms
        let emitterBuffer = prepared.emitterBuffer, materialBuffer = prepared.materialBuffer
        let objectBuffer = prepared.objectBuffer, textureBuffer = prepared.textureBuffer
        let textureResources = prepared.textureResources

        // Scratch memory, returned to the pool once the GPU is done with it.
        var scratchBuffers: [MTLBuffer] = []
        var scratchTextures: [MTLTexture] = []
        defer { pool.recycle(buffers: scratchBuffers, textures: scratchTextures) }
        func buffer(_ length: Int, shared: Bool = false) throws -> MTLBuffer {
            let buffer = try pool.buffer(length, shared: shared)
            scratchBuffers.append(buffer)
            return buffer
        }
        func target(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let texture = try pool.texture(format, width: width, height: height, usage: usage)
            scratchTextures.append(texture)
            return texture
        }

        guard let commands = gpu.queue.makeCommandBuffer() else { throw PhotoGPUError("无法创建Metal命令缓冲") }
        commands.label = "BalloonBox preview"
        /// Draws `selected` into colour and depth targets, and with `owners` each pixel's layer owner.
        func rasterize(_ selected: [(offset: Int, element: Draw)],
                       owners: Bool = false) throws -> (color: MTLTexture, depth: MTLTexture, owner: MTLTexture?) {
            try encodeRaster(commands, selected, prepared: prepared, width: width, height: height, owners: owners, target: target)
        }
        let capturesLayers = request.layerOwners != nil && !matteOnly
        let (colorTarget, depthTarget, ownerTarget) = try rasterize(draws.enumerated().filter { !$0.element.blends },
                                                                    owners: capturesLayers)
        let lists = try encodeFragmentLists(commands, draws: draws, objects: objects, fragmentCapacity: fragmentCapacity,
                                            occlusion: request.occlusion, frame: frame, uniforms: uniforms,
                                            emitterBuffer: emitterBuffer, materialBuffer: materialBuffer,
                                            textureBuffer: textureBuffer, objectBuffer: objectBuffer,
                                            textureResources: textureResources, buffer: buffer)

        // Hard shadows of the shadow-casting lights, from the same scene as the photoreal tracer.
        if request.shadows, let shading, shading.hasKeyLight || shading.emitters.contains(where: \.castsShadows) {
            let scene = try gpu.prepareScene(request.objects, membranes: [:], cache: request.sceneCache?.gpu)
            if let instances = scene.instances {
                let step = 3
                var grid = SIMD4<UInt32>(UInt32((width - 1) / step + 2), UInt32((height - 1) / step + 2), UInt32(step), 0)
                let nodes = try buffer(Int(grid.x * grid.y) * MemoryLayout<SIMD4<Float>>.stride)
                guard let compute = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码预览阴影") }
                compute.useResources(scene.resources, usage: .read)
                func bind(_ encoder: MTLComputeCommandEncoder) {
                    encoder.setAccelerationStructure(instances, bufferIndex: 0)
                    encoder.setBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 1)
                    encoder.setBuffer(scene.objects, offset: 0, index: 2)
                    encoder.setBuffer(scene.surfaces, offset: 0, index: 3)
                    encoder.setBuffer(scene.materials, offset: 0, index: 4)
                    encoder.setBuffer(scene.textures, offset: 0, index: 5)
                    encoder.setBuffer(emitterBuffer, offset: 0, index: 6)
                    encoder.setBuffer(nodes, offset: 0, index: 7)
                    encoder.setBytes(&grid, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 8)
                    encoder.setTexture(depthTarget, index: 0)
                }
                dispatch(compute, "previewShadowNodes", width: Int(grid.x), height: Int(grid.y)) { bind($0) }
                dispatch(compute, "previewShadowApply", width: width, height: height) { encoder in
                    bind(encoder)
                    encoder.setTexture(colorTarget, index: 1)
                }
                compute.endEncoding()
            }
        }

        // The photo composite with the hard per-pixel depth test.
        let plate = try plateBuffer(request.photo, prepared: request.preparedPlate, width: width, height: height)
        let map = request.photo.depth
        let aligned = request.depthScale != nil && map != nil
        let mapBuffer = try aligned ? gpu.makeBuffer(map!.values) : gpu.makeBuffer(length: 16)
        let count = width * height
        let output = try buffer(count * 8, shared: true)
        let recordsVisible = request.recordsDepth && aligned
        let visibleDepth = try buffer(recordsVisible ? count * 4 : 16, shared: true)
        let virtualDepth = try buffer(count * 4, shared: (!aligned && request.recordsDepth) || matteOnly || capturesLayers ||
                                      request.recordsVirtualDepth)
        let bounds = try gpu.makeBuffer([Int32(height), Int32(width), 0, 0])
        var composite = CompositeUniforms(size: SIMD4(UInt32(width), UInt32(height), UInt32(map?.width ?? 1), UInt32(map?.height ?? 1)),
                                          scale: SIMD4(request.depthScale ?? 0, aligned ? 1 : 0, recordsVisible ? 1 : 0,
                                                       lists == nil ? 0 : 1))
        guard let compute = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码预览合成") }
        dispatch(compute, "previewComposite", width: width, height: height) { encoder in
            encoder.setBytes(&composite, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
            encoder.setBuffer(plate, offset: 0, index: 1)
            encoder.setBuffer(mapBuffer, offset: 0, index: 2)
            encoder.setBuffer(output, offset: 0, index: 3)
            encoder.setBuffer(visibleDepth, offset: 0, index: 4)
            encoder.setBuffer(virtualDepth, offset: 0, index: 5)
            encoder.setBuffer(bounds, offset: 0, index: 6)
            encoder.setBuffer(lists?.heads ?? bounds, offset: 0, index: 7)
            encoder.setBuffer(lists?.nodes ?? bounds, offset: 0, index: 8)
            encoder.setTexture(colorTarget, index: 0)
            encoder.setTexture(depthTarget, index: 1)
        }
        compute.endEncoding()

        // PSD layers: a record per pixel, mixtures in a shared pool (PhotoGPULayerShader), from the composite before
        // the matte moves it, so they are encoded just before `matteApply`, or here without a matte.
        var layerOutputs: (codes: MTLBuffer, entries: MTLBuffer, status: MTLBuffer, capacity: Int)?
        /// The layer kernel, with the matte and a region buffer for the background replacements when there is one.
        var encodeLayers: ((MTLComputeCommandEncoder, LayerMatte?, MTLBuffer?) -> Void)?
        if capturesLayers, let ownerTarget {
            try GPULayerEntry.checkLayout()
            let hint = layerHints.withLock { $0[count] }.map { $0 + $0 / 4 }
            let capacity = layerCapacity ?? max(65_536, hint ?? count / 16)
            let codes = try buffer(count * 4, shared: true)
            let entries = try buffer(capacity * MemoryLayout<GPULayerEntry>.stride, shared: true)
            let status = try buffer(16, shared: true)
            memset(status.contents(), 0, 16)
            let keyOwner = try gpu.makeBuffer(lists.map { $0.keyedDraws.map { draws[$0].owner } } ?? [Int32(-1)])
            layerOutputs = (codes, entries, status, capacity)
            let compositeUniforms = composite
            encodeLayers = { [self] encoder, matte, plates in
                var frameUniforms = compositeUniforms
                var matteUniforms = matte?.uniforms ?? MatteUniforms()
                var options = SIMD4<UInt32>(matte == nil ? 0 : 1, UInt32(capacity), lists == nil ? 0 : 1, 0)
                dispatch(encoder, "previewLayers", width: width, height: height) { encoder in
                    encoder.setBytes(&frameUniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
                    encoder.setBytes(&matteUniforms, length: MemoryLayout<MatteUniforms>.stride, index: 1)
                    encoder.setBytes(&options, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 2)
                    encoder.setBuffer(plate, offset: 0, index: 3)
                    encoder.setBuffer(mapBuffer, offset: 0, index: 4)
                    encoder.setBuffer(output, offset: 0, index: 5)
                    encoder.setBuffer(virtualDepth, offset: 0, index: 6)
                    encoder.setBuffer(lists?.heads ?? codes, offset: 0, index: 7)
                    encoder.setBuffer(lists?.nodes ?? codes, offset: 0, index: 8)
                    encoder.setBuffer(keyOwner, offset: 0, index: 9)
                    encoder.setBuffer(matte?.hard ?? codes, offset: 0, index: 10)
                    encoder.setBuffer(matte?.soft ?? codes, offset: 0, index: 11)
                    encoder.setBuffer(codes, offset: 0, index: 12)
                    encoder.setBuffer(entries, offset: 0, index: 13)
                    encoder.setBuffer(status, offset: 0, index: 14)
                    encoder.setBuffer(matte?.alpha ?? codes, offset: 0, index: 15)
                    encoder.setBuffer(matte?.lanes ?? codes, offset: 0, index: 16)
                    encoder.setBuffer(plates ?? codes, offset: 0, index: 17)
                    encoder.setTexture(colorTarget, index: 0)
                    encoder.setTexture(depthTarget, index: 1)
                    encoder.setTexture(ownerTarget, index: 2)
                }
            }
        }

        // BX-39: the occlusion matte over the virtual layer's projected region.
        var matteRegion: PhotoPixelBounds?
        var matteCopies: (hard: MTLBuffer, soft: MTLBuffer, foreground: (alpha: MTLBuffer, lanes: MTLBuffer)?)?
        var layerPlates: MTLBuffer?
        let occlusion = request.occlusion
        let guide = occlusion.edgeGuide(photo: request.photo, depthScale: request.depthScale, width: width, height: height)
        let projected = Self.projectedBounds(draws, frame: frame)
        if aligned, let scale = request.depthScale, let map, !projected.isEmpty,
           occlusion.softensDepthEdges || guide != nil || !occlusion.paintedMasks.isEmpty {
            let (reach, cap) = occlusion.extent(width: width, height: height, guide: guide)
            let region = PhotoPixelBounds(top: projected.top - reach, left: projected.left - reach,
                                          bottom: projected.bottom + reach, right: projected.right + reach)
                .intersection(PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width))
            matteRegion = region
            // Each painted object's own nearest surface, from its draws alone.
            var objectDepths: [MTLTexture] = []
            for (index, mask) in occlusion.paintedMasks.enumerated() {
                let own = draws.enumerated().filter { $0.element.objectID == mask.objectID && !$0.element.blends }
                let objectDepth = try rasterize(own).depth
                if let lists {
                    // The object's own blended fragments count toward its nearest surface.
                    guard let fold = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码蒙版物体深度") }
                    var size = SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(index), 0)
                    dispatch(fold, "previewMaskFragments", width: width, height: height) { encoder in
                        encoder.setBytes(&size, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
                        encoder.setBuffer(lists.heads, offset: 0, index: 1)
                        encoder.setBuffer(lists.nodes, offset: 0, index: 2)
                        encoder.setBuffer(lists.maskOfKey, offset: 0, index: 3)
                        encoder.setTexture(objectDepth, index: 0)
                    }
                    fold.endEncoding()
                }
                objectDepths.append(objectDepth)
            }
            // The layer kernel inside the matte's encoder, writing the region's background replacements (BB-D30).
            var matteLayers: ((MTLComputeCommandEncoder, LayerMatte) -> Void)?
            if let encodeLayers {
                let plates = try buffer(region.width * region.height * MemoryLayout<SIMD4<Float>>.stride, shared: true)
                layerPlates = plates
                matteLayers = { encoder, matte in encodeLayers(encoder, matte, plates) }
            }
            let mattes = try encodeMatte(commands, region: region, reach: reach, cap: cap, guide: guide, occlusion: occlusion,
                                         map: map, scale: scale, width: width, height: height, plate: plate, mapBuffer: mapBuffer,
                                         composite: composite, output: output, virtualDepth: virtualDepth, color: colorTarget,
                                         depth: depthTarget, objectDepths: objectDepths, lists: lists.map { ($0.heads, $0.nodes) },
                                         applies: !matteOnly, layers: matteLayers, buffer: buffer)
            encodeLayers = nil
            if matteOnly {
                // The photoreal tracer applies the matte itself, to its own pixels.
                let bytes = region.width * region.height * 4
                let hard = try buffer(bytes, shared: true), soft = try buffer(bytes, shared: true)
                guard let blit = commands.makeBlitCommandEncoder() else { throw PhotoGPUError("无法读回遮挡蒙版") }
                blit.copy(from: mattes.hard, sourceOffset: 0, to: hard, destinationOffset: 0, size: bytes)
                blit.copy(from: mattes.soft, sourceOffset: 0, to: soft, destinationOffset: 0, size: bytes)
                // BB-D30: the photo's coverage and the foreground estimate's block means, for the tracer's own apply.
                var foreground: (alpha: MTLBuffer, lanes: MTLBuffer)?
                if let source = mattes.foreground, let guide {
                    let laneBytes = PhotoOcclusionForeground.laneCount * guide.blocks(region).width * guide.blocks(region).height * 4
                    let alpha = try buffer(bytes, shared: true), lanes = try buffer(laneBytes, shared: true)
                    blit.copy(from: source.alpha, sourceOffset: 0, to: alpha, destinationOffset: 0, size: bytes)
                    blit.copy(from: source.lanes, sourceOffset: 0, to: lanes, destinationOffset: 0, size: laneBytes)
                    foreground = (alpha, lanes)
                }
                blit.endEncoding()
                matteCopies = (hard, soft, foreground)
            }
        }
        if let encodeLayers {
            guard let encoder = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码图层") }
            encodeLayers(encoder, nil, nil)
            encoder.endEncoding()
        }
        let encoded = ContinuousClock.now
        try Task.checkCancellation()
        let completion = Completion()
        completion.attach(commands)
        commands.commit()
        try await completion.wait()
        let gpuMilliseconds = (commands.gpuEndTime - commands.gpuStartTime) * 1000
        let finished = ContinuousClock.now

        try Task.checkCancellation()
        if let lists {
            let needed = Int(lists.counter.contents().load(as: UInt32.self))
            if needed > lists.capacity { return Rendered(neededFragments: needed) }
            fragmentHints.withLock { $0[count] = needed }
            if PhotoGPU.logsTimings {
                PhotoGPU.log("preview blended fragments: \(needed) of \(lists.capacity)")
            }
        }
        if matteOnly {
            guard let region = matteRegion, let copies = matteCopies else { return Rendered() }
            let local = region.width * region.height
            let hard = Array(UnsafeBufferPointer(start: copies.hard.contents().bindMemory(to: Float.self, capacity: local), count: local))
            let soft = Array(UnsafeBufferPointer(start: copies.soft.contents().bindMemory(to: Float.self, capacity: local), count: local))
            let virtual = virtualDepth.contents().bindMemory(to: Float.self, capacity: count)
            var present = [Bool](repeating: false, count: local)
            for y in 0..<region.height {
                for x in 0..<region.width { present[y * region.width + x] = virtual[(region.top + y) * width + region.left + x].isFinite }
            }
            var foreground: PhotoOcclusionForeground?
            if let copies = copies.foreground, let guide {
                let grid = guide.blocks(region)
                let laneCount = PhotoOcclusionForeground.laneCount * grid.width * grid.height
                let alpha = Array(UnsafeBufferPointer(start: copies.alpha.contents().bindMemory(to: Float.self, capacity: local),
                                                      count: local))
                let lanes = Array(UnsafeBufferPointer(start: copies.lanes.contents().bindMemory(to: Float.self, capacity: laneCount),
                                                      count: laneCount))
                foreground = PhotoOcclusionForeground(region: region, step: guide.step, grid: grid, alpha: alpha, lanes: lanes)
            }
            if PhotoGPU.logsTimings {
                PhotoGPU.log("photoreal matte \(region.width)x\(region.height) of \(width)x\(height): GPU " +
                             String(format: "%.1f ms, total %.1f ms", gpuMilliseconds, (ContinuousClock.now - started) / .milliseconds(1)))
            }
            return Rendered(matte: PhotoOcclusionMatte(region: region, frameWidth: width, hard: hard, soft: soft, present: present,
                                                       foreground: foreground))
        }
        let pixels = output.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count)
        let image = LinearPhotoImage(width: width, height: height, copying: UnsafeBufferPointer(start: pixels, count: count))
        var depth: PhotoFrameDepth?
        if request.recordsDepth {
            if recordsVisible {
                let metres = Array(UnsafeBufferPointer(start: visibleDepth.contents().bindMemory(to: Float.self, capacity: count), count: count))
                if metres.contains(where: \.isFinite) {
                    let isRelative = map?.accuracy == .relative
                    depth = PhotoFrameDepth(width: width, height: height, metres: metres, isRelative: isRelative,
                                            relativeDepthIsInSceneMetres: isRelative)
                }
            } else {
                let virtual = Array(UnsafeBufferPointer(start: virtualDepth.contents().bindMemory(to: Float.self, capacity: count), count: count))
                depth = try PhotoFrameDepth.composited(photo: request.photo, depthScale: request.depthScale, width: width,
                                                       height: height, virtualDepth: virtual)
            }
        }
        if PhotoGPU.logsTimings {
            func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
            PhotoGPU.log("preview \(width)x\(height) draws \(draws.count) encode \(ms(encoded - started)) ms, " +
                         "GPU \(String(format: "%.1f", gpuMilliseconds)) ms" +
                         (matteRegion.map { " (matte \($0.width)x\($0.height))" } ?? "") +
                         ", waited \(ms(finished - encoded)) ms, read back \(ms(ContinuousClock.now - finished)) ms, " +
                         "total \(ms(ContinuousClock.now - started)) ms")
        }
        var rendered = Rendered(image: image, depth: depth)
        if let outputs = layerOutputs {
            let status = outputs.status.contents().bindMemory(to: UInt32.self, capacity: 4)
            if status[1] != 0 { throw PhotoGPUError("某个像素重叠的图层物体超过\(GPULayerEntry.maximumOwners)个") }
            let needed = Int(status[0])
            if needed > outputs.capacity { return Rendered(neededLayerEntries: needed) }
            layerHints.withLock { $0[count] = needed }
            var layers = PhotoLayerPixels(gpuCodes: outputs.codes, entries: outputs.entries, count: count)
            if let layerPlates, let region = matteRegion {
                // NaN marks a matte pixel whose background layer stays the plate.
                let values = layerPlates.contents().bindMemory(to: SIMD4<Float>.self, capacity: region.width * region.height)
                for y in 0..<region.height {
                    for x in 0..<region.width where !values[y * region.width + x].x.isNaN {
                        layers.plates[(region.top + y) * width + region.left + x] = values[y * region.width + x]
                    }
                }
            }
            rendered.layers = layers
            rendered.plate = LinearPhotoImage(width: width, height: height, copying: UnsafeBufferPointer(
                start: plate.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count))
            rendered.virtualDepth = Array(UnsafeBufferPointer(start: virtualDepth.contents().bindMemory(to: Float.self, capacity: count),
                                                              count: count))
        }
        if request.recordsVirtualDepth, rendered.virtualDepth == nil {
            rendered.virtualDepth = Array(UnsafeBufferPointer(start: virtualDepth.contents().bindMemory(to: Float.self, capacity: count),
                                                              count: count))
        }
        return rendered
    }

    /// The most fragment nodes a frame reserves before its size has a measured count (64 MB).
    private static let unhintedFragmentLimit = 1 << 21

    /// Blended fragments of `rasterizeMaterial` into per-pixel lists, which the composite sorts farther first as the
    /// CPU sorts each pixel's fragments. A depth-writing draw renders alone over a cleared depth attachment, so a
    /// fragment is kept only where it is nearest of the draw's earlier triangles (`transparentDepth`). Within an
    /// actor, each author queue's written depth hides the fragments of later queues behind it; queues render in
    /// ascending order with the depth of the earlier ones gathered in `limit`. Draws of different queues or actors
    /// never affect each other otherwise, so they need not render in list order.
    // swiftlint:disable:next function_parameter_count
    private func encodeFragmentLists(_ commands: MTLCommandBuffer, draws: [Draw], objects: [PhotoObject], fragmentCapacity: Int?,
                                     occlusion: PhotoOcclusionRefinement, frame: PhotoCameraGeometry, uniforms: PreviewFrameUniforms,
                                     emitterBuffer: MTLBuffer, materialBuffer: MTLBuffer, textureBuffer: MTLBuffer,
                                     objectBuffer: MTLBuffer, textureResources: [MTLResource],
                                     buffer: (Int, Bool) throws -> MTLBuffer) throws -> FragmentLists? {
        let blended = draws.indices.filter { draws[$0].blends }
        guard !blended.isEmpty else { return nil }
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        let count = width * height
        // `ProjectedFragment.fartherFirst` breaks depth ties by object ID string, then surface index.
        let keyed = blended.sorted { a, b in
            let left = draws[a].objectID?.uuidString ?? "", right = draws[b].objectID?.uuidString ?? ""
            return left != right ? left < right : draws[a].surfaceIndex < draws[b].surfaceIndex
        }
        var keys: [Int: UInt32] = [:]
        for (rank, index) in keyed.enumerated() { keys[index] = UInt32(rank) }
        let masks = occlusion.paintedMasks
        let maskOfKey = try gpu.makeBuffer(keyed.map { index -> Int32 in
            guard let id = draws[index].objectID else { return -1 }
            return Int32(masks.firstIndex { $0.objectID == id } ?? -1)
        })
        let capacity: Int
        #if BALLOONBOX_OFFSCREEN
        // Diagnostic builds only: BBOX_PHOTO_FRAGMENT_CAPACITY starts every frame's list that small, to exercise the
        // overflow that renders the frame again.
        let forced = ProcessInfo.processInfo.environment["BBOX_PHOTO_FRAGMENT_CAPACITY"].flatMap(Int.init)
        #else
        let forced: Int? = nil
        #endif
        if let fragmentCapacity {
            capacity = fragmentCapacity
        } else if let forced {
            capacity = max(1, forced)
        } else if let hint = fragmentHints.withLock({ $0[count] }) {
            capacity = max(1 << 16, hint + hint / 4)
        } else {
            // The projected boxes of overlapping blended draws add up to far more than their fragments: Alicia 0.51
            // in the iPhone portrait at 3024x4032 summed to 49.6 million nodes (1.6 GB) for 448 thousand fragments.
            // Start at most 64 MB; a frame that needs more renders again with its exact count, as for any overflow.
            let covered = blended.reduce(0) { total, index in
                let bounds = Self.projectedBounds([draws[index]], frame: frame)
                return total + (bounds.isEmpty ? 0 : bounds.width * bounds.height)
            }
            capacity = max(1 << 16, min(covered, count * 8, Self.unhintedFragmentLimit))
        }
        let heads = try buffer(count * 4, false)
        let nodes = try buffer(capacity * fragmentNodeStride, false)
        let counter = try buffer(16, true)
        guard let clear = commands.makeBlitCommandEncoder() else { throw PhotoGPUError("无法清空透明片元表") }
        clear.fill(buffer: heads, range: 0..<(count * 4), value: 0xff)
        clear.fill(buffer: counter, range: 0..<16, value: 0)
        clear.endEncoding()

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .memoryless
        guard let scratchDepth = device.makeTexture(descriptor: descriptor) else { throw PhotoGPUError("无法分配透明深度") }
        var uniforms = uniforms
        func pass(_ batch: [Int], writesDepth: Bool, flags: UInt32, limit: MTLBuffer?, written: MTLBuffer?) throws {
            let pass = MTLRenderPassDescriptor()
            pass.depthAttachment.texture = scratchDepth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 0
            pass.depthAttachment.storeAction = .dontCare
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw PhotoGPUError("无法编码透明片元") }
            encoder.setRenderPipelineState(transparent)
            encoder.setDepthStencilState(writesDepth ? transparentDepthState : transparentOpenState)
            encoder.setCullMode(.none)
            encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
            encoder.useResources(textureResources, usage: .read, stages: .fragment)
            encoder.useResources(batch.flatMap { draws[$0].geometry.resources }, usage: .read, stages: .fragment)
            encoder.setVertexBuffer(emitterBuffer, offset: 0, index: 5)
            encoder.setVertexBuffer(materialBuffer, offset: 0, index: 6)
            encoder.setFragmentBuffer(materialBuffer, offset: 0, index: 3)
            encoder.setFragmentBuffer(textureBuffer, offset: 0, index: 4)
            encoder.setFragmentBuffer(emitterBuffer, offset: 0, index: 5)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 0)
            encoder.setFragmentBuffer(heads, offset: 0, index: 7)
            encoder.setFragmentBuffer(nodes, offset: 0, index: 8)
            encoder.setFragmentBuffer(counter, offset: 0, index: 9)
            encoder.setFragmentBuffer(limit ?? heads, offset: 0, index: 10)
            encoder.setFragmentBuffer(written ?? heads, offset: 0, index: 11)
            for index in batch {
                let draw = draws[index]
                var record = draw.record
                var list = TransparentDrawRecord(key: keys[index] ?? 0, flags: flags, capacity: UInt32(min(capacity, Int(UInt32.max))),
                                                 width: UInt32(width))
                encoder.setVertexBytes(&record, length: MemoryLayout<PreviewDrawRecord>.stride, index: 1)
                encoder.setFragmentBytes(&record, length: MemoryLayout<PreviewDrawRecord>.stride, index: 1)
                encoder.setVertexBuffer(draw.geometry.positions, offset: 0, index: 2)
                encoder.setVertexBuffer(draw.geometry.indices, offset: 0, index: 3)
                encoder.setVertexBuffer(draw.geometry.normals ?? draw.geometry.positions, offset: 0, index: 4)
                encoder.setFragmentBuffer(objectBuffer, offset: index * MemoryLayout<GPUObjectRecord>.stride, index: 2)
                encoder.setFragmentBytes(&list, length: MemoryLayout<TransparentDrawRecord>.stride, index: 6)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.geometry.faceCount * 3)
            }
            encoder.endEncoding()
        }

        // Draws without transparent depth: one pass, no test.
        let free = blended.filter { !draws[$0].writesDepth }
        if !free.isEmpty { try pass(free, writesDepth: false, flags: 0, limit: nil, written: nil) }
        // Depth-writing draws outside any author queue: their own depth only.
        let queued = blended.filter { draws[$0].writesDepth && draws[$0].objectID != nil && draws[$0].queue != nil }
        for index in blended where draws[index].writesDepth && !queued.contains(index) {
            try pass([index], writesDepth: true, flags: 0, limit: nil, written: nil)
        }
        guard !queued.isEmpty else {
            return FragmentLists(heads: heads, nodes: nodes, counter: counter, capacity: capacity, maskOfKey: maskOfKey,
                                 keyedDraws: keyed)
        }
        // Each actor's last author queue over the whole list, as `lastQueueByActor`.
        var lastQueue: [UUID: Int] = [:]
        for object in objects {
            guard let actor = object.objectID, let queue = object.material?.authorTransparentDepthQueue else { continue }
            lastQueue[actor] = max(lastQueue[actor] ?? queue, queue)
        }
        var depths: (limit: MTLBuffer, written: MTLBuffer)?
        let actors = Dictionary(grouping: queued) { draws[$0].objectID! }
        for actor in actors.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            let members = actors[actor] ?? []
            let last = lastQueue[actor] ?? Int.max
            let queues = Set(members.compactMap { draws[$0].queue }).sorted()
            let records = queues.contains { $0 < last }
            if records {
                // All bits set reads as NaN, which hides nothing, and is the largest value for the atomic minimum.
                let pair = try depths ?? (buffer(count * 4, false), buffer(count * 4, false))
                depths = pair
                guard let reset = commands.makeBlitCommandEncoder() else { throw PhotoGPUError("无法清空作者队列深度") }
                reset.fill(buffer: pair.limit, range: 0..<(count * 4), value: 0xff)
                reset.fill(buffer: pair.written, range: 0..<(count * 4), value: 0xff)
                reset.endEncoding()
            }
            for queue in queues {
                let writes = queue < last
                var flags: UInt32 = records ? 1 : 0
                if writes { flags |= 2 }
                for index in members where draws[index].queue == queue {
                    try pass([index], writesDepth: true, flags: flags, limit: depths?.limit, written: depths?.written)
                }
                if writes, let pair = depths {
                    // Later queues see this queue's depth with the earlier ones.
                    guard let copy = commands.makeBlitCommandEncoder() else { throw PhotoGPUError("无法复制作者队列深度") }
                    copy.copy(from: pair.written, sourceOffset: 0, to: pair.limit, destinationOffset: 0, size: count * 4)
                    copy.endEncoding()
                }
            }
        }
        return FragmentLists(heads: heads, nodes: nodes, counter: counter, capacity: capacity, maskOfKey: maskOfKey,
                             keyedDraws: keyed)
    }

    // swiftlint:disable:next function_parameter_count
    private func encodeMatte(_ commands: MTLCommandBuffer, region: PhotoPixelBounds, reach: Int, cap: Float,
                             guide: PhotoOcclusionEdgeGuide?, occlusion: PhotoOcclusionRefinement, map: ScreenDepth, scale: Float,
                             width: Int, height: Int, plate: MTLBuffer, mapBuffer: MTLBuffer, composite: CompositeUniforms,
                             output: MTLBuffer, virtualDepth: MTLBuffer, color: MTLTexture, depth: MTLTexture,
                             objectDepths: [MTLTexture], lists: (heads: MTLBuffer, nodes: MTLBuffer)?, applies: Bool = true,
                             layers: ((MTLComputeCommandEncoder, LayerMatte) -> Void)? = nil,
                             buffer: (Int, Bool) throws -> MTLBuffer)
        throws -> (hard: MTLBuffer, soft: MTLBuffer, foreground: (alpha: MTLBuffer, lanes: MTLBuffer)?) {
        let (rw, rh) = (region.width, region.height)
        let count = rw * rh
        func scratch(_ bytes: Int) throws -> MTLBuffer { try buffer(bytes, false) }
        var uniforms = MatteUniforms()
        uniforms.region = SIMD4(Int32(region.top), Int32(region.left), Int32(region.bottom), Int32(region.right))
        uniforms.size = SIMD4(UInt32(width), UInt32(height), UInt32(map.width), UInt32(map.height))
        uniforms.depth = SIMD4(scale, Float(reach), cap, occlusion.settings.blurStrength)
        let long = max(width, height)
        if let model = occlusion.model {
            uniforms.model = SIMD4(model.focus, model.gain, model.sharpness, Float(model.analysisLongEdge))
            uniforms.proximity = SIMD4(model.proximity.lowerBound, model.proximity.upperBound, Float(long), 1)
        }
        var blockCount = 0
        if let guide {
            let blocks = guide.blocks(region)
            uniforms.guide = SIMD4(1, Int32(guide.step), Int32(guide.blockRadius), 0)
            uniforms.blocks = SIMD4(Int32(blocks.top), Int32(blocks.left), Int32(blocks.bottom), Int32(blocks.right))
            blockCount = blocks.width * blocks.height
        }
        var compositeUniforms = composite
        var sites = [try scratch(count * 4), try scratch(count * 4)]
        let hard = try scratch(count * 4), mapDepth = try scratch(count * 4)

        guard let encoder = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码遮挡蒙版") }
        // Ended on every exit: Metal aborts the process when an encoder is released unended, so a failed scratch
        // allocation below must still reach the caller as an error (and the frame the CPU).
        defer { encoder.endEncoding() }
        func setUniforms(_ encoder: MTLComputeCommandEncoder) {
            encoder.setBytes(&uniforms, length: MemoryLayout<MatteUniforms>.stride, index: 0)
        }
        /// Nearest sites within the reach by jump flooding (Rong and Tan 2006), from the seeds in `sites[0]`.
        func flood() {
            var step = 1
            while step < reach { step *= 2 }
            var steps: [Int] = []
            while step >= 1 { steps.append(step); step /= 2 }
            steps.append(1)
            for jump in steps {
                uniforms.jump = SIMD4(Int32(jump), 0, 0, 0)
                dispatch(encoder, "matteJumpFlood", width: rw, height: rh) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(sites[0], offset: 0, index: 1)
                    encoder.setBuffer(sites[1], offset: 0, index: 2)
                }
                sites.swapAt(0, 1)
            }
        }
        dispatch(encoder, "matteSeedVirtual", width: rw, height: rh) { encoder in
            setUniforms(encoder)
            encoder.setBuffer(virtualDepth, offset: 0, index: 1)
            encoder.setBuffer(sites[0], offset: 0, index: 2)
        }
        flood()
        dispatch(encoder, "matteHard", width: rw, height: rh) { encoder in
            setUniforms(encoder)
            encoder.setBytes(&compositeUniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 1)
            encoder.setBuffer(mapBuffer, offset: 0, index: 2)
            encoder.setBuffer(virtualDepth, offset: 0, index: 3)
            encoder.setBuffer(sites[0], offset: 0, index: 4)
            encoder.setBuffer(hard, offset: 0, index: 5)
            encoder.setBuffer(mapDepth, offset: 0, index: 6)
        }
        // Painted masks belong to the nearest virtual object; their owners need the virtual sites before reuse.
        let masks = occlusion.paintedMasks
        var owner: MTLBuffer?
        if !masks.isEmpty {
            let owners = try scratch(count * 4)
            for (index, objectDepth) in objectDepths.enumerated() {
                var maskIndex = Int32(index)
                dispatch(encoder, "matteMaskOwner", width: rw, height: rh) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(virtualDepth, offset: 0, index: 1)
                    encoder.setBuffer(owners, offset: 0, index: 2)
                    encoder.setBytes(&maskIndex, length: 4, index: 3)
                    encoder.setTexture(objectDepth, index: 0)
                }
            }
            dispatch(encoder, "matteMaskSpread", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(virtualDepth, offset: 0, index: 1)
                encoder.setBuffer(sites[0], offset: 0, index: 2)
                encoder.setBuffer(owners, offset: 0, index: 3)
            }
            owner = owners
        }

        var edge = hard
        let bw = Int(uniforms.blocks.w - uniforms.blocks.y), bh = Int(uniforms.blocks.z - uniforms.blocks.x)
        /// The clamped box mean over `radius` blocks of `lanes` channel-major lanes, in place.
        func box(_ data: MTLBuffer, lanes: Int, radius: Int) throws {
            let temporary = try scratch(lanes * blockCount * 4)
            var laneCount = UInt32(lanes)
            for pass in 0..<2 {
                uniforms.jump = SIMD4(Int32(pass), Int32(radius), 0, 0)
                dispatch(encoder, "matteBlockBox", width: bw, height: bh, depth: lanes) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(pass == 0 ? data : temporary, offset: 0, index: 1)
                    encoder.setBuffer(pass == 0 ? temporary : data, offset: 0, index: 2)
                    encoder.setBytes(&laneCount, length: 4, index: 3)
                }
            }
        }
        if let guide, blockCount > 0 {
            let lanes = PhotoOcclusionEdgeGuide.channelCount
            let channels = try scratch(lanes * blockCount * 4)
            let coefficients = try scratch(4 * blockCount * 4)
            dispatch(encoder, "matteGuideBlocks", width: bw, height: bh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(hard, offset: 0, index: 2)
                encoder.setBuffer(channels, offset: 0, index: 3)
            }
            try box(channels, lanes: lanes, radius: guide.blockRadius)
            var epsilon = PhotoOcclusionEdgeGuide.epsilon
            dispatch(encoder, "matteGuideCoefficients", width: bw, height: bh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(channels, offset: 0, index: 1)
                encoder.setBuffer(coefficients, offset: 0, index: 2)
                encoder.setBytes(&epsilon, length: 4, index: 3)
            }
            try box(coefficients, lanes: 4, radius: guide.blockRadius)
            let filtered = try scratch(count * 4), refined = try scratch(count * 4)
            dispatch(encoder, "matteGuideFilter", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(coefficients, offset: 0, index: 2)
                encoder.setBuffer(filtered, offset: 0, index: 3)
            }
            var ramp = PhotoOcclusionEdgeGuide.ramp
            dispatch(encoder, "matteGuideSharpen", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(filtered, offset: 0, index: 1)
                encoder.setBuffer(refined, offset: 0, index: 2)
                encoder.setBytes(&ramp, length: 4, index: 3)
            }
            edge = refined
        }

        let table = try scratch((rw + 1) * (rh + 1) * 8)
        /// `PhotoOcclusionRefinement.blur`: two box passes of half width 1.2247 σ where σ ≥ 0.5.
        func blur(_ input: MTLBuffer, sigma: MTLBuffer) throws -> MTLBuffer {
            let once = try scratch(count * 4), twice = try scratch(count * 4), result = try scratch(count * 4)
            func boxPass(_ source: MTLBuffer, into destination: MTLBuffer) {
                dispatch(encoder, "matteTableRows", width: rh + 1) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(source, offset: 0, index: 1)
                    encoder.setBuffer(table, offset: 0, index: 2)
                }
                dispatch(encoder, "matteTableColumns", width: rw + 1) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(table, offset: 0, index: 1)
                }
                dispatch(encoder, "matteBlurBox", width: rw, height: rh) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(source, offset: 0, index: 1)
                    encoder.setBuffer(table, offset: 0, index: 2)
                    encoder.setBuffer(sigma, offset: 0, index: 3)
                    encoder.setBuffer(destination, offset: 0, index: 4)
                }
            }
            boxPass(input, into: once)
            boxPass(once, into: twice)
            dispatch(encoder, "matteBlurFinish", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(input, offset: 0, index: 1)
                encoder.setBuffer(twice, offset: 0, index: 2)
                encoder.setBuffer(sigma, offset: 0, index: 3)
                encoder.setBuffer(result, offset: 0, index: 4)
            }
            return result
        }

        var sigma: MTLBuffer?
        if occlusion.model != nil {
            dispatch(encoder, "matteSeedOccluder", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(hard, offset: 0, index: 1)
                encoder.setBuffer(sites[0], offset: 0, index: 2)
            }
            flood()
            let blurs = try scratch(count * 4)
            dispatch(encoder, "matteSigma", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(sites[0], offset: 0, index: 1)
                encoder.setBuffer(mapDepth, offset: 0, index: 2)
                encoder.setBuffer(blurs, offset: 0, index: 3)
            }
            sigma = blurs
        }
        // BB-D30: near an in-focus edge the coverage follows the photo's colour (`PhotoOcclusionEdgeGuide.cover`), then
        // the photo's foreground colour comes from the automatic matte (`PhotoOcclusionEdgeGuide.foreground`).
        let lanes = PhotoOcclusionForeground.laneCount
        var wide: MTLBuffer?
        if occlusion.decontaminates, let guide, blockCount > 0 {
            let radii = guide.foregroundRadii
            let means = try scratch(lanes * blockCount * 4), band = try scratch(blockCount * 4), covered = try scratch(count * 4)
            var widePass: UInt32 = 0
            let refinedEdge = edge
            dispatch(encoder, "matteForegroundBlocks", width: bw, height: bh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(refinedEdge, offset: 0, index: 2)
                encoder.setBuffer(refinedEdge, offset: 0, index: 3)
                encoder.setBuffer(means, offset: 0, index: 4)
                encoder.setBytes(&widePass, length: 4, index: 5)
                encoder.setBuffer(band, offset: 0, index: 6)
            }
            try box(band, lanes: 1, radius: radii.band)
            try box(means, lanes: lanes, radius: radii.wide)
            dispatch(encoder, "matteCoverage", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(refinedEdge, offset: 0, index: 2)
                encoder.setBuffer(means, offset: 0, index: 3)
                encoder.setBuffer(band, offset: 0, index: 4)
                encoder.setBuffer(sigma ?? refinedEdge, offset: 0, index: 5)
                encoder.setBuffer(covered, offset: 0, index: 6)
            }
            edge = covered
            wide = means
        }
        var soft = edge
        if let sigma { soft = try blur(edge, sigma: sigma) }
        let automatic = soft
        var foregroundLanes: MTLBuffer?
        if let wide, let guide {
            let narrow = try scratch(lanes * blockCount * 4)
            var narrowPass: UInt32 = 1
            dispatch(encoder, "matteForegroundBlocks", width: bw, height: bh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(automatic, offset: 0, index: 2)
                encoder.setBuffer(wide, offset: 0, index: 3)
                encoder.setBuffer(narrow, offset: 0, index: 4)
                encoder.setBytes(&narrowPass, length: 4, index: 5)
                encoder.setBuffer(narrow, offset: 0, index: 6)
            }
            try box(narrow, lanes: lanes, radius: guide.foregroundRadii.narrow)
            foregroundLanes = narrow
            uniforms.foreground = SIMD4(1, 0, 0, 0)
        }
        if let owner {
            // The painted override in the region, rasterized at this render's size as the CPU does.
            var paint = [Float](repeating: 0, count: 2 * masks.count * count)
            for (index, mask) in masks.enumerated() {
                guard let override = mask.rasterize(width: width, height: height, region: region) else { continue }
                paint.replaceSubrange((2 * index * count)..<((2 * index + 1) * count), with: override.value)
                paint.replaceSubrange(((2 * index + 1) * count)..<((2 * index + 2) * count), with: override.weight)
            }
            let paintBuffer = try gpu.makeBuffer(paint)
            let short = Float(min(width, height))
            var feathers = masks.map { $0.featherFraction * short }
            let combined = try scratch(count * 4), sigma = try scratch(count * 4)
            dispatch(encoder, "matteMaskCombine", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(soft, offset: 0, index: 1)
                encoder.setBuffer(owner, offset: 0, index: 2)
                encoder.setBuffer(paintBuffer, offset: 0, index: 3)
                encoder.setBytes(&feathers, length: max(4, feathers.count * 4), index: 4)
                encoder.setBuffer(combined, offset: 0, index: 5)
                encoder.setBuffer(sigma, offset: 0, index: 6)
            }
            soft = feathers.contains { $0 > 0 } ? try blur(combined, sigma: sigma) : combined
        }
        // Layer records read the composite before the matte moves it, with the same decontamination (BB-D30).
        layers?(encoder, LayerMatte(uniforms: uniforms, hard: hard, soft: soft, alpha: automatic, lanes: foregroundLanes))
        if applies {
            var hasFragments: UInt32 = lists == nil ? 0 : 1
            dispatch(encoder, "matteApply", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(output, offset: 0, index: 2)
                encoder.setBuffer(virtualDepth, offset: 0, index: 3)
                encoder.setBuffer(hard, offset: 0, index: 4)
                encoder.setBuffer(soft, offset: 0, index: 5)
                encoder.setBuffer(lists?.heads ?? hard, offset: 0, index: 6)
                encoder.setBuffer(lists?.nodes ?? hard, offset: 0, index: 7)
                encoder.setBytes(&hasFragments, length: 4, index: 8)
                encoder.setBuffer(automatic, offset: 0, index: 9)
                encoder.setBuffer(foregroundLanes ?? automatic, offset: 0, index: 10)
                encoder.setTexture(color, index: 0)
                encoder.setTexture(depth, index: 1)
            }
        }
        return (hard, soft, foregroundLanes.map { (automatic, $0) })
    }
}

// MARK: - Photoreal matte

extension PhotoGPUPreview {
    /// The BX-39 matte of a photoreal frame (`PhotoOcclusionRefinement.matte`), from the GPU raster of the same
    /// objects. The photoreal tracer then traces only the changed pixels again without the photo's limit.
    func occlusionMatte(objects: [PhotoObject], frame: PhotoCameraGeometry, photo: FixedCameraPhoto, depthScale: Float?,
                        plate: LinearPhotoImage, occlusion: PhotoOcclusionRefinement) async throws -> PhotoOcclusionMatte? {
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        guard photo.depth != nil, depthScale != nil else { return nil }
        let guide = occlusion.edgeGuide(photo: photo, depthScale: depthScale, width: width, height: height)
        guard occlusion.softensDepthEdges || guide != nil || !occlusion.paintedMasks.isEmpty else { return nil }
        // The lightweight frame's raster and virtual depth, without its composite colour.
        let request = Request(objects: objects, frame: frame, lighting: nil, shadows: false, sceneCache: nil, photo: photo,
                              depthScale: depthScale, preparedPlate: plate, occlusion: occlusion, recordsDepth: false)
        return try await render(request, matteOnly: true).matte
    }
}

// MARK: - Layer sources

extension PhotoGPUPreview {
    /// One object rendered alone over transparency, at full precision over `region` (`projectedLayerSources`): its
    /// opaque raster and blended fragments, without shadows, the photo or the matte. Synchronous, because the PSD
    /// writer asks for each layer's sources while it writes the file.
    func isolatedSource(_ objects: [PhotoObject], frame: PhotoCameraGeometry, lighting: PhotoLighting?,
                        region: PhotoPixelBounds) throws -> [SIMD4<Float>] {
        var capacity: Int?
        for _ in 0..<3 {
            let result = try isolatedSource(objects, frame: frame, lighting: lighting, region: region, fragmentCapacity: capacity)
            if let values = result.values { return values }
            capacity = result.needed + result.needed / 8 + 1024
        }
        throw PhotoGPUError("透明片元过多")
    }

    private func isolatedSource(_ objects: [PhotoObject], frame: PhotoCameraGeometry, lighting: PhotoLighting?,
                                region: PhotoPixelBounds, fragmentCapacity: Int?) throws -> (values: [SIMD4<Float>]?, needed: Int) {
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        let prepared = try prepareDraws(objects, frame: frame, lighting: lighting, layerOwners: nil, updatesCache: false)
        var scratchBuffers: [MTLBuffer] = []
        var scratchTextures: [MTLTexture] = []
        defer { pool.recycle(buffers: scratchBuffers, textures: scratchTextures) }
        func buffer(_ length: Int, shared: Bool = false) throws -> MTLBuffer {
            let buffer = try pool.buffer(length, shared: shared)
            scratchBuffers.append(buffer)
            return buffer
        }
        func target(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let texture = try pool.texture(format, width: width, height: height, usage: usage)
            scratchTextures.append(texture)
            return texture
        }
        guard let commands = gpu.queue.makeCommandBuffer() else { throw PhotoGPUError("无法创建Metal命令缓冲") }
        commands.label = "BalloonBox layer source"
        let draws = prepared.draws
        let (color, depth, _) = try encodeRaster(commands, draws.enumerated().filter { !$0.element.blends }, prepared: prepared,
                                                 width: width, height: height, owners: false, target: target)
        let lists = try encodeFragmentLists(commands, draws: draws, objects: prepared.objects, fragmentCapacity: fragmentCapacity,
                                            occlusion: PhotoOcclusionRefinement(settings: PhotoOcclusionSettings(), model: nil),
                                            frame: frame, uniforms: prepared.uniforms, emitterBuffer: prepared.emitterBuffer,
                                            materialBuffer: prepared.materialBuffer, textureBuffer: prepared.textureBuffer,
                                            objectBuffer: prepared.objectBuffer, textureResources: prepared.textureResources,
                                            buffer: buffer)
        let count = region.width * region.height
        let output = try buffer(count * MemoryLayout<SIMD4<Float>>.stride, shared: true)
        var bounds = SIMD4<Int32>(Int32(region.top), Int32(region.left), Int32(region.bottom), Int32(region.right))
        var options = SIMD4<UInt32>(lists == nil ? 0 : 1, UInt32(width), 0, 0)
        guard let encoder = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码图层来源") }
        dispatch(encoder, "previewLayerSource", width: region.width, height: region.height) { encoder in
            encoder.setBytes(&bounds, length: MemoryLayout<SIMD4<Int32>>.stride, index: 0)
            encoder.setBytes(&options, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 1)
            encoder.setBuffer(lists?.heads ?? output, offset: 0, index: 2)
            encoder.setBuffer(lists?.nodes ?? output, offset: 0, index: 3)
            encoder.setBuffer(output, offset: 0, index: 4)
            encoder.setTexture(color, index: 0)
            encoder.setTexture(depth, index: 1)
        }
        encoder.endEncoding()
        try Task.checkCancellation()
        commands.commit()
        commands.waitUntilCompleted()
        if commands.status == .error { throw commands.error ?? PhotoGPUError("命令缓冲失败") }
        if let lists {
            let needed = Int(lists.counter.contents().load(as: UInt32.self))
            if needed > lists.capacity { return (nil, needed) }
        }
        let values = Array(UnsafeBufferPointer(start: output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count), count: count))
        return (values, 0)
    }
}
