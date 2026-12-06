import Foundation

public struct MarkPeekConfig: Codable, Equatable, Sendable {
    public var loadLocalImages: Bool
    public var loadRemoteImages: Bool
    public var showFrontmatter: Bool
    public var showDocumentStats: Bool
    public var fontSize: Int
    public var maxWidth: Int

    public init(
        loadLocalImages: Bool = true,
        loadRemoteImages: Bool = false,
        showFrontmatter: Bool = true,
        showDocumentStats: Bool = true,
        fontSize: Int = 15,
        maxWidth: Int = 780
    ) {
        self.loadLocalImages = loadLocalImages
        self.loadRemoteImages = loadRemoteImages
        self.showFrontmatter = showFrontmatter
        self.showDocumentStats = showDocumentStats
        self.fontSize = fontSize
        self.maxWidth = maxWidth
    }

    public static let `default` = MarkPeekConfig()

    public static var configFileURL: URL {
        // Use real user home directory even inside sandbox container so both
        // host app and preview extension read the same ~/.config/markpeek/config.json.
        let homePath: String
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            homePath = String(cString: dir)
        } else {
            homePath = NSHomeDirectory()
        }
        return URL(fileURLWithPath: homePath, isDirectory: true)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("markpeek", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public static func load() -> MarkPeekConfig {
        let url = configFileURL
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(MarkPeekConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    public func save() throws {
        let url = Self.configFileURL
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
