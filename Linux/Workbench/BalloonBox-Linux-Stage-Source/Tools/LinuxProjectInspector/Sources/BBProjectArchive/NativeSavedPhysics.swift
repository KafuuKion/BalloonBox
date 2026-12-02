import CoreFoundation
import Foundation

/// A projection of explicitly saved native values. Linux does not resolve
/// geometry, apply constraints or infer whether simulation may resume.
public struct NativeSavedPhysics: Encodable, Sendable {
    struct Body: Encodable, Sendable {
        let name: String
        let fixed: Bool?
        let anchorSaved: Bool?
        let anchorEnabled: Bool?
        let forceSaved: Bool?
        let footprintShape: String?
        let footprintSquareMetres: Double?
        let localDirection: [Double]?
    }
    struct HeldContact: Encodable, Sendable {
        let subject: String?
        let prop: String?
    }

    let paused: Bool?
    let checkpointSaved: Bool
    let bodies: [Body]
    let heldContacts: [HeldContact]?

    init?(scene: [String: Any]?) {
        guard let scene, scene["format"] as? String == "balloonbox.scene" else { return nil }
        let objects = scene["objects"] as? [[String: Any]] ?? []
        let checkpoint = scene["checkpoint"] as? [String: Any]
        let anchors = checkpoint?["importedSurfaceAnchors"] as? [[String: Any]]
        let forces = checkpoint?["importedSurfaceForces"] as? [[String: Any]]
        func indexed(_ entries: [[String: Any]]?) -> [String: [String: Any]] {
            var result = [String: [String: Any]]()
            for entry in entries ?? [] {
                if let id = entry["objectID"] as? String, let state = entry["state"] as? [String: Any] {
                    result[id] = state
                }
            }
            return result
        }
        func flag(_ raw: Any?) -> Bool? {
            guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        let anchorByID = indexed(anchors), forceByID = indexed(forces)
        var names = [String: String]()
        bodies = objects.map { object in
            let id = object["id"] as? String ?? ""
            let name = object["name"] as? String ?? "未命名物体"
            if !id.isEmpty { names[id] = name }
            let anchor = anchorByID[id]
            let definition = forceByID[id]?["definition"] as? [String: Any]
            let region = definition?["region"] as? [String: Any]
            let footprint = region?["footprint"] as? [String: Any]
            return Body(name: name, fixed: flag(object["fixed"]),
                        anchorSaved: anchors.map { _ in anchor != nil },
                        anchorEnabled: flag(anchor?["isEnabled"]),
                        forceSaved: forces.map { _ in definition != nil },
                        footprintShape: footprint?["shape"] as? String,
                        footprintSquareMetres: footprint?["projectedSquareMetres"] as? Double,
                        localDirection: definition?["localDirection"] as? [Double])
        }
        heldContacts = (checkpoint?["roundHeldPads"] as? [[String: Any]])?.map {
            HeldContact(subject: names[$0["balloonID"] as? String ?? ""],
                        prop: names[$0["toolID"] as? String ?? ""])
        }
        paused = flag(scene["isPaused"])
        checkpointSaved = checkpoint != nil
    }
}
