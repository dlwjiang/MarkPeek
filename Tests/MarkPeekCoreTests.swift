import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct MarkPeekCoreTests {
    static var failures = 0
    static var passed = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passed += 1
        } else {
            failures += 1
            fputs("FAIL: \(message)\n", stderr)
        }
    }

    static func main() {
        testFrontmatter()
        testHeadingsAndInline()
        testEmptyObsidianLinksAndEmbeds()
        testDeepNestingSafety()
        testSparseTableAndOutputBudget()
        testTablesAndAlignment()
        testTaskListsAndNesting()
        testAlertsAndCallouts()
        testCodeAndDiffHighlighting()
        testLocalImageAttachmentAndFallback()
        testImageIODownsamplingAndInlineBudget()
        testUTF8TruncationSafety()
        testPluginStatusParser()
        testXSSAndLinkAllowlist()
        testLinearScalingOnAdversarialInputs()
        testPerformanceBenchmark()

        print("MarkPeekCoreTests: \(passed) passed, \(failures) failed")
        if failures > 0 {
            exit(1)
        }
    }

    static func testFrontmatter() {
        let md = """
        ---
        title: "Hello MarkPeek"
        tags:
          - swift
          - quicklook
        draft: false
        ---

        # Body Heading
        """
        let rendered = MarkdownRenderer().render(markdown: md, fileName: "note.md")
        expect(rendered.frontmatter.count == 3, "Expected 3 YAML frontmatter entries, got \(rendered.frontmatter.count)")
        expect(rendered.title == "Hello MarkPeek", "Expected frontmatter title")
        expect(rendered.html.contains("mp-frontmatter"), "Expected frontmatter card in HTML")
        expect(rendered.html.contains("swift, quicklook"), "Expected YAML list joined")
        expect(!rendered.bodyHTML.contains("draft: false"), "Frontmatter should not leak into body")

        let tomlMD = """
        +++
        title = "TOML Post"
        author = "David"
        +++

        Paragraph text.
        """
        let tomlRendered = MarkdownRenderer().render(markdown: tomlMD)
        expect(tomlRendered.frontmatter.count == 2, "Expected 2 TOML frontmatter entries")
        expect(tomlRendered.title == "TOML Post", "Expected TOML title")
    }

    static func testHeadingsAndInline() {
        let md = """
        # Main Title
        # Main Title

        This has **bold**, *italic*, ***both***, ~~strike~~, ==highlight==, `inline_code`, and `snake_case_name` plus snake_case_var.

        Obsidian [[My Note|Custom Alias]] and [Apple](https://apple.com "Apple Inc") and footnote[^1].

        [^1]: Footnote detail here.
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("<h1 id=\"main-title\">Main Title</h1>"), "Expected first H1 slug")
        expect(rendered.bodyHTML.contains("<h1 id=\"main-title-2\">Main Title</h1>"), "Expected deduplicated second H1 slug")
        expect(rendered.bodyHTML.contains("<strong>bold</strong>"), "Expected bold")
        expect(rendered.bodyHTML.contains("<em>italic</em>"), "Expected italic")
        expect(rendered.bodyHTML.contains("<strong><em>both</em></strong>"), "Expected bold+italic")
        expect(rendered.bodyHTML.contains("<del>strike</del>"), "Expected strikethrough")
        expect(rendered.bodyHTML.contains("<mark>highlight</mark>"), "Expected highlight")
        expect(rendered.bodyHTML.contains("<code>inline_code</code>"), "Expected inline code")
        expect(rendered.bodyHTML.contains("snake_case_var"), "Should not italicize intraword underscores")
        expect(rendered.bodyHTML.contains("<span class=\"mp-wikilink\">Custom Alias</span>"), "Expected Obsidian wikilink alias")
        expect(rendered.bodyHTML.contains("href=\"https://apple.com\" title=\"Apple Inc\""), "Expected link with title")
        expect(rendered.bodyHTML.contains("id=\"fn-1\""), "Expected footnote section")
    }

    static func testEmptyObsidianLinksAndEmbeds() {
        // P0 regression: must never crash on empty targets or empty aliases
        let md = "Empty [[]] and [[|alias]] and [[Note|]] and ![[]] and ![[|300]] and ![[|]]"
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("[[]]"), "Empty wikilink emitted literally")
        expect(rendered.bodyHTML.contains("[[|alias]]"), "Empty-target wikilink emitted literally")
        expect(rendered.bodyHTML.contains("<span class=\"mp-wikilink\">Note</span>"), "Empty alias falls back to target")
        expect(rendered.bodyHTML.contains("![[]]"), "Empty embed emitted literally")
        expect(rendered.bodyHTML.contains("![[|300]]"), "Empty-target embed emitted literally")
    }

    static func testDeepNestingSafety() {
        // P0 regression: deeply nested blockquotes, lists, links, and frontmatter brackets must not stack overflow
        let deepQuote = String(repeating: "> ", count: 120) + "deep quote"
        let qRendered = MarkdownRenderer().render(markdown: deepQuote)
        expect(qRendered.bodyHTML.contains("deep quote"), "Deep blockquote survived safely")

        var deepList = ""
        for i in 0..<80 {
            deepList += String(repeating: "  ", count: i) + "- item \(i)\n"
        }
        let lRendered = MarkdownRenderer().render(markdown: deepList)
        expect(lRendered.bodyHTML.contains("item 0"), "Deep list survived safely")

        let deepInline = String(repeating: "**", count: 40) + "core" + String(repeating: "**", count: 40)
        let iRendered = MarkdownRenderer().render(markdown: deepInline)
        expect(iRendered.bodyHTML.contains("core"), "Deep inline nesting survived safely")

        let deepFM = "---\nkey: " + String(repeating: "[", count: 500) + "x" + String(repeating: "]", count: 500) + "\n---\nBody"
        let fmRendered = MarkdownRenderer().render(markdown: deepFM)
        expect(fmRendered.bodyHTML.contains("Body"), "Adversarial bracketed frontmatter survived safely")
    }

    static func testSparseTableAndOutputBudget() {
        // P0 regression: mismatched header vs delimiter width must NOT create a sparse rows*cols table bomb
        let mismatched = """
        | a |
        | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
        | x |
        """
        let misRendered = MarkdownRenderer().render(markdown: mismatched)
        expect(!misRendered.bodyHTML.contains("<table>"), "Mismatched header/delimiter width should not render as table")

        // Valid wide table with many rows must cap at maxTableCells cleanly
        let cols = 40
        let header = "| " + (0..<cols).map { "c\($0)" }.joined(separator: " | ") + " |"
        let delim = "| " + (0..<cols).map { _ in "---" }.joined(separator: " | ") + " |"
        let row = "| x |"
        let bigTable = ([header, delim] + Array(repeating: row, count: 300)).joined(separator: "\n")
        let tableRendered = MarkdownRenderer().render(markdown: bigTable)
        expect(tableRendered.bodyHTML.contains("Table truncated"), "Huge table should be truncated at cell budget")

        // Global HTML output byte budget check
        let bigText = String(repeating: "Hello world paragraph line.\n\n", count: 500)
        let capped = MarkdownRenderer().render(markdown: bigText, maxOutputBytes: 4096)
        expect(capped.wasOutputTruncated, "Output budget should trigger truncation flag")
        expect(capped.html.contains("mp-truncation-banner"), "Truncation banner should render outside article")
    }

    static func testTablesAndAlignment() {
        let md = """
        | Name | Count | Notes |
        | :--- | :---: | ---: |
        | Alpha | 10 | `a|b` |
        | Beta | 20 | escaped \\| pipe |
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("<table>"), "Expected table")
        expect(rendered.bodyHTML.contains("text-align: center;"), "Expected center alignment")
        expect(rendered.bodyHTML.contains("text-align: right;"), "Expected right alignment")
        expect(rendered.bodyHTML.contains("<code>a|b</code>"), "Pipe inside inline code should not split table cell")
        expect(rendered.bodyHTML.contains("escaped | pipe"), "Escaped pipe should stay in cell")
    }

    static func testTaskListsAndNesting() {
        let md = """
        - [x] Done task
        - [ ] Open task
          - Nested child
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("mp-task-list"), "Expected task list class")
        expect(rendered.bodyHTML.contains("mp-checked"), "Expected checked box")
        expect(rendered.bodyHTML.contains("Nested child"), "Expected nested child item")
    }

    static func testAlertsAndCallouts() {
        let md = """
        > [!WARNING] Watch out
        > Something important here.
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("mp-callout-warning"), "Expected warning callout")
        expect(rendered.bodyHTML.contains("Watch out"), "Expected custom callout title")
        expect(rendered.bodyHTML.contains("Something important here."), "Expected callout body")
    }

    static func testCodeAndDiffHighlighting() {
        let md = """
        ```swift
        // comment
        let answer = 42
        ```

        ```diff
        - old line
        + new line
        ```
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("tok-com"), "Expected comment highlight")
        expect(rendered.bodyHTML.contains("tok-kw"), "Expected Swift keyword highlight")
        expect(rendered.bodyHTML.contains("tok-num"), "Expected number highlight")
        expect(rendered.bodyHTML.contains("tok-diff-add"), "Expected diff add highlight")
        expect(rendered.bodyHTML.contains("tok-diff-del"), "Expected diff del highlight")
    }

    static func testLocalImageAttachmentAndFallback() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("markpeek-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        let pngData = Data(base64Encoded: pngBase64)!
        let imgURL = tempDir.appendingPathComponent("pixel.png")
        try? pngData.write(to: imgURL)

        let md = """
        ![Tiny PNG](pixel.png)
        ![[pixel.png|240]]
        ![Missing](does-not-exist.png)
        ![Remote](https://example.com/pic.png)
        """
        let rendered = MarkdownRenderer().render(
            markdown: md,
            fileName: "doc.md",
            baseDirectory: tempDir,
            embedMode: .cidAttachment
        )
        expect(rendered.attachments.count == 1, "Expected 1 deduplicated attachment, got \(rendered.attachments.count)")
        expect(rendered.bodyHTML.contains("src=\"cid:img-0\""), "Expected cid:img-0 attachment ref")
        expect(rendered.bodyHTML.contains("240px"), "Expected Obsidian width hint")
        expect(rendered.bodyHTML.contains("mp-img-placeholder"), "Expected fallback placeholder for missing/remote images")
        expect(rendered.bodyHTML.contains("example.com"), "Expected host detail on offline remote placeholder")
    }

    static func testImageIODownsamplingAndInlineBudget() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("markpeek-imgio-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create a real 3200x2000 opaque PNG to verify ImageIO downsampling to <=1600px
        let width = 3200
        let height = 2000
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo)!
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImg = ctx.makeImage()!

        let largeURL = tempDir.appendingPathComponent("huge.png")
        let dest = CGImageDestinationCreateWithURL(largeURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImg, nil)
        CGImageDestinationFinalize(dest)

        let rendered = MarkdownRenderer().render(
            markdown: "![Huge](huge.png)",
            fileName: "doc.md",
            baseDirectory: tempDir,
            embedMode: .cidAttachment
        )
        expect(rendered.attachments.count == 1, "Huge PNG should resolve to 1 downsampled attachment")
        if let att = rendered.attachments.first {
            expect(max(att.pixelWidth, att.pixelHeight) <= 1600, "Expected downsampled max dimension <= 1600, got \(att.pixelWidth)x\(att.pixelHeight)")
            expect(att.contentType == .jpeg, "Opaque downsampled image should re-encode as compact JPEG")
        }

        // Oversized inline data:image/ URI must be rejected by budget
        let hugeInline = "![BigInline](data:image/png;base64," + String(repeating: "A", count: 300_000) + ")"
        let inlineRendered = MarkdownRenderer().render(markdown: hugeInline)
        expect(inlineRendered.bodyHTML.contains("mp-img-placeholder"), "Oversized inline data: URI must be blocked")
    }

    static func testUTF8TruncationSafety() {
        // P0 regression: slicing mid-emoji (4-byte UTF-8 sequence) must not corrupt whole doc as UTF-16!
        let source = "Hello 世界 🌍 trailing text"
        let fullData = Data(source.utf8)
        // Find the byte offset of the 4-byte emoji and cut 2 bytes into it
        let emojiBytes = Data("🌍".utf8)
        let emojiRange = fullData.range(of: emojiBytes)!
        let cutLength = emojiRange.lowerBound + 2

        var slice = fullData.prefix(cutLength)
        let decoded = DocumentLoader.decodeSafely(data: &slice, wasTruncated: true)
        expect(decoded == "Hello 世界 ", "Truncated UTF-8 should cleanly drop only the split emoji, got: \(decoded)")

        // Truncation banner must remain visible even when input ends inside an unclosed code fence
        let unclosedFence = "```swift\nlet x = 1"
        let rendered = MarkdownRenderer().render(
            markdown: unclosedFence,
            inputTruncationNotice: "Showing first 4 MB."
        )
        expect(rendered.html.contains("mp-truncation-banner"), "Truncation banner rendered outside unclosed fence")
        expect(rendered.html.contains("Showing first 4 MB."), "Truncation notice text preserved")
    }

    static func testPluginStatusParser() {
        // P0 regression: macOS 27 `pluginkit -m -v` emits `+` followed by 4 spaces
        let enabledOut = "+    com.markpeek.app.preview(1.0.0)\t1234-UUID\t2026-12-06\t/Applications/MarkPeek.app/Contents/PlugIns/MarkPeekPreview.appex\n"
        let s1 = PluginStatusParser.parse(output: enabledOut, exitCode: 0, bundleID: "com.markpeek.app.preview")
        expect(s1 == .enabled(path: "/Applications/MarkPeek.app/Contents/PlugIns/MarkPeekPreview.appex"), "Expected .enabled for 4-space pluginkit output, got \(s1)")

        let disabledOut = "-\tcom.markpeek.app.preview(1.0.0)\n"
        let s2 = PluginStatusParser.parse(output: disabledOut, exitCode: 0, bundleID: "com.markpeek.app.preview")
        expect(s2 == .disabled(path: nil), "Expected .disabled")

        let defaultOut = "     com.markpeek.app.preview(1.0.0)\n"
        let s3 = PluginStatusParser.parse(output: defaultOut, exitCode: 0, bundleID: "com.markpeek.app.preview")
        expect(s3 == .defaultState(path: nil), "Expected .defaultState")

        let missingOut = ""
        let s4 = PluginStatusParser.parse(output: missingOut, exitCode: 0, bundleID: "com.markpeek.app.preview")
        expect(s4 == .notRegistered, "Expected .notRegistered")
    }

    static func testXSSAndLinkAllowlist() {
        let md = """
        <script>alert(1)</script>
        [js](javascript:alert(1))
        [file](file:///etc/passwd)
        [ok](https://example.com)
        [anchor](#section)
        [rel](./docs/guide.md)
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(!rendered.bodyHTML.contains("<script>"), "Raw <script> tag must be escaped")
        expect(!rendered.bodyHTML.contains("href=\"javascript:"), "javascript: URL must be blocked")
        expect(!rendered.bodyHTML.contains("href=\"file:"), "file: URL must be blocked by allowlist")
        expect(rendered.bodyHTML.contains("href=\"https://example.com\""), "https: URL allowed")
        expect(rendered.bodyHTML.contains("href=\"#section\""), "Anchor link allowed")
        expect(rendered.bodyHTML.contains("href=\"./docs/guide.md\""), "Relative link allowed")
    }

    static func testLinearScalingOnAdversarialInputs() {
        // P1 regression: unmatched delimiters & long blank runs inside lists must stay near-linear
        let n1 = 3000
        let n2 = 6000
        let adv1 = String(repeating: "* _ ` [ ", count: n1)
        let adv2 = String(repeating: "* _ ` [ ", count: n2)

        let t1Start = CFAbsoluteTimeGetCurrent()
        _ = MarkdownRenderer().render(markdown: adv1)
        let t1 = (CFAbsoluteTimeGetCurrent() - t1Start) * 1000.0

        let t2Start = CFAbsoluteTimeGetCurrent()
        _ = MarkdownRenderer().render(markdown: adv2)
        let t2 = (CFAbsoluteTimeGetCurrent() - t2Start) * 1000.0

        print(String(format: "Adversarial delimiter scaling: n=%d (%.2f ms) -> 2n=%d (%.2f ms)", n1, t1, n2, t2))
        expect(t2 < 60.0, "6000 unmatched delimiters should finish well under 60ms, took \(t2)ms")

        let blankList = "- first\n" + String(repeating: "\n", count: 5000) + "- second\n"
        let blStart = CFAbsoluteTimeGetCurrent()
        let blRendered = MarkdownRenderer().render(markdown: blankList)
        let blMs = (CFAbsoluteTimeGetCurrent() - blStart) * 1000.0
        print(String(format: "Blank-run list scaling (5000 blank lines): %.2f ms", blMs))
        expect(blMs < 30.0, "5000 blank lines in list should finish under 30ms, took \(blMs)ms")
        expect(blRendered.bodyHTML.contains("second"), "Blank-run list still renders second item")
    }

    static func testPerformanceBenchmark() {
        let chunk = """
        ## Section Heading

        Here is a paragraph with **bold**, *italic*, `code`, and [a link](https://example.com).

        ```swift
        func greet(_ name: String) -> String {
            return "Hello, \\(name)!"
        }
        ```

        | Col A | Col B | Col C |
        | :--- | :---: | ---: |
        | 1 | 2 | 3 |

        """
        let bigDoc = String(repeating: chunk, count: 40)
        let start = CFAbsoluteTimeGetCurrent()
        let rendered = MarkdownRenderer().render(markdown: bigDoc, fileName: "large.md")
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        expect(!rendered.html.isEmpty, "Large doc rendered")
        print(String(format: "Benchmark: %d chars rendered in %.2f ms", bigDoc.count, elapsedMs))
        expect(elapsedMs < 100.0, "Expected render well under 100ms, took \(elapsedMs)ms")
    }
}
