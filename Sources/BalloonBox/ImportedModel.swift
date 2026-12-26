import AppKit
import CryptoKit
import Foundation
import Metal
import RealityKit
import simd

struct ImportedModel: Equatable {
    /// Donut P r866. Its sealed air chamber and two-pad trial address this mesh's own faces.
    static let donutCarrierSHA256 = "d8d60e43261d6b855e24bb3f561adfefd5051df146e28cdbb6c9cb20f0e301a5"

    // Exact static USDZ carrier from Docs/Heart-Normal-2-Static-USDZ.md.
    private static let heartNormalStaticSourceSHA256 = "0630bc3eb36967ec4b4d719177d44dae5972a68db6ce1783ee39f1ca87647a91"
    private static let roundPOpenSourceSHA256 = "2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e"
    private static let roundPOpenIndicesSHA256 = "ff1cf1aea7946f5b0036fa66a8ab0cf9d6ff4cd6c6bfed980e846ba56e42af87"

    // Authored source-face ranges from the Round P EXR replay's render-depth-order.py.
    // The static USDZ carrier preserves the GLB's triangle order (zero-based).
    private static let roundPOpaqueRollFaces = [113188..<139300, 252488..<279112]

    /// Where a photo part's material lives in the workspace entity: the n-th enabled
    /// model node in depth-first order, and the material index of that node's part.
    struct MaterialSlot: Equatable, Sendable {
        let node: Int
        let material: Int
    }

    struct PhotoPart {
        var mesh: PhotoMesh
        let color: SIMD4<UInt8>
        var material: PhotoMaterial? = nil
        var opaqueFaceRanges: [Range<Int>] = []
        var roundNormalHRoles: Data? = nil
        var materialSlot = MaterialSlot(node: 0, material: 0)
        /// Source UVs in RealityKit's convention, for the deformed workspace copy.
        var viewportUVs: [SIMD2<Float>]? = nil

        /// A uniform scale moves the vertices only; normals, winding, UVs and materials stay.
        func scaled(by factor: Float) -> Self {
            let scaledMesh = mesh.scaled(by: factor)
            return Self(mesh: scaledMesh, color: color, material: material, opaqueFaceRanges: opaqueFaceRanges,
                        roundNormalHRoles: roundNormalHRoles, materialSlot: materialSlot, viewportUVs: viewportUVs)
        }
    }

    @MainActor
    private final class PhotoPartsCache {
        var result: (parts: [PhotoPart], isIncomplete: Bool)?
        var coverage: [ImportedOpacityTextures.PartKey: ImportedOpacityTextures.Coverage] = [:]
        var airChamber: DonutAirChamber?
        // Built once per loaded model; `.some(nil)` records a model without a usable shell.
        var surface: BalloonSurface??
    }

    // Only the verified Donut is eligible. A model or solver owns the geometry
    // while in use, including when a live history boundary retains it.
    @MainActor private static weak var sharedAirChamber: DonutAirChamber?

    struct BoxProxy {
        let center: SIMD3<Float>
        let halfSize: SIMD3<Float>
    }

    enum LoadError: LocalizedError {
        case unsupportedFile, noGeometry, metalUnavailable, sourceMissing

        var errorDescription: String? {
            switch self {
            case .unsupportedFile: "请选择一个USDZ、静态GLB或glTF文件。"
            case .sourceMissing: "文件已移动或删除。请选择文件的新位置。"
            case .noGeometry: "此模型没有可用的可见网格。"
            case .metalUnavailable: "当前无法使用 Metal，无法加载此 USDZ。"
            }
        }
    }

    let id = UUID()
    let name: String
    let size: SIMD3<Float>
    let proxies: [BoxProxy]
    private(set) var sceneResource: SceneDocument.Resource?
    let sourceSHA256: String?
    private(set) var rigidContact: ImportedRigidContact?
    private let content: Entity
    private let photoPartsCache: PhotoPartsCache
    /// BX-46: the uniform scale of this copy relative to the source as imported; 1 for the source itself.
    private(set) var scale: Float = 1
    /// The model as imported, which every scaled copy is made from, so repeated resizing never compounds rounding.
    private var unscaled: Unscaled? = nil

    private final class Unscaled {
        let model: ImportedModel
        init(_ model: ImportedModel) { self.model = model }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    /// BX-46: this prop at `factor` times its imported size, as a new model identity. Size, box proxies, the rigid
    /// contact index, the viewport entity and the photography parts are all scaled about the editor pivot, so the rigid
    /// step, dents, the paused crossing check, photography and export read the resized geometry unchanged.
    @MainActor
    func scaled(to factor: Float) -> ImportedModel {
        precondition(factor.isFinite && factor > 0)
        let base = unscaled?.model ?? self
        guard factor != 1 else {
            var source = base
            source.sceneResource = sceneResource
            return source
        }
        let placed = base.content.clone(recursive: true)
        placed.scale = SIMD3(repeating: factor)
        let root = Entity()
        root.addChild(placed)
        let cache = PhotoPartsCache()
        let source = base.photoParts()
        cache.result = (source.parts.map { $0.scaled(by: factor) }, source.isIncomplete)
        var model = ImportedModel(name: base.name, size: base.size * factor,
                                  proxies: base.proxies.map { BoxProxy(center: $0.center * factor, halfSize: $0.halfSize * factor) },
                                  sceneResource: sceneResource, sourceSHA256: base.sourceSHA256, content: root,
                                  photoPartsCache: cache)
        model.rigidContact = base.rigidContact?.scaled(by: factor)
        model.scale = factor
        model.unscaled = Unscaled(base)
        return model
    }

    static func acceptsFilename(_ name: String) -> Bool {
        ["usdz", "glb", "gltf"].contains((name as NSString).pathExtension.lowercased())
    }

    /// The deformable shell for local press, direct sculpt, sustained force and anchors:
    /// all visible parts in rigid-contact order. Any complete static mesh with a contact index qualifies.
    @MainActor
    var balloonSurface: BalloonSurface? {
        if let cached = photoPartsCache.surface { return cached }
        let surface = surfaceSource.flatMap { BalloonSurface.make(assetSHA256: $0.sha, parts: $0.parts, index: $0.index) }
        photoPartsCache.surface = .some(surface)
        return surface
    }

    /// Build the shell away from the main actor, ahead of the first edit on a large mesh.
    @MainActor
    @discardableResult
    func prepareBalloonSurface() async throws -> BalloonSurface? {
        if let cached = photoPartsCache.surface { return cached }
        guard let source = surfaceSource else {
            photoPartsCache.surface = .some(nil)
            return nil
        }
        let worker = Task.detached(priority: .userInitiated) {
            BalloonSurface.make(assetSHA256: source.sha, parts: source.parts, index: source.index)
        }
        let surface = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        if photoPartsCache.surface == nil { photoPartsCache.surface = .some(surface) }
        return photoPartsCache.surface ?? surface
    }

    @MainActor
    private var surfaceSource: (sha: String, parts: [BalloonSurface.Source], index: ImportedRigidContact)? {
        guard let rigidContact, let sha = (sceneResource?.sha256 ?? sourceSHA256)?.lowercased() else { return nil }
        let geometry = photoParts()
        guard !geometry.isIncomplete, !geometry.parts.isEmpty else { return nil }
        return (sha, geometry.parts.map {
            BalloonSurface.Source(mesh: $0.mesh, materialSlot: $0.materialSlot, viewportUVs: $0.viewportUVs)
        }, rigidContact)
    }

    /// The exact single-mesh Donut, for its sealed air chamber and two-pad trial only.
    @MainActor
    var donutCarrierMesh: PhotoMesh? {
        guard sceneResource?.sha256?.lowercased() == Self.donutCarrierSHA256, rigidContact != nil else { return nil }
        let geometry = photoParts()
        guard !geometry.isIncomplete, geometry.parts.count == 1 else { return nil }
        return geometry.parts.first?.mesh
    }

    var isDonutCarrier: Bool { sourceSHA256 == Self.donutCarrierSHA256 }

    // A neutral window drop uses exact source identity. USDZ itself carries no scene role.
    var isKnownBalloonAsset: Bool {
        switch sourceSHA256 {
        case Self.donutCarrierSHA256, Self.roundPOpenSourceSHA256, RoundNormalH.carrierSHA256,
             Self.heartNormalStaticSourceSHA256:
            return true
        default:
            return false
        }
    }

    mutating func rebindOriginal(to reference: SceneDocument.Resource) throws {
        guard let sourceSHA256, sourceSHA256 == reference.sha256?.lowercased() else {
            throw SceneDocument.DocumentError.identityMismatch
        }
        sceneResource = reference
    }

    var isExactRoundNormalCarrier: Bool {
        sourceSHA256 == RoundNormalH.carrierSHA256 && sceneResource?.sha256?.lowercased() == RoundNormalH.carrierSHA256
    }

    @MainActor
    func localAirChamber() -> DonutAirChamber? {
        if let cached = photoPartsCache.airChamber { return cached }
        guard let mesh = donutCarrierMesh else { return nil }
        if let shared = Self.sharedAirChamber, shared.matchesGeometry(mesh) {
            photoPartsCache.airChamber = shared
            return shared
        }
        guard let chamber = DonutAirChamber(mesh: mesh, scale: Double(scale)) else { return nil }
        Self.sharedAirChamber = chamber
        photoPartsCache.airChamber = chamber
        return chamber
    }

    @MainActor
    static func load(from url: URL, sceneResource: SceneDocument.Resource? = nil) async throws -> Self {
        guard url.isFileURL, acceptsFilename(url.lastPathComponent) else { throw LoadError.unsupportedFile }
        let hasSecurityAccess = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityAccess { url.stopAccessingSecurityScopedResource() } }
        if sceneResource?.requiresSecurityScope == true && !hasSecurityAccess {
            throw SceneDocument.DocumentError.scopeUnavailable
        }
        return try await loadAccessible(from: url, sceneResource: sceneResource, expectedSHA256: sceneResource?.sha256)
    }

    @MainActor
    static func restoreProjectResource(_ reference: SceneDocument.Resource, projectURL: URL?) async throws -> Self {
        let bookmark = Result { try reference.resolve() }
        do {
            return try await load(from: bookmark.get(), sceneResource: reference)
        } catch {
            switch error {
            case SceneDocument.DocumentError.identityMismatch, SceneDocument.DocumentError.identityUnavailable:
                break
            case let missing as CocoaError where missing.code == .fileNoSuchFile || missing.code == .fileReadNoSuchFile:
                break
            default:
                throw error
            }
            // An old bookmark may fail to resolve after its containing folder is copied and removed.
            guard (reference.filename as NSString).pathExtension.lowercased() == "usdz",
                  let projectURL, let expected = reference.sha256?.lowercased(),
                  let previous = (try? bookmark.get()) ?? reference.bookmarkedFileURL,
                  let candidate = try await uniqueMatchingOriginal(in: projectURL.deletingLastPathComponent(),
                                                                   previous: previous, filename: reference.filename,
                                                                   expected: expected, excludingPrevious: true,
                                                                   fingerprint: resourceFingerprint) else {
                throw error
            }
            let scoped = candidate.startAccessingSecurityScopedResource()
            defer { if scoped { candidate.stopAccessingSecurityScopedResource() } }
            return try await loadAccessible(from: candidate, sceneResource: nil, expectedSHA256: expected,
                                            requiresNewReference: true, verifiedDigest: expected)
        }
    }

    struct FolderRecoveryRequest: Sendable {
        let id: UUID
        let resource: SceneDocument.Resource
        let isLoaded: Bool
        let isOpenBalloon: Bool
    }

    /// Match just the chosen directory and the original containing folder beside it.
    /// Share hashes across instances of the same source for this one attempt.
    static func folderRecoveryCandidates(for requests: [FolderRecoveryRequest], in folder: URL) async throws
        -> [(id: UUID, url: URL)] {
        guard folder.isFileURL else { throw SceneDocument.DocumentError.fileURLRequired }
        var fingerprints: [URL: String?] = [:]
        func fingerprint(_ url: URL) async -> String? {
            let key = url.standardizedFileURL.resolvingSymlinksInPath()
            if let cached = fingerprints[key] { return cached }
            let result: String?
            if url.pathExtension.lowercased() == "zip" {
                // OPEN identifies the four ordered endpoint payloads, independent of ZIP compression.
                // Leave the folder scope active until the background read has finished.
                let worker = Task.detached(priority: .userInitiated) {
                    try OpenBalloonPackage.load(from: url).fingerprint
                }
                result = await withTaskCancellationHandler {
                    try? await worker.value
                } onCancel: { worker.cancel() }
            } else {
                result = await resourceFingerprint(url)
            }
            fingerprints[key] = .some(result)
            return result
        }

        var matches: [(id: UUID, url: URL)] = []
        for request in requests {
            try Task.checkCancellation()
            let resource = request.resource
            guard (resource.filename as NSString).pathExtension.lowercased() == (request.isOpenBalloon ? "zip" : "usdz"),
                  let expected = resource.sha256?.lowercased() else { continue }
            let previous = try? resource.resolve()
            if request.isLoaded, let previous {
                let scoped = previous.startAccessingSecurityScopedResource()
                defer { if scoped { previous.stopAccessingSecurityScopedResource() } }
                if (!resource.requiresSecurityScope || scoped), await fingerprint(previous) == expected { continue }
            }
            if let match = try await uniqueMatchingOriginal(in: folder, previous: previous, filename: resource.filename,
                                                            expected: expected, excludingPrevious: false,
                                                            fingerprint: fingerprint) {
                matches.append((request.id, match))
            }
        }
        try Task.checkCancellation()
        return matches
    }

    private static func resourceFingerprint(_ url: URL) async -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? await SceneDocument.Resource.fingerprint(of: url)
    }

    private static func uniqueMatchingOriginal(in folder: URL, previous bookmarkedURL: URL?, filename: String,
                                               expected: String, excludingPrevious: Bool,
                                               fingerprint: (URL) async -> String?) async throws -> URL? {
        let directory = folder.resolvingSymlinksInPath()
        let previous = bookmarkedURL?.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .volumeIdentifierKey]
        guard let volume = (try? directory.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject else {
            return nil
        }

        let direct = directory.appendingPathComponent(filename)
        var candidates = [direct]
        if let previousFolder = previous?.deletingLastPathComponent().lastPathComponent, !previousFolder.isEmpty {
            let sibling = directory.appendingPathComponent(previousFolder, isDirectory: true).appendingPathComponent(filename)
            if sibling != direct { candidates.append(sibling) }
        }
        var match: URL?
        for candidate in candidates {
            try Task.checkCancellation()
            let location = candidate.standardizedFileURL
            guard (!excludingPrevious || location != previous), location.resolvingSymlinksInPath() == location,
                  let values = try? location.resourceValues(forKeys: keys), values.isRegularFile == true,
                  (values.volumeIdentifier as? NSObject) == volume else { continue }
            let digest = await fingerprint(location)
            try Task.checkCancellation()
            guard digest == expected else { continue }
            guard match == nil else { return nil }
            match = location
        }
        return match
    }

    @MainActor
    static func loadReplacement(from url: URL, expectedSHA256: String?, allowUnverified: Bool) async throws -> Self {
        guard expectedSHA256 != nil || allowUnverified else { throw SceneDocument.DocumentError.identityUnverified }
        guard url.isFileURL, acceptsFilename(url.lastPathComponent) else { throw LoadError.unsupportedFile }
        let hasSecurityAccess = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityAccess { url.stopAccessingSecurityScopedResource() } }
        return try await loadAccessible(from: url, sceneResource: nil, expectedSHA256: expectedSHA256,
                                        requiresNewReference: true)
    }

    @MainActor
    private static func loadAccessible(from url: URL, sceneResource: SceneDocument.Resource?,
                                       expectedSHA256: String?, requiresNewReference: Bool = false,
                                       verifiedDigest: String? = nil) async throws -> Self {
        let format = url.pathExtension.lowercased()
        let separate: (model: StaticGLTF, sha256: String)?
        let digest: String?
        if format == "gltf" {
            let worker = Task.detached(priority: .userInitiated) {
                try StaticGLTF.loadSeparate(from: url, expectedSHA256: expectedSHA256)
            }
            let loaded = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            separate = loaded
            digest = loaded.sha256
        } else {
            separate = nil
            do {
                digest = try await SceneDocument.Resource.fingerprint(of: url)
            } catch let error as CocoaError where format == "usdz" && expectedSHA256 == nil &&
                (error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile) {
                throw LoadError.sourceMissing
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                digest = nil
            }
        }
        try Task.checkCancellation()
        if let expectedSHA256 {
            guard let digest else { throw SceneDocument.DocumentError.identityUnavailable }
            guard digest == expectedSHA256.lowercased() else { throw SceneDocument.DocumentError.identityMismatch }
        }

        let resource: SceneDocument.Resource?
        if let sceneResource {
            resource = sceneResource.recordingFingerprint(digest)
        } else if requiresNewReference {
            resource = try SceneDocument.Resource.capture(url, sha256: digest)
        } else {
            resource = try? SceneDocument.Resource.capture(url, sha256: digest)
        }

        let cache = PhotoPartsCache()
        let model: Entity
        let staticMesh: StaticGLTF?
        if let separate {
            model = try separate.model.makeEntity()
            staticMesh = separate.model
        } else if format == "glb" {
            let worker = Task.detached(priority: .userInitiated) {
                try StaticGLTF(glb: Data(contentsOf: url, options: .mappedIfSafe))
            }
            let loaded = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            model = try loaded.makeEntity()
            staticMesh = loaded
        } else {
            guard MTLCreateSystemDefaultDevice() != nil else { throw LoadError.metalUnavailable }
            model = try await Entity(contentsOf: url)
            try Task.checkCancellation()
            cache.coverage = try await ImportedOpacityTextures.read(from: url, model: model)
            staticMesh = nil
        }
        if separate == nil, let digest {
            // Detect a file replacement during RealityKit's asynchronous load.
            let loadedDigest = try? await SceneDocument.Resource.fingerprint(of: url)
            try Task.checkCancellation()
            guard let loadedDigest else { throw SceneDocument.DocumentError.identityUnavailable }
            guard loadedDigest == digest else { throw SceneDocument.DocumentError.identityMismatch }
        }
        let container = Entity()
        container.addChild(model)

        var componentBounds: [BoundingBox] = []
        collectBounds(from: model, relativeTo: container, into: &componentBounds)
        let bounds = componentBounds.reduce(BoundingBox.empty) { $0.union($1) }
        guard !bounds.isEmpty, bounds.extents.indices.allSatisfy({ bounds.extents[$0].isFinite }),
              simd_reduce_max(bounds.extents) > 0 else { throw LoadError.noGeometry }

        // Keep source scale and make the aggregate visual center the editor pivot.
        let centered = Entity()
        container.position = -bounds.center
        centered.addChild(container)
        let proxies = componentBounds.map { box in
            BoxProxy(center: box.center - bounds.center, halfSize: simd_max(box.extents / 2, .init(repeating: 0.001)))
        }
        if let staticMesh { cache.result = (staticMesh.centeredPhotoParts(at: bounds.center), false) }
        let name = url.deletingPathExtension().lastPathComponent
        var imported = Self(name: name, size: bounds.extents, proxies: proxies, sceneResource: resource,
                            sourceSHA256: digest, content: centered, photoPartsCache: cache)
        let meshes = imported.photoParts().parts.map(\.mesh)
        if !meshes.isEmpty {
            let worker = Task.detached(priority: .userInitiated) { ImportedRigidContact(meshes: meshes) }
            let contact = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            if !contact.isEmpty { imported.rigidContact = contact }
        }
        return imported
    }

    @MainActor
    func makeEntity() -> Entity { content.clone(recursive: true) }

    @MainActor
    var authoredMouthPosition: SIMD3<Float>? {
        var pending = Array(content.children)
        var marker: Entity?
        while let node = pending.popLast() {
            if node.name == "MouthAnchor" {
                guard marker == nil, node.components[ModelComponent.self] == nil else { return nil }
                marker = node
            }
            pending.append(contentsOf: node.children)
        }
        guard let point = marker?.position(relativeTo: content),
              point.indices.allSatisfy({ point[$0].isFinite }) else { return nil }
        return point
    }

    struct PreparedMembraneViewport {
        let identity: ImportedSurfaceForce.GeometryIdentity
        let bridge: ImportedMembraneViewportMesh
    }

    /// Only an already built shell. Reading this never builds one on the main actor.
    @MainActor
    var membraneViewportIdentity: ImportedSurfaceForce.GeometryIdentity? {
        photoPartsCache.surface??.identity
    }

    @MainActor
    func prepareMembraneViewport() async throws -> PreparedMembraneViewport? {
        guard let surface = try await prepareBalloonSurface() else { return nil }
        let bridge = try? await ImportedMembraneViewportMesh.prepare(surface: surface)
        try Task.checkCancellation()
        return bridge.map { PreparedMembraneViewport(identity: surface.identity, bridge: $0) }
    }

    @MainActor
    var supportsRoundNormalH: Bool {
        guard sourceSHA256 == RoundNormalH.carrierSHA256 else { return false }
        return photoParts().parts.contains { $0.roundNormalHRoles != nil }
    }

    @MainActor
    func photoParts() -> (parts: [PhotoPart], isIncomplete: Bool) {
        if let result = photoPartsCache.result { return result }
        var parts: [PhotoPart] = []
        var isIncomplete = false
        var modelNode = 0

        func collect(from node: Entity) {
            guard node.isEnabled else { return }
            if let model = node.components[ModelComponent.self] {
                let nodeOrdinal = modelNode
                modelNode += 1
                let contents = model.mesh.contents
                let nodeTransform = node.transformMatrix(relativeTo: content)
                if contents.instances.isEmpty { isIncomplete = true }
                for instance in contents.instances {
                    guard let geometry = contents.models.first(where: { $0.id == instance.model }), !geometry.parts.isEmpty else {
                        isIncomplete = true
                        continue
                    }
                    let transform = nodeTransform * instance.transform
                    let (x, y, z, _) = transform.columns
                    let linear = simd_float3x3(SIMD3(x.x, x.y, x.z), SIMD3(y.x, y.y, y.z), SIMD3(z.x, z.y, z.z))
                    let determinant = simd_determinant(linear)
                    for part in geometry.parts {
                        let sourcePositions = part.positions.elements
                        guard let indices = part.triangleIndices?.elements, !indices.isEmpty, !sourcePositions.isEmpty else {
                            isIncomplete = true
                            continue
                        }
                        let positions = sourcePositions.map { vertex in
                            let point = transform * SIMD4(vertex.x, vertex.y, vertex.z, 1)
                            return SIMD3(point.x, point.y, point.z)
                        }
                        let normals: [SIMD3<Float>]?
                        if determinant.isFinite, determinant != 0,
                           let sourceNormals = part.normals?.elements, sourceNormals.count == sourcePositions.count {
                            let normalTransform = linear.inverse.transpose
                            normals = sourceNormals.map { normalTransform * $0 }
                        } else {
                            normals = nil
                        }
                        let material = model.materials.indices.contains(part.materialIndex) ? model.materials[part.materialIndex] : nil
                        // RealityKit retains the constant USD display color separately from the material tint.
                        let displayColor = part.buffers.first { $0.key.name == "primvars:displayColor" }?.value
                        let color = Self.photoColor(material, displayColor: displayColor)
                        let key = ImportedOpacityTextures.PartKey(entity: ObjectIdentifier(node), model: geometry.id, part: part.id)
                        let photoMaterial = Self.photoBlend(material, color: color, coverage: photoPartsCache.coverage[key])
                        let texcoords = photoMaterial?.baseColorTexture == nil ? [:] : [
                            0: (part.textureCoordinates?.elements ?? []).map { SIMD2($0.x, 1 - $0.y) }
                        ]
                        let uvs = part.textureCoordinates?.elements
                        parts.append(PhotoPart(mesh: PhotoMesh(positions: positions, indices: indices,
                                                              normals: normals, texcoords: texcoords,
                                                              reversesWinding: determinant < 0),
                                               color: color, material: photoMaterial,
                                               materialSlot: MaterialSlot(node: nodeOrdinal, material: part.materialIndex),
                                               viewportUVs: uvs?.count == sourcePositions.count ? uvs : nil))
                    }
                }
            }
            for child in node.children { collect(from: child) }
        }

        collect(from: content)
        if !isIncomplete, sourceSHA256 == Self.roundPOpenSourceSHA256, parts.count == 1 {
            let digest = parts[0].mesh.indices.withUnsafeBytes { SHA256.hash(data: $0) }
            let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
            if fingerprint == Self.roundPOpenIndicesSHA256 {
                parts[0].opaqueFaceRanges = Self.roundPOpaqueRollFaces
                // The confirmed carrier stores the second wall after the first one. Preserve the original geometry
                // and use its measured mouth section to approximate the slack wall's optical thickness.
                parts[0].mesh.latexFaces = .init(innerWall: 139_300..<252_488, rolledLip: Self.roundPOpaqueRollFaces,
                                                estimatedWallThickness: 0.0002706)
            }
        }
        if !isIncomplete, sourceSHA256 == RoundNormalH.carrierSHA256, parts.count == 1 {
            let mesh = parts[0].mesh
            parts[0].roundNormalHRoles = RoundNormalH.attach(sourceSHA256: sourceSHA256, indices: mesh.indices,
                positions: mesh.positions.count, normals: mesh.normals?.count, reversesWinding: mesh.reversesWinding)
        }
        let result = (parts, isIncomplete || parts.isEmpty)
        photoPartsCache.result = result
        return result
    }

    private static func photoBlend(_ material: (any Material)?, color: SIMD4<UInt8>,
                                   coverage: ImportedOpacityTextures.Coverage?) -> PhotoMaterial? {
        guard let material = material as? PhysicallyBasedMaterial, material.baseColor.texture == nil else { return nil }
        let threshold = material.opacityThreshold ?? 0
        let texture = coverage.flatMap { $0.fullyOpaque ? nil : $0.texture }
        let alpha: Float
        let mode: PhotoMaterial.AlphaMode
        switch material.blending {
        case .opaque where threshold > 0 && threshold <= 1:
            guard texture != nil else { return nil }
            alpha = 1
            mode = .mask
        case .transparent(let opacity) where threshold <= 0:
            guard opacity.texture == nil || coverage != nil else { return nil }
            alpha = Float(material.baseColor.tint.alphaComponent) * opacity.scale
            guard alpha.isFinite, alpha >= 0, alpha <= 1, alpha < 1 || texture != nil else { return nil }
            mode = .blend
        default: return nil
        }
        let rgb = SIMD3(color.x, color.y, color.z)
        let linear = SIMD3<Float>(
            Float(PhotoLighting.linear(Double(rgb.x) / 255)),
            Float(PhotoLighting.linear(Double(rgb.y) / 255)),
            Float(PhotoLighting.linear(Double(rgb.z) / 255))
        )
        return PhotoMaterial(baseColorFactor: SIMD4(linear, alpha), baseColorTexture: texture, alphaMode: mode, alphaCutoff: mode == .mask ? threshold : 0.5,
                             doubleSided: material.faceCulling == .none)
    }

    private static func photoColor(_ material: (any Material)?, displayColor: AnyMeshBuffer?) -> SIMD4<UInt8> {
        let tint: NSColor? = switch material {
        case let material as PhysicallyBasedMaterial: material.baseColor.tint
        case let material as SimpleMaterial: material.color.tint
        case let material as UnlitMaterial: material.color.tint
        default: nil
        }
        guard let color = tint?.usingColorSpace(.sRGB) else { return [168, 174, 185, 255] }
        let uniformColor: SIMD3<Float>?
        if let displayColor, displayColor.count == 1,
           let value = displayColor.get(SIMD3<Float>.self)?.elements.first, value.indices.allSatisfy({ value[$0].isFinite }) {
            uniformColor = value
        } else {
            uniformColor = nil
        }
        func channel(_ tint: CGFloat, _ multiplier: Float?) -> UInt8 {
            guard tint.isFinite else { return 0 }
            let srgb = Double(tint)
            let value = multiplier.map { PhotoLighting.srgb(PhotoLighting.linear(srgb) * Double($0)) } ?? srgb
            return UInt8((min(1, max(0, value)) * 255).rounded())
        }
        return [channel(color.redComponent, uniformColor?.x), channel(color.greenComponent, uniformColor?.y),
                channel(color.blueComponent, uniformColor?.z), 255]
    }

    @MainActor
    private static func collectBounds(from node: Entity, relativeTo root: Entity, into bounds: inout [BoundingBox]) {
        // Imported objects use the workspace's contact solver. RealityKit shapes are used for picking.
        node.components.remove(PhysicsBodyComponent.self)
        node.components.remove(PhysicsMotionComponent.self)
        node.components.remove(CollisionComponent.self)
        guard node.isEnabled else { return }
        if let model = node.components[ModelComponent.self] {
            let box = model.mesh.bounds.transformed(by: node.transformMatrix(relativeTo: root))
            if !box.isEmpty, box.min.indices.allSatisfy({ box.min[$0].isFinite && box.max[$0].isFinite }) {
                bounds.append(box)
            }
        }
        for child in node.children {
            collectBounds(from: child, relativeTo: root, into: &bounds)
        }
    }
}

private extension StaticGLTF {
    @MainActor
    func makeEntity() throws -> Entity {
        let root = Entity()
        let materialConverter = VRMWorkspaceEntity(id: UUID())
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let mesh = part.mesh
            var descriptor = MeshDescriptor(name: "glTF \(index + 1)")
            descriptor.positions = MeshBuffers.Positions(mesh.positions)
            descriptor.normals = mesh.normals.map { MeshBuffers.Normals($0) }
            var indices = mesh.indices
            if mesh.reversesWinding {
                for offset in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(offset + 1, offset + 2) }
            }
            descriptor.primitives = .triangles(indices)
            let uvSet = (part.material.baseColorTexture ?? part.material.emission?.texture)?.texCoord
            let coordinates = uvSet.flatMap { mesh.texcoords[$0] }
            descriptor.textureCoordinates = coordinates.map { MeshBuffers.TextureCoordinates($0.map { [$0.x, 1 - $0.y] }) }
            let nativeUV = coordinates == nil ? nil : uvSet
            let native = try materialConverter.makeMaterial(part.material,
                uvSets: Set(nativeUV.map { [$0] } ?? []), remap: nativeUV.map { [$0: 0] } ?? [:])
            root.addChild(ModelEntity(mesh: try MeshResource.generate(from: [descriptor]), materials: [native]))
        }
        return root
    }

    func centeredPhotoParts(at center: SIMD3<Float>) -> [ImportedModel.PhotoPart] {
        parts.enumerated().map { ordinal, part in
            let mesh = part.mesh
            let centered = PhotoMesh(positions: mesh.positions.map { $0 - center }, indices: mesh.indices,
                                     normals: mesh.normals, texcoords: mesh.texcoords, vertexColors: mesh.vertexColors,
                                     reversesWinding: mesh.reversesWinding, tangents: mesh.tangents)
            // makeEntity gives each part its own model node and flips glTF UVs the same way.
            let uvSet = (part.material.baseColorTexture ?? part.material.emission?.texture)?.texCoord
            let uvs = uvSet.flatMap { mesh.texcoords[$0] }.map { $0.map { SIMD2($0.x, 1 - $0.y) } }
            return .init(mesh: centered, color: part.color, material: part.material,
                         materialSlot: .init(node: ordinal, material: 0),
                         viewportUVs: uvs?.count == mesh.positions.count ? uvs : nil)
        }
    }
}
