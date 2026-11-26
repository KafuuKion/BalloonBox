import AppKit
import Foundation

enum PhotoExportPreferences {
    private static let key = "BalloonBox.export.includesBackgroundExif"

    static var includesCaptureMetadata: Bool {
        get { includesCaptureMetadata(in: .standard) }
        set { setIncludesCaptureMetadata(newValue, in: .standard) }
    }

    static func includesCaptureMetadata(in defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: key) as? Bool) ?? true
    }

    static func setIncludesCaptureMetadata(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(enabled, forKey: key)
    }
}

@MainActor
final class PhotoExportMetadataOption: NSButton {
    private let defaults: UserDefaults

    init(hasMetadata: Bool, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init(frame: .zero)
        setButtonType(.switch)
        title = "携带背景照片的拍摄信息（EXIF）"
        isEnabled = hasMetadata
        state = hasMetadata && PhotoExportPreferences.includesCaptureMetadata(in: defaults) ? .on : .off
        target = self
        action = #selector(selectionChanged)
        sizeToFit()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func selectionChanged() {
        PhotoExportPreferences.setIncludesCaptureMetadata(state == .on, in: defaults)
    }
}
