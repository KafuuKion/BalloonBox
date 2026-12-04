import Metal

/// `LayerEntry` of PhotoGPULayerShader: one contribution of a mixed pixel in the GPU layer pool, 32 bytes as in the
/// shader. (A `SIMD3<Int32>` pad would be 16-byte aligned and make the Swift stride 48.)
struct GPULayerEntry {
    var value: SIMD4<Float> = .zero
    var owner: Int32 = 0
    var pad0: Int32 = 0
    var pad1: Int32 = 0
    var pad2: Int32 = 0

    /// `LAYER_MAX_OWNERS`: the owners one pixel's list holds. A pixel with more sends the frame to the CPU.
    static let maximumOwners = 8

    /// Layer capture on the GPU needs the shader's layout; otherwise the frame goes to the CPU.
    static func checkLayout() throws {
        guard MemoryLayout<Self>.stride == 32, MemoryLayout<Self>.offset(of: \.owner) == 16 else {
            throw PhotoGPUError("图层记录布局与着色器不一致")
        }
    }
}

extension PhotoLayerPixels {
    /// Records written by `layerRecord`, one code per pixel: an owner covering the pixel, the plate (-1), or a
    /// mixture -2 - (start * 16 + count) of `count` pool entries from `start`, in the order they were added.
    init(gpuCodes codes: MTLBuffer, entries: MTLBuffer, count: Int) {
        let pointer = codes.contents().bindMemory(to: Int32.self, capacity: count)
        let pool = entries.contents().bindMemory(to: GPULayerEntry.self,
                                                 capacity: max(1, entries.length / MemoryLayout<GPULayerEntry>.stride))
        self.init(count: 0)
        owners = Array(UnsafeBufferPointer(start: pointer, count: count))
        for pixel in 0..<count where owners[pixel] < -1 {
            owners[pixel] = Self.weighted
            mixtures[pixel] = Self.mixture(code: pointer[pixel], pool: pool)
        }
    }

    /// The contributions of a mixed pixel's code.
    static func mixture(code: Int32, pool: UnsafePointer<GPULayerEntry>) -> [PhotoLayerContribution] {
        let packed = Int(-2 - code)
        let start = packed >> 4
        return (start..<(start + (packed & 15))).map { PhotoLayerContribution(owner: pool[$0].owner, value: pool[$0].value) }
    }
}
