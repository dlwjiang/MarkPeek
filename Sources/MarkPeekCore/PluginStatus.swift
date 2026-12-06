import Foundation

public enum PluginRegistrationStatus: Equatable, Sendable {
    case enabled(path: String?)
    case defaultState(path: String?)
    case disabled(path: String?)
    case notRegistered
    case queryFailed(String)
}

public enum PluginStatusParser {
    /// Parses `pluginkit -m -v -i <bundleID>` output reliably across macOS versions
    /// (e.g., `+    com.markpeek.app.preview(1.0.0)\tUUID\tDATE\t/Applications/...`).
    public static func parse(output: String, exitCode: Int32, bundleID: String) -> PluginRegistrationStatus {
        guard exitCode == 0 else {
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return .queryFailed(trimmed.isEmpty ? "pluginkit exited with code \(exitCode)" : trimmed)
        }

        let lines = output.split(whereSeparator: \.isNewline)
        for rawLine in lines {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let marker: Character?
            let rest: String
            if let first = trimmed.first, first == "+" || first == "-" || first == "!" || first == "=" {
                marker = first
                rest = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            } else {
                marker = nil
                rest = trimmed
            }

            // First token is `<bundleID>` or `<bundleID>(<version>)`
            let firstToken = rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            let idMatches = firstToken == bundleID || firstToken.hasPrefix(bundleID + "(")
            guard idMatches else { continue }

            // Extract path if present in `-v` output (tab/space-separated field starting with `/`)
            let path = rest
                .split(whereSeparator: { $0 == "\t" || $0 == " " })
                .map(String.init)
                .first(where: { $0.hasPrefix("/") })

            switch marker {
            case "+":
                return .enabled(path: path)
            case "-":
                return .disabled(path: path)
            case "!":
                return .queryFailed("Extension flagged by pluginkit (!)")
            default:
                return .defaultState(path: path)
            }
        }

        return .notRegistered
    }
}
