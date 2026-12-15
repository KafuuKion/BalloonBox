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

    // Relative illuminance of the estimated key, with SDR diffuse white at one.
    var keyExposure: Double = 1
    // Multiplier on the existing fill, independent of the key and fill balance.
    var fillGain: Double = 1
    // The estimated key and fill are the first two entries of the light list and can be switched off.
    var keyEnabled = true
    var fillEnabled = true
    // User lights after the estimated key and fill, in list order.
    var lights: [PhotoLight] = []

    private static let luminance = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    private struct Sample {
        let color: SIMD3<Double>
        let coverage: Double
        var brightness: Double { max(0, simd_dot(color, PhotoLighting.luminance)) }
    }

    func clamped() -> Self? {
        guard source.indices.allSatisfy({ source[$0].isFinite }),
              Self.validTint(keyColor), Self.validTint(fillColor),
              Self.validExposure(keyExposure), Self.validExposure(fillGain),
              fillFraction.isFinite, lights.allSatisfy(\.isValid), Set(lights.map(\.id)).count == lights.count,
              groundDirection.map({ Self.unitGroundDirection($0) != nil }) != false else { return nil }
        return Self(source: simd_clamp(source, .zero, .init(repeating: 1)),
                    keyColor: keyColor, fillColor: fillColor,
                    fillFraction: min(1, max(0, fillFraction)), groundDirection: groundDirection,
                    keyExposure: keyExposure, fillGain: fillGain, keyEnabled: keyEnabled, fillEnabled: fillEnabled,
                    lights: lights)
    }

    /// The estimated key and fill of `other` with this rig's added lights.
    func replacingEstimate(with other: Self) -> Self {
        var result = other
        result.lights = lights
        return result
    }

    // Wide-gamut picker colors can have negative or super-white extended sRGB coordinates.
    static func validTint(_ tint: SIMD3<Double>) -> Bool {
        tint.indices.allSatisfy { abs(linear(tint[$0])) <= Double(Float16.greatestFiniteMagnitude) }
    }

    static func validExposure(_ value: Double) -> Bool {
        value.isFinite && (0...Double(Float16.greatestFiniteMagnitude)).contains(value)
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
        guard let thumbnail = try? LinearPhotoImage(image, width: width, height: height) else { return nil }
        let samples: [Sample] = (0..<(width * height)).map { index in
            let pixel = thumbnail[index]
            guard pixel.w > 0, pixel.indices.allSatisfy({ pixel[$0].isFinite }) else { return Sample(color: .zero, coverage: 0) }
            let linearP3 = SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
            return Sample(color: SIMD3<Double>(LinearPhotoImage.toLinearSRGB(linearP3)), coverage: Double(pixel.w))
        }
        let brightness = samples.filter { $0.coverage >= 0.5 }.map(\.brightness).sorted()
        guard let last = brightness.indices.last else { return nil }
        let low = brightness[last / 4]
        let percentileHigh = brightness[last * 98 / 100]
        // Core Image carries decoded headroom through the float conversion.
        // A known SDR source can overshoot white during interpolation. Unknown
        // headroom (including scene-linear files) can still have real HDR.
        let allowsCompactHDR = image.contentHeadroom != 1
        let high = allowsCompactHDR
            ? max(percentileHigh, supportedHDRPeak(in: samples, width: width)) : percentileHigh
        guard high > low else { return nil }

        // Bound the HDR contribution as well as its weight: an isolated sample
        // must not re-enter at full intensity or tint through the region mean.
        let keyCeiling = max(1, high)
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
                let sample = samples[index]
                let colorScale = allowsCompactHDR && sample.brightness > keyCeiling
                    ? keyCeiling / sample.brightness : 1
                color += (weight * colorScale) * sample.color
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
                    fillFraction: 0.38 + 0.50 * (1 - contrast),
                    keyExposure: max(1, simd_dot(keyRGB, luminance)))
    }

    private static func supportedHDRPeak(in samples: [Sample], width: Int) -> Double {
        // A compact highlight can occupy less than the percentile's upper tail.
        // Use shared luminance above reference white in adjacent covered samples.
        func luminance(at index: Int) -> Double {
            let sample = samples[index]
            return sample.coverage >= 0.5 ? sample.brightness : 0
        }

        var peak = 0.0
        for index in samples.indices {
            let value = luminance(at: index)
            guard value > max(1, peak) else { continue }
            if index % width + 1 < width {
                peak = max(peak, min(value, luminance(at: index + 1)))
            }
            if index + width < samples.count {
                peak = max(peak, min(value, luminance(at: index + width)))
            }
        }
        return peak > 1 ? peak : 0
    }

    private static func swatch(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let maximum = simd_reduce_max(simd_abs(color))
        guard maximum > 0 else { return .init(repeating: 1) }
        let relative = color / maximum
        return SIMD3(srgb(relative.x), srgb(relative.y), srgb(relative.z))
    }

    static func linear(_ value: Double) -> Double {
        if value < 0 { return -linear(-value) }
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    static func srgb(_ value: Double) -> Double {
        if value < 0 { return -srgb(-value) }
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    private static func linearRGB(_ srgb: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(linear(srgb.x), linear(srgb.y), linear(srgb.z))
    }

    struct Shading: Sendable {
        let direction: SIMD3<Double>
        let worldDirection: SIMD3<Double>
        let viewUp: SIMD3<Double>
        private let key: SIMD3<Double>
        private let fill: SIMD3<Double>
        /// Enabled user lights. Empty keeps the key and fill arithmetic unchanged.
        let emitters: [Emitter]

        init(_ settings: PhotoLighting, camera: PhotoCameraGeometry) {
            let offset = camera.cameraOffset(for: settings.source * camera.dimensions)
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
            viewUp = camera.viewPoint(SIMD3(0, 1, 0))
            key = settings.keyEnabled
                ? Self.tint(settings.keyColor, amount: 0.52) * ((1 - settings.fillFraction) * settings.keyExposure) : .zero
            fill = settings.fillEnabled ? Self.tint(settings.fillColor, amount: 0.22) * settings.fillFraction * settings.fillGain : .zero
            emitters = settings.lights.compactMap { Emitter($0, camera: camera) }
        }

        /// The estimated key as linear sRGB illuminance on a surface facing it.
        var keyRadiance: SIMD3<Double> { key }
        /// The estimated fill as linear sRGB illuminance, the same on every surface.
        var fillRadiance: SIMD3<Double> { fill }

        private static func tint(_ color: SIMD3<Double>, amount: Double) -> SIMD3<Double> {
            let linear = PhotoLighting.linearRGB(color)
            let brightness = simd_dot(linear, PhotoLighting.luminance)
            guard brightness > 0 else { return .zero }
            let relative = linear / brightness
            return simd_min(.init(repeating: 1.8), (1 - amount) + amount * relative)
        }

        var hasKeyLight: Bool { simd_reduce_max(key) > 0 }

        func linearColor(_ albedo: SIMD3<Double>, facing normal: SIMD3<Double>, keyTransmission: SIMD3<Double> = .one,
                         at viewPoint: SIMD3<Double>? = nil, transmissions: [SIMD3<Double>]? = nil) -> SIMD3<Double> {
            var light = fill + key * max(0, simd_dot(normal, direction)) * keyTransmission
            if !emitters.isEmpty {
                light += emitterIrradiance(facing: normal, at: viewPoint, transmissions: transmissions)
            }
            return albedo * light
        }

        /// Desaturates a light colour toward its Rec. 709 luminance by `attenuation` in `[0, 1]` (MToon 0.x
        /// `_LightColorAttenuation`).
        static func attenuate(_ color: SIMD3<Double>, by attenuation: Double) -> SIMD3<Double> {
            guard attenuation > 0 else { return color }
            let lum = simd_dot(color, PhotoLighting.luminance)
            return simd_mix(color, SIMD3(repeating: lum), SIMD3(repeating: attenuation))
        }

        /// MToon direct and indirect GI lighting (`VRMC_materials_mtoon` `giEqualizationFactor` & MToon 0.x
        /// `_IndirectLightIntensity` / `_LightColorAttenuation`). `sampled` is `mix(shade, litColor, amount)`;
        /// `base` is `litColor`, which GI multiplies directly. Returns the lit colour and total light for rim mix.
        func mtoonColor(sampled: SIMD3<Double>, base: SIMD3<Double>, facing normal: SIMD3<Double>,
                        at viewPoint: SIMD3<Double>?, giEqualization: Double,
                        lightColorAttenuation: Double) -> (color: SIMD3<Double>, light: SIMD3<Double>) {
            let giAxis = hasKeyLight ? simd_normalize(direction + 0.5 * viewUp) : simd_normalize(viewUp)
            let rawGi = fill * (1 + 0.85 * simd_dot(normal, giAxis))
            let uniformedGi = 0.5 * (fill * (1 + 0.85 * simd_dot(viewUp, giAxis))
                + fill * (1 + 0.85 * simd_dot(-viewUp, giAxis)))
            let gi = simd_mix(rawGi, uniformedGi, SIMD3(repeating: giEqualization))
            let added = emitters.isEmpty ? .zero : emitterIrradiance(facing: normal, at: viewPoint)
            let direct = Self.attenuate(key, by: lightColorAttenuation) + Self.attenuate(added, by: lightColorAttenuation)
            let indirect = Self.attenuate(gi, by: lightColorAttenuation)
            return (sampled * direct + base * indirect, direct + indirect)
        }

        /// The added lights' illuminance at a view point. Without a point only directional lights contribute.
        func emitterIrradiance(facing normal: SIMD3<Double>, at viewPoint: SIMD3<Double>?,
                               transmissions: [SIMD3<Double>]? = nil) -> SIMD3<Double> {
            var light = SIMD3<Double>.zero
            for (index, emitter) in emitters.enumerated() where viewPoint != nil || emitter.kind == .directional {
                let incidence = emitter.incidence(atView: viewPoint ?? .zero)
                let cosine = max(0, simd_dot(normal, incidence.direction))
                guard cosine > 0, incidence.scale > 0 else { continue }
                light += emitter.radiance * (incidence.scale * cosine) * (transmissions?[index] ?? .one)
            }
            return light
        }

        /// The ratio of shadowed to unshadowed light on a receiver lit by the key and the added lights.
        func receiverMultiplier(facing normal: SIMD3<Double>, at viewPoint: SIMD3<Double>, keyTransmission: SIMD3<Double>,
                                transmissions: [SIMD3<Double>]) -> SIMD3<Double> {
            let keyLight = key * max(0, simd_dot(normal, direction))
            let open = fill + keyLight + emitterIrradiance(facing: normal, at: viewPoint)
            let shadowed = fill + keyLight * keyTransmission + emitterIrradiance(facing: normal, at: viewPoint,
                                                                                transmissions: transmissions)
            return SIMD3(open.x > 0 ? shadowed.x / open.x : 1, open.y > 0 ? shadowed.y / open.y : 1,
                         open.z > 0 ? shadowed.z / open.z : 1)
        }

        /// Specular images of the key and the added lights seen along a reflected view direction.
        /// `combine` merges each light's own lobe with the material's roughness.
        func lightReflection(towards reflected: SIMD3<Double>, from viewPoint: SIMD3<Double>,
                             crystal: Bool = false, combine: (Double) -> Double) -> SIMD3<Double> {
            // The estimated key behaves as a softbox of exponent 22.
            let keyLobe = combine(22)
            var radiance = crystal ? key * PhotoCrystalLatex.keyReflection(towards: reflected, light: direction)
                : keyLobe == 22 ? studioReflection(towards: reflected)
                : key * Self.lobeProfile(simd_dot(reflected, direction), exponent: keyLobe)
            for emitter in emitters {
                let incidence = emitter.incidence(atView: viewPoint)
                guard incidence.scale > 0 else { continue }
                let lobe = combine(emitter.lobe(distance: incidence.distance))
                radiance += emitter.radiance * incidence.scale *
                    Self.lobeProfile(simd_dot(reflected, incidence.direction), exponent: lobe)
            }
            return radiance
        }

        /// An energy-normalized Phong lobe around a light direction.
        static func lobeProfile(_ alignment: Double, exponent: Double) -> Double {
            guard exponent.isFinite, exponent >= 0, alignment > 0 else { return 0 }
            return (exponent + 1) / (2 * .pi) * pow(min(1, alignment), exponent)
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
    }
}
