import CryptoKit
import Darwin
import Foundation
import zlib

/// Single-file project framing, shared with Quick Look. All lengths are little-endian UInt64.
/// The header contains the magic and the lengths of preview, scene JSON and original photo,
/// followed by those sections in that order. A zero attachment length means absent.
/// The compressed variant is a standard gzip stream of the same bytes.
final class ProjectAttachmentArchive: @unchecked Sendable {
    private static let magic = Data("BBPROJ1\n".utf8)
    private static let headerSize = 32
    private static let chunkSize = 1024 * 1024
    private static let maximumPreviewBytes = 5 * 1024 * 1024

    enum ArchiveError: LocalizedError {
        case invalidArchive
        case writeFailed
        case originalChanged
        case destinationChanged

        var errorDescription: String? {
            switch self {
            case .invalidArchive: "项目容器不完整或无法识别。"
            case .writeFailed: "无法写入项目容器。"
            case .originalChanged: "背景原图的内容已改变。请选择原图或它的逐字节副本。"
            case .destinationChanged: "确认保存后，目标文件已更换、移走或新建。未保存的更改仍在工作区。请选择「另存项目…」重新确认保存位置。"
            }
        }
    }

    enum DestinationIdentity: Codable, Equatable, Sendable {
        case absent
        case existing(device: dev_t, inode: ino_t, size: off_t, modificationTime: Int, modificationNanoseconds: Int,
                      changeTime: Int, changeNanoseconds: Int)

        init(at url: URL) throws {
            var info = stat()
            if lstat(url.path, &info) == 0 {
                self = .existing(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                                 modificationTime: info.st_mtimespec.tv_sec, modificationNanoseconds: info.st_mtimespec.tv_nsec,
                                 changeTime: info.st_ctimespec.tv_sec, changeNanoseconds: info.st_ctimespec.tv_nsec)
            } else {
                let code = errno
                guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
                self = .absent
            }
        }
    }

    struct Photo: Sendable {
        fileprivate let archive: ProjectAttachmentArchive

        /// The temporary file is private and exists only while the native decoder reads it.
        func withOriginalFile<T>(verifying fingerprint: String, _ body: (URL) throws -> T) throws -> T {
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appending(path: "photo")
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ArchiveError.writeFailed }
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try copy(verifying: fingerprint) { try file.write(contentsOf: $0) }
            try file.close()
            return try body(url)
        }

        fileprivate func copy(verifying fingerprint: String, _ write: (Data) throws -> Void) throws {
            try archive.withReader { reader in
                try reader.seek(to: archive.photoOffset)
                try Self.copy(count: archive.photoBytes, fingerprint: fingerprint, read: reader.read, write: write)
                try archive.requireEnd(of: reader)
            }
        }

        fileprivate static func copy(count: Int64, fingerprint: String, read: (Int) throws -> Data,
                                     write: (Data) throws -> Void) throws {
            guard count > 0 else { throw ArchiveError.invalidArchive }
            var digest = SHA256()
            var remaining = count
            while remaining > 0 {
                try Task.checkCancellation()
                let chunk = try read(Int(min(remaining, Int64(ProjectAttachmentArchive.chunkSize))))
                guard !chunk.isEmpty else { throw ArchiveError.invalidArchive }
                remaining -= Int64(chunk.count)
                digest.update(data: chunk)
                try write(chunk)
            }
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == fingerprint.lowercased() else {
                throw ArchiveError.originalChanged
            }
        }
    }

    enum PhotoInput: Sendable {
        case file(URL, fingerprint: String)
        case embedded(Photo, fingerprint: String)
    }

    private let file: FileHandle
    private let lock = NSLock()
    private let previewBytes: Int64
    private let sceneBytes: Int64
    private let photoBytes: Int64
    private let fileBytes: Int64
    let isCompressed: Bool

    private var sceneOffset: Int64 { Int64(Self.headerSize) + previewBytes }
    private var photoOffset: Int64 { sceneOffset + sceneBytes }
    var originalPhoto: Photo? { photoBytes == 0 ? nil : Photo(archive: self) }

    private init(file: FileHandle, previewBytes: Int64, sceneBytes: Int64, photoBytes: Int64, fileBytes: Int64,
                 isCompressed: Bool) {
        self.file = file
        self.previewBytes = previewBytes
        self.sceneBytes = sceneBytes
        self.photoBytes = photoBytes
        self.fileBytes = fileBytes
        self.isCompressed = isCompressed
    }

    static func open(at url: URL) throws -> ProjectAttachmentArchive? {
        try open(at: url, requiresCompleteArchive: true)
    }

    private static func open(at url: URL, requiresCompleteArchive: Bool) throws -> ProjectAttachmentArchive? {
        let file = try FileHandle(forReadingFrom: url)
        let compressed = try file.read(upToCount: 2) == Data([0x1f, 0x8b])
        guard let byteCount = Int64(exactly: try file.seekToEnd()) else { throw ArchiveError.invalidArchive }
        try file.seek(toOffset: 0)
        let reader = try Reader(file: file, compressed: compressed)
        guard try reader.read(magic.count) == magic else {
            if compressed { throw ArchiveError.invalidArchive }
            return nil
        }
        let header = try reader.read(headerSize - magic.count)
        guard header.count == headerSize - magic.count else { throw ArchiveError.invalidArchive }
        let sizes = header.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: MemoryLayout<UInt64>.size).map {
                UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt64.self))
            }
        }
        let preview = sizes[0], scene = sizes[1], photo = sizes[2]
        guard preview <= maximumPreviewBytes, scene > 0,
              scene <= UInt64(Int64.max) - UInt64(headerSize) - preview,
              photo <= UInt64(Int64.max) - UInt64(headerSize) - preview - scene,
              compressed || !requiresCompleteArchive || UInt64(byteCount) == UInt64(headerSize) + preview + scene + photo else {
            throw ArchiveError.invalidArchive
        }
        return ProjectAttachmentArchive(file: file, previewBytes: Int64(preview), sceneBytes: Int64(scene),
                                        photoBytes: Int64(photo), fileBytes: byteCount, isCompressed: compressed)
    }

    /// Quick Look only reads the header and optional preview section.
    static func readPreview(from url: URL) throws -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // The saved image precedes the scene and photo attachment in both container variants.
        return try open(at: url, requiresCompleteArchive: false)?.readPreview()
    }

    func readPreview() throws -> Data? {
        guard previewBytes > 0 else { return nil }
        return try withReader { reader in
            try reader.seek(to: Int64(Self.headerSize))
            return try reader.readSection(count: previewBytes)
        }
    }

    func readScene() throws -> Data {
        try withReader { reader in
            try reader.seek(to: sceneOffset)
            let scene = try reader.readSection(count: sceneBytes)
            if photoBytes == 0 { try requireEnd(of: reader) }
            return scene
        }
    }

    private func requireEnd(of reader: Reader) throws {
        try reader.requireEnd()
        guard isCompressed else { return }

        // A seek followed by an exact-size read can leave Apple's gzread at EOF
        // without reporting a short trailer. Verify the writer's single-member ISIZE.
        let sizeBytes = MemoryLayout<UInt32>.size
        guard fileBytes >= 18 else { throw ArchiveError.invalidArchive }
        var size: UInt32 = 0
        let count = withUnsafeMutableBytes(of: &size) {
            pread(file.fileDescriptor, $0.baseAddress, sizeBytes, fileBytes - Int64(sizeBytes))
        }
        guard count == sizeBytes, UInt32(littleEndian: size) == UInt32(truncatingIfNeeded: photoOffset + photoBytes) else {
            throw ArchiveError.invalidArchive
        }
    }

    private func withReader<T>(_ body: (Reader) throws -> T) throws -> T {
        // dup keeps the opened project available after Finder moves it or Save replaces it.
        // Duplicated descriptors share the offset, so reset and use them under one lock.
        try lock.withLock {
            try file.seek(toOffset: 0)
            return try body(Reader(file: file, compressed: isCompressed))
        }
    }

    static func write(scene: Data, photo: PhotoInput?, preview: Data?, compressed: Bool, to url: URL,
                      destinationIdentity: DestinationIdentity? = nil) throws {
        let previewBytes = preview?.count ?? 0
        guard !scene.isEmpty, previewBytes <= maximumPreviewBytes else { throw ArchiveError.invalidArchive }
        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                     appropriateFor: url.deletingLastPathComponent(), create: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = directory.appending(path: "Project")
        // Default creation mode is 0o666 masked by umask, like any newly saved document.
        guard FileManager.default.createFile(atPath: draft.path, contents: nil) else { throw ArchiveError.writeFailed }
        let output = try Writer(url: draft, compressed: compressed)

        func writeSections(photoBytes: Int64) throws {
            var header = magic
            for size in [UInt64(previewBytes), UInt64(scene.count), UInt64(photoBytes)] {
                var littleEndian = size.littleEndian
                withUnsafeBytes(of: &littleEndian) { header.append(contentsOf: $0) }
            }
            try output.write(header)
            if let preview { try output.write(preview) }
            try output.write(scene)
        }

        switch photo {
        case .file(let source, let fingerprint):
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            guard let count = Int64(exactly: try input.seekToEnd()) else { throw ArchiveError.invalidArchive }
            try input.seek(toOffset: 0)
            try writeSections(photoBytes: count)
            try Photo.copy(count: count, fingerprint: fingerprint, read: { try input.read(upToCount: $0) ?? Data() },
                           write: output.write)
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw ArchiveError.originalChanged }
        case .embedded(let source, let fingerprint):
            try writeSections(photoBytes: source.archive.photoBytes)
            try source.copy(verifying: fingerprint, output.write)
        case nil:
            try writeSections(photoBytes: 0)
        }
        try output.finish()
        try Task.checkCancellation()
        if let destinationIdentity {
            guard try DestinationIdentity(at: url) == destinationIdentity else { throw ArchiveError.destinationChanged }
            if destinationIdentity == .absent {
                try publishNew(draft, at: url)
                return
            }
        }
        // The replacement directory is on the destination volume, so either path publishes in one operation.
        var existing = stat()
        if lstat(url.path, &existing) == 0, existing.st_mode & S_IFMT == S_IFREG {
            // Overwriting keeps the file's permissions, Finder tags and creation date.
            _ = try FileManager.default.replaceItemAt(url, withItemAt: draft)
        } else {
            guard rename(draft.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    /// Moves a finished draft to a path that must still be free; a file appearing there is `destinationChanged`.
    /// exFAT, SMB and some other volumes lack RENAME_EXCL. They publish through a hard link instead, or,
    /// without links, by replacing an exclusively created empty placeholder once it is confirmed unchanged.
    static func publishNew(_ draft: URL, at destination: URL) throws {
        func failure(_ code: Int32) -> Error {
            code == EEXIST ? ArchiveError.destinationChanged : POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        if renamex_np(draft.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        var code = errno
        guard [ENOTSUP, EOPNOTSUPP, EINVAL].contains(code) else { throw failure(code) }

        if link(draft.path, destination.path) == 0 {
            // The draft's own folder is removed after publishing, so a leftover draft name is harmless.
            unlink(draft.path)
            return
        }
        code = errno
        guard [ENOTSUP, EOPNOTSUPP, EINVAL, EPERM].contains(code) else { throw failure(code) }

        let placeholder = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard placeholder >= 0 else { throw failure(errno) }
        var created = stat()
        let described = fstat(placeholder, &created)
        code = errno
        close(placeholder)
        guard described == 0 else {
            unlink(destination.path)
            throw failure(code)
        }
        func holdsPlaceholder() -> Bool {
            var current = stat()
            return lstat(destination.path, &current) == 0 && current.st_dev == created.st_dev &&
                current.st_ino == created.st_ino && current.st_mode & S_IFMT == S_IFREG && current.st_size == 0
        }
        guard holdsPlaceholder() else { throw ArchiveError.destinationChanged }
        guard rename(draft.path, destination.path) == 0 else {
            code = errno
            if holdsPlaceholder() { unlink(destination.path) }
            throw failure(code)
        }
    }

    private final class Reader {
        private let stream: gzFile

        init(file: FileHandle, compressed: Bool) throws {
            let descriptor = dup(file.fileDescriptor)
            guard descriptor >= 0 else { throw ArchiveError.invalidArchive }
            guard let stream = gzdopen(descriptor, "rb") else {
                close(descriptor)
                throw ArchiveError.invalidArchive
            }
            // Use the buffered inflate path so an exact-size read still checks the gzip trailer.
            if compressed, gzbuffer(stream, UInt32(ProjectAttachmentArchive.chunkSize)) != 0 {
                gzclose_r(stream)
                throw ArchiveError.invalidArchive
            }
            self.stream = stream
        }

        deinit { gzclose_r(stream) }

        func seek(to offset: Int64) throws {
            guard gzseek(stream, Int(offset), SEEK_SET) == offset else { throw ArchiveError.invalidArchive }
        }

        func read(_ count: Int) throws -> Data {
            var data = Data(count: count)
            let received = data.withUnsafeMutableBytes { gzread(stream, $0.baseAddress, UInt32(count)) }
            var status: Int32 = Z_OK
            gzerror(stream, &status)
            guard received >= 0, status == Z_OK || status == Z_STREAM_END else { throw ArchiveError.invalidArchive }
            data.count = Int(received)
            return data
        }

        func readSection(count: Int64) throws -> Data {
            var data = Data()
            var remaining = count
            while remaining > 0 {
                try Task.checkCancellation()
                let chunk = try read(Int(min(remaining, Int64(ProjectAttachmentArchive.chunkSize))))
                guard !chunk.isEmpty else { throw ArchiveError.invalidArchive }
                data.append(chunk)
                remaining -= Int64(chunk.count)
            }
            return data
        }

        func requireEnd() throws {
            guard try read(1).isEmpty else { throw ArchiveError.invalidArchive }
        }
    }

    private final class Writer {
        private var stream: gzFile?

        init(url: URL, compressed: Bool) throws {
            guard let stream = gzopen(url.path, compressed ? "wb" : "wbT") else { throw ArchiveError.writeFailed }
            self.stream = stream
        }

        deinit { if let stream { gzclose_w(stream) } }

        func write(_ data: Data) throws {
            guard let stream else { throw ArchiveError.writeFailed }
            try data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: ProjectAttachmentArchive.chunkSize) {
                    try Task.checkCancellation()
                    let count = min(bytes.count - offset, ProjectAttachmentArchive.chunkSize)
                    guard gzwrite(stream, bytes.baseAddress?.advanced(by: offset), UInt32(count)) == count else {
                        throw ArchiveError.writeFailed
                    }
                }
            }
        }

        func finish() throws {
            guard let stream else { throw ArchiveError.writeFailed }
            self.stream = nil
            guard gzclose_w(stream) == Z_OK else { throw ArchiveError.writeFailed }
        }
    }
}
