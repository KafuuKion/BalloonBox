import AppKit
import Foundation
import UniformTypeIdentifiers

enum PhotoExportFormat: String, CaseIterable {
    case heic, adaptiveHEIC, jpeg, png, hdrPNG, psd

    func label(hasDepth: Bool?) -> String {
        switch self {
        case .heic: hasDepth.map { $0 ? "HDR HEIC（含深度）" : "HDR HEIC（仅颜色）" } ?? "HDR HEIC"
        case .adaptiveHEIC: hasDepth.map { $0 ? "自适应 HDR HEIC（含深度）" : "自适应 HDR HEIC（仅颜色）" } ?? "自适应 HDR HEIC"
        case .jpeg: hasDepth == true ? "JPEG（含深度）" : "JPEG"
        case .png: "SDR PNG"
        case .hdrPNG: "HDR PNG（16 位 PQ，仅颜色）"
        case .psd: "32位分图层 PSD（含深度）"
        }
    }

    var type: UTType {
        switch self {
        case .heic, .adaptiveHEIC: .heic
        case .jpeg: .jpeg
        case .png, .hdrPNG: .png
        case .psd: UTType(importedAs: "com.adobe.photoshop-image")
        }
    }

    var filenameExtension: String {
        switch self {
        case .adaptiveHEIC: "heic"
        case .hdrPNG: "png"
        default: rawValue
        }
    }

    var defaultQuality: Int? {
        switch self {
        case .heic, .adaptiveHEIC: 97
        case .jpeg: 90
        case .png, .hdrPNG, .psd: nil
        }
    }
}

enum PhotoExportPreferences {
    private static let captureMetadataKey = "BalloonBox.export.includesBackgroundExif"
    private static let pngCompressionKey = "BalloonBox.export.png.compression"

    static var includesCaptureMetadata: Bool {
        get { includesCaptureMetadata(in: .standard) }
        set { setIncludesCaptureMetadata(newValue, in: .standard) }
    }

    static func includesCaptureMetadata(in defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: captureMetadataKey) as? Bool) ?? true
    }

    static func setIncludesCaptureMetadata(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(enabled, forKey: captureMetadataKey)
    }

    static func quality(for format: PhotoExportFormat, in defaults: UserDefaults = .standard) -> Int? {
        guard let fallback = format.defaultQuality else { return nil }
        let value = (defaults.object(forKey: qualityKey(for: format)) as? Int) ?? fallback
        return min(100, max(0, value))
    }

    static func setQuality(_ quality: Int, for format: PhotoExportFormat, in defaults: UserDefaults = .standard) {
        guard format.defaultQuality != nil else { return }
        defaults.set(min(100, max(0, quality)), forKey: qualityKey(for: format))
    }

    static func pngCompression(in defaults: UserDefaults = .standard) -> PhotoPNGCompression {
        PhotoPNGCompression(rawValue: defaults.integer(forKey: pngCompressionKey)) ?? .balanced
    }

    static func setPNGCompression(_ compression: PhotoPNGCompression, in defaults: UserDefaults = .standard) {
        defaults.set(compression.rawValue, forKey: pngCompressionKey)
    }

    private static func qualityKey(for format: PhotoExportFormat) -> String {
        "BalloonBox.export.\(format.rawValue).quality"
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


@MainActor
final class PhotoExportOptions: NSStackView {
    enum Encoding: Sendable {
        case heic(quality: Double)
        case adaptiveHEIC(quality: Double)
        case jpeg(quality: Double)
        case png(compression: PhotoPNGCompression)
        case hdrPNG(compression: PhotoPNGCompression)
        case psd
    }

    private let format: PhotoExportFormat
    private let defaults: UserDefaults
    private let metadataOption: PhotoExportMetadataOption
    private let qualitySlider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let qualityValue = NSTextField(labelWithString: "")
    private let pngCompressionMenu = NSPopUpButton(frame: .zero, pullsDown: false)

    var includesCaptureMetadata: Bool { metadataOption.state == .on }

    var encoding: Encoding {
        switch format {
        case .heic: .heic(quality: Double(qualitySlider.integerValue) / 100)
        case .adaptiveHEIC: .adaptiveHEIC(quality: Double(qualitySlider.integerValue) / 100)
        case .jpeg: .jpeg(quality: Double(qualitySlider.integerValue) / 100)
        case .png: .png(compression: pngCompression)
        case .hdrPNG: .hdrPNG(compression: pngCompression)
        case .psd: .psd
        }
    }

    init(format: PhotoExportFormat, hasMetadata: Bool, defaults: UserDefaults = .standard) {
        self.format = format
        self.defaults = defaults
        metadataOption = PhotoExportMetadataOption(hasMetadata: hasMetadata, defaults: defaults)
        super.init(frame: .zero)

        orientation = .vertical
        alignment = .leading
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        if let quality = PhotoExportPreferences.quality(for: format, in: defaults) {
            qualitySlider.integerValue = quality
            qualitySlider.isContinuous = true
            qualitySlider.target = self
            qualitySlider.action = #selector(qualityChanged)
            qualitySlider.setAccessibilityLabel("画质")
            qualitySlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
            qualityValue.stringValue = "\(quality)%"
            qualityValue.alignment = .right
            qualityValue.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
            addArrangedSubview(row([NSTextField(labelWithString: "画质"), qualitySlider, qualityValue]))
        } else if format.type == .png {
            for compression in PhotoPNGCompression.allCases {
                pngCompressionMenu.addItem(withTitle: compression.label)
                pngCompressionMenu.lastItem?.tag = compression.rawValue
            }
            pngCompressionMenu.selectItem(withTag: PhotoExportPreferences.pngCompression(in: defaults).rawValue)
            pngCompressionMenu.target = self
            pngCompressionMenu.action = #selector(pngCompressionChanged)
            pngCompressionMenu.setAccessibilityLabel("PNG压缩（无损）")
            pngCompressionMenu.toolTip = "各档保留相同画面、透明度和色彩。更强压缩通常耗时更长。"
            addArrangedSubview(row([NSTextField(labelWithString: "PNG压缩（无损）"), pngCompressionMenu]))
        }
        if format == .jpeg || format == .adaptiveHEIC || format == .hdrPNG {
            let text = format != .hdrPNG
                ? "有HDR高光时一并保存增益图。普通查看器显示SDR画面，纯SDR画面按SDR保存。"
                : "需要支持 BT.2100 PQ PNG 的查看器。此格式只保存颜色。"
            let note = NSTextField(labelWithString: text)
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = .secondaryLabelColor
            addArrangedSubview(note)
        }
        addArrangedSubview(metadataOption)
        setFrameSize(fittingSize)
    }

    required init?(coder: NSCoder) { nil }

    private var pngCompression: PhotoPNGCompression {
        PhotoPNGCompression(rawValue: pngCompressionMenu.selectedTag()) ?? .balanced
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    @objc private func qualityChanged() {
        let quality = qualitySlider.integerValue
        qualityValue.stringValue = "\(quality)%"
        PhotoExportPreferences.setQuality(quality, for: format, in: defaults)
    }

    @objc private func pngCompressionChanged() {
        PhotoExportPreferences.setPNGCompression(pngCompression, in: defaults)
    }
}
