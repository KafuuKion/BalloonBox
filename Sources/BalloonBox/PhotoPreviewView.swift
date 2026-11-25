import SwiftUI

struct WorkspaceViewport: View {
    let scene: SceneState
    let photography: PhotoBackground
    let vrm: VRMPhotoStage

    var body: some View {
        ZStack {
            SceneViewport(state: scene)
                .opacity(photography.showsPreview ? 0 : 1)
                .allowsHitTesting(!photography.showsPreview)
                .accessibilityHidden(photography.showsPreview)
            if photography.showsPreview {
                PhotoPreviewView(scene: scene, photography: photography, vrm: vrm)
            }
        }
    }
}

private struct PhotoPreviewView: View {
    private struct Revision: Equatable {
        let background: UUID
        let avatar: UUID
    }

    let scene: SceneState
    let photography: PhotoBackground
    let vrm: VRMPhotoStage
    @State private var rendered: PhotoBackground.Frame?
    @State private var renderedBackground: UUID?
    @State private var renderingError: String?
    @State private var referenceMetres: Double?
    @State private var rendering = false
    @State private var showsVRMControls = false

    var body: some View {
        if let photo = photography.previewPhoto {
            let revision = Revision(background: photography.revision, avatar: vrm.revision)
            VStack(spacing: 0) {
                photoFrame(rendered?.image ?? photo.color)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(photography.filename.isEmpty ? "固定机位" : photography.filename, systemImage: "photo")
                            .lineLimit(1)
                        Spacer()
                        Text(photography.modeLabel)
                            .foregroundStyle(.secondary)
                        if let subject = vrm.subject {
                            Button("人物设置", systemImage: "person.crop.square") { showsVRMControls.toggle() }
                                .popover(isPresented: $showsVRMControls) {
                                    VRMPhotoControls(stage: vrm, subject: subject).id(subject.id)
                                }
                        }
                        Button(photography.isPhotorealistic ? "重新渲染" : "更新预览",
                               systemImage: "arrow.clockwise", action: photography.refresh)
                    }
                    if photography.isPhotorealistic && rendering {
                        ProgressView("正在渲染静帧…")
                            .controlSize(.small)
                    }
                    if photography.isPhotorealistic && scene.objects.contains(where: { photography.membraneIDs.contains($0.id) }) {
                        Text("透明膜测试材质")
                            .foregroundStyle(.secondary)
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
                    if let models = rendered?.incompleteModels, !models.isEmpty {
                        Text("\(models.joined(separator: "、"))的部分几何无法预览。")
                            .foregroundStyle(.secondary)
                    }
                    if let renderingError {
                        Text(renderingError).foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(12)
            }
            .task(id: revision) {
                if renderedBackground != revision.background { rendered = nil }
                renderingError = nil
                rendering = true
                defer { if !Task.isCancelled { rendering = false } }
                if photography.reference == nil { referenceMetres = nil }
                do {
                    let frame = try await photography.render(objects: scene.objects,
                        longestEdge: photography.isPhotorealistic ? nil : 960, mode: photography.renderMode, vrm: vrm.subject)
                    try Task.checkCancellation()
                    rendered = frame
                    renderedBackground = revision.background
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
