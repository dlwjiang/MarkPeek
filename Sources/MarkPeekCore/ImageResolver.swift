import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ResolvedImageAttachment: Sendable {
    public let contentID: String
    public let data: Data
    public let contentType: UTType
    public let mimeType: String
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(
        contentID: String,
        data: Data,
        contentType: UTType,
        mimeType: String,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0
    ) {
        self.contentID = contentID
        self.data = data
        self.contentType = contentType
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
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

    // Strict Quick Look jetsam / OOM budgets
    private let maxCompressedInputBytes = 25 * 1024 * 1024   // 25 MiB compressed read cap
    private let maxRemoteDownloadBytes = 8 * 1024 * 1024     // 8 MiB remote download cap
    private let maxSVGBytes = 512 * 1024                     // 512 KiB SVG cap
    private let maxInlineDataURIBytes = 256 * 1024           // 256 KiB inline data: URI cap
    private let maxTotalAttachmentBytes = 12 * 1024 * 1024   // 12 MiB total attached bytes
    private let maxTotalDecodedPixels = 24_000_000           // ~96 MiB worst-case decoded RGBA across doc
    private let maxSourceDimension = 20_000                  // Reject pixel-bomb dimensions before decode
    private let maxAttachments = 24
    private let targetMaxPixelSize = 1600                    // 2x Retina for ~780px reading column

    private var totalAttachmentBytes = 0
    private var totalDecodedPixels = 0
    private var nextID = 0
    private var cache: [String: String] = [:]
    private var failedCache: Set<String> = []
    private let remoteDeadline: CFAbsoluteTime

    public init(
        baseDirectory: URL?,
        config: MarkPeekConfig = .default,
        embedMode: ImageEmbedMode = .cidAttachment,
        remoteTimeoutBudgetSeconds: Double = 1.8
    ) {
        self.baseDirectory = baseDirectory
        self.config = config
        self.embedMode = embedMode
        self.remoteDeadline = CFAbsoluteTimeGetCurrent() + remoteTimeoutBudgetSeconds
    }

    public func renderImageHTML(src rawSrc: String, alt: String, title: String? = nil, widthHint: String? = nil) -> String {
        let trimmed = rawSrc.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return renderPlaceholder(label: alt.isEmpty ? "Empty image" : alt, detail: nil, isRemote: false)
        }

        // Inline data:image/ URI — enforce strict size & safety budgets so it cannot bypass OOM caps
        if trimmed.lowercased().hasPrefix("data:image/") {
            if let safeInline = sanitizeAndBudgetDataURI(trimmed) {
                return renderImgTag(src: safeInline, alt: alt, title: title, widthHint: widthHint)
            }
            return renderPlaceholder(
                label: alt.isEmpty ? "Inline image omitted" : alt,
                detail: "too large or unsupported",
                isRemote: false
            )
        }

        // Remote image (HTTPS only)
        if isRemoteURL(trimmed) {
            let host = URL(string: trimmed)?.host ?? trimmed
            if config.loadRemoteImages, trimmed.lowercased().hasPrefix("https://") {
                if let resolvedSrc = fetchRemoteImage(urlString: trimmed) {
                    return renderImgTag(src: resolvedSrc, alt: alt, title: title, widthHint: widthHint)
                }
            }
            return renderPlaceholder(
                label: alt.isEmpty ? "Remote image" : alt,
                detail: host,
                isRemote: true
            )
        }

        // Local image
        guard config.loadLocalImages else {
            let filename = URL(fileURLWithPath: trimmed).lastPathComponent
            return renderPlaceholder(label: alt.isEmpty ? filename : alt, detail: filename == alt ? nil : filename, isRemote: false)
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

    private func sanitizeAndBudgetDataURI(_ uri: String) -> String? {
        guard uri.utf8.count <= maxInlineDataURIBytes,
              totalAttachmentBytes + uri.utf8.count <= maxTotalAttachmentBytes,
              attachments.count < maxAttachments else {
            return nil
        }
        let lower = uri.lowercased()
        // Disallow inline SVG data URIs (can contain script) unless sanitized; allow common raster types
        guard lower.hasPrefix("data:image/png;base64,") ||
              lower.hasPrefix("data:image/jpeg;base64,") ||
              lower.hasPrefix("data:image/jpg;base64,") ||
              lower.hasPrefix("data:image/gif;base64,") ||
              lower.hasPrefix("data:image/webp;base64,") else {
            return nil
        }
        totalAttachmentBytes += uri.utf8.count
        return uri
    }

    private func resolveLocalImage(path rawPath: String) -> String? {
        if let cached = cache[rawPath] { return cached }
        if failedCache.contains(rawPath) { return nil }
        guard attachments.count < maxAttachments,
              totalAttachmentBytes < maxTotalAttachmentBytes,
              totalDecodedPixels < maxTotalDecodedPixels else {
            failedCache.insert(rawPath)
            return nil
        }

        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        let candidates = candidateURLs(for: decodedPath)

        for candidate in candidates {
            guard let rawData = readBoundedRegularFile(at: candidate, maxBytes: maxCompressedInputBytes) else {
                continue
            }
            if let prepared = prepareImagePayload(rawData: rawData, hintURL: candidate, fallbackMime: nil) {
                let resolvedSrc = registerAttachment(prepared)
                cache[rawPath] = resolvedSrc
                return resolvedSrc
            }
        }

        failedCache.insert(rawPath)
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
            if !path.contains("/") {
                for folder in ["attachments", "Attachments", "assets", "Assets", "images", "Images", "img", "media"] {
                    urls.append(base.appendingPathComponent(folder).appendingPathComponent(path))
                }
            }
        }

        return urls
    }

    /// Opens the file descriptor first, verifies `S_ISREG` via `fstat` (eliminating TOCTOU/FIFO hangs),
    /// and reads at most `maxBytes + 1` bytes directly from the open handle.
    private func readBoundedRegularFile(at url: URL, maxBytes: Int) -> Data? {
        let standardized = url.standardizedFileURL
        guard let handle = try? FileHandle(forReadingFrom: standardized) else { return nil }
        defer { try? handle.close() }

        var st = stat()
        guard fstat(handle.fileDescriptor, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size > 0,
              st.st_size <= Int64(maxBytes) else {
            return nil
        }

        guard let data = try? handle.read(upToCount: maxBytes + 1),
              !data.isEmpty,
              data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private func fetchRemoteImage(urlString: String) -> String? {
        if let cached = cache[urlString] { return cached }
        if failedCache.contains(urlString) { return nil }
        guard attachments.count < maxAttachments,
              totalAttachmentBytes < maxTotalAttachmentBytes,
              totalDecodedPixels < maxTotalDecodedPixels,
              let url = URL(string: urlString),
              url.scheme?.lowercased() == "https" else {
            failedCache.insert(urlString)
            return nil
        }

        let remaining = remoteDeadline - CFAbsoluteTimeGetCurrent()
        guard remaining > 0.1 else {
            failedCache.insert(urlString)
            return nil
        }

        let fetcher = BoundedHTTPSFetcher(maxBytes: maxRemoteDownloadBytes)
        guard let result = fetcher.fetch(url: url, timeout: min(remaining, 1.5)),
              let prepared = prepareImagePayload(rawData: result.data, hintURL: url, fallbackMime: result.mimeType) else {
            failedCache.insert(urlString)
            return nil
        }

        let resolvedSrc = registerAttachment(prepared)
        cache[urlString] = resolvedSrc
        return resolvedSrc
    }

    private struct PreparedImage {
        let data: Data
        let contentType: UTType
        let mimeType: String
        let pixelWidth: Int
        let pixelHeight: Int
    }

    /// Validates format & pixel dimensions and downsamples oversized raster images via Apple ImageIO
    /// (`CGImageSourceCreateThumbnailAtIndex`) BEFORE Quick Look decodes them into memory.
    private func prepareImagePayload(rawData: Data, hintURL: URL, fallbackMime: String?) -> PreparedImage? {
        // SVG path: strict size cap + script check (no raster decode)
        if isSVG(url: hintURL, data: rawData, fallbackMime: fallbackMime) {
            guard rawData.count <= maxSVGBytes,
                  totalAttachmentBytes + rawData.count <= maxTotalAttachmentBytes,
                  let svgText = String(data: rawData, encoding: .utf8) else {
                return nil
            }
            let lower = svgText.lowercased()
            if lower.contains("<script") || lower.contains("javascript:") {
                return nil
            }
            // Reserve a modest logical pixel cost for SVG
            let svgPixels = 800 * 600
            guard totalDecodedPixels + svgPixels <= maxTotalDecodedPixels else { return nil }
            return PreparedImage(data: rawData, contentType: .svg, mimeType: "image/svg+xml", pixelWidth: 800, pixelHeight: 600)
        }

        // Raster image path via ImageIO
        guard let source = CGImageSourceCreateWithData(rawData as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            return nil
        }

        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              width <= maxSourceDimension,
              height <= maxSourceDimension else {
            return nil
        }

        let maxDim = max(width, height)
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let frameCount = CGImageSourceGetCount(source)
        let sourceUTI = (CGImageSourceGetType(source) as String?) ?? ""
        let isAnimatedGIF = (sourceUTI == UTType.gif.identifier && frameCount > 1)

        // Small, correctly-oriented raster image that already fits within preview width & budgets: keep original bytes!
        let needsDownsample = maxDim > targetMaxPixelSize || orientation != 1 || rawData.count > 2 * 1024 * 1024 || isAnimatedGIF
        if !needsDownsample {
            let pixels = width * height
            guard totalDecodedPixels + pixels <= maxTotalDecodedPixels,
                  totalAttachmentBytes + rawData.count <= maxTotalAttachmentBytes,
                  let (utType, mime) = utTypeAndMime(fromSourceUTI: sourceUTI, fallbackURL: hintURL) else {
                return nil
            }
            return PreparedImage(data: rawData, contentType: utType, mimeType: mime, pixelWidth: width, pixelHeight: height)
        }

        // Downsample directly from compressed stream (ImageIO avoids allocating full-size bitmap)
        let targetMax = min(maxDim, targetMaxPixelSize)
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMax,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceShouldCache: false,
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }

        let outW = cgImage.width
        let outH = cgImage.height
        let outPixels = outW * outH
        guard outW > 0, outH > 0,
              totalDecodedPixels + outPixels <= maxTotalDecodedPixels else {
            return nil
        }

        let hasAlpha = imageHasAlpha(cgImage.alphaInfo)
        let destType: UTType = hasAlpha ? .png : .jpeg
        let destMime = hasAlpha ? "image/png" : "image/jpeg"

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, destType.identifier as CFString, 1, nil) else {
            return nil
        }
        var destProps: [CFString: Any] = [:]
        if !hasAlpha {
            destProps[kCGImageDestinationLossyCompressionQuality] = 0.84
        }
        CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }

        let finalData = outData as Data
        guard !finalData.isEmpty,
              totalAttachmentBytes + finalData.count <= maxTotalAttachmentBytes else {
            return nil
        }

        return PreparedImage(
            data: finalData,
            contentType: destType,
            mimeType: destMime,
            pixelWidth: outW,
            pixelHeight: outH
        )
    }

    private func imageHasAlpha(_ info: CGImageAlphaInfo) -> Bool {
        switch info {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }

    private func isSVG(url: URL, data: Data, fallbackMime: String?) -> Bool {
        if url.pathExtension.lowercased() == "svg" { return true }
        if fallbackMime?.lowercased() == "image/svg+xml" { return true }
        if let prefix = String(data: data.prefix(256), encoding: .utf8),
           prefix.contains("<svg") {
            return true
        }
        return false
    }

    private func utTypeAndMime(fromSourceUTI uti: String, fallbackURL: URL) -> (UTType, String)? {
        if let ut = UTType(uti), let mime = ut.preferredMIMEType {
            return (ut, mime)
        }
        switch fallbackURL.pathExtension.lowercased() {
        case "png": return (.png, "image/png")
        case "jpg", "jpeg": return (.jpeg, "image/jpeg")
        case "gif": return (.gif, "image/gif")
        case "webp": return (.webP, "image/webp")
        case "heic": return (.heic, "image/heic")
        case "bmp": return (.bmp, "image/bmp")
        case "tiff", "tif": return (.tiff, "image/tiff")
        default: return nil
        }
    }

    private func registerAttachment(_ prepared: PreparedImage) -> String {
        totalAttachmentBytes += prepared.data.count
        totalDecodedPixels += prepared.pixelWidth * prepared.pixelHeight

        switch embedMode {
        case .cidAttachment:
            let cid = "img-\(nextID)"
            nextID += 1
            attachments.append(
                ResolvedImageAttachment(
                    contentID: cid,
                    data: prepared.data,
                    contentType: prepared.contentType,
                    mimeType: prepared.mimeType,
                    pixelWidth: prepared.pixelWidth,
                    pixelHeight: prepared.pixelHeight
                )
            )
            return "cid:\(cid)"
        case .dataURI:
            let b64 = prepared.data.base64EncodedString()
            return "data:\(prepared.mimeType);base64,\(b64)"
        }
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

/// Thread-safe, byte-bounded HTTPS-only image fetcher (blocks HTTP redirects & oversized streams).
private final class BoundedHTTPSFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Result {
        let data: Data
        let mimeType: String?
    }

    private let maxBytes: Int
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var mimeType: String?
    private var succeeded = false
    private var finished = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func fetch(url: URL, timeout: TimeInterval) -> Result? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil

        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: url)
        task.resume()

        let waitResult = semaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            task.cancel()
        }
        session.invalidateAndCancel()

        lock.lock()
        defer { lock.unlock() }
        guard succeeded, !buffer.isEmpty else { return nil }
        return Result(data: buffer, mimeType: mimeType)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Enforce HTTPS across redirects
        if request.url?.scheme?.lowercased() == "https" {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              response.expectedContentLength <= Int64(maxBytes) else {
            completionHandler(.cancel)
            return
        }
        lock.lock()
        mimeType = http.mimeType
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if buffer.count + data.count > maxBytes {
            buffer.removeAll(keepingCapacity: false)
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if !finished {
            finished = true
            succeeded = (error == nil && !buffer.isEmpty)
            semaphore.signal()
        }
        lock.unlock()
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
