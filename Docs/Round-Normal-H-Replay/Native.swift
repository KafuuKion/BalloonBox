import AppKit
import CryptoKit
import Foundation
import RealityKit
import simd

@main @MainActor
struct Native {
    struct Failure: Error { let observation: String }
    struct Material: Encodable {
        let linearRGB: [Double]
        let alpha: Double
        let roughness, metallic: Float
    }
    struct Line: Encodable {
        let neutralFaces, rollFaces, modelParts: Int
        let mouthPositionMetres, mouthAxis: SIMD3<Float>
        let neutral, roll: Material?
        let rollCornerSHA256: String?
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x",$0) }.joined()
    }

    static func triangle(_ points: [SIMD3<Float>], _ a: UInt32, _ b: UInt32, _ c: UInt32) -> [UInt32] {
        let corners = [a,b,c].map { index in
            let p = points[Int(index)]
            return [p.x.bitPattern,p.y.bitPattern,p.z.bitPattern]
        }
        let abc = corners[0]+corners[1]+corners[2]
        let bca = corners[1]+corners[2]+corners[0]
        let cab = corners[2]+corners[0]+corners[1]
        return [abc,bca,cab].min { $0.lexicographicallyPrecedes($1) }!
    }

    static func capture(_ source: URL) async throws -> Line {
        let root = try await Entity(contentsOf: source)
        var pending = [root]
        var mouths: [Entity] = []
        var neutralCount = 0, rollCount = 0, partCount = 0
        var neutralMaterial: Material?, rollMaterial: Material?
        var rollCorners: [[UInt32]] = []
        while let entity = pending.popLast() {
            pending.append(contentsOf: entity.children)
            if entity.name == "MouthAnchor" { mouths.append(entity) }
            guard let component = entity.components[ModelComponent.self] else { continue }
            for part in component.mesh.contents.models.flatMap({ $0.parts }) {
                let m = part.materialIndex
                guard let indices = part.triangleIndices?.elements,
                      component.materials.indices.contains(m), let pbr = component.materials[m] as? PhysicallyBasedMaterial,
                      let tint = pbr.baseColor.tint.usingColorSpace(.sRGB) else {
                    throw Failure(observation: "native material slot and face indices")
                }
                partCount += 1
                let linear = [tint.redComponent,tint.greenComponent,tint.blueComponent].map { channel -> Double in
                    let value = Double(channel)
                    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                let candidate = Material(linearRGB: linear,
                                         alpha: Double(tint.alphaComponent),roughness:pbr.roughness.scale,metallic:pbr.metallic.scale)
                if abs(candidate.linearRGB[0] - 0.62) < 0.00001 {
                    rollCount += indices.count / 3
                    rollMaterial = candidate
                    let point = part.positions.elements
                    for i in stride(from:0,to:indices.count,by:3) {
                        rollCorners.append(triangle(point,indices[i],indices[i+1],indices[i+2]))
                    }
                } else if abs(candidate.linearRGB[0] - 0.32) < 0.00001 {
                    neutralCount += indices.count / 3
                    neutralMaterial = candidate
                } else { throw Failure(observation: "unexpected native linear color \(candidate.linearRGB)") }
            }
        }
        guard mouths.count == 1, let mouth = mouths.first else { throw Failure(observation: "one original mouth anchor") }
        var rollDigest: String?
        if !rollCorners.isEmpty {
            rollCorners.sort { $0.lexicographicallyPrecedes($1) }
            var sha=SHA256()
            for face in rollCorners { face.withUnsafeBytes { sha.update(bufferPointer:$0) } }
            rollDigest = hex(sha.finalize())
        }
        let v=mouth.transformMatrix(relativeTo:root).columns.1
        return .init(neutralFaces:neutralCount,rollFaces:rollCount,modelParts:partCount,
                     mouthPositionMetres:mouth.position(relativeTo:root),mouthAxis:simd_normalize([v.x,v.y,v.z]),
                     neutral:neutralMaterial,roll:rollMaterial,rollCornerSHA256:rollDigest)
    }

    static func main() async {
        do {
            let args=CommandLine.arguments
            let off=try await capture(URL(fileURLWithPath:args[1]))
            let on=try await capture(URL(fileURLWithPath:args[2]))
            let output=URL(fileURLWithPath:args[3])
            let encoder=JSONEncoder()
            encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
            let data=try encoder.encode(["originalNeutral":off,"explicitRollColor":on])
            try data.write(to:output)
            print(String(decoding:data,as:UTF8.self))
            guard off.neutralFaces==792_576, off.rollFaces==0,
                  on.neutralFaces==743_936, on.rollFaces==48_640,
                  off.mouthPositionMetres==on.mouthPositionMetres, off.mouthAxis==on.mouthAxis,
                  on.rollCornerSHA256=="8dacdc7b15255738b50b87667b9cdb3bde3a26dea60a826ff3d7c574b2ad130d",
                  let roll=on.roll,let neutral=on.neutral,let original=off.neutral,
                  zip(roll.linearRGB,[0.62,0.045,0.19]).allSatisfy({ abs($0-$1)<0.00001 }),
                  neutral.linearRGB==original.linearRGB,
                  roll.alpha==neutral.alpha && neutral.alpha==original.alpha,
                  roll.roughness==neutral.roughness && neutral.roughness==original.roughness,
                  roll.metallic==neutral.metallic && neutral.metallic==original.metallic else {
                throw Failure(observation:"native color-only material face set does not match all authored expectations")
            }
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
