import Foundation

struct PhotoCheckError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// The renderer supplies a camera-matched SDR frame and individual original
/// raster layers, not approximations cropped out of the merged picture.
enum StagePSD {
    private struct Frame: Decodable {
        var width, height: Int
        var sourceWidth, sourceHeight, cropLeft, cropTop: Int?
        var layers: [Object]
        struct Object: Decodable {
            var name: String
            var left, top, right, bottom: Int
            var premultiplied: Bool?
            var belowOpaque: Bool?
        }
    }

    private struct RGBA {
        var width: Int
        var data: Data
        var premultiplied = false
        var linearP3UInt16 = false
        var opaque = false

        private static let sRGB: [Float] = (0...255).map { linear(Float($0) / 255) }

        private static func linear(_ v: Float) -> Float {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }

        private static func p3(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
            SIMD3(0.822462 * r + 0.177538 * g, 0.033194 * r + 0.966806 * g,
                  0.017083 * r + 0.072397 * g + 0.910520 * b)
        }

        static func opaqueRay(_ rgba: UInt32) -> SIMD3<Float> {
            p3(sRGB[Int(rgba & 255)], sRGB[Int((rgba >> 8) & 255)], sRGB[Int((rgba >> 16) & 255)])
        }

        func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let i = (y * width + x) * 4
            if linearP3UInt16 {
                return data.withUnsafeBytes { bytes in
                    func channel(_ offset: Int) -> Float {
                        Float(bytes.loadUnaligned(fromByteOffset: (i + offset) * 2, as: UInt16.self)) / 65535
                    }
                    return SIMD4(channel(0), channel(1), channel(2), opaque ? 1 : channel(3))
                }
            }
            let alpha = Float(data[i + 3])
            func value(_ channel: Int) -> Float {
                let sample = data[i + channel]
                if premultiplied && alpha > 0 && alpha < 255 {
                    // EGL encodes premultiplied display RGB; undo that once,
                    // before applying the transfer function and the PSD mask.
                    return Self.linear(Float(sample) / alpha)
                }
                return Self.sRGB[Int(sample)]
            }
            let rgb = Self.p3(value(0), value(1), value(2))
            return SIMD4(rgb.x, rgb.y, rgb.z, alpha / 255)
        }

        var hasAlpha: Bool {
            if opaque { return false }
            if linearP3UInt16 {
                return data.withUnsafeBytes { bytes in
                    stride(from: 6, to: data.count, by: 8).contains {
                        bytes.loadUnaligned(fromByteOffset: $0, as: UInt16.self) != UInt16.max
                    }
                }
            }
            return stride(from: 3, to: data.count, by: 4).contains { data[$0] != 255 }
        }
    }

    private struct HDRBackdrop {
        let width: Int
        let rgb: Data

        func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let offset = (y * width + x) * 12
            return rgb.withUnsafeBytes { bytes in
                SIMD4(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self),
                      bytes.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                      bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self), 1)
            }
        }
    }

    private static func selectedLayerOutline(_ data: Data) -> [Int: [Int: SIMD4<Float>]] {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var pixels: [Int: [Int: SIMD4<Float>]] = [:]
            for offset in stride(from: 0, to: bytes.count - bytes.count % 36, by: 36) {
                func word(_ i: Int) -> UInt32 {
                    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + i * 4, as: UInt32.self))
                }
                var samples: [Int: (rgb: SIMD3<Float>, count: Int)] = [:]
                for ray in 0..<4 {
                    let index = Int(word(2 + ray * 2)) - 1
                    let (rgb, count) = samples[index] ?? (.zero, 0)
                    samples[index] = (rgb + RGBA.opaqueRay(word(1 + ray * 2)), count + 1)
                }
                var remaining = 4
                var masks: [Int: SIMD4<Float>] = [:]
                // A layer's editable mask controls its share of the rays
                // left by the layers above it in the ordinary PSD stack.
                for index in samples.keys.sorted(by: >) {
                    let (sum, count) = samples[index]!
                    let rgb = sum / Float(count)
                    masks[index] = SIMD4(rgb.x, rgb.y, rgb.z, Float(count) / Float(remaining))
                    remaining -= count
                }
                pixels[Int(word(0))] = masks
            }
            return pixels
        }
    }

    static func write(capture: URL, destination: URL) throws {
        func read(_ name: String, _ bytes: Int? = nil) throws -> Data {
            let data = try Data(contentsOf: capture.appendingPathComponent(name), options: .mappedIfSafe)
            if let bytes, data.count != bytes { throw PhotoCheckError("PSD 图层数据尺寸不符。") }
            return data
        }

        let meta = try JSONDecoder().decode(Frame.self, from: read("frame.json"))
        try PhotoPSD.checkCanvas(width: meta.width, height: meta.height)
        let frame = PhotoPixelBounds(top: 0, left: 0, bottom: meta.height, right: meta.width)
        let count = frame.width * frame.height
        let original = RGBA(width: frame.width, data: try read("scene.rgba", count * 4))
        let depth = try read("depth.f32", count * 4)
        let profile = try read("linear-p3.icc")
        let hasExif = FileManager.default.fileExists(atPath: capture.appendingPathComponent("capture-exif.tiff").path)
        let exif = hasExif ? try read("capture-exif.tiff") : nil
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: capture.appendingPathComponent(name).path)
        }
        let visibility = exists("photo-visibility.f32") ? try read("photo-visibility.f32", count * 4) : nil
        func photoVisibility(_ x: Int, _ y: Int) -> Float {
            visibility?.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: (y * frame.width + x) * 4, as: Float.self)
            } ?? 1
        }
        let outline: [Int: SIMD4<Float>]
        if visibility != nil && meta.layers.count == 1 && exists("photo-outline.f32") {
            let data = try read("photo-outline.f32")
            outline = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var pixels: [Int: SIMD4<Float>] = [:]
                for offset in stride(from: 0, to: bytes.count - bytes.count % 20, by: 20) {
                    func word(_ position: Int) -> UInt32 {
                        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + position * 4, as: UInt32.self))
                    }
                    pixels[Int(word(0))] = SIMD4(Float(bitPattern: word(1)), Float(bitPattern: word(2)),
                                                 Float(bitPattern: word(3)), Float(bitPattern: word(4)))
                }
                return pixels
            }
        } else {
            outline = [:]
        }
        func outlinePixel(_ x: Int, _ y: Int) -> SIMD4<Float>? { outline[y * frame.width + x] }
        let layerOutline: [Int: [Int: SIMD4<Float>]]
        if visibility != nil && exists("photo-layer-outline.f32") {
            let data = try read("photo-layer-outline.f32")
            layerOutline = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var pixels: [Int: [Int: SIMD4<Float>]] = [:]
                for offset in stride(from: 0, to: bytes.count - bytes.count % 24, by: 24) {
                    func word(_ i: Int) -> UInt32 {
                        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset+i*4, as:UInt32.self))
                    }
                    let pixel = Int(word(0)), owner = Int(word(1)) - 1
                    if owner < 0 {
                        pixels[pixel] = [:]
                    } else {
                        pixels[pixel, default: [:]][owner] = SIMD4(Float(bitPattern: word(2)),
                            Float(bitPattern: word(3)), Float(bitPattern: word(4)), Float(bitPattern: word(5)))
                    }
                }
                return pixels
            }
        } else if exists("selected-layer-rays.bin") {
            layerOutline = selectedLayerOutline(try read("selected-layer-rays.bin"))
        } else {
            layerOutline = [:]
        }
        let optics = exists("lens.rgba")
            ? RGBA(width: frame.width, data: try read("lens.rgba", count * 4), premultiplied: true) : nil
        let linearBackdrop = "backdrop-linear-p3.rgba16", opaqueBackdrop = "backdrop-linear-p3.rgbx16"
        let hdrFile = "backdrop-linear-p3.rgbf32"
        let hdrBackdrop = exists(hdrFile)
        let backdrop: (hasAlpha: Bool, pixel: (Int, Int) -> SIMD4<Float>)?
        if hdrBackdrop {
            let input = HDRBackdrop(width: frame.width, rgb: try read(hdrFile, count * 12))
            backdrop = (false, input.pixel)
        } else {
            let input: RGBA?
            if exists(opaqueBackdrop) {
                input = RGBA(width: frame.width, data: try read(opaqueBackdrop, count * 8),
                             linearP3UInt16: true, opaque: true)
            } else if exists(linearBackdrop) {
                input = RGBA(width: frame.width, data: try read(linearBackdrop, count * 8), linearP3UInt16: true)
            } else if exists("backdrop.rgba") {
                input = RGBA(width: frame.width, data: try read("backdrop.rgba", count * 4))
            } else {
                input = nil
            }
            backdrop = input.map { ($0.hasAlpha, $0.pixel) }
        }
        // PSD records are emitted from the bottom up (unlike the layer panel).
        var layers: [PhotoPSD.Layer] = []
        var overlays: [(Int, Int) -> SIMD4<Float>] = []
        var underlays: [(Int, Int) -> SIMD4<Float>] = []
        if let backdrop {
            layers.append(.init(name: "背景图", bounds: frame, coverage: backdrop.hasAlpha ? .transparency : .opaque,
                                pixel: backdrop.pixel))
        }
        var nextUnderlay = layers.count
        for (index, entry) in meta.layers.enumerated() {
            let rect = PhotoPixelBounds(top: entry.top, left: entry.left, bottom: entry.bottom, right: entry.right)
            guard !rect.isEmpty, rect.left >= 0, rect.top >= 0, rect.right <= frame.right, rect.bottom <= frame.bottom else {
                throw PhotoCheckError("PSD 物体层超出画幅。")
            }
            let pixels = rect.width * rect.height
            let rgba = RGBA(width: rect.width, data: try read("object-\(index).rgba", pixels * 4),
                            premultiplied: entry.premultiplied == true)
            let mask = try read("object-\(index).mask", pixels)
            let source: (Int, Int) -> SIMD4<Float> = { x, y in
                if var sample = (layerOutline[y * frame.width + x]?[index] ?? outlinePixel(x, y)), sample.w > 0 {
                    sample.w = 1
                    return sample
                }
                return rgba.pixel(x - rect.left, y - rect.top)
            }
            let coverage: (Int, Int) -> Float = { x, y in
                if let edited = layerOutline[y * frame.width + x] { return edited[index]?.w ?? 0 }
                if let sample = outlinePixel(x, y) { return sample.w }
                return Float(mask[(y - rect.top) * rect.width + x - rect.left]) / 255 * photoVisibility(x, y)
            }
            let layer = PhotoPSD.Layer(name: entry.name, bounds: rect, hidden: optics != nil, coverage: .mask,
                                       pixel: source, userMask: coverage)
            let behind = entry.belowOpaque == true
            if behind {
                layers.insert(layer, at: nextUnderlay)
                nextUnderlay += 1
            } else {
                layers.append(layer)
            }
            if rgba.premultiplied {
                let originalLayer: (Int, Int) -> SIMD4<Float> = { x, y in
                    guard rect.left <= x, x < rect.right, rect.top <= y, y < rect.bottom else { return .zero }
                    var pixel = source(x, y)
                    pixel.w *= coverage(x, y)
                    return pixel
                }
                if behind { underlays.append(originalLayer) } else { overlays.append(originalLayer) }
            }
        }
        if let optics {
            layers.append(.init(name: "镜头效果（虚拟物体）", bounds: frame, coverage: .transparency, pixel: optics.pixel))
        }
        layers.append(.init(name: "深度（相机距离，近白）", bounds: frame, hidden: true, pixel: { x, y in
            let v = depth.withUnsafeBytes {
                Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: (y * frame.width + x) * 4, as: UInt32.self)))
            }
            return SIMD4(v, v, v, 1)
        }))
        var metricDepthXMP = ""
        if exists("depth-metres.f32") {
            let metric = try read("depth-metres.f32", count * 4)
            layers.append(.init(name: "相机 Z 深度（米，0 = 无几何）", bounds: frame, hidden: true, pixel: { x, y in
                guard photoVisibility(x, y) > 0 else { return SIMD4(0, 0, 0, 1) }
                let v = metric.withUnsafeBytes {
                    Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: (y * frame.width + x) * 4, as: UInt32.self)))
                }
                return SIMD4(v, v, v, 1)
            }))
            metricDepthXMP = #" bb:MetricDepthEncoding="cameraZMetresZeroIsEmpty""#
        }
        var cropXMP = ""
        if let width = meta.sourceWidth, let height = meta.sourceHeight,
           let left = meta.cropLeft, let top = meta.cropTop {
            cropXMP = " bb:SourceWidth=\"\(width)\" bb:SourceHeight=\"\(height)\" bb:CropLeft=\"\(left)\" bb:CropTop=\"\(top)\""
        }
        let editedPhotoDepth = "photo-relative-disparity-edited.u8"
        let originalPhotoDepth = "photo-relative-disparity.u8"
        let isPhotoDepthEdited = exists(editedPhotoDepth)
        var photoDepthXMP = ""
        if isPhotoDepthEdited || exists(originalPhotoDepth) {
            let samples = try read(isPhotoDepthEdited ? editedPhotoDepth : originalPhotoDepth, count)
            let name = isPhotoDepthEdited ? "照片相对视差（修正后，近白）" : "照片相对视差（原始，近白）"
            layers.append(.init(name: name, bounds: frame, hidden: true, pixel: { x, y in
                let v = Float(samples[y * frame.width + x]) / 255
                return SIMD4(v, v, v, 1)
            }))
            let origin = isPhotoDepthEdited ? "repairedNativePhoto" : "nativePhoto"
            photoDepthXMP = " bb:PhotoDepthEncoding=\"nativeUniformDisparityCodeDiv255\" bb:PhotoDepthOrigin=\"\(origin)\""
        }
        let opticsXMP = optics == nil ? "" : " bb:VirtualOptics=\"StageSDR\""
        let registrationXMP = visibility == nil ? "" : " bb:PhotoOcclusion=\"RegisteredNativeDisparity\""
        let xmp = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:bb="https://balloonbox.local/schema/psd/"
        bb:DepthEncoding="relativeToNearestCameraDepth" bb:CaptureSource="\(hdrBackdrop ? "LinuxStageSDRWithLinearAppleHDRBackdrop" : "LinuxStageSDR")"\(photoDepthXMP)\(opticsXMP)\(registrationXMP)\(metricDepthXMP)\(cropXMP) />
        </rdf:RDF></x:xmpmeta>
        """.utf8)
        func over(_ front: SIMD4<Float>, _ back: SIMD4<Float>) -> SIMD4<Float> {
            if front.w == 0 { return back }
            if back.w == 0 || front.w == 1 { return front }
            let behind = back.w * (1 - front.w)
            let alpha = front.w + behind
            let color = (front * front.w + back * behind) / alpha
            return SIMD4(color.x, color.y, color.z, alpha)
        }
        try PhotoPSD.write(to: destination, width: frame.width, height: frame.height, layers: layers,
                           hasAlpha: backdrop?.hasAlpha ?? optics?.hasAlpha ?? original.hasAlpha, merged: { x, y in
            if let optics {
                return over(optics.pixel(x, y), backdrop?.pixel(x, y) ?? .zero)
            }
            if let outline = outlinePixel(x, y) {
                return over(outline, backdrop?.pixel(x, y) ?? .zero)
            }
            if let edited = layerOutline[y * frame.width + x] {
                return edited.keys.sorted().reduce(backdrop?.pixel(x, y) ?? .zero) { over(edited[$1]!, $0) }
            }
            var opaque = original.pixel(x, y)
            let below = underlays.reduce(backdrop?.pixel(x, y) ?? .zero) { back, underlay in
                over(underlay(x, y), back)
            }
            if visibility != nil { opaque.w *= photoVisibility(x, y) }
            let base = over(opaque, below)
            return overlays.reduce(base) { back, overlay in
                over(overlay(x, y), back)
            }
        }, profile: profile, xmp: xmp, exif: exif)
    }
}
