import Foundation

/// The EXIF operation owns only fields it actually changed. A later manual edit
/// releases that field so undo cannot replace it with an older setting.
struct PhotoCameraAdjustment: Codable, Equatable, Sendable {
    struct Change: Codable, Equatable, Sendable {
        let before: Double?
        let applied: Double

        init?(_ before: Double?, _ applied: Double?) {
            guard let applied, before != applied else { return nil }
            self.before = before
            self.applied = applied
        }

        func isValid(in range: ClosedRange<Double>, allowsNil: Bool = false) -> Bool {
            range.contains(applied) && (before.map(range.contains) ?? allowsNil)
        }
    }

    var framing: Change?
    var focalLength: Change?
    var aperture: Change?
    var focusDistance: Change?
    var adoptsRenderedProjection = false
    var undone = false

    var hasChanges: Bool { adoptsRenderedProjection || framing != nil || focalLength != nil || aperture != nil || focusDistance != nil }
    var isValid: Bool {
        hasChanges && framing?.isValid(in: WorkspaceCamera.equivalentFocalLengthRange, allowsNil: true) != false &&
            focalLength?.isValid(in: 0.1...2_000) != false && aperture?.isValid(in: 0.1...128) != false &&
            focusDistance?.isValid(in: 0.001...100_000) != false
    }

    init?(photo: FixedCameraPhoto, camera: WorkspaceCamera, lens: CameraLensSettings) {
        if photo.isRenderedComposite {
            // The optional capture EXIF on a composite describes the background, not this camera.
            guard photo.depth == nil, let projection = photo.renderedProjection else { return nil }
            let diagonal = hypot(1 / Double(projection.focal.x), 1 / Double(projection.focal.y))
            let equivalent = hypot(36.0, 24.0) / diagonal
            guard WorkspaceCamera.isValidEquivalentFocalLength(equivalent) else { return nil }
            adoptsRenderedProjection = true
            framing = Change(camera.equivalentFocalLengthMM, equivalent)
            return
        }
        guard let exif = photo.cameraExif else { return nil }
        if photo.depth?.intrinsics == nil, let mm = exif.framingEquivalent35MM,
           WorkspaceCamera.isValidEquivalentFocalLength(mm) {
            framing = Change(camera.equivalentFocalLengthMM, mm)
        }
        let measuredFocus = exif.subjectDistanceMeters.flatMap { (0.001...100_000).contains($0) ? $0 : nil }
        if let mm = exif.focalLengthMM, (0.1...2_000).contains(mm) {
            // Keep the existing focus when a long lens has no physically usable focus measurement.
            let minimumFocus = mm * 1.01 / 1_000
            if lens.focusDistanceMeters >= minimumFocus || (measuredFocus ?? 0) >= minimumFocus {
                focalLength = Change(lens.focalLengthMM, mm)
            }
        }
        if let number = exif.fNumber, (0.1...128).contains(number) {
            aperture = Change(lens.fNumber, number)
        }
        if let distance = measuredFocus,
           distance >= (focalLength?.applied ?? lens.focalLengthMM) * 1.01 / 1_000 {
            focusDistance = Change(lens.focusDistanceMeters, distance)
        }
        guard hasChanges else { return nil }
    }

    func apply(to camera: inout WorkspaceCamera, lens: inout CameraLensSettings, undo: Bool) {
        if let framing { camera.equivalentFocalLengthMM = undo ? framing.before : framing.applied }
        if let aperture { lens.fNumber = (undo ? aperture.before : aperture.applied) ?? lens.fNumber }
        let focal = (undo ? focalLength?.before : focalLength?.applied) ?? lens.focalLengthMM
        let focus = (undo ? focusDistance?.before : focusDistance?.applied) ?? lens.focusDistanceMeters
        // A later manual adjustment can make the recorded lens/focus pair incompatible.
        if focus >= focal * 1.01 / 1_000 {
            lens.focalLengthMM = focal
            lens.focusDistanceMeters = focus
        }
    }

    mutating func releaseManualEdits(from old: CameraLensSettings, to new: CameraLensSettings) {
        if old.focalLengthMM != new.focalLengthMM { focalLength = nil }
        if old.fNumber != new.fNumber { aperture = nil }
        if old.focusDistanceMeters != new.focusDistanceMeters { focusDistance = nil }
    }
}
