import Foundation
import UniformTypeIdentifiers

public struct ResolvedImageAttachment: Sendable {
    public let contentID: String
    public let data: Data
    public let contentType: UTType
    public let mimeType: String

    public init(contentID: String, data: Data, contentType: UTType, mimeType: String) {
        self.contentID = contentID
        self.data = data
        self.contentType = contentType
        self.mimeType = mimeType
    }
}

public enum ImageEmbedMode: Sendable {
    /// Emits `cid:img-N` and populates `attachments` for `QLPreviewReply.attachments`.
    case cidAttachment
    /// Emits inline `data:<mime>;base64,...` URIs for standalone WKWebView / HTML export.
    case dataURI
}

public final class ImageResolver {
    public let baseDirectory: URL?
    public let config: MarkPeekConfig
    public let embedMode: ImageEmbedMode
    public private(set) var attachments: [ResolvedImageAttachment] = []

    private let maxSingleImageBytes = 15 * 1024 * 1024  // 15 MB per image
    private let maxTotalImageBytes = 40 * 1024 * 1024   // 40 MB total per document
    private var totalLoadedBytes = 0
    private var nextID = 0
    private var cache: [String: String] = [:]

    public init(
        baseDirectory: URL?,
        config: MarkPeekConfig = .default,
        embedMode: ImageEmbedMode = .cidAttachment
    ) {
        self.baseDirectory = baseDirectory
        self.config = config
        self.embedMode = embedMode
    }

    /// Resolves an image source (relative path, ~/path, absolute path, Obsidian attachment, data URI, or URL)
    /// into ready-to-render HTML (`<img>` or a clean fallback card).
    public func renderImageHTML(src rawSrc: String, alt: String, title: String? = nil, widthHint: String? = nil) -> String {
        let trimmed = rawSrc.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return renderPlaceholder(label: alt.isEmpty ? "Empty image" : alt, detail: nil, isRemote: false)
        }

        // Inline data URI already embedded in Markdown
        if trimmed.lowercased().hasPrefix("data:image/") {
            return renderImgTag(src: trimmed, alt: alt, title: title, widthHint: widthHint)
        }

        // Remote image
        if isRemoteURL(trimmed) {
            if config.loadRemoteImages, let resolvedSrc = fetchRemoteImage(urlString: trimmed) {
                return renderImgTag(src: resolvedSrc, alt: alt, title: title, widthHint: widthHint)
            }
            let host = URL(string: trimmed)?.host ?? trimmed
            return renderPlaceholder(
                label: alt.isEmpty ? "Remote image" : alt,
                detail: host,
                isRemote: true
            )
        }

        // Local image
        guard config.loadLocalImages else {
            return renderPlaceholder(label: alt.isEmpty ? URL(fileURLWithPath: trimmed).lastPathComponent : alt, detail: trimmed, isRemote: false)
        }

        if let resolvedSrc = resolveLocalImage(path: trimmed) {
            return renderImgTag(src: resolvedSrc, alt: alt, title: title, widthHint: widthHint)
        }

        let filename = URL(fileURLWithPath: trimmed).lastPathComponent
        return renderPlaceholder(
            label: alt.isEmpty ? filename : alt,
            detail: filename == alt ? nil : filename,
            isRemote: false
        )
    }

    private func isRemoteURL(_ s: String) -> Bool {
        let lower = s.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    private func resolveLocalImage(path rawPath: String) -> String? {
        if let cached = cache[rawPath] {
            return cached
        }
        guard totalLoadedBytes < maxTotalImageBytes else { return nil }

        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        let candidates = candidateURLs(for: decodedPath)

        for candidate in candidates {
            guard let data = readBoundedFile(at: candidate) else { continue }
            let (utType, mime) = detectImageType(for: candidate, data: data)
            guard let mimeType = mime, let contentType = utType else { continue }

            totalLoadedBytes += data.count
            let resolvedSrc = registerAttachment(data: data, contentType: contentType, mimeType: mimeType)
            cache[rawPath] = resolvedSrc
            return resolvedSrc
        }

        return nil
    }

    private func candidateURLs(for path: String) -> [URL] {
        var urls: [URL] = []

        if path.hasPrefix("file://"), let fileURL = URL(string: path) {
            urls.append(fileURL)
            return urls
        }

        if path.hasPrefix("~/") {
            let expanded = realHomeDirectory() + "/" + String(path.dropFirst(2))
            urls.append(URL(fileURLWithPath: expanded))
            return urls
        }

        if path.hasPrefix("/") {
            urls.append(URL(fileURLWithPath: path))
            // Also try resolving root-relative web paths (e.g., `/images/foo.png` in static sites)
            if let base = baseDirectory {
                let relativePart = String(path.dropFirst())
                urls.append(base.appendingPathComponent(relativePart))
                urls.append(base.appendingPathComponent("public").appendingPathComponent(relativePart))
                urls.append(base.appendingPathComponent("static").appendingPathComponent(relativePart))
            }
            return urls
        }

        if let base = baseDirectory {
            urls.append(base.appendingPathComponent(path))
            // Common Obsidian / docs attachment folders for bare filenames like `![[diagram.png]]`
            if !path.contains("/") {
                for folder in ["attachments", "Attachments", "assets", "Assets", "images", "Images", "img", "media"] {
                    urls.append(base.appendingPathComponent(folder).appendingPathComponent(path))
                }
            }
        }

        return urls
    }

    private func readBoundedFile(at url: URL) -> Data? {
        let standardized = url.standardizedFileURL
        guard FileManager.default.isReadableFile(atPath: standardized.path) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: standardized.path),
              let size = attrs[.size] as? Int,
              size > 0,
              size <= maxSingleImageBytes,
              totalLoadedBytes + size <= maxTotalImageBytes else {
            return nil
        }
        return try? Data(contentsOf: standardized, options: .mappedIfSafe)
    }

    private func fetchRemoteImage(urlString: String) -> String? {
        if let cached = cache[urlString] {
            return cached
        }
        guard totalLoadedBytes < maxTotalImageBytes,
              let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        var fetchedData: Data?
        var fetchedMime: String?

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 1.5
        sessionConfig.timeoutIntervalForResource = 2.0
        let session = URLSession(configuration: sessionConfig)

        let task = session.dataTask(with: url) { data, response, _ in
            defer { semaphore.signal() }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data,
                  data.count > 0,
                  data.count <= self.maxSingleImageBytes else {
                return
            }
            fetchedData = data
            fetchedMime = http.mimeType
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 2.0)
        session.invalidateAndCancel()

        guard let data = fetchedData,
              totalLoadedBytes + data.count <= maxTotalImageBytes else {
            return nil
        }

        let (utType, mime) = detectImageType(for: url, data: data, fallbackMime: fetchedMime)
        guard let contentType = utType, let mimeType = mime else { return nil }

        totalLoadedBytes += data.count
        let resolvedSrc = registerAttachment(data: data, contentType: contentType, mimeType: mimeType)
        cache[urlString] = resolvedSrc
        return resolvedSrc
    }

    private func registerAttachment(data: Data, contentType: UTType, mimeType: String) -> String {
        switch embedMode {
        case .cidAttachment:
            let cid = "img-\(nextID)"
            nextID += 1
            attachments.append(
                ResolvedImageAttachment(
                    contentID: cid,
                    data: data,
                    contentType: contentType,
                    mimeType: mimeType
                )
            )
            return "cid:\(cid)"
        case .dataURI:
            let b64 = data.base64EncodedString()
            return "data:\(mimeType);base64,\(b64)"
        }
    }

    private func detectImageType(for url: URL, data: Data, fallbackMime: String? = nil) -> (UTType?, String?) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png": return (.png, "image/png")
        case "jpg", "jpeg": return (.jpeg, "image/jpeg")
        case "gif": return (.gif, "image/gif")
        case "webp": return (.webP, "image/webp")
        case "svg": return (.svg, "image/svg+xml")
        case "heic": return (.heic, "image/heic")
        case "bmp": return (.bmp, "image/bmp")
        case "ico": return (.ico, "image/x-icon")
        case "tiff", "tif": return (.tiff, "image/tiff")
        default: break
        }

        // Magic byte sniffing for extensionless URLs
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return (.png, "image/png")
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return (.jpeg, "image/jpeg")
        }
        if bytes.count >= 6 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 {
            return (.gif, "image/gif")
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
            bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return (.webP, "image/webp")
        }
        if let prefixStr = String(data: data.prefix(256), encoding: .utf8),
           prefixStr.contains("<svg") {
            return (.svg, "image/svg+xml")
        }

        if let fallbackMime, fallbackMime.hasPrefix("image/"),
           let ut = UTType(mimeType: fallbackMime) {
            return (ut, fallbackMime)
        }

        return (nil, nil)
    }

    private func renderImgTag(src: String, alt: String, title: String?, widthHint: String?) -> String {
        var attrs = "src=\"\(escapeAttr(src))\" alt=\"\(escapeAttr(alt))\""
        if let title, !title.isEmpty {
            attrs += " title=\"\(escapeAttr(title))\""
        }
        if let widthHint, let px = Int(widthHint), px > 0, px <= 4000 {
            attrs += " style=\"max-width: min(100%, \(px)px);\""
        }
        return "<img \(attrs)>"
    }

    private func renderPlaceholder(label: String, detail: String?, isRemote: Bool) -> String {
        let icon = isRemote ? "↗" : "◻"
        let safeLabel = escapeHTML(label)
        let detailHTML: String
        if let detail, !detail.isEmpty {
            detailHTML = "<span class=\"mp-img-detail\">\(escapeHTML(detail))</span>"
        } else {
            detailHTML = ""
        }
        return "<span class=\"mp-img-placeholder\"><span class=\"mp-img-icon\">\(icon)</span><span class=\"mp-img-label\">\(safeLabel)</span>\(detailHTML)</span>"
    }

    private func realHomeDirectory() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }
}

public func escapeHTML(_ text: String) -> String {
    var result = ""
    result.reserveCapacity(text.count)
    for ch in text {
        switch ch {
        case "&": result.append("&amp;")
        case "<": result.append("&lt;")
        case ">": result.append("&gt;")
        case "\"": result.append("&quot;")
        case "'": result.append("&#39;")
        default: result.append(ch)
        }
    }
    return result
}

public func escapeAttr(_ text: String) -> String {
    escapeHTML(text)
}
