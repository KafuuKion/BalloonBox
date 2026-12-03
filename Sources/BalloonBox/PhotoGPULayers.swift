import Metal

/// `LayerEntry` of PhotoGPULayerShader: one contribution of a mixed pixel in the GPU layer pool.
struct GPULayerEntry {
    var value: SIMD4<Float> = .zero
    var owner: Int32 = 0
    var padding: SIMD3<Int32> = .zero

    /// `LAYER_MAX_OWNERS`: the owners one pixel's list holds. A pixel with more sends the frame to the CPU.
    static let maximumOwners = 8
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
