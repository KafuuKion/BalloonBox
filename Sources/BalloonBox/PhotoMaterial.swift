import CoreGraphics
import Foundation
import ImageIO
import simd

final class PhotoTextureImage: Sendable, Equatable {
    private let source: CGImage
    private let rgba: Data
    private let stride: Int
    private let premultiplied: Bool

    var width: Int { source.width }
    var height: Int { source.height }

    init(data: Data, reserveBytes: (Int) throws -> Void = { _ in }) throws {
        guard let decoder = CGImageSourceCreateWithData(data as CFData, nil),
              let source = CGImageSourceCreateImageAtIndex(decoder, 0, nil), source.width > 0, source.height > 0 else {
            throw PhotoCheckError("无法解码VRM的嵌入纹理。")
        }
        let (packedRow, rowOverflow) = source.width.multipliedReportingOverflow(by: 4)
        let (bufferSize, bufferOverflow) = max(packedRow, source.bytesPerRow).multipliedReportingOverflow(by: source.height)
        guard !rowOverflow, !bufferOverflow else { throw PhotoCheckError("此VRM的纹理尺寸过大。") }
        try reserveBytes(bufferSize)
        self.source = source
        let byteOrder = source.bitmapInfo.intersection(.byteOrderMask)
        if source.bitsPerComponent == 8, source.bitsPerPixel == 32, source.alphaInfo == .last,
           byteOrder == .byteOrderDefault || byteOrder == .byteOrder32Big,
           source.colorSpace?.model == .rgb,
           let bytes = source.dataProvider?.data, CFDataGetLength(bytes) / source.height >= source.bytesPerRow {
            // Keep straight RGB even where alpha is zero. OPAQUE materials still use these texels.
            rgba = bytes as Data
            stride = source.bytesPerRow
            premultiplied = false
        } else {
            rgba = Data(try RGBAImage(source).bytes)
            stride = source.width * 4
            premultiplied = true
        }
    }

    init?(width: Int, height: Int, straightRGBA: Data) {
        let row = width * 4
        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.last.rawValue
        guard let provider = CGDataProvider(data: straightRGBA as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: row, space: space, bitmapInfo: CGBitmapInfo(rawValue: bitmap),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        source = image
        rgba = straightRGBA
        stride = row
        premultiplied = false
    }

    func colorImage() throws -> CGImage {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(source.alphaInfo) { return source }
        var colors = rgba
        if premultiplied {
            colors.withUnsafeMutableBytes { buffer in
                let bytes = buffer.bindMemory(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        let i = y * stride + x * 4
                        let alpha = Int(bytes[i + 3])
                        guard alpha > 0, alpha < 255 else { continue }
                        for channel in 0..<3 {
                            bytes[i + channel] = UInt8(min(255, (Int(bytes[i + channel]) * 255 + alpha / 2) / alpha))
                        }
                    }
                }
            }
        }
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: colors as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("无法创建VRM的底色纹理。")
        }
        return image
    }

    func opacityImage(cutout: (factor: Float, cutoff: Float)? = nil) throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let alpha = rgba[y * stride + x * 4 + 3]
                if let cutout {
                    pixels[y * width + x] = Float(alpha) * (cutout.factor / 255) >= cutout.cutoff ? 255 : 0
                } else {
                    pixels[y * width + x] = alpha
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("无法创建VRM的透明度纹理。")
        }
        return image
    }

    func emissionImage(factor: SIMD3<Float>) throws -> CGImage {
        if factor == .one { return try colorImage() }
        // An MToon 0.x HDR emission color can exceed 1. This 8-bit texture keeps its displayable part.
        let encoded = PhotoMaterial.linearBytes.map { linear in
            SIMD3<UInt8>((0..<3).map {
                UInt8((255 * min(1, PhotoLighting.srgb(Double(linear * factor[$0])))).rounded())
            })
        }
        let row = width * 4
        var colors = Data(count: row * height)
        colors.withUnsafeMutableBytes { data in
            let bytes = data.bindMemory(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let rgb = straightRGB(at: y * stride + x * 4)
                    let offset = y * row + x * 4
                    bytes[offset] = encoded[Int(rgb.x)].x
                    bytes[offset + 1] = encoded[Int(rgb.y)].y
                    bytes[offset + 2] = encoded[Int(rgb.z)].z
                }
            }
        }
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: colors as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: row, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw PhotoCheckError("无法创建VRM的自发光纹理。")
        }
        return image
    }

    static func == (lhs: PhotoTextureImage, rhs: PhotoTextureImage) -> Bool { lhs === rhs }

    /// Tightly packed straight-alpha RGBA bytes with the same colour decode as `texel`, for a GPU texture.
    func straightRGBABytes() -> [UInt8] {
        let (width, height) = (self.width, self.height)
        var output = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeBytes { source in
            let bytes = source.bindMemory(to: UInt8.self)
            output.withUnsafeMutableBufferPointer { target in
                for y in 0..<height {
                    for x in 0..<width {
                        let i = y * stride + x * 4, o = (y * width + x) * 4
                        let alpha = bytes[i + 3]
                        var rgb = SIMD3(bytes[i], bytes[i + 1], bytes[i + 2])
                        if premultiplied && alpha > 0 && alpha < 255 {
                            let decoded = simd_min(.init(repeating: 255), SIMD3<Float>(rgb) * (255 / Float(alpha)))
                            rgb = SIMD3<UInt8>(decoded.rounded(.toNearestOrAwayFromZero))
                        }
                        target[o] = rgb.x
                        target[o + 1] = rgb.y
                        target[o + 2] = rgb.z
                        target[o + 3] = alpha
                    }
                }
            }
        }
        return output
    }

    fileprivate func texel(x: Int, y: Int) -> SIMD4<Float> {
        let i = y * stride + x * 4
        let rgb = straightRGB(at: i)
        return [PhotoMaterial.linearBytes[Int(rgb.x)], PhotoMaterial.linearBytes[Int(rgb.y)],
                PhotoMaterial.linearBytes[Int(rgb.z)], Float(rgba[i + 3]) / 255]
    }

    /// Stored values of a data texture, without the sRGB decode of a color texture.
    fileprivate func dataTexel(x: Int, y: Int) -> SIMD4<Float> {
        let i = y * stride + x * 4
        let rgb = SIMD3<Float>(straightRGB(at: i)) / 255
        return SIMD4(rgb, Float(rgba[i + 3]) / 255)
    }

    private func straightRGB(at i: Int) -> SIMD3<UInt8> {
        let alpha = rgba[i + 3]
        let rgb = SIMD3(rgba[i], rgba[i + 1], rgba[i + 2])
        if premultiplied && alpha > 0 && alpha < 255 {
            let decoded = simd_min(.init(repeating: 255), SIMD3<Float>(rgb) * (255 / Float(alpha)))
            return SIMD3<UInt8>(decoded.rounded(.toNearestOrAwayFromZero))
        }
        return rgb
    }
}

/// glTF `KHR_texture_transform`: uv' = T * R * S * uv, with the spec's rotation matrix [[cos, sin], [-sin, cos]]
/// (counter-clockwise in UV space, where V points down). Stored as the two rows (a, b, tx) and (c, d, ty).
struct PhotoTextureTransform: Equatable, Sendable {
    var rows: (SIMD3<Float>, SIMD3<Float>)
    static let identity = PhotoTextureTransform(rows: (SIMD3(1, 0, 0), SIMD3(0, 1, 0)))

    init(rows: (SIMD3<Float>, SIMD3<Float>)) { self.rows = rows }
    init(offset: SIMD2<Float>, rotation: Float, scale: SIMD2<Float>) {
        let c = cos(rotation), s = sin(rotation)
        rows = (SIMD3(c * scale.x, s * scale.y, offset.x), SIMD3(-s * scale.x, c * scale.y, offset.y))
    }

    static func == (a: Self, b: Self) -> Bool { a.rows.0 == b.rows.0 && a.rows.1 == b.rows.1 }

    func apply(_ uv: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(rows.0.x * uv.x + rows.0.y * uv.y + rows.0.z, rows.1.x * uv.x + rows.1.y * uv.y + rows.1.z)
    }
}

struct PhotoTexture: Equatable, Sendable {
    enum Wrap: Equatable, Sendable { case clamped, mirrored, repeated }
    enum Filter: Equatable, Sendable { case nearest, linear }

    let image: PhotoTextureImage
    var texCoord = 0
    var wrapS = Wrap.repeated
    var wrapT = Wrap.repeated
    var filter = Filter.linear
    /// Applied to every UV before wrapping, so each UV-sampled texture gets it in the two sampling functions below.
    var transform = PhotoTextureTransform.identity

    func sample(_ coordinates: SIMD2<Float>, transformed: Bool = false) -> SIMD4<Float> {
        let uv = transformed || transform == .identity ? coordinates : transform.apply(coordinates)
        guard uv.x.isFinite, uv.y.isFinite else { return .one }
        let dimensions = SIMD2(Float(image.width), Float(image.height))
        let point = SIMD2(Self.wrap(uv.x, mode: wrapS), Self.wrap(uv.y, mode: wrapT)) * dimensions
        if filter == .nearest {
            return image.texel(x: min(image.width - 1, Int(point.x)), y: min(image.height - 1, Int(point.y)))
        }
        let position = point - 0.5
        let lower = position.rounded(.down)
        let fraction = position - lower
        let x = Int(lower.x), y = Int(lower.y)
        let left = Self.address(x, count: image.width, mode: wrapS)
        let right = Self.address(x + 1, count: image.width, mode: wrapS)
        let top = Self.address(y, count: image.height, mode: wrapT)
        let bottom = Self.address(y + 1, count: image.height, mode: wrapT)
        let a = simd_mix(image.texel(x: left, y: top), image.texel(x: right, y: top), .init(repeating: fraction.x))
        let b = simd_mix(image.texel(x: left, y: bottom), image.texel(x: right, y: bottom), .init(repeating: fraction.x))
        return simd_mix(a, b, .init(repeating: fraction.y))
    }

    /// Samples a non-color texture, such as an outline width mask, at its stored values.
    func sampleData(_ coordinates: SIMD2<Float>, transformed: Bool = false) -> SIMD4<Float> {
        let uv = transformed || transform == .identity ? coordinates : transform.apply(coordinates)
        guard uv.x.isFinite, uv.y.isFinite else { return .one }
        let dimensions = SIMD2(Float(image.width), Float(image.height))
        let point = SIMD2(Self.wrap(uv.x, mode: wrapS), Self.wrap(uv.y, mode: wrapT)) * dimensions
        if filter == .nearest {
            return image.dataTexel(x: min(image.width - 1, Int(point.x)), y: min(image.height - 1, Int(point.y)))
        }
        let position = point - 0.5
        let lower = position.rounded(.down)
        let fraction = position - lower
        let x = Int(lower.x), y = Int(lower.y)
        let left = Self.address(x, count: image.width, mode: wrapS)
        let right = Self.address(x + 1, count: image.width, mode: wrapS)
        let top = Self.address(y, count: image.height, mode: wrapT)
        let bottom = Self.address(y + 1, count: image.height, mode: wrapT)
        let a = simd_mix(image.dataTexel(x: left, y: top), image.dataTexel(x: right, y: top), .init(repeating: fraction.x))
        let b = simd_mix(image.dataTexel(x: left, y: bottom), image.dataTexel(x: right, y: bottom), .init(repeating: fraction.x))
        return simd_mix(a, b, .init(repeating: fraction.y))
    }

    private static func wrap(_ value: Float, mode: Wrap) -> Float {
        switch mode {
        case .clamped: return min(1, max(0, value))
        case .repeated: return value - value.rounded(.down)
        case .mirrored:
            let phase = value / 2
            return 1 - abs(2 * (phase - phase.rounded(.down)) - 1)
        }
    }

    private static func address(_ index: Int, count: Int, mode: Wrap) -> Int {
        if mode == .repeated {
            if index < 0 { return count - 1 }
            if index == count { return 0 }
            return index
        }
        return min(count - 1, max(0, index))
    }
}

struct PhotoMaterial: Equatable, Sendable {
    enum AlphaMode: Equatable, Sendable { case opaque, mask, blend }

    struct Toon: Equatable, Sendable {
        struct UVAnimation: Equatable, Sendable {
            /// Scroll (U-right, V-down) and rotation (radians per second).
            let speed: SIMD3<Float>
            let mask: PhotoTexture?
            let legacy: Bool

            func displacement(at seconds: Double) -> SIMD3<Float> {
                let offset = SIMD3<Double>(speed) * seconds
                guard offset.indices.allSatisfy({ abs(offset[$0]) <= Double(Float.greatestFiniteMagnitude) }) else { return .zero }
                return SIMD3<Float>(offset)
            }

            func weight(at maskUV: SIMD2<Float>?) -> Float {
                guard let mask, let maskUV else { return 1 }
                let pixel = mask.sampleData(maskUV)
                return legacy ? pixel.x : pixel.z
            }

            /// Legacy applies the main texture transform first, then scroll and rotation. VRM 1.0 rotates,
            /// scrolls, and finally applies the individual texture's static transform.
            func coordinates(_ uv: SIMD2<Float>, transform: PhotoTextureTransform, displacement: SIMD3<Float>,
                             weight: Float) -> (SIMD2<Float>, Bool) {
                guard weight != 0 else { return (uv, false) }
                let scroll = SIMD2(displacement.x, displacement.y) * weight
                var moved = legacy ? transform.apply(uv) : uv
                if legacy { moved += scroll }
                let angle = displacement.z * weight
                if angle != 0 {
                    let c = cos(angle), s = sin(angle)
                    let p = moved - 0.5
                    moved = SIMD2(c * p.x + s * p.y, -s * p.x + c * p.y) + 0.5
                }
                if !legacy { moved += scroll }
                return (moved, legacy)
            }
        }

        struct ShadingMap: Equatable, Sendable {
            enum Mode: Equatable, Sendable { case shift, legacyGrade }

            let texture: PhotoTexture
            let mode: Mode
            let strength: Float
        }

        var shadeColorFactor: SIMD3<Float> = .zero
        var shadeTexture: PhotoTexture? = nil
        var shift: Float = 0
        var shadingMap: ShadingMap? = nil
        var toony: Float = 0.9
        /// VRM 1.0 `giEqualizationFactor` (default 0.9), or `clamp(1 - _IndirectLightIntensity, 0, 1)` for 0.x.
        var giEqualization: Float = 0.9
        /// VRM 0.x `_LightColorAttenuation` (default 0), desaturating light colour toward luminance.
        var lightColorAttenuation: Float = 0
        var matcap: MatCap? = nil
        var rim: Rim? = nil
        var writesTransparentDepth = false
        var transparentRenderQueue: Int? = nil
        var uvAnimation: UVAnimation? = nil
    }

    struct MatCap: Equatable, Sendable {
        let texture: PhotoTexture
        /// Linear RGB multiplier: VRM 1.0 `matcapFactor`, white for MToon 0.x `_SphereAdd`.
        var factor: SIMD3<Float> = .one
        /// 0.5 maps the view-space normal disc to the whole texture (MToon 0.x); VRM 1.0 uses 0.495.
        var uvScale: Float = 0.5

        func radiance(normal: SIMD3<Double>, towardsEye: SIMD3<Double>) -> SIMD3<Float> {
            // In camera space +Y is camera up and +Z points into the scene.
            let horizontal = SIMD3(-towardsEye.z, 0, towardsEye.x)
            guard simd_length_squared(horizontal) > 0 else { return .zero }
            let right = simd_normalize(horizontal)
            let up = simd_cross(right, simd_normalize(towardsEye))
            // Legacy MToon samples with the origin at the bottom. Embedded images start at the top.
            let uv = SIMD2(Float(simd_dot(right, normal)), -Float(simd_dot(up, normal))) * uvScale + 0.5
            let texel = texture.sample(uv)
            return SIMD3(texel.x, texel.y, texel.z) * factor
        }
    }

    /// MToon parametric rim lighting with its mask and lighting mix.
    struct Rim: Equatable, Sendable {
        /// Linear RGB.
        var color: SIMD3<Float> = .zero
        var fresnelPower: Float = 5
        var lift: Float = 0
        /// sRGB mask multiplied into the rim, read with its own texture coordinates.
        var texture: PhotoTexture? = nil
        /// 0 adds the rim as it is, 1 multiplies it by the light the renderer applies to the surface colour.
        var lightingMix: Float = 1
        /// VRM 1.0 adds the MatCap into the rim before the mask and lighting mix. MToon 0.x adds it on its own.
        var includesMatcap = true
    }

    struct Attributes {
        let mesh: PhotoMesh
        let indices: SIMD3<UInt32>
        let weights: SIMD3<Float>

        fileprivate func uv(_ set: Int) -> SIMD2<Float>? {
            guard let coords = mesh.texcoords[set] else { return nil }
            return coords[Int(indices.x)] * weights.x + coords[Int(indices.y)] * weights.y + coords[Int(indices.z)] * weights.z
        }

        fileprivate var tint: SIMD4<Float> {
            guard let colors = mesh.vertexColors else { return .one }
            return colors[Int(indices.x)] * weights.x + colors[Int(indices.y)] * weights.y + colors[Int(indices.z)] * weights.z
        }
    }

    struct Emission: Equatable, Sendable {
        let factor: SIMD3<Float>
        let texture: PhotoTexture?
    }

    /// A glTF tangent-space normal map: OpenGL convention (+Y towards the top of the image), stored values read as
    /// data, X and Y multiplied by `scale`. VRM 1.0 `normalTexture`; MToon 0.x `_BumpMap` and `_BumpScale`.
    struct NormalMap: Equatable, Sendable {
        let texture: PhotoTexture
        var scale: Float = 1
    }

    /// MToon's outline pass: the same mesh pushed out along its normals, drawn with front faces culled.
    struct Outline: Equatable, Sendable {
        enum Width: Equatable, Sendable {
            /// Metres along the surface normal.
            case world(Float)
            /// A fraction of the image height. MToon 0.x thins the outline beyond its scaled maximum distance.
            case screen(Float, scaledMaxDistance: Float?)
        }

        var width: Width
        var widthTexture: PhotoTexture? = nil
        /// MToon 0.x reads the red channel of its width texture, VRM 1.0 the green.
        var widthChannel = 1
        /// Linear RGB.
        var color: SIMD3<Float>
        /// 0 keeps the outline colour, 1 multiplies it by the lit surface colour.
        var lightingMix: Float

        func radiance(lit: SIMD3<Float>) -> SIMD3<Float> {
            color * simd_mix(SIMD3<Float>(repeating: 1), lit, SIMD3<Float>(repeating: lightingMix))
        }
    }

    var baseColorFactor: SIMD4<Float> = .one
    var baseColorTexture: PhotoTexture? = nil
    var alphaMode: AlphaMode = .opaque
    var alphaCutoff: Float = 0.5
    var doubleSided = false
    var toon: Toon? = nil
    var emission: Emission? = nil
    var outline: Outline? = nil
    var normalMap: NormalMap? = nil
    /// Set only on the hull generated for `outline`. The renderers color it with the outline and do not let it cast shadows.
    var isOutlineHull = false
    /// A sampled character frame. The model material starts at zero.
    var uvDisplacement: SIMD3<Float> = .zero

    var authorTransparentDepthQueue: Int? {
        toon?.writesTransparentDepth == true ? toon?.transparentRenderQueue : nil
    }

    var textureCoordinateSets: [Int] { [baseColorTexture?.texCoord, toon?.shadeTexture?.texCoord].compactMap { $0 } }

    fileprivate static let linearBytes = (0...255).map { Float(PhotoLighting.linear(Double($0) / 255)) }

    func coversOpaqueSample(_ attributes: Attributes) -> Bool {
        switch alphaMode {
        case .opaque: return true
        case .blend: return false
        case .mask:
            let base = baseColor(texel(baseColorTexture, attributes), attributes: attributes)
            return base.w >= alphaCutoff
        }
    }

    func sample(attributes: Attributes, illumination: Float, brightness: Float) -> SIMD4<Float>? {
        sampleSurface(attributes: attributes, illumination: illumination, brightness: brightness)?.color
    }

    /// Evaluates the surface colour (`mix(shade, litColor, amount)` for MToon) together with its unshaded `baseRGB`
    /// (`litColor`), which MToon indirect GI multiplies.
    func sampleSurface(attributes: Attributes, illumination: Float, brightness: Float)
        -> (color: SIMD4<Float>, baseRGB: SIMD3<Float>)? {
        let baseTexel = texel(baseColorTexture, attributes)
        let base = baseColor(baseTexel, attributes: attributes)
        let opacity: Float
        switch alphaMode {
        case .opaque: opacity = 1
        case .mask:
            guard base.w >= alphaCutoff else { return nil }
            opacity = 1
        case .blend:
            guard base.w > 0 else { return nil }
            opacity = min(1, base.w)
        }
        let litColor = SIMD3(base.x, base.y, base.z)
        guard let toon else { return (SIMD4(litColor * brightness, opacity), litColor) }
        let shadeSample = toon.shadeTexture == baseColorTexture && toon.shadeTexture != nil ? baseTexel : texel(toon.shadeTexture, attributes)
        let shade = SIMD3(shadeSample.x, shadeSample.y, shadeSample.z) * toon.shadeColorFactor
        let feather = 1 - toon.toony
        var shifted = illumination + toon.shift
        if let map = toon.shadingMap, let uv = attributes.uv(map.texture.texCoord) {
            let (point, transformed) = textureCoordinates(uv, for: map.texture, attributes: attributes)
            let red = map.texture.sampleData(point, transformed: transformed).x
            switch map.mode {
            case .shift:
                shifted += red * map.strength
            case .legacyGrade:
                // MToon 0.x grades half-Lambert illumination before applying the shade bounds.
                // https://github.com/Santarh/MToon/blob/master/MToon/Resources/Shaders/MToonCore.cginc
                let grade = 1 - map.strength * (1 - red)
                shifted = (illumination + 1) * grade - 1 + toon.shift
            }
        }
        let amount = feather > 0 ? min(1, max(0, (shifted + feather) / (2 * feather))) : (shifted >= 0 ? 1 : 0)
        return (SIMD4(simd_mix(shade, litColor, .init(repeating: amount)), opacity), litColor)
    }

    func emittedRadiance(at attributes: Attributes) -> SIMD3<Float> {
        guard let emission else { return .zero }
        guard let texture = emission.texture else { return emission.factor }
        guard let uv = attributes.uv(texture.texCoord) else { return .zero }
        let (point, transformed) = textureCoordinates(uv, for: texture, attributes: attributes)
        let pixel = texture.sample(point, transformed: transformed)
        return emission.factor * SIMD3(pixel.x, pixel.y, pixel.z)
    }

    /// MToon's MatCap and rim lighting, added after lighting and emission. `normal` and `towardsEye` are in camera
    /// space; `light` is the factor the renderer applied to the lit surface colour (white where it applies none).
    func rimRadiance(at attributes: Attributes, normal: SIMD3<Double>, towardsEye: SIMD3<Double>,
                     light: SIMD3<Float>) -> SIMD3<Float> {
        guard let toon else { return .zero }
        let matcap = toon.matcap?.radiance(normal: normal, towardsEye: towardsEye) ?? .zero
        guard let rim = toon.rim else { return matcap }
        var term = rim.includesMatcap ? matcap : .zero
        if rim.color != .zero, simd_length_squared(towardsEye) > 0 {
            let facing = Float(simd_dot(normal, simd_normalize(towardsEye)))
            term += rim.color * pow(min(1, max(0, 1 - facing + rim.lift)), max(rim.fresnelPower, 0.00001))
        }
        if let texture = rim.texture {
            guard let uv = attributes.uv(texture.texCoord) else { return rim.includesMatcap ? .zero : matcap }
            let (point, transformed) = textureCoordinates(uv, for: texture, attributes: attributes)
            let mask = texture.sample(point, transformed: transformed)
            term *= SIMD3(mask.x, mask.y, mask.z)
        }
        term *= simd_mix(SIMD3<Float>(repeating: 1), light, SIMD3<Float>(repeating: rim.lightingMix))
        return rim.includesMatcap ? term : term + matcap
    }

    /// The shading normal `normalMap` gives a smooth unit `normal` with the interpolated glTF `tangent` (handedness
    /// in w), all in one space. Nil without a map, its texture coordinates or a tangent off the normal; outline hulls
    /// keep their normal.
    func mappedNormal(_ normal: SIMD3<Double>, tangent: SIMD4<Double>, attributes: Attributes) -> SIMD3<Double>? {
        guard let normalMap, !isOutlineHull, let uv = attributes.uv(normalMap.texture.texCoord) else { return nil }
        let along = SIMD3(tangent.x, tangent.y, tangent.z)
        let orthogonal = along - simd_dot(along, normal) * normal
        let length = simd_length(orthogonal)
        guard length > 0, length.isFinite else { return nil }
        let unitTangent = orthogonal / length
        let bitangent = simd_cross(normal, unitTangent) * (tangent.w < 0 ? -1 : 1)
        let (point, transformed) = textureCoordinates(uv, for: normalMap.texture, attributes: attributes)
        let stored = normalMap.texture.sampleData(point, transformed: transformed)
        let scale = Double(normalMap.scale)
        let mapped = unitTangent * ((Double(stored.x) * 2 - 1) * scale) + bitangent * ((Double(stored.y) * 2 - 1) * scale) +
            normal * (Double(stored.z) * 2 - 1)
        let mappedLength = simd_length(mapped)
        guard mappedLength > 0, mappedLength.isFinite else { return nil }
        return mapped / mappedLength
    }

    private func texel(_ texture: PhotoTexture?, _ attributes: Attributes) -> SIMD4<Float> {
        guard let texture, let uv = attributes.uv(texture.texCoord) else { return .one }
        let (point, transformed) = textureCoordinates(uv, for: texture, attributes: attributes)
        return texture.sample(point, transformed: transformed)
    }

    private func textureCoordinates(_ uv: SIMD2<Float>, for texture: PhotoTexture, attributes: Attributes)
        -> (SIMD2<Float>, Bool) {
        guard uvDisplacement != .zero, let animation = toon?.uvAnimation else { return (uv, false) }
        let weight = animation.weight(at: animation.mask.flatMap { attributes.uv($0.texCoord) })
        return animation.coordinates(uv, transform: texture.transform, displacement: uvDisplacement, weight: weight)
    }

    private func baseColor(_ texel: SIMD4<Float>, attributes: Attributes) -> SIMD4<Float> {
        texel * baseColorFactor * (toon == nil ? attributes.tint : .one)
    }

    static func premultiplied(_ straightLinear: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(SIMD3(straightLinear.x, straightLinear.y, straightLinear.z) * straightLinear.w, straightLinear.w)
    }

    static func linearPixel(_ premultipliedSRGB: SIMD4<UInt8>) -> SIMD4<Float> {
        let alpha = Float(premultipliedSRGB.w) / 255
        guard alpha > 0 else { return .zero }
        let pixel = SIMD3<Float>(SIMD3(premultipliedSRGB.x, premultipliedSRGB.y, premultipliedSRGB.z)) / Float(premultipliedSRGB.w)
        let linear = SIMD3(PhotoLighting.linear(Double(pixel.x)), PhotoLighting.linear(Double(pixel.y)),
                           PhotoLighting.linear(Double(pixel.z)))
        return SIMD4(SIMD3<Float>(linear) * alpha, alpha)
    }
}
