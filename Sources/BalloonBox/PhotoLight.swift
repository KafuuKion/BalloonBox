import Foundation
import simd

/// A user-placed light added to the estimated key and fill. Coordinates are workspace metres, +Y up.
struct PhotoLight: Codable, Equatable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case directional, point, area

        var id: Self { self }

        var title: String {
            switch self {
            case .directional: "平行光"
            case .point: "点光"
            case .area: "面光"
            }
        }

        var systemImage: String {
            switch self {
            case .directional: "sun.max"
            case .point: "lightbulb"
            case .area: "rectangle.inset.filled"
            }
        }

        var sizeLabel: String {
            switch self {
            case .directional: "光源角径（度）"
            case .point: "光源半径（米）"
            case .area: "面光直径（米）"
            }
        }

        /// The size that makes a new light of this kind.
        var defaultSize: Double {
            switch self {
            case .directional: 3
            case .point: 0.05
            case .area: 0.6
            }
        }

        var sizeRange: ClosedRange<Double> {
            switch self {
            case .directional: 0...45
            case .point, .area: 0...20
            }
        }
    }

    var id = UUID()
    var name: String
    var kind: Kind
    var isEnabled = true
    /// Direction toward a directional light. Azimuth turns about +Y from +Z toward +X.
    var azimuthDegrees: Double
    var elevationDegrees: Double
    /// Point and area lights.
    var position: SIMD3<Double>
    /// An area light faces this point.
    var target: SIMD3<Double>
    /// Display sRGB swatch.
    var color: SIMD3<Double>
    /// Illuminance relative to SDR diffuse white: on any facing surface for a directional light,
    /// at 1 m on the light's axis for point and area lights.
    var intensity: Double
    /// See ``Kind/sizeLabel``. Zero gives a hard shadow.
    var size: Double
    var castsShadows = true

    static let intensityRange = 0.0...Double(Float16.greatestFiniteMagnitude)

    var isValid: Bool {
        let finite = [azimuthDegrees, elevationDegrees, intensity, size].allSatisfy(\.isFinite) &&
            [position, target, color].allSatisfy { v in v.indices.allSatisfy { v[$0].isFinite } }
        return finite && !name.isEmpty && (-90...90).contains(elevationDegrees) && Self.intensityRange.contains(intensity) &&
            kind.sizeRange.contains(size) && PhotoLighting.validTint(color) &&
            (kind != .area || simd_length_squared(target - position) > 0)
    }

    var direction: SIMD3<Double> {
        let azimuth = azimuthDegrees * .pi / 180, elevation = elevationDegrees * .pi / 180
        return SIMD3(cos(elevation) * sin(azimuth), sin(elevation), cos(elevation) * cos(azimuth))
    }

    mutating func setDirection(_ toward: SIMD3<Double>) {
        let length = simd_length(toward)
        guard length > 0, length.isFinite else { return }
        let unit = toward / length
        elevationDegrees = asin(min(1, max(-1, unit.y))) * 180 / .pi
        azimuthDegrees = atan2(unit.x, unit.z) * 180 / .pi
    }

    /// A new light placed above and to the camera's left, aimed at the focus with unit illuminance there.
    static func placed(_ kind: Kind, name: String, camera: WorkspaceCamera) -> Self {
        let focus = SIMD3<Double>(camera.focus)
        let eye = SIMD3<Double>(camera.eye)
        var toward = simd_normalize(eye - focus)
        let side = simd_normalize(simd_cross([0, 1, 0], toward))
        toward = simd_normalize(toward - 0.8 * side + SIMD3(0, 0.9, 0))
        let distance = 1.5
        var light = Self(name: name, kind: kind, azimuthDegrees: 0, elevationDegrees: 45,
                         position: focus + distance * toward, target: focus, color: .one,
                         intensity: kind == .directional ? 1 : distance * distance, size: kind.defaultSize)
        light.setDirection(toward)
        return light
    }

    /// The same light kept in its own list entry.
    func duplicated(name: String) -> Self {
        var copy = self
        copy.id = UUID()
        copy.name = name
        return copy
    }

    /// Converts the authored color and intensity to linear sRGB illuminance.
    var radiance: SIMD3<Double> {
        SIMD3(PhotoLighting.linear(color.x), PhotoLighting.linear(color.y), PhotoLighting.linear(color.z)) * intensity
    }

    /// The swatch and intensity whose radiance is this linear value.
    static func swatch(for radiance: SIMD3<Double>) -> (color: SIMD3<Double>, intensity: Double) {
        let peak = simd_reduce_max(radiance)
        guard peak > 0, peak.isFinite else { return (.one, 0) }
        let relative = simd_max(.zero, radiance / peak)
        return (SIMD3(PhotoLighting.srgb(relative.x), PhotoLighting.srgb(relative.y), PhotoLighting.srgb(relative.z)), peak)
    }
}

extension PhotoLighting {
    /// A light resolved for one frame. View coordinates are relative to the eye in the camera basis.
    struct Emitter: Sendable {
        let kind: PhotoLight.Kind
        let radiance: SIMD3<Double>
        let castsShadows: Bool
        let worldDirection: SIMD3<Double>
        let viewDirection: SIMD3<Double>
        let worldPosition: SIMD3<Double>
        let viewPosition: SIMD3<Double>
        /// The direction an area light emits toward.
        let worldAxis: SIMD3<Double>
        let viewAxis: SIMD3<Double>
        /// Angular radius in radians for a directional light, radius in metres otherwise.
        let radius: Double

        init?(_ light: PhotoLight, camera: PhotoCameraGeometry) {
            guard light.isEnabled, light.isValid else { return nil }
            let radiance = light.radiance
            guard simd_reduce_max(radiance) > 0 else { return nil }
            kind = light.kind
            self.radiance = radiance
            castsShadows = light.castsShadows
            worldDirection = light.direction
            viewDirection = camera.viewPoint(worldDirection)
            worldPosition = light.position
            viewPosition = camera.viewPoint(light.position - camera.eye)
            let axis = light.kind == .area ? simd_normalize(light.target - light.position) : -light.direction
            worldAxis = axis
            viewAxis = camera.viewPoint(axis)
            switch light.kind {
            case .directional: radius = light.size / 2 * .pi / 180
            case .point: radius = light.size
            case .area: radius = light.size / 2
            }
        }

        struct Incidence {
            let direction: SIMD3<Double>
            let distance: Double
            /// Illuminance per unit radiance on a surface facing the light.
            let scale: Double
        }

        private func incidence(from point: SIMD3<Double>, position: SIMD3<Double>, direction: SIMD3<Double>,
                               axis: SIMD3<Double>) -> Incidence {
            guard kind != .directional else { return Incidence(direction: direction, distance: .infinity, scale: 1) }
            let offset = position - point
            let squared = max(1e-8, simd_length_squared(offset))
            let distance = sqrt(squared)
            let toward = offset / distance
            var scale = 1 / squared
            if kind == .area { scale *= max(0, -simd_dot(axis, toward)) }
            return Incidence(direction: toward, distance: distance, scale: scale)
        }

        func incidence(atView point: SIMD3<Double>) -> Incidence {
            incidence(from: point, position: viewPosition, direction: viewDirection, axis: viewAxis)
        }

        func incidence(atWorld point: SIMD3<Double>) -> Incidence {
            incidence(from: point, position: worldPosition, direction: worldDirection, axis: worldAxis)
        }

        /// The Phong exponent of this light's mirror image, from its angular size seen at this distance.
        func lobe(distance: Double) -> Double {
            let angular = kind == .directional ? radius : atan(radius / max(distance, 1e-6))
            // Below about three degrees a 1-4 sample pixel would alias the image of the light.
            let cosine = cos(max(angular, 3 * .pi / 180))
            return log(0.5) / log(cosine)
        }
    }
}
