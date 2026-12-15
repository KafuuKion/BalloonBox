import Foundation
import Synchronization

/// Half-open bounds in the common top-left camera raster.
struct PhotoPixelBounds: Sendable {
    var top: Int
    var left: Int
    var bottom: Int
    var right: Int

    var width: Int { right - left }
    var height: Int { bottom - top }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    func relative(to frame: Self) -> Self {
        .init(top: top - frame.top, left: left - frame.left, bottom: bottom - frame.top, right: right - frame.left)
    }

    mutating func include(x: Int, y: Int) {
        top = min(top, y)
        left = min(left, x)
        bottom = max(bottom, y + 1)
        right = max(right, x + 1)
    }

    func intersection(_ other: Self) -> Self {
        .init(top: max(top, other.top), left: max(left, other.left),
              bottom: min(bottom, other.bottom), right: min(right, other.right))
    }

    func union(_ other: Self) -> Self {
        if isEmpty { return other }
        if other.isEmpty { return self }
        return .init(top: min(top, other.top), left: min(left, other.left),
                     bottom: max(bottom, other.bottom), right: max(right, other.right))
    }
}

struct PhotoLayerSubject: Sendable {
    let id: UUID
    let name: String
}

/// Premultiplied source from the same camera with external holdouts removed.
struct PhotoLayerSources: Sendable {
    let bounds: [UUID: PhotoPixelBounds]
    let visit: @Sendable (UUID, PhotoPixelBounds, (Int, Int) -> Bool, (Int, Int, SIMD4<Float>) -> Void) throws -> Void
}

/// Per-layer scratch for the regions that contain uncaptured source pixels.
struct PhotoSourceRaster<Pixel> {
    private let side = 32
    private let columns: Int
    private let empty: Pixel
    private var tiles: [Int: [Pixel]] = [:]

    init(width: Int, empty: Pixel) {
        self.empty = empty
        columns = (width + side - 1) / side
    }

    subscript(x: Int, y: Int) -> Pixel {
        get {
            let (key, offset) = location(x: x, y: y)
            return tiles[key]?[offset] ?? empty
        }
        set {
            let (key, offset) = location(x: x, y: y)
            let empty = self.empty, count = side * side
            tiles[key, default: .init(repeating: empty, count: count)][offset] = newValue
        }
    }

    private func location(x: Int, y: Int) -> (Int, Int) {
        (y / side * columns + x / side, y % side * side + x % side)
    }
}

/// A contribution to the observed pixel, before conversion to conditional
/// source-over opacity in the PSD. RGB is already weighted by coverage.
struct PhotoLayerContribution: Sendable {
    let owner: Int32
    var value: SIMD4<Float>
}

/// Common pixels (one completely covering subject or the plate) need only an
/// index. Keep weighted RGB separately at mixed edges and transparent surfaces.
struct PhotoLayerPixels: Sendable {
    static let plate: Int32 = -1
    static let weighted: Int32 = -2
    var owners: [Int32]
    var mixtures: [Int: [PhotoLayerContribution]] = [:]
    /// The background layer's colour where the photo's decontaminated foreground replaces part of the plate behind
    /// the layers (BB-D30, `PhotoOcclusionMatte.apply`). Elsewhere the background layer is the plate itself.
    var plates: [Int: SIMD4<Float>] = [:]

    init(count: Int) { owners = .init(repeating: Self.plate, count: count) }

    mutating func record(_ pixel: Int, contributions: [PhotoLayerContribution]) {
        guard let first = contributions.first else { return }
        if contributions.count == 1, first.value.w == 1 {
            owners[pixel] = first.owner
        } else {
            owners[pixel] = Self.weighted
            mixtures[pixel] = contributions
        }
    }

    mutating func copy(_ rows: Self, at start: Int) {
        owners.replaceSubrange(start..<(start + rows.owners.count), with: rows.owners)
        for (index, mixture) in rows.mixtures { mixtures[start + index] = mixture }
        for (index, plate) in rows.plates { plates[start + index] = plate }
    }
}

final class PhotoLayerCapture: Sendable {
    struct Result: Sendable {
        var pixels: PhotoLayerPixels
        let background: LinearPhotoImage?
        var depth: PhotoFrameDepth?
        var sources: PhotoLayerSources? = nil
    }

    let subjects: [PhotoLayerSubject]
    let indices: [UUID: Int32]
    var shadow: Int32 { Int32(subjects.count) }
    let result = Mutex<Result?>(nil)

    init(subjects: [PhotoLayerSubject]) {
        self.subjects = subjects
        indices = Dictionary(uniqueKeysWithValues: subjects.enumerated().map { ($0.element.id, Int32($0.offset)) })
    }
}

extension Array where Element == PhotoLayerContribution {
    mutating func add(owner: Int32, _ contribution: SIMD4<Float>) {
        guard contribution.w > 0 else { return }
        if let index = firstIndex(where: { $0.owner == owner }) {
            self[index].value += contribution
        } else {
            append(PhotoLayerContribution(owner: owner, value: contribution))
        }
    }

    /// Record front-to-back coverage from the same ordered fragments used to
    /// composite the image. Unselected fragments still attenuate the samples behind them.
    mutating func addVisible(fragments: [ProjectedFragment], before limit: Float, indices: [UUID: Int32],
                             opaqueOwner: Int32, opaqueColor: SIMD4<Float>,
                             weight: Float = 1, colorOffset: SIMD3<Float> = .zero) {
        let offset = SIMD4(colorOffset, 0)
        var remaining = weight
        for fragment in fragments.reversed() where fragment.depth < limit {
            if let id = fragment.objectID, let owner = indices[id] {
                let source = PhotoMaterial.premultiplied(LinearPhotoImage.fromLinearSRGBA(fragment.color))
                add(owner: owner, (source + offset * source.w) * remaining)
            }
            remaining *= 1 - fragment.color.w
            if remaining <= 0 { return }
        }
        if opaqueOwner >= 0 {
            add(owner: opaqueOwner, (opaqueColor + offset * opaqueColor.w) * remaining)
        }
    }
}
