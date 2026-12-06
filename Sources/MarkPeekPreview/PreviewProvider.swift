import Foundation
import QuickLook
import QuickLookUI
import UniformTypeIdentifiers

@objc(MarkPeekPreviewProvider)
public final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    private let maxFileBytes = 4 * 1024 * 1024 // 4 MB safety cap

    public func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let fileURL = request.fileURL
        let config = MarkPeekConfig.load()
        let rawText = try readMarkdownText(from: fileURL)

        let renderer = MarkdownRenderer(config: config)
        let rendered = renderer.render(
            markdown: rawText,
            fileName: fileURL.lastPathComponent,
            baseDirectory: fileURL.deletingLastPathComponent(),
            embedMode: .cidAttachment
        )

        let htmlData = Data(rendered.html.utf8)
        let reply = QLPreviewReply(
            dataOfContentType: .html,
            contentSize: CGSize(width: 860, height: 1000)
        ) { replyToUpdate in
            replyToUpdate.stringEncoding = .utf8
            replyToUpdate.title = rendered.title ?? fileURL.lastPathComponent
            var attachmentsDict: [String: QLPreviewReplyAttachment] = [:]
            for item in rendered.attachments {
                attachmentsDict[item.contentID] = QLPreviewReplyAttachment(
                    data: item.data,
                    contentType: item.contentType
                )
            }
            if !attachmentsDict.isEmpty {
                replyToUpdate.attachments = attachmentsDict
            }
            return htmlData
        }

        return reply
    }

    private func readMarkdownText(from url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let data = try handle.read(upToCount: maxFileBytes) ?? Data()
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? data.count
        let wasTruncated = fileSize > maxFileBytes

        var text: String
        if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let utf16 = String(data: data, encoding: .utf16) {
            text = utf16
        } else if let latin1 = String(data: data, encoding: .isoLatin1) {
            text = latin1
        } else {
            text = String(decoding: data, as: UTF8.self)
        }

        // Strip UTF-8 BOM if present
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        if wasTruncated {
            let mb = String(format: "%.1f", Double(fileSize) / (1024 * 1024))
            text += "\n\n---\n\n> [!NOTE] Preview Truncated\n> Showing the first 4 MB of this \(mb) MB file to keep Quick Look instant.\n"
        }

        return text
    }
}
