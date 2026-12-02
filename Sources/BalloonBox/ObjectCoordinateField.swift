import SwiftUI

struct ObjectCoordinateField<Value: BinaryFloatingPoint>: View {
    let name: String
    let value: Value
    let onCommit: (Value) -> Void
    @Environment(\.locale) private var locale
    @FocusState private var isFocused: Bool
    @State private var draft = ObjectCoordinateDraft<Value>()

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
        .onExitCommand {
            if isFocused { draft = ObjectCoordinateDraft() }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
    }

    private func commit() {
        if let edited = draft.finish(current: value, locale: locale) { onCommit(edited) }
    }
}

// The visible rounded summary is never a coordinate edit.
struct ObjectCoordinateDraft<Value: BinaryFloatingPoint> {
    private var input: String?

    func display(_ value: Value, focused: Bool, locale: Locale) -> String {
        if let input { return input }
        let style = FloatingPointFormatStyle<Value>(locale: locale)
        let digits = Value.significandBitCount <= Float.significandBitCount ? 9 : 17
        return (focused
            ? style.grouping(.never).precision(.significantDigits(1...digits))
            : style.precision(.fractionLength(0...3))).format(value)
    }

    mutating func replace(_ text: String, current: Value, locale: Locale) {
        guard text != display(current, focused: true, locale: locale) else { return }
        input = text
    }

    mutating func finish(current: Value, locale: Locale) -> Value? {
        defer { input = nil }
        guard let input else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let format = FloatingPointFormatStyle<Value>(locale: locale)
        guard let match = try? format.consuming(text, startingAt: text.startIndex, in: text.startIndex..<text.endIndex),
              match.upperBound == text.endIndex,
              match.output.isFinite, match.output != current else { return nil }
        return match.output
    }
}
