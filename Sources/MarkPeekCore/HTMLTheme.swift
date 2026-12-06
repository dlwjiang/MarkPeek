import Foundation

public enum HTMLTheme {
    public static func wrapDocument(
        bodyHTML: String,
        title: String,
        fileName: String?,
        frontmatter: [FrontmatterEntry],
        stats: DocumentStats?,
        truncationNotice: String? = nil,
        config: MarkPeekConfig
    ) -> String {
        let metaBarHTML = renderMetaBar(fileName: fileName, stats: stats)
        let frontmatterHTML = renderFrontmatter(frontmatter)
        let noticeHTML = renderTruncationNotice(truncationNotice)

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light dark">
        <title>\(escapeHTML(title))</title>
        <style>
        \(css(fontSize: config.fontSize, maxWidth: config.maxWidth))
        </style>
        </head>
        <body>
          <main class="mp-page">
            \(metaBarHTML)
            \(frontmatterHTML)
            <article class="mp-content">
              \(bodyHTML)
            </article>
            \(noticeHTML)
          </main>
        </body>
        </html>
        """
    }

    private static func renderTruncationNotice(_ notice: String?) -> String {
        guard let notice, !notice.isEmpty else { return "" }
        return """
        <footer class="mp-truncation-banner">
          <span class="mp-callout-icon">ⓘ</span>
          <span>\(escapeHTML(notice))</span>
        </footer>
        """
    }

    private static func renderMetaBar(fileName: String?, stats: DocumentStats?) -> String {
        guard let stats else { return "" }
        let namePart = fileName.map { "<span class=\"mp-meta-file\">\(escapeHTML($0))</span>" } ?? ""
        let wordsLabel = stats.wordCount == 1 ? "1 word" : "\(stats.wordCount.formatted()) words"
        let linesLabel = stats.lineCount == 1 ? "1 line" : "\(stats.lineCount.formatted()) lines"
        let readLabel = "\(stats.readingMinutes) min read"
        return """
        <header class="mp-meta-bar">
          \(namePart)
          <span class="mp-meta-stats">\(wordsLabel) · \(linesLabel) · \(readLabel)</span>
        </header>
        """
    }

    private static func renderFrontmatter(_ entries: [FrontmatterEntry]) -> String {
        guard !entries.isEmpty else { return "" }
        var rows = ""
        for entry in entries {
            rows += """
            <div class="mp-fm-row">
              <span class="mp-fm-key">\(escapeHTML(entry.key))</span>
              <span class="mp-fm-val">\(escapeHTML(entry.value))</span>
            </div>
            """
        }
        return "<section class=\"mp-frontmatter\">\(rows)</section>"
    }

    private static func css(fontSize: Int, maxWidth: Int) -> String {
        let clampedFont = min(max(fontSize, 12), 22)
        let clampedWidth = min(max(maxWidth, 560), 1200)
        return """
        :root {
          color-scheme: light dark;
          --bg: #ffffff;
          --surface: #f6f6f7;
          --surface-2: #efeff1;
          --text: #1c1c1e;
          --text-muted: #636366;
          --text-subtle: #8e8e93;
          --border: rgba(0, 0, 0, 0.09);
          --border-strong: rgba(0, 0, 0, 0.16);
          --link: #0066cc;
          --code-bg: #f5f5f7;
          --inline-code-bg: rgba(0, 0, 0, 0.055);
          --mark-bg: rgba(255, 214, 10, 0.34);
          --wikilink-bg: rgba(0, 102, 204, 0.08);
          --wikilink-fg: #0055b3;

          --callout-note-bg: rgba(0, 102, 204, 0.06);
          --callout-note-border: rgba(0, 102, 204, 0.18);
          --callout-note-fg: #0055b3;

          --callout-tip-bg: rgba(36, 138, 61, 0.06);
          --callout-tip-border: rgba(36, 138, 61, 0.18);
          --callout-tip-fg: #1f7a34;

          --callout-important-bg: rgba(137, 68, 171, 0.06);
          --callout-important-border: rgba(137, 68, 171, 0.18);
          --callout-important-fg: #7a359c;

          --callout-warning-bg: rgba(178, 80, 0, 0.065);
          --callout-warning-border: rgba(178, 80, 0, 0.2);
          --callout-warning-fg: #9a4500;

          --callout-caution-bg: rgba(215, 0, 21, 0.055);
          --callout-caution-border: rgba(215, 0, 21, 0.18);
          --callout-caution-fg: #b80012;

          --tok-kw: #9b2393;
          --tok-type: #0b4f79;
          --tok-str: #c41a16;
          --tok-num: #1c00cf;
          --tok-com: #6c7986;
          --tok-prop: #326d74;
          --tok-attr: #643820;
          --diff-add-bg: rgba(40, 167, 69, 0.14);
          --diff-add-fg: #1b6e2d;
          --diff-del-bg: rgba(215, 58, 73, 0.13);
          --diff-del-fg: #a61d24;
          --diff-hunk-fg: #0055b3;
        }

        @media (prefers-color-scheme: dark) {
          :root {
            --bg: #1c1c1e;
            --surface: #252528;
            --surface-2: #2e2e32;
            --text: #ececef;
            --text-muted: #a1a1a6;
            --text-subtle: #7c7c82;
            --border: rgba(255, 255, 255, 0.1);
            --border-strong: rgba(255, 255, 255, 0.18);
            --link: #5eaaff;
            --code-bg: #242427;
            --inline-code-bg: rgba(255, 255, 255, 0.09);
            --mark-bg: rgba(255, 214, 10, 0.26);
            --wikilink-bg: rgba(94, 170, 255, 0.12);
            --wikilink-fg: #79bbff;

            --callout-note-bg: rgba(94, 170, 255, 0.09);
            --callout-note-border: rgba(94, 170, 255, 0.24);
            --callout-note-fg: #79bbff;

            --callout-tip-bg: rgba(52, 199, 89, 0.09);
            --callout-tip-border: rgba(52, 199, 89, 0.24);
            --callout-tip-fg: #5cd67d;

            --callout-important-bg: rgba(191, 90, 242, 0.1);
            --callout-important-border: rgba(191, 90, 242, 0.24);
            --callout-important-fg: #d58aff;

            --callout-warning-bg: rgba(255, 159, 10, 0.1);
            --callout-warning-border: rgba(255, 159, 10, 0.25);
            --callout-warning-fg: #ffb340;

            --callout-caution-bg: rgba(255, 69, 58, 0.1);
            --callout-caution-border: rgba(255, 69, 58, 0.25);
            --callout-caution-fg: #ff6961;

            --tok-kw: #fc5fa3;
            --tok-type: #5dd8ff;
            --tok-str: #fc6a5d;
            --tok-num: #d0bf69;
            --tok-com: #7f8c98;
            --tok-prop: #67b7a4;
            --tok-attr: #fd8f3f;
            --diff-add-bg: rgba(52, 199, 89, 0.16);
            --diff-add-fg: #7ae292;
            --diff-del-bg: rgba(255, 69, 58, 0.16);
            --diff-del-fg: #ff8a80;
            --diff-hunk-fg: #79bbff;
          }
        }

        * { box-sizing: border-box; }

        html, body {
          margin: 0;
          padding: 0;
          background: var(--bg);
          color: var(--text);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
          font-size: \(clampedFont)px;
          line-height: 1.66;
          -webkit-font-smoothing: antialiased;
          text-rendering: optimizeLegibility;
        }

        .mp-page {
          max-width: \(clampedWidth)px;
          margin: 0 auto;
          padding: 28px 34px 56px;
        }

        .mp-meta-bar {
          display: flex;
          justify-content: space-between;
          align-items: baseline;
          gap: 16px;
          padding-bottom: 12px;
          margin-bottom: 20px;
          border-bottom: 1px solid var(--border);
          font-size: 12px;
          color: var(--text-subtle);
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
        }
        .mp-meta-file {
          color: var(--text-muted);
          font-weight: 500;
          overflow: hidden;
          text-overflow: ellipsis;
          white-space: nowrap;
        }
        .mp-meta-stats {
          flex-shrink: 0;
        }

        .mp-frontmatter {
          display: grid;
          grid-template-columns: auto 1fr;
          gap: 6px 16px;
          padding: 12px 14px;
          margin: 0 0 24px;
          background: var(--surface);
          border: 1px solid var(--border);
          border-radius: 8px;
          font-size: 12.5px;
          line-height: 1.45;
        }
        .mp-fm-row {
          display: contents;
        }
        .mp-fm-key {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          color: var(--text-subtle);
          font-size: 11.5px;
          white-space: nowrap;
        }
        .mp-fm-val {
          color: var(--text);
          word-break: break-word;
        }

        .mp-content > :first-child { margin-top: 0; }
        .mp-content > :last-child { margin-bottom: 0; }

        h1, h2, h3, h4, h5, h6 {
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", sans-serif;
          font-weight: 650;
          letter-spacing: -0.015em;
          line-height: 1.28;
          color: var(--text);
          margin: 1.6em 0 0.55em;
        }
        h1 { font-size: 1.9em; padding-bottom: 0.3em; border-bottom: 1px solid var(--border); }
        h2 { font-size: 1.42em; padding-bottom: 0.25em; border-bottom: 1px solid var(--border); }
        h3 { font-size: 1.18em; }
        h4 { font-size: 1.04em; }
        h5 { font-size: 0.94em; color: var(--text-muted); }
        h6 { font-size: 0.88em; color: var(--text-subtle); text-transform: uppercase; letter-spacing: 0.04em; }

        p { margin: 0 0 1em; }

        a {
          color: var(--link);
          text-decoration: none;
        }
        a:hover { text-decoration: underline; }

        strong { font-weight: 620; }
        del { color: var(--text-muted); }
        mark {
          background: var(--mark-bg);
          color: inherit;
          padding: 0.06em 0.25em;
          border-radius: 3px;
        }
        kbd {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          font-size: 0.82em;
          padding: 1px 5px;
          border-radius: 4px;
          background: var(--surface);
          border: 1px solid var(--border-strong);
          box-shadow: 0 1px 0 var(--border);
        }

        .mp-wikilink {
          background: var(--wikilink-bg);
          color: var(--wikilink-fg);
          padding: 0.06em 0.36em;
          border-radius: 4px;
          font-weight: 500;
        }

        code {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          font-size: 0.87em;
          background: var(--inline-code-bg);
          padding: 0.14em 0.38em;
          border-radius: 4px;
        }

        .mp-code-block {
          position: relative;
          margin: 1.1em 0;
          background: var(--code-bg);
          border: 1px solid var(--border);
          border-radius: 8px;
          overflow: hidden;
        }
        .mp-code-lang {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          font-size: 10.5px;
          text-transform: uppercase;
          letter-spacing: 0.06em;
          color: var(--text-subtle);
          padding: 6px 14px 0;
          user-select: none;
        }
        .mp-code-block pre {
          margin: 0;
          padding: 12px 14px 14px;
          overflow-x: auto;
          line-height: 1.54;
        }
        .mp-code-lang + pre { padding-top: 6px; }
        .mp-code-block pre code {
          background: transparent;
          padding: 0;
          border-radius: 0;
          font-size: 0.86em;
        }

        .tok-kw { color: var(--tok-kw); font-weight: 500; }
        .tok-type { color: var(--tok-type); }
        .tok-str { color: var(--tok-str); }
        .tok-num { color: var(--tok-num); }
        .tok-com { color: var(--tok-com); font-style: italic; }
        .tok-prop { color: var(--tok-prop); }
        .tok-attr { color: var(--tok-attr); }
        .tok-diff-add { display: inline-block; width: 100%; background: var(--diff-add-bg); color: var(--diff-add-fg); }
        .tok-diff-del { display: inline-block; width: 100%; background: var(--diff-del-bg); color: var(--diff-del-fg); }
        .tok-diff-hunk { color: var(--diff-hunk-fg); font-weight: 500; }
        .tok-diff-meta { color: var(--text-muted); font-weight: 500; }

        blockquote {
          margin: 1.1em 0;
          padding: 2px 0 2px 16px;
          color: var(--text-muted);
          border-left: 2px solid var(--border-strong);
        }
        blockquote > :first-child { margin-top: 0; }
        blockquote > :last-child { margin-bottom: 0; }

        .mp-callout {
          margin: 1.1em 0;
          padding: 12px 14px;
          border-radius: 8px;
          border: 1px solid var(--border);
          background: var(--surface);
        }
        .mp-callout-title {
          display: flex;
          align-items: center;
          gap: 7px;
          font-size: 0.88em;
          font-weight: 650;
          margin-bottom: 5px;
        }
        .mp-callout-icon {
          font-size: 0.95em;
          line-height: 1;
        }
        .mp-callout-body > :first-child { margin-top: 0; }
        .mp-callout-body > :last-child { margin-bottom: 0; }

        .mp-callout-note { background: var(--callout-note-bg); border-color: var(--callout-note-border); }
        .mp-callout-note .mp-callout-title { color: var(--callout-note-fg); }
        .mp-callout-tip { background: var(--callout-tip-bg); border-color: var(--callout-tip-border); }
        .mp-callout-tip .mp-callout-title { color: var(--callout-tip-fg); }
        .mp-callout-important { background: var(--callout-important-bg); border-color: var(--callout-important-border); }
        .mp-callout-important .mp-callout-title { color: var(--callout-important-fg); }
        .mp-callout-warning { background: var(--callout-warning-bg); border-color: var(--callout-warning-border); }
        .mp-callout-warning .mp-callout-title { color: var(--callout-warning-fg); }
        .mp-callout-caution { background: var(--callout-caution-bg); border-color: var(--callout-caution-border); }
        .mp-callout-caution .mp-callout-title { color: var(--callout-caution-fg); }

        ul, ol {
          margin: 0.4em 0 1em;
          padding-left: 1.65em;
        }
        li { margin: 0.25em 0; }
        li > ul, li > ol { margin-top: 0.25em; margin-bottom: 0.25em; }

        .mp-task-list {
          list-style: none;
          padding-left: 0.2em;
        }
        .mp-task-item {
          display: flex;
          align-items: baseline;
          gap: 8px;
        }
        .mp-checkbox {
          display: inline-flex;
          align-items: center;
          justify-content: center;
          width: 15px;
          height: 15px;
          flex-shrink: 0;
          border-radius: 4px;
          border: 1.5px solid var(--border-strong);
          font-size: 10px;
          line-height: 1;
          transform: translateY(1px);
          color: #ffffff;
        }
        .mp-checkbox.mp-checked {
          background: var(--link);
          border-color: var(--link);
        }
        .mp-task-done > .mp-task-text {
          color: var(--text-muted);
          text-decoration: line-through;
        }

        .mp-table-wrap {
          margin: 1.15em 0;
          overflow-x: auto;
          border: 1px solid var(--border);
          border-radius: 8px;
        }
        table {
          width: 100%;
          border-collapse: collapse;
          font-size: 0.93em;
        }
        th, td {
          padding: 8px 12px;
          text-align: left;
          border-bottom: 1px solid var(--border);
        }
        th {
          background: var(--surface);
          font-weight: 600;
          color: var(--text);
        }
        tr:last-child td { border-bottom: none; }
        tbody tr:nth-child(even) { background: rgba(128, 128, 128, 0.03); }

        hr {
          border: none;
          border-top: 1px solid var(--border);
          margin: 1.8em 0;
        }

        img {
          display: inline-block;
          max-width: 100%;
          height: auto;
          border-radius: 6px;
          margin: 6px 0;
        }

        .mp-img-placeholder {
          display: inline-flex;
          align-items: center;
          gap: 6px;
          padding: 4px 10px;
          border-radius: 6px;
          background: var(--surface);
          border: 1px dashed var(--border-strong);
          color: var(--text-muted);
          font-size: 0.85em;
          vertical-align: middle;
        }
        .mp-img-icon { color: var(--text-subtle); }
        .mp-img-detail {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          font-size: 0.88em;
          color: var(--text-subtle);
        }

        details {
          margin: 0.8em 0;
          padding: 8px 12px;
          background: var(--surface);
          border: 1px solid var(--border);
          border-radius: 8px;
        }
        summary {
          cursor: pointer;
          font-weight: 550;
        }

        .mp-footnotes {
          margin-top: 2em;
          font-size: 0.88em;
          color: var(--text-muted);
        }
        .mp-footnotes ol { padding-left: 1.3em; }
        .mp-fn-label {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          font-size: 0.85em;
          color: var(--text-subtle);
          margin-right: 4px;
        }
        .mp-fn-ref a {
          font-family: "SF Mono", ui-monospace, Menlo, monospace;
          font-size: 0.78em;
          padding: 0 2px;
        }
        .mp-table-note {
          font-size: 12px;
          color: var(--text-subtle);
          margin-top: -0.6em;
        }
        .mp-truncation-banner {
          display: flex;
          align-items: baseline;
          gap: 8px;
          margin-top: 24px;
          padding: 10px 14px;
          border-radius: 8px;
          background: var(--callout-note-bg);
          border: 1px solid var(--callout-note-border);
          color: var(--callout-note-fg);
          font-size: 12.5px;
          line-height: 1.45;
        }
        """
    }
}
