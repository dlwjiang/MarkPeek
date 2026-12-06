import Foundation
import QuickLook
import QuickLookUI
import UniformTypeIdentifiers

@objc(MarkPeekPreviewProvider)
public final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    public func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let fileURL = request.fileURL

        // Perform bounded file read & rendering lazily inside QLPreviewReply's data-creation block
        // per Apple's QLPreviewReply contract so Quick Look owns memory/cancellation lifecycle cleanly.
        return QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: 860, height: 1000)
        ) { replyToUpdate in
            let config = MarkPeekConfig.load()
            let loaded = try DocumentLoader.load(from: fileURL)

            let truncationNotice: String?
            if loaded.wasTruncated {
                let capMB = String(format: "%.0f", Double(loaded.maxBytes) / (1024 * 1024))
                if let total = loaded.originalByteCount {
                    let totalMB = String(format: "%.1f", Double(total) / (1024 * 1024))
                    truncationNotice = "Showing the first \(capMB) MB of this \(totalMB) MB file to keep Quick Look instant."
                } else {
                    truncationNotice = "Showing the first \(capMB) MB of this file to keep Quick Look instant."
                }
            } else {
                truncationNotice = nil
            }

            let renderer = MarkdownRenderer(config: config)
            let rendered = renderer.render(
                markdown: loaded.text,
                fileName: fileURL.lastPathComponent,
                baseDirectory: fileURL.deletingLastPathComponent(),
                embedMode: .cidAttachment,
                inputTruncationNotice: truncationNotice,
                retainBodyHTML: false
            )

            replyToUpdate.stringEncoding = .utf8
            replyToUpdate.title = rendered.title ?? fileURL.lastPathComponent

            if !rendered.attachments.isEmpty {
                var attachmentsDict: [String: QLPreviewReplyAttachment] = [:]
                attachmentsDict.reserveCapacity(rendered.attachments.count)
                for item in rendered.attachments {
                    attachmentsDict[item.contentID] = QLPreviewReplyAttachment(
                        data: item.data,
                        contentType: item.contentType
                    )
                }
                replyToUpdate.attachments = attachmentsDict
            }

            return Data(rendered.html.utf8)
        }
    }
}
