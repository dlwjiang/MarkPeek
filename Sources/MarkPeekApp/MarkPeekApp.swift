import AppKit
import UniformTypeIdentifiers
import WebKit

@main
final class MarkPeekAppMain: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = MarkPeekAppMain()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        let wc = MainWindowController()
        wc.showWindow(nil)
        wc.window?.center()
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        windowController = wc
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Quit MarkPeek",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(
            withTitle: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenuItem.submenu = fileMenu
        NSApp.mainMenu = mainMenu
    }
}

private final class DropTargetWebView: WKWebView {
    var onFileDrop: ((URL) -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractFileURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = extractFileURL(from: sender) else { return false }
        onFileDrop?(url)
        return true
    }

    private func extractFileURL(from info: NSDraggingInfo) -> URL? {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return nil }
        return items.first
    }
}

private final class MainWindowController: NSWindowController, WKNavigationDelegate {
    private let extensionBundleID = "com.markpeek.app.preview"
    private let renderQueue = DispatchQueue(label: "com.markpeek.app.render", qos: .userInitiated)
    private let toolQueue = DispatchQueue(label: "com.markpeek.app.tools", qos: .utility)

    private var config = MarkPeekConfig.load()
    private var previewFileURL: URL?
    private var renderGeneration = 0

    private let statusDot = NSView()
    private let statusLabel = NSTextField(labelWithString: "Checking…")
    private let statusDetail = NSTextField(wrappingLabelWithString: "")

    private let localImagesCheckbox = NSButton(checkboxWithTitle: "Local images (relative & Obsidian)", target: nil, action: nil)
    private let remoteImagesCheckbox = NSButton(checkboxWithTitle: "Remote images (HTTPS, 1.5s timeout)", target: nil, action: nil)
    private let frontmatterCheckbox = NSButton(checkboxWithTitle: "Show YAML / TOML frontmatter", target: nil, action: nil)
    private let statsCheckbox = NSButton(checkboxWithTitle: "Show file & reading stats", target: nil, action: nil)
    private let fontSizeLabel = NSTextField(labelWithString: "")
    private let fontSizeStepper = NSStepper()
    private let sampleButton = NSButton(title: "Reset to Sample", target: nil, action: nil)

    private var webView: DropTargetWebView!

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MarkPeek"
        window.minSize = NSSize(width: 780, height: 520)
        self.init(window: window)
        buildUI()
        syncControlsFromConfig()
        refreshExtensionStatus()
        scheduleRender()
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(split)

        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            split.topAnchor.constraint(equalTo: contentView.topAnchor),
            split.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])

        let sidebar = buildSidebar()
        let previewContainer = buildPreviewPane()

        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(previewContainer)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setPosition(300, ofDividerAt: 0)
    }

    private func buildSidebar() -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .windowBackgroundColor
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 275).isActive = true
        scroll.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 18, bottom: 20, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let docView = FlippedView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(stack)

        scroll.documentView = docView
        NSLayoutConstraint.activate([
            docView.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: docView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: docView.bottomAnchor),
        ])

        let title = NSTextField(labelWithString: "MarkPeek")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: "Instant Markdown Quick Look for Finder Spacebar. Quit this window once enabled — zero menu bar clutter.")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)
        stack.addArrangedSubview(makeDivider())

        stack.addArrangedSubview(makeSectionHeader("EXTENSION STATUS"))

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4.5
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.widthAnchor.constraint(equalToConstant: 9).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 9).isActive = true

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        let statusRow = NSStackView(views: [statusDot, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        stack.addArrangedSubview(statusRow)

        statusDetail.font = .systemFont(ofSize: 11.5)
        statusDetail.textColor = .secondaryLabelColor
        stack.addArrangedSubview(statusDetail)

        let enableBtn = NSButton(title: "Enable & Refresh", target: self, action: #selector(onEnableAndRefresh))
        enableBtn.bezelStyle = .rounded
        enableBtn.keyEquivalent = "\r"
        let settingsBtn = NSButton(title: "System Settings…", target: self, action: #selector(onOpenSettings))
        settingsBtn.bezelStyle = .rounded
        let btnRow = NSStackView(views: [enableBtn, settingsBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        stack.addArrangedSubview(btnRow)
        stack.addArrangedSubview(makeDivider())

        stack.addArrangedSubview(makeSectionHeader("RENDERING & IMAGES"))

        for cb in [localImagesCheckbox, remoteImagesCheckbox, frontmatterCheckbox, statsCheckbox] {
            cb.target = self
            cb.action = #selector(onSettingChanged)
            stack.addArrangedSubview(cb)
        }

        let imgNote = NSTextField(wrappingLabelWithString: "Local images are downsampled to preview resolution automatically. macOS may prompt once for protected folders like Documents or Desktop.")
        imgNote.font = .systemFont(ofSize: 11)
        imgNote.textColor = .secondaryLabelColor
        stack.addArrangedSubview(imgNote)

        fontSizeStepper.minValue = 12
        fontSizeStepper.maxValue = 20
        fontSizeStepper.increment = 1
        fontSizeStepper.valueWraps = false
        fontSizeStepper.target = self
        fontSizeStepper.action = #selector(onFontSizeChanged)

        let fontRow = NSStackView(views: [NSTextField(labelWithString: "Font size:"), fontSizeLabel, fontSizeStepper])
        fontRow.orientation = .horizontal
        fontRow.alignment = .centerY
        fontRow.spacing = 8
        fontSizeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        stack.addArrangedSubview(fontRow)
        stack.addArrangedSubview(makeDivider())

        stack.addArrangedSubview(makeSectionHeader("TEST PREVIEW"))
        let chooseBtn = NSButton(title: "Choose .md File…", target: self, action: #selector(onChooseFile))
        chooseBtn.bezelStyle = .rounded
        sampleButton.bezelStyle = .rounded
        sampleButton.target = self
        sampleButton.action = #selector(onResetSample)
        sampleButton.isHidden = true

        let testRow = NSStackView(views: [chooseBtn, sampleButton])
        testRow.orientation = .horizontal
        testRow.spacing = 8
        stack.addArrangedSubview(testRow)

        let dropHint = NSTextField(wrappingLabelWithString: "Or drag any .md file onto the preview pane to inspect how it renders.")
        dropHint.font = .systemFont(ofSize: 11.5)
        dropHint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(dropHint)

        for view in [subtitle, statusDetail, imgNote, dropHint] {
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        return scroll
    }

    private func buildPreviewPane() -> NSView {
        let wvConfig = WKWebViewConfiguration()
        wvConfig.defaultWebpagePreferences.allowsContentJavaScript = false
        let wv = DropTargetWebView(frame: .zero, configuration: wvConfig)
        wv.navigationDelegate = self
        wv.setValue(false, forKey: "drawsBackground")
        wv.onFileDrop = { [weak self] url in
            self?.previewFileURL = url
            self?.sampleButton.isHidden = false
            self?.scheduleRender()
        }
        webView = wv
        return wv
    }

    // Restrict host WebView navigation: allow initial HTML load & in-page anchors; open external HTTP(S) links in browser.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .other {
            decisionHandler(.allow)
            return
        }
        if let url = navigationAction.request.url {
            if url.scheme == "about" || url.fragment != nil && url.scheme == nil {
                decisionHandler(.allow)
                return
            }
            if url.scheme == "https" || url.scheme == "http" || url.scheme == "mailto" {
                NSWorkspace.shared.open(url)
            }
        }
        decisionHandler(.cancel)
    }

    private func makeSectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        return label
    }

    private func makeDivider() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func syncControlsFromConfig() {
        localImagesCheckbox.state = config.loadLocalImages ? .on : .off
        remoteImagesCheckbox.state = config.loadRemoteImages ? .on : .off
        frontmatterCheckbox.state = config.showFrontmatter ? .on : .off
        statsCheckbox.state = config.showDocumentStats ? .on : .off
        fontSizeStepper.integerValue = config.fontSize
        fontSizeLabel.stringValue = "\(config.fontSize) pt"
    }

    @objc private func onSettingChanged() {
        config.loadLocalImages = localImagesCheckbox.state == .on
        config.loadRemoteImages = remoteImagesCheckbox.state == .on
        config.showFrontmatter = frontmatterCheckbox.state == .on
        config.showDocumentStats = statsCheckbox.state == .on
        persistAndRender()
    }

    @objc private func onFontSizeChanged() {
        config.fontSize = fontSizeStepper.integerValue
        fontSizeLabel.stringValue = "\(config.fontSize) pt"
        persistAndRender()
    }

    private func persistAndRender() {
        let snapshot = config
        toolQueue.async {
            try? snapshot.save()
        }
        scheduleRender()
    }

    private func scheduleRender() {
        renderGeneration += 1
        let gen = renderGeneration
        let snapshotConfig = config
        let fileURL = previewFileURL

        renderQueue.async { [weak self] in
            let renderer = MarkdownRenderer(config: snapshotConfig)
            let html: String

            if let url = fileURL {
                do {
                    let loaded = try DocumentLoader.load(from: url)
                    let notice: String? = loaded.wasTruncated
                        ? "Showing the first \(loaded.maxBytes / (1024 * 1024)) MB of \(url.lastPathComponent)."
                        : nil
                    html = renderer.render(
                        markdown: loaded.text,
                        fileName: url.lastPathComponent,
                        baseDirectory: url.deletingLastPathComponent(),
                        embedMode: .dataURI,
                        inputTruncationNotice: notice,
                        retainBodyHTML: false
                    ).html
                } catch {
                    let errorMD = "> [!CAUTION] Could not read file\n> Failed to open `\(url.lastPathComponent)`: \(error.localizedDescription)\n"
                    html = renderer.render(
                        markdown: errorMD,
                        fileName: url.lastPathComponent,
                        baseDirectory: nil,
                        embedMode: .dataURI,
                        retainBodyHTML: false
                    ).html
                }
            } else {
                html = renderer.render(
                    markdown: Self.sampleMarkdown,
                    fileName: "README.md",
                    baseDirectory: nil,
                    embedMode: .dataURI,
                    retainBodyHTML: false
                ).html
            }

            DispatchQueue.main.async {
                guard let self, self.renderGeneration == gen else { return }
                self.webView.loadHTMLString(html, baseURL: nil)
            }
        }
    }

    @objc private func onEnableAndRefresh() {
        statusLabel.stringValue = "Updating…"
        let bundleID = extensionBundleID
        let appexPath = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent("MarkPeekPreview.appex").path

        toolQueue.async { [weak self] in
            guard let self else { return }
            if let appexPath, FileManager.default.fileExists(atPath: appexPath) {
                _ = self.runTool("/usr/bin/pluginkit", arguments: ["-a", appexPath])
            }
            _ = self.runTool("/usr/bin/pluginkit", arguments: ["-e", "use", "-i", bundleID])
            _ = self.runTool("/usr/bin/qlmanage", arguments: ["-r"])
            _ = self.runTool("/usr/bin/qlmanage", arguments: ["-r", "cache"])
            DispatchQueue.main.async {
                self.refreshExtensionStatus()
            }
        }
    }

    @objc private func onOpenSettings() {
        for raw in [
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
        ] {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    @objc private func onChooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            previewFileURL = url
            sampleButton.isHidden = false
            scheduleRender()
        }
    }

    @objc private func onResetSample() {
        previewFileURL = nil
        sampleButton.isHidden = true
        scheduleRender()
    }

    private func refreshExtensionStatus() {
        let bundleID = extensionBundleID
        toolQueue.async { [weak self] in
            guard let self else { return }
            let result = self.runTool("/usr/bin/pluginkit", arguments: ["-m", "-v", "-i", bundleID])
            let parsed = PluginStatusParser.parse(output: result.output, exitCode: result.exitCode, bundleID: bundleID)
            DispatchQueue.main.async {
                self.applyExtensionStatus(parsed)
            }
        }
    }

    private func applyExtensionStatus(_ status: PluginRegistrationStatus) {
        switch status {
        case .enabled(let path):
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "Enabled in Quick Look"
            let pathNote = path.map { " (\($0.hasPrefix("/Applications/") ? "/Applications" : "custom path"))" } ?? ""
            statusDetail.stringValue = "Press Spacebar on a .md file in Finder to verify\(pathNote). You can close this window."
        case .defaultState:
            statusDot.layer?.backgroundColor = NSColor.systemBlue.cgColor
            statusLabel.stringValue = "Registered (Default)"
            statusDetail.stringValue = "Click Enable & Refresh to explicitly elect MarkPeek in Quick Look."
        case .disabled:
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = "Registered (Disabled)"
            statusDetail.stringValue = "Click Enable & Refresh, or toggle MarkPeek Quick Look on in System Settings → Login Items & Extensions → Quick Look."
        case .notRegistered:
            statusDot.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
            statusLabel.stringValue = "Not Registered Yet"
            statusDetail.stringValue = "Install MarkPeek.app into /Applications, then click Enable & Refresh."
        case .queryFailed(let err):
            statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
            statusLabel.stringValue = "Status Check Failed"
            statusDetail.stringValue = err
        }
    }

    private func runTool(_ path: String, arguments: [String]) -> (output: String, exitCode: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            // Drain pipe BEFORE waitUntilExit to avoid pipe buffer deadlocks.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(data: data, encoding: .utf8) ?? "", process.terminationStatus)
        } catch {
            return (error.localizedDescription, -1)
        }
    }

    private static let sampleMarkdown = """
    ---
    title: MarkPeek Preview
    author: Built natively in Swift
    tags: [macos, quick-look, markdown]
    ---

    # MarkPeek

    Press <kbd>Space</kbd> on any `.md` file in Finder for an ==instant==, zero-JS Markdown preview with automatic Light & Dark mode.

    > [!TIP] Zero background clutter
    > Once registered, quit this window. macOS spawns the preview extension only when you hit Spacebar and stops it immediately after.

    ## Features at a Glance

    - [x] Pure-Swift GFM parser + syntax highlighting
    - [x] YAML / TOML frontmatter bar
    - [x] GitHub alerts & Obsidian [[wikilinks]]
    - [x] Automatic ImageIO-downsampled local images
    - [ ] Zero Electron, zero menu bar icons

    ### Code & Diff Highlighting

    ```swift
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 860, height: 1000)) { _ in
            let loaded = try DocumentLoader.load(from: request.fileURL)
            return Data(MarkdownRenderer(config: .load()).render(markdown: loaded.text).html.utf8)
        }
    }
    ```

    ```diff
    - Slow WebView + JS bundle cold start
    + Pure Swift HTML reply rendered in < 5 ms
    ```

    ### Tables

    | Feature | MarkPeek | Legacy Plugins |
    | :--- | :---: | ---: |
    | Cold start | **< 5 ms** | 300–800 ms |
    | Menu bar icon | None | Often |
    | Dark mode flash | Never | Common |

    > "Simplicity is prerequisite for reliability." — Edsger W. Dijkstra
    """
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
