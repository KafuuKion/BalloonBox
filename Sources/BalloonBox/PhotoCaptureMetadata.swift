import Foundation
import ImageIO

/// Only properties of the original capture travel to a recomposed image. The encoder supplies
/// the new file's dimensions, orientation, color description and auxiliary image relationships.
struct PhotoCaptureMetadata: Sendable {
    private let propertyList: Data

    init?(properties: [String: Any]?) {
        guard let properties else { return nil }
        var capture: [String: Any] = [:]
        for (group, allowed) in Self.captureFields {
            guard let source = properties[group] as? [String: Any] else { continue }
            let fields = source.filter { allowed.contains($0.key) }
            if !fields.isEmpty { capture[group] = fields }
        }
        if let gps = properties[kCGImagePropertyGPSDictionary as String] as? [String: Any], !gps.isEmpty {
            capture[kCGImagePropertyGPSDictionary as String] = gps
        }
        // ImageIO can add the standard scene type to a JPEG with no source EXIF.
        if capture.count == 1, let exif = capture[kCGImagePropertyExifDictionary as String] as? [String: Any],
           exif.count == 1, (exif["SceneCaptureType"] as? NSNumber)?.doubleValue == 0 { return nil }
        guard !capture.isEmpty, let bytes = try? PropertyListSerialization.data(
            fromPropertyList: capture, format: .binary, options: 0
        ) else { return nil }
        propertyList = bytes
    }

    // Foundation's ImageIO dictionaries contain heterogeneous, sometimes mutable objects.
    // A private value snapshot preserves numeric/array types and crosses render tasks safely.
    var imageProperties: [String: Any] {
        (try? PropertyListSerialization.propertyList(from: propertyList, options: [], format: nil)
            as? [String: Any]) ?? [:]
    }

    private static let captureFields: [String: Set<String>] = [
        kCGImagePropertyTIFFDictionary as String: ["Make", "Model", "Artist", "Copyright", "ImageDescription"],
        kCGImagePropertyExifDictionary as String: [
            "DateTimeOriginal", "DateTimeDigitized", "OffsetTimeOriginal", "OffsetTimeDigitized",
            "SubsecTimeOriginal", "SubsecTimeDigitized", "ExposureTime", "FNumber",
            "ExposureProgram", "SpectralSensitivity", "ISOSpeedRatings", "SensitivityType",
            "StandardOutputSensitivity", "RecommendedExposureIndex", "ISOSpeed",
            "ISOSpeedLatitudeyyy", "ISOSpeedLatitudezzz", "ShutterSpeedValue", "ApertureValue",
            "BrightnessValue", "ExposureBiasValue", "MaxApertureValue", "SubjectDistance",
            "MeteringMode", "LightSource", "Flash", "FlashEnergy", "FocalLength", "ExposureIndex",
            "SensingMethod", "ExposureMode", "WhiteBalance", "DigitalZoomRatio", "FocalLenIn35mmFilm",
            "SceneCaptureType", "GainControl", "Contrast", "Saturation", "Sharpness", "SubjectDistRange",
            "CameraOwnerName", "BodySerialNumber", "LensSpecification", "LensMake", "LensModel",
            "LensSerialNumber", "UserComment",
        ],
        kCGImagePropertyExifAuxDictionary as String: [
            "LensInfo", "LensModel", "SerialNumber", "LensID", "LensSerialNumber",
            "FlashCompensation", "OwnerName", "Firmware",
        ],
    ]
}
