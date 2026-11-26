import CoreGraphics
import Foundation
import simd

struct PhotoLighting: Equatable, Sendable {
    // Relative position in the oriented image, measured from the upper left.
    var source: SIMD2<Double>
    var keyColor: SIMD3<Double>
    var fillColor: SIMD3<Double>
    var fillFraction: Double
    // A user-confirmed horizontal surface-to-light direction in workspace X/Z.
    var groundDirection: SIMD2<Double>? = nil

    private static let luminance = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    private struct Sample {
        let color: SIMD3<Double>
        let coverage: Double
        var brightness: Double { simd_dot(color, PhotoLighting.luminance) }
    }

    func clamped() -> Self? {
        guard source.indices.allSatisfy({ source[$0].isFinite }),
              keyColor.indices.allSatisfy({ keyColor[$0].isFinite && fillColor[$0].isFinite }),
              fillFraction.isFinite,
              groundDirection.map({ Self.unitGroundDirection($0) != nil }) != false else { return nil }
        return Self(source: simd_clamp(source, .zero, .init(repeating: 1)),
                    keyColor: simd_clamp(keyColor, .zero, .init(repeating: 1)),
                    fillColor: simd_clamp(fillColor, .zero, .init(repeating: 1)),
                    fillFraction: min(1, max(0, fillFraction)), groundDirection: groundDirection)
    }

    static func unitGroundDirection(_ vector: SIMD2<Double>) -> SIMD2<Double>? {
        guard vector.x.isFinite, vector.y.isFinite else { return nil }
        let scale = simd_reduce_max(simd_abs(vector))
        guard scale > 0 else { return nil }
        return simd_normalize(vector / scale)
    }

    static func estimate(from image: CGImage) -> Self? {
        let scale = min(1, 80 / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let thumbnail = try? RGBAImage(image, width: width, height: height) else { return nil }
        let samples: [Sample] = (0..<(width * height)).map { index in
            let pixel = thumbnail[index]
            guard pixel.w > 0 else { return Sample(color: .zero, coverage: 0) }
            let rgb = SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z)) / Double(pixel.w)
            return Sample(color: linearRGB(rgb), coverage: Double(pixel.w) / 255)
        }
        let brightness = samples.filter { $0.coverage >= 0.5 }.map(\.brightness).sorted()
        guard let last = brightness.indices.last else { return nil }
        let low = brightness[last / 4]
        let high = brightness[last * 98 / 100]
        guard high > low else { return nil }

        // Work from relative luminance. Capping the upper tail keeps isolated clipped peaks
        // from dominating an otherwise broad highlight.
        let cutoff = (low + high) / 2
        var weights = samples.map { max(0, min(high, $0.brightness) - cutoff) * $0.coverage * $0.coverage }
        var brightest = 0.0
        var keyPosition = SIMD2<Double>.zero
        var keyRGB = SIMD3<Double>.zero
        for start in weights.indices where weights[start] > 0 {
            var pending = [start]
            var strength = 0.0
            var position = SIMD2<Double>.zero
            var color = SIMD3<Double>.zero
            while let index = pending.popLast() {
                let weight = weights[index]
                guard weight > 0 else { continue }
                weights[index] = 0
                let (row, column) = index.quotientAndRemainder(dividingBy: width)
                strength += weight
                position += weight * SIMD2((Double(column) + 0.5) / Double(width),
                                           (Double(row) + 0.5) / Double(height))
                color += weight * samples[index].color
                if column > 0, weights[index - 1] > 0 { pending.append(index - 1) }
                if column + 1 < width, weights[index + 1] > 0 { pending.append(index + 1) }
                if row > 0, weights[index - width] > 0 { pending.append(index - width) }
                if row + 1 < height, weights[index + width] > 0 { pending.append(index + width) }
            }
            if strength > brightest {
                brightest = strength
                keyPosition = position / strength
                keyRGB = color / strength
            }
        }
        guard brightest > 0 else { return nil }

        var ambient = SIMD3<Double>.zero
        for sample in samples {
            let scale = min(1, cutoff / max(cutoff, sample.brightness))
            ambient += sample.color * (sample.coverage * scale)
        }
        let contrast = (high - low) / high
        return Self(source: keyPosition, keyColor: swatch(keyRGB), fillColor: swatch(ambient),
                    fillFraction: 0.38 + 0.50 * (1 - contrast))
    }

    private static func swatch(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let maximum = simd_reduce_max(color)
        guard maximum > 0 else { return .init(repeating: 1) }
        let relative = color / maximum
        return SIMD3(srgb(relative.x), srgb(relative.y), srgb(relative.z))
    }

    static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    static func srgb(_ value: Double) -> Double {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    private static func linearRGB(_ srgb: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(linear(srgb.x), linear(srgb.y), linear(srgb.z))
    }

    struct Shading: Sendable {
        let direction: SIMD3<Double>
        let worldDirection: SIMD3<Double>
        private let key: SIMD3<Double>
        private let fill: SIMD3<Double>
        private static let byteToLinear = (0...255).map { PhotoLighting.linear(Double($0) / 255) }

        init(_ settings: PhotoLighting, camera: PhotoCameraGeometry) {
            let offset = (settings.source * camera.dimensions - camera.center) / camera.focal
            // The photo supplies an image offset. The camera-facing component is a lighting prior.
            let estimated = simd_normalize(SIMD3(offset.x, -offset.y, -0.55))
            let world = simd_normalize(estimated.x * camera.right + estimated.y * camera.up + estimated.z * camera.forward)
            if let heading = settings.groundDirection.flatMap(PhotoLighting.unitGroundDirection) {
                let horizontal = sqrt(max(0, 1 - world.y * world.y))
                let corrected = SIMD3(horizontal * heading.x, world.y, horizontal * heading.y)
                worldDirection = corrected
                direction = camera.viewPoint(corrected)
            } else {
                direction = estimated
                worldDirection = world
            }
            key = Self.tint(settings.keyColor, amount: 0.52) * (1 - settings.fillFraction)
            fill = Self.tint(settings.fillColor, amount: 0.22) * settings.fillFraction
        }

        private static func tint(_ color: SIMD3<Double>, amount: Double) -> SIMD3<Double> {
            let linear = PhotoLighting.linearRGB(color)
            let brightness = simd_dot(linear, PhotoLighting.luminance)
            guard brightness > 0 else { return .zero }
            let relative = linear / brightness
            return simd_min(.init(repeating: 1.8), (1 - amount) + amount * relative)
        }

        var hasKeyLight: Bool { simd_reduce_max(key) > 0 }

        func color(_ surface: SIMD4<UInt8>, facing normal: SIMD3<Double>, keyTransmission: SIMD3<Double> = .one) -> SIMD4<UInt8> {
            let albedo = SIMD3(Self.byteToLinear[Int(surface.x)], Self.byteToLinear[Int(surface.y)],
                               Self.byteToLinear[Int(surface.z)])
            let rgb = linearColor(albedo, facing: normal, keyTransmission: keyTransmission)
            return [Self.channel(rgb.x), Self.channel(rgb.y), Self.channel(rgb.z), .max]
        }

        func linearColor(_ albedo: SIMD3<Double>, facing normal: SIMD3<Double>, keyTransmission: SIMD3<Double> = .one) -> SIMD3<Double> {
            let light = fill + key * max(0, simd_dot(normal, direction)) * keyTransmission
            return simd_clamp(albedo * light, .zero, .init(repeating: 1))
        }

        func shadowMultiplier(facing normal: SIMD3<Double>) -> SIMD3<Double> {
            let lit = fill + key * max(0, simd_dot(normal, direction))
            return SIMD3(lit.x > 0 ? fill.x / lit.x : 1,
                         lit.y > 0 ? fill.y / lit.y : 1,
                         lit.z > 0 ? fill.z / lit.z : 1)
        }

        func studioReflection(towards reflected: SIMD3<Double>) -> SIMD3<Double> {
            key * Self.softboxProfile(simd_dot(reflected, direction))
        }

        static func softboxProfile(_ alignment: Double) -> Double {
            3.8 * pow(min(1, max(0, alignment)), 22)
        }

        private static func channel(_ linear: Double) -> UInt8 {
            UInt8((255 * PhotoLighting.srgb(linear)).rounded())
        }
    }
}
