import Foundation
import ImageIO
import Metal
import simd
import Synchronization

/// BX-41: the photoreal tracer on the GPU. One Metal device, queue and runtime-compiled pipeline per process;
/// one primitive acceleration structure per scene object under a per-frame instance structure; the kernel in
/// PhotoGPUShader.swift traces every camera sample with the same paths, materials, lights and shadows as
/// `PhotoRayTracer`. Request building, compositing, the lens and PSD layers stay on the CPU.
final class PhotoGPU: @unchecked Sendable {
    let device: MTLDevice
    /// Shared with the preview (PhotoGPUPreview), so its kernels run after the structures this queue builds.
    let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    /// Indexed by `samplerIndex`.
    let samplers: [MTLSamplerState]
    private let placeholder: MTLBuffer
    private let textures = Mutex<[ObjectIdentifier: CachedTexture]>([:])

    private struct CachedTexture: @unchecked Sendable {
        weak var image: PhotoTextureImage?
        let texture: MTLTexture
    }

    /// Compiled on first use and kept for the process. The system shader cache keeps later launches fast.
    static let shared: PhotoGPU? = {
        do {
            return try PhotoGPU()
        } catch {
            log("GPU unavailable, photoreal frames use the CPU: \(error)")
            return nil
        }
    }()

    /// Compiles the tracer before the first photoreal frame needs it.
    static func prewarm() {
        Task.detached(priority: .utility) { _ = shared }
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw PhotoGPUError("没有Metal设备") }
        guard device.supportsRaytracing, device.argumentBuffersSupport == .tier2 else {
            throw PhotoGPUError("\(device.name)不支持Metal光线追踪")
        }
        guard let queue = device.makeCommandQueue(),
              let placeholder = device.makeBuffer(length: 256, options: .storageModeShared) else {
            throw PhotoGPUError("无法创建Metal命令队列")
        }
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        // Depth limits and missing lights are infinities. Keep IEEE behaviour for them.
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let started = ContinuousClock.now
        let library = try device.makeLibrary(source: PhotoGPUShader.source, options: options)
        guard let function = library.makeFunction(name: "photoTrace") else { throw PhotoGPUError("缺少photoTrace") }
        pipeline = try device.makeComputePipelineState(function: function)
        Self.log("compiled the tracer for \(device.name) in \(Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())) ms")
        var samplers: [MTLSamplerState] = []
        for wrapS in 0..<3 {
            for wrapT in 0..<3 {
                for filter in 0..<2 {
                    let descriptor = MTLSamplerDescriptor()
                    descriptor.sAddressMode = Self.addressModes[wrapS]
                    descriptor.tAddressMode = Self.addressModes[wrapT]
                    descriptor.minFilter = filter == 0 ? .nearest : .linear
                    descriptor.magFilter = descriptor.minFilter
                    descriptor.mipFilter = .notMipmapped
                    descriptor.normalizedCoordinates = true
                    descriptor.supportArgumentBuffers = true
                    guard let sampler = device.makeSamplerState(descriptor: descriptor) else {
                        throw PhotoGPUError("无法创建纹理采样器")
                    }
                    samplers.append(sampler)
                }
            }
        }
        self.device = device
        self.queue = queue
        self.placeholder = placeholder
        self.samplers = samplers
    }

    private static let addressModes: [MTLSamplerAddressMode] = [.clampToEdge, .mirrorRepeat, .repeat]

    /// Textures that share an image and sampler but differ in transform need separate entries.
    static func transformKey(_ transform: PhotoTextureTransform) -> String {
        transform == .identity ? "" : "-\(transform.rows.0)-\(transform.rows.1)"
    }

    static func samplerIndex(_ texture: PhotoTexture) -> Int {
        func wrap(_ mode: PhotoTexture.Wrap) -> Int {
            switch mode {
            case .clamped: 0
            case .mirrored: 1
            case .repeated: 2
            }
        }
        return wrap(texture.wrapS) * 6 + wrap(texture.wrapT) * 2 + (texture.filter == .nearest ? 0 : 1)
    }

    func texture(for image: PhotoTextureImage) throws -> MTLTexture {
        let key = ObjectIdentifier(image)
        if let cached = textures.withLock({ $0[key].flatMap { $0.image === image ? $0.texture : nil } }) { return cached }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: image.width,
                                                                  height: image.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .pixelFormatView]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw PhotoGPUError("无法创建VRM纹理") }
        let bytes = image.straightRGBABytes()
        bytes.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: image.width * 4)
        }
        textures.withLock { cache in
            cache = cache.filter { $0.value.image != nil }
            cache[key] = CachedTexture(image: image, texture: texture)
        }
        return texture
    }

    /// Drops the textures of images nobody holds any more, such as a removed avatar's, before a frame's upload:
    /// a frame without textured objects would otherwise keep them until the next new texture.
    func releaseUnusedTextures() {
        textures.withLock { cache in
            if cache.values.contains(where: { $0.image == nil }) { cache = cache.filter { $0.value.image != nil } }
        }
    }

    func makeBuffer<T>(_ values: [T]) throws -> MTLBuffer {
        guard !values.isEmpty else { return placeholder }
        let buffer = values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        guard let buffer else { throw PhotoGPUError("无法分配\(MemoryLayout<T>.stride * values.count)字节的GPU缓冲") }
        return buffer
    }

    func makeBuffer(length: Int) throws -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(16, length), options: .storageModeShared) else {
            throw PhotoGPUError("无法分配\(length)字节的GPU缓冲")
        }
        return buffer
    }

    fileprivate func makeCommandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = queue.makeCommandBuffer() else { throw PhotoGPUError("无法创建Metal命令缓冲") }
        return buffer
    }
}

struct PhotoGPUError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { "GPU写实渲染：" + message }
}

// MARK: - Routing and diagnostics

/// Where a photoreal frame renders. The shipped app always prefers the GPU.
enum PhotoRenderDevicePreference: String, Sendable {
    case automatic, cpu, gpu
}

extension PhotoGPU {
    #if BALLOONBOX_OFFSCREEN
    /// Diagnostic builds only: BBOX_PHOTO_RENDERER=cpu|gpu, or a check that compares both devices.
    static let diagnosticPreference = Mutex<PhotoRenderDevicePreference>(
        ProcessInfo.processInfo.environment["BBOX_PHOTO_RENDERER"].flatMap(PhotoRenderDevicePreference.init(rawValue:)) ?? .automatic)
    static let logsTimings = ProcessInfo.processInfo.environment["BBOX_PHOTO_GPU_LOG"] == "1"
    /// BBOX_PHOTO_GPU_HEATMAP=1 replaces each traced pixel with its path cost: red segments, green paths per sample.
    static let heatmap = ProcessInfo.processInfo.environment["BBOX_PHOTO_GPU_HEATMAP"] == "1"

    static func log(_ message: @autoclosure () -> String) {
        FileHandle.standardError.write(Data(("PhotoGPU: " + message() + "\n").utf8))
    }
    #else
    static let logsTimings = false
    static let heatmap = false
    @inline(__always) static func log(_ message: @autoclosure () -> String) {}
    #endif

    /// The GPU renders a photoreal frame, PSD layers included (BB-D29), unless it records per-ray evidence, which
    /// keeps the CPU tracer for that render.
    static func route(captureEvidence: Bool, objects: [PhotoObject]) -> PhotoGPU? {
        #if BALLOONBOX_OFFSCREEN
        if diagnosticPreference.withLock({ $0 }) == .cpu {
            if logsTimings { log("CPU: forced by the diagnostic switch") }
            return nil
        }
        #endif
        if captureEvidence {
            log("CPU: this render records per-ray evidence")
            return nil
        }
        guard let gpu = shared else { return nil }
        for object in objects {
            guard let material = object.material else { continue }
            let uvMask = material.uvDisplacement == .zero ? nil : material.toon?.uvAnimation?.mask
            for texture in [material.baseColorTexture, material.toon?.shadeTexture, material.emission?.texture,
                            material.toon?.rim?.texture, material.normalMap?.texture, material.toon?.shadingMap?.texture,
                            uvMask].compactMap({ $0 })
            where !(0..<4).contains(texture.texCoord) {
                log("CPU: texture coordinate set \(texture.texCoord) is beyond the GPU's four sets")
                return nil
            }
        }
        return gpu
    }
}

// MARK: - Records shared with the kernel

struct GPUObjectRecord {
    var positions: UInt64 = 0
    var indices: UInt64 = 0
    var normals: UInt64 = 0
    var texcoord0: UInt64 = 0
    var texcoord1: UInt64 = 0
    var texcoord2: UInt64 = 0
    var texcoord3: UInt64 = 0
    var colors: UInt64 = 0
    var faceRoles: UInt64 = 0
    var tangents: UInt64 = 0
    var surface: UInt32 = 0
    var opaqueSurface: UInt32 = 0
    var faceCount: UInt32 = 0
    var vertexCount: UInt32 = 0
}

struct GPUSurfaceRecord {
    var albedo: SIMD4<Float> = .zero
    var kind: UInt32 = 0
    var material: UInt32 = 0
    var optics: UInt32 = 0
    var owner: UInt32 = 0
    var object: UInt32 = 0
    var reversesWinding: UInt32 = 0
    var hasNormals: UInt32 = 0
    var pad: UInt32 = 0
}

struct GPUMaterialRecord {
    var baseColorFactor: SIMD4<Float> = .one
    var shade: SIMD4<Float> = .zero
    var emission: SIMD4<Float> = .zero
    var outline: SIMD4<Float> = .zero
    /// alphaCutoff, MToon shading shift, GI equalization factor, light colour attenuation.
    var params: SIMD4<Float> = .zero
    var textures = SIMD4<Int32>(repeating: -1)
    var sets: SIMD4<UInt32> = .zero
    var modes: SIMD4<UInt32> = .zero
    /// MToon rim (`PhotoMaterial.rimRadiance`): colour and Fresnel power; lift, lighting mix, MatCap UV scale and
    /// whether the MatCap joins the rim; MatCap factor; rim mask texture slot (its set is `sets.w`).
    var rim: SIMD4<Float> = .zero
    var rimParams = SIMD4<Float>(0, 0, 0.5, 0)
    var matcapFactor: SIMD4<Float> = .one
    var rimTextures = SIMD4<Int32>(repeating: -1)
    /// Normal map (`PhotoMaterial.mappedNormal`): data texture slot and coordinate set; its scale.
    /// Normal data slot, coordinate set, UV animation mode (0 static, 1 modern, 2 legacy), mask coordinate set.
    var normalTextures = SIMD4<Int32>(-1, 0, 0, 0)
    var normalMap: SIMD4<Float> = .zero
    /// MToon shading map slot, coordinate set, legacy grade (1) or shift (0), UV animation mask slot.
    var shadingTexture = SIMD4<Int32>(-1, 0, 0, -1)
    /// Shading map strength, UV displacement X, Y, rotation.
    var shadingStrengthAndUV: SIMD4<Float> = .zero

    /// The shader's `MaterialRecord` is sixteen 16-byte fields in this order; a record that has drifted from it would be
    /// read at the wrong offsets, so the frame goes to the CPU instead.
    static func checkLayout() throws {
        guard MemoryLayout<Self>.stride == 256,
              MemoryLayout<Self>.offset(of: \.params) == 64,
              MemoryLayout<Self>.offset(of: \.shadingStrengthAndUV) == 240 else {
            throw PhotoGPUError("材质记录布局与着色器不一致")
        }
    }

    /// Encodes a `PhotoMaterial` into the shared Metal `MaterialRecord` layout for photoreal and preview pipelines.
    static func make(from material: PhotoMaterial, hasTangents: Bool,
                     slot: (PhotoTexture?, Bool) throws -> Int32) rethrows -> Self {
        var record = Self()
        record.baseColorFactor = material.baseColorFactor
        var flags: UInt32 = 0
        if material.doubleSided { flags |= 1 << 0 }
        if let toon = material.toon {
            flags |= 1 << 1
            record.shade = SIMD4(toon.shadeColorFactor, toon.toony)
            if toon.writesTransparentDepth { flags |= 1 << 3 }
        }
        if material.isOutlineHull { flags |= 1 << 2 }
        if let outline = material.outline {
            flags |= 1 << 4
            record.outline = SIMD4(outline.color, outline.lightingMix)
        }
        if let queue = material.authorTransparentDepthQueue {
            flags |= 1 << 5
            record.modes.z = UInt32(bitPattern: Int32(clamping: queue))
        }
        if let emission = material.emission {
            flags |= 1 << 6
            record.emission = SIMD4(emission.factor, 0)
        }
        record.params = SIMD4(material.alphaCutoff, material.toon?.shift ?? 0,
                              material.toon?.giEqualization ?? 0.9, material.toon?.lightColorAttenuation ?? 0)
        record.textures = SIMD4(try slot(material.baseColorTexture, false), try slot(material.toon?.shadeTexture, false),
                                try slot(material.emission?.texture, false), try slot(material.toon?.matcap?.texture, false))
        record.sets = SIMD4(UInt32(material.baseColorTexture?.texCoord ?? 0),
                            UInt32(material.toon?.shadeTexture?.texCoord ?? 0),
                            UInt32(material.emission?.texture?.texCoord ?? 0), 0)
        flags |= try record.setRim(of: material) { try slot($0, false) }
        if let map = material.normalMap, hasTangents {
            record.normalTextures = SIMD4(try slot(map.texture, true), Int32(map.texture.texCoord), 0, 0)
            record.normalMap = SIMD4(map.scale, 0, 0, 0)
        }
        if let map = material.toon?.shadingMap {
            record.shadingTexture = SIMD4(try slot(map.texture, true), Int32(map.texture.texCoord),
                                          map.mode == .legacyGrade ? 1 : 0, -1)
            record.shadingStrengthAndUV.x = map.strength
        }
        if material.uvDisplacement != .zero, let animation = material.toon?.uvAnimation {
            record.normalTextures.z = animation.legacy ? 2 : 1
            if let mask = animation.mask {
                record.normalTextures.w = Int32(mask.texCoord)
                record.shadingTexture.w = try slot(mask, true)
            }
            record.shadingStrengthAndUV.y = material.uvDisplacement.x
            record.shadingStrengthAndUV.z = material.uvDisplacement.y
            record.shadingStrengthAndUV.w = material.uvDisplacement.z
        }
        record.modes.x = flags
        record.modes.y = switch material.alphaMode {
        case .opaque: 0
        case .mask: 1
        case .blend: 2
        }
        return record
    }

    /// Fills the MatCap and rim fields and returns the rim flag bit (1 << 7), or 0 without a rim.
    mutating func setRim(of material: PhotoMaterial, slot: (PhotoTexture?) throws -> Int32) rethrows -> UInt32 {
        if let matcap = material.toon?.matcap {
            matcapFactor = SIMD4(matcap.factor, 0)
            rimParams.z = matcap.uvScale
        }
        guard let rimLight = material.toon?.rim else { return 0 }
        rim = SIMD4(rimLight.color, rimLight.fresnelPower)
        rimParams = SIMD4(rimLight.lift, rimLight.lightingMix, rimParams.z, rimLight.includesMatcap ? 1 : 0)
        rimTextures.x = try slot(rimLight.texture)
        sets.w = UInt32(rimLight.texture?.texCoord ?? 0)
        return 1 << 7
    }
}

private struct GPUOpticsRecord {
    var albedo: SIMD4<Float>
    var absorption: SIMD4<Float>
    var params: SIMD4<Float>
    var extra: SIMD4<Float>
    var rolledLip: SIMD4<Float>
}

struct GPUEmitterRecord {
    var radiance: SIMD4<Float>
    var worldDirection: SIMD4<Float>
    var viewDirection: SIMD4<Float>
    var worldPosition: SIMD4<Float>
    var viewPosition: SIMD4<Float>
    var worldAxis: SIMD4<Float>
    var viewAxis: SIMD4<Float>
}

/// The shader's `TextureEntry`: texture, sampler, then the two rows (a, b, tx, 0) and (c, d, ty, 0) of the texture's
/// `KHR_texture_transform` (identity when the texture has none).
struct GPUTextureEntry {
    var texture: MTLResourceID
    var sampler: MTLResourceID
    var transformRow0 = SIMD4<Float>(1, 0, 0, 0)
    var transformRow1 = SIMD4<Float>(0, 1, 0, 0)

    init(texture: MTLResourceID, sampler: MTLResourceID, transform: PhotoTextureTransform = .identity) {
        self.texture = texture
        self.sampler = sampler
        transformRow0 = SIMD4(transform.rows.0, 0)
        transformRow1 = SIMD4(transform.rows.1, 0)
    }

    static func checkLayout() throws {
        guard MemoryLayout<Self>.stride == 48, MemoryLayout<Self>.offset(of: \.transformRow1) == 32 else {
            throw PhotoGPUError("纹理记录布局与着色器不一致")
        }
    }
}

private struct GPUFrameUniforms {
    var eye: SIMD4<Float> = .zero
    var right: SIMD4<Float> = .zero
    var up: SIMD4<Float> = .zero
    var forward: SIMD4<Float> = .zero
    var lens: SIMD4<Float> = .zero
    var center: SIMD4<Float> = .zero
    var toCamera: SIMD4<Float> = .zero
    var toScreen: SIMD4<Float> = .zero
    var keyView: SIMD4<Float> = .zero
    var keyWorld: SIMD4<Float> = .zero
    var key: SIMD4<Float> = .zero
    var fill: SIMD4<Float> = .zero
    var defaultLight: SIMD4<Float> = .zero
    var receiverRect: SIMD4<Float> = .zero
    var receiverInfo: SIMD4<Float> = .zero
    var receiverMultiplier: SIMD4<Float> = .zero
    var keyDiskAxis: SIMD4<Float> = .zero
    var offsets01: SIMD4<Float> = .zero
    var offsets23: SIMD4<Float> = .zero
    var counts: SIMD4<UInt32> = .zero
    var options: SIMD4<UInt32> = .zero
    var request: SIMD4<UInt32> = .zero
}

fileprivate struct GPUPixelRequest {
    var limits: SIMD4<Float>
    var photoDepth: Float
    var guide: Int32
    var x: UInt32
    var y: UInt32
}

private struct GPUGuide {
    var nearInput: SIMD4<Float>
    var farInput: SIMD4<Float>
    var depths: SIMD4<Float>
    var coverage: SIMD4<Float>
}

private func float4(_ value: SIMD3<Double>, _ w: Float = 0) -> SIMD4<Float> {
    SIMD4(SIMD3<Float>(value), w)
}

// MARK: - Scene geometry

/// One object's buffers and primitive acceleration structure, in world space. Immutable once built, so a frame
/// still tracing keeps its own copy while a later frame refits into a new structure.
final class PhotoGPUGeometry: @unchecked Sendable {
    fileprivate let object: PhotoObject
    fileprivate let requested: PhotoObjectMaterial?
    fileprivate let positions: MTLBuffer
    fileprivate let indices: MTLBuffer
    fileprivate let normals: MTLBuffer?
    fileprivate let texcoords: [MTLBuffer?]
    fileprivate let colors: MTLBuffer?
    fileprivate let faceRoles: MTLBuffer?
    fileprivate let tangents: MTLBuffer?
    fileprivate let structure: MTLAccelerationStructure
    fileprivate let faceCount: Int
    fileprivate let refits: Int
    fileprivate let bounds: RayBounds

    fileprivate init(object: PhotoObject, requested: PhotoObjectMaterial?, positions: MTLBuffer, indices: MTLBuffer,
                     normals: MTLBuffer?, texcoords: [MTLBuffer?], colors: MTLBuffer?, faceRoles: MTLBuffer?,
                     tangents: MTLBuffer?, structure: MTLAccelerationStructure, faceCount: Int, refits: Int, bounds: RayBounds) {
        self.object = object
        self.requested = requested
        self.positions = positions
        self.indices = indices
        self.normals = normals
        self.texcoords = texcoords
        self.colors = colors
        self.faceRoles = faceRoles
        self.tangents = tangents
        self.structure = structure
        self.faceCount = faceCount
        self.refits = refits
        self.bounds = bounds
    }

    fileprivate var resources: [MTLResource] {
        [positions, indices, structure] + [normals, colors, faceRoles, tangents].compactMap { $0 } + texcoords.compactMap { $0 }
    }
}

/// The latest objects of the active editing preview, matched by object and draw order.
final class PhotoGPUSceneCache: Sendable {
    fileprivate struct Key: Hashable {
        let id: UUID?
        let ordinal: Int
    }

    private let entries = Mutex<[Key: PhotoGPUGeometry]>([:])

    fileprivate func lookup() -> [Key: PhotoGPUGeometry] { entries.withLock { $0 } }
    fileprivate func store(_ values: [Key: PhotoGPUGeometry]) { entries.withLock { $0 = values } }
}

/// A frame's scene: an instance structure over the object geometries and the records the kernel reads.
struct PhotoGPUScene {
    let instances: MTLAccelerationStructure?
    let objects: MTLBuffer
    let surfaces: MTLBuffer
    let materials: MTLBuffer
    let optics: MTLBuffer
    let textures: MTLBuffer
    let resources: [MTLResource]
    let bounds: RayBounds?
    let instanceCount: Int
    /// Surface owner indices of the objects with an ID (0 is none), and per instance its structure, options, mask and
    /// object, for a layer source's structure over one object alone.
    var owners: [UUID: UInt32] = [:]
    var structures: [MTLAccelerationStructure] = []
    var opaque: [Bool] = []
    var masks: [UInt32] = []
    var instanceObjects: [UUID?] = []
}

extension PhotoGPU {
    /// Refit an object's structure at most this many times in a row before rebuilding it for traversal quality.
    private static let refitLimit = 24
    /// Instance masks, matching INSTANCE_* in the shader: every instance meets camera rays; opaque-shadow rays see
    /// only instances that can block them; membrane shadows also see the films and glass.
    private static let cameraMask: UInt32 = 1
    private static let opaqueShadowMask: UInt32 = 2
    private static let membraneMask: UInt32 = 4

    private struct PendingBuild {
        let descriptor: MTLPrimitiveAccelerationStructureDescriptor
        let source: MTLAccelerationStructure?
        let destination: MTLAccelerationStructure
        let scratch: Int
    }

    private struct WorldGeometry {
        var positions: [SIMD4<Float>]
        var normals: [SIMD4<Float>]?
        var tangents: [SIMD4<Float>]?
        var bounds: RayBounds
    }

    private static func world(_ object: PhotoObject, normals usesNormals: Bool, smooth: Bool) -> WorldGeometry {
        let mesh = object.mesh
        let count = mesh.positions.count
        var positions = [SIMD4<Float>](repeating: .zero, count: count)
        let chunk = 16_384
        let chunks = (count + chunk - 1) / chunk
        var lowers = [SIMD3<Float>](repeating: SIMD3(repeating: .infinity), count: chunks)
        var uppers = [SIMD3<Float>](repeating: SIMD3(repeating: -.infinity), count: chunks)
        positions.withUnsafeMutableBufferPointer { output in
            let target = UncheckedSendableBuffer(output)
            lowers.withUnsafeMutableBufferPointer { lowerBuffer in
                let lower = UncheckedSendableBuffer(lowerBuffer)
                uppers.withUnsafeMutableBufferPointer { upperBuffer in
                    let upper = UncheckedSendableBuffer(upperBuffer)
                    DispatchQueue.concurrentPerform(iterations: chunks) { block in
                        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
                        for index in (block * chunk)..<min(count, (block + 1) * chunk) {
                            let point = object.position + object.orientation.act(mesh.positions[index] * object.size)
                            target.buffer[index] = SIMD4(point, 1)
                            low = simd_min(low, point)
                            high = simd_max(high, point)
                        }
                        lower.buffer[block] = low
                        upper.buffer[block] = high
                    }
                }
            }
        }
        var bounds = RayBounds()
        for (low, high) in zip(lowers, uppers) where low.x <= high.x {
            bounds.include(RayBounds(lower: SIMD3<Double>(low), upper: SIMD3<Double>(high)))
        }
        var normals: [SIMD4<Float>]?
        if usesNormals {
            let source = mesh.normals ?? (smooth ? mesh.creaseAwareSmoothNormals() : nil)
            // The fourth lane carries the real wall's thickness, metres (BX-56); zero where it is not known.
            let walls = mesh.wallThickness.flatMap { $0.count == mesh.positions.count ? $0 : nil }
            normals = source.map { values in
                values.indices.map { SIMD4(object.orientation.act(values[$0] / object.size), walls?[$0] ?? 0) }
            }
        }
        return WorldGeometry(positions: positions, normals: normals, tangents: usesNormals ? object.worldTangents() : nil,
                             bounds: bounds)
    }

    private func primitiveDescriptor(positions: MTLBuffer, indices: MTLBuffer, faces: Int) -> MTLPrimitiveAccelerationStructureDescriptor {
        let geometry = MTLAccelerationStructureTriangleGeometryDescriptor()
        geometry.vertexBuffer = positions
        geometry.vertexStride = MemoryLayout<SIMD4<Float>>.stride
        geometry.vertexFormat = .float3
        geometry.indexBuffer = indices
        geometry.indexType = .uint32
        geometry.triangleCount = faces
        geometry.opaque = true
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = [geometry]
        descriptor.usage = .refit
        return descriptor
    }

    /// Prepares the frame's acceleration structures and records. Unchanged objects keep their structure;
    /// a moved or deformed object with the same faces refits into a new one; anything else rebuilds.
    /// The build is committed before the function returns, so later traces on the queue see it complete.
    func prepareScene(_ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial],
                                  cache: PhotoGPUSceneCache?) throws -> PhotoGPUScene {
        releaseUnusedTextures()
        let previous = cache?.lookup() ?? [:]
        var next: [PhotoGPUSceneCache.Key: PhotoGPUGeometry] = [:]
        var ordinals: [UUID?: Int] = [:]
        var geometries: [PhotoGPUGeometry] = []
        // Plain objects never need a callback from the traversal: no material, no optics, no excluded face.
        var opaque: [Bool] = []
        var masks: [UInt32] = []
        var builds: [PendingBuild] = []
        var scratchSize = 0
        var objectRecords: [GPUObjectRecord] = []
        var surfaces: [GPUSurfaceRecord] = []
        try GPUMaterialRecord.checkLayout()
        try GPUTextureEntry.checkLayout()
        var materials: [GPUMaterialRecord] = []
        var optics: [GPUOpticsRecord] = []
        var textureEntries: [GPUTextureEntry] = []
        var textureSlots: [String: Int32] = [:]
        var textureResources: [MTLResource] = []
        var owners: [UUID: UInt32] = [:]
        var bounds: RayBounds?

        func owner(_ id: UUID?) -> UInt32 {
            guard let id else { return 0 }
            if let index = owners[id] { return index }
            let index = UInt32(owners.count + 1)
            owners[id] = index
            return index
        }

        /// A data texture (a normal map) is read through a view without the sRGB decode.
        func slot(_ texture: PhotoTexture?, data: Bool = false) throws -> Int32 {
            guard let texture else { return -1 }
            let sampler = Self.samplerIndex(texture)
            let key = "\(ObjectIdentifier(texture.image).hashValue)-\(sampler)\(data ? "-data" : "")\(Self.transformKey(texture.transform))"
            if let index = textureSlots[key] { return index }
            let decoded = try self.texture(for: texture.image)
            guard let resource = data ? decoded.makeTextureView(pixelFormat: .rgba8Unorm) : decoded else {
                throw PhotoGPUError("无法创建VRM法线纹理")
            }
            let index = Int32(textureEntries.count)
            textureEntries.append(GPUTextureEntry(texture: resource.gpuResourceID, sampler: samplers[sampler].gpuResourceID,
                                                  transform: texture.transform))
            textureResources.append(resource)
            textureSlots[key] = index
            return index
        }

        func linearAlbedo(_ color: SIMD4<UInt8>) -> SIMD4<Float> {
            SIMD4(Float(PhotoLighting.linear(Double(color.x) / 255)), Float(PhotoLighting.linear(Double(color.y) / 255)),
                  Float(PhotoLighting.linear(Double(color.z) / 255)), 1)
        }

        for object in objects where (object.material != nil || object.color.w == .max) && object.mesh.indices.count >= 3 {
            try Task.checkCancellation()
            let ordinal = ordinals[object.objectID, default: 0]
            ordinals[object.objectID] = ordinal + 1
            let key = PhotoGPUSceneCache.Key(id: object.objectID, ordinal: ordinal)
            let requested = object.opticalMaterial(in: membranes)
            let resolved = requested.map { PhotoMembraneOptics($0, stretch: object.opticalStretch) }
            let crystal = resolved?.crystal
            let hRoles = requested == .preset(.roundNormalH) || crystal != nil ? object.roundNormalHRoles : nil
            let usesNormals = resolved != nil || object.material != nil
            let opaqueRoll = resolved != nil && crystal == nil && !object.opaqueFaceRanges.isEmpty
            let faces = object.mesh.indices.count / 3
            // Playback changes sampling, not the vertex buffers or acceleration structure.
            var geometryObject = object
            if (object.material?.uvDisplacement ?? .zero) != .zero { geometryObject.material?.uvDisplacement = .zero }

            let geometry: PhotoGPUGeometry
            if let saved = previous[key], saved.object == geometryObject, saved.requested == requested {
                geometry = saved
            } else if let saved = previous[key], saved.requested == requested, saved.refits < Self.refitLimit,
                      saved.object.mesh.positions.count == object.mesh.positions.count,
                      saved.object.mesh.indices == object.mesh.indices,
                      saved.object.mesh.latexFaces == object.mesh.latexFaces,
                      saved.object.mesh.reversesWinding == object.mesh.reversesWinding,
                      (saved.object.mesh.normals == nil) == (object.mesh.normals == nil),
                      saved.object.mesh.texcoords == object.mesh.texcoords,
                      saved.object.mesh.vertexColors == object.mesh.vertexColors,
                      saved.object.material == geometryObject.material, saved.object.color == object.color,
                      saved.object.opaqueFaceRanges == object.opaqueFaceRanges,
                      saved.object.roundNormalHRoles == object.roundNormalHRoles {
                // Same faces at new positions: refit a copy and keep the saved structure for frames in flight.
                let world = Self.world(object, normals: usesNormals, smooth: resolved?.isCustom == true || crystal != nil)
                let positions = try makeBuffer(world.positions)
                let normals = try world.normals.map { try makeBuffer($0) }
                let tangents = try world.tangents.map { try makeBuffer($0) }
                let descriptor = primitiveDescriptor(positions: positions, indices: saved.indices, faces: faces)
                let sizes = device.accelerationStructureSizes(descriptor: descriptor)
                guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else {
                    throw PhotoGPUError("无法分配加速结构")
                }
                builds.append(PendingBuild(descriptor: descriptor, source: saved.structure, destination: structure,
                                           scratch: max(sizes.refitScratchBufferSize, 1)))
                scratchSize += Self.aligned(max(sizes.refitScratchBufferSize, 1))
                geometry = PhotoGPUGeometry(object: geometryObject, requested: requested, positions: positions, indices: saved.indices,
                                            normals: normals, texcoords: saved.texcoords, colors: saved.colors,
                                            faceRoles: saved.faceRoles, tangents: tangents, structure: structure, faceCount: faces,
                                            refits: saved.refits + 1, bounds: world.bounds)
            } else {
                let world = Self.world(object, normals: usesNormals, smooth: resolved?.isCustom == true || crystal != nil)
                let vertexCount = UInt32(object.mesh.positions.count)
                var indices = object.mesh.indices
                indices.removeLast(indices.count - faces * 3)
                for face in 0..<faces where indices[3 * face] >= vertexCount || indices[3 * face + 1] >= vertexCount ||
                    indices[3 * face + 2] >= vertexCount {
                    // An out-of-range face is skipped by the CPU tracer. A degenerate triangle is never hit.
                    indices[3 * face] = 0
                    indices[3 * face + 1] = 0
                    indices[3 * face + 2] = 0
                }
                let positions = try makeBuffer(world.positions)
                let indexBuffer = try makeBuffer(indices)
                let normals = try world.normals.map { try makeBuffer($0) }
                let tangents = try world.tangents.map { try makeBuffer($0) }
                var texcoords: [MTLBuffer?] = [nil, nil, nil, nil]
                var colors: MTLBuffer?
                if object.material != nil {
                    for set in 0..<4 {
                        if let coords = object.mesh.texcoords[set], coords.count == object.mesh.positions.count {
                            texcoords[set] = try makeBuffer(coords)
                        }
                    }
                    if let vertexColors = object.mesh.vertexColors, vertexColors.count == object.mesh.positions.count {
                        colors = try makeBuffer(vertexColors)
                    }
                }
                var faceRoles: MTLBuffer?
                if hRoles != nil || opaqueRoll || (crystal != nil && (object.mesh.latexFaces != nil || !object.opaqueFaceRanges.isEmpty)) {
                    var roles = [UInt8](repeating: 0, count: faces)
                    for face in 0..<faces {
                        var value: UInt8 = 0
                        if crystal != nil { value = object.crystalRole(for: face).rawValue + 1 }
                        else if let hRoles, let role = RoundNormalH.role(in: hRoles, at: face) { value = role.rawValue + 1 }
                        if opaqueRoll && object.isOpaqueFace(face) { value |= 4 }
                        roles[face] = value
                    }
                    faceRoles = try makeBuffer(roles)
                }
                let descriptor = primitiveDescriptor(positions: positions, indices: indexBuffer, faces: faces)
                let sizes = device.accelerationStructureSizes(descriptor: descriptor)
                guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else {
                    throw PhotoGPUError("无法分配加速结构")
                }
                builds.append(PendingBuild(descriptor: descriptor, source: nil, destination: structure,
                                           scratch: max(sizes.buildScratchBufferSize, 1)))
                scratchSize += Self.aligned(max(sizes.buildScratchBufferSize, 1))
                geometry = PhotoGPUGeometry(object: geometryObject, requested: requested, positions: positions, indices: indexBuffer,
                                            normals: normals, texcoords: texcoords, colors: colors, faceRoles: faceRoles,
                                            tangents: tangents, structure: structure, faceCount: faces, refits: 0,
                                            bounds: world.bounds)
            }
            next[key] = geometry
            geometries.append(geometry)
            opaque.append(resolved == nil && object.material == nil)
            // Shadow rays skip instances that can never change their answer: films and glass never block an opaque
            // shadow, except a Round P roll's opaque faces, and an outline hull casts no shadow at all.
            let blocks = resolved == nil ? object.material?.isOutlineHull != true : opaqueRoll
            masks.append(Self.cameraMask | (blocks ? Self.opaqueShadowMask : 0) | (resolved != nil ? Self.membraneMask : 0))
            if geometry.bounds.lower.x <= geometry.bounds.upper.x {
                if bounds == nil { bounds = RayBounds() }
                bounds?.include(geometry.bounds)
            }

            // Surface records, as `PhotoRayScene` assigns them.
            let objectIndex = UInt32(objectRecords.count)
            let ownerIndex = owner(object.objectID)
            var surface = GPUSurfaceRecord(albedo: linearAlbedo(object.color), owner: ownerIndex, object: objectIndex,
                                           reversesWinding: object.mesh.reversesWinding ? 1 : 0,
                                           hasNormals: geometry.normals == nil ? 0 : 1)
            if let resolved {
                surface.kind = 2
                surface.optics = UInt32(optics.count)
                optics.append(GPUOpticsRecord(
                    albedo: float4(resolved.surfaceAlbedo, Float(resolved.surfaceShare)),
                    absorption: float4(resolved.absorptionPerMetre, Float(resolved.ior)),
                    params: SIMD4(Float(resolved.filmThickness ?? -1), resolved.lightLobe.map(Float.init) ?? -1,
                                  Float(resolved.roughnessAlpha), resolved.isCustom ? 1 : 0),
                    extra: SIMD4(resolved.absorbsBetweenWalls ? 1 : 0, resolved.absorptionPerMetre != .zero ? 1 : 0,
                                 Float(PhotoMembraneOptics.referenceWallThickness), crystal == nil ? 0 : (crystal?.isClearPink == true ? 2 : 1)),
                    rolledLip: float4(crystal?.roll ?? .zero, Float(object.mesh.latexFaces?.estimatedWallThickness ?? 0))))
            } else if let material = object.material {
                surface.kind = 1
                surface.material = UInt32(materials.count)
                materials.append(try GPUMaterialRecord.make(from: material, hasTangents: geometry.tangents != nil) {
                    try slot($0, data: $1)
                })
            }
            let mainSurface = UInt32(surfaces.count)
            surfaces.append(surface)
            var opaqueSurface = mainSurface
            if opaqueRoll, let resolved {
                opaqueSurface = UInt32(surfaces.count)
                surfaces.append(GPUSurfaceRecord(albedo: linearAlbedo(resolved.swatch ?? object.color), owner: ownerIndex,
                                                 object: objectIndex, reversesWinding: object.mesh.reversesWinding ? 1 : 0))
            }
            objectRecords.append(GPUObjectRecord(
                positions: geometry.positions.gpuAddress, indices: geometry.indices.gpuAddress,
                normals: geometry.normals?.gpuAddress ?? 0,
                texcoord0: geometry.texcoords[0]?.gpuAddress ?? 0, texcoord1: geometry.texcoords[1]?.gpuAddress ?? 0,
                texcoord2: geometry.texcoords[2]?.gpuAddress ?? 0, texcoord3: geometry.texcoords[3]?.gpuAddress ?? 0,
                colors: geometry.colors?.gpuAddress ?? 0, faceRoles: geometry.faceRoles?.gpuAddress ?? 0,
                tangents: geometry.tangents?.gpuAddress ?? 0, surface: mainSurface, opaqueSurface: opaqueSurface, faceCount: UInt32(faces),
                vertexCount: UInt32(object.mesh.positions.count)))
        }

        var instances: MTLAccelerationStructure?
        if !geometries.isEmpty {
            let commands = try makeCommandBuffer()
            commands.label = "BalloonBox photoreal acceleration structures"
            if !builds.isEmpty {
                guard let scratch = device.makeBuffer(length: max(scratchSize, 256), options: .storageModePrivate),
                      let encoder = commands.makeAccelerationStructureCommandEncoder() else {
                    throw PhotoGPUError("无法编码加速结构")
                }
                var offset = 0
                for build in builds {
                    if let source = build.source {
                        encoder.refit(sourceAccelerationStructure: source, descriptor: build.descriptor,
                                      destinationAccelerationStructure: build.destination,
                                      scratchBuffer: scratch, scratchBufferOffset: offset)
                    } else {
                        encoder.build(accelerationStructure: build.destination, descriptor: build.descriptor,
                                      scratchBuffer: scratch, scratchBufferOffset: offset)
                    }
                    offset += Self.aligned(build.scratch)
                }
                encoder.endEncoding()
            }
            // Identity transforms: object geometry is already in world space.
            let stride = MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride
            let descriptors = try makeBuffer(length: stride * geometries.count)
            let raw = descriptors.contents()
            for index in geometries.indices {
                var instance = MTLAccelerationStructureInstanceDescriptor()
                instance.options = opaque[index] ? .opaque : .nonOpaque
                instance.mask = masks[index]
                instance.intersectionFunctionTableOffset = 0
                instance.accelerationStructureIndex = UInt32(index)
                withUnsafeMutableBytes(of: &instance.transformationMatrix) { matrix in
                    let floats = matrix.bindMemory(to: Float.self)
                    for i in 0..<12 { floats[i] = 0 }
                    floats[0] = 1
                    floats[4] = 1
                    floats[8] = 1
                }
                raw.storeBytes(of: instance, toByteOffset: index * stride, as: MTLAccelerationStructureInstanceDescriptor.self)
            }
            let descriptor = MTLInstanceAccelerationStructureDescriptor()
            descriptor.instancedAccelerationStructures = geometries.map(\.structure)
            descriptor.instanceCount = geometries.count
            descriptor.instanceDescriptorBuffer = descriptors
            descriptor.instanceDescriptorType = .default
            let sizes = device.accelerationStructureSizes(descriptor: descriptor)
            guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
                  let scratch = device.makeBuffer(length: max(sizes.buildScratchBufferSize, 256), options: .storageModePrivate),
                  let encoder = commands.makeAccelerationStructureCommandEncoder() else {
                throw PhotoGPUError("无法编码实例加速结构")
            }
            encoder.build(accelerationStructure: structure, descriptor: descriptor, scratchBuffer: scratch, scratchBufferOffset: 0)
            encoder.endEncoding()
            commands.commit()
            instances = structure
        }
        cache?.store(next)
        return PhotoGPUScene(instances: instances, objects: try makeBuffer(objectRecords), surfaces: try makeBuffer(surfaces),
                             materials: try makeBuffer(materials), optics: try makeBuffer(optics),
                             textures: try makeBuffer(textureEntries),
                             resources: geometries.flatMap(\.resources) + textureResources,
                             bounds: bounds, instanceCount: geometries.count, owners: owners,
                             structures: geometries.map(\.structure), opaque: opaque, masks: masks,
                             instanceObjects: geometries.map(\.object.objectID))
    }

    /// An instance structure over the same instances in the same order, where only `subject`'s instances can be hit:
    /// the others have mask zero. Instance and primitive IDs stay those of the frame (`PhotoRayScene.nearest` with
    /// `subject`).
    fileprivate func subjectInstances(_ scene: PhotoGPUScene, subject: UUID) throws -> MTLAccelerationStructure {
        let stride = MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride
        let descriptors = try makeBuffer(length: stride * scene.structures.count)
        let raw = descriptors.contents()
        for index in scene.structures.indices {
            var instance = MTLAccelerationStructureInstanceDescriptor()
            instance.options = scene.opaque[index] ? .opaque : .nonOpaque
            instance.mask = scene.instanceObjects[index] == subject ? scene.masks[index] : 0
            instance.intersectionFunctionTableOffset = 0
            instance.accelerationStructureIndex = UInt32(index)
            withUnsafeMutableBytes(of: &instance.transformationMatrix) { matrix in
                let floats = matrix.bindMemory(to: Float.self)
                for i in 0..<12 { floats[i] = 0 }
                floats[0] = 1
                floats[4] = 1
                floats[8] = 1
            }
            raw.storeBytes(of: instance, toByteOffset: index * stride, as: MTLAccelerationStructureInstanceDescriptor.self)
        }
        let descriptor = MTLInstanceAccelerationStructureDescriptor()
        descriptor.instancedAccelerationStructures = scene.structures
        descriptor.instanceCount = scene.structures.count
        descriptor.instanceDescriptorBuffer = descriptors
        descriptor.instanceDescriptorType = .default
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        let commands = try makeCommandBuffer()
        commands.label = "BalloonBox layer source structure"
        guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(sizes.buildScratchBufferSize, 256), options: .storageModePrivate),
              let encoder = commands.makeAccelerationStructureCommandEncoder() else {
            throw PhotoGPUError("无法编码图层来源的加速结构")
        }
        encoder.build(accelerationStructure: structure, descriptor: descriptor, scratchBuffer: scratch, scratchBufferOffset: 0)
        encoder.endEncoding()
        commands.commit()
        return structure
    }

    private static func aligned(_ size: Int) -> Int { (size + 255) & ~255 }
}

// MARK: - Frame

extension PhotoGPU {
    private final class Completion: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        private var failure: Error?
        private var continuation: CheckedContinuation<Void, Error>?

        init(count: Int) { remaining = count }

        func attach(_ buffer: MTLCommandBuffer) {
            buffer.addCompletedHandler { [self] completed in
                let error: Error? = completed.status == .error
                    ? completed.error ?? PhotoGPUError("命令缓冲失败") : nil
                finish(error)
            }
        }

        private func finish(_ error: Error?) {
            lock.lock()
            remaining -= 1
            if failure == nil { failure = error }
            let done = remaining == 0
            let waiting = done ? continuation : nil
            if done { continuation = nil }
            let result = failure
            lock.unlock()
            if let waiting {
                if let result { waiting.resume(throwing: result) } else { waiting.resume() }
            }
        }

        func wait() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if remaining == 0 {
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

    /// Constant inputs of one traced frame.
    fileprivate struct FrameInputs {
        let scene: PhotoGPUScene
        var uniforms: GPUFrameUniforms
        let emitters: MTLBuffer
        let keyDisk: MTLBuffer
        let pattern: MTLBuffer
        let plate: MTLBuffer
    }

    private func frameInputs(scene: PhotoGPUScene, geometry: PhotoCameraGeometry, lighting: PhotoLighting.Shading?,
                             receiver: PhotoShadowReceiver?, membraneShadows: Bool, keyLightArea: PhotoKeyLightArea,
                             focus: SIMD3<Double>, quality: PhotoPreviewQuality, offsets: [SIMD2<Double>],
                             hasOcclusion: Bool, background: LinearPhotoImage) throws -> FrameInputs {
        var uniforms = GPUFrameUniforms()
        uniforms.eye = float4(geometry.eye)
        uniforms.right = float4(geometry.right)
        uniforms.up = float4(geometry.up)
        uniforms.forward = float4(geometry.forward)
        uniforms.lens = SIMD4(Float(geometry.dimensions.x), Float(geometry.dimensions.y),
                              Float(geometry.focal.x), Float(geometry.focal.y))
        uniforms.center = SIMD4(Float(geometry.center.x), Float(geometry.center.y), 0, 0)
        func matrix(_ orientation: CGImagePropertyOrientation) -> SIMD4<Float> {
            let x = orientation.orientPhotoOffset([1, 0]), y = orientation.orientPhotoOffset([0, 1])
            return SIMD4(Float(x.x), Float(x.y), Float(y.x), Float(y.y))
        }
        uniforms.toCamera = matrix(geometry.screenOrientation.inversePhotoOrientation)
        uniforms.toScreen = matrix(geometry.screenOrientation)
        uniforms.defaultLight = float4(simd_normalize(SIMD3<Double>(-0.35, 0.65, -0.68)))
        var emitters: [GPUEmitterRecord] = []
        var keyDisk: [SIMD4<Float>] = []
        var keyDiskPoints = 0
        if let lighting {
            uniforms.keyView = float4(lighting.direction, 1)
            uniforms.keyWorld = float4(lighting.worldDirection, lighting.hasKeyLight ? 1 : 0)
            uniforms.key = float4(lighting.keyRadiance)
            uniforms.fill = float4(lighting.fillRadiance)
            if lighting.hasKeyLight, let disk = PhotoKeyLightDisk(settings: keyLightArea, focus: focus, axis: lighting.worldDirection,
                                                                  cameraRight: geometry.right, quality: quality) {
                uniforms.keyDiskAxis = float4(disk.axis)
                keyDiskPoints = disk.phases.first?.count ?? 0
                keyDisk = disk.phases.flatMap { $0.map { float4($0, 1) } }
            }
            emitters = lighting.emitters.map { emitter in
                let kind: Float = switch emitter.kind {
                case .directional: 0
                case .point: 1
                case .area: 2
                }
                return GPUEmitterRecord(radiance: float4(emitter.radiance, kind),
                                        worldDirection: float4(emitter.worldDirection, emitter.castsShadows ? 1 : 0),
                                        viewDirection: float4(emitter.viewDirection, Float(emitter.radius)),
                                        worldPosition: float4(emitter.worldPosition), viewPosition: float4(emitter.viewPosition),
                                        worldAxis: float4(emitter.worldAxis), viewAxis: float4(emitter.viewAxis))
            }
        }
        if let receiver {
            uniforms.receiverRect = SIMD4(Float(receiver.lower.x), Float(receiver.lower.y), Float(receiver.upper.x), Float(receiver.upper.y))
            let multiplier = lighting?.shadowMultiplier(facing: geometry.viewPoint([0, 1, 0])) ?? .one
            uniforms.receiverInfo = SIMD4(Float(receiver.height), 1, multiplier == .one ? 1 : 0, 0)
            uniforms.receiverMultiplier = float4(multiplier)
        }
        let pattern = PhotoShadowSampling.diskPattern.map { PhotoShadowSampling.subset($0, centre: .zero, quality: quality) }
        let flatPattern = pattern.flatMap { $0.map { SIMD2<Float>($0) } }
        let padded = offsets + Array(repeating: SIMD2<Double>(0.5, 0.5), count: max(0, 4 - offsets.count))
        uniforms.offsets01 = SIMD4(Float(padded[0].x), Float(padded[0].y), Float(padded[1].x), Float(padded[1].y))
        uniforms.offsets23 = SIMD4(Float(padded[2].x), Float(padded[2].y), Float(padded[3].x), Float(padded[3].y))
        uniforms.counts = SIMD4(UInt32(emitters.count), UInt32(keyDiskPoints), UInt32(pattern.first?.count ?? 0),
                                membraneShadows ? 1 : 0)
        uniforms.options = SIMD4(UInt32(offsets.count), hasOcclusion ? 1 : 0, 1, UInt32(background.width))
        let plate = try background.withUnsafeStorage { pixels -> MTLBuffer in
            guard let buffer = device.makeBuffer(bytes: pixels.baseAddress!, length: pixels.count * 8, options: .storageModeShared) else {
                throw PhotoGPUError("无法上传照片")
            }
            return buffer
        }
        return FrameInputs(scene: scene, uniforms: uniforms, emitters: try makeBuffer(emitters), keyDisk: try makeBuffer(keyDisk),
                           pattern: try makeBuffer(flatPattern), plate: plate)
    }

    /// Threads per slice. Each takes the slice's requests in turn until none are left, so a thread that finishes a
    /// cheap pixel goes on with the next one instead of idling beside the longest path in its SIMD group. On M1 Pro
    /// 8192 already fill the GPU and 65536 cost no more; the headroom is for GPUs with more cores.
    private static let threadsPerSlice = 32_768

    /// GPU time and requests per slice, and work kept queued so the GPU never waits on a busy CPU. Each slice ends
    /// with its slowest pixels running nearly alone, about 50 ms on the iPhone portrait's full-size export: 295
    /// slices of about 100 ms took 46 s, 150 of about 250 ms (this setting) 39 s. A minimum of 131072 requests made
    /// it 35 s but the 720x960 previews 6% slower. Another process's small GPU jobs, sent every 8 ms during the
    /// export, still finished within 1 ms at the 99th percentile: other processes get the GPU during a slice.
    private static let sliceMilliseconds = 400.0
    private static let minimumSlice = 32_768
    private static let queuedMilliseconds = 1_000.0

    /// Traces `count` requests in slices of about `sliceMilliseconds` of GPU time each, measured as the frame goes.
    /// Slices run one after another: macOS stops a slice that holds the GPU too long, and such a slice is traced
    /// again in halves. Letting slices overlap (untracked outputs) got slices stopped in both exports tried, then GPU
    /// hang errors, and one export took minutes. Cancelling the task raises a flag every thread checks before it
    /// takes another request. Returns the number of slices and of retried slices.
    /// `photoTraceLayers` and its outputs for a traced range of requests (BB-D29).
    fileprivate struct TraceLayers {
        let pipeline: MTLComputePipelineState
        /// Surface owner index to captured subject, -1 for holdouts.
        let subjects: MTLBuffer
        let codes: MTLBuffer
        let entries: MTLBuffer
        let status: MTLBuffer
        /// Pool capacity, shadow owner.
        let options: SIMD4<UInt32>
    }

    /// One slice of requests on `instances` (the frame's, or a layer source's over one object).
    private func encodeSlice(_ commands: MTLCommandBuffer, _ inputs: FrameInputs, instances: MTLAccelerationStructure,
                             range: Range<Int>, requests: MTLBuffer, guides: MTLBuffer, plateWhenUntouched: Bool,
                             colors: MTLBuffer, depths: MTLBuffer, cancel: MTLBuffer, layers: TraceLayers?) throws {
        let pipeline = layers?.pipeline ?? self.pipeline
        let width = pipeline.threadExecutionWidth
        let group = MTLSize(width: width * max(1, min(4, pipeline.maxTotalThreadsPerThreadgroup / width)), height: 1, depth: 1)
        // Counts the requests the slice's threads have taken. Allocated before the encoder: Metal aborts the
        // process when an encoder is released unended, so nothing may throw while it is open.
        let work = try makeBuffer(length: 16)
        memset(work.contents(), 0, 16)
        guard let encoder = commands.makeComputeCommandEncoder() else { throw PhotoGPUError("无法编码光线追踪") }
        var uniforms = inputs.uniforms
        uniforms.options.z = plateWhenUntouched ? 1 : 0
        uniforms.request = SIMD4(UInt32(range.count), UInt32(range.lowerBound), Self.heatmap ? 1 : 0, 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setAccelerationStructure(instances, bufferIndex: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<GPUFrameUniforms>.stride, index: 1)
        encoder.setBuffer(inputs.scene.objects, offset: 0, index: 2)
        encoder.setBuffer(inputs.scene.surfaces, offset: 0, index: 3)
        encoder.setBuffer(inputs.scene.materials, offset: 0, index: 4)
        encoder.setBuffer(inputs.scene.optics, offset: 0, index: 5)
        encoder.setBuffer(inputs.emitters, offset: 0, index: 6)
        encoder.setBuffer(inputs.keyDisk, offset: 0, index: 7)
        encoder.setBuffer(inputs.pattern, offset: 0, index: 8)
        encoder.setBuffer(inputs.scene.textures, offset: 0, index: 9)
        encoder.setBuffer(requests, offset: 0, index: 10)
        encoder.setBuffer(guides, offset: 0, index: 11)
        encoder.setBuffer(inputs.plate, offset: 0, index: 12)
        encoder.setBuffer(colors, offset: 0, index: 13)
        encoder.setBuffer(depths, offset: 0, index: 14)
        encoder.setBuffer(cancel, offset: 0, index: 15)
        encoder.setBuffer(work, offset: 0, index: 16)
        if let layers {
            var options = layers.options
            encoder.setBuffer(layers.subjects, offset: 0, index: 17)
            encoder.setBuffer(layers.codes, offset: 0, index: 18)
            encoder.setBuffer(layers.entries, offset: 0, index: 19)
            encoder.setBuffer(layers.status, offset: 0, index: 20)
            encoder.setBytes(&options, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 21)
        }
        encoder.useResources(inputs.scene.resources, usage: .read)
        encoder.dispatchThreads(MTLSize(width: min(range.count, Self.threadsPerSlice), height: 1, depth: 1), threadsPerThreadgroup: group)
        encoder.endEncoding()
    }

    /// Traces requests at once, in fixed slices, for a PSD layer's sources: the writer asks for them while it writes.
    /// A slice the system stops is traced again in halves.
    fileprivate func traceNow(_ inputs: FrameInputs, instances: MTLAccelerationStructure, requests: MTLBuffer, count: Int,
                          colors: MTLBuffer, depths: MTLBuffer) throws {
        let cancel = try makeBuffer(length: 16)
        memset(cancel.contents(), 0, 16)
        var pending = Array(stride(from: 0, to: count, by: 65_536).map { $0..<min(count, $0 + 65_536) }.reversed())
        var retried = 0
        while let range = pending.popLast() {
            try Task.checkCancellation()
            let commands = try makeCommandBuffer()
            commands.label = "BalloonBox layer source trace"
            try encodeSlice(commands, inputs, instances: instances, range: range, requests: requests, guides: placeholder,
                            plateWhenUntouched: false, colors: colors, depths: depths, cancel: cancel, layers: nil)
            commands.commit()
            commands.waitUntilCompleted()
            guard commands.status == .error else { continue }
            retried += 1
            guard retried <= 64, range.count >= 64 else { throw commands.error ?? PhotoGPUError("命令缓冲失败") }
            let middle = range.lowerBound + range.count / 2
            pending.append(middle..<range.upperBound)
            pending.append(range.lowerBound..<middle)
        }
    }

    @discardableResult
    private func trace(_ inputs: FrameInputs, requests: MTLBuffer, guides: MTLBuffer, count: Int, plateWhenUntouched: Bool,
                       colors: MTLBuffer, depths: MTLBuffer, layers: TraceLayers? = nil) async throws -> (slices: Int, retried: Int) {
        guard let instances = inputs.scene.instances else { throw PhotoGPUError("空场景") }
        let cancel = try makeBuffer(length: 16)
        memset(cancel.contents(), 0, 16)

        struct Slice {
            let completion: Completion
            let buffer: MTLCommandBuffer
            let range: Range<Int>
        }
        func encode(_ range: Range<Int>) throws -> Slice {
            let commands = try makeCommandBuffer()
            commands.label = "BalloonBox photoreal trace"
            try encodeSlice(commands, inputs, instances: instances, range: range, requests: requests, guides: guides,
                            plateWhenUntouched: plateWhenUntouched, colors: colors, depths: depths, cancel: cancel, layers: layers)
            let completion = Completion(count: 1)
            completion.attach(commands)
            commands.commit()
            return Slice(completion: completion, buffer: commands, range: range)
        }

        var chunk = Self.minimumSlice
        var millisecondsPerRequest: Double?
        var next = 0
        var retries: [Range<Int>] = []
        var inFlight: [Slice] = []
        var lastEnd: CFTimeInterval = 0
        var slices = 0, retried = 0
        let flag = UncheckedSendablePointer(cancel.contents().bindMemory(to: UInt32.self, capacity: 4))
        // Giving up on any error leaves slices queued; the flag drops them, so they do not run beside the CPU frame.
        defer { flag.pointer.pointee = 1 }
        try await withTaskCancellationHandler {
            while true {
                while inFlight.count < 64 {
                    if let rate = millisecondsPerRequest {
                        let queued = Double(inFlight.reduce(0) { $0 + $1.range.count }) * rate
                        if queued >= Self.queuedMilliseconds { break }
                    } else if inFlight.count >= 4 {
                        break
                    }
                    let range: Range<Int>
                    if let retry = retries.popLast() {
                        range = retry
                    } else if next < count {
                        range = next..<min(count, next + chunk)
                        next = range.upperBound
                    } else {
                        break
                    }
                    try Task.checkCancellation()
                    inFlight.append(try encode(range))
                    slices += 1
                }
                guard !inFlight.isEmpty else { break }
                let head = inFlight.removeFirst()
                do {
                    try await head.completion.wait()
                } catch {
                    // The system stops a slice that keeps the display from the GPU. Trace it again in halves.
                    retried += 1
                    guard retried <= 64, head.range.count >= 64 else { throw error }
                    Self.log("GPU slice of \(head.range.count) requests stopped (\(error.localizedDescription)); tracing it again in halves")
                    let middle = head.range.lowerBound + head.range.count / 2
                    retries.append(middle..<head.range.upperBound)
                    retries.append(head.range.lowerBound..<middle)
                    chunk = max(256, chunk / 2)
                    millisecondsPerRequest = millisecondsPerRequest.map { $0 * 2 }
                    continue
                }
                // Charge each slice only the time after the previous one finished.
                let begin = max(head.buffer.gpuStartTime, lastEnd)
                lastEnd = max(lastEnd, head.buffer.gpuEndTime)
                let milliseconds = (head.buffer.gpuEndTime - begin) * 1000
                if milliseconds > 0.05 {
                    let rate = milliseconds / Double(head.range.count)
                    let smoothed = millisecondsPerRequest.map { 0.7 * $0 + 0.3 * rate } ?? rate
                    millisecondsPerRequest = smoothed
                    chunk = min(262_144, max(Self.minimumSlice, Int(Self.sliceMilliseconds / smoothed)))
                }
            }
        } onCancel: {
            flag.pointer.pointee = 1
        }
        try Task.checkCancellation()
        return (slices, retried)
    }

    /// The photoreal frame of `renderPhotoTransmission` without evidence or layers, traced on the GPU.
    func renderTransmission(
        _ objects: [PhotoObject], membranes: [UUID: PhotoObjectMaterial], camera: WorkspaceCamera, geometry: PhotoCameraGeometry,
        photo: FixedCameraPhoto, depthScale: Float?, width: Int, height: Int, lighting: PhotoLighting?,
        receiver: PhotoShadowReceiver?, membraneShadows: Bool, keyLightArea: PhotoKeyLightArea, captureDepth: Bool,
        intrinsics: PhotoIntrinsics?, editingQuality: PhotoPreviewQuality, sceneCache: PhotoRaySceneCache?,
        depthEdges: PhotoOcclusionSampling.EdgeFlags?, preparedBackground: LinearPhotoImage?,
        occlusionMatte: PhotoOcclusionRefinement?, layerCapture: PhotoLayerCapture? = nil
    ) async throws -> (LinearPhotoImage, PhotoTransmissionEvidence?, PhotoFrameDepth?) {
        let started = ContinuousClock.now
        let scene = try prepareScene(objects, membranes: membranes, cache: sceneCache?.gpu)
        let prepared = ContinuousClock.now
        let background = try preparedBackground ?? LinearPhotoImage(photo.color, width: width, height: height)
        let occlusion = PhotoOcclusionSampling(map: photo.depth, scale: depthScale, width: width, height: height, edges: depthEdges)
        let restrictRays = editingQuality != .standard
        let projected = restrictRays || occlusion != nil ? PhotoRayRegion.affected(by: scene.bounds, in: geometry, receiver: receiver) : nil
        let region = restrictRays ? projected : nil
        let columns = region?.columns ?? 0..<width
        let sampleRows = region?.rows ?? 0..<height
        let offsets = photoSampleOffsets(editingQuality)
        let shading = lighting.map { PhotoLighting.Shading($0, camera: geometry) }
        let inputs = try frameInputs(scene: scene, geometry: geometry, lighting: shading, receiver: receiver,
                                     membraneShadows: membraneShadows && !membranes.isEmpty, keyLightArea: keyLightArea,
                                     focus: SIMD3<Double>(camera.focus), quality: editingQuality, offsets: offsets,
                                     hasOcclusion: occlusion != nil, background: background)

        var result = background
        var virtualDepth = captureDepth ? [Float](repeating: .infinity, count: width * height) : []
        // PSD layers (BB-D29): `photoTraceLayers` records each pixel's contributions as `LayerSample.accumulate` folds them.
        var layers = layerCapture.map { _ in PhotoLayerPixels(count: width * height) }
        var layeredPlate = layerCapture == nil ? nil : background
        var layerTracing: (pipeline: MTLComputePipelineState, subjects: MTLBuffer, shadow: UInt32)?
        if let layerCapture {
            try GPULayerEntry.checkLayout()
            var table = [Int32](repeating: -1, count: scene.owners.count + 1)
            for (id, owner) in scene.owners { table[Int(owner)] = layerCapture.indices[id] ?? -1 }
            layerTracing = (try Self.layerTracer(), try makeBuffer(table), UInt32(layerCapture.shadow))
        }
        /// Layer buffers for `count` requests with room for `capacity` pooled contributions.
        func layerOutputs(_ count: Int, capacity: Int, pooled: Bool) throws -> TraceLayers? {
            guard let layerTracing else { return nil }
            let status = try makeBuffer(length: 16)
            memset(status.contents(), 0, 16)
            return TraceLayers(pipeline: layerTracing.pipeline, subjects: layerTracing.subjects,
                               codes: try makeBuffer(length: count * MemoryLayout<Int32>.stride),
                               entries: try makeBuffer(length: max(1, capacity) * MemoryLayout<GPULayerEntry>.stride),
                               status: status, options: SIMD4(UInt32(capacity), layerTracing.shadow, pooled ? 1 : 0, 0))
        }
        /// Traces with layer records, again with room for every contribution if the pool overflowed.
        func traceLayers(_ inputs: FrameInputs, requests: MTLBuffer, guides: MTLBuffer, count: Int, plateWhenUntouched: Bool,
                         colors: MTLBuffer, depths: MTLBuffer, pooled: Bool) async throws -> (stats: (slices: Int, retried: Int),
                                                                                              layers: TraceLayers?) {
            var capacity = pooled ? 2 * count + 4096 : count * 3 / 2 + 4096
            while true {
                let outputs = try layerOutputs(count, capacity: capacity, pooled: pooled)
                let stats = try await trace(inputs, requests: requests, guides: guides, count: count,
                                            plateWhenUntouched: plateWhenUntouched, colors: colors, depths: depths, layers: outputs)
                guard let outputs else { return (stats, nil) }
                let status = outputs.status.contents().bindMemory(to: UInt32.self, capacity: 4)
                if status[1] != 0 { throw PhotoGPUError("某个像素重叠的图层物体超过\(GPULayerEntry.maximumOwners)个") }
                let needed = Int(status[0])
                if needed <= capacity { return (stats, outputs) }
                Self.log("photoreal layers: \(needed) entries overflowed the pool of \(capacity), tracing again")
                capacity = needed + needed / 8 + 1024
            }
        }
        let linear: @Sendable (SIMD4<Float>) -> SIMD4<Float> = { pixel in
            SIMD4(LinearPhotoImage.toLinearSRGB(SIMD3(pixel.x, pixel.y, pixel.z)), pixel.w)
        }

        // Bands of whole rows bound the request memory of a full-size export.
        let columnCount = columns.count
        let rowsPerBand = columnCount == 0 ? max(1, sampleRows.count) : max(1, 1_048_576 / columnCount)
        let bands = stride(from: sampleRows.lowerBound, to: sampleRows.upperBound, by: rowsPerBand).map {
            $0..<min($0 + rowsPerBand, sampleRows.upperBound)
        }
        var requestTime = Duration.zero
        var waitTime = Duration.zero
        var slices = 0, retried = 0

        struct Band {
            let rows: Range<Int>
            let requests: MTLBuffer
            let colors: MTLBuffer
            let depths: MTLBuffer
            let count: Int
            let traced: Bool
        }

        func collect(_ band: Band) throws {
            try Task.checkCancellation()
            let colors = band.colors.contents().bindMemory(to: SIMD4<Float>.self, capacity: band.count)
            let depths = band.depths.contents().bindMemory(to: Float.self, capacity: band.count)
            let requests = band.requests.contents().bindMemory(to: GPUPixelRequest.self, capacity: band.count)
            let empty = !band.traced
            let hasOcclusion = occlusion != nil
            let first = band.rows.lowerBound
            let colorOutput = UncheckedSendablePointer(colors)
            let depthOutput = UncheckedSendablePointer(depths)
            let requestInput = UncheckedSendablePointer(requests)
            result.withUnsafeMutableStorage { storage in
                let pixels = UncheckedSendableBuffer(storage)
                virtualDepth.withUnsafeMutableBufferPointer { depthBuffer in
                    let visible = UncheckedSendableBuffer(depthBuffer)
                    DispatchQueue.concurrentPerform(iterations: band.rows.count) { row in
                        let y = first + row
                        for (offset, x) in columns.enumerated() {
                            let item = row * columnCount + offset
                            let index = y * width + x
                            if empty {
                                // No geometry: every sample keeps the plate, as the CPU tracer finds no hit.
                                if captureDepth {
                                    visible.buffer[index] = hasOcclusion ? requestInput.pointer[item].photoDepth : .infinity
                                }
                                continue
                            }
                            pixels.buffer[index] = LinearPhotoImage.stored(colorOutput.pointer[item])
                            if captureDepth { visible.buffer[index] = depthOutput.pointer[item] }
                        }
                    }
                }
            }
        }

        /// The band's layer records into the frame's, and the transparent plate's corrections (`plateCorrections`).
        func collectLayers(_ band: Band, _ outputs: TraceLayers) {
            guard layers != nil else { return }
            let codes = outputs.codes.contents().bindMemory(to: Int32.self, capacity: band.count)
            let pool = outputs.entries.contents().bindMemory(to: GPULayerEntry.self,
                                                             capacity: outputs.entries.length / MemoryLayout<GPULayerEntry>.stride)
            for row in 0..<band.rows.count {
                let y = band.rows.lowerBound + row
                for (offset, x) in columns.enumerated() {
                    let item = row * columnCount + offset
                    let index = y * width + x
                    let code = codes[item]
                    var covered = SIMD4<Float>.zero
                    if code >= 0 {
                        layers?.owners[index] = code
                        covered.w = 1
                    } else if code < -1 {
                        let mixture = PhotoLayerPixels.mixture(code: code, pool: pool)
                        layers?.owners[index] = PhotoLayerPixels.weighted
                        layers?.mixtures[index] = mixture
                        covered = mixture.reduce(.zero) { $0 + $1.value }
                    }
                    let plate = background[index]
                    guard plate.w < 1, covered.w < 1 else { continue }
                    let solved = (result[index] - covered) / (1 - covered.w)
                    if solved != plate { layeredPlate?[index] = solved }
                }
            }
        }

        for rows in bands {
            try Task.checkCancellation()
            let requestStart = ContinuousClock.now
            let count = rows.count * columnCount
            let requests = try makeBuffer(length: count * MemoryLayout<GPUPixelRequest>.stride)
            let guides = buildRequests(rows: rows, columns: columns, into: requests, width: width, height: height,
                                       photo: photo, depthScale: depthScale, occlusion: occlusion, projected: projected,
                                       background: background, offsets: offsets, linear: linear)
            let guideBuffer = try makeBuffer(guides)
            let colors = try makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride)
            let depths = try makeBuffer(length: count * MemoryLayout<Float>.stride)
            requestTime += ContinuousClock.now - requestStart
            let traces = scene.instances != nil && count > 0
            var bandLayers: TraceLayers?
            if traces {
                let waitStart = ContinuousClock.now
                let traced = try await traceLayers(inputs, requests: requests, guides: guideBuffer, count: count,
                                                   plateWhenUntouched: true, colors: colors, depths: depths, pooled: false)
                bandLayers = traced.layers
                slices += traced.stats.slices
                retried += traced.stats.retried
                waitTime += ContinuousClock.now - waitStart
            }
            let band = Band(rows: rows, requests: requests, colors: colors, depths: depths, count: count, traced: traces)
            try collect(band)
            if let bandLayers { collectLayers(band, bandLayers) }
        }
        let traced = ContinuousClock.now

        // BX-39: soften the occlusion where the photo's occluder is out of focus, then apply painted masks.
        // Only the changed pixels are traced again, without the photo's depth limit.
        if let refinement = occlusionMatte, refinement.isActive {
            try Task.checkCancellation()
            let projectionIntrinsics = intrinsics ?? photo.depth?.intrinsics
            var gpuMatte: PhotoOcclusionMatte??
            if let preview = PhotoGPUPreview.route(objects: objects) {
                // BX-41 stage 2: the lightweight raster and the matte on the GPU. A failure computes it on the CPU.
                let frame = try PhotoCameraGeometry(camera: camera, intrinsics: projectionIntrinsics, width: width, height: height)
                do {
                    gpuMatte = .some(try await preview.occlusionMatte(objects: objects, frame: frame, photo: photo, depthScale: depthScale,
                                                                      plate: background, occlusion: refinement))
                } catch {
                    if error is CancellationError || Task.isCancelled { throw error }
                    Self.log("occlusion matte GPU failed, using the CPU: \(error)")
                }
            }
            let occlusionMatte: PhotoOcclusionMatte?
            if let gpuMatte {
                occlusionMatte = gpuMatte
            } else {
                let surface = try projectPhotoObjects(objects, camera: camera, intrinsics: projectionIntrinsics,
                                                      width: width, height: height)
                let objectDepth = try photoOcclusionObjectDepths(objects, masks: refinement.paintedMasks, camera: camera,
                                                                 intrinsics: projectionIntrinsics, width: width, height: height)
                let photograph = PhotoOcclusionRefinement.Photograph(width: width, height: height, photo: photo,
                                                                     depthScale: depthScale, plate: background)
                occlusionMatte = refinement.matte(photograph: photograph, virtualDepth: surface.nearestVirtualDepth,
                                                  objectDepth: objectDepth)
            }
            if let matte = occlusionMatte {
                let pixels = matte.changedPixels
                var open: [Int: PhotoOcclusionMatte.Unoccluded] = [:]
                if !pixels.isEmpty, scene.instances != nil {
                    var list = [GPUPixelRequest]()
                    list.reserveCapacity(pixels.count)
                    for pixel in pixels {
                        list.append(GPUPixelRequest(limits: SIMD4(repeating: .infinity), photoDepth: .infinity, guide: -1,
                                                    x: UInt32(pixel % width), y: UInt32(pixel / width)))
                    }
                    let requests = try makeBuffer(list)
                    let colors = try makeBuffer(length: pixels.count * MemoryLayout<SIMD4<Float>>.stride)
                    let depths = try makeBuffer(length: pixels.count * MemoryLayout<Float>.stride)
                    var unlimited = inputs
                    unlimited.uniforms.options.y = 0
                    // With layers, every unoccluded sample keeps its contributions' values for the blend.
                    let traced = try await traceLayers(unlimited, requests: requests, guides: placeholder, count: pixels.count,
                                                       plateWhenUntouched: false, colors: colors, depths: depths, pooled: true)
                    try Task.checkCancellation()
                    let values = colors.contents().bindMemory(to: SIMD4<Float>.self, capacity: pixels.count)
                    let unoccludedDepth = depths.contents().bindMemory(to: Float.self, capacity: pixels.count)
                    for (index, pixel) in pixels.enumerated() {
                        open[pixel] = .init(color: values[index], depth: unoccludedDepth[index])
                    }
                    if let outputs = traced.layers {
                        let codes = outputs.codes.contents().bindMemory(to: Int32.self, capacity: pixels.count)
                        let pool = outputs.entries.contents().bindMemory(
                            to: GPULayerEntry.self, capacity: outputs.entries.length / MemoryLayout<GPULayerEntry>.stride)
                        for (index, pixel) in pixels.enumerated() where codes[index] < -1 {
                            open[pixel]?.contributions = PhotoLayerPixels.mixture(code: codes[index], pool: pool)
                        }
                    }
                }
                let plate = background
                let unoccluded = open
                let photograph = PhotoOcclusionRefinement.Photograph(width: width, height: height, photo: photo,
                                                                     depthScale: depthScale)
                matte.apply(to: &result, plate: background, layers: &layers, depth: &virtualDepth,
                            photograph: photograph) { pixel in
                    if let sample = unoccluded[pixel] { return sample }
                    // Without geometry the unoccluded sample is the plate itself.
                    let value = plate[pixel]
                    return .init(color: SIMD4(LinearPhotoImage.fromLinearSRGB(LinearPhotoImage.toLinearSRGB(
                        SIMD3(value.x, value.y, value.z))), value.w))
                }
            }
        }
        let depth = captureDepth ? try PhotoFrameDepth.composited(photo: photo, depthScale: depthScale, width: width,
                                                                   height: height, virtualDepth: virtualDepth,
                                                                   resolvedPhotoRegion: occlusion == nil ? nil : (columns, sampleRows)) : nil
        if let layerCapture, let layers, let layeredPlate {
            let registered = try depth ?? PhotoFrameDepth.composited(photo: photo, depthScale: depthScale,
                width: width, height: height, virtualDepth: virtualDepth,
                resolvedPhotoRegion: occlusion == nil ? nil : (columns, sampleRows), retainVirtualDepth: true)
            // Each object's own sources trace it alone on the frame's lights, over transparency and without the photo's
            // depth, the ground receiver or coloured membrane shadows (`trace` with `subject`: shadows of the subject
            // alone, as opaque). A zero plate row with stride zero serves every pixel.
            var sourceInputs = inputs
            sourceInputs.uniforms.receiverInfo.y = 0
            sourceInputs.uniforms.options.y = 0
            sourceInputs.uniforms.options.w = 0
            sourceInputs.uniforms.counts.w = 0
            let zero = try makeBuffer(length: max(1, width) * MemoryLayout<SIMD4<Float16>>.stride)
            memset(zero.contents(), 0, zero.length)
            let tracer = PhotoGPULayerSourceTracer(gpu: self, scene: scene, inputs: FrameInputs(
                scene: scene, uniforms: sourceInputs.uniforms, emitters: inputs.emitters, keyDisk: inputs.keyDisk,
                pattern: inputs.pattern, plate: zero))
            let bounds = try photoEditableSourceBounds(objects, membranes: membranes, in: geometry)
            // A layer whose GPU trace fails (cancellation aside) traces its sources on the CPU.
            let fallback = photoCPULayerSources(objects, membranes: membranes, camera: geometry, lighting: lighting,
                                                receiver: receiver, membraneShadows: membraneShadows, keyLightArea: keyLightArea,
                                                focus: SIMD3<Double>(camera.focus), quality: editingQuality)
            let sources = PhotoLayerSources(bounds: bounds) { subject, region, needsSource, emit in
                do {
                    try tracer.visit(subject, region, needsSource, emit)
                } catch {
                    if error is CancellationError || Task.isCancelled { throw error }
                    Self.log("CPU: the GPU layer source failed: \(error.localizedDescription)")
                    try fallback(subject, region, needsSource, emit)
                }
            }
            layerCapture.result.withLock {
                $0 = .init(pixels: layers, background: layeredPlate, depth: registered, sources: sources)
            }
        }
        if Self.logsTimings {
            func ms(_ duration: Duration) -> Int { Int((duration / .milliseconds(1)).rounded()) }
            Self.log("\(width)x\(height) \(editingQuality.rawValue) objects \(scene.instanceCount) scene \(ms(prepared - started)) ms, " +
                     "requests \(ms(requestTime)) ms, GPU wait \(ms(waitTime)) ms in \(slices) slices (\(retried) retried), " +
                     "traced at \(ms(traced - started)) ms, " +
                     "total \(ms(ContinuousClock.now - started)) ms")
        }
        return (result, nil, depth)
    }

    /// The CPU half of each request: the sample depths `PhotoOcclusionSampling` reconstructs, or a colour guide at a
    /// measured depth edge. Rows build in parallel; guides are numbered in row order afterwards.
    private func buildRequests(rows: Range<Int>, columns: Range<Int>, into buffer: MTLBuffer, width: Int, height: Int,
                               photo: FixedCameraPhoto, depthScale: Float?, occlusion: PhotoOcclusionSampling?,
                               projected: PhotoRayRegion?, background: LinearPhotoImage, offsets: [SIMD2<Double>],
                               linear: @escaping @Sendable (SIMD4<Float>) -> SIMD4<Float>) -> [GPUGuide] {
        let columnCount = columns.count
        let requests = UncheckedSendablePointer(buffer.contents().bindMemory(to: GPUPixelRequest.self,
                                                                             capacity: max(1, rows.count * columnCount)))
        var rowGuides = [[(Int, GPUGuide)]](repeating: [], count: rows.count)
        rowGuides.withUnsafeMutableBufferPointer { output in
            let guidesOut = UncheckedSendableBuffer(output)
            DispatchQueue.concurrentPerform(iterations: rows.count) { row in
                let y = rows.lowerBound + row
                var found: [(Int, GPUGuide)] = []
                for (offset, x) in columns.enumerated() {
                    let item = row * columnCount + offset
                    let photoDepth: Float
                    if let depthScale, let sample = photo.depth?.value(x: x, y: y, colorWidth: width, colorHeight: height) {
                        photoDepth = Float(Double(depthScale) * Double(sample))
                    } else {
                        photoDepth = .infinity
                    }
                    let canRefine = projected.map { $0.columns.contains(x) && $0.rows.contains(y) } ?? true
                    let flags = canRefine ? occlusion?.flags(x: x, y: y) ?? 0 : 0
                    let sampler = flags == 0 ? nil : occlusion
                    if let guide = sampler?.guide(x: x, y: y, color: background, flags: flags) {
                        let base = linear(background[y * width + x])
                        found.append((item, GPUGuide(
                            nearInput: guide.nearCoverage == 1 ? base : linear(guide.nearColor),
                            farInput: guide.farCoverage == 1 ? base : linear(guide.farColor),
                            depths: SIMD4(guide.nearDepth, guide.farDepth, guide.nearDepth, guide.farDepth),
                            coverage: SIMD4(guide.nearCoverage, guide.farCoverage, 0, 0))))
                        requests.pointer[item] = GPUPixelRequest(limits: SIMD4(repeating: photoDepth), photoDepth: photoDepth,
                                                                 guide: 0, x: UInt32(x), y: UInt32(y))
                        continue
                    }
                    var limits = SIMD4<Float>(repeating: photoDepth)
                    if let sampler {
                        let point = SIMD2(Double(x), Double(y))
                        for (k, offset) in offsets.enumerated() {
                            limits[k] = sampler.depth(at: point + offset, fallback: photoDepth)
                        }
                    }
                    requests.pointer[item] = GPUPixelRequest(limits: limits, photoDepth: photoDepth, guide: -1,
                                                             x: UInt32(x), y: UInt32(y))
                }
                guidesOut.buffer[row] = found
            }
        }
        var guides: [GPUGuide] = []
        for row in rowGuides {
            for (item, guide) in row {
                requests.pointer[item].guide = Int32(guides.count)
                guides.append(guide)
            }
        }
        return guides
    }
}

extension PhotoGPU {
    /// `photoTraceLayers`, compiled after the tracer's source into its own library on the first photoreal capture.
    private static let layerTracerState: Result<MTLComputePipelineState, Error> = {
        guard let gpu = shared else { return .failure(PhotoGPUError("没有Metal设备")) }
        do {
            let options = MTLCompileOptions()
            options.languageVersion = .version3_1
            options.mathMode = .safe
            options.mathFloatingPointFunctions = .precise
            let started = ContinuousClock.now
            let library = try gpu.device.makeLibrary(source: PhotoGPUShader.source + PhotoGPULayerShader.trace, options: options)
            guard let function = library.makeFunction(name: "photoTraceLayers") else { throw PhotoGPUError("缺少photoTraceLayers") }
            let pipeline = try gpu.device.makeComputePipelineState(function: function)
            log("compiled the layer tracer in \(Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())) ms")
            return .success(pipeline)
        } catch {
            return .failure(error)
        }
    }()

    fileprivate static func layerTracer() throws -> MTLComputePipelineState { try layerTracerState.get() }
}

/// A photoreal layer's sources (`PhotoLayerSources.visit`): the pixels the PSD writer asks for, traced on the frame's
/// scene where only the subject can be hit.
private final class PhotoGPULayerSourceTracer: @unchecked Sendable {
    private let gpu: PhotoGPU
    private let scene: PhotoGPUScene
    private let inputs: PhotoGPU.FrameInputs

    init(gpu: PhotoGPU, scene: PhotoGPUScene, inputs: PhotoGPU.FrameInputs) {
        self.gpu = gpu
        self.scene = scene
        self.inputs = inputs
    }

    func visit(_ subject: UUID, _ region: PhotoPixelBounds, _ needsSource: (Int, Int) -> Bool,
               _ emit: (Int, Int, SIMD4<Float>) -> Void) throws {
        var list: [GPUPixelRequest] = []
        for y in region.top..<region.bottom {
            try Task.checkCancellation()
            for x in region.left..<region.right where needsSource(x, y) {
                list.append(GPUPixelRequest(limits: SIMD4(repeating: .infinity), photoDepth: .infinity, guide: -1,
                                            x: UInt32(x), y: UInt32(y)))
            }
        }
        guard !list.isEmpty, scene.instanceObjects.contains(subject) else { return }
        let instances = try gpu.subjectInstances(scene, subject: subject)
        let requests = try gpu.makeBuffer(list)
        let colors = try gpu.makeBuffer(length: list.count * MemoryLayout<SIMD4<Float>>.stride)
        let depths = try gpu.makeBuffer(length: list.count * MemoryLayout<Float>.stride)
        try gpu.traceNow(inputs, instances: instances, requests: requests, count: list.count, colors: colors, depths: depths)
        let values = colors.contents().bindMemory(to: SIMD4<Float>.self, capacity: list.count)
        for (index, request) in list.enumerated() { emit(Int(request.x), Int(request.y), values[index]) }
    }
}

struct UncheckedSendablePointer<Element>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Element>
    init(_ pointer: UnsafeMutablePointer<Element>) { self.pointer = pointer }
}
