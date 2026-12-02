@testable import BBProjectArchive
import Foundation
import Testing

private let tinyPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aKCsAAAAASUVORK5CYII=")!
private let original = Data("abc".utf8)
private let originalSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

@Test(arguments: [false, true])
func projectRoundTrip(compressed: Bool) throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let originalURL = dir.appending(path: "original")
    let sourceURL = dir.appending(path: compressed ? "take.bbprojgz" : "take.bbproj")
    let movedURL = dir.appending(path: "relocated")
    let resavedURL = dir.appending(path: compressed ? "new.bbprojgz" : "new.bbproj")
    let scene = Data(#"{"name":"BalloonBox archive","objects":[]}"#.utf8)
    var preview = Data([1, 2])
    preview.append(tinyPNG)
    try original.write(to: originalURL)
    try ProjectAttachmentArchive.write(scene: scene, photo: .file(originalURL, fingerprint: originalSHA),
                                       preview: preview, compressed: compressed, to: sourceURL)

    let inspection = try LinuxProjectInspection.open(sourceURL)
    #expect(inspection.format == (compressed ? "bbprojgz" : "bbproj"))
    #expect(inspection.embeddedOriginal && inspection.sceneBytes == scene.count)
    #expect(inspection.preview?.width == 1 && inspection.preview?.height == 1)
    #expect(inspection.preview?.source == 2 && inspection.preview?.png == tinyPNG)

    let opened = try ProjectAttachmentArchive.open(at: sourceURL)
    let initial = try #require(opened)
    try FileManager.default.moveItem(at: sourceURL, to: movedURL)
    #expect(try initial.readPreview() == preview)
    let photo = try #require(initial.originalPhoto)
    let openOriginal = try photo.withOriginalFile(verifying: originalSHA) { try Data(contentsOf: $0) }
    #expect(openOriginal == original)
    try ProjectAttachmentArchive.write(scene: scene, photo: .embedded(photo, fingerprint: originalSHA),
                                       preview: preview, compressed: !compressed, to: resavedURL)
    let reopened = try ProjectAttachmentArchive.open(at: resavedURL)
    let copy = try #require(reopened)
    let copyPhoto = try #require(copy.originalPhoto)
    #expect(try copy.readScene() == scene)
    #expect(try copyPhoto.withOriginalFile(verifying: originalSHA) { try Data(contentsOf: $0) } == original)
}

@Test
func existingProjectSurvivesChangedPhotoOnReplace() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let photo = dir.appending(path: "changed")
    let file = dir.appending(path: "existing.bbproj")
    try Data("changed".utf8).write(to: photo)
    let scene = Data(#"{"stage":1}"#.utf8)
    try ProjectAttachmentArchive.write(scene: scene, photo: nil, preview: nil, compressed: false, to: file)
    let before = try Data(contentsOf: file)

    do {
        try ProjectAttachmentArchive.write(scene: Data(#"{"stage":2}"#.utf8), photo: .file(photo, fingerprint: originalSHA),
                                           preview: nil, compressed: false, to: file)
        Issue.record("Replaced the project even though the original photo fingerprint changed.")
    } catch ProjectAttachmentArchive.ArchiveError.originalChanged {
        // The previous save remains intact.
    }
    #expect(try Data(contentsOf: file) == before)
}
