# MarkPeek

**Instant, native Markdown previews for macOS Quick Look.**

Press <kbd>Space</kbd> on any `.md` file in Finder and read it immediately — clean native typography, automatic Light & Dark mode, syntax-highlighted code, frontmatter cards, callouts, and embedded local images. Built in pure Swift with zero external dependencies, zero JavaScript runtime, and zero menu bar clutter.

---

## Why MarkPeek?

| | **MarkPeek** | Typical WebView / JS Plugins |
| :--- | :---: | :---: |
| **Render time (10 KB doc)** | **~3 ms** | 300–800 ms |
| **Bundle size** | **~720 KB** | 50–100 MB |
| **Menu bar / background daemon** | None | Often |
| **Dark Mode white flash** | Never | Common |
| **Third-party dependencies** | Zero | Node / JS / cmark bundles |
| **Local relative & Obsidian images** | Built-in (`cid:`) | Often broken or manual |

> [!TIP] Zero background footprint
> macOS requires Quick Look extensions (`.appex`) to live inside a host `.app`. You install `MarkPeek.app` into `/Applications`, register it once, and quit it. macOS spins up the preview extension on demand only for the moment you hit <kbd>Space</kbd> and shuts it down right after.

---

## Features

- **Data-based `QLPreviewProvider`** — returns styled HTML directly to macOS Quick Look (`QLIsDataBasedPreview = true`) with native scrolling, text selection, and <kbd>⌘</kbd><kbd>F</kbd> find.
- **Modern Markdown out of the box**
  - GitHub Flavored Markdown: tables with column alignment, escaped pipes, task lists, strikethrough, autolinks, footnotes.
  - **YAML & TOML frontmatter** rendered as a compact metadata grid instead of raw `---` lines.
  - **GitHub Alerts & Obsidian Callouts** (`> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]`, `> [!CAUTION]`).
  - **Obsidian syntax**: `[[wikilinks]]`, `[[target|alias]]`, `==highlights==`, and `![[image.png|300]]`.
- **Pure-Swift syntax & diff highlighting** — Swift, Python, JS/TS/JSX/TSX, Rust, Go, C/C++/ObjC, Java/Kotlin/C#, Bash/Zsh, JSON, YAML, TOML, HTML/XML, CSS, SQL, and `diff`.
- **Smart image handling**
  - **Local images** (`![alt](img/diagram.png)`, `~/path`, `<img src=...>`, and Obsidian `![[pic.png]]` across `assets/`, `images/`, `attachments/`) are embedded via `QLPreviewReplyAttachment` (`cid:`).
  - **Remote images (`https://`)** are off by default so Spacebar stays instant and offline-private — rendered as a clean placeholder pill with host info, or optionally enabled with a 1.5 s timeout.
- **Editorial macOS styling** — `-apple-system` + `SF Mono`, balanced reading width, automatic `prefers-color-scheme` dark/light surfaces, and a quiet file/word-count header.

---

## Install

Requires macOS 14+ and Xcode Command Line Tools (`swiftc`). Everything compiles locally from source with an ad-hoc signature — no Gatekeeper quarantine prompts.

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

Settings can be adjusted in `MarkPeek.app` (which also includes a live drag-and-drop preview pane) or edited directly in `~/.config/markpeek/config.json`:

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
make test       # Run unit tests + 10 KB render benchmark
make build      # Build & inside-out codesign build/MarkPeek.app
make install    # Build, copy to /Applications, register with pluginkit & qlmanage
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
│   │   ├── HTMLTheme.swift
│   │   └── Config.swift
│   ├── MarkPeekPreview/       # Quick Look Preview Extension (.appex)
│   │   └── PreviewProvider.swift
│   └── MarkPeekApp/           # Minimal AppKit host app & live previewer
│       └── MarkPeekApp.swift
├── Resources/                 # Info.plists & entitlements
├── Tests/                     # Unit tests + performance benchmark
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
  + Pure Swift HTML reply rendered in < 5 ms
  ```

---

## Roadmap

- [x] Pure-Swift GFM parser, tables, task lists, footnotes
- [x] YAML/TOML frontmatter cards & GitHub/Obsidian callouts
- [x] Pure-Swift syntax & diff highlighting
- [x] Automatic local image embedding via `QLPreviewReplyAttachment`
- [ ] Optional Finder Thumbnail Extension (`QLThumbnailProvider`) for rendered `.md` file icons
- [ ] Optional custom CSS override at `~/.config/markpeek/custom.css`
