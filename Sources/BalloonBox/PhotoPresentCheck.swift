#if BALLOONBOX_OFFSCREEN
import AppKit
import Metal
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// `--offscreen-photo-present-check <depth-photo> <output-directory>` (BX-41 stage 4, BB-D28).
///
/// Renders drag frames of a balloon in the photo through the pane's drag pipeline. For each, in hidden windows,
/// it times the main thread from frame-ready to presented for the CGImage the pane drew before (a SwiftUI `Image`)
/// and for the Metal layer (`PhotoFrameView`), with HDR on and off; and the renderer's output step both ways.
/// It then compares what the Metal path presents with the CGImage path's pixels: HDR with the master's values,
/// SDR with the Core Image SDR image, at drag size and for a full-size output frame.
@MainActor
enum PhotoPresentCheck {
    private static let frames = 40
    private static let warmUp = 4
    private static let pane = CGSize(width: 600, height: 800)

    static func run(photoURL: URL, output: URL) async throws {
        try OffscreenCheck.require(NSApplication.shared.setActivationPolicy(.prohibited), "no application activation")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        PhotoFrameLayerView.presentsInHiddenWindows = true
        defer { PhotoFrameLayerView.presentsInHiddenWindows = false }
        let presenter = try OffscreenCheck.value(PhotoFramePresenter.shared, "Metal presentation")

        // The fixed-photo editing scene: the built-in balloon in the photo, depth aligned.
        let state = SceneState()
        state.isPaused = true
        let photo = PhotoBackground()
        let object = try OffscreenCheck.value(state.selectedObject, "built-in balloon")
        let fixedCamera = WorkspaceCamera(focus: object.position, yaw: 0.2, tilt: 0.1, distance: 3.2)
        try await photo.load(from: photoURL, camera: fixedCamera, applyCameraExif: false)
        if photo.needsDepthScale {
            try OffscreenCheck.require(photo.selectReference(at: [0.42, 0.68]) && photo.alignDepth(referenceMetres: 8),
                                       "align the photo depth")
        }
        let inputs = PhotoPreviewCache.Inputs(cache: PhotoPreviewCache(), depthRevision: photo.depthEditRevision)
        func request(_ step: Int) throws -> PhotoBackground.RenderRequest {
            let offset = SIMD3<Float>(0.004 * Float(step % 40) - 0.08, 0.002 * Float(step % 20), 0)
            state.setPosition(object.position + offset, for: object.id)
            return try photo.prepareRender(objects: state.objects, mode: .preview, vrm: state.vrm.subject,
                                           workspaceCamera: state.editorCamera)
        }

        // Hidden windows, one per path, each a pane of the same size.
        func window() -> NSWindow {
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: pane), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView?.wantsLayer = true
            return window
        }
        let oldWindow = window(), newWindow = window()
        let oldHost = NSHostingView(rootView: OldPane(image: nil, hdr: true, size: pane))
        let newHost = NSHostingView(rootView: NewPane(frame: nil, hdr: true, size: pane))
        oldWindow.contentView = oldHost
        newWindow.contentView = newHost
        defer {
            oldWindow.close()
            newWindow.close()
        }
        try OffscreenCheck.require(!oldWindow.isVisible && !newWindow.isVisible, "hidden windows")
        var presented = 0
        var presentedFrame: PhotoFrameImage?
        var layerView: PhotoFrameLayerView?

        var timings: [String: [Double]] = [:]
        func record(_ name: String, _ value: Double) { timings[name, default: []].append(value) }
        var dragSize: [Int] = []
        var headrooms: [Double] = []
        var headroomErrors: [Double] = []
        var oldWorkerFrames: [Double] = []
        for step in 0..<(warmUp + frames) {
            let measured = step >= warmUp
            let drag = try request(step)
            let frame = try await drag.render(previewSize: drag.nativeSize.limited(to: PhotoPreviewQuality.fast.editingLongestEdge),
                                              editingQuality: .fast, previewInputs: inputs, recordsPreviewDepth: false)
            let display = frame.display
            dragSize = [display.width, display.height]
            // The renderer's output step: before BB-D28 every frame made a CGImage, its HDR tag and the SDR image;
            // now its pixels go into a shared buffer with their headroom.
            let output = try await Task.detached(priority: .userInitiated) { () throws -> WorkerOutput in
                try WorkerOutput(display, serialFirst: step % 2 == 0)
            }.value
            try OffscreenCheck.require(output.sameHandOff, "the banded hand-off gives the serial hand-off's pixels and headroom")
            if measured {
                record("workerOldMs", output.oldSeconds * 1000)
                record("workerNewMs", output.newSeconds * 1000)
                record("workerHandOffBandedMs", output.handOffSeconds * 1000)
                record("workerHandOffSerialMs", output.serialHandOffSeconds * 1000)
                headrooms.append(Double(display.headroom))
                headroomErrors.append(abs(Double(display.headroom) - Double(output.cgHeadroom)) / max(1e-6, Double(output.cgHeadroom)))
                oldWorkerFrames.append(output.oldSeconds * 1000)
            }
            let fitted = PhotoPreviewSize(width: display.width, height: display.height).fitted(in: pane)
            for hdr in [true, false] {
                // Before: SwiftUI draws the CGImage the renderer made; Core Animation converts it at commit and a
                // deferred Core Image SDR image renders when first drawn.
                let image = hdr ? output.master : output.sdr
                let (oldCPU, oldWall) = mainThreadTime {
                    oldHost.rootView = OldPane(image: image, hdr: hdr, size: fitted)
                    oldHost.layoutSubtreeIfNeeded()
                    oldHost.displayIfNeeded()
                    CATransaction.flush()
                }
                // The first draw of the CGImage, which Core Animation makes when the window is on screen.
                let (drawCPU, drawWall) = mainThreadTime { draw(image) }
                // After: the Metal layer presents the frame's buffer. Drag frames arrive about every 20 ms;
                // leave a display refresh between presents, as between frames.
                try await Task.sleep(for: .milliseconds(17))
                let before = presented
                let (newCPU, newWall) = mainThreadTime {
                    newHost.rootView = NewPane(frame: display, hdr: hdr, size: fitted)
                    newHost.layoutSubtreeIfNeeded()
                    newHost.displayIfNeeded()
                    CATransaction.flush()
                }
                if step == 0 && hdr {
                    // Find the layer view SwiftUI made, to count presents.
                    let view = try OffscreenCheck.value(findLayerView(in: newHost), "the Metal layer view")
                    view.onPresent = { frame, _ in
                        presented += 1
                        presentedFrame = frame
                    }
                    layerView = view
                    continue
                }
                if measured {
                    try OffscreenCheck.require(presented == before + 1 && presentedFrame === display,
                                               "the Metal layer presents each new frame once, during the update")
                    let mode = hdr ? "HDR" : "SDR"
                    record("old\(mode)CommitCPUMs", oldCPU * 1000)
                    record("old\(mode)CommitWallMs", oldWall * 1000)
                    record("old\(mode)FirstDrawCPUMs", drawCPU * 1000)
                    record("old\(mode)FirstDrawWallMs", drawWall * 1000)
                    record("old\(mode)TotalCPUMs", (oldCPU + drawCPU) * 1000)
                    record("new\(mode)CPUMs", newCPU * 1000)
                    record("new\(mode)WallMs", newWall * 1000)
                    if let waits = layerView?.lastPresentWaits {
                        record("new\(mode)DrawableWaitMs", waits.drawable * 1000)
                        record("new\(mode)ScheduleWaitMs", waits.scheduled * 1000)
                    }
                }
            }
        }

        // Pixels: what the Metal path presents against the CGImage path's.
        var comparisons: [[String: Any]] = []
        let compared = try request(7)
        let compareFrame = try await compared.render(
            previewSize: compared.nativeSize.limited(to: PhotoPreviewQuality.fast.editingLongestEdge),
            editingQuality: .fast, previewInputs: inputs, recordsPreviewDepth: false)
        comparisons.append(try compare(compareFrame.display, name: "drag", presenter: presenter, output: output))
        // The photo's own highlights barely pass SDR white. Brighter frames exercise more of the curve.
        for gain: Float in [2, 4, 12] {
            let source = try stored(compareFrame.display).map { pixel -> SIMD4<Float16> in
                let value = SIMD4<Float>(pixel)
                return LinearPhotoImage.stored(SIMD4(value.x * gain, value.y * gain, value.z * gain, value.w))
            }
            let boosted = try source.withUnsafeBufferPointer {
                try PhotoFrameImage.display(LinearPhotoImage(width: compareFrame.display.width,
                                                             height: compareFrame.display.height, copying: $0))
            }
            comparisons.append(try compare(boosted, name: "drag-x\(Int(gain))", presenter: presenter, output: output))
        }
        let full = try request(7)
        let fullFrame = try await full.render(previewSize: full.nativeSize, editingQuality: .standard, previewInputs: nil)
        comparisons.append(try compare(fullFrame.display, name: "full", presenter: presenter, output: output))

        // The view's own present path draws what a direct encode draws, at the pane's drawable size.
        let viewCheck = try await checkViewPresent(compareFrame.display, presenter: presenter)

        // The lens's 32-bit output becomes the same presented pixels and the same master.
        let lensCheck = try checkFloatSource(compareFrame.display)

        func stats(_ values: [Double]) -> [String: Double] {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return [:] }
            return ["median": sorted[sorted.count / 2], "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))],
                    "max": sorted[sorted.count - 1], "mean": sorted.reduce(0, +) / Double(sorted.count)]
        }
        let screen = NSScreen.main
        let report: [String: Any] = [
            "photo": photoURL.lastPathComponent, "frames": frames, "dragFrameSize": dragSize,
            "pane": [pane.width, pane.height], "backingScale": oldWindow.backingScaleFactor,
            "headroom": stats(headrooms), "headroomRelativeErrorVsCG": stats(headroomErrors),
            "timingsMs": timings.mapValues(stats),
            "comparisons": comparisons, "viewPresent": viewCheck, "lensFloatSource": lensCheck,
            "screenEDR": ["current": screen?.maximumExtendedDynamicRangeColorComponentValue ?? 0,
                          "potential": screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 0],
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: output.appendingPathComponent("photo-present.json"), options: .atomic)
        for (name, values) in timings.sorted(by: { $0.key < $1.key }) {
            let s = stats(values)
            print(String(format: "%@: median %.2f, p95 %.2f, max %.2f ms", name, s["median"] ?? 0, s["p95"] ?? 0, s["max"] ?? 0))
        }
        for comparison in comparisons { print(comparison) }
        print("view present: \(viewCheck)")
        print("lens float source: \(lensCheck)")
        print("Photo presentation check written to \(output.path)")
    }

    /// The renderer's output step for one frame, both ways, from the same pixels.
    private struct WorkerOutput: @unchecked Sendable {
        let master: CGImage
        let sdr: CGImage
        let oldSeconds: Double
        let newSeconds: Double
        /// The hand-off alone (`PhotoFrameImage.display`): the pixels copied and the headroom measured in row bands
        /// run concurrently; and as before, one copy into a new buffer, then the headroom measured serially.
        let handOffSeconds: Double
        let serialHandOffSeconds: Double
        /// Both hand-offs give the same pixels and bit for bit the same headroom.
        let sameHandOff: Bool
        /// CG's own headroom of the untagged pixels, which the master is tagged with above 1.
        let cgHeadroom: Float

        init(_ display: PhotoFrameImage, serialFirst: Bool) throws {
            let pixels = try OffscreenCheck.value(display.pixels, "frame pixels")
            let device = try OffscreenCheck.value(PhotoFrameImage.device, "Metal device")
            let count = display.width * display.height
            let image = LinearPhotoImage(width: display.width, height: display.height, copying: UnsafeBufferPointer(
                start: pixels.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count))
            let started = CACurrentMediaTime()
            let linear = try image.cgImage()
            master = try PhotoOutput.presentationImage(linear, hdrEnabled: true)
            sdr = try PhotoOutput.presentationImage(master, hdrEnabled: false)
            let old = CACurrentMediaTime()
            // Alternate which hand-off runs first, so neither always finds the source warm.
            var serial: (seconds: Double, buffer: MTLBuffer?, headroom: Float) = (0, nil, 0)
            func runSerial() {
                let serialStarted = CACurrentMediaTime()
                let buffer = image.withUnsafeStorage { device.makeBuffer(bytes: $0.baseAddress!, length: count * 8, options: .storageModeShared) }
                let headroom = image.withUnsafeStorage { PhotoFrameImage.headroom(of: $0, width: display.width, height: display.height) }
                serial = (CACurrentMediaTime() - serialStarted, buffer, headroom)
            }
            if serialFirst { runSerial() }
            let newStarted = CACurrentMediaTime()
            let fresh = try PhotoFrameImage.display(image)
            let handedOff = CACurrentMediaTime()
            _ = PhotoSDRToneCurve.table(headroom: fresh.headroom, device: device)
            let new = CACurrentMediaTime()
            if !serialFirst { runSerial() }
            oldSeconds = old - started
            newSeconds = new - newStarted
            handOffSeconds = handedOff - newStarted
            serialHandOffSeconds = serial.seconds
            let serialBuffer = try OffscreenCheck.value(serial.buffer, "serial hand-off buffer")
            let freshPixels = try OffscreenCheck.value(fresh.pixels, "hand-off buffer")
            sameHandOff = serial.headroom.bitPattern == fresh.headroom.bitPattern &&
                memcmp(serialBuffer.contents(), freshPixels.contents(), count * 8) == 0
            cgHeadroom = linear.calculatedContentHeadroom
        }
    }

    /// The pane before BB-D28: SwiftUI draws the frame's CGImage.
    private struct OldPane: View {
        let image: CGImage?
        let hdr: Bool
        let size: CGSize

        var body: some View {
            if let image {
                Image(decorative: image, scale: 1)
                    .allowedDynamicRange(hdr ? .high : .standard)
                    .resizable()
                    .frame(width: size.width, height: size.height)
            }
        }
    }

    /// The pane now: the Metal layer presents the frame's buffer.
    private struct NewPane: View {
        let frame: PhotoFrameImage?
        let hdr: Bool
        let size: CGSize

        var body: some View {
            if let frame {
                PhotoFrameView(frame: frame, hdr: hdr)
                    .frame(width: size.width, height: size.height)
            }
        }
    }

    private static func mainThreadTime(_ body: () throws -> Void) rethrows -> (cpu: Double, wall: Double) {
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let wall = CACurrentMediaTime()
        try body()
        return (Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e9, CACurrentMediaTime() - wall)
    }

    /// A proxy for Core Animation's first use of the image on screen: its pixels read once at their own size and
    /// format, which renders a deferred Core Image result.
    private static func draw(_ image: CGImage) {
        let (width, height) = (image.width, image.height)
        guard let space = image.colorSpace,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: image.bitsPerComponent,
                                      bytesPerRow: 0, space: space, bitmapInfo: image.bitmapInfo.rawValue) else { return }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static func findLayerView(in view: NSView) -> PhotoFrameLayerView? {
        if let view = view as? PhotoFrameLayerView { return view }
        for subview in view.subviews { if let found = findLayerView(in: subview) { return found } }
        return nil
    }

    // MARK: - Pixels

    private static func render(_ frame: PhotoFrameImage, hdr: Bool, width: Int, height: Int,
                               presenter: PhotoFramePresenter) throws -> [SIMD4<Float16>] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: PhotoFramePresenter.pixelFormat,
                                                                  width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let target = try OffscreenCheck.value(presenter.device.makeTexture(descriptor: descriptor), "target")
        let commands = try OffscreenCheck.value(presenter.queue.makeCommandBuffer(), "command buffer")
        try presenter.encode(frame, hdr: hdr, into: target, commands: commands)
        commands.commit()
        return try readBack(target, presenter: presenter)
    }

    private static func readBack(_ texture: MTLTexture, presenter: PhotoFramePresenter) throws -> [SIMD4<Float16>] {
        let count = texture.width * texture.height
        let buffer = try OffscreenCheck.value(presenter.device.makeBuffer(length: count * 8, options: .storageModeShared), "read-back")
        let commands = try OffscreenCheck.value(presenter.queue.makeCommandBuffer(), "command buffer")
        let blit = try OffscreenCheck.value(commands.makeBlitCommandEncoder(), "blit")
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: texture.width * 8,
                  destinationBytesPerImage: count * 8)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        try OffscreenCheck.require(commands.status == .completed, "read back the presented texture")
        return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count))
    }

    private static func stored(_ frame: PhotoFrameImage) throws -> [SIMD4<Float16>] {
        let pixels = try OffscreenCheck.value(frame.pixels, "frame pixels")
        let count = frame.width * frame.height
        return Array(UnsafeBufferPointer(start: pixels.contents().bindMemory(to: SIMD4<Float16>.self, capacity: count), count: count))
    }

    /// 16-bit Display P3 values, as the SDR CGImage stores them.
    private static func displayP3(_ image: CGImage) throws -> [UInt16] {
        let (width, height) = (image.width, image.height)
        var values = [UInt16](repeating: 0, count: width * height * 4)
        let space = try OffscreenCheck.value(CGColorSpace(name: CGColorSpace.displayP3), "Display P3")
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 16,
                                          bytesPerRow: width * 8, space: space, bitmapInfo: CGBitmapInfo.byteOrder16Little.rawValue |
                                              CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try OffscreenCheck.require(drawn, "read the SDR image")
        return values
    }

    private static func encodeDisplayP3(_ linear: Float) -> UInt16 {
        let v = min(max(Double(linear), 0), 1)
        let encoded = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        return UInt16((encoded * 65535).rounded())
    }

    private static func compare(_ frame: PhotoFrameImage, name: String, presenter: PhotoFramePresenter,
                                output: URL) throws -> [String: Any] {
        let count = frame.width * frame.height
        // HDR: the stored values, unchanged.
        let source = try stored(frame)
        let hdr = try render(frame, hdr: true, width: frame.width, height: frame.height, presenter: presenter)
        let hdrExact = frame.headroom > 1 ? zip(source, hdr).allSatisfy { $0 == $1 } : true
        let cgHeadroom = try source.withUnsafeBytes {
            try LinearPhotoImage.cgImage(width: frame.width, height: frame.height, copying: $0).calculatedContentHeadroom
        }
        // SDR: against the Core Image SDR image, in 8-bit Display P3 steps.
        let sdr = try render(frame, hdr: false, width: frame.width, height: frame.height, presenter: presenter)
        let reference = try displayP3(frame.sdrImage)
        var encoded = [UInt16](repeating: 0, count: count * 4)
        var sum = 0.0, maximum = 0.0, over1 = 0, over2 = 0
        var diffImage = [UInt8](repeating: 0, count: count * 4)
        for pixel in 0..<count {
            let value = SIMD4<Float>(sdr[pixel])
            var worst = 0.0
            for channel in 0..<3 {
                let mine = encodeDisplayP3(value[channel])
                encoded[pixel * 4 + channel] = mine
                let difference = abs(Double(mine) - Double(reference[pixel * 4 + channel])) / 257
                sum += difference
                maximum = max(maximum, difference)
                worst = max(worst, difference)
            }
            encoded[pixel * 4 + 3] = 65535
            if worst > 1 { over1 += 1 }
            if worst > 2 { over2 += 1 }
            let shade = UInt8(min(255, (worst * 16).rounded()))
            diffImage[pixel * 4] = shade
            diffImage[pixel * 4 + 1] = shade
            diffImage[pixel * 4 + 2] = shade
            diffImage[pixel * 4 + 3] = 255
        }
        try writePNG(frame.sdrImage, to: output.appendingPathComponent("\(name)-sdr-coreimage.png"))
        try writePNG(image16(encoded, width: frame.width, height: frame.height), to: output.appendingPathComponent("\(name)-sdr-metal.png"))
        try writePNG(image8(diffImage, width: frame.width, height: frame.height), to: output.appendingPathComponent("\(name)-sdr-diff16x.png"))
        return [
            "name": name, "size": [frame.width, frame.height], "headroom": Double(frame.headroom),
            "cgHeadroom": Double(cgHeadroom), "masterTag": Double(frame.masterImage.contentHeadroom),
            "hdrIdenticalToMaster": hdrExact,
            "sdrMeanAbs255": sum / Double(count * 3), "sdrMax255": maximum,
            "sdrPixelsOver1of255": Double(over1) / Double(count), "sdrPixelsOver2of255": Double(over2) / Double(count),
        ]
    }

    private static func image16(_ values: [UInt16], width: Int, height: Int) throws -> CGImage {
        let space = try OffscreenCheck.value(CGColorSpace(name: CGColorSpace.displayP3), "Display P3")
        let data = values.withUnsafeBytes { Data($0) }
        return try OffscreenCheck.value(CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: width * 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue |
                CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: data as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent), "16-bit image")
    }

    private static func image8(_ values: [UInt8], width: Int, height: Int) throws -> CGImage {
        let space = try OffscreenCheck.value(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        return try OffscreenCheck.value(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(values) as CFData)!, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent), "8-bit image")
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let destination = try OffscreenCheck.value(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil),
                                                   "open \(url.lastPathComponent)")
        CGImageDestinationAddImage(destination, image, nil)
        try OffscreenCheck.require(CGImageDestinationFinalize(destination), "write \(url.lastPathComponent)")
    }

    /// The pane's view presents into its drawable what a direct encode draws at that size, for both settings.
    private static func checkViewPresent(_ frame: PhotoFrameImage, presenter: PhotoFramePresenter) async throws -> [String: Any] {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: pane), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let fitted = PhotoPreviewSize(width: frame.width, height: frame.height).fitted(in: pane)
        let view = PhotoFrameLayerView(frame: CGRect(origin: .zero, size: fitted))
        window.contentView = NSView(frame: CGRect(origin: .zero, size: pane))
        window.contentView?.wantsLayer = true
        window.contentView?.addSubview(view)
        var result: [String: Any] = [:]
        for hdr in [true, false] {
            var drawn: [SIMD4<Float16>]?
            var drawableSize: [Int] = []
            view.onPresent = { _, texture in
                drawableSize = [texture.width, texture.height]
                drawn = try? readBack(texture, presenter: presenter)
            }
            view.show(frame, hdr: hdr)
            view.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let presentedPixels = try OffscreenCheck.value(drawn, "the view presents in a hidden window")
            let direct = try render(frame, hdr: hdr, width: drawableSize[0], height: drawableSize[1], presenter: presenter)
            result[hdr ? "hdrSameAsEncode" : "sdrSameAsEncode"] = presentedPixels == direct
            result["drawableSize"] = drawableSize
            let layer = try OffscreenCheck.value(view.layer as? CAMetalLayer, "Metal layer")
            result[hdr ? "hdrLayer" : "sdrLayer"] = [
                "wantsExtendedDynamicRangeContent": layer.wantsExtendedDynamicRangeContent,
                "contentsHeadroom": layer.contentsHeadroom, "preferredDynamicRange": layer.preferredDynamicRange.rawValue,
                "toneMapMode": layer.toneMapMode.rawValue, "pixelFormat": layer.pixelFormat.rawValue,
                "colorspace": (layer.colorspace?.name as String?) ?? "none",
            ]
        }
        // Hidden or occluded, a new frame is not presented and nothing is queued until it shows again.
        var presents = 0
        view.onPresent = { _, _ in presents += 1 }
        view.isHidden = true
        view.show(frame, hdr: true)
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        let hiddenPresents = presents
        view.isHidden = false
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        result["presentsWhileHidden"] = hiddenPresents
        result["presentsWhenShownAgain"] = presents - hiddenPresents
        PhotoFrameLayerView.presentsInHiddenWindows = false
        view.show(try PhotoFrameImage.display(LinearPhotoImage(width: 4, height: 4)), hdr: false)
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
        result["presentsInOffscreenWindowNormally"] = presents - hiddenPresents - 1
        PhotoFrameLayerView.presentsInHiddenWindows = true
        try OffscreenCheck.require(result["hdrSameAsEncode"] as? Bool == true && result["sdrSameAsEncode"] as? Bool == true,
                                   "the view presents what the presenter encodes")
        try OffscreenCheck.require(hiddenPresents == 0 && presents - hiddenPresents == 1 &&
                                   result["presentsInOffscreenWindowNormally"] as? Int == 0,
                                   "present nothing while hidden or not on screen; present the latest frame once shown")
        return result
    }

    /// A 32-bit extended-linear image (the lens's output) presents the same half-float pixels and keeps its master.
    private static func checkFloatSource(_ frame: PhotoFrameImage) throws -> [String: Any] {
        let source = try stored(frame)
        let floats = source.map { SIMD4<Float>($0) }
        let linear = try CameraLensFrame.makeLinearImage(floats, width: frame.width, height: frame.height)
        let fromFloats = try PhotoFrameImage.display(linear)
        let samePixels = try stored(fromFloats) == source
        let expected = try PhotoOutput.presentationImage(linear, hdrEnabled: true)
        let master = try fromFloats.master
        let sameMaster = try CameraLensFrame.readLinear(master) == CameraLensFrame.readLinear(expected) &&
            master.contentHeadroom == expected.contentHeadroom
        try OffscreenCheck.require(samePixels && sameMaster && fromFloats.headroom == frame.headroom,
                                   "a 32-bit source presents the same pixels and makes the same master")
        return ["samePixels": samePixels, "sameMaster": sameMaster, "headroom": Double(fromFloats.headroom)]
    }
}
#endif
