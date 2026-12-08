import AppKit
import Metal
import QuartzCore
import SwiftUI
import Synchronization

/// Triple-buffer ring for presentation staging buffers (`MTLBuffer`s of `SIMD4<Float16>` pixels,
/// matching `CAMetalLayer.maximumDrawableCount`). A slot stays reserved while held by a `PhotoFrameImage`
/// on the CPU or referenced by any in-flight presentation `MTLCommandBuffer` on the GPU, and returns
/// to the free pool once both are done. Exhaustion or differing buffer sizes fall back cleanly to
/// unpooled allocations without blocking.
final class PhotoFrameBufferRing: @unchecked Sendable {
    static let capacity = 3
    private static let maxTotalBytes = 384 << 20

    fileprivate final class Slot: @unchecked Sendable {
        let buffer: MTLBuffer
        let length: Int
        var cpuHeld = true
        var gpuInFlight = 0

        init(buffer: MTLBuffer, length: Int) {
            self.buffer = buffer
            self.length = length
        }
    }

    final class Lease: @unchecked Sendable {
        private let ring: PhotoFrameBufferRing
        private let slot: Slot

        fileprivate init(ring: PhotoFrameBufferRing, slot: Slot) {
            self.ring = ring
            self.slot = slot
        }

        func retainGPU(on commands: MTLCommandBuffer) {
            ring.retainGPU(slot, on: commands)
        }

        deinit {
            ring.releaseCPU(slot)
        }
    }

    private struct State: @unchecked Sendable {
        var slots: [Slot] = []
        var pendingLength: Int?
    }

    let device: MTLDevice
    private let state = Mutex(State())

    init(device: MTLDevice) {
        self.device = device
    }

    /// Acquires a shared buffer of `length` bytes, reusing an idle ring slot when available or
    /// falling back to a one-off unpooled allocation when the ring is exhausted or sized differently.
    func acquire(length: Int) -> (buffer: MTLBuffer, lease: Lease?)? {
        guard length > 0 else { return nil }
        enum Plan {
            case reuse(Slot)
            case allocate(pool: Bool)
        }
        let plan: Plan = state.withLock { state in
            if let index = state.slots.firstIndex(where: { !$0.cpuHeld && $0.gpuInFlight == 0 && $0.length == length }) {
                let slot = state.slots.remove(at: index)
                slot.cpuHeld = true
                state.slots.append(slot)
                state.pendingLength = nil
                return .reuse(slot)
            }
            let fitsSingle = length <= Self.maxTotalBytes / Self.capacity
            if state.slots.count < Self.capacity && fitsSingle {
                state.pendingLength = nil
                return .allocate(pool: true)
            }
            if fitsSingle, state.pendingLength == length,
               state.slots.contains(where: { !$0.cpuHeld && $0.gpuInFlight == 0 }) {
                return .allocate(pool: true)
            }
            if state.slots.contains(where: { !$0.cpuHeld && $0.gpuInFlight == 0 }) {
                state.pendingLength = length
            }
            return .allocate(pool: false)
        }
        switch plan {
        case .reuse(let slot):
            return (slot.buffer, Lease(ring: self, slot: slot))
        case .allocate(let pool):
            guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else { return nil }
            guard pool else { return (buffer, nil) }
            let lease: Lease? = state.withLock { state in
                let totalBytes = state.slots.reduce(0) { $0 + $1.length }
                if state.slots.count < Self.capacity && totalBytes + length <= Self.maxTotalBytes {
                    let slot = Slot(buffer: buffer, length: length)
                    state.slots.append(slot)
                    state.pendingLength = nil
                    return Lease(ring: self, slot: slot)
                }
                if state.pendingLength == length,
                   let evictIndex = state.slots.firstIndex(where: { !$0.cpuHeld && $0.gpuInFlight == 0 && $0.length != length }),
                   totalBytes - state.slots[evictIndex].length + length <= Self.maxTotalBytes {
                    state.slots.remove(at: evictIndex)
                    let slot = Slot(buffer: buffer, length: length)
                    state.slots.append(slot)
                    if !state.slots.contains(where: { !$0.cpuHeld && $0.gpuInFlight == 0 && $0.length != length }) {
                        state.pendingLength = nil
                    }
                    return Lease(ring: self, slot: slot)
                }
                return nil
            }
            return (buffer, lease)
        }
    }

    fileprivate func retainGPU(_ slot: Slot, on commands: MTLCommandBuffer) {
        state.withLock { _ in
            slot.gpuInFlight += 1
        }
        commands.addCompletedHandler { [self, slot] _ in
            releaseGPU(slot)
        }
    }

    private func releaseGPU(_ slot: Slot) {
        state.withLock { _ in
            slot.gpuInFlight -= 1
        }
    }

    private func releaseCPU(_ slot: Slot) {
        state.withLock { _ in
            slot.cpuHeld = false
        }
    }
}

/// Draws a rendered photography frame from its Metal buffer into a drawable (BX-41 stage 4, BB-D28).
///
/// As macOS image editors show HDR, the pane is a `CAMetalLayer` with `rgba16Float` drawables in extended-linear
/// Display P3. With HDR on, the shader passes the linear values through and the layer is tagged with the frame's
/// headroom, so the system fits highlights to the display's current EDR headroom as it does for a CGImage tagged
/// with that headroom. With HDR off it applies the Core Image tone curve the SDR CGImage used, then clips to SDR.
/// Larger frames are averaged over each drawable pixel's footprint; smaller ones are interpolated bilinearly.
final class PhotoFramePresenter: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let placeholder: MTLBuffer

    static let pixelFormat = MTLPixelFormat.rgba16Float
    static let colorSpace = LinearPhotoImage.colorSpace

    /// How the shader turns stored values into drawable values.
    enum Mode: UInt32 {
        /// HDR: the stored linear values.
        case linear = 0
        /// SDR content: clipped to 0...1.
        case clipped = 1
        /// HDR content shown as SDR: Core Image's tone curve from the frame's headroom, then clipped.
        case toneMapped = 2

        init(frameHeadroom: Float, hdr: Bool) {
            self = frameHeadroom <= 1 ? .clipped : hdr ? .linear : .toneMapped
        }
    }

    private struct Uniforms {
        var size: SIMD2<UInt32>
        var scale: SIMD2<Float>
        var taps: UInt32
        var mode: UInt32
        var headroom: Float
        var curveCount: UInt32
    }

    private init() throws {
        guard let device = PhotoFrameImage.device else { throw PhotoGPUError("没有Metal设备") }
        guard let queue = device.makeCommandQueue(),
              let placeholder = device.makeBuffer(length: 16, options: .storageModeShared) else {
            throw PhotoGPUError("无法创建摄影画面的Metal命令队列")
        }
        queue.label = "BalloonBox photo presentation"
        let options = MTLCompileOptions()
        options.mathMode = .safe
        let started = ContinuousClock.now
        let library = try device.makeLibrary(source: Self.source, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "BalloonBox photo presentation"
        descriptor.vertexFunction = library.makeFunction(name: "presentVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "presentFragment")
        guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil else { throw PhotoGPUError("缺少摄影画面呈现函数") }
        descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        self.device = device
        self.queue = queue
        self.placeholder = placeholder
        PhotoGPU.log("compiled the photo presentation in \(Int(((ContinuousClock.now - started) / .milliseconds(1)).rounded())) ms")
    }

    /// Compiled once per process, before the first frame needs it when possible.
    static let shared: PhotoFramePresenter? = {
        do {
            return try PhotoFramePresenter()
        } catch {
            PhotoGPU.log("photo presentation unavailable, the pane draws CGImages: \(error)")
            return nil
        }
    }()

    /// Shared triple-buffer ring for presentation staging buffers, independent of shader compilation.
    static let bufferRing: PhotoFrameBufferRing? = PhotoFrameImage.device.map(PhotoFrameBufferRing.init)

    static func prewarm() {
        Task.detached(priority: .utility) { _ = shared }
    }

    /// Whether `encode` can draw this frame.
    func canPresent(_ frame: PhotoFrameImage) -> Bool {
        frame.pixels?.device === device
    }

    /// Draws `frame` over all of `target`, an `rgba16Float` texture in extended-linear Display P3.
    func encode(_ frame: PhotoFrameImage, hdr: Bool, into target: MTLTexture, commands: MTLCommandBuffer) throws {
        guard let pixels = frame.pixels, pixels.device === device else { throw PhotoGPUError("摄影画面不在呈现设备上") }
        var mode = Mode(frameHeadroom: frame.headroom, hdr: hdr)
        var curve: MTLBuffer?
        if mode == .toneMapped {
            curve = PhotoSDRToneCurve.table(headroom: frame.headroom, device: device)
            if curve == nil {
                PhotoGPU.log("SDR tone curve unavailable, clipping this frame")
                mode = .clipped
            }
        }
        let scale = SIMD2(Float(frame.width) / Float(target.width), Float(frame.height) / Float(target.height))
        let footprint = max(scale.x, scale.y)
        var uniforms = Uniforms(size: SIMD2(UInt32(frame.width), UInt32(frame.height)), scale: scale,
                                taps: footprint > 1 ? UInt32(min(8, footprint.rounded(.up))) : 1,
                                mode: mode.rawValue, headroom: frame.headroom, curveCount: UInt32(PhotoSDRToneCurve.count))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw PhotoGPUError("无法编码摄影画面") }
        encoder.label = "BalloonBox photo presentation"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBuffer(pixels, offset: 0, index: 1)
        encoder.setFragmentBuffer(curve ?? placeholder, offset: 0, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        frame.retainForGPU(commands)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct PresentUniforms {
        uint2 size;
        float2 scale;
        uint taps;
        uint mode;
        float headroom;
        uint curveCount;
    };

    vertex float4 presentVertex(uint id [[vertex_id]]) {
        float2 corner = float2(float((id << 1) & 2), float(id & 2));
        return float4(corner * 2.0 - 1.0, 0.0, 1.0);
    }

    // CG's linear Display P3 to linear BT.2020 rows: the measure of headroom and of Core Image's tone curve.
    constant float3 bt2020Red = float3(0.7538269, 0.1986032, 0.0475698);
    constant float3 bt2020Green = float3(0.0457511, 0.9417547, 0.0124941);
    constant float3 bt2020Blue = float3(-0.0012097, 0.0176101, 0.9835996);

    static float4 shown(float4 stored, constant PresentUniforms &u, device const float *curve) {
        if (u.mode == 0) return stored;
        if (stored.a <= 0.0) return float4(0.0);
        float3 rgb = stored.rgb / stored.a;
        if (u.mode == 2) {
            float m = max(max(dot(bt2020Red, rgb), dot(bt2020Green, rgb)), max(dot(bt2020Blue, rgb), 0.0));
            float ratio;
            if (m >= u.headroom) {
                ratio = 1.0 / m;
            } else {
                float t = sqrt(m / u.headroom) * float(u.curveCount - 1);
                uint i = min(uint(t), u.curveCount - 2);
                ratio = mix(curve[i], curve[i + 1], t - float(i));
            }
            rgb *= ratio;
        }
        return float4(clamp(rgb, 0.0, 1.0) * stored.a, stored.a);
    }

    static float4 texel(device const half4 *pixels, constant PresentUniforms &u, device const float *curve, int2 p) {
        p = clamp(p, int2(0), int2(u.size) - 1);
        return shown(float4(pixels[uint(p.y) * u.size.x + uint(p.x)]), u, curve);
    }

    fragment half4 presentFragment(float4 position [[position]], constant PresentUniforms &u [[buffer(0)]],
                                   device const half4 *pixels [[buffer(1)]], device const float *curve [[buffer(2)]]) {
        float2 corner = floor(position.xy);
        float4 sum = float4(0.0);
        for (uint y = 0; y < u.taps; y++) {
            for (uint x = 0; x < u.taps; x++) {
                // Bilinear at each tap; values are shown (tone mapped) before they are filtered, as a CGImage was.
                float2 s = (corner + (float2(x, y) + 0.5) / float(u.taps)) * u.scale - 0.5;
                float2 f = floor(s);
                int2 i = int2(f);
                float2 t = s - f;
                float4 top = mix(texel(pixels, u, curve, i), texel(pixels, u, curve, i + int2(1, 0)), t.x);
                float4 bottom = mix(texel(pixels, u, curve, i + int2(0, 1)), texel(pixels, u, curve, i + int2(1, 1)), t.x);
                sum += mix(top, bottom, t.y);
            }
        }
        return half4(sum / float(u.taps * u.taps));
    }
    """
}

/// The photography pane's frame: a `CAMetalLayer` that presents `PhotoFrameImage`s on demand. It presents only
/// while it is in a visible, unoccluded window; otherwise it remembers that the latest frame is pending and keeps
/// no drawable or command buffer queued. A newer frame replaces a pending one (latest wins).
final class PhotoFrameLayerView: NSView {
    private let metalLayer = CAMetalLayer()
    private(set) var frameImage: PhotoFrameImage?
    private(set) var hdr = true
    private var pending = false
    private var retry: DispatchWorkItem?
    private var occlusionObserver: NSObjectProtocol?

    #if BALLOONBOX_OFFSCREEN
    /// Diagnostics present in hidden windows and read the drawable back.
    static var presentsInHiddenWindows = false
    /// Called after each present with the frame and the drawable's texture.
    var onPresent: ((PhotoFrameImage, MTLTexture) -> Void)?
    /// Main-thread wall time of the last present waiting for a drawable, and for its command buffer to be scheduled.
    private(set) var lastPresentWaits: (drawable: Double, scheduled: Double) = (0, 0)
    #endif

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        metalLayer.device = PhotoFramePresenter.shared?.device
        metalLayer.pixelFormat = PhotoFramePresenter.pixelFormat
        metalLayer.colorspace = PhotoFramePresenter.colorSpace
        metalLayer.isOpaque = true
        metalLayer.framebufferOnly = true
        // The new frame appears in the same Core Animation transaction as the pane's other changes.
        metalLayer.presentsWithTransaction = true
        metalLayer.maximumDrawableCount = 3
        #if BALLOONBOX_OFFSCREEN
        if Self.presentsInHiddenWindows { metalLayer.framebufferOnly = false }
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    // The SwiftUI view around it handles clicks, taps and accessibility; the frame itself is decorative.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func show(_ frame: PhotoFrameImage, hdr: Bool) {
        guard frame !== frameImage || hdr != self.hdr else { return }
        frameImage = frame
        self.hdr = hdr
        setNeedsPresent()
    }

    private func setNeedsPresent() {
        pending = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        presentIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        setNeedsPresent()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        metalLayer.contentsScale = window?.backingScaleFactor ?? metalLayer.contentsScale
        setNeedsPresent()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if pending { needsLayout = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        retry?.cancel()
        retry = nil
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pending else { return }
                self.needsLayout = true
            }
        }
        metalLayer.contentsScale = window.backingScaleFactor
        setNeedsPresent()
    }

    private var isShowing: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        #if BALLOONBOX_OFFSCREEN
        if Self.presentsInHiddenWindows { return true }
        #endif
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    private func presentIfNeeded() {
        guard pending, let frameImage, isShowing, let presenter = PhotoFramePresenter.shared else { return }
        let size = convertToBacking(bounds).size
        let drawableSize = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard drawableSize.width >= 1, drawableSize.height >= 1 else { return }
        configure(for: frameImage)
        if metalLayer.drawableSize != drawableSize { metalLayer.drawableSize = drawableSize }
        #if BALLOONBOX_OFFSCREEN
        let waitStarted = CACurrentMediaTime()
        #endif
        guard let drawable = metalLayer.nextDrawable(), let commands = presenter.queue.makeCommandBuffer() else {
            scheduleRetry()
            return
        }
        #if BALLOONBOX_OFFSCREEN
        let drawableWait = CACurrentMediaTime() - waitStarted
        #endif
        commands.label = "BalloonBox photo presentation"
        do {
            try presenter.encode(frameImage, hdr: hdr, into: drawable.texture, commands: commands)
        } catch {
            PhotoGPU.log("photo presentation failed: \(error)")
            return
        }
        commands.commit()
        #if BALLOONBOX_OFFSCREEN
        let scheduleStarted = CACurrentMediaTime()
        #endif
        // With `presentsWithTransaction` the drawable goes out with this run-loop turn's commit.
        commands.waitUntilScheduled()
        drawable.present()
        pending = false
        #if BALLOONBOX_OFFSCREEN
        lastPresentWaits = (drawableWait, CACurrentMediaTime() - scheduleStarted)
        onPresent?(frameImage, drawable.texture)
        #endif
    }

    /// No drawable was free (all three still on screen). Try once more shortly, while there is something to show.
    private func scheduleRetry() {
        guard retry == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            if self.pending { self.needsLayout = true }
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8), execute: item)
    }

    /// Tags HDR content with its headroom so the system tone maps it to the display, as for a tagged CGImage.
    private func configure(for frame: PhotoFrameImage) {
        let extended = PhotoFramePresenter.Mode(frameHeadroom: frame.headroom, hdr: hdr) == .linear
        let headroom = extended ? CGFloat(frame.headroom) : 0
        if metalLayer.wantsExtendedDynamicRangeContent != extended { metalLayer.wantsExtendedDynamicRangeContent = extended }
        let range: CALayer.DynamicRange = extended ? .high : .standard
        if metalLayer.preferredDynamicRange != range { metalLayer.preferredDynamicRange = range }
        let toneMap: CALayer.ToneMapMode = extended ? .ifSupported : .automatic
        if metalLayer.toneMapMode != toneMap { metalLayer.toneMapMode = toneMap }
        if metalLayer.contentsHeadroom != headroom { metalLayer.contentsHeadroom = headroom }
    }
    // Leaving the window (`viewDidMoveToWindow` with no window) removes the observer and the retry.
}

/// What the photography pane shows: a rendered frame, presented from its pixels, or a plain image such as the
/// photo itself while a selection is made on it.
enum PhotoPaneContent {
    case frame(PhotoFrameImage, hdrEnabled: Bool)
    case image(CGImage)

    var width: Int {
        switch self {
        case .frame(let frame, _): frame.width
        case .image(let image): image.width
        }
    }

    var height: Int {
        switch self {
        case .frame(let frame, _): frame.height
        case .image(let image): image.height
        }
    }

    /// Distinguishes what is shown, as the CGImage's identity did.
    var identity: AnyObject {
        switch self {
        case .frame(let frame, _): frame
        case .image(let image): image
        }
    }

    func isSame(as other: Self) -> Bool {
        switch (self, other) {
        case (.frame(let a, let hdrA), .frame(let b, let hdrB)): a === b && hdrA == hdrB
        case (.image(let a), .image(let b)): a === b
        default: false
        }
    }

    /// The CGImage the pane drew before BB-D28, for a project preview captured when saving. Made on first use.
    var image: CGImage {
        switch self {
        case .frame(let frame, let hdrEnabled): hdrEnabled ? frame.masterImage : frame.sdrImage
        case .image(let image): image
        }
    }
}

/// The pane's frame as a SwiftUI view. Frames that cannot be presented from a Metal buffer keep the CGImage path.
struct PhotoFrameView: NSViewRepresentable {
    let frame: PhotoFrameImage
    let hdr: Bool

    static func canPresent(_ frame: PhotoFrameImage) -> Bool {
        PhotoFramePresenter.shared?.canPresent(frame) == true
    }

    func makeNSView(context: Context) -> PhotoFrameLayerView { PhotoFrameLayerView(frame: .zero) }

    func updateNSView(_ view: PhotoFrameLayerView, context: Context) {
        view.show(frame, hdr: hdr)
    }
}
