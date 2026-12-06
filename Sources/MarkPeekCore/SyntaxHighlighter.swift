import Foundation

/// Lightweight, zero-dependency pure-Swift syntax highlighter designed for <1ms Quick Look rendering.
public enum SyntaxHighlighter {
    private struct LanguageSpec {
        let keywords: Set<String>
        let types: Set<String>
        let lineComment: String?
        let supportsBlockComment: Bool
        let supportsHashComment: Bool
        let supportsBacktickString: Bool
        let supportsSingleQuoteString: Bool
    }

    public static func highlight(code: String, language rawLanguage: String) -> String {
        let lang = rawLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lang.isEmpty {
            return escapeHTML(code)
        }
        if lang == "diff" || lang == "patch" {
            return highlightDiff(code)
        }
        if lang == "json" || lang == "jsonc" {
            return highlightJSON(code)
        }
        if lang == "yaml" || lang == "yml" {
            return highlightYAML(code)
        }
        if lang == "html" || lang == "xml" || lang == "svg" {
            return highlightMarkup(code)
        }
        guard let spec = specForLanguage(lang) else {
            return escapeHTML(code)
        }
        return tokenizeCode(code, spec: spec)
    }

    private static func highlightDiff(_ code: String) -> String {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { rawLine -> String in
            let line = String(rawLine)
            let escaped = escapeHTML(line)
            if line.hasPrefix("+++") || line.hasPrefix("---") {
                return "<span class=\"tok-diff-meta\">\(escaped)</span>"
            } else if line.hasPrefix("@@") {
                return "<span class=\"tok-diff-hunk\">\(escaped)</span>"
            } else if line.hasPrefix("+") {
                return "<span class=\"tok-diff-add\">\(escaped)</span>"
            } else if line.hasPrefix("-") {
                return "<span class=\"tok-diff-del\">\(escaped)</span>"
            }
            return escaped
        }.joined(separator: "\n")
    }

    private static func highlightYAML(_ code: String) -> String {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { rawLine -> String in
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                return "<span class=\"tok-com\">\(escapeHTML(line))</span>"
            }
            if let colonIdx = line.firstIndex(of: ":") {
                let afterColon = line.index(after: colonIdx)
                let isKeyValue = afterColon == line.endIndex || line[afterColon] == " " || line[afterColon] == "\t"
                if isKeyValue {
                    let keyPart = String(line[..<colonIdx])
                    let rest = String(line[afterColon...])
                    let valueTrimmed = rest.trimmingCharacters(in: .whitespaces)
                    let styledValue: String
                    if valueTrimmed.hasPrefix("\"") || valueTrimmed.hasPrefix("'") {
                        styledValue = "<span class=\"tok-str\">\(escapeHTML(rest))</span>"
                    } else if ["true", "false", "null", "~"].contains(valueTrimmed.lowercased()) {
                        styledValue = "<span class=\"tok-kw\">\(escapeHTML(rest))</span>"
                    } else if Double(valueTrimmed) != nil {
                        styledValue = "<span class=\"tok-num\">\(escapeHTML(rest))</span>"
                    } else {
                        styledValue = escapeHTML(rest)
                    }
                    return "<span class=\"tok-prop\">\(escapeHTML(keyPart))</span>:\(styledValue)"
                }
            }
            return escapeHTML(line)
        }.joined(separator: "\n")
    }

    private static func highlightJSON(_ code: String) -> String {
        let chars = Array(code)
        var i = 0
        var out = ""
        out.reserveCapacity(code.count * 2)

        while i < chars.count {
            let c = chars[i]
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                let start = i
                while i < chars.count && chars[i] != "\n" { i += 1 }
                out += "<span class=\"tok-com\">\(escapeHTML(String(chars[start..<i])))</span>"
            } else if c == "\"" {
                let start = i
                i += 1
                while i < chars.count {
                    if chars[i] == "\\" && i + 1 < chars.count {
                        i += 2
                    } else if chars[i] == "\"" {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                let token = String(chars[start..<i])
                // Look ahead for colon to distinguish object keys
                var j = i
                while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
                let cls = (j < chars.count && chars[j] == ":") ? "tok-prop" : "tok-str"
                out += "<span class=\"\(cls)\">\(escapeHTML(token))</span>"
            } else if c.isNumber || (c == "-" && i + 1 < chars.count && chars[i + 1].isNumber) {
                let start = i
                i += 1
                while i < chars.count && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E" || chars[i] == "+" || chars[i] == "-") {
                    i += 1
                }
                out += "<span class=\"tok-num\">\(escapeHTML(String(chars[start..<i])))</span>"
            } else if c.isLetter {
                let start = i
                while i < chars.count && chars[i].isLetter { i += 1 }
                let word = String(chars[start..<i])
                if word == "true" || word == "false" || word == "null" {
                    out += "<span class=\"tok-kw\">\(word)</span>"
                } else {
                    out += escapeHTML(word)
                }
            } else {
                out += escapeHTML(String(c))
                i += 1
            }
        }
        return out
    }

    private static func highlightMarkup(_ code: String) -> String {
        let chars = Array(code)
        var i = 0
        var out = ""
        out.reserveCapacity(code.count * 2)

        while i < chars.count {
            if chars[i] == "<" {
                // Comment <!-- ... -->
                if i + 3 < chars.count && chars[i + 1] == "!" && chars[i + 2] == "-" && chars[i + 3] == "-" {
                    let start = i
                    i += 4
                    while i + 2 < chars.count && !(chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">") {
                        i += 1
                    }
                    if i + 2 < chars.count { i += 3 } else { i = chars.count }
                    out += "<span class=\"tok-com\">\(escapeHTML(String(chars[start..<i])))</span>"
                    continue
                }
                // Tag
                out += "&lt;"
                i += 1
                if i < chars.count && (chars[i] == "/" || chars[i] == "!" || chars[i] == "?") {
                    out += escapeHTML(String(chars[i]))
                    i += 1
                }
                let tagStart = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "-" || chars[i] == ":") {
                    i += 1
                }
                if i > tagStart {
                    out += "<span class=\"tok-kw\">\(escapeHTML(String(chars[tagStart..<i])))</span>"
                }
                // Attributes until >
                while i < chars.count && chars[i] != ">" {
                    if chars[i] == "\"" || chars[i] == "'" {
                        let quote = chars[i]
                        let sStart = i
                        i += 1
                        while i < chars.count && chars[i] != quote { i += 1 }
                        if i < chars.count { i += 1 }
                        out += "<span class=\"tok-str\">\(escapeHTML(String(chars[sStart..<i])))</span>"
                    } else if chars[i].isLetter || chars[i] == "-" || chars[i] == ":" {
                        let aStart = i
                        while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "-" || chars[i] == ":" || chars[i] == "_") {
                            i += 1
                        }
                        out += "<span class=\"tok-prop\">\(escapeHTML(String(chars[aStart..<i])))</span>"
                    } else {
                        out += escapeHTML(String(chars[i]))
                        i += 1
                    }
                }
                if i < chars.count && chars[i] == ">" {
                    out += "&gt;"
                    i += 1
                }
            } else {
                out += escapeHTML(String(chars[i]))
                i += 1
            }
        }
        return out
    }

    private static func tokenizeCode(_ code: String, spec: LanguageSpec) -> String {
        let chars = Array(code)
        var i = 0
        var out = ""
        out.reserveCapacity(code.count * 2)

        while i < chars.count {
            let c = chars[i]

            // Line comment `//` or `--`
            if let lc = spec.lineComment, matchesPrefix(chars, at: i, prefix: lc) {
                let start = i
                while i < chars.count && chars[i] != "\n" { i += 1 }
                out += "<span class=\"tok-com\">\(escapeHTML(String(chars[start..<i])))</span>"
                continue
            }

            // Hash comment `#`
            if spec.supportsHashComment && c == "#" {
                let start = i
                while i < chars.count && chars[i] != "\n" { i += 1 }
                out += "<span class=\"tok-com\">\(escapeHTML(String(chars[start..<i])))</span>"
                continue
            }

            // Block comment `/* ... */`
            if spec.supportsBlockComment && c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                let start = i
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") {
                    i += 1
                }
                if i + 1 < chars.count { i += 2 } else { i = chars.count }
                out += "<span class=\"tok-com\">\(escapeHTML(String(chars[start..<i])))</span>"
                continue
            }

            // Strings
            if c == "\"" || (spec.supportsSingleQuoteString && c == "'") || (spec.supportsBacktickString && c == "`") {
                let quote = c
                let start = i
                // Triple quotes (Swift/Python)
                if i + 2 < chars.count && chars[i + 1] == quote && chars[i + 2] == quote {
                    i += 3
                    while i + 2 < chars.count && !(chars[i] == quote && chars[i + 1] == quote && chars[i + 2] == quote) {
                        if chars[i] == "\\" && i + 1 < chars.count { i += 2 } else { i += 1 }
                    }
                    if i + 2 < chars.count { i += 3 } else { i = chars.count }
                } else {
                    i += 1
                    while i < chars.count {
                        if chars[i] == "\\" && i + 1 < chars.count {
                            i += 2
                        } else if chars[i] == quote {
                            i += 1
                            break
                        } else if chars[i] == "\n" && quote != "`" {
                            break
                        } else {
                            i += 1
                        }
                    }
                }
                out += "<span class=\"tok-str\">\(escapeHTML(String(chars[start..<i])))</span>"
                continue
            }

            // Decorators / attributes (`@MainActor`, `@property`)
            if c == "@" && i + 1 < chars.count && (chars[i + 1].isLetter || chars[i + 1] == "_") {
                let start = i
                i += 1
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                out += "<span class=\"tok-attr\">\(escapeHTML(String(chars[start..<i])))</span>"
                continue
            }

            // Numbers
            if c.isNumber && (i == 0 || !isIdentChar(chars[i - 1])) {
                let start = i
                i += 1
                while i < chars.count && (chars[i].isHexDigit || chars[i] == "." || chars[i] == "_" || chars[i] == "x" || chars[i] == "X" || chars[i] == "b" || chars[i] == "o") {
                    i += 1
                }
                out += "<span class=\"tok-num\">\(escapeHTML(String(chars[start..<i])))</span>"
                continue
            }

            // Identifiers & Keywords
            if c.isLetter || c == "_" {
                let start = i
                while i < chars.count && isIdentChar(chars[i]) { i += 1 }
                let word = String(chars[start..<i])
                if spec.keywords.contains(word) {
                    out += "<span class=\"tok-kw\">\(escapeHTML(word))</span>"
                } else if spec.types.contains(word) || (word.first?.isUppercase == true && word.count > 1 && word.contains(where: { $0.isLowercase })) {
                    out += "<span class=\"tok-type\">\(escapeHTML(word))</span>"
                } else {
                    out += escapeHTML(word)
                }
                continue
            }

            out += escapeHTML(String(c))
            i += 1
        }

        return out
    }

    private static func isIdentChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    private static func matchesPrefix(_ chars: [Character], at index: Int, prefix: String) -> Bool {
        let p = Array(prefix)
        guard index + p.count <= chars.count else { return false }
        for offset in 0..<p.count {
            if chars[index + offset] != p[offset] { return false }
        }
        return true
    }

    private static func specForLanguage(_ lang: String) -> LanguageSpec? {
        switch lang {
        case "swift":
            return LanguageSpec(
                keywords: ["import", "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "return", "if", "else", "guard", "switch", "case", "default", "for", "while", "repeat", "in", "break", "continue", "do", "try", "catch", "throw", "throws", "async", "await", "actor", "public", "private", "fileprivate", "internal", "open", "static", "final", "override", "mutating", "init", "deinit", "self", "Self", "super", "true", "false", "nil", "where", "as", "is", "some", "any", "typealias", "defer", "weak", "unowned", "inout"],
                types: ["String", "Int", "Double", "Float", "Bool", "Data", "URL", "Array", "Dictionary", "Set", "Optional", "Result", "Error", "Task", "Void", "CGSize", "CGFloat"],
                lineComment: "//",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: false,
                supportsSingleQuoteString: false
            )
        case "python", "py":
            return LanguageSpec(
                keywords: ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "is", "import", "from", "as", "try", "except", "finally", "raise", "with", "yield", "lambda", "pass", "break", "continue", "async", "await", "True", "False", "None", "global", "nonlocal", "del", "assert", "match", "case"],
                types: ["int", "str", "float", "bool", "list", "dict", "set", "tuple", "bytes", "object", "Exception"],
                lineComment: nil,
                supportsBlockComment: false,
                supportsHashComment: true,
                supportsBacktickString: false,
                supportsSingleQuoteString: true
            )
        case "js", "javascript", "ts", "typescript", "jsx", "tsx", "mjs", "cjs":
            return LanguageSpec(
                keywords: ["const", "let", "var", "function", "return", "if", "else", "switch", "case", "default", "for", "while", "do", "of", "in", "break", "continue", "try", "catch", "finally", "throw", "new", "class", "extends", "implements", "interface", "type", "enum", "import", "export", "from", "as", "async", "await", "yield", "typeof", "instanceof", "keyof", "readonly", "public", "private", "protected", "static", "this", "super", "true", "false", "null", "undefined", "void"],
                types: ["string", "number", "boolean", "any", "unknown", "never", "Promise", "Array", "Record", "Map", "Set", "Object", "Error"],
                lineComment: "//",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: true,
                supportsSingleQuoteString: true
            )
        case "rust", "rs":
            return LanguageSpec(
                keywords: ["fn", "let", "mut", "const", "static", "struct", "enum", "trait", "impl", "for", "in", "while", "loop", "if", "else", "match", "return", "break", "continue", "pub", "mod", "use", "crate", "super", "self", "Self", "as", "where", "async", "await", "move", "ref", "type", "unsafe", "extern", "true", "false", "dyn"],
                types: ["String", "str", "Vec", "Option", "Result", "Box", "Arc", "Rc", "HashMap", "i32", "i64", "u32", "u64", "usize", "f32", "f64", "bool"],
                lineComment: "//",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: false,
                supportsSingleQuoteString: false
            )
        case "go", "golang":
            return LanguageSpec(
                keywords: ["package", "import", "func", "var", "const", "type", "struct", "interface", "map", "chan", "go", "defer", "return", "if", "else", "switch", "case", "default", "for", "range", "break", "continue", "select", "fallthrough", "true", "false", "nil", "make", "new", "len", "cap", "append"],
                types: ["string", "int", "int64", "uint", "float64", "bool", "byte", "rune", "error", "any"],
                lineComment: "//",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: true,
                supportsSingleQuoteString: true
            )
        case "c", "cpp", "c++", "cc", "h", "hpp", "objc", "objective-c", "m", "mm", "java", "kotlin", "kt", "csharp", "cs", "c#":
            return LanguageSpec(
                keywords: ["if", "else", "for", "while", "do", "switch", "case", "default", "break", "continue", "return", "struct", "class", "enum", "union", "typedef", "using", "namespace", "template", "typename", "public", "private", "protected", "static", "const", "constexpr", "virtual", "override", "final", "inline", "extern", "auto", "new", "delete", "try", "catch", "throw", "sizeof", "nullptr", "NULL", "true", "false", "void", "include", "define", "val", "var", "fun", "interface", "import", "package", "this", "super"],
                types: ["int", "long", "short", "char", "float", "double", "bool", "size_t", "uint8_t", "uint32_t", "uint64_t", "int64_t", "std", "string", "vector", "NSString", "NSArray", "NSDictionary"],
                lineComment: "//",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: false,
                supportsSingleQuoteString: true
            )
        case "bash", "sh", "zsh", "shell", "fish":
            return LanguageSpec(
                keywords: ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac", "function", "return", "local", "export", "readonly", "unset", "shift", "exit", "echo", "printf", "cd", "pwd", "set", "source", "true", "false"],
                types: [],
                lineComment: nil,
                supportsBlockComment: false,
                supportsHashComment: true,
                supportsBacktickString: true,
                supportsSingleQuoteString: true
            )
        case "sql":
            return LanguageSpec(
                keywords: ["SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "AS", "GROUP", "BY", "ORDER", "ASC", "DESC", "LIMIT", "OFFSET", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "INDEX", "VIEW", "DROP", "ALTER", "ADD", "PRIMARY", "KEY", "FOREIGN", "REFERENCES", "NOT", "NULL", "AND", "OR", "IN", "IS", "LIKE", "BETWEEN", "CASE", "WHEN", "THEN", "ELSE", "END", "DISTINCT", "UNION", "ALL", "WITH", "HAVING", "select", "from", "where", "join", "left", "right", "inner", "on", "as", "group", "by", "order", "limit", "insert", "into", "values", "update", "set", "delete", "create", "table", "not", "null", "and", "or", "in", "is", "distinct", "with"],
                types: ["INT", "INTEGER", "BIGINT", "TEXT", "VARCHAR", "BOOLEAN", "TIMESTAMP", "DATE", "JSONB", "UUID", "FLOAT", "NUMERIC"],
                lineComment: "--",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: true,
                supportsSingleQuoteString: true
            )
        case "css", "scss":
            return LanguageSpec(
                keywords: ["media", "import", "keyframes", "supports", "root", "important", "from", "to", "var", "calc", "min", "max", "clamp"],
                types: [],
                lineComment: "//",
                supportsBlockComment: true,
                supportsHashComment: false,
                supportsBacktickString: false,
                supportsSingleQuoteString: true
            )
        case "toml", "ini":
            return LanguageSpec(
                keywords: ["true", "false"],
                types: [],
                lineComment: nil,
                supportsBlockComment: false,
                supportsHashComment: true,
                supportsBacktickString: false,
                supportsSingleQuoteString: true
            )
        default:
            return nil
        }
    }
}
