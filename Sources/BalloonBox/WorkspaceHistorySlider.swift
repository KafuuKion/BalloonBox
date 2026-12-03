import SwiftUI

struct WorkspaceHistorySlider: View {
    let scene: SceneState
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let title: LocalizedStringKey
    let action: String
    var step: Double? = nil
    var holdsPhotographyPreview = false
    /// Pointer down and up on the slider, and a release when the slider goes away mid-drag.
    var onEditingChanged: ((Bool) -> Void)? = nil
    @Environment(\.appearsActive) private var windowActive
    @State private var token: UUID?
    @State private var initialValue: Double?

    var body: some View {
        Group {
            if let step {
                Slider(value: trackedValue, in: range, step: step, onEditingChanged: editingChanged) { Text(title) }
            } else {
                Slider(value: trackedValue, in: range, onEditingChanged: editingChanged) { Text(title) }
            }
        }
        .onChange(of: windowActive) { _, active in
            if !active { endRecording() }
        }
        .onDisappear {
            if initialValue != nil { onEditingChanged?(false) }
            finish()
        }
    }

    private var trackedValue: Binding<Double> {
        Binding(get: { value.wrappedValue }, set: { newValue in
            guard newValue != value.wrappedValue else { return }
            if initialValue != nil {
                if let history = scene.sceneHistory, !history.owns(token) { return }
                value.wrappedValue = newValue
            } else {
                scene.edit(action) { value.wrappedValue = newValue }
            }
        })
    }

    private func editingChanged(_ editing: Bool) {
        onEditingChanged?(editing)
        if editing {
            guard initialValue == nil || (scene.sceneHistory != nil && token == nil) else { return }
            initialValue = value.wrappedValue
            token = scene.sceneHistory?.begin(action, holdsPhotographyPreview: holdsPhotographyPreview,
                                               onInterrupt: endRecording)
        } else {
            finish()
        }
    }

    // An undo or another control can take ownership while the pointer is still down.
    // Keep initialValue until release so subsequent samples from that drag stay ignored.
    private func endRecording() {
        guard let initialValue, let token else { return }
        scene.sceneHistory?.end(token, changed: value.wrappedValue != initialValue)
        self.token = nil
    }

    private func finish() {
        endRecording()
        initialValue = nil
    }
}
