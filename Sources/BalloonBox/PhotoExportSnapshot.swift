import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoExportSnapshot: Sendable {
    let image: CGImage
    let mode: PhotoBackground.RenderMode
    let depth: PhotoFrameDepth?
    let captureMetadata: PhotoCaptureMetadata?
    private let projection: PhotoIntrinsics?
    private let usesBackgroundDepthRaster: Bool
    private let layers: PhotoLayerExport?
    private let sourceURL: URL?
    private let sourceResource: SceneDocument.Resource?

    init(frame: PhotoBackground.Frame) {
        projection = frame.projectionIntrinsics
        usesBackgroundDepthRaster = false
        layers = frame.layerExport
        image = frame.image
        mode = frame.mode
        depth = frame.depth
        captureMetadata = frame.captureMetadata
        sourceURL = frame.sourceURL
        sourceResource = frame.sourceResource
    }

    init(editedBackground image: CGImage, depth: PhotoFrameDepth, captureMetadata: PhotoCaptureMetadata?,
         projection: PhotoIntrinsics, sourceURL: URL?, sourceResource: SceneDocument.Resource?) {
        self.image = image
        self.depth = depth
        self.captureMetadata = captureMetadata
        self.projection = projection
        usesBackgroundDepthRaster = true
        self.sourceURL = sourceURL
        self.sourceResource = sourceResource
        mode = .preview
        layers = nil
    }

    func writeHDRHEIC(to url: URL, includeCaptureMetadata: Bool = PhotoExportPreferences.includesCaptureMetadata,
                      quality: Double = 0.97) throws {
        try write(to: url) {
            try PhotoOutput.hdrHEICData(image, depth: depth, exif: includeCaptureMetadata ? captureMetadata : nil,
                                       projection: projection, usesBackgroundDepthRaster: usesBackgroundDepthRaster,
                                       quality: quality)
        }
    }

    func writeAdaptiveHEIC(to url: URL, includeCaptureMetadata: Bool = PhotoExportPreferences.includesCaptureMetadata,
                           quality: Double = 0.97) throws {
        try write(to: url) {
            try PhotoOutput.gainMapData(image, format: .heic, depth: depth,
                                        exif: includeCaptureMetadata ? captureMetadata : nil, projection: projection,
                                        usesBackgroundDepthRaster: usesBackgroundDepthRaster, quality: quality)
        }
    }

    func writeJPEG(to url: URL, includeCaptureMetadata: Bool, quality: Double) throws {
        try write(to: url) {
            try PhotoOutput.jpegData(image, depth: depth, exif: includeCaptureMetadata ? captureMetadata : nil,
                                     projection: projection, quality: quality)
        }
    }

    func writePNG(to url: URL, includeCaptureMetadata: Bool = PhotoExportPreferences.includesCaptureMetadata,
                  compression: PhotoPNGCompression = .balanced, hdr: Bool = false) throws {
        try write(to: url) {
            let nativePNG = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: nativePNG) }
            guard let destination = CGImageDestinationCreateWithURL(nativePNG as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw PhotoCheckError("无法开始编码PNG。")
            }
            let properties = includeCaptureMetadata ? captureMetadata?.imageProperties : nil
            let metadata = try PhotoCompositionMetadata.make(projection: projection, width: image.width, height: image.height)
            let raster = try hdr ? PhotoOutput.hdrPNGImage(image) : PhotoOutput.sdrPNGImage(image)
            CGImageDestinationAddImageAndMetadata(destination, raster, metadata,
                                                  properties as CFDictionary?)
            guard CGImageDestinationFinalize(destination) else { throw PhotoCheckError("无法完成PNG编码。") }
            let encoded = try Data(contentsOf: nativePNG, options: .alwaysMapped)
            return try compression.recompress(encoded, requiringHDRSignal: hdr)
        }
    }

    func writePSD(to url: URL, includeCaptureMetadata: Bool = PhotoExportPreferences.includesCaptureMetadata) throws {
        guard let layers else { throw PhotoCheckError("当前摄影帧未采集PSD图层。") }
        try withDestination(url) {
            try layers.writePSD(to: url, master: image, projection: projection,
                                captureMetadata: includeCaptureMetadata ? captureMetadata : nil)
        }
    }

    private func write(to url: URL, encode: () throws -> Data) throws {
        try withDestination(url) {
            try Task.checkCancellation()
            let encoded = try encode()
            try Task.checkCancellation()
            let files = FileManager.default
            let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                          appropriateFor: url, create: true)
            defer { try? files.removeItem(at: directory) }
            let staged = directory.appending(path: "Photo")
            try encoded.write(to: staged, options: .withoutOverwriting)
            // Stage the synchronous write so cancellation can still stop publication.
            let status = try staged.withUnsafeFileSystemRepresentation { source in
                try url.withUnsafeFileSystemRepresentation { destination in
                    try Task.checkCancellation()
                    return Darwin.rename(source, destination)
                }
            }
            guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    private func withDestination(_ url: URL, write: () throws -> Void) throws {
        guard url.isFileURL else { throw PhotoCheckError("请选择本地保存位置。") }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        if let original = (try? sourceResource?.resolve()) ?? sourceURL {
            let originalPath = original.standardizedFileURL.resolvingSymlinksInPath()
            let destinationPath = url.standardizedFileURL.resolvingSymlinksInPath()
            let destinationID = try? destinationPath.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
            let originalID = try? originalPath.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
            guard destinationPath != originalPath && !(destinationID?.isEqual(originalID) ?? false) else {
                throw PhotoCheckError("请选择其他文件名，保留导入的照片原件。")
            }
        }
        try write()
    }
}
