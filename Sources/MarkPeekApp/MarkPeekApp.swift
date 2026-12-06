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

private final class MainWindowController: NSWindowController {
    private let extensionBundleID = "com.markpeek.app.preview"
    private var config = MarkPeekConfig.load()
    private var previewFileURL: URL?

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
        renderPreview()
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

        // Header
        let title = NSTextField(labelWithString: "MarkPeek")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: "Instant Markdown Quick Look for Finder Spacebar. Quit this window once enabled — zero menu bar clutter.")
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)
        stack.addArrangedSubview(makeDivider())

        // Extension Status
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

        // Rendering Settings
        stack.addArrangedSubview(makeSectionHeader("RENDERING & IMAGES"))

        for cb in [localImagesCheckbox, remoteImagesCheckbox, frontmatterCheckbox, statsCheckbox] {
            cb.target = self
            cb.action = #selector(onSettingChanged)
            stack.addArrangedSubview(cb)
        }

        let imgNote = NSTextField(wrappingLabelWithString: "Local images load automatically from sibling and Obsidian folders. macOS may prompt once when reading protected folders like Documents or Desktop.")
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

        // Test File Section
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
        let wv = DropTargetWebView(frame: .zero, configuration: wvConfig)
        wv.setValue(false, forKey: "drawsBackground")
        wv.onFileDrop = { [weak self] url in
            self?.previewFileURL = url
            self?.sampleButton.isHidden = false
            self?.renderPreview()
        }
        webView = wv
        return wv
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
        try? config.save()
        renderPreview()
    }

    private func renderPreview() {
        let renderer = MarkdownRenderer(config: config)
        let html: String
        if let url = previewFileURL,
           let content = try? String(contentsOf: url, encoding: .utf8) {
            html = renderer.render(
                markdown: content,
                fileName: url.lastPathComponent,
                baseDirectory: url.deletingLastPathComponent(),
                embedMode: .dataURI
            ).html
        } else {
            html = renderer.render(
                markdown: Self.sampleMarkdown,
                fileName: "README.md",
                baseDirectory: nil,
                embedMode: .dataURI
            ).html
        }
        webView.loadHTMLString(html, baseURL: nil)
    }

    @objc private func onEnableAndRefresh() {
        if let plugInsURL = Bundle.main.builtInPlugInsURL {
            let appexURL = plugInsURL.appendingPathComponent("MarkPeekPreview.appex")
            if FileManager.default.fileExists(atPath: appexURL.path) {
                _ = runTool("/usr/bin/pluginkit", arguments: ["-a", appexURL.path])
            }
        }
        _ = runTool("/usr/bin/pluginkit", arguments: ["-e", "use", "-i", extensionBundleID])
        _ = runTool("/usr/bin/qlmanage", arguments: ["-r"])
        _ = runTool("/usr/bin/qlmanage", arguments: ["-r", "cache"])
        refreshExtensionStatus()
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
            renderPreview()
        }
    }

    @objc private func onResetSample() {
        previewFileURL = nil
        sampleButton.isHidden = true
        renderPreview()
    }

    private func refreshExtensionStatus() {
        let output = runTool("/usr/bin/pluginkit", arguments: ["-m", "-v", "-i", extensionBundleID])
        if output.contains("+\t\(extensionBundleID)") || output.contains("+ \(extensionBundleID)") {
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusLabel.stringValue = "Active in Quick Look"
            statusDetail.stringValue = "Press Spacebar on any .md file in Finder. You can close this window."
        } else if output.contains(extensionBundleID) {
            statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            statusLabel.stringValue = "Registered (Disabled)"
            statusDetail.stringValue = "Click Enable & Refresh, or toggle MarkPeek Quick Look on in System Settings → Login Items & Extensions → Quick Look."
        } else {
            statusDot.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
            statusLabel.stringValue = "Not Registered Yet"
            statusDetail.stringValue = "Make sure MarkPeek.app is in /Applications, then click Enable & Refresh."
        }
    }

    private func runTool(_ path: String, arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        } catch {
            return ""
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
    - [x] YAML / TOML frontmatter card
    - [x] GitHub alerts & Obsidian [[wikilinks]]
    - [x] Local relative & Obsidian image attachments
    - [ ] Zero Electron, zero menu bar icons

    ### Code & Diff Highlighting

    ```swift
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let renderer = MarkdownRenderer(config: .load())
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 860, height: 1000)) { _ in
            Data(renderer.render(markdown: source).html.utf8)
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
