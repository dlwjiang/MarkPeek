# MarkPeek

**Instant, native Markdown previews for macOS Quick Look.**

Press <kbd>Space</kbd> on any `.md` file in Finder and read it immediately — crisp native typography, automatic Light & Dark mode, syntax-highlighted code, frontmatter cards, callouts, and downsampled local images. Built in pure Swift with zero external dependencies, zero JavaScript runtime, and zero menu bar clutter.

---

## Why MarkPeek?

| | **MarkPeek** | Typical WebView / JS Plugins |
| :--- | :---: | :---: |
| **Render time (10 KB doc)** | **~2.3 ms** | 300–800 ms |
| **Bundle size** | **~900 KB** | 50–100 MB |
| **Menu bar / background daemon** | None | Often |
| **Dark Mode white flash** | Never | Common |
| **Third-party dependencies** | Zero | Node / JS / cmark bundles |
| **Local relative & Obsidian images** | ImageIO-downsampled (`cid:`) | Often broken or full-res OOM |
| **Adversarial / huge file safety** | Strict memory & linear-time budgets | Easily stalls or gets jetsam-killed |

> [!TIP] Zero background footprint
> macOS requires Quick Look extensions (`.appex`) to live inside a host `.app`. You install `MarkPeek.app` into `/Applications`, enable it once, and quit it. macOS spawns the preview extension on demand only when you press <kbd>Space</kbd> and tears it down right after.

---

## Features

- **Data-based `QLPreviewProvider`** — lazily renders inside `QLPreviewReply`'s data-creation block (`QLIsDataBasedPreview = true`) with native scrolling, text selection, and <kbd>⌘</kbd><kbd>F</kbd> find.
- **Modern Markdown out of the box**
  - GitHub Flavored Markdown: aligned tables (including escaped pipes), task lists, strikethrough, autolinks, deduplicated heading anchors, and footnotes.
  - **YAML & TOML frontmatter** rendered as a compact metadata grid instead of raw `---` lines.
  - **GitHub Alerts & Obsidian Callouts** (`> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, `> [!CAUTION]`).
  - **Obsidian syntax**: `[[wikilinks]]`, `[[target|alias]]`, `==highlights==`, and `![[image.png|300]]`.
- **Pure-Swift syntax & diff highlighting** — Swift, Python, JS/TS/JSX/TSX, Rust, Go, C/C++/ObjC, Java/Kotlin/C#, Bash/Zsh, JSON, YAML, TOML, HTML/XML, CSS, SQL, and `diff`.
- **Smart, memory-safe image handling**
  - **Local images** (`![alt](img/diagram.png)`, `~/path`, `<img src=...>`, and Obsidian `![[pic.png]]` across `assets/`, `images/`, `attachments/`) are inspected and downsampled via Apple **ImageIO** (`CGImageSourceCreateThumbnailAtIndex`, max 1600 px Retina with EXIF orientation applied) before attaching via `QLPreviewReplyAttachment` (`cid:`).
  - **Remote images (`https://`)** are off by default so Spacebar stays instant and offline-private — rendered as a clean placeholder pill with host info, or optionally enabled with HTTPS-only redirect enforcement and a single 1.8 s global deadline.
- **Editorial macOS styling** — `-apple-system` + `SF Mono`, balanced reading width, automatic `prefers-color-scheme` dark/light surfaces, and a quiet file/word-count header.

---

## Engineered for Quick Look's Tight Sandbox & Memory Limits

macOS Quick Look extensions run under strict jetsam memory limits and short preview deadlines. MarkPeek is explicitly hardened against the failure modes that crash or stall typical previewers:

| Hazard | MarkPeek Guard |
| :--- | :--- |
| **Giant PNG/JPEG OOM** *(e.g. 12K×8K ≈ 366 MiB decoded)* | Downsampled directly from the compressed stream via `ImageIO` to ≤1600 px before Quick Look decodes it; capped at **24M decoded pixels**, **12 MiB** attachments, and **24 images/doc** (including `256 KiB` inline `data:image/` cap) |
| **Huge or truncated UTF-8 files** | Bounded `4 MiB` descriptor read trims incomplete trailing UTF-8/UTF-16 byte sequences cleanly and renders the truncation banner outside `<article>` so unclosed code fences never swallow it |
| **Table / HTML expansion bombs** | Enforces matching header/delimiter widths, caps tables at **64 columns / 4,000 cells**, and enforces a live **4 MiB** HTML output budget during emission |
| **Deeply nested / malformed Markdown** | Explicit nesting depth caps (`16` blocks / `12` inline), iterative frontmatter parsing, and safe literal fallbacks for empty `[[]]` / `![[]]` |
| **Quadratic (`O(n²)`) parser stalls** | Single-pass delimiter exhaustion tracking and blank-run jumping keep 24,000 unmatched delimiters under **7 ms** and 5,000 blank list lines under **1 ms** |
| **Unsafe HTML / URLs / TOCTOU reads** | Escapes raw HTML, enforces a normalized URL scheme allowlist (`http`, `https`, `mailto`, relative, `#anchors`), verifies `S_ISREG` via `fstat` on open descriptors, and blocks scriptable SVGs |

---

## Install

Requires macOS 14+ and Xcode Command Line Tools (`swiftc`). Everything compiles locally from source with an ad-hoc inside-out signature — no Gatekeeper quarantine prompts.

```bash
git clone https://github.com/dlwjiang/MarkPeek.git
cd MarkPeek
make install
```

Then select any `.md` file in Finder and press <kbd>Space</kbd>.

### First-Time Activation (if Finder still shows raw text)

Modern macOS sometimes requires explicitly enabling a newly installed Quick Look extension once:

1. Open `/Applications/MarkPeek.app` and click **Enable & Refresh** (or **System Settings…**).
2. Under **System Settings → General → Login Items & Extensions → Quick Look**, toggle **MarkPeek Quick Look** on.
3. Quit `MarkPeek.app` — you don't need to keep it running.

> [!NOTE] Local images in protected folders
> The first time you preview a Markdown file referencing images inside macOS-protected folders (`Documents`, `Desktop`, or `Downloads`), macOS may show a one-time permission prompt for `MarkPeek Quick Look`. Allow it once and local images will load seamlessly afterward.

---

## Configuration

Settings can be adjusted in `MarkPeek.app` (which also includes an off-main-thread drag-and-drop live previewer) or edited directly in `~/.config/markpeek/config.json`:

```json
{
  "fontSize": 15,
  "loadLocalImages": true,
  "loadRemoteImages": false,
  "maxWidth": 780,
  "showDocumentStats": true,
  "showFrontmatter": true
}
```

### Supported File Extensions

`.md` · `.markdown` · `.mdown` · `.mkd` · `.mkdn` · `.mdwn` · `.mdx` · `.rmd` · `.qmd`

---

## Development

```bash
make test       # Run 75 unit, ImageIO downsampling, OOM & scaling tests
make build      # Build & inside-out codesign build/MarkPeek.app
make install    # Build, stage-verify, atomically install to /Applications & register
make uninstall  # Unregister and remove /Applications/MarkPeek.app
make clean      # Remove build artifacts
```

### Project Layout

```text
MarkPeek/
├── Sources/
│   ├── MarkPeekCore/          # Shared pure-Swift engine (zero dependencies)
│   │   ├── MarkdownParser.swift
│   │   ├── SyntaxHighlighter.swift
│   │   ├── ImageResolver.swift
│   │   ├── DocumentLoader.swift
│   │   ├── PluginStatus.swift
│   │   ├── HTMLTheme.swift
│   │   └── Config.swift
│   ├── MarkPeekPreview/       # Quick Look Preview Extension (.appex)
│   │   └── PreviewProvider.swift
│   └── MarkPeekApp/           # Minimal AppKit host app & live previewer
│       └── MarkPeekApp.swift
├── Resources/                 # Info.plists & entitlements
├── Tests/                     # Regression, ImageIO & linear-scaling suite
├── scripts/                   # build.sh, test.sh, install.sh
└── Makefile
```

---

## Troubleshooting

- **Spacebar still shows raw text or a generic file icon**
  Another installed app (e.g., an editor or older Quick Look plugin) may be claiming the `.md` UTI. Check active providers and refresh Quick Look:
  ```bash
  pluginkit -m -v -p com.apple.quicklook.preview
  qlmanage -r && qlmanage -r cache
  ```
  Disable any competing Markdown Quick Look extension in **System Settings → General → Login Items & Extensions → Quick Look**.

- **Previewing a diff or code change**
  ```diff
  - Heavy JS bundle spinning up on every Spacebar press
  + Pure Swift HTML reply rendered in ~2.3 ms
  ```

---

## Roadmap

- [x] Pure-Swift GFM parser, tables, task lists, footnotes
- [x] YAML/TOML frontmatter cards & GitHub/Obsidian callouts
- [x] Pure-Swift syntax & diff highlighting
- [x] ImageIO-downsampled local image embedding via `QLPreviewReplyAttachment`
- [x] Quick Look OOM/jetsam budgets, UTF-8 safe truncation & linear-time hardening
- [ ] Optional Finder Thumbnail Extension (`QLThumbnailProvider`) for rendered `.md` file icons
- [ ] Optional custom CSS override at `~/.config/markpeek/custom.css`
