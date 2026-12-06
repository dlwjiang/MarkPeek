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
    public let stats: DocumentStats
    public let attachments: [ResolvedImageAttachment]
}

public final class MarkdownRenderer {
    public let config: MarkPeekConfig

    public init(config: MarkPeekConfig = .default) {
        self.config = config
    }

    public func render(
        markdown rawInput: String,
        fileName: String? = nil,
        baseDirectory: URL? = nil,
        embedMode: ImageEmbedMode = .cidAttachment
    ) -> RenderedMarkdown {
        let normalized = rawInput
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let resolver = ImageResolver(baseDirectory: baseDirectory, config: config, embedMode: embedMode)
        let (frontmatter, contentAfterFrontmatter) = parseFrontmatter(normalized)

        let stats = computeStats(contentAfterFrontmatter)
        let (cleanedLines, linkRefs, footnotes) = extractDefinitions(from: contentAfterFrontmatter)

        let parser = BlockParser(
            lines: cleanedLines,
            linkRefs: linkRefs,
            imageResolver: resolver
        )
        var bodyHTML = parser.parseDocument()

        if !footnotes.isEmpty {
            bodyHTML += renderFootnotesSection(footnotes, linkRefs: linkRefs, imageResolver: resolver)
        }

        let detectedTitle = frontmatter.first(where: { $0.key.lowercased() == "title" })?.value
            ?? parser.firstHeadingTitle
            ?? fileName

        let fullHTML = HTMLTheme.wrapDocument(
            bodyHTML: bodyHTML,
            title: detectedTitle ?? fileName ?? "Markdown",
            fileName: fileName,
            frontmatter: config.showFrontmatter ? frontmatter : [],
            stats: config.showDocumentStats ? stats : nil,
            config: config
        )

        return RenderedMarkdown(
            html: fullHTML,
            bodyHTML: bodyHTML,
            title: detectedTitle,
            frontmatter: frontmatter,
            stats: stats,
            attachments: resolver.attachments
        )
    }

    private func computeStats(_ text: String) -> DocumentStats {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        var words = 0
        var inWord = false
        for ch in text {
            if ch.isLetter || ch.isNumber {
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

    private func parseFrontmatter(_ text: String) -> ([FrontmatterEntry], String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces),
              first == "---" || first == "+++" else {
            return ([], text)
        }

        let delimiter = first
        let isTOML = delimiter == "+++"
        var endIndex: Int?
        for idx in 1..<min(lines.count, 120) {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed == delimiter || (!isTOML && trimmed == "...") {
                endIndex = idx
                break
            }
        }

        guard let closing = endIndex, closing > 1 else {
            return ([], text)
        }

        let fmLines = Array(lines[1..<closing])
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
                val = stripQuotes(val)

                // Collect YAML block list items (e.g. `tags:\n  - swift\n  - macos`)
                if val.isEmpty && !isTOML {
                    var items: [String] = []
                    var j = i + 1
                    while j < fmLines.count {
                        let sub = fmLines[j].trimmingCharacters(in: .whitespaces)
                        if sub.hasPrefix("- ") {
                            items.append(stripQuotes(String(sub.dropFirst(2)).trimmingCharacters(in: .whitespaces)))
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

        // Only treat as frontmatter if at least one key/value entry was found
        guard !entries.isEmpty else {
            return ([], text)
        }

        let remaining = lines.dropFirst(closing + 1).joined(separator: "\n")
        return (entries, remaining)
    }

    private func stripQuotes(_ s: String) -> String {
        if s.count >= 2 {
            if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
                return String(s.dropFirst().dropLast())
            }
            if s.hasPrefix("[") && s.hasSuffix("]") {
                let inner = String(s.dropFirst().dropLast())
                return inner.split(separator: ",")
                    .map { stripQuotes($0.trimmingCharacters(in: .whitespaces)) }
                    .joined(separator: ", ")
            }
        }
        return s
    }

    private func extractDefinitions(from text: String) -> ([String], [String: (url: String, title: String?)], [(id: String, text: String)]) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var outLines: [String] = []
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

            if !inFence {
                // Footnote definition: `[^id]: text`
                if trimmed.hasPrefix("[^"),
                   let closeRange = trimmed.range(of: "]:") {
                    let id = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<closeRange.lowerBound])
                    let body = String(trimmed[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !id.isEmpty && !id.contains(" ") {
                        footnotes.append((id: id, text: body))
                        continue
                    }
                }

                // Link reference definition: `[label]: url "optional title"`
                if trimmed.hasPrefix("["),
                   !trimmed.hasPrefix("[^"),
                   let closeRange = trimmed.range(of: "]: ") {
                    let label = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeRange.lowerBound]).lowercased()
                    let rest = String(trimmed[closeRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !label.isEmpty && !label.contains("]") && !rest.isEmpty {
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
    let lines: [String]
    let linkRefs: [String: (url: String, title: String?)]
    let imageResolver: ImageResolver
    let inline: InlineParser
    var firstHeadingTitle: String?

    init(
        lines: [String],
        linkRefs: [String: (url: String, title: String?)],
        imageResolver: ImageResolver
    ) {
        self.lines = lines
        self.linkRefs = linkRefs
        self.imageResolver = imageResolver
        self.inline = InlineParser(linkRefs: linkRefs, imageResolver: imageResolver)
    }

    func parseDocument() -> String {
        parseBlocks(lines)
    }

    private func parseBlocks(_ inputLines: [String]) -> String {
        var html = ""
        var i = 0
        let count = inputLines.count

        while i < count {
            let line = inputLines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Blank line
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if let fence = detectFenceOpen(trimmed) {
                var codeLines: [String] = []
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
                let highlighted = SyntaxHighlighter.highlight(code: rawCode, language: lang)
                let langBadge = lang.isEmpty ? "" : "<div class=\"mp-code-lang\">\(escapeHTML(lang))</div>"
                html += "<div class=\"mp-code-block\">\(langBadge)<pre><code>\(highlighted)</code></pre></div>\n"
                continue
            }

            // ATX Heading
            if let heading = parseATXHeading(trimmed) {
                if firstHeadingTitle == nil && heading.level <= 2 {
                    firstHeadingTitle = heading.text
                }
                let slug = slugify(heading.text)
                html += "<h\(heading.level) id=\"\(escapeAttr(slug))\">\(inline.parse(heading.text))</h\(heading.level)>\n"
                i += 1
                continue
            }

            // Horizontal Rule
            if isHorizontalRule(trimmed) {
                html += "<hr>\n"
                i += 1
                continue
            }

            // Blockquote / GitHub Alert / Obsidian Callout
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < count {
                    let qTrim = inputLines[i].trimmingCharacters(in: .whitespaces)
                    if qTrim.hasPrefix(">") {
                        var stripped = String(qTrim.dropFirst())
                        if stripped.hasPrefix(" ") { stripped = String(stripped.dropFirst()) }
                        quoteLines.append(stripped)
                        i += 1
                    } else if !qTrim.isEmpty && !isBlockStarter(qTrim) && !quoteLines.isEmpty && !quoteLines.last!.isEmpty {
                        // Lazy continuation line
                        quoteLines.append(inputLines[i])
                        i += 1
                    } else {
                        break
                    }
                }
                html += renderBlockquoteOrCallout(quoteLines)
                continue
            }

            // GFM Table
            if i + 1 < count,
               line.contains("|"),
               let alignments = parseTableDelimiterRow(inputLines[i + 1]) {
                let headerCells = splitTableRow(line)
                if headerCells.count == alignments.count || !headerCells.isEmpty {
                    var bodyRows: [[String]] = []
                    i += 2
                    while i < count {
                        let rowTrim = inputLines[i].trimmingCharacters(in: .whitespaces)
                        if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                        bodyRows.append(splitTableRow(inputLines[i]))
                        i += 1
                    }
                    html += renderTable(headers: headerCells, alignments: alignments, rows: bodyRows)
                    continue
                }
            }

            // Lists (unordered & ordered)
            if parseListItem(line) != nil {
                let (listHTML, nextIndex) = parseList(inputLines, startIndex: i)
                html += listHTML
                i = nextIndex
                continue
            }

            // Safe standalone HTML `<details>` / `</details>` / `<summary>` / `<img>`
            if let standaloneHTML = tryRenderStandaloneHTML(trimmed) {
                html += standaloneHTML + "\n"
                i += 1
                continue
            }

            // Paragraph (also checks Setext heading underline on next line)
            var paraLines: [String] = [line]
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
                let slug = slugify(text)
                html += "<h\(level) id=\"\(escapeAttr(slug))\">\(inline.parse(text))</h\(level)>\n"
            } else {
                let joined = joinParagraphLines(paraLines)
                html += "<p>\(inline.parse(joined))</p>\n"
            }
        }

        return html
    }

    private func renderBlockquoteOrCallout(_ quoteLines: [String]) -> String {
        if let first = quoteLines.first, let callout = parseCalloutHeader(first) {
            let bodyLines = Array(quoteLines.dropFirst())
            let innerHTML = parseBlocks(bodyLines)
            let displayTitle = callout.customTitle ?? callout.defaultTitle
            return """
            <div class="mp-callout mp-callout-\(callout.kind)">
              <div class="mp-callout-title"><span class="mp-callout-icon">\(callout.icon)</span><span>\(inline.parse(displayTitle))</span></div>
              <div class="mp-callout-body">\(innerHTML)</div>
            </div>\n
            """
        }
        let innerHTML = parseBlocks(quoteLines)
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
        var after = String(trimmed[trimmed.index(after: closeIdx)...])
        // Support Obsidian fold markers `[!note]+` or `[!note]-`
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
        let content: String
        let taskChecked: Bool?
    }

    private func parseListItem(_ line: String) -> ListItemMatch? {
        let indent = leadingSpaceCount(line)
        let trimmed = String(line.drop(while: { $0 == " " || $0 == "\t" }))
        guard !trimmed.isEmpty else { return nil }

        // Unordered: `- `, `* `, `+ `
        if let first = trimmed.first, (first == "-" || first == "*" || first == "+") {
            let rest = trimmed.dropFirst()
            if rest.first == " " || rest.first == "\t" {
                let rawContent = String(rest.dropFirst())
                let (taskChecked, content) = extractTaskPrefix(rawContent)
                return ListItemMatch(indent: indent, ordered: false, startNumber: 1, content: content, taskChecked: taskChecked)
            }
        }

        // Ordered: `1. ` or `1) `
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx].isNumber {
            idx = trimmed.index(after: idx)
        }
        if idx > trimmed.startIndex && idx < trimmed.endIndex {
            let delim = trimmed[idx]
            let afterDelim = trimmed.index(after: idx)
            if (delim == "." || delim == ")"),
               afterDelim < trimmed.endIndex,
               (trimmed[afterDelim] == " " || trimmed[afterDelim] == "\t") {
                let num = Int(trimmed[..<idx]) ?? 1
                let rawContent = String(trimmed[trimmed.index(after: afterDelim)...])
                let (taskChecked, content) = extractTaskPrefix(rawContent)
                return ListItemMatch(indent: indent, ordered: true, startNumber: num, content: content, taskChecked: taskChecked)
            }
        }

        return nil
    }

    private func extractTaskPrefix(_ content: String) -> (Bool?, String) {
        if content.hasPrefix("[ ] ") {
            return (false, String(content.dropFirst(4)))
        }
        if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
            return (true, String(content.dropFirst(4)))
        }
        return (nil, content)
    }

    private func parseList(_ inputLines: [String], startIndex: Int) -> (String, Int) {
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
            var lines: [String]
        }

        var items: [CollectedItem] = []
        var i = startIndex
        let count = inputLines.count

        while i < count {
            let line = inputLines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                // Check if list continues after blank line
                var lookahead = i + 1
                while lookahead < count && inputLines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                    lookahead += 1
                }
                if lookahead < count {
                    if let nextItem = parseListItem(inputLines[lookahead]),
                       nextItem.indent >= baseIndent && (nextItem.indent > baseIndent || nextItem.ordered == isOrdered) {
                        items[items.count - 1].lines.append("")
                        i += 1
                        continue
                    }
                    if leadingSpaceCount(inputLines[lookahead]) > baseIndent {
                        items[items.count - 1].lines.append("")
                        i += 1
                        continue
                    }
                }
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

            // Another list type at same or lower indent, or a non-list block
            if parseListItem(line) != nil || isBlockStarter(trimmed) {
                break
            }

            // Lazy paragraph continuation inside current list item
            items[items.count - 1].lines.append(trimmed)
            i += 1
        }

        let listClass = hasTasks ? " class=\"mp-task-list\"" : ""
        var html = "<\(tag)\(listClass)\(startAttr)>\n"
        for item in items {
            let renderedContent = renderListItemContent(item.lines)
            if let checked = item.taskChecked {
                let checkClass = checked ? "mp-task-item mp-task-done" : "mp-task-item"
                let box = checked
                    ? "<span class=\"mp-checkbox mp-checked\" aria-hidden=\"true\">✓</span>"
                    : "<span class=\"mp-checkbox\" aria-hidden=\"true\"></span>"
                html += "<li class=\"\(checkClass)\">\(box)<span class=\"mp-task-text\">\(renderedContent)</span></li>\n"
            } else {
                html += "<li>\(renderedContent)</li>\n"
            }
        }
        html += "</\(tag)>\n"
        return (html, i)
    }

    private func renderListItemContent(_ itemLines: [String]) -> String {
        // Fast path for simple single-line or tight plain-text item without sub-blocks
        let hasSubBlock = itemLines.dropFirst().contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || parseListItem(line) != nil || isBlockStarter(t)
        }
        if !hasSubBlock {
            return inline.parse(joinParagraphLines(itemLines))
        }

        // First paragraph inline + nested blocks below
        var firstPara: [String] = []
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
        if restStart < itemLines.count {
            let subLines = Array(itemLines[restStart...])
            result += "\n" + parseBlocks(subLines)
        }
        return result
    }

    private func renderTable(headers: [String], alignments: [String], rows: [[String]]) -> String {
        let colCount = max(headers.count, alignments.count)
        var html = "<div class=\"mp-table-wrap\"><table>\n<thead><tr>"
        for col in 0..<colCount {
            let align = col < alignments.count ? alignments[col] : ""
            let alignAttr = align.isEmpty ? "" : " style=\"text-align: \(align);\""
            let text = col < headers.count ? headers[col] : ""
            html += "<th\(alignAttr)>\(inline.parse(text))</th>"
        }
        html += "</tr></thead>\n<tbody>\n"
        for row in rows {
            html += "<tr>"
            for col in 0..<colCount {
                let align = col < alignments.count ? alignments[col] : ""
                let alignAttr = align.isEmpty ? "" : " style=\"text-align: \(align);\""
                let text = col < row.count ? row[col] : ""
                html += "<td\(alignAttr)>\(inline.parse(text))</td>"
            }
            html += "</tr>\n"
        }
        html += "</tbody></table></div>\n"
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
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Strip optional closing `#`s
        while text.hasSuffix("#") {
            let without = text.dropLast()
            if without.isEmpty || without.last == " " || without.last == "#" {
                text = String(without)
            } else {
                break
            }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return (level, text)
    }

    private func detectSetextUnderline(_ trimmed: String) -> Int? {
        guard trimmed.count >= 2 else { return nil }
        if trimmed.allSatisfy({ $0 == "=" }) { return 1 }
        if trimmed.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    private func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " && $0 != "\t" }
        guard stripped.count >= 3 else { return false }
        guard let first = stripped.first, first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private func parseTableDelimiterRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("-") else { return nil }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return nil }
        var alignments: [String] = []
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

    private func splitTableRow(_ line: String) -> [String] {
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

    private func joinParagraphLines(_ lines: [String]) -> String {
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

    private func leadingSpaceCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 4 }
            else { break }
        }
        return count
    }

    private func stripLeadingSpaces(_ line: String, upTo maxSpaces: Int) -> String {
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
        return String(line[idx...])
    }

    private func slugify(_ text: String) -> String {
        let lower = text.lowercased()
        var out = ""
        var prevDash = false
        for ch in lower {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                prevDash = false
            } else if (ch == " " || ch == "-" || ch == "_") && !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        if out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "section" : out
    }
}

// MARK: - Inline Parser

private final class InlineParser {
    let linkRefs: [String: (url: String, title: String?)]
    let imageResolver: ImageResolver

    init(linkRefs: [String: (url: String, title: String?)], imageResolver: ImageResolver) {
        self.linkRefs = linkRefs
        self.imageResolver = imageResolver
    }

    func parse(_ text: String) -> String {
        let chars = Array(text)
        var i = 0
        var out = ""
        out.reserveCapacity(text.count + 32)

        while i < chars.count {
            let c = chars[i]

            // Hard break placeholder
            if c == "\n" && matches(chars, at: i, "\n<MP_BR>\n") {
                out += "<br>\n"
                i += 9
                continue
            }

            // Backslash escape
            if c == "\\" && i + 1 < chars.count && isEscapable(chars[i + 1]) {
                out += escapeHTML(String(chars[i + 1]))
                i += 2
                continue
            }

            // Inline code span (supports multi-backtick spans)
            if c == "`" {
                var tickCount = 0
                while i + tickCount < chars.count && chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                if let closeStart = findClosingTicks(chars, from: i + tickCount, count: tickCount) {
                    var code = String(chars[(i + tickCount)..<closeStart])
                    if code.count >= 2 && code.first == " " && code.last == " " && !code.allSatisfy({ $0 == " " }) {
                        code = String(code.dropFirst().dropLast())
                    }
                    out += "<code>\(escapeHTML(code))</code>"
                    i = closeStart + tickCount
                    continue
                }
                out += String(repeating: "`", count: tickCount)
                i += tickCount
                continue
            }

            // Obsidian embedded image: `![[image.png]]` or `![[image.png|400]]`
            if c == "!" && matches(chars, at: i, "![[") {
                if let closeIdx = findSequence(chars, from: i + 3, target: "]]") {
                    let inner = String(chars[(i + 3)..<closeIdx])
                    let parts = inner.split(separator: "|", maxSplits: 1).map(String.init)
                    let target = parts[0].trimmingCharacters(in: .whitespaces)
                    let second = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil
                    let widthHint = second.flatMap { Int($0) != nil ? $0 : nil }
                    let alt = (widthHint == nil ? second : nil) ?? URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
                    out += imageResolver.renderImageHTML(src: target, alt: alt, widthHint: widthHint)
                    i = closeIdx + 2
                    continue
                }
            }

            // Standard image: `![alt](src "title")`
            if c == "!" && i + 1 < chars.count && chars[i + 1] == "[" {
                if let parsed = parseBracketLink(chars, from: i + 1) {
                    let altText = parsed.label
                    if let (src, title) = parsed.resolvedTarget(using: linkRefs) {
                        out += imageResolver.renderImageHTML(src: src, alt: altText, title: title)
                        i = parsed.nextIndex
                        continue
                    }
                }
            }

            // Obsidian wikilink: `[[Target]]` or `[[Target|Alias]]`
            if c == "[" && matches(chars, at: i, "[[") {
                if let closeIdx = findSequence(chars, from: i + 2, target: "]]") {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    let parts = inner.split(separator: "|", maxSplits: 1).map(String.init)
                    let display = parts.count > 1 ? parts[1] : parts[0]
                    out += "<span class=\"mp-wikilink\">\(escapeHTML(display))</span>"
                    i = closeIdx + 2
                    continue
                }
            }

            // Footnote reference: `[^id]`
            if c == "[" && i + 1 < chars.count && chars[i + 1] == "^" {
                if let closeIdx = findChar(chars, from: i + 2, target: "]") {
                    let id = String(chars[(i + 2)..<closeIdx])
                    if !id.isEmpty && !id.contains(" ") {
                        let safeID = escapeAttr(id)
                        out += "<sup class=\"mp-fn-ref\"><a href=\"#fn-\(safeID)\">\(escapeHTML(id))</a></sup>"
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            // Standard link: `[label](url "title")` or `[label][ref]`
            if c == "[" {
                if let parsed = parseBracketLink(chars, from: i),
                   let (rawURL, title) = parsed.resolvedTarget(using: linkRefs),
                   isSafeURL(rawURL) {
                    let titleAttr = title.map { " title=\"\(escapeAttr($0))\"" } ?? ""
                    out += "<a href=\"\(escapeAttr(rawURL))\"\(titleAttr)>\(parse(parsed.label))</a>"
                    i = parsed.nextIndex
                    continue
                }
            }

            // Autolink `<https://...>` or safe inline HTML tags (`<br>`, `<kbd>`, `<img>`, `<sub>`, `<sup>`, `<mark>`)
            if c == "<" {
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
                }
            }

            // Bare URL autolink (`https://...` or `http://...`)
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

            // Bold + Italic `***...***`
            if (c == "*" || c == "_") && i + 2 < chars.count && chars[i + 1] == c && chars[i + 2] == c {
                let delim = String(repeating: String(c), count: 3)
                if let closeIdx = findClosingDelimiter(chars, from: i + 3, delim: delim) {
                    let inner = String(chars[(i + 3)..<closeIdx])
                    out += "<strong><em>\(parse(inner))</em></strong>"
                    i = closeIdx + 3
                    continue
                }
            }

            // Bold `**...**` or `__...__`
            if (c == "*" || c == "_") && i + 1 < chars.count && chars[i + 1] == c {
                let delim = String(repeating: String(c), count: 2)
                if c == "_" && i > 0 && chars[i - 1].isLetter {
                    // Don't split snake_case identifiers
                } else if let closeIdx = findClosingDelimiter(chars, from: i + 2, delim: delim) {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    out += "<strong>\(parse(inner))</strong>"
                    i = closeIdx + 2
                    continue
                }
            }

            // Strikethrough `~~...~~`
            if c == "~" && i + 1 < chars.count && chars[i + 1] == "~" {
                if let closeIdx = findClosingDelimiter(chars, from: i + 2, delim: "~~") {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    out += "<del>\(parse(inner))</del>"
                    i = closeIdx + 2
                    continue
                }
            }

            // Obsidian highlight `==...==`
            if c == "=" && i + 1 < chars.count && chars[i + 1] == "=" {
                if let closeIdx = findClosingDelimiter(chars, from: i + 2, delim: "==") {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    out += "<mark>\(parse(inner))</mark>"
                    i = closeIdx + 2
                    continue
                }
            }

            // Italic `*...*` or `_..._`
            if c == "*" || c == "_" {
                let intrawordUnderscore = (c == "_") && i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                if !intrawordUnderscore,
                   i + 1 < chars.count,
                   !chars[i + 1].isWhitespace,
                   let closeIdx = findSingleItalicClose(chars, from: i + 1, marker: c) {
                    let inner = String(chars[(i + 1)..<closeIdx])
                    out += "<em>\(parse(inner))</em>"
                    i = closeIdx + 1
                    continue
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

    private func parseBracketLink(_ chars: [Character], from openBracket: Int) -> BracketLink? {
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
        guard i < chars.count && chars[i] == "]" else { return nil }
        let label = String(chars[(openBracket + 1)..<i])
        let afterClose = i + 1

        // Inline link `[label](url "title")`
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

        // Reference link `[label][ref]`
        if afterClose < chars.count && chars[afterClose] == "[" {
            if let refEnd = findChar(chars, from: afterClose + 1, target: "]") {
                let ref = String(chars[(afterClose + 1)..<refEnd])
                let key = ref.isEmpty ? label : ref
                return BracketLink(label: label, inlineTarget: nil, refKey: key, nextIndex: refEnd + 1)
            }
        }

        // Shortcut reference link `[label]`
        if linkRefs[label.lowercased()] != nil {
            return BracketLink(label: label, inlineTarget: nil, refKey: label, nextIndex: afterClose)
        }

        return nil
    }

    private func isSafeURL(_ url: String) -> Bool {
        let lower = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:") || lower.hasPrefix("data:text/html") {
            return false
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
                // Skip double delimiter `**`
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

    // Angle-bracketed URL `<path with spaces.png> "title"`
    if trimmed.hasPrefix("<"), let closeIdx = trimmed.firstIndex(of: ">") {
        let url = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
        let rest = String(trimmed[trimmed.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
        return (url, extractTitle(rest))
    }

    // Split on first whitespace outside parentheses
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
