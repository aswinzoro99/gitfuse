import AppKit

/// Light syntax colouring for diff lines, one line at a time (a diff shows fragments, so no multi-line state):
/// keywords, strings, numbers and comments, picked by file extension. Colours follow the system palette, so they
/// work in light and dark mode.
enum DiffSyntax {
    enum Language {
        /// Swift, Kotlin, Java, Dart, JS/TS, Go, Rust, C family, C#, Groovy/Gradle, Scala.
        case cLike
        /// Python, Ruby, shell, YAML, TOML, properties: `#` comments.
        case hashComment
        case json
        /// XML, HTML, plist, SVG.
        case markup
    }

    static func language(forFileName name: String?) -> Language? {
        guard let name else { return nil }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "kt", "kts", "java", "dart", "js", "jsx", "ts", "tsx", "mjs", "go", "rs", "c", "h", "m", "mm", "cpp", "cc", "hpp",
             "cs", "gradle", "groovy", "scala", "php": return .cLike
        case "py", "rb", "sh", "zsh", "bash", "yaml", "yml", "toml", "properties", "cfg", "conf", "rake": return .hashComment
        case "json", "arb": return .json
        case "xml", "html", "htm", "plist", "svg", "storyboard", "xib": return .markup
        default: return name.hasSuffix("Podfile") || name.hasSuffix("Gemfile") || name.hasSuffix("Fastfile") ? .hashComment : nil
        }
    }

    private static let keywords: Set<String> = [
        // Shared across the C family and friends; a word is coloured if any of these languages uses it as a keyword.
        "abstract", "actor", "as", "async", "await", "break", "case", "catch", "class", "companion", "const", "continue", "data",
        "def", "default", "defer", "do", "else", "enum", "export", "extends", "extension", "false", "final", "finally", "for",
        "fun", "func", "function", "get", "guard", "if", "implements", "import", "in", "init", "inout", "interface", "internal",
        "is", "late", "let", "mixin", "mutating", "new", "nil", "null", "object", "open", "operator", "override", "package",
        "private", "protocol", "public", "required", "return", "sealed", "self", "Self", "set", "static", "struct", "super",
        "suspend", "switch", "this", "throw", "throws", "true", "try", "typealias", "val", "var", "void", "when", "where",
        "while", "with", "yield", "fn", "impl", "mut", "pub", "use", "mod", "match", "type", "const", "go", "chan", "range",
        "lateinit", "typeof", "instanceof", "undefined", "required", "factory", "dynamic", "final", "elif", "lambda", "pass",
        "None", "True", "False", "and", "or", "not", "from", "then", "fi", "end", "unless", "module", "require",
    ]

    /// Colours `text` (already in an attributed string with the base colour) in place.
    static func highlight(_ string: NSMutableAttributedString, language: Language) {
        let text = string.string as NSString
        let length = text.length
        let keyword = NSColor.systemPink
        let literal = NSColor.systemRed
        let number = NSColor.systemBlue
        let comment = NSColor.systemGray
        let tag = NSColor.systemPurple
        func color(_ range: NSRange, _ color: NSColor) { string.addAttribute(.foregroundColor, value: color, range: range) }
        func isWord(_ c: unichar) -> Bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36 }

        var index = 0
        while index < length {
            let c = text.character(at: index)
            // Comments run to the end of the line.
            if language == .cLike, c == 47, index + 1 < length, text.character(at: index + 1) == 47 {
                color(NSRange(location: index, length: length - index), comment)
                return
            }
            if language == .cLike, c == 47, index + 1 < length, text.character(at: index + 1) == 42 {
                let end = text.range(of: "*/", range: NSRange(location: index + 2, length: length - index - 2))
                let stop = end.location == NSNotFound ? length : end.location + 2
                color(NSRange(location: index, length: stop - index), comment)
                index = stop
                continue
            }
            if language == .hashComment, c == 35 {
                color(NSRange(location: index, length: length - index), comment)
                return
            }
            if language == .markup, c == 60 {  // <tag …> and <!-- … -->
                if text.substring(from: index).hasPrefix("<!--") {
                    let end = text.range(of: "-->", range: NSRange(location: index, length: length - index))
                    let stop = end.location == NSNotFound ? length : end.location + 3
                    color(NSRange(location: index, length: stop - index), comment)
                    index = stop
                    continue
                }
                var stop = index + 1
                while stop < length, isWord(text.character(at: stop)) || [47, 58, 46, 45, 33, 63].contains(text.character(at: stop)) { stop += 1 }
                color(NSRange(location: index, length: stop - index), tag)
                index = stop
                continue
            }
            // Strings: "…", '…' and `…`, with backslash escapes.
            if c == 34 || c == 39 || (c == 96 && language == .cLike) {
                var stop = index + 1
                while stop < length {
                    let d = text.character(at: stop)
                    if d == 92 { stop += 2; continue }
                    stop += 1
                    if d == c { break }
                }
                stop = min(stop, length)
                color(NSRange(location: index, length: stop - index), literal)
                index = stop
                continue
            }
            if isWord(c) {
                var stop = index + 1
                while stop < length, isWord(text.character(at: stop)) { stop += 1 }
                let word = text.substring(with: NSRange(location: index, length: stop - index))
                if let first = word.unicodeScalars.first, CharacterSet.decimalDigits.contains(first) {
                    color(NSRange(location: index, length: stop - index), number)
                } else if language != .markup, keywords.contains(word) || (language == .json && ["true", "false", "null"].contains(word)) {
                    color(NSRange(location: index, length: stop - index), keyword)
                }
                index = stop
                continue
            }
            index += 1
        }
    }

    /// The changed part of a removed line and of the added line that replaces it (common prefix and suffix left
    /// out), as UTF-16 ranges of the display text. nil when nearly the whole line changed (nothing to point at).
    static func changedRanges(old: String, new: String) -> (old: NSRange, new: NSRange)? {
        let a = Array(old.utf16)
        let b = Array(new.utf16)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let oldRange = NSRange(location: prefix, length: a.count - prefix - suffix)
        let newRange = NSRange(location: prefix, length: b.count - prefix - suffix)
        let longest = max(a.count, b.count)
        guard longest > 0, prefix + suffix > 0, Double(max(oldRange.length, newRange.length)) / Double(longest) < 0.8 else { return nil }
        return (oldRange, newRange)
    }
}
