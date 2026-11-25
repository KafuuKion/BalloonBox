import SwiftUI

struct WorkspaceViewport: View {
    let scene: SceneState
    let photography: PhotoBackground

    var body: some View {
        ZStack {
            SceneViewport(state: scene)
                .opacity(photography.showsPreview ? 0 : 1)
                .allowsHitTesting(!photography.showsPreview)
                .accessibilityHidden(photography.showsPreview)
            if photography.showsPreview, photography.photo != nil {
                PhotoPreviewView(scene: scene, photography: photography)
            }
        }
    }
}

private struct PhotoPreviewView: View {
    let scene: SceneState
    let photography: PhotoBackground
    @State private var rendered: CGImage?
    @State private var renderingError: String?
    @State private var referenceMetres: Double?

    var body: some View {
        if let photo = photography.photo {
            VStack(spacing: 0) {
                photoFrame(rendered ?? photo.color)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(photography.filename, systemImage: "photo")
                            .lineLimit(1)
                        Spacer()
                        Text(photography.modeLabel)
                            .foregroundStyle(.secondary)
                        Button("更新预览", systemImage: "arrow.clockwise", action: photography.refresh)
                    }
                    if photography.needsDepthScale {
                        HStack {
                            Text("点选照片上的参考点")
                            TextField("相机深度（米）", value: $referenceMetres, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 126)
                            Button("对齐深度") { photography.alignDepth(referenceMetres: referenceMetres) }
                                .disabled(photography.reference == nil || !(referenceMetres.map { $0.isFinite && $0 > 0 } ?? false))
                        }
                    }
                    if scene.objects.contains(where: { if case .imported = $0.kind { true } else { false } }) {
                        Text("照片预览包含气球、球体和方块。")
                            .foregroundStyle(.secondary)
                    }
                    if let renderingError {
                        Text(renderingError).foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(12)
            }
            .task(id: photography.revision) {
                rendered = nil
                renderingError = nil
                if photography.reference == nil { referenceMetres = nil }
                do {
                    let image = try await photography.render(objects: scene.objects, longestEdge: 960)
                    try Task.checkCancellation()
                    rendered = image
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled { renderingError = error.localizedDescription }
                }
            }
        }
    }

    private func photoFrame(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let ratio = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let width = CGFloat(image.width) * ratio
            let height = CGFloat(image.height) * ratio
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
                if let reference = photography.reference {
                    Circle()
                        .strokeBorder(.white, lineWidth: 2)
                        .frame(width: 12, height: 12)
                        .shadow(radius: 2)
                        .position(x: CGFloat(reference.point.x) * width, y: CGFloat(reference.point.y) * height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { event in
                guard width > 0, height > 0 else { return }
                let point = SIMD2(Float(event.location.x / width), Float(event.location.y / height))
                if photography.selectReference(at: point) { referenceMetres = nil }
            }, including: photography.needsDepthScale ? .all : .none)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .background(.black)
        .accessibilityLabel("固定机位照片预览")
    }
}
