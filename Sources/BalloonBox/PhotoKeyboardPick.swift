import AppKit
import SwiftUI

/// A keyboard stand-in for the pointer on the photo and depth canvases. While a canvas has keyboard focus
/// and offers a point pick, arrow keys move a cursor by one point and Shift+arrow by ten, as nudging does in
/// macOS editors; Return or Space picks there, as a click at the cursor would, and Esc cancels.
enum PhotoKeyboardPickCommand: Equatable {
    case move(CGSize)
    case pick
    case cancel

    static let step: CGFloat = 1
    static let fastStep: CGFloat = 10
    private static let modifierKeys: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    private static let escapeKeyCode: UInt16 = 53

    /// Nil for other keys, or for arrows held with any modifier but Shift. Space is a pick only where
    /// `spacePicks` is true: the depth canvas holds Space to pan and picks on a Space tap instead.
    init?(_ event: NSEvent, spacePicks: Bool) {
        let modifiers = event.modifierFlags.intersection(Self.modifierKeys)
        let arrows: [NSEvent.SpecialKey: CGSize] = [
            .upArrow: CGSize(width: 0, height: -1), .downArrow: CGSize(width: 0, height: 1),
            .leftArrow: CGSize(width: -1, height: 0), .rightArrow: CGSize(width: 1, height: 0),
        ]
        if let key = event.specialKey, let direction = arrows[key] {
            guard modifiers.isSubset(of: .shift) else { return nil }
            let step = modifiers.contains(.shift) ? Self.fastStep : Self.step
            self = .move(CGSize(width: direction.width * step, height: direction.height * step))
            return
        }
        guard modifiers.isEmpty else { return nil }
        if event.specialKey == .carriageReturn || event.specialKey == .enter || event.specialKey == .newline {
            self = .pick
        } else if event.keyCode == Self.escapeKeyCode {
            self = .cancel
        } else if spacePicks, event.charactersIgnoringModifiers == " " {
            self = .pick
        } else {
            return nil
        }
    }

    static let hint = "可用方向键移动取点光标，按住 Shift 移动更快，按 Return 或空格在光标处取点，按 Esc 取消。"

    /// The cursor's place in the picture, for VoiceOver.
    static func position(_ point: SIMD2<Double>) -> String {
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        return "取点光标：水平 \(point.x.formatted(percent))，垂直 \(point.y.formatted(percent))"
    }

    /// Asks VoiceOver to read the result of a keyboard pick, which changes no focused value.
    @MainActor
    static func announce(_ text: String) {
        guard let window = NSApp?.keyWindow ?? NSApp?.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}

/// The keyboard cursor: the system focus colour, so it reads as keyboard focus and stands apart from
/// the white sample and reference markers.
struct PhotoKeyboardPickMark: View {
    var body: some View {
        let focus = Color(nsColor: .keyboardFocusIndicatorColor)
        ZStack {
            Circle().stroke(.black.opacity(0.55), lineWidth: 3.5)
            Circle().stroke(focus, lineWidth: 2)
            Path { cross in
                for (start, end) in [((11.0, 0.0), (11.0, 7.0)), ((11.0, 15.0), (11.0, 22.0)),
                                     ((0.0, 11.0), (7.0, 11.0)), ((15.0, 11.0), (22.0, 11.0))] {
                    cross.move(to: CGPoint(x: start.0, y: start.1))
                    cross.addLine(to: CGPoint(x: end.0, y: end.1))
                }
            }
            .stroke(.white, lineWidth: 1.5)
            .shadow(color: .black, radius: 1)
        }
        .frame(width: 22, height: 22)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
