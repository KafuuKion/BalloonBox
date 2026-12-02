import Foundation

/// This is the standalone Linux staging document, not a BalloonBox production scene.
public struct StaticStageDocument: Codable, Sendable {
    public static let formatName = "balloonbox-linux-static-stage/2"
    private static let clipboardFormat = "balloonbox-linux-stage-objects/1"
    private static let legacyFormat = "balloonbox-linux-static-stage/1"

    public struct Anchor: Codable, Sendable {
        public var enabled: Bool
        /// Bound anchors are in original asset space; disabled anchors remain in stage space.
        public var pointM: [Double]
    }

    public struct PortablePose: Codable, Sendable {
        public let version: Int
        public let modelSHA256: String
        public let requestedInstance: String?
        public let jointLocalRotation: [String: [Double]]
        public let hipsTranslationM: [Double]?
        public let meshExpressions: [String: Double]?
    }

    /// Optional source for re-editing a frozen actor. The sampled pose is
    /// stored independently and does not need the original animation.
    public struct MotionFrame: Codable, Sendable {
        public enum Effect: String, Codable, Sendable { case bones, face }
        public var asset: String
        public let sourceSHA256, actorSHA256: String
        public let clipIndex: Int
        public let timeS: Double
        public let effect: Effect
    }

    public struct Object: Codable, Sendable {
        public struct MaterialOverride: Codable, Sendable {
            public let rgb: [Double]?
            public let metallic, roughness: Double?

            fileprivate var isUsable: Bool {
                (rgb.map { $0.count == 3 && $0.allSatisfy { (0...1).contains($0) } } ?? true)
                    && (metallic.map { (0...1).contains($0) } ?? true)
                    && (roughness.map { (0...1).contains($0) } ?? true)
            }
        }

        public let id: UUID
        public var asset: String
        public var displayName: String?
        /// A composition choice, not removal or a simulation flag. Older files are visible.
        public var hidden: Bool?
        public var translationM: [Double]
        public var rotationDegrees: [Double]
        public var uniformScale: Double?
        /// Identity of a versioned, bundled standard mesh; exact SHA still authoritative.
        public var builtinProp: String?
        public var sourceSHA256: String?
        public var anchor: Anchor?
        public var expressionWeights: [String: Double]?
        /// Static source material slots; original geometry and textures remain outside the scene.
        public var materialOverrides: [String: MaterialOverride]?
        public var portablePose: PortablePose?
        /// Preserve the most recent source in the original field so legacy
        /// readers can still open the actor and revisit that source.
        public var motionFrame: MotionFrame?
        public var secondaryMotionFrame: MotionFrame?

        private enum CodingKeys: String, CodingKey {
            case id, asset, displayName, hidden, translationM, rotationDegrees, uniformScale, builtinProp, sourceSHA256, anchor, expressionWeights, portablePose
            case motionFrame, secondaryMotionFrame, materialOverrides
        }

        public init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: CodingKeys.self)
            id = try row.decode(UUID.self, forKey: .id)
            asset = try row.decode(String.self, forKey: .asset)
            displayName = try row.decodeIfPresent(String.self, forKey: .displayName)
            hidden = try row.decodeIfPresent(Bool.self, forKey: .hidden)
            translationM = try row.decode([Double].self, forKey: .translationM)
            rotationDegrees = try row.decodeIfPresent([Double].self, forKey: .rotationDegrees) ?? [0, 0, 0]
            uniformScale = try row.decodeIfPresent(Double.self, forKey: .uniformScale)
            builtinProp = try row.decodeIfPresent(String.self, forKey: .builtinProp)
            sourceSHA256 = try row.decodeIfPresent(String.self, forKey: .sourceSHA256)?.lowercased()
            anchor = try row.decodeIfPresent(Anchor.self, forKey: .anchor)
            expressionWeights = try row.decodeIfPresent([String: Double].self, forKey: .expressionWeights)
            materialOverrides = try row.decodeIfPresent([String: MaterialOverride].self, forKey: .materialOverrides)
            portablePose = try row.decodeIfPresent(PortablePose.self, forKey: .portablePose)
            // A malformed optional animation reference must not remove a
            // valid sampled pose from an otherwise usable scene.
            motionFrame = try? row.decode(MotionFrame.self, forKey: .motionFrame)
            secondaryMotionFrame = try? row.decode(MotionFrame.self, forKey: .secondaryMotionFrame)
        }
    }

    public struct Light: Codable, Sendable {
        public let id: UUID
        public var name: String
        public var enabled: Bool
        public var intensity: Double
        public var rgb: [Double]
        public var positionM: [Double]
        /// World azimuth and elevation in degrees; absent means the original point light.
        public var directionAngles: [Double]?
    }

    public struct Background: Codable, Sendable {
        public struct DepthEdit: Codable, Sendable {
            public struct Registration: Codable, Sendable {
                public struct Sample: Codable, Sendable {
                    public let code: UInt8
                    public let x, y: Int?
                    public let originalCode: UInt8?
                }
                public struct Calibration: Codable, Sendable {
                    public let nearestM, farthestM: Double
                    public let camera: Camera
                }
                public let photoSHA256: String
                public let depthRecordSHA256: String?
                public let orientation: Int
                public let near, far: Sample?
                public let calibration: Calibration?
            }

            public var asset: String
            public let sourceSHA256: String
            public var registration: Registration?
            /// A sparse depth-edit file only when the referenced path no longer contains this version.
            public var retainedRecord: Data?
        }

        public var asset: String
        public let sourceSHA256: String
        public var depthEdit: DepthEdit?
        public var originalDepthRegistration: DepthEdit.Registration?
        /// Present only when the user includes the exact original background file.
        public var embeddedPhoto: Data?
        /// Fractions of the available original crop travel; absent means centered.
        public var cropPosition: [Double]?
    }

    public struct Camera: Codable, Sendable {
        public struct FocusRange: Codable, Sendable {
            public enum ApertureShape: String, Codable, Sendable { case hexagon }

            public var enabled: Bool
            public var nearM, farM, fNumber: Double
            /// No value uses the original circular aperture.
            public var apertureShape: ApertureShape?
            /// A global hexagonal pupil angle, not a spatially varying optical effect.
            public var apertureRotationDegrees: Double?
            /// 1 or no value preserves standard SDR highlights.
            public var highlightGain: Double?
            /// Normalized apodization strength; no value uses the original aperture profile.
            public var apertureSoftEdge: Double?
            /// Relative mechanical pupil clipping; absent or zero leaves the original optics.
            public var apertureClipping: Double?
            /// Optional outer-pupil emphasis for defocused double contours.
            public var apertureDoubleOutline: Double?
            /// Signed diopter shift at the corner; no value keeps the focal field planar.
            public var fieldCurvature: Double?
            /// Additional hexagonal pupil twist at the image corner, in degrees.
            public var fieldBokehRotation: Double?
        }

        public var angles: [Double]
        public var zoom: Double
        public var focusM: [Double]?
        public var fitSpanM: Double?
        public var focalLengthMM: Double?
        /// Creative rotation of the independent virtual camera around its optical axis.
        public var rollDegrees: Double?
        /// Present only for a 35mm-equivalent EXIF view matched to this displayed photo.
        public var exifPhotoPixels: [Int]?
        public var focusRange: FocusRange?

        fileprivate var isUsable: Bool {
            StaticStageDocument.vector(angles, count: 2)
                && zoom > 0 && zoom.isFinite
                && (focusM.map { StaticStageDocument.vector($0, count: 3) } ?? true)
                && (fitSpanM.map { $0 > 0 && $0.isFinite } ?? true)
                && (focalLengthMM.map { $0 > 0 && $0.isFinite } ?? true)
                && (rollDegrees.map { $0.isFinite } ?? true)
                && (exifPhotoPixels.map { $0.count == 2 && $0.allSatisfy { $0 > 0 } } ?? true)
                && (focusRange.map {
                    $0.nearM > 0 && $0.nearM <= $0.farM && $0.farM.isFinite && $0.fNumber > 0 && $0.fNumber.isFinite
                } ?? true)
        }
    }

    public struct CameraBookmark: Codable, Sendable {
        public struct OutputFraming: Codable, Sendable {
            /// A present framing with no fixed pixels restores automatic mode.
            public let framePixels: [Int]?
        }
        public var name: String
        public var camera: Camera
        /// Absent in legacy camera-only bookmarks, which leave output framing alone.
        public var outputFraming: OutputFraming?
    }

    public var format: String
    public var objects: [Object]
    public var selection: UUID?
    public var selectedObjectIds: [UUID]?
    public struct SelectionSet: Codable, Sendable {
        public let name: String
        public let objectIds: [UUID]
        public let primary: UUID?
    }
    /// Optional for older files. Removed member IDs remain meaningful to undo.
    public var selectionSets: [SelectionSet]?
    /// Authored part key on the primary selection, or the existing true-mouth marker.
    public var selectedPart: String?
    public var camera: Camera
    public var cameraBookmarks: [CameraBookmark]?
    public var lights: [Light]?
    public var lightSelection: UUID?
    public struct EnvironmentLight: Codable, Sendable {
        public var asset: String
        public let sourceSHA256: String
        public let enabled: Bool
        public let yawDegrees: Double
        public let exposureEV: Double?
    }

    public var studioLights: Bool?
    public var environmentLight: EnvironmentLight?
    public var background: Background?
    public var framePixels: [Int]?
    /// Optional Qt dock state; screen position, global presets, and working preferences stay local.
    public var workspaceLayout: Data?
    /// A user-recorded alternate editing view, independent of the film camera and screen geometry.
    public struct ProjectEditingView: Codable, Sendable {
        public let camera: Camera
        public let showMonitor: Bool
        public let focusGuide: Bool
    }
    public var projectEditingView: ProjectEditingView?
    /// Desktop SDR presentation of the original HDR gain. Missing means enabled.
    public var hdrPreviewEnabled: Bool?
    /// A convenience preview independent of the original photograph and EXIF export.
    public var includeViewportPreview: Bool?
    public var viewportPreviewPNG: Data?

    private struct ClipboardObjects: Codable {
        let format: String
        let objects: [Object]
        let selection: UUID?
    }

    /// Use the same editable object fields as a scene without importing its
    /// camera, backdrop, workspace, or any external clipboard text.
    public static func checkedClipboardObjects(_ bytes: Data) throws -> Data {
        let payload = try JSONDecoder().decode(ClipboardObjects.self, from: bytes)
        let ids = Set(payload.objects.map(\.id))
        guard payload.format == clipboardFormat, !ids.isEmpty, ids.count == payload.objects.count,
              payload.selection.map(ids.contains) ?? true,
              payload.objects.allSatisfy({ object in
                  Self.usableObject(object) && (object.asset as NSString).isAbsolutePath
                    && (object.motionFrame.map { ($0.asset as NSString).isAbsolutePath } ?? true)
                    && (object.secondaryMotionFrame.map { ($0.asset as NSString).isAbsolutePath } ?? true)
              }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONEncoder().encode(payload)
    }

    private static func usableObject(_ object: Object) -> Bool {
        !object.asset.isEmpty && vector(object.translationM, count: 3) && vector(object.rotationDegrees, count: 3)
            && (object.uniformScale.map { $0.isFinite && $0 > 0 } ?? true)
            && (object.anchor.map { vector($0.pointM, count: 3) } ?? true)
            && (object.expressionWeights?.values.allSatisfy { (0...1).contains($0) } ?? true)
            && (object.materialOverrides?.values.allSatisfy(\.isUsable) ?? true)
    }

    private var checked: Bool {
        let lights = lights ?? []
        let bookmarks = cameraBookmarks ?? []
        let selections = selectionSets ?? []
        return (format == Self.formatName || format == Self.legacyFormat)
            && Set(objects.map(\.id)).count == objects.count
            && objects.allSatisfy(Self.usableObject)
            && (selection.map { id in objects.contains { $0.id == id } } ?? true)
            && Set(lights.map(\.id)).count == lights.count
            && lights.allSatisfy {
                Self.vector($0.positionM, count: 3) && $0.intensity.isFinite && $0.intensity >= 0
                    && $0.rgb.count == 3 && $0.rgb.allSatisfy { (0...1).contains($0) }
                    && ($0.directionAngles.map { Self.vector($0, count: 2) } ?? true)
            }
            && (lightSelection.map { id in lights.contains { $0.id == id } } ?? true)
            && (environmentLight.map {
                !$0.asset.isEmpty && $0.sourceSHA256.count == 64 && $0.yawDegrees.isFinite
                    && ($0.exposureEV?.isFinite ?? true)
            } ?? true)
            && (background.map { !$0.asset.isEmpty && $0.sourceSHA256.count == 64 } ?? true)
            && (background?.cropPosition.map { $0.count == 2 && $0.allSatisfy { (0...1).contains($0) } } ?? true)
            && (background?.depthEdit.map { !$0.asset.isEmpty && $0.sourceSHA256.count == 64 } ?? true)
            && (framePixels.map { $0.count == 2 && $0.allSatisfy { $0 > 0 } } ?? true)
            && camera.isUsable
            && Set(selections.map { $0.name.lowercased() }).count == selections.count
            && selections.allSatisfy { row in
                let ids = Set(row.objectIds)
                return !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !ids.isEmpty && ids.count == row.objectIds.count
                    && (row.primary.map(ids.contains) ?? true)
            }
            && (projectEditingView?.camera.isUsable ?? true)
            && Set(bookmarks.map(\.name)).count == bookmarks.count
            && bookmarks.allSatisfy {
                !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.camera.isUsable
                    && ($0.outputFraming?.framePixels.map { $0.count == 2 && $0.allSatisfy { $0 > 0 } } ?? true)
            }
    }

    private static func vector(_ values: [Double], count: Int) -> Bool {
        values.count == count && values.allSatisfy(\.isFinite)
    }

    static func sceneData(at url: URL) throws -> Data {
        let stored = try Data(contentsOf: url)
        return url.pathExtension.lowercased() == "bbstagegz"
            ? try StaticStageGzip.transform(stored, compress: false) : stored
    }

    static func decodeScene(_ scene: Data) throws -> Self {
        let document = try JSONDecoder().decode(Self.self, from: scene)
        guard document.checked else { throw CocoaError(.fileReadCorruptFile) }
        return document
    }

    public static func open(_ url: URL) throws -> Self {
        var document = try decodeScene(sceneData(at: url))
        document.format = Self.formatName
        let directory = url.deletingLastPathComponent()
        for index in document.objects.indices {
            let source = document.objects[index].asset
            document.objects[index].asset = URL(fileURLWithPath: source, relativeTo: directory).standardizedFileURL.path
            if let motion = document.objects[index].motionFrame?.asset {
                document.objects[index].motionFrame?.asset =
                    URL(fileURLWithPath: motion, relativeTo: directory).standardizedFileURL.path
            }
            if let motion = document.objects[index].secondaryMotionFrame?.asset {
                document.objects[index].secondaryMotionFrame?.asset =
                    URL(fileURLWithPath: motion, relativeTo: directory).standardizedFileURL.path
            }
        }
        if let environment = document.environmentLight?.asset {
            document.environmentLight?.asset = URL(fileURLWithPath: environment, relativeTo: directory).standardizedFileURL.path
        }
        if let source = document.background?.asset {
            document.background?.asset = URL(fileURLWithPath: source, relativeTo: directory).standardizedFileURL.path
        }
        if let record = document.background?.depthEdit?.asset {
            document.background?.depthEdit?.asset = URL(fileURLWithPath: record, relativeTo: directory).standardizedFileURL.path
        }
        return document
    }

    public func save(_ url: URL) throws {
        try encodedForSave(url).write(to: url, options: .atomic)
    }

    public func encodedForSave(_ url: URL) throws -> Data {
        let ext = url.pathExtension.lowercased()
        guard checked, ext == "bbstage" || ext == "bbstagegz" else { throw CocoaError(.fileWriteInvalidFileName) }
        var document = self
        document.format = Self.formatName
        let directory = url.deletingLastPathComponent().standardizedFileURL.pathComponents
        func relativeAsset(_ source: String) throws -> String {
            guard (source as NSString).isAbsolutePath else { throw CocoaError(.fileWriteInvalidFileName) }
            let target = URL(fileURLWithPath: source).standardizedFileURL.pathComponents
            let common = zip(directory, target).prefix { $0 == $1 }.count
            return (Array(repeating: "..", count: directory.count - common)
                + target.dropFirst(common)).joined(separator: "/")
        }
        for index in document.objects.indices {
            document.objects[index].asset = try relativeAsset(document.objects[index].asset)
            if let motion = document.objects[index].motionFrame?.asset {
                document.objects[index].motionFrame?.asset = try relativeAsset(motion)
            }
            if let motion = document.objects[index].secondaryMotionFrame?.asset {
                document.objects[index].secondaryMotionFrame?.asset = try relativeAsset(motion)
            }
        }
        if let environment = document.environmentLight?.asset {
            document.environmentLight?.asset = try relativeAsset(environment)
        }
        if let source = document.background?.asset {
            document.background?.asset = try relativeAsset(source)
        }
        if let record = document.background?.depthEdit?.asset {
            document.background?.depthEdit?.asset = try relativeAsset(record)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let scene = try encoder.encode(document)
        return ext == "bbstagegz" ? try StaticStageGzip.transform(scene, compress: true) : scene
    }
}
