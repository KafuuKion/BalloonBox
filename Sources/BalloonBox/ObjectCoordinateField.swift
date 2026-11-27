import SwiftUI

struct ObjectCoordinateField: View {
    let name: String
    let value: Float
    let onCommit: (Float) -> Void
    @Environment(\.locale) private var locale
    @FocusState private var isFocused: Bool
    @State private var draft = ObjectCoordinateDraft()

    var body: some View {
        TextField(name, text: Binding(
            get: { draft.display(value, focused: isFocused, locale: locale) },
            set: {
                if isFocused { draft.replace($0, current: value, locale: locale) }
            }
        ))
        .monospacedDigit()
        .focused($isFocused)
        .onSubmit(commit)
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
    }

    private func commit() {
        if let edited = draft.finish(current: value, locale: locale) { onCommit(edited) }
    }
}

// The visible rounded summary is never a coordinate edit.
struct ObjectCoordinateDraft {
    private var input: String?

    func display(_ value: Float, focused: Bool, locale: Locale) -> String {
        if let input { return input }
        let style = FloatingPointFormatStyle<Float>(locale: locale)
        return value.formatted(focused
            ? style.grouping(.never).precision(.significantDigits(1...9))
            : style.precision(.fractionLength(0...3)))
    }

    mutating func replace(_ text: String, current: Float, locale: Locale) {
        guard text != display(current, focused: true, locale: locale) else { return }
        input = text
    }

    mutating func finish(current: Float, locale: Locale) -> Float? {
        defer { input = nil }
        guard let input,
              let value = try? Float(input, format: .number.locale(locale), lenient: false),
              value.isFinite, value != current else { return nil }
        return value
    }
}
