import Foundation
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
        testTablesAndAlignment()
        testTaskListsAndNesting()
        testAlertsAndCallouts()
        testCodeAndDiffHighlighting()
        testLocalImageAttachmentAndFallback()
        testXSSAndSafety()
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

        This has **bold**, *italic*, ***both***, ~~strike~~, ==highlight==, `inline_code`, and `snake_case_name` plus snake_case_var.

        Obsidian [[My Note|Custom Alias]] and [Apple](https://apple.com "Apple Inc") and footnote[^1].

        [^1]: Footnote detail here.
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(rendered.bodyHTML.contains("<h1 id=\"main-title\">Main Title</h1>"), "Expected H1 with slug")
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

        // Tiny valid 1x1 transparent PNG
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

    static func testXSSAndSafety() {
        let md = """
        <script>alert(1)</script>
        [click](javascript:alert(1))
        """
        let rendered = MarkdownRenderer().render(markdown: md)
        expect(!rendered.bodyHTML.contains("<script>"), "Raw <script> tag must be escaped")
        expect(!rendered.bodyHTML.contains("href=\"javascript:"), "javascript: URL must be blocked")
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
