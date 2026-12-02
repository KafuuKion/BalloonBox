import Foundation
import ImageIO

/// Original lens and exposure values are independent of the geometry of the delivered frame.
struct PhotoCameraExif: Equatable, Sendable {
    let focalLengthMM: Double?
    let fNumber: Double?
    let subjectDistanceMeters: Double?
    let equivalent35MM: Double?
    let framingEquivalent35MM: Double?

    init?(properties: [String: Any]?, orientedWidth: Int, orientedHeight: Int,
          orientation: CGImagePropertyOrientation, metadata: CGImageMetadata? = nil, isRenderedComposite: Bool = false) {
        guard let properties, let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return nil }
        focalLengthMM = Self.positiveRational(exif[kCGImagePropertyExifFocalLength as String])
        fNumber = Self.captureFNumber(exif)
        subjectDistanceMeters = Self.subjectDistance(exif, metadata: metadata)
        let equivalent = Self.number(exif[kCGImagePropertyExifFocalLenIn35mmFilm as String])
        equivalent35MM = equivalent.flatMap { (1...65535).contains($0) && $0.rounded() == $0 ? $0 : nil }
        guard focalLengthMM != nil || fNumber != nil || equivalent35MM != nil || subjectDistanceMeters != nil else { return nil }

        // A composition can carry its background's optical EXIF while having a different projection.
        // Only the separate composition record can describe that finished frame's camera.
        if isRenderedComposite {
            framingEquivalent35MM = nil
            return
        }
        // EXIF pixel dimensions refer to the stored pixels, before display orientation.
        let swapsAxes = orientation.rawValue >= 5
        let rawWidth = Double(swapsAxes ? orientedHeight : orientedWidth)
        let rawHeight = Double(swapsAxes ? orientedWidth : orientedHeight)
        let zoom = exif[kCGImagePropertyExifDigitalZoomRatio as String]
        // 0 explicitly means no digital zoom. The original lens's reported equivalent is
        // retained even when a separate digital crop prevents a reliable framing estimate.
        let zoomIsNeutral = zoom == nil || Self.number(zoom) == 0 || Self.number(zoom) == 1
        let dng = properties[kCGImagePropertyDNGDictionary as String] as? [String: Any]
        let hasXMPCrop = PhotoFramingMetadata.hasCropEvidence(metadata)
        let matches = rawWidth > 0 && rawHeight > 0 &&
            Self.dimensionsMatch(properties, widthKey: kCGImagePropertyPixelWidth, heightKey: kCGImagePropertyPixelHeight,
                                 width: rawWidth, height: rawHeight) &&
            Self.dimensionsMatch(exif, widthKey: kCGImagePropertyExifPixelXDimension, heightKey: kCGImagePropertyExifPixelYDimension,
                                 width: rawWidth, height: rawHeight)
        guard matches && zoomIsNeutral && !hasXMPCrop && !Self.hasDNGCrop(dng, width: rawWidth, height: rawHeight) else {
            framingEquivalent35MM = nil
            return
        }
        let plane = Self.focalPlaneEquivalent(exif, width: rawWidth, height: rawHeight, focal: focalLengthMM)
        if let recorded = equivalent35MM, let plane, abs(plane - recorded) > max(1, 0.05 * recorded) {
            // The diagonal estimates disagree by more than reporting precision.
            framingEquivalent35MM = nil
        } else {
            framingEquivalent35MM = equivalent35MM ?? plane
        }
    }

    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    private static func positiveRational(_ value: Any?) -> Double? {
        guard let number = number(value), number > 0, number <= Double(UInt32.max) else { return nil }
        return number
    }

    private static func subjectDistance(_ exif: [String: Any], metadata: CGImageMetadata?) -> Double? {
        guard let metres = positiveRational(exif[kCGImagePropertyExifSubjectDistance as String]),
              metres < Double(UInt32.max) else { return nil }
        // ImageIO also exposes the original rational. Its numerator is the infinity sentinel
        // regardless of denominator; the evaluated number alone can look like a normal distance.
        if let metadata,
           let tag = CGImageMetadataCopyTagMatchingImageProperty(metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifSubjectDistance),
           let raw = CGImageMetadataTagCopyValue(tag) as? String {
            let fields = raw.split(separator: "/", omittingEmptySubsequences: false)
            if fields.count == 2 {
                guard let numerator = UInt32(fields[0]), numerator > 0, numerator < UInt32.max,
                      let denominator = UInt32(fields[1]), denominator > 0 else { return nil }
                let fromTag = Double(numerator) / Double(denominator)
                guard abs(fromTag - metres) <= 1e-6 * metres else { return nil }
            }
        }
        return metres
    }

    private static func focalPlaneEquivalent(_ exif: [String: Any], width: Double, height: Double, focal: Double?) -> Double? {
        guard let focal, exif[kCGImagePropertyExifPixelXDimension as String] != nil,
              exif[kCGImagePropertyExifPixelYDimension as String] != nil,
              let x = positiveRational(exif[kCGImagePropertyExifFocalPlaneXResolution as String]),
              let y = positiveRational(exif[kCGImagePropertyExifFocalPlaneYResolution as String]),
              abs(x - y) <= 0.02 * max(x, y) else { return nil }
        // Use the declared measuring unit only. A markedly anisotropic pixel pitch cannot be
        // reproduced by the single equivalent focal length used for framing.
        let millimetres: Double
        switch number(exif[kCGImagePropertyExifFocalPlaneResolutionUnit as String]) {
        case 2: millimetres = 25.4
        case 3: millimetres = 10
        default: return nil
        }
        let imageDiagonalMM = hypot(width / x, height / y) * millimetres
        let equivalent = focal * hypot(36.0, 24.0) / imageDiagonalMM
        return equivalent.isFinite && equivalent > 0 ? equivalent : nil
    }

    private static func captureFNumber(_ exif: [String: Any]) -> Double? {
        let direct = positiveRational(exif[kCGImagePropertyExifFNumber as String])
        guard let av = number(exif[kCGImagePropertyExifApertureValue as String]), av >= 0 else { return direct }
        // CIPA Exif Annex C: Av = 2 log2(N). APEX 0 is f/1, not a missing value.
        let converted = exp2(av / 2)
        guard converted.isFinite, converted <= Double(UInt32.max) else { return direct }
        if let direct {
            // Allow conventional rounded f-numbers and rounded APEX values to agree.
            return abs(2 * log2(direct) - av) <= 1.0 / 6.0 ? direct : nil
        }
        return converted
    }

    private static func dimensionsMatch(_ group: [String: Any], widthKey: CFString, heightKey: CFString,
                                        width: Double, height: Double) -> Bool {
        let x = group[widthKey as String], y = group[heightKey as String]
        if x == nil && y == nil { return true }
        return number(x) == width && number(y) == height
    }

    private static func hasDNGCrop(_ dng: [String: Any]?, width: Double, height: Double) -> Bool {
        guard let dng else { return false }
        let neutral: [(CFString, [Double])] = [
            (kCGImagePropertyDNGDefaultUserCrop, [0, 0, 1, 1]),
            (kCGImagePropertyDNGDefaultCropOrigin, [0, 0]),
            (kCGImagePropertyDNGDefaultCropSize, [width, height]),
            (kCGImagePropertyDNGOriginalDefaultCropSize, [width, height]),
        ]
        for (key, expected) in neutral {
            if let value = dng[key as String] {
                guard let components = value as? [NSNumber], components.map(\.doubleValue) == expected else { return true }
            }
        }
        return false
    }
}

struct PhotoFramingMetadata {
    private let settings: [String: String]

    init(_ metadata: CGImageMetadata?) {
        let tags = metadata.flatMap { CGImageMetadataCopyTags($0) as? [CGImageMetadataTag] } ?? []
        var settings: [String: String] = [:]
        for tag in tags where CGImageMetadataTagCopyNamespace(tag) as String? == "http://ns.adobe.com/camera-raw-settings/1.0/" {
            guard let name = CGImageMetadataTagCopyName(tag) as String? else { continue }
            settings[name] = (CGImageMetadataTagCopyValue(tag) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        self.settings = settings
    }

    static func hasCropEvidence(_ metadata: CGImageMetadata?) -> Bool {
        Self(metadata).hasCropEvidence
    }

    var hasCropEvidence: Bool {
        let enabled = settings["HasCrop"]?.lowercased()
        if enabled == "false" || enabled == "0" { return false }
        if let enabled, enabled != "true" && enabled != "1" { return true }
        let neutral: [String: Double] = ["CropLeft": 0, "CropTop": 0, "CropRight": 1, "CropBottom": 1, "CropAngle": 0]
        if enabled != nil { return neutral.contains { Double(settings[$0.key] ?? "") != $0.value } }
        return neutral.contains { name, value in settings[name].map { Double($0) != value } == true }
    }

    func bakedPixelCrop(originalWidth: Int, originalHeight: Int, width: Int, height: Int) -> CGRect? {
        guard hasCropEvidence, settings["CropAngle"].map({ Double($0) == 0 }) ?? true,
              width != originalWidth || height != originalHeight else { return nil }

        func edge(_ name: String, length: Int) -> Int? {
            guard let normalized = settings[name].flatMap(Double.init), (0...1).contains(normalized) else { return nil }
            let pixel = normalized * Double(length)
            let rounded = pixel.rounded()
            // Decimal XMP serialization may round an integer pixel boundary.
            guard abs(pixel - rounded) < 0.01 else { return nil }
            return Int(exactly: rounded)
        }
        guard let left = edge("CropLeft", length: originalWidth), let top = edge("CropTop", length: originalHeight),
              let right = edge("CropRight", length: originalWidth), let bottom = edge("CropBottom", length: originalHeight),
              right - left == width, bottom - top == height else { return nil }
        return CGRect(x: left, y: top, width: width, height: height)
    }
}
