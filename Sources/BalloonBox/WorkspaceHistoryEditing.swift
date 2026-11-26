import Foundation

extension SceneState {
    @discardableResult
    func edit<Result>(_ label: String, _ action: () throws -> Result) rethrows -> Result? {
        guard let sceneHistory else { return try action() }
        return try sceneHistory.perform(label, action)
    }

    @discardableResult
    func asyncEdit<Result>(_ label: String, _ action: @MainActor () async throws -> Result) async rethrows -> Result? {
        guard let sceneHistory else { return try await action() }
        return try await sceneHistory.performAsync(label, action)
    }
}
