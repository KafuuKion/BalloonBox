import AppKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ObjectExportLayout: Sendable {
    case merged, separate
}

enum ObjectExportFormat: String, CaseIterable, Sendable, Hashable {
    case png, psd

    var label: String {
        switch self {
        case .png: "透明 PNG"
        case .psd: "分图层 PSD"
        }
    }

    var contentType: UTType {
        switch self {
        case .png: .png
        case .psd: UTType(importedAs: "com.adobe.photoshop-image")
        }
    }

    func encode(_ objects: [WorkspaceObjectExport.Object], from renderer: PhotoObjectLayerRenderer,
                framing: ObjectExportFraming, to url: URL) throws {
        switch self {
        case .png:
            let image = try renderer.render(Set(objects.map(\.id))).pngImage(framing: framing)
            try Task.checkCancellation()
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw PhotoCheckError("无法创建透明 PNG 暂存文件。")
            }
            guard let encoder = CGImageDestinationCreateWithURL(url as CFURL, contentType.identifier as CFString, 1, nil)
            else { throw PhotoCheckError("无法开始编码透明 PNG。") }
            CGImageDestinationAddImage(encoder, image, nil)
            try Task.checkCancellation()
            let finished = CGImageDestinationFinalize(encoder)
            try Task.checkCancellation()
            guard finished else { throw PhotoCheckError("无法完成透明 PNG 编码。") }
        case .psd:
            let subjects = objects.map { PhotoLayerSubject(id: $0.id, name: $0.name) }
            try renderer.writePSD(subjects, framing: framing, to: url)
        }
    }
}

struct WorkspaceObjectExport: Sendable {
    struct Object: Sendable {
        let id: UUID
        let name: String
    }

    struct ItemResult: Sendable {
        let object: Object
        let file: URL?
        var failure: String? = nil
    }

    struct Result: Sendable, Identifiable {
        let id = UUID()
        let files: [URL]
        let items: [ItemResult]

        var skipped: [ItemResult] { items.filter { $0.file == nil && $0.failure == nil } }
        var failed: [ItemResult] { items.filter { $0.failure != nil } }
    }

    let request: PhotoBackground.RenderRequest
    let objects: [Object]
    let layout: ObjectExportLayout
    let framing: ObjectExportFraming
    let format: ObjectExportFormat

    var suggestedName: String {
        objects.count == 1 ? Self.filenameBase(objects[0].name) : "BalloonBox-所选物体"
    }

    @MainActor
    func chooseDestination(window: NSWindow?) async -> URL? {
        let panel: NSSavePanel
        switch layout {
        case .merged:
            let save = NSSavePanel()
            save.title = "导出所选物体 · \(format.label) · \(framing.label)"
            save.allowedContentTypes = [format.contentType]
            save.allowsOtherFileTypes = false
            save.isExtensionHidden = false
            save.nameFieldStringValue = suggestedName + "." + format.rawValue
            panel = save
        case .separate:
            let folder = NSOpenPanel()
            folder.title = "选择批量导出的文件夹"
            folder.prompt = "导出"
            folder.canChooseDirectories = true
            folder.canChooseFiles = false
            folder.allowsMultipleSelection = false
            panel = folder
        }
        panel.canCreateDirectories = true
        panel.message = format == .psd ? "只写入所选物体。关闭图层蒙版可显露导出画幅内被遮住的像素。"
            : "沿用当前场景和已对齐照片的遮挡，只写入所选物体的像素。"
        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await withCheckedContinuation { continuation in
                panel.begin { continuation.resume(returning: $0) }
            }
        }
        return response == .OK ? panel.url : nil
    }

    func write(to destination: URL) throws -> Result {
        try Task.checkCancellation()
        guard destination.isFileURL, !objects.isEmpty else { throw PhotoCheckError("请选择要导出的场景物体。") }
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let renderer = try request.objectLayerRenderer()
        switch layout {
        case .merged:
            try request.checkObjectExportDestination(destination)
            if format == .psd {
                // The streaming PSD writer already stages and publishes atomically.
                try format.encode(objects, from: renderer, framing: framing, to: destination)
                return Result(files: [destination], items: [])
            }
            let file = destination.deletingLastPathComponent().appendingPathComponent(".BalloonBox-\(UUID()).png")
            defer { try? FileManager.default.removeItem(at: file) }
            try format.encode(objects, from: renderer, framing: framing, to: file)
            try Task.checkCancellation()
            let status = file.withUnsafeFileSystemRepresentation { source in
                destination.withUnsafeFileSystemRepresentation { target in Darwin.rename(source, target) }
            }
            guard status == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return Result(files: [destination], items: [])
        case .separate:
            return try writeBatch(using: renderer, in: destination)
        }
    }

    private func writeBatch(using renderer: PhotoObjectLayerRenderer, in directory: URL) throws -> Result {
        let files = FileManager.default
        let staging = directory.appendingPathComponent(".BalloonBox-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }

        let staged = try objects.enumerated().map { index, object -> ItemResult in
            try Task.checkCancellation()
            let file = staging.appendingPathComponent("\(index).\(format.rawValue)")
            do {
                try format.encode([object], from: renderer, framing: framing, to: file)
            } catch PhotoObjectLayerError.noVisiblePixels where framing == .tight {
                return ItemResult(object: object, file: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return ItemResult(object: object, file: nil, failure: error.localizedDescription)
            }
            return ItemResult(object: object, file: file)
        }

        var published: [URL] = []
        var results: [ItemResult] = []
        do {
            for item in staged {
                try Task.checkCancellation()
                guard let file = item.file else {
                    results.append(item)
                    continue
                }
                do {
                    let target = try publish(file, named: item.object.name, in: directory)
                    published.append(target)
                    results.append(ItemResult(object: item.object, file: target))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    results.append(ItemResult(object: item.object, file: nil, failure: error.localizedDescription))
                }
            }
            try Task.checkCancellation()
            return Result(files: published, items: results)
        } catch {
            for file in published { try? files.removeItem(at: file) }
            throw error
        }
    }

    private func publish(_ file: URL, named name: String, in directory: URL) throws -> URL {
        let stem = Self.filenameBase(name)
        var suffix = 1
        while true {
            try Task.checkCancellation()
            let base = suffix == 1 ? stem : "\(stem)-\(suffix)"
            let target = directory.appendingPathComponent(base + "." + format.rawValue)
            do {
                try FileManager.default.moveItem(at: file, to: target)
                return target
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }

    private static func filenameBase(_ name: String) -> String {
        let separators = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let stem = name.components(separatedBy: separators).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var remainingBytes = 144
        let prefix = stem.prefix { character in
            let bytes = character.utf8.count
            guard bytes <= remainingBytes else { return false }
            remainingBytes -= bytes
            return true
        }
        return prefix.isEmpty ? "物体" : String(prefix)
    }
}
