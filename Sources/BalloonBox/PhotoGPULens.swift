import Foundation
import Metal
import Synchronization

/// BX-41 stage 3: the photographic lens on the GPU (BB-D27). The CPU still resolves each pixel's signed blur radius
/// (double precision, as before) and builds the same pupil kernels; the GPU applies them. `CameraLensRender.scatter`
/// becomes an exact gather, which needs no atomics and sums in a fixed order; `approximateBokeh` keeps its two
/// separable spreads. Each kernel is a single-precision copy of the CPU routine, so the blur, the near and far
/// layers, the sharp backdrop and every advanced pupil control match the CPU.
final class CameraLensGPU: @unchecked Sendable {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let kernels: [String: MTLComputePipelineState]
    private static let kernelNames = ["lensBoost", "lensPackKeys", "lensRuns", "lensGather", "lensRowSpread",
                                      "lensColumnSpread"]

    private init(gpu: PhotoGPU) throws {
        device = gpu.device
        // A queue of its own: a lens frame's command buffer cannot be stopped once committed (about a second at full
        // size), and on the tracer's queue a cancelled one held back the next drag frame's raster until it ended.
        // The lens shares no resources with the raster or the tracer.
        guard let queue = device.makeCommandQueue() else { throw PhotoGPUError("无法创建镜头命令队列") }
        queue.label = "BalloonBox lens"
        self.queue = queue
        let options = MTLCompileOptions()
        options.languageVersion = .version3_1
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        let started = ContinuousClock.now
        let library = try device.makeLibrary(source: PhotoGPULensShader.source, options: options)
        var kernels: [String: MTLComputePipelineState] = [:]
        for name in Self.kernelNames {
            guard let function = library.makeFunction(name: name) else { throw PhotoGPUError("缺少\(name)") }
            kernels[name] = try device.makeComputePipelineState(function: function)
        }
        // The gather's tiles assume 32-wide simdgroups and 256 threads per threadgroup.
        guard let gather = kernels["lensGather"], gather.threadExecutionWidth == 32,
              gather.maxTotalThreadsPerThreadgroup >= 256 else {
            throw PhotoGPUError("镜头聚集需要32宽的SIMD组")
        }
        self.kernels = kernels
        PhotoGPU.log("compiled the lens for \(device.name) in \(Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())) ms")
    }

    private static let instance: CameraLensGPU? = {
        guard let gpu = PhotoGPU.shared else { return nil }
        do {
            return try CameraLensGPU(gpu: gpu)
        } catch {
            PhotoGPU.log("GPU lens unavailable, the lens uses the CPU: \(error)")
            return nil
        }
    }()

    private static let compileStarted = Atomic<Bool>(false)

    /// Starts compiling before the first lens frame needs it.
    static func prewarm() {
        guard compileStarted.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged else { return }
        Task.detached(priority: .utility) { _ = instance }
    }

    /// The GPU blurs every lens frame; a frame that arrives while the library compiles waits for it.
    static func route() -> CameraLensGPU? {
        #if BALLOONBOX_OFFSCREEN
        if PhotoGPU.diagnosticPreference.withLock({ $0 }) == .cpu { return nil }
        #endif
        return instance
    }

    private struct Frame {
        var size: SIMD4<UInt32> = .zero
        var params: SIMD4<Float> = .zero
    }

    private func buffer<T>(_ values: [T]) throws -> MTLBuffer {
        let buffer = values.withUnsafeBytes { bytes in
            bytes.count == 0 ? device.makeBuffer(length: 16, options: .storageModeShared)
                : device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }
        guard let buffer else { throw PhotoGPUError("无法分配镜头缓冲") }
        return buffer
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, _ name: String, width: Int, height: Int = 1,
                          _ arguments: (MTLComputeCommandEncoder) -> Void) {
        guard width > 0, height > 0, let pipeline = kernels[name] else { return }
        encoder.setComputePipelineState(pipeline)
        arguments(encoder)
        let w = pipeline.threadExecutionWidth
        let group = height == 1 ? MTLSize(width: min(pipeline.maxTotalThreadsPerThreadgroup, w * 4), height: 1, depth: 1)
            : MTLSize(width: w, height: max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / w)), depth: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: group)
    }

    /// The lens blur of premultiplied scene-linear `source`, as `CameraLensRender.scatter` or, for the balanced
    /// tier (`simplified`), `CameraLensRender.approximateBokeh`.
    func blur(_ source: [SIMD4<Float>], radii: [Int8], halo: Int, width: Int, height: Int, lens: CameraLensSettings,
              simplified: Bool) throws -> [SIMD4<Float>] {
        let count = width * height
        guard halo > 0, count > 0, source.count == count, radii.count == count else { return source }
        let started = ContinuousClock.now
        // A round pupil without swirl; the blade angle does not turn a circle.
        let separable = simplified && lens.bladeCount < 3 && lens.swirlRadians == 0
        var frame = Frame()
        frame.params = SIMD4(Float(lens.highlightBoost), 1e-5, 0, 0)
        let sourceBuffer = try buffer(source)
        let radiiBuffer = try buffer(radii)
        guard let output = device.makeBuffer(length: count * 16, options: .storageModeShared) else {
            throw PhotoGPUError("无法分配镜头画面")
        }
        // Raised when the task is cancelled while the GPU runs: the gather skips the tiles it has not started.
        guard let cancel = device.makeBuffer(length: 16, options: .storageModeShared) else {
            throw PhotoGPUError("无法分配镜头取消标志")
        }
        memset(cancel.contents(), 0, 16)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw PhotoGPUError("无法编码镜头")
        }
        // Metal aborts the process when an encoder is released without being ended: end it on every early exit,
        // a cancellation or a failed allocation while encoding, so those still reach the caller as errors.
        var encoding = true
        defer { if encoding { encoder.endEncoding() } }
        commands.label = "BalloonBox lens"
        // The gather's copy of the source, highlight gain applied, in half precision.
        guard let boosted = device.makeBuffer(length: count * 8, options: .storageModePrivate) else {
            throw PhotoGPUError("无法分配镜头高光")
        }
        frame.size = SIMD4(UInt32(width), UInt32(height), UInt32(halo), 0)
        dispatch(encoder, "lensBoost", width: count) { encoder in
            encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
            encoder.setBuffer(sourceBuffer, offset: 0, index: 1)
            encoder.setBuffer(boosted, offset: 0, index: 2)
        }
        var retained: [MTLBuffer] = []
        var kernelTime = Duration.zero
        if separable {
            let plan = CameraLensRender.approximatePlan(halo: halo, width: width, height: height, lens: lens)
            frame.size = SIMD4(UInt32(width), UInt32(height), UInt32(plan.boxHalo), 0)
            let pupils = try buffer(plan.pupils), horizontal = try buffer(plan.horizontalField)
            let vertical = try buffer(plan.verticalField), profiles = try buffer(plan.profiles)
            guard let near = device.makeBuffer(length: count * 32, options: .storageModePrivate),
                  let far = device.makeBuffer(length: count * 32, options: .storageModePrivate) else {
                throw PhotoGPUError("无法分配镜头散景")
            }
            retained = [pupils, horizontal, vertical, profiles, near, far]
            dispatch(encoder, "lensRowSpread", width: width, height: height) { encoder in
                encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
                encoder.setBuffer(boosted, offset: 0, index: 1)
                encoder.setBuffer(radiiBuffer, offset: 0, index: 2)
                encoder.setBuffer(pupils, offset: 0, index: 3)
                encoder.setBuffer(horizontal, offset: 0, index: 4)
                encoder.setBuffer(vertical, offset: 0, index: 5)
                encoder.setBuffer(profiles, offset: 0, index: 6)
                encoder.setBuffer(near, offset: 0, index: 7)
                encoder.setBuffer(far, offset: 0, index: 8)
            }
            dispatch(encoder, "lensColumnSpread", width: width, height: height) { encoder in
                encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
                encoder.setBuffer(sourceBuffer, offset: 0, index: 1)
                encoder.setBuffer(radiiBuffer, offset: 0, index: 2)
                encoder.setBuffer(profiles, offset: 0, index: 3)
                encoder.setBuffer(near, offset: 0, index: 4)
                encoder.setBuffer(far, offset: 0, index: 5)
                encoder.setBuffer(output, offset: 0, index: 6)
            }
        } else {
            // The balanced tier scatters bladed or swirled pupils with banded rows once they are wide.
            let preview = simplified && halo * 2 + 1 > CameraLensRender.previewBandLimit
            let building = ContinuousClock.now
            let pupilKernels = CameraLensRender.gatherKernels(radii: radii, width: width, height: height, lens: lens,
                                                              preview: preview)
            kernelTime = ContinuousClock.now - building
            try Task.checkCancellation()
            frame.size = SIMD4(UInt32(width), UInt32(height), UInt32(halo), preview ? 1 : 0)
            let keys = try buffer(pupilKernels.index), rows = try buffer(pupilKernels.rows)
            let steps = try buffer(pupilKernels.steps), cursor = try buffer(pupilKernels.cursor)
            let fieldX = try buffer(pupilKernels.fieldX), fieldY = try buffer(pupilKernels.fieldY)
            guard let packed = device.makeBuffer(length: count * 4, options: .storageModePrivate),
                  let runEnd = device.makeBuffer(length: count * 2, options: .storageModePrivate) else {
                throw PhotoGPUError("无法分配镜头范围")
            }
            retained = [keys, rows, steps, cursor, fieldX, fieldY, packed, runEnd]
            dispatch(encoder, "lensPackKeys", width: width, height: height) { encoder in
                encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
                encoder.setBuffer(radiiBuffer, offset: 0, index: 1)
                encoder.setBuffer(keys, offset: 0, index: 2)
                encoder.setBuffer(fieldX, offset: 0, index: 3)
                encoder.setBuffer(fieldY, offset: 0, index: 4)
                encoder.setBuffer(packed, offset: 0, index: 5)
            }
            dispatch(encoder, "lensRuns", width: height) { encoder in
                encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
                encoder.setBuffer(packed, offset: 0, index: 1)
                encoder.setBuffer(runEnd, offset: 0, index: 2)
            }
            // One 32 × 8 threadgroup per tile: a simdgroup is one output row (see the shader).
            guard let gather = kernels["lensGather"] else { throw PhotoGPUError("缺少lensGather") }
            encoder.setComputePipelineState(gather)
            encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
            encoder.setBuffer(sourceBuffer, offset: 0, index: 1)
            encoder.setBuffer(boosted, offset: 0, index: 2)
            encoder.setBuffer(radiiBuffer, offset: 0, index: 3)
            encoder.setBuffer(packed, offset: 0, index: 4)
            encoder.setBuffer(runEnd, offset: 0, index: 5)
            encoder.setBuffer(rows, offset: 0, index: 6)
            encoder.setBuffer(steps, offset: 0, index: 7)
            encoder.setBuffer(cursor, offset: 0, index: 8)
            encoder.setBuffer(output, offset: 0, index: 9)
            encoder.setBuffer(cancel, offset: 0, index: 10)
            encoder.dispatchThreadgroups(MTLSize(width: (width + 31) / 32, height: (height + 7) / 8, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
        }
        encoder.endEncoding()
        encoding = false
        let encoded = ContinuousClock.now
        try Task.checkCancellation()
        let done = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in done.signal() }
        commands.commit()
        // A committed command buffer cannot be withdrawn, and a full-size frame runs for a few hundred milliseconds.
        // The wait is synchronous, so it looks for cancellation itself and raises the kernels' flag.
        let flag = cancel.contents().bindMemory(to: UInt32.self, capacity: 4)
        while done.wait(timeout: .now() + .milliseconds(4)) == .timedOut {
            if Task.isCancelled { flag.pointee = 1 }
        }
        withExtendedLifetime(retained) {}
        if commands.status == .error { throw commands.error ?? PhotoGPUError("镜头命令缓冲失败") }
        try Task.checkCancellation()
        let finished = ContinuousClock.now
        let result = Array(UnsafeBufferPointer(start: output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count), count: count))
        if PhotoGPU.logsTimings {
            func ms(_ duration: Duration) -> String { String(format: "%.1f", duration / .milliseconds(1)) }
            let total = ContinuousClock.now
            // A fingerprint of the exact output, to compare runs and processes.
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            result.withUnsafeBytes { bytes in
                for word in bytes.bindMemory(to: UInt64.self) { hash = (hash ^ word) &* 0x100_0000_01b3 }
            }
            PhotoGPU.log("lens \(width)x\(height) halo \(halo) \(separable ? "separable" : "scatter"): encode \(ms(encoded - started)) ms " +
                         "(kernels \(ms(kernelTime)) ms), " +
                         "GPU \(String(format: "%.1f", (commands.gpuEndTime - commands.gpuStartTime) * 1000)) ms, " +
                         "total \(ms(total - started)) ms (read back \(ms(total - finished)) ms), output \(String(hash, radix: 16))")
        }
        return result
    }
}
