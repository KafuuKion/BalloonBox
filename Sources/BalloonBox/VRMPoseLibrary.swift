import Foundation
import Observation

@MainActor
@Observable
final class VRMPoseLibrary {
    struct Entry: Identifiable, Equatable {
        let name: String
        var id: String { name }
    }

    enum Failure: LocalizedError {
        case invalidName, duplicateName, unavailable

        var errorDescription: String? {
            switch self {
            case .invalidName: "请输入有效的姿势名称。"
            case .duplicateName: "已有同名姿势。"
            case .unavailable: "此姿势已移出列表。"
            }
        }
    }

    static let local = VRMPoseLibrary(directory: URL.applicationSupportDirectory
        .appendingPathComponent("BalloonBox/PosePresets", isDirectory: true))

    private static let suffix = ".balloonbox-pose.json"
    private let directory: URL
    private let files = FileManager.default
    private(set) var entries: [Entry] = []

    init(directory: URL) { self.directory = directory }

    func reload() throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        do {
            let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            entries = urls.compactMap { url in
                let filename = url.lastPathComponent
                guard filename.hasSuffix(Self.suffix), let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
                return Entry(name: String(filename.dropLast(Self.suffix.count)))
            }
            sortEntries()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            entries = []
        }
    }

    func capture(from stage: VRMPhotoStage, for id: UUID) throws -> Entry {
        let preset = try stage.makePosePreset(for: id)
        return try insert(base: "姿势") { try preset.write(to: $0) }
    }

    func duplicate(_ entry: Entry) throws -> Entry {
        let source = try existingURL(entry)
        return try insert(base: entry.name + " 副本") { try files.copyItem(at: source, to: $0) }
    }

    func rename(_ entry: Entry, to input: String) throws -> Entry {
        let source = try existingURL(entry)
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0"),
              name.rangeOfCharacter(from: .newlines) == nil else { throw Failure.invalidName }
        guard name != entry.name else { return entry }

        let destination = url(name)
        do {
            try files.moveItem(at: source, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw Failure.duplicateName
        }
        let renamed = Entry(name: name)
        entries = entries.map { $0 == entry ? renamed : $0 }
        sortEntries()
        return renamed
    }

    func apply(_ entry: Entry, to stage: VRMPhotoStage, for id: UUID) throws {
        try stage.applyPosePreset(VRMPosePreset.read(from: existingURL(entry)), to: id)
    }

    private func existingURL(_ entry: Entry) throws -> URL {
        guard entries.contains(entry) else { throw Failure.unavailable }
        return url(entry.name)
    }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name + Self.suffix, isDirectory: false) }

    private func insert(base: String, prepare: (URL) throws -> Void) throws -> Entry {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        defer { try? files.removeItem(at: staged) }
        try prepare(staged)

        var number = 1
        while true {
            let name = number == 1 ? base : "\(base) \(number)"
            do {
                try files.moveItem(at: staged, to: url(name))
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
                continue
            }
            let entry = Entry(name: name)
            entries.append(entry)
            sortEntries()
            return entry
        }
    }

    private func sortEntries() {
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
