import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoExportSnapshot: Sendable {
    let image: CGImage
    let mode: PhotoBackground.RenderMode
    private let sourceURL: URL?
    private let sourceResource: SceneDocument.Resource?

    init(frame: PhotoBackground.Frame) {
        image = frame.image
        mode = frame.mode
        sourceURL = frame.sourceURL
        sourceResource = frame.sourceResource
    }

    func writeHDRHEIC(to url: URL) throws {
        try write(to: url) { try PhotoOutput.hdrHEICData(image) }
    }

    func writePNG(to url: URL) throws {
        try write(to: url) {
            let encoded = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else {
                throw PhotoCheckError("无法开始编码PNG。")
            }
            CGImageDestinationAddImage(destination, try PhotoOutput.sdrPNGImage(image), nil)
            guard CGImageDestinationFinalize(destination) else { throw PhotoCheckError("无法完成PNG编码。") }
            return encoded as Data
        }
    }

    private func write(to url: URL, encode: () throws -> Data) throws {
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
        try encode().write(to: url, options: .atomic)
    }
}
