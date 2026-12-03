import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import Synchronization

/// BX-41 stage 2: the lightweight preview on the GPU. A Metal render pipeline rasterizes the same projection,
/// colours and materials as `rasterizePhotoObjects`; the preview's hard shadows trace stage 1's acceleration
/// structures (`previewShadowedSurface`); a kernel composites the photo with its depth (`compositeLinear`), and
/// the BX-39 occlusion matte, with its colour edge refinement (BB-D26), runs as kernels over the virtual layer's
/// region. The frame is read back once. PSD layers, painted masks, blended materials and a lens on unaligned
/// relative depth keep the CPU path.
final class PhotoGPUPreview: @unchecked Sendable {
    let gpu: PhotoGPU
    private let device: MTLDevice
    private let raster: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let kernels: [String: MTLComputePipelineState]
    private let geometries = Mutex<[GeometryKey: RasterGeometry]>([:])
    private let plates = Mutex<[PlateEntry]>([])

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
        let faceCount: Int

        init(mesh: PhotoMesh, positions: MTLBuffer, indices: MTLBuffer, normals: MTLBuffer?, texcoords: [MTLBuffer?],
             colors: MTLBuffer?, faceCount: Int) {
            self.mesh = mesh
            self.positions = positions
            self.indices = indices
            self.normals = normals
            self.texcoords = texcoords
            self.colors = colors
            self.faceCount = faceCount
        }

        var resources: [MTLResource] { [positions, indices] + [normals, colors].compactMap { $0 } + texcoords.compactMap { $0 } }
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
        "matteSeedOccluder", "matteSigma", "matteTableRows", "matteTableColumns", "matteBlurBox", "matteBlurFinish", "matteApply",
    ]

    private init(gpu: PhotoGPU) throws {
        self.gpu = gpu
        device = gpu.device
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let started = ContinuousClock.now
        // Stage 1's records and helpers come first; this library leaves the tracer's own library untouched.
        let library = try device.makeLibrary(source: PhotoGPUShader.source + PhotoGPUPreviewShader.source, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "BalloonBox preview raster"
        descriptor.vertexFunction = library.makeFunction(name: "previewVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "previewFragment")
        guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil else { throw PhotoGPUError("缺少预览光栅函数") }
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        descriptor.colorAttachments[1].pixelFormat = .r32Float
        descriptor.depthAttachmentPixelFormat = .depth32Float
        raster = try device.makeRenderPipelineState(descriptor: descriptor)
        let depth = MTLDepthStencilDescriptor()
        // Reversed depth NEAR / z: nearer is larger. Like the CPU, an exact tie keeps the earlier surface.
        depth.depthCompareFunction = .greater
        depth.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: depth) else { throw PhotoGPUError("无法创建深度测试") }
        depthState = state
        var kernels: [String: MTLComputePipelineState] = [:]
        for name in Self.kernelNames {
            guard let function = library.makeFunction(name: name) else { throw PhotoGPUError("缺少\(name)") }
            kernels[name] = try device.makeComputePipelineState(function: function)
        }
        self.kernels = kernels
        PhotoGPU.log("compiled the preview for \(device.name) in \(Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())) ms")
    }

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
    private static let compileFinished = Atomic<Bool>(false)

    /// The compiled preview. While it compiles in the background, frames keep the CPU path.
    static var ready: PhotoGPUPreview? {
        if compileFinished.load(ordering: .acquiring) { return instance }
        prewarm()
        return nil
    }

    static func prewarm() {
        guard compileStarted.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged else { return }
        Task.detached(priority: .userInitiated) {
            _ = instance
            compileFinished.store(true, ordering: .releasing)
        }
    }

    /// The GPU renders a lightweight preview unless it captures PSD layers, paints masks, blends materials or
    /// needs the projected surface for a lens on unaligned relative depth.
    static func route(objects: [PhotoObject], occlusion: PhotoOcclusionRefinement, capturesLayers: Bool,
                      needsSurface: Bool) -> PhotoGPUPreview? {
        #if BALLOONBOX_OFFSCREEN
        let preference = PhotoGPU.diagnosticPreference.withLock { $0 }
        if preference == .cpu { return nil }
        #endif
        if capturesLayers { PhotoGPU.log("preview CPU: PSD layers"); return nil }
        if needsSurface { PhotoGPU.log("preview CPU: lens on unaligned depth"); return nil }
        if !occlusion.paintedMasks.isEmpty { PhotoGPU.log("preview CPU: painted occlusion masks"); return nil }
        for object in objects {
            guard let material = object.material else { continue }
            if material.alphaMode == .blend || material.toon?.writesTransparentDepth == true {
                PhotoGPU.log("preview CPU: blended or depth-writing transparent material")
                return nil
            }
            for texture in [material.baseColorTexture, material.toon?.shadeTexture, material.emission?.texture].compactMap({ $0 })
            where !(0..<4).contains(texture.texCoord) {
                PhotoGPU.log("preview CPU: texture coordinate set \(texture.texCoord)")
                return nil
            }
        }
        #if BALLOONBOX_OFFSCREEN
        if preference == .gpu { return instance }
        #endif
        return ready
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

private struct MatteUniforms {
    var region: SIMD4<Int32> = .zero
    var size: SIMD4<UInt32> = .zero
    var depth: SIMD4<Float> = .zero
    var model: SIMD4<Float> = .zero
    var proximity: SIMD4<Float> = .zero
    var guide: SIMD4<Int32> = .zero
    var blocks: SIMD4<Int32> = .zero
    var jump: SIMD4<Int32> = .zero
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

    private func commit(_ commands: MTLCommandBuffer) async throws {
        let completion = Completion()
        completion.attach(commands)
        commands.commit()
        try await completion.wait()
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
        if let saved = previous[key], saved.mesh == mesh { return saved }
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
        return RasterGeometry(mesh: mesh, positions: positions, indices: indices, normals: normals, texcoords: texcoords,
                              colors: colors, faceCount: faces)
    }

    /// The lightweight preview frame: the composited colour and, when requested, its visible depth.
    func render(_ request: Request) async throws -> (LinearPhotoImage, PhotoFrameDepth?) {
        let started = ContinuousClock.now
        let frame = request.frame
        let width = Int(frame.dimensions.x), height = Int(frame.dimensions.y)
        let objects = photoObjectsWithOutlines(request.objects, frame: frame)
        let shading = request.lighting.map { PhotoLighting.Shading($0, camera: frame) }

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
        struct Draw {
            var record: PreviewDrawRecord
            let geometry: RasterGeometry
        }
        let previous = geometries.withLock { $0 }
        var next: [GeometryKey: RasterGeometry] = [:]
        var ordinals: [UUID?: Int] = [:]
        var draws: [Draw] = []
        var materials: [GPUMaterialRecord] = []
        var objectRecords: [GPUObjectRecord] = []
        var textureEntries: [GPUTextureEntry] = []
        var textureSlots: [String: Int32] = [:]
        var textureResources: [MTLResource] = []
        func slot(_ texture: PhotoTexture?) throws -> Int32 {
            guard let texture else { return -1 }
            let sampler = PhotoGPU.samplerIndex(texture)
            let key = "\(ObjectIdentifier(texture.image).hashValue)-\(sampler)"
            if let index = textureSlots[key] { return index }
            let resource = try gpu.texture(for: texture.image)
            let index = Int32(textureEntries.count)
            textureEntries.append(GPUTextureEntry(texture: resource.gpuResourceID, sampler: gpu.samplers[sampler].gpuResourceID))
            textureResources.append(resource)
            textureSlots[key] = index
            return index
        }
        for object in objects where object.mesh.indices.count >= 3 && (object.material != nil || object.color.w == .max) {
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
                colors: geometry.colors?.gpuAddress ?? 0, faceRoles: 0, surface: 0, opaqueSurface: 0,
                faceCount: UInt32(geometry.faceCount), vertexCount: UInt32(object.mesh.positions.count)))
            draws.append(Draw(record: record, geometry: geometry))
        }
        geometries.withLock { $0 = next }
        let materialBuffer = try gpu.makeBuffer(materials)
        let objectBuffer = try gpu.makeBuffer(objectRecords)
        let textureBuffer = try gpu.makeBuffer(textureEntries)
        let prepared = ContinuousClock.now

        // Raster targets.
        func target(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = usage
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw PhotoGPUError("无法分配\(width)×\(height)的预览画面") }
            return texture
        }
        let colorTarget = try target(.rgba16Float, [.renderTarget, .shaderRead, .shaderWrite])
        let depthTarget = try target(.r32Float, [.renderTarget, .shaderRead])
        let zBuffer = try target(.depth32Float, [.renderTarget])

        guard let commands = gpu.queue.makeCommandBuffer() else { throw PhotoGPUError("无法创建Metal命令缓冲") }
        commands.label = "BalloonBox preview"
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colorTarget
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[1].texture = depthTarget
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].clearColor = MTLClearColor(red: .infinity, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[1].storeAction = .store
        pass.depthAttachment.texture = zBuffer
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw PhotoGPUError("无法编码预览光栅") }
        encoder.setRenderPipelineState(raster)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        encoder.useResources(textureResources, usage: .read, stages: .fragment)
        encoder.useResources(draws.flatMap(\.geometry.resources), usage: .read, stages: .fragment)
        encoder.setVertexBuffer(emitterBuffer, offset: 0, index: 5)
        encoder.setVertexBuffer(materialBuffer, offset: 0, index: 6)
        encoder.setFragmentBuffer(materialBuffer, offset: 0, index: 3)
        encoder.setFragmentBuffer(textureBuffer, offset: 0, index: 4)
        encoder.setFragmentBuffer(emitterBuffer, offset: 0, index: 5)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PreviewFrameUniforms>.stride, index: 0)
        for (index, draw) in draws.enumerated() {
            var record = draw.record
            encoder.setVertexBytes(&record, length: MemoryLayout<PreviewDrawRecord>.stride, index: 1)
            encoder.setFragmentBytes(&record, length: MemoryLayout<PreviewDrawRecord>.stride, index: 1)
            encoder.setVertexBuffer(draw.geometry.positions, offset: 0, index: 2)
            encoder.setVertexBuffer(draw.geometry.indices, offset: 0, index: 3)
            encoder.setVertexBuffer(draw.geometry.normals ?? draw.geometry.positions, offset: 0, index: 4)
            encoder.setFragmentBuffer(objectBuffer, offset: index * MemoryLayout<GPUObjectRecord>.stride, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.geometry.faceCount * 3)
        }
        encoder.endEncoding()

        // Hard shadows of the shadow-casting lights, from the same scene as the photoreal tracer.
        if request.shadows, let shading, shading.hasKeyLight || shading.emitters.contains(where: \.castsShadows) {
            let scene = try gpu.prepareScene(request.objects, membranes: [:], cache: request.sceneCache?.gpu)
            if let instances = scene.instances {
                let step = 3
                var grid = SIMD4<UInt32>(UInt32((width - 1) / step + 2), UInt32((height - 1) / step + 2), UInt32(step), 0)
                let nodes = try gpu.makeBuffer(length: Int(grid.x * grid.y) * MemoryLayout<SIMD4<Float>>.stride)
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
        let output = try gpu.makeBuffer(length: count * 8)
        let recordsVisible = request.recordsDepth && aligned
        let visibleDepth = try gpu.makeBuffer(length: recordsVisible ? count * 4 : 16)
        let virtualDepth = try gpu.makeBuffer(length: count * 4)
        let bounds = try gpu.makeBuffer([Int32(height), Int32(width), 0, 0])
        var composite = CompositeUniforms(size: SIMD4(UInt32(width), UInt32(height), UInt32(map?.width ?? 1), UInt32(map?.height ?? 1)),
                                          scale: SIMD4(request.depthScale ?? 0, aligned ? 1 : 0, recordsVisible ? 1 : 0, 0))
        guard let compute = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码预览合成") }
        dispatch(compute, "previewComposite", width: width, height: height) { encoder in
            encoder.setBytes(&composite, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
            encoder.setBuffer(plate, offset: 0, index: 1)
            encoder.setBuffer(mapBuffer, offset: 0, index: 2)
            encoder.setBuffer(output, offset: 0, index: 3)
            encoder.setBuffer(visibleDepth, offset: 0, index: 4)
            encoder.setBuffer(virtualDepth, offset: 0, index: 5)
            encoder.setBuffer(bounds, offset: 0, index: 6)
            encoder.setTexture(colorTarget, index: 0)
            encoder.setTexture(depthTarget, index: 1)
        }
        compute.endEncoding()
        try Task.checkCancellation()
        try await commit(commands)
        let composited = ContinuousClock.now

        // BX-39: the occlusion matte over the virtual layer's region.
        var matteRegion: PhotoPixelBounds?
        let occlusion = request.occlusion
        let guide = occlusion.edgeGuide(photo: request.photo, depthScale: request.depthScale, width: width, height: height)
        if aligned, let scale = request.depthScale, let map, occlusion.softensDepthEdges || guide != nil {
            let values = bounds.contents().bindMemory(to: Int32.self, capacity: 4)
            let covered = PhotoPixelBounds(top: Int(values[0]), left: Int(values[1]), bottom: Int(values[2]), right: Int(values[3]))
            if !covered.isEmpty {
                try Task.checkCancellation()
                let (reach, cap) = occlusion.extent(width: width, height: height, guide: guide)
                let region = PhotoPixelBounds(top: covered.top - reach, left: covered.left - reach,
                                              bottom: covered.bottom + reach, right: covered.right + reach)
                    .intersection(PhotoPixelBounds(top: 0, left: 0, bottom: height, right: width))
                matteRegion = region
                try await applyMatte(region: region, reach: reach, cap: cap, guide: guide, occlusion: occlusion, map: map, scale: scale,
                                     width: width, height: height, plate: plate, mapBuffer: mapBuffer, composite: composite,
                                     output: output, virtualDepth: virtualDepth, color: colorTarget, depth: depthTarget)
            }
        }
        let matted = ContinuousClock.now

        try Task.checkCancellation()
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
            PhotoGPU.log("preview \(width)x\(height) draws \(draws.count) prepare \(ms(prepared - started)) ms, " +
                         "raster+composite \(ms(composited - prepared)) ms, matte \(ms(matted - composited)) ms" +
                         (matteRegion.map { " (\($0.width)x\($0.height))" } ?? "") +
                         ", total \(ms(ContinuousClock.now - started)) ms")
        }
        return (image, depth)
    }

    // swiftlint:disable:next function_parameter_count
    private func applyMatte(region: PhotoPixelBounds, reach: Int, cap: Float, guide: PhotoOcclusionEdgeGuide?,
                            occlusion: PhotoOcclusionRefinement, map: ScreenDepth, scale: Float, width: Int, height: Int,
                            plate: MTLBuffer, mapBuffer: MTLBuffer, composite: CompositeUniforms, output: MTLBuffer,
                            virtualDepth: MTLBuffer, color: MTLTexture, depth: MTLTexture) async throws {
        let (rw, rh) = (region.width, region.height)
        let count = rw * rh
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
        func buffer(_ bytes: Int) throws -> MTLBuffer {
            guard let buffer = device.makeBuffer(length: max(16, bytes), options: .storageModePrivate) else {
                throw PhotoGPUError("无法分配\(bytes)字节的GPU缓冲")
            }
            return buffer
        }
        var sites = [try buffer(count * 4), try buffer(count * 4)]
        let hard = try buffer(count * 4), mapDepth = try buffer(count * 4)

        guard let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw PhotoGPUError("无法编码遮挡蒙版")
        }
        commands.label = "BalloonBox occlusion matte"
        func setUniforms(_ encoder: MTLComputeCommandEncoder) {
            encoder.setBytes(&uniforms, length: MemoryLayout<MatteUniforms>.stride, index: 0)
        }
        /// Nearest sites within the reach by jump flooding, starting from the seeds in `sites[0]`.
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

        var edge = hard
        if guide != nil, blockCount > 0 {
            let lanes = PhotoOcclusionEdgeGuide.channelCount
            let bw = Int(uniforms.blocks.w - uniforms.blocks.y), bh = Int(uniforms.blocks.z - uniforms.blocks.x)
            let channels = try buffer(lanes * blockCount * 4), scratch = try buffer(lanes * blockCount * 4)
            let coefficients = try buffer(4 * blockCount * 4)
            dispatch(encoder, "matteGuideBlocks", width: bw, height: bh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(plate, offset: 0, index: 1)
                encoder.setBuffer(hard, offset: 0, index: 2)
                encoder.setBuffer(channels, offset: 0, index: 3)
            }
            func box(_ data: MTLBuffer, lanes: Int) {
                var laneCount = UInt32(lanes)
                for pass in 0..<2 {
                    uniforms.jump = SIMD4(Int32(pass), 0, 0, 0)
                    dispatch(encoder, "matteBlockBox", width: bw, height: bh, depth: lanes) { encoder in
                        setUniforms(encoder)
                        encoder.setBuffer(pass == 0 ? data : scratch, offset: 0, index: 1)
                        encoder.setBuffer(pass == 0 ? scratch : data, offset: 0, index: 2)
                        encoder.setBytes(&laneCount, length: 4, index: 3)
                    }
                }
            }
            box(channels, lanes: lanes)
            var epsilon = PhotoOcclusionEdgeGuide.epsilon
            dispatch(encoder, "matteGuideCoefficients", width: bw, height: bh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(channels, offset: 0, index: 1)
                encoder.setBuffer(coefficients, offset: 0, index: 2)
                encoder.setBytes(&epsilon, length: 4, index: 3)
            }
            box(coefficients, lanes: 4)
            let filtered = try buffer(count * 4), refined = try buffer(count * 4)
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

        var soft = edge
        if occlusion.model != nil {
            dispatch(encoder, "matteSeedOccluder", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(hard, offset: 0, index: 1)
                encoder.setBuffer(sites[0], offset: 0, index: 2)
            }
            flood()
            let sigma = try buffer(count * 4)
            dispatch(encoder, "matteSigma", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(sites[0], offset: 0, index: 1)
                encoder.setBuffer(mapDepth, offset: 0, index: 2)
                encoder.setBuffer(sigma, offset: 0, index: 3)
            }
            let table = try buffer((rw + 1) * (rh + 1) * 8)
            let once = try buffer(count * 4), twice = try buffer(count * 4), blurred = try buffer(count * 4)
            func boxBlur(_ input: MTLBuffer, into result: MTLBuffer) {
                dispatch(encoder, "matteTableRows", width: rh + 1) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(input, offset: 0, index: 1)
                    encoder.setBuffer(table, offset: 0, index: 2)
                }
                dispatch(encoder, "matteTableColumns", width: rw + 1) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(table, offset: 0, index: 1)
                }
                dispatch(encoder, "matteBlurBox", width: rw, height: rh) { encoder in
                    setUniforms(encoder)
                    encoder.setBuffer(input, offset: 0, index: 1)
                    encoder.setBuffer(table, offset: 0, index: 2)
                    encoder.setBuffer(sigma, offset: 0, index: 3)
                    encoder.setBuffer(result, offset: 0, index: 4)
                }
            }
            boxBlur(edge, into: once)
            boxBlur(once, into: twice)
            dispatch(encoder, "matteBlurFinish", width: rw, height: rh) { encoder in
                setUniforms(encoder)
                encoder.setBuffer(edge, offset: 0, index: 1)
                encoder.setBuffer(twice, offset: 0, index: 2)
                encoder.setBuffer(sigma, offset: 0, index: 3)
                encoder.setBuffer(blurred, offset: 0, index: 4)
            }
            soft = blurred
        }
        dispatch(encoder, "matteApply", width: rw, height: rh) { encoder in
            setUniforms(encoder)
            encoder.setBuffer(plate, offset: 0, index: 1)
            encoder.setBuffer(output, offset: 0, index: 2)
            encoder.setBuffer(virtualDepth, offset: 0, index: 3)
            encoder.setBuffer(hard, offset: 0, index: 4)
            encoder.setBuffer(soft, offset: 0, index: 5)
            encoder.setTexture(color, index: 0)
            encoder.setTexture(depth, index: 1)
        }
        encoder.endEncoding()
        try await commit(commands)
    }
}
