import Foundation

public struct DocumentStats: Sendable {
    public let wordCount: Int
    public let lineCount: Int
    public let readingMinutes: Int

    public init(wordCount: Int, lineCount: Int, readingMinutes: Int) {
        self.wordCount = wordCount
        self.lineCount = lineCount
        self.readingMinutes = readingMinutes
    }
}

public struct FrontmatterEntry: Sendable, Equatable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct RenderedMarkdown: Sendable {
    public let html: String
    public let bodyHTML: String
    public let title: String?
    public let frontmatter: [FrontmatterEntry]
    public let stats: DocumentStats?
    public let attachments: [ResolvedImageAttachment]
    public let wasOutputTruncated: Bool
}

public final class MarkdownRenderer {
    public let config: MarkPeekConfig

    public static let defaultMaxOutputBytes = 4 * 1024 * 1024 // 4 MiB HTML cap

    public init(config: MarkPeekConfig = .default) {
        self.config = config
    }

    public func render(
        markdown rawInput: String,
        fileName: String? = nil,
        baseDirectory: URL? = nil,
        embedMode: ImageEmbedMode = .cidAttachment,
        inputTruncationNotice: String? = nil,
        maxOutputBytes: Int = defaultMaxOutputBytes,
        retainBodyHTML: Bool = true
    ) -> RenderedMarkdown {
        let normalized: String
        if rawInput.contains("\r") {
            normalized = rawInput
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        } else {
            normalized = rawInput
        }

        let resolver = ImageResolver(baseDirectory: baseDirectory, config: config, embedMode: embedMode)
        let (frontmatter, bodyStartIndex) = parseFrontmatterPrefix(normalized)
        let contentSlice = normalized[bodyStartIndex...]

        let stats: DocumentStats? = config.showDocumentStats ? computeStats(contentSlice) : nil
        let (cleanedLines, linkRefs, footnotes) = extractDefinitions(from: contentSlice)

        let parser = BlockParser(
            lines: cleanedLines,
            linkRefs: linkRefs,
            imageResolver: resolver,
            maxOutputBytes: maxOutputBytes
        )
        var bodyHTML = parser.parseDocument()

        if !footnotes.isEmpty && !parser.outputBudgetExhausted {
            let fnHTML = renderFootnotesSection(footnotes, linkRefs: linkRefs, imageResolver: resolver)
            if bodyHTML.utf8.count + fnHTML.utf8.count <= maxOutputBytes {
                bodyHTML += fnHTML
            } else {
                parser.outputBudgetExhausted = true
            }
        }

        let detectedTitle = frontmatter.first(where: { $0.key.lowercased() == "title" })?.value
            ?? parser.firstHeadingTitle
            ?? fileName

        var notices: [String] = []
        if let inputTruncationNotice, !inputTruncationNotice.isEmpty {
            notices.append(inputTruncationNotice)
        }
        if parser.outputBudgetExhausted {
            notices.append("Preview output reached the safety size limit and was truncated to keep Quick Look fast and responsive.")
        }
        let combinedNotice = notices.isEmpty ? nil : notices.joined(separator: " ")

        let fullHTML = HTMLTheme.wrapDocument(
            bodyHTML: bodyHTML,
            title: detectedTitle ?? fileName ?? "Markdown",
            fileName: fileName,
            frontmatter: config.showFrontmatter ? frontmatter : [],
            stats: stats,
            truncationNotice: combinedNotice,
            config: config
        )

        return RenderedMarkdown(
            html: fullHTML,
            bodyHTML: retainBodyHTML ? bodyHTML : "",
            title: detectedTitle,
            frontmatter: frontmatter,
            stats: stats,
            attachments: resolver.attachments,
            wasOutputTruncated: parser.outputBudgetExhausted
        )
    }

    private func computeStats(_ text: Substring) -> DocumentStats {
        var lines = 1
        var words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                lines += 1
                inWord = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord {
                    words += 1
                    inWord = true
                }
            } else {
                inWord = false
            }
        }
        let minutes = max(1, Int(ceil(Double(words) / 220.0)))
        return DocumentStats(wordCount: words, lineCount: lines, readingMinutes: minutes)
    }

    /// Inspects only the first <=120 lines without splitting the whole document.
    private func parseFrontmatterPrefix(_ text: String) -> ([FrontmatterEntry], String.Index) {
        guard text.hasPrefix("---") || text.hasPrefix("+++") else {
            return ([], text.startIndex)
        }

        let delimiter = String(text.prefix(3))
        let isTOML = delimiter == "+++"

        // Collect at most 120 lines from the start of the string
        var lines: [(String, String.Index)] = [] // (line, indexAfterLineNewline)
        var cursor = text.startIndex
        while cursor < text.endIndex && lines.count < 120 {
            if let nl = text[cursor...].firstIndex(of: "\n") {
                let nextIdx = text.index(after: nl)
                lines.append((String(text[cursor..<nl]), nextIdx))
                cursor = nextIdx
            } else {
                lines.append((String(text[cursor...]), text.endIndex))
                cursor = text.endIndex
            }
        }

        guard let firstLine = lines.first?.0.trimmingCharacters(in: .whitespaces),
              firstLine == delimiter else {
            return ([], text.startIndex)
        }

        var closingIndex: Int?
        for idx in 1..<lines.count {
            let trimmed = lines[idx].0.trimmingCharacters(in: .whitespaces)
            if trimmed == delimiter || (!isTOML && trimmed == "...") {
                closingIndex = idx
                break
            }
        }

        guard let closing = closingIndex, closing > 1 else {
            return ([], text.startIndex)
        }

        let fmLines = lines[1..<closing].map(\.0)
        var entries: [FrontmatterEntry] = []
        var i = 0
        while i < fmLines.count {
            let rawLine = fmLines[i]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                i += 1
                continue
            }

            let separator: Character = isTOML ? "=" : ":"
            if let sepIdx = rawLine.firstIndex(of: separator) {
                let key = rawLine[..<sepIdx].trimmingCharacters(in: .whitespaces)
                var val = rawLine[rawLine.index(after: sepIdx)...].trimmingCharacters(in: .whitespaces)
                val = stripQuotesIteratively(val)

                if val.isEmpty && !isTOML {
                    var items: [String] = []
                    var j = i + 1
                    while j < fmLines.count {
                        let sub = fmLines[j].trimmingCharacters(in: .whitespaces)
                        if sub.hasPrefix("- ") {
                            items.append(stripQuotesIteratively(String(sub.dropFirst(2)).trimmingCharacters(in: .whitespaces)))
                            j += 1
                        } else if sub.isEmpty {
                            j += 1
                        } else {
                            break
                        }
                    }
                    if !items.isEmpty {
                        val = items.joined(separator: ", ")
                        i = j - 1
                    }
                }

                if !key.isEmpty && !val.isEmpty {
                    entries.append(FrontmatterEntry(key: key, value: val))
                }
            }
            i += 1
        }

        guard !entries.isEmpty else {
            return ([], text.startIndex)
        }

        return (entries, lines[closing].1)
    }

    /// Iterative quote/bracket stripper (never recurses on adversarial `[[[[...]]]]`).
    private func stripQuotesIteratively(_ raw: String) -> String {
        let s = raw
        if s.count >= 2 && ((s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'"))) {
            return String(s.dropFirst().dropLast())
        }
        if s.count >= 2 && s.hasPrefix("[") && s.hasSuffix("]") {
            let inner = String(s.dropFirst().dropLast())
            return inner.split(separator: ",")
                .map { item -> String in
                    let t = item.trimmingCharacters(in: .whitespaces)
                    if t.count >= 2 && ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
                        return String(t.dropFirst().dropLast())
                    }
                    return t
                }
                .joined(separator: ", ")
        }
        return s
    }

    private func extractDefinitions(from text: Substring) -> ([Substring], [String: (url: String, title: String?)], [(id: String, text: String)]) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var outLines: [Substring] = []
        outLines.reserveCapacity(lines.count)
        var linkRefs: [String: (url: String, title: String?)] = [:]
        var footnotes: [(id: String, text: String)] = []
        var inFence = false
        var fenceChar: Character = "`"
        var fenceLen = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = detectFenceOpen(trimmed) {
                if !inFence {
                    inFence = true
                    fenceChar = fence.char
                    fenceLen = fence.length
                } else if fence.char == fenceChar && fence.length >= fenceLen && fence.info.isEmpty {
                    inFence = false
                }
                outLines.append(line)
                continue
            }

            if !inFence && !line.hasPrefix("    ") && !line.hasPrefix("\t") {
                if trimmed.hasPrefix("[^"),
                   let closeRange = trimmed.range(of: "]:") {
                    let id = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<closeRange.lowerBound])
                    let body = String(trimmed[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !id.isEmpty && !id.contains(" ") && footnotes.count < 500 {
                        footnotes.append((id: id, text: body))
                        continue
                    }
                }

                if trimmed.hasPrefix("["),
                   !trimmed.hasPrefix("[^"),
                   let closeRange = trimmed.range(of: "]: ") {
                    let label = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeRange.lowerBound]).lowercased()
                    let rest = String(trimmed[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !label.isEmpty && !label.contains("]") && !rest.isEmpty && linkRefs.count < 2000 {
                        let (url, title) = splitURLAndTitle(rest)
                        if !url.isEmpty {
                            linkRefs[label] = (url: url, title: title)
                            continue
                        }
                    }
                }
            }

            outLines.append(line)
        }

        return (outLines, linkRefs, footnotes)
    }

    private func renderFootnotesSection(
        _ footnotes: [(id: String, text: String)],
        linkRefs: [String: (url: String, title: String?)],
        imageResolver: ImageResolver
    ) -> String {
        let inline = InlineParser(linkRefs: linkRefs, imageResolver: imageResolver)
        var html = "<section class=\"mp-footnotes\"><hr><ol>"
        for fn in footnotes {
            let safeID = escapeAttr(fn.id)
            html += "<li id=\"fn-\(safeID)\"><span class=\"mp-fn-label\">\(escapeHTML(fn.id))</span> \(inline.parse(fn.text))</li>"
        }
        html += "</ol></section>"
        return html
    }
}

// MARK: - Block Parser

private final class BlockParser {
    let lines: [Substring]
    let linkRefs: [String: (url: String, title: String?)]
    let imageResolver: ImageResolver
    let inline: InlineParser
    let maxOutputBytes: Int

    private let maxBlockDepth = 16
    private let maxTableColumns = 64
    private let maxTableCells = 4_000
    private let maxHighlightBlockBytes = 128 * 1024
    private let maxHighlightTotalBytes = 512 * 1024

    var firstHeadingTitle: String?
    var outputBudgetExhausted = false

    private var emittedBytes = 0
    private var highlightedBytes = 0
    private var usedSlugs: [String: Int] = [:]

    init(
        lines: [Substring],
        linkRefs: [String: (url: String, title: String?)],
        imageResolver: ImageResolver,
        maxOutputBytes: Int
    ) {
        self.lines = lines
        self.linkRefs = linkRefs
        self.imageResolver = imageResolver
        self.inline = InlineParser(linkRefs: linkRefs, imageResolver: imageResolver)
        self.maxOutputBytes = maxOutputBytes
    }

    func parseDocument() -> String {
        parseBlocks(lines, depth: 0)
    }

    private func appendChecked(_ chunk: String, to target: inout String) -> Bool {
        let bytes = chunk.utf8.count
        if emittedBytes + bytes > maxOutputBytes {
            outputBudgetExhausted = true
            return false
        }
        emittedBytes += bytes
        target += chunk
        return true
    }

    private func parseBlocks(_ inputLines: [Substring], depth: Int) -> String {
        if outputBudgetExhausted { return "" }

        // Prevent stack overflow on deeply nested blockquotes / lists
        if depth >= maxBlockDepth {
            let literal = inputLines.joined(separator: "\n")
            var out = ""
            _ = appendChecked("<pre><code>\(escapeHTML(literal))</code></pre>\n", to: &out)
            return out
        }

        var html = ""
        var i = 0
        let count = inputLines.count

        while i < count && !outputBudgetExhausted {
            let line = inputLines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if let fence = detectFenceOpen(trimmed) {
                var codeLines: [Substring] = []
                i += 1
                while i < count {
                    let closeTrimmed = inputLines[i].trimmingCharacters(in: .whitespaces)
                    if isFenceClose(closeTrimmed, char: fence.char, minLength: fence.length) {
                        i += 1
                        break
                    }
                    codeLines.append(inputLines[i])
                    i += 1
                }
                let rawCode = codeLines.joined(separator: "\n")
                let lang = fence.info.split(separator: " ").first.map(String.init) ?? ""
                let highlighted: String
                if rawCode.utf8.count <= maxHighlightBlockBytes &&
                    highlightedBytes + rawCode.utf8.count <= maxHighlightTotalBytes {
                    highlightedBytes += rawCode.utf8.count
                    highlighted = SyntaxHighlighter.highlight(code: rawCode, language: lang)
                } else {
                    highlighted = escapeHTML(rawCode)
                }
                let langBadge = lang.isEmpty ? "" : "<div class=\"mp-code-lang\">\(escapeHTML(lang))</div>"
                if !appendChecked("<div class=\"mp-code-block\">\(langBadge)<pre><code>\(highlighted)</code></pre></div>\n", to: &html) {
                    break
                }
                continue
            }

            // ATX Heading
            if let heading = parseATXHeading(trimmed) {
                if firstHeadingTitle == nil && heading.level <= 2 {
                    firstHeadingTitle = heading.text
                }
                let slug = uniqueSlug(for: heading.text)
                if !appendChecked("<h\(heading.level) id=\"\(escapeAttr(slug))\">\(inline.parse(heading.text))</h\(heading.level)>\n", to: &html) {
                    break
                }
                i += 1
                continue
            }

            // Horizontal Rule
            if isHorizontalRule(trimmed) {
                if !appendChecked("<hr>\n", to: &html) { break }
                i += 1
                continue
            }

            // Blockquote / GitHub Alert / Obsidian Callout
            if trimmed.hasPrefix(">") {
                var quoteLines: [Substring] = []
                while i < count {
                    let qTrim = inputLines[i].trimmingCharacters(in: .whitespaces)
                    if qTrim.hasPrefix(">") {
                        var stripped = qTrim.dropFirst()
                        if stripped.hasPrefix(" ") { stripped = stripped.dropFirst() }
                        quoteLines.append(stripped)
                        i += 1
                    } else if !qTrim.isEmpty && !isBlockStarter(qTrim) && !quoteLines.isEmpty && !quoteLines.last!.isEmpty {
                        quoteLines.append(inputLines[i])
                        i += 1
                    } else {
                        break
                    }
                }
                let blockHTML = renderBlockquoteOrCallout(quoteLines, depth: depth + 1)
                html += blockHTML
                continue
            }

            // GFM Table — require matching header & delimiter column widths and cap columns/cells
            if i + 1 < count,
               line.contains("|"),
               let alignments = parseTableDelimiterRow(inputLines[i + 1]),
               alignments.count <= maxTableColumns {
                let headerCells = splitTableRow(line)
                if headerCells.count == alignments.count && !headerCells.isEmpty {
                    var bodyRows: [[String]] = []
                    i += 2
                    let maxRowsForCap = max(1, maxTableCells / max(1, alignments.count))
                    var tableTruncated = false
                    while i < count {
                        let rowTrim = inputLines[i].trimmingCharacters(in: .whitespaces)
                        if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                        if bodyRows.count < maxRowsForCap {
                            bodyRows.append(splitTableRow(inputLines[i]))
                        } else {
                            tableTruncated = true
                        }
                        i += 1
                    }
                    let tableHTML = renderTable(headers: headerCells, alignments: alignments, rows: bodyRows, truncated: tableTruncated)
                    if !appendChecked(tableHTML, to: &html) { break }
                    continue
                }
            }

            // Lists (unordered & ordered)
            if parseListItem(line) != nil {
                let (listHTML, nextIndex) = parseList(inputLines, startIndex: i, depth: depth)
                html += listHTML
                i = nextIndex
                continue
            }

            // Safe standalone HTML `<details>` / `<summary>` / `<img>`
            if let standaloneHTML = tryRenderStandaloneHTML(trimmed) {
                if !appendChecked(standaloneHTML + "\n", to: &html) { break }
                i += 1
                continue
            }

            // Paragraph (also checks Setext heading underline on next line)
            var paraLines: [Substring] = [line]
            i += 1
            var setextLevel: Int?
            while i < count {
                let nextLine = inputLines[i]
                let nextTrim = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty { break }

                if paraLines.count == 1, let sLevel = detectSetextUnderline(nextTrim) {
                    setextLevel = sLevel
                    i += 1
                    break
                }

                if isBlockStarter(nextTrim) || parseListItem(nextLine) != nil {
                    break
                }
                if i + 1 < count && nextLine.contains("|") && parseTableDelimiterRow(inputLines[i + 1]) != nil {
                    break
                }

                paraLines.append(nextLine)
                i += 1
            }

            if let level = setextLevel {
                let text = paraLines[0].trimmingCharacters(in: .whitespaces)
                if firstHeadingTitle == nil { firstHeadingTitle = text }
                let slug = uniqueSlug(for: text)
                if !appendChecked("<h\(level) id=\"\(escapeAttr(slug))\">\(inline.parse(text))</h\(level)>\n", to: &html) {
                    break
                }
            } else {
                let joined = joinParagraphLines(paraLines)
                if !appendChecked("<p>\(inline.parse(joined))</p>\n", to: &html) {
                    break
                }
            }
        }

        return html
    }

    private func renderBlockquoteOrCallout(_ quoteLines: [Substring], depth: Int) -> String {
        if let first = quoteLines.first, let callout = parseCalloutHeader(String(first)) {
            let bodyLines = Array(quoteLines.dropFirst())
            let innerHTML = parseBlocks(bodyLines, depth: depth)
            let displayTitle = callout.customTitle ?? callout.defaultTitle
            let wrapper = """
            <div class="mp-callout mp-callout-\(callout.kind)">
              <div class="mp-callout-title"><span class="mp-callout-icon">\(callout.icon)</span><span>\(inline.parse(displayTitle))</span></div>
              <div class="mp-callout-body">\(innerHTML)</div>
            </div>\n
            """
            emittedBytes += 120
            return wrapper
        }
        let innerHTML = parseBlocks(quoteLines, depth: depth)
        emittedBytes += 26
        return "<blockquote>\(innerHTML)</blockquote>\n"
    }

    private struct CalloutInfo {
        let kind: String
        let defaultTitle: String
        let customTitle: String?
        let icon: String
    }

    private func parseCalloutHeader(_ line: String) -> CalloutInfo? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[!"),
              let closeIdx = trimmed.firstIndex(of: "]") else {
            return nil
        }
        let rawType = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<closeIdx]).lowercased()
        guard !rawType.isEmpty else { return nil }
        var after = String(trimmed[trimmed.index(after: closeIdx)...])
        if after.hasPrefix("+") || after.hasPrefix("-") {
            after = String(after.dropFirst())
        }
        let custom = after.trimmingCharacters(in: .whitespaces)
        let customTitle = custom.isEmpty ? nil : custom

        switch rawType {
        case "note", "info", "abstract", "summary", "tldr":
            return CalloutInfo(kind: "note", defaultTitle: rawType.capitalized, customTitle: customTitle, icon: "ⓘ")
        case "tip", "hint", "important", "success", "check", "done":
            return CalloutInfo(kind: rawType == "important" ? "important" : "tip", defaultTitle: rawType.capitalized, customTitle: customTitle, icon: rawType == "important" ? "◆" : "✦")
        case "warning", "caution", "attention", "question", "help":
            return CalloutInfo(kind: rawType == "caution" ? "caution" : "warning", defaultTitle: rawType.capitalized, customTitle: customTitle, icon: "▲")
        case "danger", "error", "bug", "failure", "fail":
            return CalloutInfo(kind: "caution", defaultTitle: rawType.capitalized, customTitle: customTitle, icon: "✕")
        default:
            return CalloutInfo(kind: "note", defaultTitle: rawType.capitalized, customTitle: customTitle, icon: "ⓘ")
        }
    }

    private struct ListItemMatch {
        let indent: Int
        let ordered: Bool
        let startNumber: Int
        let content: Substring
        let taskChecked: Bool?
    }

    private func parseListItem(_ line: Substring) -> ListItemMatch? {
        let indent = leadingSpaceCount(line)
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard !trimmed.isEmpty else { return nil }

        if let first = trimmed.first, (first == "-" || first == "*" || first == "+") {
            let rest = trimmed.dropFirst()
            if rest.first == " " || rest.first == "\t" {
                let rawContent = rest.dropFirst()
                let (taskChecked, content) = extractTaskPrefix(rawContent)
                return ListItemMatch(indent: indent, ordered: false, startNumber: 1, content: content, taskChecked: taskChecked)
            }
        }

        var idx = trimmed.startIndex
        var digits = 0
        while idx < trimmed.endIndex && trimmed[idx].isNumber && digits < 9 {
            idx = trimmed.index(after: idx)
            digits += 1
        }
        if digits > 0 && idx < trimmed.endIndex {
            let delim = trimmed[idx]
            let afterDelim = trimmed.index(after: idx)
            if (delim == "." || delim == ")"),
               afterDelim < trimmed.endIndex,
               (trimmed[afterDelim] == " " || trimmed[afterDelim] == "\t") {
                let num = Int(trimmed[..<idx]) ?? 1
                let rawContent = trimmed[trimmed.index(after: afterDelim)...]
                let (taskChecked, content) = extractTaskPrefix(rawContent)
                return ListItemMatch(indent: indent, ordered: true, startNumber: num, content: content, taskChecked: taskChecked)
            }
        }

        return nil
    }

    private func extractTaskPrefix(_ content: Substring) -> (Bool?, Substring) {
        if content.hasPrefix("[ ] ") {
            return (false, content.dropFirst(4))
        }
        if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
            return (true, content.dropFirst(4))
        }
        return (nil, content)
    }

    private func parseList(_ inputLines: [Substring], startIndex: Int, depth: Int) -> (String, Int) {
        guard let firstItem = parseListItem(inputLines[startIndex]) else {
            return ("", startIndex)
        }
        let baseIndent = firstItem.indent
        let isOrdered = firstItem.ordered
        let startAttr = (isOrdered && firstItem.startNumber != 1) ? " start=\"\(firstItem.startNumber)\"" : ""
        let tag = isOrdered ? "ol" : "ul"
        var hasTasks = false

        struct CollectedItem {
            let taskChecked: Bool?
            var lines: [Substring]
        }

        var items: [CollectedItem] = []
        var i = startIndex
        let count = inputLines.count

        while i < count {
            let line = inputLines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                // Consume entire blank run in O(k) once (eliminates quadratic rescanning!)
                var lookahead = i + 1
                while lookahead < count && inputLines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                    lookahead += 1
                }
                if lookahead < count {
                    let nextLine = inputLines[lookahead]
                    if let nextItem = parseListItem(nextLine),
                       nextItem.indent >= baseIndent && (nextItem.indent > baseIndent || nextItem.ordered == isOrdered) {
                        items[items.count - 1].lines.append("")
                        i = lookahead
                        continue
                    }
                    if leadingSpaceCount(nextLine) > baseIndent {
                        items[items.count - 1].lines.append("")
                        i = lookahead
                        continue
                    }
                }
                i = lookahead
                break
            }

            if let match = parseListItem(line), match.indent == baseIndent && match.ordered == isOrdered {
                if match.taskChecked != nil { hasTasks = true }
                items.append(CollectedItem(taskChecked: match.taskChecked, lines: [match.content]))
                i += 1
                continue
            }

            let indent = leadingSpaceCount(line)
            if indent > baseIndent {
                let dedented = stripLeadingSpaces(line, upTo: baseIndent + 2)
                items[items.count - 1].lines.append(dedented)
                i += 1
                continue
            }

            if parseListItem(line) != nil || isBlockStarter(trimmed) {
                break
            }

            items[items.count - 1].lines.append(Substring(trimmed))
            i += 1
        }

        let listClass = hasTasks ? " class=\"mp-task-list\"" : ""
        var html = "<\(tag)\(listClass)\(startAttr)>\n"
        for item in items {
            if outputBudgetExhausted { break }
            let renderedContent = renderListItemContent(item.lines, depth: depth + 1)
            let rowHTML: String
            if let checked = item.taskChecked {
                let checkClass = checked ? "mp-task-item mp-task-done" : "mp-task-item"
                let box = checked
                    ? "<span class=\"mp-checkbox mp-checked\" aria-hidden=\"true\">✓</span>"
                    : "<span class=\"mp-checkbox\" aria-hidden=\"true\"></span>"
                rowHTML = "<li class=\"\(checkClass)\">\(box)<span class=\"mp-task-text\">\(renderedContent)</span></li>\n"
            } else {
                rowHTML = "<li>\(renderedContent)</li>\n"
            }
            if !appendChecked(rowHTML, to: &html) { break }
        }
        html += "</\(tag)>\n"
        return (html, i)
    }

    private func renderListItemContent(_ itemLines: [Substring], depth: Int) -> String {
        let hasSubBlock = itemLines.dropFirst().contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || parseListItem(line) != nil || isBlockStarter(t)
        }
        if !hasSubBlock {
            return inline.parse(joinParagraphLines(itemLines))
        }

        var firstPara: [Substring] = []
        var restStart = 0
        for (idx, line) in itemLines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if idx > 0 && (t.isEmpty || parseListItem(line) != nil || isBlockStarter(t)) {
                restStart = idx
                break
            }
            firstPara.append(line)
            restStart = idx + 1
        }

        var result = inline.parse(joinParagraphLines(firstPara))
        if restStart < itemLines.count && !outputBudgetExhausted {
            let subLines = Array(itemLines[restStart...])
            result += "\n" + parseBlocks(subLines, depth: depth)
        }
        return result
    }

    private func renderTable(headers: [String], alignments: [String], rows: [[String]], truncated: Bool) -> String {
        let colCount = alignments.count
        var html = "<div class=\"mp-table-wrap\"><table>\n<thead><tr>"
        for col in 0..<colCount {
            let align = alignments[col]
            let alignAttr = align.isEmpty ? "" : " style=\"text-align: \(align);\""
            let text = col < headers.count ? headers[col] : ""
            html += "<th\(alignAttr)>\(inline.parse(text))</th>"
        }
        html += "</tr></thead>\n<tbody>\n"
        for row in rows {
            if emittedBytes + html.utf8.count > maxOutputBytes {
                outputBudgetExhausted = true
                break
            }
            html += "<tr>"
            for col in 0..<colCount {
                let align = alignments[col]
                let alignAttr = align.isEmpty ? "" : " style=\"text-align: \(align);\""
                let text = col < row.count ? row[col] : ""
                html += "<td\(alignAttr)>\(inline.parse(text))</td>"
            }
            html += "</tr>\n"
        }
        html += "</tbody></table></div>\n"
        if truncated {
            html += "<p class=\"mp-table-note\">Table truncated at \(maxTableCells.formatted()) cells for instant Quick Look performance.</p>\n"
        }
        return html
    }

    private func tryRenderStandaloneHTML(_ trimmed: String) -> String? {
        let lower = trimmed.lowercased()
        if lower == "<details>" || lower == "<details open>" || lower == "</details>" || lower == "</summary>" {
            return trimmed
        }
        if lower.hasPrefix("<summary>") && lower.hasSuffix("</summary>") {
            let start = trimmed.index(trimmed.startIndex, offsetBy: 9)
            let end = trimmed.index(trimmed.endIndex, offsetBy: -10)
            let inner = String(trimmed[start..<end])
            return "<summary>\(inline.parse(inner))</summary>"
        }
        if lower.hasPrefix("<img ") && trimmed.hasSuffix(">") {
            return "<p>\(inline.parseHTMLImgTag(trimmed))</p>"
        }
        return nil
    }

    private func isBlockStarter(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("#") && parseATXHeading(trimmed) != nil { return true }
        if detectFenceOpen(trimmed) != nil { return true }
        if trimmed.hasPrefix(">") { return true }
        if isHorizontalRule(trimmed) { return true }
        return false
    }

    private func parseATXHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard level >= 1 && level <= 6 else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }

        // O(n) index-based trailing `#` strip (no repeated String copies)
        var slice = rest.drop(while: { $0 == " " || $0 == "\t" })
        while slice.last == " " || slice.last == "\t" {
            slice = slice.dropLast()
        }
        if slice.last == "#" {
            var end = slice.endIndex
            while end > slice.startIndex {
                let prev = slice.index(before: end)
                if slice[prev] == "#" {
                    end = prev
                } else {
                    break
                }
            }
            if end == slice.startIndex || slice[slice.index(before: end)] == " " || slice[slice.index(before: end)] == "\t" {
                slice = slice[..<end]
                while slice.last == " " || slice.last == "\t" {
                    slice = slice.dropLast()
                }
            }
        }
        return (level, String(slice))
    }

    private func detectSetextUnderline(_ trimmed: String) -> Int? {
        guard trimmed.count >= 2 else { return nil }
        if trimmed.allSatisfy({ $0 == "=" }) { return 1 }
        if trimmed.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    private func isHorizontalRule(_ trimmed: String) -> Bool {
        var marker: Character?
        var count = 0
        for ch in trimmed {
            if ch == " " || ch == "\t" { continue }
            if ch == "-" || ch == "*" || ch == "_" {
                if let m = marker, m != ch { return false }
                marker = ch
                count += 1
            } else {
                return false
            }
        }
        return count >= 3
    }

    private func parseTableDelimiterRow(_ line: Substring) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("-") else { return nil }
        let cells = splitTableRow(Substring(trimmed))
        guard !cells.isEmpty && cells.count <= maxTableColumns else { return nil }
        var alignments: [String] = []
        alignments.reserveCapacity(cells.count)
        for cell in cells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            let startsColon = c.hasPrefix(":")
            let endsColon = c.hasSuffix(":")
            let core = c.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !core.isEmpty && core.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon {
                alignments.append("center")
            } else if endsColon {
                alignments.append("right")
            } else if startsColon {
                alignments.append("left")
            } else {
                alignments.append("")
            }
        }
        return alignments
    }

    private func splitTableRow(_ line: Substring) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s = String(s.dropFirst()) }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s = String(s.dropLast()) }

        var cells: [String] = []
        var current = ""
        let chars = Array(s)
        var i = 0
        var inCode = false
        while i < chars.count {
            let c = chars[i]
            if c == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                current.append("|")
                i += 2
            } else if c == "`" {
                inCode.toggle()
                current.append(c)
                i += 1
            } else if c == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
            } else {
                current.append(c)
                i += 1
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private func joinParagraphLines(_ lines: [Substring]) -> String {
        var result = ""
        for (idx, line) in lines.enumerated() {
            if idx == 0 {
                result += line.trimmingCharacters(in: .whitespaces)
            } else {
                let prev = lines[idx - 1]
                if prev.hasSuffix("  ") || prev.hasSuffix("\\") {
                    if result.hasSuffix("\\") { result.removeLast() }
                    result += "\n<MP_BR>\n" + line.trimmingCharacters(in: .whitespaces)
                } else {
                    result += " " + line.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return result
    }

    private func leadingSpaceCount(_ line: Substring) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 4 }
            else { break }
        }
        return count
    }

    private func stripLeadingSpaces(_ line: Substring, upTo maxSpaces: Int) -> Substring {
        var removed = 0
        var idx = line.startIndex
        while idx < line.endIndex && removed < maxSpaces {
            if line[idx] == " " {
                removed += 1
                idx = line.index(after: idx)
            } else if line[idx] == "\t" {
                removed += 4
                idx = line.index(after: idx)
            } else {
                break
            }
        }
        return line[idx...]
    }

    private func uniqueSlug(for text: String) -> String {
        let lower = text.lowercased()
        var base = ""
        var prevDash = false
        for ch in lower {
            if ch.isLetter || ch.isNumber {
                base.append(ch)
                prevDash = false
            } else if (ch == " " || ch == "-" || ch == "_") && !prevDash && !base.isEmpty {
                base.append("-")
                prevDash = true
            }
        }
        if base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = "section" }

        let seen = usedSlugs[base, default: 0]
        usedSlugs[base] = seen + 1
        return seen == 0 ? base : "\(base)-\(seen + 1)"
    }
}

// MARK: - Inline Parser

private final class InlineParser {
    let linkRefs: [String: (url: String, title: String?)]
    let imageResolver: ImageResolver
    private let maxInlineDepth = 12

    init(linkRefs: [String: (url: String, title: String?)], imageResolver: ImageResolver) {
        self.linkRefs = linkRefs
        self.imageResolver = imageResolver
    }

    func parse(_ text: String, depth: Int = 0) -> String {
        if depth >= maxInlineDepth {
            return escapeHTML(text)
        }

        let chars = Array(text)
        var i = 0
        var out = ""
        out.reserveCapacity(text.count + 32)

        // Linear-time guard: once an opener fails to find a closer in this buffer,
        // skip rescanning for that same opener for the remainder of the buffer (eliminates O(n^2)).
        var exhaustedDelims: Set<String> = []
        var exhaustedTickCounts: Set<Int> = []
        var bracketExhausted = false
        var doubleBracketExhausted = false
        var angleExhausted = false

        while i < chars.count {
            let c = chars[i]

            if c == "\n" && matches(chars, at: i, "\n<MP_BR>\n") {
                out += "<br>\n"
                i += 9
                continue
            }

            if c == "\\" && i + 1 < chars.count && isEscapable(chars[i + 1]) {
                out += escapeHTML(String(chars[i + 1]))
                i += 2
                continue
            }

            // Inline code span
            if c == "`" {
                var tickCount = 0
                while i + tickCount < chars.count && chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                if !exhaustedTickCounts.contains(tickCount) {
                    if let closeStart = findClosingTicks(chars, from: i + tickCount, count: tickCount) {
                        var code = String(chars[(i + tickCount)..<closeStart])
                        if code.count >= 2 && code.first == " " && code.last == " " && !code.allSatisfy({ $0 == " " }) {
                            code = String(code.dropFirst().dropLast())
                        }
                        out += "<code>\(escapeHTML(code))</code>"
                        i = closeStart + tickCount
                        continue
                    } else {
                        exhaustedTickCounts.insert(tickCount)
                    }
                }
                out += String(repeating: "`", count: tickCount)
                i += tickCount
                continue
            }

            // Obsidian embedded image: `![[image.png]]` or `![[image.png|400]]`
            if c == "!" && !doubleBracketExhausted && matches(chars, at: i, "![[") {
                if let closeIdx = findSequence(chars, from: i + 3, target: "]]") {
                    let inner = String(chars[(i + 3)..<closeIdx])
                    let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    let target = (parts.first ?? "").trimmingCharacters(in: .whitespaces)
                    if !target.isEmpty {
                        let secondRaw = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
                        let second = secondRaw.isEmpty ? nil : secondRaw
                        let widthHint = second.flatMap { Int($0) != nil ? $0 : nil }
                        let alt = (widthHint == nil ? second : nil) ?? URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
                        out += imageResolver.renderImageHTML(src: target, alt: alt, widthHint: widthHint)
                        i = closeIdx + 2
                        continue
                    }
                    // Empty target like `![[]]` or `![[|300]]` -> emit literally
                    out += escapeHTML(String(chars[i..<(closeIdx + 2)]))
                    i = closeIdx + 2
                    continue
                } else {
                    doubleBracketExhausted = true
                }
            }

            // Standard image: `![alt](src "title")`
            if c == "!" && !bracketExhausted && i + 1 < chars.count && chars[i + 1] == "[" {
                if let parsed = parseBracketLink(chars, from: i + 1, bracketExhausted: &bracketExhausted) {
                    if let (src, title) = parsed.resolvedTarget(using: linkRefs) {
                        out += imageResolver.renderImageHTML(src: src, alt: parsed.label, title: title)
                        i = parsed.nextIndex
                        continue
                    }
                }
            }

            // Obsidian wikilink: `[[Target]]` or `[[Target|Alias]]`
            if c == "[" && !doubleBracketExhausted && matches(chars, at: i, "[[") {
                if let closeIdx = findSequence(chars, from: i + 2, target: "]]") {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    let target = (parts.first ?? "").trimmingCharacters(in: .whitespaces)
                    let alias = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
                    if !target.isEmpty {
                        let display = alias.isEmpty ? target : alias
                        out += "<span class=\"mp-wikilink\">\(escapeHTML(display))</span>"
                        i = closeIdx + 2
                        continue
                    }
                    // Empty `[[]]` or `[[|alias]]` -> emit literally
                    out += escapeHTML(String(chars[i..<(closeIdx + 2)]))
                    i = closeIdx + 2
                    continue
                } else {
                    doubleBracketExhausted = true
                }
            }

            // Footnote reference: `[^id]`
            if c == "[" && !bracketExhausted && i + 1 < chars.count && chars[i + 1] == "^" {
                if let closeIdx = findChar(chars, from: i + 2, target: "]") {
                    let id = String(chars[(i + 2)..<closeIdx])
                    if !id.isEmpty && !id.contains(" ") {
                        let safeID = escapeAttr(id)
                        out += "<sup class=\"mp-fn-ref\"><a href=\"#fn-\(safeID)\">\(escapeHTML(id))</a></sup>"
                        i = closeIdx + 1
                        continue
                    }
                } else {
                    bracketExhausted = true
                }
            }

            // Standard link: `[label](url "title")` or `[label][ref]`
            if c == "[" && !bracketExhausted {
                if let parsed = parseBracketLink(chars, from: i, bracketExhausted: &bracketExhausted),
                   let (rawURL, title) = parsed.resolvedTarget(using: linkRefs),
                   isAllowedLinkURL(rawURL) {
                    let titleAttr = title.map { " title=\"\(escapeAttr($0))\"" } ?? ""
                    out += "<a href=\"\(escapeAttr(rawURL))\"\(titleAttr)>\(parse(parsed.label, depth: depth + 1))</a>"
                    i = parsed.nextIndex
                    continue
                }
            }

            // Autolink `<https://...>` or safe inline HTML tags
            if c == "<" && !angleExhausted {
                if let closeIdx = findChar(chars, from: i + 1, target: ">") {
                    let rawTag = String(chars[i...closeIdx])
                    let inner = String(chars[(i + 1)..<closeIdx])
                    if inner.hasPrefix("http://") || inner.hasPrefix("https://") {
                        out += "<a href=\"\(escapeAttr(inner))\">\(escapeHTML(inner))</a>"
                        i = closeIdx + 1
                        continue
                    }
                    if inner.contains("@") && !inner.contains(" ") && !inner.contains("<") {
                        out += "<a href=\"mailto:\(escapeAttr(inner))\">\(escapeHTML(inner))</a>"
                        i = closeIdx + 1
                        continue
                    }
                    let lowerTag = inner.trimmingCharacters(in: .whitespaces).lowercased()
                    if lowerTag == "br" || lowerTag == "br/" || lowerTag == "br /" {
                        out += "<br>"
                        i = closeIdx + 1
                        continue
                    }
                    if ["kbd", "/kbd", "sub", "/sub", "sup", "/sup", "mark", "/mark", "del", "/del", "ins", "/ins", "u", "/u", "s", "/s"].contains(lowerTag) {
                        out += "<\(lowerTag)>"
                        i = closeIdx + 1
                        continue
                    }
                    if lowerTag.hasPrefix("img ") {
                        out += parseHTMLImgTag(rawTag)
                        i = closeIdx + 1
                        continue
                    }
                } else {
                    angleExhausted = true
                }
            }

            // Bare URL autolink
            if c == "h" && (matches(chars, at: i, "https://") || matches(chars, at: i, "http://")) {
                let prevOK = i == 0 || chars[i - 1].isWhitespace || chars[i - 1] == "(" || chars[i - 1] == "["
                if prevOK {
                    var end = i
                    while end < chars.count && !chars[end].isWhitespace && chars[end] != "<" && chars[end] != ">" && chars[end] != "\"" {
                        end += 1
                    }
                    while end > i && [".", ",", ";", ":", "!", "?", ")", "]"].contains(chars[end - 1]) {
                        end -= 1
                    }
                    let url = String(chars[i..<end])
                    out += "<a href=\"\(escapeAttr(url))\">\(escapeHTML(url))</a>"
                    i = end
                    continue
                }
            }

            // Bold + Italic `***...***` or `___...___`
            if (c == "*" || c == "_") && i + 2 < chars.count && chars[i + 1] == c && chars[i + 2] == c {
                let delim = String(repeating: String(c), count: 3)
                if !exhaustedDelims.contains(delim) {
                    if let closeIdx = findClosingDelimiter(chars, from: i + 3, delim: delim) {
                        let inner = String(chars[(i + 3)..<closeIdx])
                        out += "<strong><em>\(parse(inner, depth: depth + 1))</em></strong>"
                        i = closeIdx + 3
                        continue
                    } else {
                        exhaustedDelims.insert(delim)
                    }
                }
            }

            // Bold `**...**` or `__...__`
            if (c == "*" || c == "_") && i + 1 < chars.count && chars[i + 1] == c {
                let delim = String(repeating: String(c), count: 2)
                if !exhaustedDelims.contains(delim) {
                    if c == "_" && i > 0 && chars[i - 1].isLetter {
                        // Don't split snake_case
                    } else if let closeIdx = findClosingDelimiter(chars, from: i + 2, delim: delim) {
                        let inner = String(chars[(i + 2)..<closeIdx])
                        out += "<strong>\(parse(inner, depth: depth + 1))</strong>"
                        i = closeIdx + 2
                        continue
                    } else {
                        exhaustedDelims.insert(delim)
                    }
                }
            }

            // Strikethrough `~~...~~`
            if c == "~" && i + 1 < chars.count && chars[i + 1] == "~" && !exhaustedDelims.contains("~~") {
                if let closeIdx = findClosingDelimiter(chars, from: i + 2, delim: "~~") {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    out += "<del>\(parse(inner, depth: depth + 1))</del>"
                    i = closeIdx + 2
                    continue
                } else {
                    exhaustedDelims.insert("~~")
                }
            }

            // Obsidian highlight `==...==`
            if c == "=" && i + 1 < chars.count && chars[i + 1] == "=" && !exhaustedDelims.contains("==") {
                if let closeIdx = findClosingDelimiter(chars, from: i + 2, delim: "==") {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    out += "<mark>\(parse(inner, depth: depth + 1))</mark>"
                    i = closeIdx + 2
                    continue
                } else {
                    exhaustedDelims.insert("==")
                }
            }

            // Italic `*...*` or `_..._`
            if c == "*" || c == "_" {
                let key = String(c)
                if !exhaustedDelims.contains(key) {
                    let intrawordUnderscore = (c == "_") && i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                    if !intrawordUnderscore && i + 1 < chars.count && !chars[i + 1].isWhitespace {
                        if let closeIdx = findSingleItalicClose(chars, from: i + 1, marker: c) {
                            let inner = String(chars[(i + 1)..<closeIdx])
                            out += "<em>\(parse(inner, depth: depth + 1))</em>"
                            i = closeIdx + 1
                            continue
                        } else {
                            exhaustedDelims.insert(key)
                        }
                    }
                }
            }

            out += escapeHTML(String(c))
            i += 1
        }

        return out
    }

    func parseHTMLImgTag(_ tag: String) -> String {
        let src = extractHTMLAttribute(tag, name: "src") ?? ""
        let alt = extractHTMLAttribute(tag, name: "alt") ?? ""
        let title = extractHTMLAttribute(tag, name: "title")
        let width = extractHTMLAttribute(tag, name: "width")
        return imageResolver.renderImageHTML(src: src, alt: alt, title: title, widthHint: width)
    }

    private func extractHTMLAttribute(_ tag: String, name: String) -> String? {
        let pattern = "(?i)\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else {
            return nil
        }
        for group in 1...3 {
            if let range = Range(match.range(at: group), in: tag) {
                return String(tag[range])
            }
        }
        return nil
    }

    private struct BracketLink {
        let label: String
        let inlineTarget: String?
        let refKey: String?
        let nextIndex: Int

        func resolvedTarget(using refs: [String: (url: String, title: String?)]) -> (String, String?)? {
            if let inlineTarget {
                return splitURLAndTitle(inlineTarget)
            }
            if let refKey, let found = refs[refKey.lowercased()] {
                return found
            }
            return nil
        }
    }

    private func parseBracketLink(_ chars: [Character], from openBracket: Int, bracketExhausted: inout Bool) -> BracketLink? {
        var depth = 0
        var i = openBracket
        while i < chars.count {
            if chars[i] == "\\" && i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "[" { depth += 1 }
            else if chars[i] == "]" {
                depth -= 1
                if depth == 0 { break }
            }
            i += 1
        }
        guard i < chars.count && chars[i] == "]" else {
            bracketExhausted = true
            return nil
        }
        let label = String(chars[(openBracket + 1)..<i])
        let afterClose = i + 1

        if afterClose < chars.count && chars[afterClose] == "(" {
            var pDepth = 0
            var j = afterClose
            while j < chars.count {
                if chars[j] == "\\" && j + 1 < chars.count {
                    j += 2
                    continue
                }
                if chars[j] == "(" { pDepth += 1 }
                else if chars[j] == ")" {
                    pDepth -= 1
                    if pDepth == 0 { break }
                }
                j += 1
            }
            if j < chars.count && chars[j] == ")" {
                let target = String(chars[(afterClose + 1)..<j])
                return BracketLink(label: label, inlineTarget: target, refKey: nil, nextIndex: j + 1)
            }
        }

        if afterClose < chars.count && chars[afterClose] == "[" {
            if let refEnd = findChar(chars, from: afterClose + 1, target: "]") {
                let ref = String(chars[(afterClose + 1)..<refEnd])
                let key = ref.isEmpty ? label : ref
                return BracketLink(label: label, inlineTarget: nil, refKey: key, nextIndex: refEnd + 1)
            }
        }

        if linkRefs[label.lowercased()] != nil {
            return BracketLink(label: label, inlineTarget: nil, refKey: label, nextIndex: afterClose)
        }

        return nil
    }

    /// Strict normalized scheme allowlist: permits http, https, mailto, #anchors, and relative paths.
    private func isAllowedLinkURL(_ rawURL: String) -> Bool {
        let stripped = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { !$0.isNewline && $0 != "\t" }
        guard !stripped.isEmpty else { return false }
        if stripped.hasPrefix("#") || stripped.hasPrefix("/") || stripped.hasPrefix("./") || stripped.hasPrefix("../") {
            return true
        }
        // Check if URL has an explicit scheme before any `/`, `?`, or `#`
        if let colonIdx = stripped.firstIndex(of: ":") {
            let prefix = stripped[..<colonIdx]
            let isScheme = !prefix.isEmpty && prefix.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
            if isScheme {
                let scheme = prefix.lowercased()
                return scheme == "http" || scheme == "https" || scheme == "mailto"
            }
        }
        return true
    }

    private func isEscapable(_ c: Character) -> Bool {
        "\\`*_{}[]()#+-.!|~<>=".contains(c)
    }

    private func matches(_ chars: [Character], at index: Int, _ target: String) -> Bool {
        let t = Array(target)
        guard index + t.count <= chars.count else { return false }
        for offset in 0..<t.count {
            if chars[index + offset] != t[offset] { return false }
        }
        return true
    }

    private func findClosingTicks(_ chars: [Character], from start: Int, count: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "`" {
                var run = 0
                while i + run < chars.count && chars[i + run] == "`" { run += 1 }
                if run == count { return i }
                i += run
            } else {
                i += 1
            }
        }
        return nil
    }

    private func findSequence(_ chars: [Character], from start: Int, target: String) -> Int? {
        let t = Array(target)
        guard start + t.count <= chars.count else { return nil }
        for i in start...(chars.count - t.count) {
            if matches(chars, at: i, target) { return i }
        }
        return nil
    }

    private func findChar(_ chars: [Character], from start: Int, target: Character) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == target { return i }
            i += 1
        }
        return nil
    }

    private func findClosingDelimiter(_ chars: [Character], from start: Int, delim: String) -> Int? {
        let d = Array(delim)
        guard start + d.count <= chars.count else { return nil }
        var i = start
        while i <= chars.count - d.count {
            if chars[i] == "\\" && i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "`" {
                i += 1
                while i < chars.count && chars[i] != "`" { i += 1 }
                i += 1
                continue
            }
            if matches(chars, at: i, delim) && i > start && !chars[i - 1].isWhitespace {
                return i
            }
            i += 1
        }
        return nil
    }

    private func findSingleItalicClose(_ chars: [Character], from start: Int, marker: Character) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "\\" && i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "`" {
                i += 1
                while i < chars.count && chars[i] != "`" { i += 1 }
                i += 1
                continue
            }
            if chars[i] == marker {
                if i + 1 < chars.count && chars[i + 1] == marker {
                    i += 2
                    continue
                }
                let prevOK = i > start && !chars[i - 1].isWhitespace
                let nextOK = marker == "*" || (i + 1 == chars.count) || !(chars[i + 1].isLetter || chars[i + 1].isNumber)
                if prevOK && nextOK {
                    return i
                }
            }
            i += 1
        }
        return nil
    }
}

// MARK: - Shared Helpers

private func detectFenceOpen(_ trimmed: String) -> (char: Character, length: Int, info: String)? {
    guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
    var length = 0
    for ch in trimmed {
        if ch == first { length += 1 } else { break }
    }
    guard length >= 3 else { return nil }
    let info = String(trimmed.dropFirst(length)).trimmingCharacters(in: .whitespaces)
    if first == "`" && info.contains("`") { return nil }
    return (first, length, info)
}

private func isFenceClose(_ trimmed: String, char: Character, minLength: Int) -> Bool {
    guard trimmed.count >= minLength else { return false }
    return trimmed.allSatisfy { $0 == char }
}

private func splitURLAndTitle(_ raw: String) -> (String, String?) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return ("", nil) }

    if trimmed.hasPrefix("<"), let closeIdx = trimmed.firstIndex(of: ">") {
        let url = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
        let rest = String(trimmed[trimmed.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
        return (url, extractTitle(rest))
    }

    var splitIdx: String.Index?
    var depth = 0
    for idx in trimmed.indices {
        let ch = trimmed[idx]
        if ch == "(" { depth += 1 }
        else if ch == ")" && depth > 0 { depth -= 1 }
        else if (ch == " " || ch == "\t") && depth == 0 {
            splitIdx = idx
            break
        }
    }

    if let idx = splitIdx {
        let url = String(trimmed[..<idx])
        let rest = String(trimmed[idx...]).trimmingCharacters(in: .whitespaces)
        return (url, extractTitle(rest))
    }
    return (trimmed, nil)
}

private func extractTitle(_ s: String) -> String? {
    guard s.count >= 2 else { return nil }
    if (s.hasPrefix("\"") && s.hasSuffix("\"")) ||
        (s.hasPrefix("'") && s.hasSuffix("'")) ||
        (s.hasPrefix("(") && s.hasSuffix(")")) {
        return String(s.dropFirst().dropLast())
    }
    return nil
}
