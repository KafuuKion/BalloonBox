import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceLayoutPresets {
    struct Preset: Codable, Equatable, Identifiable {
        let id: UUID
        let name: String
        let layout: WorkspacePanelActions.Layout
    }

    private struct Record: Codable, Equatable {
        var presets: [Preset] = []
        var startupLayout: WorkspacePanelActions.Layout?
    }

    static let shared = WorkspaceLayoutPresets()
    static let preferenceKey = "workspace.layoutPresets"

    @ObservationIgnored private let preferences: UserDefaults
    private var record: Record

    var presets: [Preset] { record.presets }
    var startupLayout: WorkspacePanelActions.Layout? { record.startupLayout }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        guard let data = preferences.data(forKey: Self.preferenceKey),
              let stored = try? JSONDecoder().decode(Record.self, from: data) else {
            record = Record()
            return
        }

        var ids: Set<UUID> = []
        var names: Set<String> = []
        let presets = stored.presets.filter { preset in
            guard Self.validName(preset.name) == preset.name, preset.layout.isValid else { return false }
            let name = Self.nameKey(preset.name)
            guard !ids.contains(preset.id), !names.contains(name) else { return false }
            ids.insert(preset.id)
            names.insert(name)
            return true
        }
        record = Record(presets: presets, startupLayout: stored.startupLayout.flatMap { $0.isValid ? $0 : nil })
    }

    func preset(named input: String) -> Preset? {
        guard let name = Self.validName(input) else { return nil }
        let key = Self.nameKey(name)
        return record.presets.first { Self.nameKey($0.name) == key }
    }

    @discardableResult
    func save(name input: String, layout: WorkspacePanelActions.Layout, replacing id: UUID? = nil) -> Bool {
        guard let name = Self.validName(input), layout.isValid else { return false }
        var updated = record
        let key = Self.nameKey(name)
        let matchingIndex = updated.presets.firstIndex { Self.nameKey($0.name) == key }
        if let id {
            guard let matchingIndex, updated.presets[matchingIndex].id == id else { return false }
            let existing = updated.presets[matchingIndex]
            updated.presets[matchingIndex] = Preset(id: existing.id, name: existing.name, layout: layout)
        } else {
            guard matchingIndex == nil else { return false }
            updated.presets.append(Preset(id: UUID(), name: name, layout: layout))
        }
        return store(updated)
    }

    func rename(_ id: UUID, to input: String) -> Bool {
        guard let name = Self.validName(input),
              let index = record.presets.firstIndex(where: { $0.id == id }),
              preset(named: name).map({ $0.id == id }) ?? true else { return false }
        var updated = record
        let preset = updated.presets[index]
        updated.presets[index] = Preset(id: id, name: name, layout: preset.layout)
        return store(updated)
    }

    func remove(_ id: UUID) {
        guard let index = record.presets.firstIndex(where: { $0.id == id }) else { return }
        var updated = record
        updated.presets.remove(at: index)
        _ = store(updated)
    }

    func remember(_ layout: WorkspacePanelActions.Layout?) {
        guard layout?.isValid != false, record.startupLayout != layout else { return }
        var updated = record
        updated.startupLayout = layout
        _ = store(updated)
    }

    private func store(_ updated: Record) -> Bool {
        guard updated != record else { return true }
        guard let data = try? JSONEncoder().encode(updated) else { return false }
        preferences.set(data, forKey: Self.preferenceKey)
        record = updated
        return true
    }

    private static func validName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("\0"), name.rangeOfCharacter(from: .newlines) == nil else { return nil }
        return name
    }

    private static func nameKey(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}
