import Foundation

/// Camera settings are optional; a physical focal length cannot substitute for
/// a missing 35 mm equivalent without independently knowing the sensor crop.
struct PhotoImportLens: Encodable {
    let physicalFocalLengthMM: Double?
    let equivalentFocalLengthMM: Double?
    let exifOrientation: UInt16?

    /// EXIF orientation belongs to the photograph, not to the workspace camera.
    func adjustment(previous: Double?, matchPhoto: Bool = true,
                    accepts: (Double) -> Bool) -> Adjustment? {
        guard matchPhoto, let next = equivalentFocalLengthMM, next != previous,
              accepts(next) else { return nil }
        return Adjustment(before: previous, after: next)
    }

    struct Adjustment {
        let before: Double?
        let after: Double
    }
}

extension PhotoImportLens {
    /// TIFF-encoded EXIF common to HEIC and the metadata obtained by other readers.
    static func readTIFF(_ bytes: Data) -> Self? {
        tiffFields(bytes)?.lens
    }

    /// The EXIF attached to an already normalized raster must not rotate it again.
    /// Preserve TIFF bytes outside the IFD0 orientation value.
    static func exportTIFF(_ bytes: Data, rasterIsUpright: Bool) -> Data? {
        guard let fields=tiffFields(bytes) else { return nil }
        guard rasterIsUpright, let offset=fields.orientationOffset else { return bytes }
        var result = Data(bytes)
        result[result.startIndex+offset] = fields.little ? 1 : 0
        result[result.startIndex+offset+1] = fields.little ? 0 : 1
        return result
    }

    /// TIFF capture metadata on a newly rendered, already upright image.
    /// Keep capture fields; update only geometry tags that already exist.
    static func exportRenderedTIFF(_ bytes: Data, width: Int, height: Int) -> Data? {
        guard width > 0, height > 0, UInt32(exactly:width) != nil, UInt32(exactly:height) != nil,
              let normalized = exportTIFF(bytes, rasterIsUpright:true),
              let fields = tiffFields(normalized) else { return nil }
        var result = normalized
        for (offset, count, isWidth) in fields.rasterFields {
            let value = isWidth ? width : height
            if count == 2 && value > Int(UInt16.max) { return nil }
            for i in 0..<count {
                let shift = (fields.little ? i : count - i - 1) * 8
                result[result.startIndex + offset + i] = UInt8(truncatingIfNeeded: value >> shift)
            }
        }
        return result
    }

    private static func tiffFields(_ bytes: Data) -> (lens: Self, orientationOffset: Int?, little: Bool, rasterFields: [(Int,Int,Bool)])? {
        let b = [UInt8](bytes)
        guard b.count >= 8 else { return nil }
        let little = b[0] == 73 && b[1] == 73
        guard little || (b[0] == 77 && b[1] == 77) else { return nil }

        func value(_ i: Int, _ n: Int) -> Int? {
            guard i >= 0, i <= b.count - n else { return nil }
            return (0..<n).reduce(0) { ($0 << 8) | Int(b[i + (little ? n - 1 - $1 : $1)]) }
        }
        func item(_ tag: Int, type: Int, directory: Int) -> Int? {
            guard let count = value(directory, 2), count <= (b.count - directory - 2) / 12 else { return nil }
            for k in 0..<count {
                let i = directory + 2 + 12 * k
                if value(i, 2) == tag, value(i + 2, 2) == type, value(i + 4, 4) == 1 {
                    return i + 8
                }
            }
            return nil
        }
        guard value(2, 2) == 42, let root = value(4, 4) else { return nil }
        guard value(root,2) != nil else { return nil }
        let orientationOffset = item(0x0112, type: 3, directory: root)
        let orient = orientationOffset.flatMap { value($0, 2) }
        let exif = item(0x8769, type: 4, directory: root).flatMap { value($0, 4) }
        let equiv = exif.flatMap { item(0xa405, type: 3, directory: $0) }.flatMap { value($0, 2) }
        let focalAt = exif.flatMap { item(0x920a, type: 5, directory: $0) }.flatMap { value($0, 4) }
        let physical = focalAt.flatMap { i -> Double? in
            guard let num = value(i, 4), let den = value(i + 4, 4), num > 0, den > 0 else { return nil }
            return Double(num) / Double(den)
        }
        let lens=Self(physicalFocalLengthMM: physical,
                    equivalentFocalLengthMM: equiv.flatMap { $0 > 0 ? Double($0) : nil },
                    exifOrientation: orient.flatMap { (1...8).contains($0) ? UInt16($0) : nil })
        var rasterFields: [(Int,Int,Bool)] = []
        func sampleSize(_ tag: Int, _ dir: Int, _ isWidth: Bool) {
            if let offset = item(tag,type:4,directory:dir) { rasterFields.append((offset,4,isWidth)) }
            else if let offset = item(tag,type:3,directory:dir) { rasterFields.append((offset,2,isWidth)) }
        }
        sampleSize(0x0100,root,true)
        sampleSize(0x0101,root,false)
        if let exif {
            sampleSize(0xa002,exif,true)
            sampleSize(0xa003,exif,false)
        }
        return (lens,orientationOffset,little,rasterFields)
    }

}
