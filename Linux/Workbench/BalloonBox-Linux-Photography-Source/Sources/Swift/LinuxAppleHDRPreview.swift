#if os(Linux)
import CHeif
import Foundation
import FoundationXML

struct LinuxAppleHDRSource {
    struct Raster {
        let width: Int
        let height: Int
        let data: Data
    }

    struct Metadata {
        let version: Int
        let maker33: Double
        let maker48: Double
        let headroom: Double

        fileprivate init?(exif: Data, auxXMP: Data) {
            guard let xmp = AppleGainXMP.read(auxXMP),
                  let (k33,k48) = HDRBinary.appleMakerValues(exif) else { return nil }
            let highBranch = k33 >= 1
            let stop: Double
            if k48 <= 0.01 {
                stop = highBranch ? 3 - 70*k48 : 1.8 - 20*k48
            } else {
                stop = highBranch ? 2.303 - 0.303*k48 : 1.601 - 0.101*k48
            }
            let computed = pow(2, max(stop, 0))
            guard computed.isFinite,
                  xmp.headroom.map({ abs($0-computed) < 0.0001 }) != false else { return nil }
            version = xmp.version
            maker33 = k33
            maker48 = k48
            headroom = computed
        }
    }

    let originalHEIC: Data
    let nativeICC: Data
    let nativeBaseRGB: Raster
    let gainMap: Raster?
    let gainItemID: UInt32?
    let metadata: Metadata?
    var captureEXIFTIFF: Data? = nil
    var captureXMP: Data? = nil

    static func read(_ original: Data) throws -> Self {
        try withPrimary(original) { main in
            let raster = try decode(main, monochrome: false)
            var icc = Data(count: heif_image_handle_get_raw_color_profile_size(main))
            if !icc.isEmpty {
                try icc.withUnsafeMutableBytes {
                    try check(heif_image_handle_get_raw_color_profile(main, $0.baseAddress))
                }
            }
            let exif = try metadataItem(main, kind: "Exif")
            let exifTIFF = exif.flatMap(tiffFromHEIFExif)
            let xmpPrimary = try metadataItem(main, kind: "mime", contentType: "application/rdf+xml")
            let apple = try withAppleGain(main) { aux, id in
                let gain = try decode(aux, monochrome: true)
                let xmp = try metadataItem(aux, kind: "mime")
                let verified = exif.flatMap { e in xmp.flatMap { Metadata(exif: e, auxXMP: $0) } }
                return (gain, id, verified)
            }
            return Self(originalHEIC: original, nativeICC: icc, nativeBaseRGB: raster,
                        gainMap: apple?.0, gainItemID: apple?.1, metadata: apple?.2,
                        captureEXIFTIFF: exifTIFF, captureXMP: xmpPrimary)
        }
    }

    /// Ordinary HEIF keeps the existing stage SDR preview with no second
    /// pixel decode. Probe only the actual Apple gain item in the container.
    static func hasOpaqueAppleGainForPSD(_ original: Data) throws -> Bool {
        try withPrimary(original) { main in
            try withAppleGain(main) { _, _ in
                guard heif_image_handle_has_alpha_channel(main) == 0 else {
                    throw LinuxHEICAuxiliaryError(message: "这个 Apple HDR 原图含透明通道，当前 PSD HDR 背景无法保留该透明度。")
                }
                return true
            } ?? false
        }
    }

    static func captureLens(_ original: Data) throws -> PhotoImportLens? {
        try withPrimary(original) { main in
            try metadataItem(main, kind: "Exif").flatMap(tiffFromHEIFExif).flatMap(PhotoImportLens.readTIFF)
        }
    }

    static func usesNativePhotoOrientation(_ original: Data) throws -> Bool {
        let orientation = try captureLens(original)?.exifOrientation
        return orientation == nil || orientation == 1
    }

    private static func tiffFromHEIFExif(_ raw: Data) -> Data? {
        guard raw.count >= 4 else { return nil }
        let p = raw.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        return p <= raw.count - 4 ? Data(raw.dropFirst(4 + p)) : nil
    }

    private static func withPrimary<Result>(_ original: Data, read: (OpaquePointer) throws -> Result) throws -> Result {
        try original.withUnsafeBytes { bytes in
            guard let ctx = heif_context_alloc() else {
                throw LinuxHEICAuxiliaryError(message: "无可用 HEIC 解码器。")
            }
            defer { heif_context_free(ctx) }
            try check(heif_context_read_from_memory_without_copy(ctx, bytes.baseAddress, bytes.count, nil))
            var main: OpaquePointer?
            try check(heif_context_get_primary_image_handle(ctx, &main))
            guard let main else { throw LinuxHEICAuxiliaryError(message: "HEIC 主图不存在。") }
            defer { heif_image_handle_release(main) }
            return try read(main)
        }
    }

    private static func withAppleGain<Result>(_ main: OpaquePointer,
                                               read: (OpaquePointer, UInt32) throws -> Result) throws -> Result? {
        let count = Int(heif_image_handle_get_number_of_auxiliary_images(main, 0))
        var items = [UInt32](repeating: 0, count: count)
        let filled = heif_image_handle_get_list_of_auxiliary_image_IDs(main, 0, &items, Int32(count))
        for id in items.prefix(Int(filled)) {
            var aux: OpaquePointer?
            try check(heif_image_handle_get_auxiliary_image_handle(main, id, &aux))
            guard let aux else { continue }
            defer { heif_image_handle_release(aux) }
            var kind: UnsafePointer<CChar>?
            let kindStatus = heif_image_handle_get_auxiliary_type(aux, &kind)
            defer { if kind != nil { heif_image_handle_release_auxiliary_type(aux, &kind) } }
            guard kindStatus.code == heif_error_Ok, let kind,
                  String(cString: kind) == "urn:com:apple:photo:2020:aux:hdrgainmap" else { continue }
            return try read(aux, id)
        }
        return nil
    }

    private static func metadataItem(_ h: OpaquePointer, kind: String, contentType: String? = nil) throws -> Data? {
        let n=heif_image_handle_get_number_of_metadata_blocks(h,kind)
        guard n>0 else { return nil }
        var ids=[UInt32](repeating:0,count:Int(n))
        let filled=heif_image_handle_get_list_of_metadata_block_IDs(h,kind,&ids,n)
        guard let id=ids.prefix(Int(filled)).first(where: { candidate in
            guard let contentType else { return true }
            return heif_image_handle_get_metadata_content_type(h,candidate).map { String(cString:$0)==contentType } == true
        }) else { return nil }
        var bytes = Data(count: heif_image_handle_get_metadata_size(h,id))
        try bytes.withUnsafeMutableBytes { try check(heif_image_handle_get_metadata(h,id,$0.baseAddress)) }
        return bytes
    }

    private static func decode(_ h: OpaquePointer, monochrome: Bool) throws -> Raster {
        var image: OpaquePointer?
        let colour = monochrome ? heif_colorspace_monochrome : heif_colorspace_RGB
        let chroma = monochrome ? heif_chroma_planar : heif_chroma_interleaved_RGB
        let channel = monochrome ? heif_channel_Y : heif_channel_interleaved
        try check(heif_decode_image(h,&image,colour,chroma,nil))
        guard let image else { throw LinuxHEICAuxiliaryError(message: "无法读取 HEIC 样点。") }
        defer { heif_image_release(image) }
        let w = Int(heif_image_get_width(image,channel)), h = Int(heif_image_get_height(image,channel))
        let rowBytes = w * (monochrome ? 1 : 3)
        var stride = 0
        guard heif_image_get_bits_per_pixel_range(image,channel) == 8, w>0, h>0,
              let buffer = heif_image_get_plane_readonly2(image,channel,&stride), stride>=rowBytes else {
            throw LinuxHEICAuxiliaryError(message: "暂不支持这个 HEIC 样点布局。")
        }
        var native = Data(capacity: h*rowBytes)
        for row in 0..<h { native.append(buffer+row*stride,count:rowBytes) }
        return Raster(width:w,height:h,data:native)
    }

    private static func check(_ status: heif_error) throws {
        guard status.code == heif_error_Ok else {
            throw LinuxHEICAuxiliaryError(message: status.message.map { String(cString:$0) } ?? "HEIC 解码失败。")
        }
    }
}

struct LinuxAppleHDRPreview {
    enum Mode: String {
        case nativeLinearHDR, nativeLinearSDR, sdrWaitingForVerifiedGain
    }
    struct Frame {
        let mode: Mode
        let nativeLinearRGB: [Float]
        let sourceICCProvenance: Data
    }
    let source: LinuxAppleHDRSource
    var hdrEnabled = true

    /// Preview only, in the base ICC's native primaries. The returned RGB is linear
    /// and is not tagged as if it retained the original nonlinear transfer function.
    func render(width: Int, height: Int) throws -> Frame {
        guard width > 0, height > 0,
              let curves = HDRBinary.iccCurves(source.nativeICC) else {
            throw LinuxHEICAuxiliaryError(message: "缺少已识别的原色彩曲线。")
        }
        let gain = hdrEnabled ? source.gainMap : nil
        let headroom = hdrEnabled ? source.metadata?.headroom : nil
        let useGain = (gain != nil && headroom != nil)
        let mode: Mode = useGain ? .nativeLinearHDR : (hdrEnabled ? .sdrWaitingForVerifiedGain : .nativeLinearSDR)
        let base = source.nativeBaseRGB
        var preview = [Float]()
        preview.reserveCapacity(width*height*3)
        for y in 0..<height {
            let v = (Double(y)+0.5)/Double(height)
            let sy = (2 * y + 1) * base.height / (2 * height)
            for x in 0..<width {
                let u = (Double(x)+0.5)/Double(width)
                let sx = (2 * x + 1) * base.width / (2 * width)
                let at = (sy*base.width+sx)*3
                var multiplier = 1.0
                if let gain, let headroom {
                    multiplier = Self.gainMultiplier(gain, headroom: headroom, u: u, v: v)
                }
                for channel in 0..<3 {
                    let original = Double(base.data[at+channel])/255
                    preview.append(Float(curves[channel].linearize(original)*multiplier))
                }
            }
        }
        return Frame(mode:mode,nativeLinearRGB:preview,sourceICCProvenance:source.nativeICC)
    }

    /// Capture the original gain-reconstructed scene-linear background, not
    /// either SDR preview pane. Use the same cover crop as the stage
    /// and only keep two source rows of HDR floats for bilinear resampling.
    func writePSDBackdrop(width: Int, height: Int, to url: URL, clockwise: Bool = false,
                          position: (Double, Double) = (0.5, 0.5)) throws {
        guard HDRBinary.hasDisplayP3Colorants(source.nativeICC),
              let curves = HDRBinary.iccCurves(source.nativeICC),
              let gain = source.gainMap, let headroom = source.metadata?.headroom else {
            throw LinuxHEICAuxiliaryError(message: "未能验证原照片的 Apple HDR 增益或 Display P3；未将预览冒充 HDR。")
        }
        let base = source.nativeBaseRGB
        let lookup = curves.map { curve in
            (0...255).map { Float(curve.linearize(Double($0) / 255)) }
        }
        let sourceWidth = clockwise ? base.height : base.width
        let sourceHeight = clockwise ? base.width : base.height
        let crop = PSDPhotoCover(sourceWidth: sourceWidth, sourceHeight: sourceHeight, width: width, height: height,
                                 x: position.0, y: position.1)
        func taps(_ coordinate: Double, input: Int) -> (Int, Int, Float) {
            let sample = min(Double(input - 1), max(0, coordinate))
            let first = Int(sample)
            return (first, min(first + 1, input - 1), Float(sample - Double(first)))
        }
        let columns = (0..<width).map { taps(crop.sourceX($0), input: sourceWidth) }

        let write = FileManager.default
        guard write.createFile(atPath: url.path, contents: nil) else {
            throw LinuxHEICAuxiliaryError(message: "无法准备 PSD 的原 HDR 背景数据。")
        }
        let destination = try FileHandle(forWritingTo: url)
        defer { try? destination.close() }
        var cached: [(index: Int, pixels: [Float])] = []
        func row(_ y: Int) -> [Float] {
            if let hit = cached.first(where: { $0.index == y }) { return hit.pixels }
            var result = [Float](repeating: 0, count: sourceWidth * 3)
            for x in 0..<sourceWidth {
                let (sx, sy) = clockwise ? (y, base.height - 1 - x) : (x, y)
                let u = (Double(sx) + 0.5) / Double(base.width)
                let v = (Double(sy) + 0.5) / Double(base.height)
                let light = Float(Self.gainMultiplier(gain, headroom: headroom, u: u, v: v))
                let p = x * 3
                let at = (sy * base.width + sx) * 3
                for c in 0..<3 { result[p + c] = lookup[c][Int(base.data[at + c])] * light }
            }
            cached.append((y, result))
            if cached.count > 2 { cached.removeFirst() }
            return result
        }
        var line = [Float](repeating: 0, count: width * 3)
        for y in 0..<height {
            let (upper, lower, fy) = taps(crop.sourceY(y), input: sourceHeight)
            let top = row(upper), bottom = row(lower)
            for (x, column) in columns.enumerated() {
                let (left, right, fx) = column
                for c in 0..<3 {
                    let a = left * 3 + c, b = right * 3 + c
                    let n = top[a] * (1 - fx) + top[b] * fx
                    let f = bottom[a] * (1 - fx) + bottom[b] * fx
                    line[x * 3 + c] = n * (1 - fy) + f * fy
                }
            }
            // This temporary file is consumed on the same machine; native
            // Float32 byte order is never used for the public PSD.
            try line.withUnsafeBytes { try destination.write(contentsOf: Data($0)) }
        }
    }

    private static func gainMultiplier(_ gain: LinuxAppleHDRSource.Raster, headroom: Double,
                                       u: Double, v: Double) -> Double {
        let g = Self.sample(gain, u: u, v: v) / 255
        let light = g < 0.081 ? g / 4.5 : pow((g + 0.099) / 1.099, 1 / 0.45)
        return 1 + (headroom - 1) * light
    }

    /// Comparison panes for an SDR editor only. The samples keep Display P3
    /// primaries but use the standard SDR transfer in the emitted PPM.
    /// This does not modify the source or prepare pixels for HDR export.
    func sdrPane(width: Int, height: Int) throws -> Data {
        let frame = try render(width: width, height: height)
        let shoulder = 0.75
        let headroom = source.metadata?.headroom ?? 1
        let compression = hdrEnabled && headroom > 1 ? 1 / (1 - shoulder) - 1 / (headroom - shoulder) : 0
        func encode(_ linear: Double) -> UInt8 {
            let v = min(1, max(0, linear))
            let display = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            return UInt8(clamping: Int((display * 255).rounded()))
        }
        var ppm = Data("P6\n\(width) \(height)\n255\n".utf8)
        ppm.reserveCapacity(ppm.count + frame.nativeLinearRGB.count)
        let rgb = frame.nativeLinearRGB
        for i in stride(from: 0, to: rgb.count, by: 3) {
            let peak = Double(max(rgb[i], rgb[i + 1], rgb[i + 2]))
            let excess = peak - shoulder
            // One shoulder for all three channels keeps the original hue.
            // The verified source headroom maps to SDR white, not an HDR signal.
            let scale = excess > 0 && compression > 0 ?
                (shoulder + excess / (1 + compression * excess)) / peak : 1
            ppm.append(encode(Double(rgb[i]) * scale))
            ppm.append(encode(Double(rgb[i + 1]) * scale))
            ppm.append(encode(Double(rgb[i + 2]) * scale))
        }
        return ppm
    }

    private static func sample(_ image: LinuxAppleHDRSource.Raster,u: Double,v: Double) -> Double {
        let x = min(Double(image.width-1),max(0,u*Double(image.width)-0.5))
        let y = min(Double(image.height-1),max(0,v*Double(image.height)-0.5))
        let x0 = Int(x), y0 = Int(y), x1 = min(x0+1,image.width-1), y1 = min(y0+1,image.height-1)
        let a = x-Double(x0), b = y-Double(y0)
        let top = Double(image.data[y0*image.width+x0])*(1-a) + Double(image.data[y0*image.width+x1])*a
        let bottom = Double(image.data[y1*image.width+x0])*(1-a) + Double(image.data[y1*image.width+x1])*a
        return top*(1-b)+bottom*b
    }
}

private final class AppleGainXMP: NSObject, XMLParserDelegate {
    var version: Int?
    var headroom: Double?
    var name: String?
    var text = ""

    static func read(_ bytes: Data) -> (version:Int, headroom:Double?)? {
        let parse = XMLParser(data:bytes), delegate = AppleGainXMP()
        parse.shouldProcessNamespaces = true
        parse.delegate = delegate
        guard parse.parse(), let version = delegate.version, version>0 else { return nil }
        return (version,delegate.headroom)
    }
    func parser(_ parser: XMLParser,didStartElement elementName: String,namespaceURI: String?,
                qualifiedName qName: String?,attributes attributeDict: [String:String]) {
        if namespaceURI == "http://ns.apple.com/HDRGainMap/1.0/" {
            name = elementName
            text = ""
        }
    }
    func parser(_ parser: XMLParser,foundCharacters string: String) { if name != nil { text += string } }
    func parser(_ parser: XMLParser,didEndElement elementName: String,namespaceURI: String?,qualifiedName qName: String?) {
        guard name == elementName && namespaceURI == "http://ns.apple.com/HDRGainMap/1.0/" else { return }
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if elementName == "HDRGainMapVersion" { version = Int(value) }
        if elementName == "HDRGainMapHeadroom" { headroom = Double(value) }
        name = nil
    }
}
#endif
