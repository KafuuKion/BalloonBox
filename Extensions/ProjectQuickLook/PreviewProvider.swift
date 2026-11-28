import QuickLookUI
import UniformTypeIdentifiers

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let bytes = try? ProjectAttachmentArchive.readPreview(from: url)
        return Self.reply(for: bytes.flatMap(ProjectPreviewSnapshot.init(encoded:)))
    }

    static func reply(for snapshot: ProjectPreviewSnapshot?) -> QLPreviewReply {
        let preferredSize = snapshot.map { CGSize(width: max($0.width, 240), height: $0.height + 38) }
            ?? CGSize(width: 420, height: 180)
        let reply = QLPreviewReply(dataOfContentType: .html, contentSize: preferredSize) { reply in
            if let snapshot {
                reply.attachments = ["snapshot": QLPreviewReplyAttachment(data: snapshot.png, contentType: .png)]
            }
            return html(for: snapshot)
        }
        reply.title = "BalloonBox 项目快照"
        return reply
    }

    private static func html(for snapshot: ProjectPreviewSnapshot?) -> Data {
        let contents = snapshot.map {
            """
            <figure>
              <img src="cid:snapshot" alt="\($0.source.label)">
              <figcaption>\($0.source.label) · SDR</figcaption>
            </figure>
            """
        } ?? "<p>此项目没有可用的已保存快照。</p>"

        return Data("""
        <!doctype html>
        <html lang="zh-Hans">
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: light dark; font: 13px -apple-system, sans-serif; }
        body { margin: 0; min-height: 100vh; display: grid; place-items: center; }
        figure { display: grid; grid-template-rows: minmax(0, 1fr) auto; justify-items: center;
                 gap: 8px; margin: 0; width: 100%; height: 100vh; }
        img { display: block; width: 100%; height: 100%; object-fit: contain; }
        figcaption { text-align: center; padding: 0 8px 10px; }
        p { margin: 16px; text-align: center; }
        </style>
        <body>\(contents)</body>
        </html>
        """.utf8)
    }
}
