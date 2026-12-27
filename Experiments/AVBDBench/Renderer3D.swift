import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers
import BalloonAVBD

/// Real 3D Surface-Shaded + Wireframe Z-Buffered Software Rasterizer for AVBD Visual Audits.
/// Renders multi-angle 3D studio views (Front, Side, 45°, Treble Eye-Hole 3x Closeup),
/// thickness-linked Crystal Pink latex shading, floor grid, rigid obstacles, and 60 fps MP4s via ffmpeg.
final class Renderer3D {
    typealias Vec3 = SIMD3<Float>
    typealias Tri = SIMD3<Int32>

    struct Camera {
        var eye: Vec3
        var target: Vec3
        var up: Vec3 = Vec3(0, 1, 0)
        var fovYDeg: Float = 36.0
    }

    struct MeshDraw {
        let positions: [Vec3]
        let normals: [Vec3]
        let triangles: [Tri]
        let thickness: [Float]?
        let baseColor: Vec3
        let isCrystalLatex: Bool
        let drawWireframe: Bool
        let wireColor: Vec3
    }

    let width: Int
    let height: Int
    private var colorBuf: [UInt8] // RGBA8
    private var depthBuf: [Float]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        self.colorBuf = [UInt8](repeating: 0, count: width * height * 4)
        self.depthBuf = [Float](repeating: .infinity, count: width * height)
    }

    func clear(topRGB: Vec3 = Vec3(0.95, 0.96, 0.98), bottomRGB: Vec3 = Vec3(0.84, 0.87, 0.92)) {
        for y in 0..<height {
            let t = Float(y) / Float(max(1, height - 1))
            let c = topRGB * (1.0 - t) + bottomRGB * t
            let r = UInt8(max(0, min(255, c.x * 255)))
            let g = UInt8(max(0, min(255, c.y * 255)))
            let b = UInt8(max(0, min(255, c.z * 255)))
            let rowOff = y * width * 4
            for x in 0..<width {
                let o = rowOff + x * 4
                colorBuf[o] = r; colorBuf[o + 1] = g; colorBuf[o + 2] = b; colorBuf[o + 3] = 255
                depthBuf[y * width + x] = .infinity
            }
        }
    }

    private func buildViewProj(_ cam: Camera) -> (right: Vec3, up: Vec3, fwd: Vec3, focal: Float) {
        let fwd = simd_normalize(cam.target - cam.eye)
        let right = simd_normalize(simd_cross(fwd, cam.up))
        let up = simd_cross(right, fwd)
        let focal = (Float(height) * 0.5) / tanf(cam.fovYDeg * Float.pi / 360.0)
        return (right, up, fwd, focal)
    }

    @inline(__always)
    private func project(_ p: Vec3, eye: Vec3, right: Vec3, up: Vec3, fwd: Vec3, focal: Float) -> SIMD3<Float> {
        let rel = p - eye
        let z = simd_dot(rel, fwd)
        let invZ = 1.0 / max(z, 1e-4)
        let sx = Float(width) * 0.5 + simd_dot(rel, right) * focal * invZ
        let sy = Float(height) * 0.5 - simd_dot(rel, up) * focal * invZ
        return SIMD3(sx, sy, z)
    }

    /// Draws a subtle reference floor grid at y = floorY.
    func drawFloorGrid(y floorY: Float, extent: Float = 0.50, step: Float = 0.05, camera: Camera) {
        let vp = buildViewProj(camera)
        let n = Int((extent / step).rounded())
        for i in -n...n {
            let v = Float(i) * step
            let col: Vec3 = (i == 0) ? Vec3(0.55, 0.60, 0.68) : Vec3(0.75, 0.78, 0.84)
            drawLine3D(Vec3(-extent, floorY, v), Vec3(extent, floorY, v), color: col, camera: camera, vp: vp)
            drawLine3D(Vec3(v, floorY, -extent), Vec3(v, floorY, extent), color: col, camera: camera, vp: vp)
        }
    }

    /// Draws a shaded horizontal translucent plate (e.g., top plate or wall) at y = plateY.
    func drawHorizontalPlate(y plateY: Float, halfExtent: Float = 0.28, color: Vec3 = Vec3(0.28, 0.34, 0.44), camera: Camera) {
        let y0 = plateY
        let y1 = plateY + 0.008
        let e = halfExtent
        let verts: [Vec3] = [
            Vec3(-e, y0, -e), Vec3(e, y0, -e), Vec3(e, y0, e), Vec3(-e, y0, e),
            Vec3(-e, y1, -e), Vec3(e, y1, -e), Vec3(e, y1, e), Vec3(-e, y1, e),
        ]
        let tris: [Tri] = [
            Tri(0, 2, 1), Tri(0, 3, 2),
            Tri(4, 5, 6), Tri(4, 6, 7),
            Tri(0, 1, 5), Tri(0, 5, 4),
            Tri(1, 2, 6), Tri(1, 6, 5),
            Tri(2, 3, 7), Tri(2, 7, 6),
            Tri(3, 0, 4), Tri(3, 4, 7),
        ]
        let normals = Self.computeVertexNormals(verts, tris)
        drawMesh(MeshDraw(
            positions: verts, normals: normals, triangles: tris,
            thickness: nil, baseColor: color, isCrystalLatex: false,
            drawWireframe: true, wireColor: Vec3(0.15, 0.20, 0.28)
        ), camera: camera)
    }

    /// Draws a shaded 3D box obstacle.
    func drawBox(center: Vec3, half: Vec3, rotation: simd_quatf = simd_quatf(real: 1, imag: .zero),
                 color: Vec3 = Vec3(0.32, 0.48, 0.72), camera: Camera) {
        let local: [Vec3] = [
            Vec3(-half.x, -half.y, -half.z), Vec3(half.x, -half.y, -half.z),
            Vec3(half.x, half.y, -half.z), Vec3(-half.x, half.y, -half.z),
            Vec3(-half.x, -half.y, half.z), Vec3(half.x, -half.y, half.z),
            Vec3(half.x, half.y, half.z), Vec3(-half.x, half.y, half.z),
        ]
        let verts = local.map { center + rotation.act($0) }
        let tris: [Tri] = [
            Tri(0, 2, 1), Tri(0, 3, 2),
            Tri(4, 5, 6), Tri(4, 6, 7),
            Tri(0, 1, 5), Tri(0, 5, 4),
            Tri(2, 3, 7), Tri(2, 7, 6),
            Tri(1, 2, 6), Tri(1, 6, 5),
            Tri(3, 0, 4), Tri(3, 4, 7),
        ]
        let normals = Self.computeVertexNormals(verts, tris)
        drawMesh(MeshDraw(
            positions: verts, normals: normals, triangles: tris,
            thickness: nil, baseColor: color, isCrystalLatex: false,
            drawWireframe: true, wireColor: Vec3(0.14, 0.22, 0.36)
        ), camera: camera)
    }

    func drawMesh(_ draw: MeshDraw, camera: Camera) {
        let vp = buildViewProj(camera)
        let nV = draw.positions.count
        var proj = [SIMD3<Float>](repeating: .zero, count: nV)
        for i in 0..<nV {
            proj[i] = project(draw.positions[i], eye: camera.eye, right: vp.right, up: vp.up, fwd: vp.fwd, focal: vp.focal)
        }

        let keyDir = simd_normalize(Vec3(0.45, 0.75, 0.55))
        let fillDir = simd_normalize(Vec3(-0.65, 0.30, 0.65))
        let rimDir = simd_normalize(Vec3(0.0, 0.45, -0.88))

        for t in draw.triangles {
            let i0 = Int(t.x), i1 = Int(t.y), i2 = Int(t.z)
            let p0 = proj[i0], p1 = proj[i1], p2 = proj[i2]
            if p0.z <= 0.01 || p1.z <= 0.01 || p2.z <= 0.01 { continue }

            let minX = max(0, Int(floor(min(p0.x, min(p1.x, p2.x)))))
            let maxX = min(width - 1, Int(ceil(max(p0.x, max(p1.x, p2.x)))))
            let minY = max(0, Int(floor(min(p0.y, min(p1.y, p2.y)))))
            let maxY = min(height - 1, Int(ceil(max(p0.y, max(p1.y, p2.y)))))
            if minX > maxX || minY > maxY { continue }

            let area = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x)
            if abs(area) < 1e-4 { continue }
            let invArea = 1.0 / area

            let invZ0 = 1.0 / p0.z, invZ1 = 1.0 / p1.z, invZ2 = 1.0 / p2.z
            let w0 = draw.positions[i0], w1 = draw.positions[i1], w2 = draw.positions[i2]
            let n0 = draw.normals[i0], n1 = draw.normals[i1], n2 = draw.normals[i2]
            let th0 = draw.thickness?[i0] ?? 0.00027
            let th1 = draw.thickness?[i1] ?? 0.00027
            let th2 = draw.thickness?[i2] ?? 0.00027

            for py in minY...maxY {
                let fy = Float(py) + 0.5
                for px in minX...maxX {
                    let fx = Float(px) + 0.5
                    let e0 = ((p2.x - p1.x) * (fy - p1.y) - (p2.y - p1.y) * (fx - p1.x)) * invArea
                    let e1 = ((p0.x - p2.x) * (fy - p2.y) - (p0.y - p2.y) * (fx - p2.x)) * invArea
                    let e2 = 1.0 - e0 - e1
                    if e0 < -1e-4 || e1 < -1e-4 || e2 < -1e-4 { continue }

                    // Perspective-correct 1/z depth interpolation (eliminates z-bowing on large flat plates!)
                    let z = 1.0 / (e0 * invZ0 + e1 * invZ1 + e2 * invZ2)
                    let idx = py * width + px
                    if z >= depthBuf[idx] { continue }
                    depthBuf[idx] = z

                    let wPos = e0 * w0 + e1 * w1 + e2 * w2
                    var nrm = e0 * n0 + e1 * n1 + e2 * n2
                    let nl = simd_length(nrm)
                    nrm = nl > 1e-6 ? nrm / nl : Vec3(0, 1, 0)
                    let viewDir = simd_normalize(camera.eye - wPos)
                    // Two-sided shading for thin latex shells
                    if simd_dot(nrm, viewDir) < 0 { nrm = -nrm }

                    let ndv = max(0.0, simd_dot(nrm, viewDir))
                    let diffKey = max(0.0, simd_dot(nrm, keyDir))
                    let diffFill = max(0.0, simd_dot(nrm, fillDir))
                    let diffRim = max(0.0, simd_dot(nrm, rimDir))

                    let halfKey = simd_normalize(keyDir + viewDir)
                    let specKey = powf(max(0.0, simd_dot(nrm, halfKey)), draw.isCrystalLatex ? 96.0 : 32.0)
                    let halfFill = simd_normalize(fillDir + viewDir)
                    let specFill = powf(max(0.0, simd_dot(nrm, halfFill)), 48.0)

                    var shaded: Vec3
                    if draw.isCrystalLatex {
                        // Crystal Pink Beer-Lambert wall-thickness response (BX-56 / BX-61)
                        let h = max(1e-5, e0 * th0 + e1 * th1 + e2 * th2)
                        let thickNorm = min(1.0, max(0.0, (h - 0.00003) / 0.00024)) // 0 = thin/MAX, 1 = thick/P-D
                        let deepPink = Vec3(0.92, 0.24, 0.50)
                        let clearPink = Vec3(0.99, 0.72, 0.84)
                        let albedo = clearPink * (1.0 - thickNorm) + deepPink * thickNorm
                        let fresnel = 0.04 + 0.96 * powf(1.0 - ndv, 3.2)
                        let grazingTint = Vec3(0.96, 0.30, 0.58)
                        let bodyCol = albedo * (0.42 + 0.52 * diffKey + 0.22 * diffFill)
                        shaded = bodyCol * (1.0 - 0.45 * fresnel) + grazingTint * (0.45 * fresnel)
                            + Vec3(1.0, 0.96, 0.98) * (0.78 * specKey + 0.25 * specFill + 0.20 * diffRim * fresnel)
                    } else {
                        shaded = draw.baseColor * (0.30 + 0.62 * diffKey + 0.22 * diffFill)
                            + Vec3(0.95, 0.97, 1.0) * (0.28 * specKey)
                    }

                    // Crisp subtle wireframe overlay on triangle edges
                    if draw.drawWireframe {
                        let minBary = min(e0, min(e1, e2))
                        if minBary < 0.045 {
                            let wf = 1.0 - (minBary / 0.045)
                            shaded = shaded * (1.0 - 0.45 * wf) + draw.wireColor * (0.45 * wf)
                        }
                    }

                    let o = idx * 4
                    colorBuf[o] = UInt8(max(0, min(255, shaded.x * 255.0)))
                    colorBuf[o + 1] = UInt8(max(0, min(255, shaded.y * 255.0)))
                    colorBuf[o + 2] = UInt8(max(0, min(255, shaded.z * 255.0)))
                    colorBuf[o + 3] = 255
                }
            }
        }
    }

    private func drawLine3D(_ a: Vec3, _ b: Vec3, color: Vec3, camera: Camera, vp: (right: Vec3, up: Vec3, fwd: Vec3, focal: Float)) {
        let pa = project(a, eye: camera.eye, right: vp.right, up: vp.up, fwd: vp.fwd, focal: vp.focal)
        let pb = project(b, eye: camera.eye, right: vp.right, up: vp.up, fwd: vp.fwd, focal: vp.focal)
        if pa.z <= 0.02 || pb.z <= 0.02 { return }
        let steps = Int(max(abs(pb.x - pa.x), abs(pb.y - pa.y)))
        guard steps > 0 && steps < 4000 else { return }
        let r = UInt8(max(0, min(255, color.x * 255)))
        let g = UInt8(max(0, min(255, color.y * 255)))
        let bl = UInt8(max(0, min(255, color.z * 255)))
        for s in 0...steps {
            let t = Float(s) / Float(steps)
            let x = Int((pa.x + (pb.x - pa.x) * t).rounded())
            let y = Int((pa.y + (pb.y - pa.y) * t).rounded())
            let z = pa.z + (pb.z - pa.z) * t
            if x >= 0 && x < width && y >= 0 && y < height {
                let idx = y * width + x
                if z < depthBuf[idx] {
                    let o = idx * 4
                    colorBuf[o] = r; colorBuf[o + 1] = g; colorBuf[o + 2] = bl; colorBuf[o + 3] = 255
                }
            }
        }
    }

    func makeCGImage() -> CGImage? {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(colorBuf) as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    func savePNG(to url: URL) throws {
        guard let img = makeCGImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Renderer3D", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to save PNG"])
        }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "Renderer3D", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
        }
    }

    /// Composites a 2x2 grid of 4 CGImages (e.g. Front, Side, 45°, 3x Closeup) into one PNG!
    static func saveGrid2x2(images: [CGImage], to url: URL) throws {
        guard images.count == 4 else { return }
        let w = images[0].width, h = images[0].height
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w * 2, height: h * 2,
            bitsPerComponent: 8, bytesPerRow: w * 2 * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        // CGContext origin is bottom-left: top-left=(0,h), top-right=(w,h), bottom-left=(0,0), bottom-right=(w,0)
        ctx.draw(images[0], in: CGRect(x: 0, y: h, width: w, height: h))
        ctx.draw(images[1], in: CGRect(x: w, y: h, width: w, height: h))
        ctx.draw(images[2], in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(images[3], in: CGRect(x: w, y: 0, width: w, height: h))
        guard let combined = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, combined, nil)
        CGImageDestinationFinalize(dest)
    }

    static func encodeMP4(frameDir: URL, outMP4: URL, fps: Int = 60) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        proc.arguments = [
            "-nostdin", "-y", "-framerate", "\(fps)",
            "-i", frameDir.appendingPathComponent("frame_%04d.png").path,
            "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20",
            outMP4.path,
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw NSError(domain: "ffmpeg", code: Int(proc.terminationStatus), userInfo: nil)
        }
    }

    static func computeVertexNormals(_ pos: [Vec3], _ tris: [Tri]) -> [Vec3] {
        var n = [Vec3](repeating: .zero, count: pos.count)
        for t in tris {
            let ia = Int(t.x), ib = Int(t.y), ic = Int(t.z)
            let fn = simd_cross(pos[ib] - pos[ia], pos[ic] - pos[ia])
            n[ia] += fn; n[ib] += fn; n[ic] += fn
        }
        for i in 0..<n.count {
            let l = simd_length(n[i])
            n[i] = l > 1e-12 ? n[i] / l : Vec3(0, 1, 0)
        }
        return n
    }
}
