#if os(Linux)
import Foundation

/// A transient full-plane capture, not a modification of the depth edit format.
struct RegisteredPhotoProjection {
    struct DepthRange: Decodable {
        let nearest, farthest: Double
    }

    /// Exclusive bounds of nonzero first hits, present only for live monitoring.
    struct PreviewCoverage: Decodable {
        let x0, y0, x1, y1: Int
    }

    struct Capture: Decodable {
        let width, height: Int
        let nearest, farthest: Double
        let fixedDepthCalibration: Bool?
        let sourceSHA256: String?
        let singleOpaqueSubject: Bool?
        let foregroundDepthRange: DepthRange?
        let previewCoverage: PreviewCoverage?
    }

    let capture: Capture
    let rgba, cameraZ: Data
    private let silhouette, silhouetteOwners: Data
    private static let silhouetteStride = 36
    private let farCode: UInt8
    private let nearInverse, farInverse, span: Double

    init(folder: URL, nearCode: UInt8, farCode: UInt8, colorFile: String = "model.rgba") throws {
        capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf:folder.appendingPathComponent("capture.json")))
        guard nearCode > farCode, capture.nearest > 0, capture.farthest.isFinite,
              capture.farthest > capture.nearest else {
            throw PhotoCheckError("前后的两个视差参考应对应不同的近、远距离。")
        }
        self.farCode = farCode
        nearInverse = 1/capture.nearest
        farInverse = 1/capture.farthest
        span = Double(nearCode)-Double(farCode)
        rgba = try Data(contentsOf:folder.appendingPathComponent(colorFile), options:.mappedIfSafe)
        cameraZ = capture.foregroundDepthRange == nil
            ? try Data(contentsOf: folder.appendingPathComponent("camera-z.f32"), options: .mappedIfSafe) : Data()
        let edges = try? Data(contentsOf:folder.appendingPathComponent("silhouette-samples.bin"), options:.mappedIfSafe)
        silhouette = edges.flatMap { $0.count % Self.silhouetteStride == 0 ? $0 : nil } ?? Data()
        silhouetteOwners = (try? Data(contentsOf: folder.appendingPathComponent("layer-silhouette-owners.u32"),
                                      options: .mappedIfSafe)) ?? Data()
    }

    struct Result {
        let scenePixels, hiddenScenePixels, partialEdgePixels: Int
        let composedSourceDepth: Data
    }

    /// A small, premultiplied sRGB overlay for composing over the existing Qt
    /// photo plate. Trace the same native photo/actor coverage at four samples
    /// per preview pixel, without re-rendering the scene or decoding HDR color.
    func occlusionPreview(width: Int, height: Int, photoDepth: LinuxRelativeDisparityGrid) throws -> Data {
        if let range = capture.foregroundDepthRange {
            return try depthOrderedPreview(range, width: width, height: height, photoDepth: photoDepth)
        }
        let w = capture.width, h = capture.height
        guard w > 0, h > 0, width > 0, height > 0, width <= w, height <= h,
              rgba.count == w*h*4, cameraZ.count == rgba.count else {
            throw PhotoCheckError("遮挡预览与拍摄时的画幅不一致。")
        }
        var pixels = Data(count:width*height*4)
        var columns = 0..<width, rows = 0..<height
        if let bounds = capture.previewCoverage, silhouette.isEmpty,
           bounds.x0 >= 0, bounds.x0 <= bounds.x1, bounds.x1 <= w,
           bounds.y0 >= 0, bounds.y0 <= bounds.y1, bounds.y1 <= h {
            // Round outward: an output pixel needs all its rays if any are
            // inside. The untouched full-size overlay is already transparent.
            columns = bounds.x0*width/w..<(bounds.x1*width+w-1)/w
            rows = bounds.y0*height/h..<(bounds.y1*height+h-1)/h
        }
        rgba.withUnsafeBytes { (colors: UnsafeRawBufferPointer) in
            cameraZ.withUnsafeBytes { (distances: UnsafeRawBufferPointer) in
                silhouette.withUnsafeBytes { rays in
                    // The dialog already has sparse native silhouette rays. Use
                    // the export's coverage instead of reverting to center hits.
                    var edges: [Int: Int] = [:]
                    for offset in stride(from: 0, to: rays.count, by: Self.silhouetteStride) {
                        let index = UInt32(littleEndian: rays.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                        edges[Int(index)] = offset
                    }
                    func sample(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
                        if let edge = edges[y*w+x] {
                            let dx = (2*x+1)*photoDepth.width/(2*w), dy = (2*y+1)*photoDepth.height/(2*h)
                            let outline = silhouetteSample(rays, edge, x:x,y:y,dx:dx,dy:dy,
                                lut:Self.linearLight,photoDepth:photoDepth)
                            let pixel = Self.straightForegroundEdge(outline)
                            let alpha = Int(pixel.w)
                            return ((Int(pixel.x)*alpha+127)/255, (Int(pixel.y)*alpha+127)/255,
                                    (Int(pixel.z)*alpha+127)/255, alpha)
                        }
                        return previewSample(colors,distances,depth:photoDepth,x:x,y:y)
                    }
                    pixels.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                        for y in rows {
                            let ya = (4*y+1)*h/(4*height), yb = (4*y+3)*h/(4*height)
                            for x in columns {
                                let xa = (4*x+1)*w/(4*width), xb = (4*x+3)*w/(4*width)
                                let a = sample(xa,ya), b = sample(xb,ya), c = sample(xa,yb), d = sample(xb,yb)
                                let i=(y*width+x)*4
                                out[i]=UInt8((a.0+b.0+c.0+d.0+2)/4)
                                out[i+1]=UInt8((a.1+b.1+c.1+d.1+2)/4)
                                out[i+2]=UInt8((a.2+b.2+c.2+d.2+2)/4)
                                out[i+3]=UInt8((a.3+b.3+c.3+d.3+2)/4)
                            }
                        }
                    }
                }
            }
        }
        return pixels
    }

    /// The photo contribution for the same authoritative center ray as the
    /// opaque PSD object raster. It modulates the existing object mask once.
    /// Do not bake the linear photo into an editable object layer.
    func writePSDVisibility(photoDepth: LinuxRelativeDisparityGrid, to destination: URL) throws {
        let w = capture.width, h = capture.height
        guard w > 0, h > 0, rgba.count == w * h * 4, cameraZ.count == rgba.count else {
            throw PhotoCheckError("物体图层的真实首击未与照片画幅对齐。")
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw PhotoCheckError("无法准备登记 PSD 的真遮挡。")
        }
        let stream = try FileHandle(forWritingTo: destination)
        defer { try? stream.close() }
        var line = [Float](repeating: 0, count: w)
        try rgba.withUnsafeBytes { colors in
            try cameraZ.withUnsafeBytes { distances in
                for y in 0..<h {
                    let dy = (2*y+1)*photoDepth.height/(2*h)
                    for x in 0..<w {
                        let i = y*w+x
                        if colors[i*4+3] == 0 {
                            line[x] = 0
                        } else {
                            let dx = (2*x+1)*photoDepth.width/(2*w)
                            let continuous = continuousCode(distances,i)
                            let occlusion = photoOcclusion(continuous, photoDepth:photoDepth,x:x,y:y,dx:dx,dy:dy,
                                actorSlope: { actorSlope(colors,distances,x:x,y:y,center:continuous) })
                            line[x] = Float(1 - occlusion.0)
                        }
                    }
                    try line.withUnsafeBytes { try stream.write(contentsOf: $0) }
                }
            }
        }
    }

    private func previewSample(_ colors: UnsafeRawBufferPointer, _ distances: UnsafeRawBufferPointer,
                               depth: LinuxRelativeDisparityGrid, x: Int, y: Int) -> (Int,Int,Int,Int) {
        let i=y*capture.width+x, at=i*4
        guard colors[at+3]>0 else { return (0,0,0,0) }
        let continuous=continuousCode(distances,i)
        let dx=(2*x+1)*depth.width/(2*capture.width), dy=(2*y+1)*depth.height/(2*capture.height)
        let keep = 1 - photoOcclusion(continuous,photoDepth:depth,x:x,y:y,dx:dx,dy:dy,
                                     actorSlope:{ actorSlope(colors,distances,x:x,y:y,center:continuous) }).0
        return (Int((Double(colors[at])*keep).rounded()), Int((Double(colors[at+1])*keep).rounded()),
                Int((Double(colors[at+2])*keep).rounded()), Int((Double(colors[at+3])*keep).rounded()))
    }

    @inline(__always)
    private func continuousCode(_ distances: UnsafeRawBufferPointer, _ i:Int) -> Double {
        let raw=distances.loadUnaligned(fromByteOffset:i*4,as:UInt32.self)
        return continuousCode(raw)
    }

    @inline(__always)
    private func continuousCode(_ raw: UInt32) -> Double {
        let z=Double(Float(bitPattern:UInt32(littleEndian:raw)))
        return continuousCode(distance: z)
    }

    @inline(__always)
    private func continuousCode(distance z: Double) -> Double {
        guard z.isFinite && z>0 else { return 0 }
        let f=(1/z-farInverse)/(nearInverse-farInverse)
        if capture.fixedDepthCalibration == true {
            // A moved actor may lie outside the original witness; only
            // saturate at the source disparity's representable endpoints.
            return min(255,max(0,Double(farCode)+f*span))
        }
        return Double(farCode)+min(1,max(0,f))*span
    }

    /// For one opaque subject, resolve the area where two locally continuous
    /// surfaces actually cross inside the pixel, not just the photo's slope
    /// against a constant center hit. Limiting to the common one-sided
    /// slope means a jump or silhouette cannot borrow a neighboring depth.
    private func actorSlope(_ colors: UnsafeRawBufferPointer, _ distances: UnsafeRawBufferPointer,
                            x: Int, y: Int, center: Double) -> SIMD2<Double> {
        let w=capture.width, h=capture.height, i=y*w+x
        guard capture.sourceSHA256 != nil || capture.singleOpaqueSubject == true,
              x>0, y>0, x+1<w, y+1<h, colors[i*4+3]==255 else { return .zero }
        func along(_ step:Int) -> Double {
            guard colors[(i-step)*4+3]==255, colors[(i+step)*4+3]==255 else { return 0 }
            let left = center-continuousCode(distances,i-step)
            let right = continuousCode(distances,i+step)-center
            if left>0 && right>0 { return min(left,right) }
            if left<0 && right<0 { return max(left,right) }
            return 0
        }
        return SIMD2(along(1),along(w))
    }

    @inline(__always)
    private func photoOcclusion(_ continuous:Double, photoDepth:LinuxRelativeDisparityGrid,
                                x:Int,y:Int,dx:Int,dy:Int,quarter:SIMD2<Double>? = nil,
                                actorSlope: (() -> SIMD2<Double>)? = nil) -> (Double,Bool) {
        let d=UInt8(continuous.rounded())
        guard d>0 else { return (1,true) }
        return LinuxPhotoRelativeComposite.registeredOcclusion(frameSize:(capture.width,capture.height),
                    point:(x,y),depth:photoDepth,cell:(dx,dy),code:d,continuousCandidate:continuous,quarter:quarter,actorSlope:actorSlope)
    }

    /// The same model ray and its matching photo quadrant in every delivery.
    /// VTK's window center offsets use Y up; the frozen photo uses Y down.
    private func rayOcclusion(_ continuous: Double, _ n: Int, photoDepth: LinuxRelativeDisparityGrid,
                              x: Int, y: Int, dx: Int, dy: Int) -> Double {
        let center = photoOcclusion(continuous, photoDepth:photoDepth,x:x,y:y,dx:dx,dy:dy).0
        if center == 0 || center == 1 { return center }
        let quarter = SIMD2(n % 2 == 0 ? -0.25 : 0.25, n < 2 ? 0.25 : -0.25)
        return photoOcclusion(continuous, photoDepth:photoDepth,x:x,y:y,dx:dx,dy:dy,quarter:quarter).0
    }

    private func silhouetteSample(_ rays: UnsafeRawBufferPointer, _ record: Int,
                                  x: Int, y: Int, dx: Int, dy: Int, lut: [Float],
                                  photoDepth: LinuxRelativeDisparityGrid) -> SIMD4<Float> {
        var r: Float=0, g: Float=0, b: Float=0, alpha: Float=0
        for n in 0..<4 {
            let at=record+4+n*8, a=Int(rays[at+3])
            guard a>0 else { continue }
            let raw=rays.loadUnaligned(fromByteOffset:at+4,as:UInt32.self)
            let occlusion=rayOcclusion(continuousCode(raw),n,photoDepth:photoDepth,x:x,y:y,dx:dx,dy:dy)
            let weight=Float(a)/(4*255)*Float(1-occlusion)
            func linear(_ channel: Int)->Float {
                lut[min(255,(Int(rays[at+channel])*255+a/2)/a)]
            }
            r+=linear(0)*weight; g+=linear(1)*weight; b+=linear(2)*weight; alpha+=weight
        }
        return SIMD4(r,g,b,alpha)
    }

    private static let linearLight = (0...255).map { byte -> Float in
        let v=Float(byte)/255
        return v<=0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4)
    }

    func writePSDOutline(photoDepth: LinuxRelativeDisparityGrid, to destination: URL) throws {
        guard !silhouette.isEmpty else { return }
        if !silhouetteOwners.isEmpty {
            try writePSDLayerOutline(photoDepth, to: destination.deletingLastPathComponent()
                .appendingPathComponent("photo-layer-outline.f32"))
            return
        }
        let w = capture.width, h = capture.height
        var result = Data()
        silhouette.withUnsafeBytes { rays in
            for at in stride(from: 0, to: rays.count, by: Self.silhouetteStride) {
                let raw = rays.loadUnaligned(fromByteOffset: at, as: UInt32.self)
                let pixel = Int(UInt32(littleEndian: raw))
                guard pixel < w*h else { continue }
                let x = pixel % w, y = pixel / w
                let dx = (2*x+1)*photoDepth.width/(2*w), dy = (2*y+1)*photoDepth.height/(2*h)
                let value = silhouetteSample(rays, at, x:x,y:y,dx:dx,dy:dy,
                                             lut:Self.linearLight,photoDepth:photoDepth)
                let r = value.x, g = value.y, b = value.z, a = value.w
                let straight = a > 0
                    ? SIMD4((0.822462*r+0.177538*g)/a,(0.033194*r+0.966806*g)/a,
                            (0.017083*r+0.072397*g+0.910520*b)/a,a) : .zero
                let encoded = [raw, straight.x.bitPattern.littleEndian, straight.y.bitPattern.littleEndian,
                               straight.z.bitPattern.littleEndian, straight.w.bitPattern.littleEndian]
                encoded.withUnsafeBytes { result.append(contentsOf: $0) }
            }
        }
        if !result.isEmpty { try result.write(to: destination, options:.atomic) }
    }

    private func writePSDLayerOutline(_ photoDepth: LinuxRelativeDisparityGrid, to destination: URL) throws {
        guard silhouetteOwners.count == silhouette.count / Self.silhouetteStride * 16 else {
            throw PhotoCheckError("亚像素射线与物体图层归属未对齐。")
        }
        let w = capture.width, h = capture.height, lut = Self.linearLight
        var data = Data()
        func append(_ pixel: UInt32, _ owner: UInt32, _ color: SIMD3<Float>, _ mask: Float) {
            let words = [pixel, owner, color.x.bitPattern, color.y.bitPattern, color.z.bitPattern,
                         mask.bitPattern].map { $0.littleEndian }
            words.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        silhouette.withUnsafeBytes { rays in
            silhouetteOwners.withUnsafeBytes { owners in
                for at in stride(from: 0, to: rays.count, by: Self.silhouetteStride) {
                    let pixel = UInt32(littleEndian: rays.loadUnaligned(fromByteOffset: at, as: UInt32.self))
                    let i = Int(pixel)
                    guard i < w*h else { continue }
                    let x = i%w, y = i/w
                    let dx = (2*x+1)*photoDepth.width/(2*w), dy = (2*y+1)*photoDepth.height/(2*h)
                    var layer: [UInt32: (color: SIMD3<Float>, coverage: Float)] = [:]
                    for n in 0..<4 {
                        let owner = UInt32(littleEndian: owners.loadUnaligned(
                            fromByteOffset: at / Self.silhouetteStride * 16 + n*4, as: UInt32.self))
                        if owner == 0 { continue }
                        let position = at+4+n*8
                        let alpha = Int(rays[position+3])
                        if alpha == 0 { continue }
                        let code = continuousCode(rays.loadUnaligned(fromByteOffset:position+4, as:UInt32.self))
                        let matte = rayOcclusion(code,n,photoDepth:photoDepth,x:x,y:y,dx:dx,dy:dy)
                        let weight = Float(alpha)/(4*255)*Float(1-matte)
                        if weight == 0 { continue }
                        func linear(_ channel: Int) -> Float {
                            lut[min(255,(Int(rays[position+channel])*255+alpha/2)/alpha)]
                        }
                        let r = linear(0), g = linear(1), b = linear(2)
                        let color = SIMD3(0.822462*r+0.177538*g, 0.033194*r+0.966806*g,
                                          0.017083*r+0.072397*g+0.910520*b)
                        let previous = layer[owner] ?? (.zero, 0)
                        layer[owner] = (previous.color + color * weight, previous.coverage + weight)
                    }
                    append(pixel, 0, .zero, 0)  // Also override a center hit when all rays are hidden.
                    var remaining: Float = 1
                    for owner in layer.keys.sorted(by: >) {
                        let part = layer[owner]!
                        // Photoshop layers must preserve the absolute ray
                        // weights after compositing the masks above them.
                        append(pixel, owner, part.color / part.coverage, min(1, part.coverage / remaining))
                        remaining -= part.coverage
                    }
                }
            }
        }
        if !data.isEmpty { try data.write(to: destination, options: .atomic) }
    }

    private func blendSilhouette(_ frame: inout [Float], _ rays: UnsafeRawBufferPointer, _ record: Int,
                                 x: Int, y: Int, dx: Int, dy: Int, lut: [Float],
                                 photoDepth: LinuxRelativeDisparityGrid) {
        let sample = silhouetteSample(rays, record, x:x,y:y,dx:dx,dy:dy,lut:lut,photoDepth:photoDepth)
        let (r,g,b,alpha) = (sample.x,sample.y,sample.z,sample.w)
        let at=(y*capture.width+x)*3
        frame[at]=frame[at]*(1-alpha)+0.822462*r+0.177538*g
        frame[at+1]=frame[at+1]*(1-alpha)+0.033194*r+0.966806*g
        frame[at+2]=frame[at+2]*(1-alpha)+0.017083*r+0.072397*g+0.910520*b
    }

    /// Encode the resolved linear edge once for the transparent output and its preview.
    private static func straightForegroundEdge(_ sample: SIMD4<Float>) -> SIMD4<UInt8> {
        let alpha = UInt8((255 * sample.w).rounded())
        guard alpha > 0 else { return .zero }
        func srgb(_ value: Float) -> UInt8 {
            let v = max(0, min(1, value))
            let encoded = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            return UInt8((255 * encoded).rounded())
        }
        return SIMD4(srgb(sample.x / sample.w), srgb(sample.y / sample.w),
                     srgb(sample.z / sample.w), alpha)
    }

    /// A straight sRGB foreground using the actual photographic visibility.
    /// No original photo color or camera depth is written into this raster.
    func writeForeground(photoDepth: LinuxRelativeDisparityGrid, to destination: URL) throws -> [String: Any] {
        if let range = capture.foregroundDepthRange {
            return try writeDepthOrderedForeground(range, photoDepth: photoDepth, to: destination)
        }
        let w = capture.width, h = capture.height
        guard w > 0, h > 0, rgba.count == w * h * 4, cameraZ.count == rgba.count else {
            throw PhotoCheckError("物体彩色和真实首击与照片画幅不一致。")
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw PhotoCheckError("无法准备登记物体透明层。")
        }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var shown = 0, hidden = 0, partial = 0
        var line = Data(count: w * 4)
        let lut = Self.linearLight
        try rgba.withUnsafeBytes { colors in
            try cameraZ.withUnsafeBytes { distances in
                try silhouette.withUnsafeBytes { rays in
                    var edge = 0
                    func edgeIndex() -> Int {
                        edge < rays.count
                            ? Int(UInt32(littleEndian: rays.loadUnaligned(fromByteOffset: edge, as: UInt32.self))) : -1
                    }
                    var next = edgeIndex()
                    for y in 0..<h {
                        let dy = (2 * y + 1) * photoDepth.height / (2 * h)
                        line.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                            for x in 0..<w {
                                let i = y * w + x, source = i * 4, at = x * 4
                                let a = Int(colors[source + 3])
                                let isEdge = i == next
                                out.storeBytes(of: UInt32(0), toByteOffset: at, as: UInt32.self)
                                guard a > 0 || isEdge else { continue }
                                let dx = (2 * x + 1) * photoDepth.width / (2 * w)
                                let continuous = a == 0 ? 0 : continuousCode(distances, i)
                                let occlusion = a == 0 ? 1 : photoOcclusion(continuous,
                                    photoDepth: photoDepth, x: x, y: y, dx: dx, dy: dy,
                                    actorSlope: { actorSlope(colors,distances,x:x,y:y,center:continuous) }).0
                                var outline: SIMD4<Float>?
                                if isEdge {
                                    outline = silhouetteSample(rays, edge, x: x, y: y, dx: dx, dy: dy,
                                                               lut: lut, photoDepth: photoDepth)
                                    edge += Self.silhouetteStride
                                    next = edgeIndex()
                                }
                                if let precise = outline {
                                    let pixel = Self.straightForegroundEdge(precise)
                                    out[at] = pixel.x
                                    out[at + 1] = pixel.y
                                    out[at + 2] = pixel.z
                                    out[at + 3] = pixel.w
                                } else if a > 0 {
                                    let alpha = UInt8((Double(a) * (1 - occlusion)).rounded())
                                    if alpha > 0 {
                                        for c in 0..<3 {
                                            out[at + c] = UInt8(min(255, (Int(colors[source + c]) * 255 + a / 2) / a))
                                        }
                                        out[at + 3] = alpha
                                    }
                                }
                                if out[at + 3] > 0 {
                                    shown += 1
                                    if out[at + 3] < 255 { partial += 1 }
                                } else if a > 0 {
                                    hidden += 1
                                }
                            }
                        }
                        try file.write(contentsOf: line)
                    }
                }
            }
        }
        return ["publicFrame": [w, h], "scenePixels": shown,
                "sceneHidden": hidden, "scenePartialOcclusionPixels": partial]
    }

    /// A single translucent object's true EGL color can still be used
    /// wherever every contributing surface is on one side of the photograph.
    /// A native disparity neighborhood either resolves the order of the
    /// complete envelope or leaves it ambiguous; never split a blended ray.
    private func photoDepthOrder(_ range: DepthRange, _ photoDepth: LinuxRelativeDisparityGrid) throws -> [Int8] {
        let w = capture.width, h = capture.height
        guard w > 0, h > 0, rgba.count == w * h * 4, capture.fixedDepthCalibration == true,
              range.nearest > 0, range.farthest.isFinite, range.farthest >= range.nearest else {
            throw PhotoCheckError("半透明物体需要可用的已登记机位和实际距离范围。")
        }
        let front = UInt8(continuousCode(distance: range.nearest).rounded())
        let back = UInt8(continuousCode(distance: range.farthest).rounded())
        let dw = photoDepth.width, dh = photoDepth.height
        var resolved = [Int8](repeating: 0, count: dw * dh)
        for y in 0..<dh {
            for x in 0..<dw {
                var low = UInt8.max, high = UInt8.min
                // These are the real neighboring disparity cells used to
                // decide whether the photo's existing edge reconstruction
                // applies; no newly invented cutoff or blur of glass alpha.
                for row in max(0, y - 1)...min(dh - 1, y + 1) {
                    for col in max(0, x - 1)...min(dw - 1, x + 1) {
                        let code = photoDepth.code(displayX: col, displayY: row)!
                        low = min(low, code)
                        high = max(high, code)
                    }
                }
                if back > high { resolved[y * dw + x] = 1 }
                else if front <= low { resolved[y * dw + x] = -1 }
            }
        }
        return resolved
    }

    private static func ambiguousPhotoOrder() -> PhotoCheckError {
        PhotoCheckError("照片深度与半透明物体在同一处交错，无法保留正确透明度；"
            + "可调整物体前后位置，或导出未应用照片遮挡的普通透明 PNG。")
    }

    private func depthOrderedPreview(_ range: DepthRange, width: Int, height: Int,
                                     photoDepth: LinuxRelativeDisparityGrid) throws -> Data {
        let w = capture.width, h = capture.height
        guard width > 0, height > 0, width <= w, height <= h else {
            throw PhotoCheckError("遮挡预览与拍摄时的画幅不一致。")
        }
        let resolved = try photoDepthOrder(range, photoDepth)
        let dw = photoDepth.width, dh = photoDepth.height
        let depthX = (0..<w).map { (2 * $0 + 1) * dw / (2 * w) }
        var pixels = Data(count: width * height * 4)
        try rgba.withUnsafeBytes { (colors: UnsafeRawBufferPointer) in
            // A reduced preview must not hide an unresolved contributing
            // source pixel that would prevent the native-size export.
            for y in 0..<h {
                let depthRow = (2 * y + 1) * dh / (2 * h) * dw
                for x in 0..<w where colors[(y * w + x) * 4 + 3] != 0 {
                    if resolved[depthRow + depthX[x]] == 0 { throw Self.ambiguousPhotoOrder() }
                }
            }
            pixels.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                for y in 0..<height {
                    let ya = (4 * y + 1) * h / (4 * height), yb = (4 * y + 3) * h / (4 * height)
                    for x in 0..<width {
                        let xa = (4 * x + 1) * w / (4 * width), xb = (4 * x + 3) * w / (4 * width)
                        let target = (y * width + x) * 4
                        var sample = SIMD4<Int32>(repeating: 0)
                        for (px, py) in [(xa, ya), (xb, ya), (xa, yb), (xb, yb)] {
                            let row = (2 * py + 1) * dh / (2 * h) * dw
                            if resolved[row + depthX[px]] == 1 {
                                let index = (py * w + px) * 4
                                sample &+= SIMD4(Int32(colors[index]), Int32(colors[index + 1]),
                                                 Int32(colors[index + 2]), Int32(colors[index + 3]))
                            }
                        }
                        for channel in 0..<4 { out[target + channel] = UInt8((sample[channel] + 2) / 4) }
                    }
                }
            }
        }
        return pixels
    }

    private func writeDepthOrderedForeground(_ range: DepthRange, photoDepth: LinuxRelativeDisparityGrid,
                                             to destination: URL) throws -> [String: Any] {
        let w = capture.width, h = capture.height
        let dw = photoDepth.width, dh = photoDepth.height
        let resolved = try photoDepthOrder(range, photoDepth)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw PhotoCheckError("无法准备登记物体透明层。")
        }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var shown = 0, hidden = 0
        var line = Data(count: w * 4)
        try rgba.withUnsafeBytes { (colors: UnsafeRawBufferPointer) in
            for y in 0..<h {
                let depthY = (2 * y + 1) * dh / (2 * h)
                try line.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
                    for x in 0..<w {
                        let at = x * 4, source = (y * w + x) * 4, alpha = Int(colors[source + 3])
                        pixels.storeBytes(of: UInt32(0), toByteOffset: at, as: UInt32.self)
                        if alpha == 0 { continue }
                        let depthX = (2 * x + 1) * dw / (2 * w)
                        switch resolved[depthY * dw + depthX] {
                        case 1:
                            for c in 0..<3 {
                                pixels[at + c] = UInt8(min(255, (Int(colors[source + c]) * 255 + alpha/2)/alpha))
                            }
                            pixels[at + 3] = UInt8(alpha)
                            shown += 1
                        case -1:
                            hidden += 1
                        default:
                            throw Self.ambiguousPhotoOrder()
                        }
                    }
                }
                try file.write(contentsOf: line)
            }
        }
        return ["publicFrame": [w, h], "scenePixels": shown, "sceneHidden": hidden]
    }

    /// A colour-only JPEG can show a translucent object when its entire
    /// contribution lies on one side of the photo for that ray. This does
    /// not supply, approximate, or change any depth channel.
    func registeredSDRBlend(_ frame: inout [Float], width: Int, height: Int,
                            photoDepth: LinuxRelativeDisparityGrid) throws
        -> (scenePixels: Int, hiddenScenePixels: Int, partialEdgePixels: Int) {
        guard let range = capture.foregroundDepthRange else {
            let opaque = try registeredBlend(&frame, width: width, height: height, photoDepth: photoDepth)
            return (opaque.scenePixels, opaque.hiddenScenePixels, opaque.partialEdgePixels)
        }
        guard (width, height) == (capture.width, capture.height) else {
            throw PhotoCheckError("半透明物体彩色与原照片画幅不一致。")
        }
        let dw = photoDepth.width, dh = photoDepth.height
        let resolved = try photoDepthOrder(range, photoDepth)
        let columns = (0..<width).map { (2 * $0 + 1) * dw / (2 * width) }
        var visible = 0, hidden = 0, partial = 0
        try rgba.withUnsafeBytes { (colors: UnsafeRawBufferPointer) in
            for y in 0..<height {
                let row = (2 * y + 1) * dh / (2 * height) * dw
                for x in 0..<width {
                    let pixel = y * width + x, at = pixel * 4
                    let opacity = Int(colors[at + 3])
                    if opacity == 0 { continue }
                    switch resolved[row + columns[x]] {
                    case -1:
                        hidden += 1
                    case 1:
                        let a = Float(opacity) / 255
                        func linear(_ c: Int) -> Float {
                            Self.linearLight[min(255, (Int(colors[at+c])*255 + opacity/2)/opacity)]
                        }
                        Self.compositeSRGB(&frame, at: pixel * 3, r: linear(0), g: linear(1), b: linear(2), alpha: a)
                        visible += 1
                        if opacity < 255 { partial += 1 }
                    default:
                        throw Self.ambiguousPhotoOrder()
                    }
                }
            }
        }
        return (visible, hidden, partial)
    }

    @inline(__always)
    private static func compositeSRGB(_ frame: inout [Float], at: Int,
                                      r: Float, g: Float, b: Float, alpha: Float) {
        frame[at] = frame[at]*(1-alpha)+(0.822462*r+0.177538*g)*alpha
        frame[at+1] = frame[at+1]*(1-alpha)+(0.033194*r+0.966806*g)*alpha
        frame[at+2] = frame[at+2]*(1-alpha)+(0.017083*r+0.072397*g+0.910520*b)*alpha
    }

    func registeredBlend(_ frame: inout [Float], width: Int, height: Int,
                         photoDepth: LinuxRelativeDisparityGrid) throws -> Result {
        guard width == capture.width, height == capture.height,
              rgba.count == width*height*4, cameraZ.count == rgba.count else {
            throw PhotoCheckError("物体的首击深度和彩色未与照片登记在同一个画幅。")
        }
        let lut=Self.linearLight
        let depthWidth=photoDepth.width, depthHeight=photoDepth.height
        let rotated=photoDepth.displayOrientation == .right
        let photo=photoDepth.displayRaster()
        var result=photoDepth.editedSourceRaster
        var visible=0, hidden=0, partialEdge=0
        rgba.withUnsafeBytes { (colors:UnsafeRawBufferPointer) in
            cameraZ.withUnsafeBytes { (distances:UnsafeRawBufferPointer) in
                silhouette.withUnsafeBytes { (rays:UnsafeRawBufferPointer) in
                    var edge=0
                    func edgeIndex() -> Int {
                        edge<rays.count ? Int(UInt32(littleEndian:rays.loadUnaligned(fromByteOffset:edge,as:UInt32.self))) : -1
                    }
                    var next=edgeIndex()
                    for y in 0..<height {
                        let dy=(2*y+1)*depthHeight/(2*height)
                        for x in 0..<width {
                            let i=y*width+x, a=Int(colors[i*4+3])
                            let isEdge=i==next
                            guard a>0 || isEdge else { continue }
                            let dx=(2*x+1)*depthWidth/(2*width)
                            var occlusion=1.0
                            if a>0 {
                                let continuous=continuousCode(distances,i)
                                let (center,hard)=photoOcclusion(continuous,photoDepth:photoDepth,x:x,y:y,dx:dx,dy:dy,
                                    actorSlope:{ actorSlope(colors,distances,x:x,y:y,center:continuous) })
                                occlusion=center
                                if hard { hidden += 1 } else { visible += 1 }
                                if occlusion>0 && occlusion<1 { partialEdge+=1 }
                            }
                            if isEdge {
                                blendSilhouette(&frame,rays,edge,x:x,y:y,dx:dx,dy:dy,lut:lut,photoDepth:photoDepth)
                                edge+=Self.silhouetteStride
                                next=edgeIndex()
                                continue
                            }
                            guard a>0 && occlusion<1 else { continue }
                            // EGL exposes premultiplied sRGB; recover straight RGB
                            // before transfer decoding and restore alpha in linear P3.
                            func linear(_ position: Int)->Float {
                                lut[min(255,(Int(colors[i*4+position])*255+a/2)/a)]
                            }
                            let r=linear(0),g=linear(1),b=linear(2), alpha=(Float(a)/255)*Float(1-occlusion)
                            Self.compositeSRGB(&frame, at: i*3, r: r, g: g, b: b, alpha: alpha)
                        }
                    }
                }
                // Native auxiliary updates use the same relative first hit at
                // each original disparity cell center, not color alpha alone.
                result.withUnsafeMutableBytes { (depth:UnsafeMutableRawBufferPointer) in
                    for dy in 0..<depthHeight {
                        for dx in 0..<depthWidth {
                            let px=(2*dx+1)*width/(2*depthWidth), py=(2*dy+1)*height/(2*depthHeight)
                            let at=py*width+px
                            guard colors[at*4+3]==255 else { continue }
                            let candidate=UInt8(continuousCode(distances,at).rounded())
                            guard candidate>photo[dy*depthWidth+dx] else { continue }
                            let raw=rotated ? (photoDepth.sourceHeight-1-dx)*photoDepth.sourceWidth+dy : dy*depthWidth+dx
                            depth[raw]=candidate
                        }
                    }
                }
            }
        }
        return Result(scenePixels:visible,hiddenScenePixels:hidden,partialEdgePixels:partialEdge,composedSourceDepth:result)
    }
}
#endif
