#if os(Linux)
import CHeif
import Foundation

struct LinuxHEICAuxiliaryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Original HEIC auxiliary rasters are not automatically calibrated scene depth.
/// In particular an iPhone's unsigned disparity and separate HDR gain map have
/// different sizes, meanings and roles.
enum LinuxHEICAuxiliary {
    struct Plane {
        let id: UInt32
        let auxiliaryType: String
        let width: Int
        let height: Int
        let bitDepth: Int
        let storageBits: Int
        let samplesNativeEndian: Data
    }

    struct ItemHeader {
        let id: UInt32
        let auxiliaryType: String
        let width: Int
        let height: Int
    }

    struct DepthRepresentation {
        let type: UInt32
        let near: Double?
        let far: Double?
        let minimumDisparity: Double?
        let maximumDisparity: Double?
    }

    struct Still {
        let primaryID: UInt32
        let width: Int
        let height: Int
        let depthIDs: [UInt32]
        let nativeItemGeometry: Bool
        let hdrGainMaps: [ItemHeader]
        let depthPlane: Plane?
        let representation: DepthRepresentation?
    }

    static func read(_ source: URL) throws -> Still {
        try readPrimary { context in
            try checked(heif_context_read_from_file(context, source.path, nil))
        }
    }

    static func read(_ original: Data) throws -> Still {
        try original.withUnsafeBytes { bytes in
            try readPrimary { context in
                try checked(heif_context_read_from_memory_without_copy(context, bytes.baseAddress, bytes.count, nil))
            }
        }
    }

    private static func readPrimary(_ load: (OpaquePointer) throws -> Void) throws -> Still {
        try withPrimary(load) { context, primary in
            var depthIDs = [UInt32](repeating: 0, count: Int(heif_image_handle_get_number_of_depth_images(primary)))
            if !depthIDs.isEmpty {
                let count = Int(heif_image_handle_get_list_of_depth_image_IDs(primary, &depthIDs, Int32(depthIDs.count)))
                depthIDs = Array(depthIDs.prefix(count))
            }
            var auxiliaryIDs = [UInt32](repeating: 0, count: Int(heif_image_handle_get_number_of_auxiliary_images(primary, 0)))
            if !auxiliaryIDs.isEmpty {
                let count = Int(heif_image_handle_get_list_of_auxiliary_image_IDs(primary, 0, &auxiliaryIDs, Int32(auxiliaryIDs.count)))
                auxiliaryIDs = Array(auxiliaryIDs.prefix(count))
            }
            var hdrGainMaps = [ItemHeader]()
            for id in auxiliaryIDs {
                var handle: OpaquePointer?
                try checked(heif_image_handle_get_auxiliary_image_handle(primary, id, &handle))
                guard let handle else { throw LinuxHEICAuxiliaryError(message: "Invalid HEIC auxiliary handle") }
                defer { heif_image_handle_release(handle) }
                let kind = try auxiliaryType(handle)
                if kind == "urn:com:apple:photo:2020:aux:hdrgainmap" {
                    hdrGainMaps.append(ItemHeader(id: id, auxiliaryType: kind,
                                                 width: Int(heif_image_handle_get_width(handle)),
                                                 height: Int(heif_image_handle_get_height(handle))))
                }
            }
            var depthRepresentation: UnsafePointer<heif_depth_representation_info>?
            defer { if let depthRepresentation { heif_depth_representation_info_free(depthRepresentation) } }
            let depthPlane = try depthIDs.first.map { id in
                _ = heif_image_handle_get_depth_image_representation_info(primary, id, &depthRepresentation)
                return try decodeDepth(primary, id: id)
            }
            let representation = depthRepresentation.map { raw in
                let info = raw.pointee
                return DepthRepresentation(type: info.depth_representation_type.rawValue,
                                           near: info.has_z_near != 0 ? info.z_near : nil,
                                           far: info.has_z_far != 0 ? info.z_far : nil,
                                           minimumDisparity: info.has_d_min != 0 ? info.d_min : nil,
                                           maximumDisparity: info.has_d_max != 0 ? info.d_max : nil)
            }
            let primaryID = heif_image_handle_get_item_id(primary)
            let nativeGeometry = ([primaryID] + depthIDs + hdrGainMaps.map(\.id)).allSatisfy {
                heif_item_get_transformation_properties(context, $0, nil, 0) == 0
            }
            return Still(primaryID: primaryID,
                         width: Int(heif_image_handle_get_width(primary)),
                         height: Int(heif_image_handle_get_height(primary)),
                         depthIDs: depthIDs, nativeItemGeometry: nativeGeometry,
                         hdrGainMaps: hdrGainMaps, depthPlane: depthPlane,
                         representation: representation)
        }
    }

    private static func withPrimary<T>(
        _ load: (OpaquePointer) throws -> Void,
        _ body: (OpaquePointer, OpaquePointer) throws -> T
    ) throws -> T {
        guard let context = heif_context_alloc() else { throw LinuxHEICAuxiliaryError(message: "Cannot allocate HEIC reader") }
        defer { heif_context_free(context) }
        try load(context)
        var primary: OpaquePointer?
        try checked(heif_context_get_primary_image_handle(context, &primary))
        guard let primary else { throw LinuxHEICAuxiliaryError(message: "Missing HEIC primary") }
        defer { heif_image_handle_release(primary) }
        return try body(context, primary)
    }

    private static func auxiliaryType(_ handle: OpaquePointer) throws -> String {
        var raw: UnsafePointer<CChar>?
        try checked(heif_image_handle_get_auxiliary_type(handle, &raw))
        guard let text = raw else { throw LinuxHEICAuxiliaryError(message: "Missing auxiliary type") }
        defer { heif_image_handle_release_auxiliary_type(handle, &raw) }
        return String(cString: text)
    }

    private static func decodeDepth(_ primary: OpaquePointer, id: UInt32) throws -> Plane {
        var handle: OpaquePointer?
        try checked(heif_image_handle_get_depth_image_handle(primary, id, &handle))
        guard let handle else { throw LinuxHEICAuxiliaryError(message: "Missing depth handle") }
        defer { heif_image_handle_release(handle) }
        var image: OpaquePointer?
        try checked(heif_decode_image(handle, &image, heif_colorspace_monochrome, heif_chroma_planar, nil))
        guard let image else { throw LinuxHEICAuxiliaryError(message: "Missing decoded depth") }
        defer { heif_image_release(image) }
        let width = Int(heif_image_get_width(image, heif_channel_Y))
        let height = Int(heif_image_get_height(image, heif_channel_Y))
        let bits = Int(heif_image_get_bits_per_pixel_range(image, heif_channel_Y))
        let storageBits = Int(heif_image_get_bits_per_pixel(image, heif_channel_Y))
        let rowBytes = width * (storageBits / 8)
        var stride = 0
        guard width > 0, height > 0, storageBits == 8 || storageBits == 16,
              let start = heif_image_get_plane_readonly2(image, heif_channel_Y, &stride), stride >= rowBytes else {
            throw LinuxHEICAuxiliaryError(message: "Invalid decoded HEIC depth plane")
        }
        var samples = Data(capacity: rowBytes * height)
        for y in 0..<height { samples.append(start + y * stride, count: rowBytes) }
        return Plane(id: id, auxiliaryType: try auxiliaryType(handle), width: width, height: height,
                     bitDepth: bits, storageBits: storageBits, samplesNativeEndian: samples)
    }

    private static func checked(_ error: heif_error) throws {
        guard error.code == heif_error_Ok else {
            throw LinuxHEICAuxiliaryError(message: error.message.map { String(cString: $0) } ?? "HEIC operation failed")
        }
    }
}
#endif
