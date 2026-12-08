import AppKit

/// User settings, stored as JSON at ~/.config/puzzle/settings.json (Zed-style
/// key names). The Settings button opens this file in the editor; saving it
/// re-applies the display config live.
final class Settings {
    static let shared = Settings()
    static let didChange = Notification.Name("PuzzleSettingsDidChange")

    /// The palette to paint, by `ThemePalette.id`. Saved while Puzzle runs,
    /// it is painted at once, like the fonts.
    var theme = ThemePalette.default.id
    private var themeOverrides: [String: UInt32] = [:]

    var resolvedTheme: ThemePalette {
        (ThemePalette.named(theme) ?? .default).overriding(themeOverrides)
    }

    // Editor (buffer) font
    var fontFamily = "Monaco"
    var fontSize: CGFloat = 12
    var fontWeight: CGFloat = 400
    /// Exact height of one code row, in points.
    var codeLineHeight: CGFloat = 27
    var tabSize = 4
    var showInlineBlame = true
    var showCompletion = true
    var formatOnSave = true
    /// Every other code line on a faint band, so the eye keeps its row on the
    /// way back from the end of a long line.
    var zebraStripes = true
    /// What marks a code line's leading indentation, if anything.
    var indentMarkers = IndentMarkers.none

    enum BracketMatchStyle: String {
        case guide, background, none
    }

    private static let defaultBracketMatchBackground: UInt32 = 0x92C900
    var bracketMatchStyle = BracketMatchStyle.guide
    var bracketMatchBackground = defaultBracketMatchBackground

    enum IndentMarkers: String, CaseIterable {
        /// A thin line at each indent level, down through the block.
        case guides
        /// A faint dot for each leading space.
        case dots
        case none

        var summary: String {
            switch self {
            case .guides: return "a thin line at each indent level"
            case .dots: return "a faint dot for each leading space"
            case .none: return "nothing — the default"
            }
        }
    }

    // UI font — the left panel, tabs, git/search panels
    var uiFontFamily = "Monaco"
    var uiFontSize: CGFloat = 12
    var uiFontWeight: CGFloat = 400
    /// Exact height of one file-tree row, in points.
    var treeLineHeight: CGFloat = 22

    private var needsAbsoluteLineHeightMigration = false

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/puzzle/settings.json")
    }

    /// Every configurable key, rendered with the values currently in effect.
    /// Used both to create the file and to upgrade an older one in place.
    /// The documented settings.json this build writes.
    var documentedContentsForTesting: String { contents() }

    private static let themeOptions = {
        let width = ThemePalette.all.map(\.id.count).max() ?? 0
        return ThemePalette.all.map { palette in
            let quoted = "\"\(palette.id)\""
            let padding = String(repeating: " ", count: width + 2 - quoted.count + 2)
            return "  //   \(quoted)\(padding)\(palette.summary)"
        }
    }()

    private func contents() -> String {
        func num(_ v: CGFloat) -> String {
            // `Int(v)` traps on anything the integer cannot hold, and this
            // rewrites the settings file at launch: one absurd number in it
            // meant the app crashed on the way up, every time, until the file
            // was edited by hand.
            guard v.isFinite else { return "0" }
            guard v == v.rounded(), abs(v) < 1e15 else { return String(format: "%g", Double(v)) }
            return String(Int(v))
        }
        let themes = Self.themeOptions.joined(separator: "\n")
        let markerWidth = IndentMarkers.allCases.map(\.rawValue.count).max() ?? 0
        let markers = IndentMarkers.allCases.map { marker in
            let quoted = "\"\(marker.rawValue)\""
            let padding = String(repeating: " ", count: markerWidth + 2 - quoted.count + 2)
            return "  //   \(quoted)\(padding)\(marker.summary)"
        }.joined(separator: "\n")
        return """
        {
          // ───────────────────────────────────────────────────────────────────────
          // Puzzle settings. Save this file (⌘S) to apply changes immediately.
          // Every property below is listed with its current value.
          // `//` comments are allowed.
          // ───────────────────────────────────────────────────────────────────────

          // ── Appearance ─────────────────────────────────────────────────────────

          // Colour theme for the whole window and the code. Applies as soon as
          // this file is saved. One of:
        \(themes)
          "theme": "\(theme)",

        \(Self.themeOverrideExamples(for: ThemePalette.named(theme) ?? .default,
                                     overrides: themeOverrides)),

          // ── Editor (buffer) text ───────────────────────────────────────────────

          // Font family for code in the editor. Any installed font name,
          // e.g. "Monaco", "Menlo", "SF Mono", "JetBrains Mono".  Default: "Monaco"
          "buffer_font_family": "\(fontFamily)",

          // Code font size in points. Range 6–72.  Default: 12
          "buffer_font_size": \(num(fontSize)),

          // Code font weight. 400 = regular, 600+ renders bold.  Default: 400
          "buffer_font_weight": \(num(fontWeight)),

          // Exact height of one code row in points. Range 8–200.  Default: 27
          "code_line_height": \(num(codeLineHeight)),

          // Width of a tab character, in characters. Range 1–16.  Default: 4
          "tab_size": \(tabSize),

          // Suggest symbols while typing, using installed language servers (clangd, sourcekit-lsp, etc.).
          "show_completion": \(showCompletion),

          // Format the current code file on explicit Save (⌘S) using an installed CLI formatter.  Default: true
          "format_on_save": \(formatOnSave),

          // Show git blame (author, time, subject) after the cursor's line.  Default: true
          "show_inline_blame": \(showInlineBlame),

          // Every other code line on a faint band, so a long line's row is easy
          // to keep.  Default: true
          "zebra_stripes": \(zebraStripes),

          // What marks each line's leading indentation. One of:
        \(markers)
          "indent_markers": "\(indentMarkers.rawValue)",

        \(Self.bracketMatchStyleSetting(bracketMatchStyle)),

        \(Self.bracketMatchBackgroundSetting(bracketMatchBackground)),

          // ── UI text: left panel (file tree, search, git), tabs ─────────────────

          // Font family for the left panel, tabs and panels.  Default: "Monaco"
          "ui_font_family": "\(uiFontFamily)",

          // Base UI font size in points. Scales the whole panel/tab type
          // hierarchy proportionally (smaller labels stay relatively
          // smaller), and row heights grow to match. Range 8–32.  Default: 12
          "ui_font_size": \(num(uiFontSize)),

          // UI font weight. 400 = regular, 600+ renders bold.  Default: 400
          "ui_font_weight": \(num(uiFontWeight)),

          // Exact height of one file-tree row in points. Range 8–200.  Default: 22
          "tree_line_height": \(num(treeLineHeight))
        }
        """
    }

    private static func bracketMatchStyleSetting(_ style: BracketMatchStyle) -> String {
        """
          // 括号和标签的匹配样式：guide = 引导线，background = 字符底色，none = 关闭。
          "bracket_match_style": "\(style.rawValue)"
        """
    }

    private static func bracketMatchBackgroundSetting(_ rgb: UInt32) -> String {
        """
          // background 模式的底色，支持任意 #RRGGBB。宽度贴合字符，高度铺满一行。
          // A 牛油果绿 #92C900    B 亮黄绿 #BFE800
          // C 金黄     #FFD000    D 橘橙   #FF9624
          // E 电光青   #00D7FF    F 薄荷绿 #00E3A2
          // G 玫粉     #FF68BB    H 亮紫   #BC87FF
          "bracket_match_background": "\(String(format: "#%06X", rgb))"
        """
    }

    /// Keys checked by the original settings migration. Theme overrides are
    /// documented separately so adding them preserves existing comments.
    private static let knownKeys = [
        "theme",
        "buffer_font_family", "buffer_font_size", "buffer_font_weight",
        "code_line_height",
        "tab_size", "show_inline_blame", "zebra_stripes", "indent_markers",
        "ui_font_family", "ui_font_size", "ui_font_weight", "tree_line_height",
    ]

    /// Accepted by older settings files but no longer backed by UI behavior.
    private static let retiredKeys = [
        "show_wrap_guides", "wrap_column", "show_indent_guides",
        "buffer_line_height", "ui_line_height",
        "active_code_foreground", "active_code_background",
        "active_file_foreground", "active_file_background",
    ]

    /// Refresh the generated choices and retire old theme names in place,
    /// preserving custom settings and comments.
    static func updatedThemeSettings(in text: String) -> String {
        let ids = ThemePalette.all.map(\.id) + ThemePalette.retiredThemes.keys.sorted()
        let choices = ids.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let option = #"^  //   "(?:\#(choices))"[ \t]+[^\r\n]*\r?\n"#
        let generatedList = #"(?m)(?:\#(option))+(?=^[ \t]*"theme"[ \t]*:)"#
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let documented = text.replacingOccurrences(
            of: generatedList, with: themeOptions.joined(separator: newline) + newline,
            options: .regularExpression
        )
        guard let savedTheme = decodedSettings(documented)?["theme"] as? String,
              let replacement = ThemePalette.replacement(for: savedTheme) else { return documented }

        let escapedName = NSRegularExpression.escapedPattern(for: savedTheme)
        let themeField = #"(?m)^[ \t]*"theme"[ \t]*:[ \t]*"(\#(escapedName))""#
        guard let field = try? NSRegularExpression(pattern: themeField) else { return documented }
        let matches = field.matches(in: documented,
                                    range: NSRange(documented.startIndex..., in: documented))
        guard matches.count == 1,
              let valueRange = Range(matches[0].range(at: 1), in: documented) else { return documented }
        var migrated = documented
        migrated.replaceSubrange(valueRange, with: replacement.id)
        return migrated
    }

    private static func themeOverrideExamples(for palette: ThemePalette,
                                              overrides: [String: UInt32] = [:]) -> String {
        let groups = ThemePalette.colorGroups.map { group in
            let fields = group.fields.map { field in
                let override = overrides[field.name]
                let example = String(format: "#%06X", override ?? palette[keyPath: field.path])
                let prefix = override == nil ? "// " : ""
                return "    \(prefix)\"\(field.name)\": \"\(example)\", // \(field.description)"
            }
            return (["    // \(group.title)"] + fields).joined(separator: "\n")
        }.joined(separator: "\n\n")
        return """
          // 自定义当前 theme 的配色。示例取自生成时所选的主题。
          // 去掉要调整的行开头的 //，写入 #RRGGBB。保存后立即生效。
          // 注释掉的颜色沿用主题，多项末尾的逗号可以保留。
          "theme_overrides": {
        \(groups)
          }
        """
    }

    /// Append the colour examples before the object closes, preserving its
    /// existing values and comments, including a comment after the last key.
    static func addingThemeOverrideExamples(to text: String) -> String {
        guard let json = decodedSettings(text), json["theme_overrides"] == nil else { return text }
        let palette = (json["theme"] as? String).flatMap(ThemePalette.named) ?? .default
        return appendingSettings(themeOverrideExamples(for: palette), to: text, isEmpty: json.isEmpty)
    }

    static func addingBracketMatchSettings(to text: String) -> String {
        guard let json = decodedSettings(text) else { return text }
        var missing: [String] = []
        if json["bracket_match_style"] == nil {
            missing.append(bracketMatchStyleSetting(.guide))
        }
        if json["bracket_match_background"] == nil {
            missing.append(bracketMatchBackgroundSetting(defaultBracketMatchBackground))
        }
        guard !missing.isEmpty else { return text }
        return appendingSettings(missing.joined(separator: ",\n\n"), to: text, isEmpty: json.isEmpty)
    }

    private static func appendingSettings(_ entries: String, to text: String, isEmpty: Bool) -> String {
        guard let end = lastJSONCharacter(in: text[...]), text[end] == "}",
              let previous = lastJSONCharacter(in: text[..<end]) else { return text }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let settings = entries.replacingOccurrences(of: "\n", with: newline)
        let split = text.index(after: previous)
        let comma = isEmpty || text[previous] == "," ? "" : ","
        let prefix = text[..<split] + comma + text[split..<end]
        let gap = prefix.last?.isNewline == true ? newline : newline + newline
        let result = "\(prefix)\(gap)\(settings)\(newline)\(text[end...])"
        return decodedSettings(result) != nil ? result : text
    }

    /// Last non-whitespace character outside JSON5 strings and comments
    /// (`// ...`, `/* ... */`, `"..."`, `'...'`).
    private static func lastJSONCharacter(in text: Substring) -> String.Index? {
        var stringQuote: Character?
        var escaped = false
        var inLineComment = false
        var inBlockComment = false
        var lastNonWhitespace: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if inLineComment {
                if character.isNewline { inLineComment = false }
                index = next
                continue
            }
            if inBlockComment {
                if character == "*", next < text.endIndex, text[next] == "/" {
                    inBlockComment = false
                    index = text.index(after: next)
                } else {
                    index = next
                }
                continue
            }
            if let quote = stringQuote {
                lastNonWhitespace = index
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == quote {
                    stringQuote = nil
                }
                index = next
                continue
            }
            if character == "/", next < text.endIndex {
                if text[next] == "/" {
                    inLineComment = true
                    index = text.index(after: next)
                    continue
                }
                if text[next] == "*" {
                    inBlockComment = true
                    index = text.index(after: next)
                    continue
                }
            }
            if character == "\"" || character == "'" {
                stringQuote = character
                lastNonWhitespace = index
            } else if !character.isWhitespace {
                lastNonWhitespace = index
            }
            index = next
        }
        return lastNonWhitespace
    }

    /// A file written by an earlier build won't contain options added since, so
    /// those options are invisible and look "missing". Rewrite it with the full
    /// documented set, preserving every value already loaded.
    func upgradeFileIfNeeded() {
        guard let text = try? String(contentsOf: Self.fileURL, encoding: .utf8),
              Self.decodedSettings(text) != nil else { return }
        let missing = Self.knownKeys.filter { !text.contains("\"\($0)\"") }
        let retired = Self.retiredKeys.filter { text.contains("\"\($0)\"") }
        guard !missing.isEmpty || !retired.isEmpty || needsAbsoluteLineHeightMigration else {
            let updated = Self.addingBracketMatchSettings(
                to: Self.addingThemeOverrideExamples(to: Self.updatedThemeSettings(in: text)))
            if updated != text {
                try? updated.write(to: Self.fileURL, atomically: true, encoding: .utf8)
            }
            return
        }
        try? contents().write(to: Self.fileURL, atomically: true, encoding: .utf8)
        var changes: [String] = []
        if !missing.isEmpty { changes.append("added \(missing.joined(separator: ", "))") }
        if !retired.isEmpty { changes.append("removed \(retired.joined(separator: ", "))") }
        if needsAbsoluteLineHeightMigration {
            changes.append("converted line heights to absolute points")
            needsAbsoluteLineHeightMigration = false
        }
        FileHandle.standardError.write(Data("puzzle: updated settings: \(changes.joined(separator: "; "))\n".utf8))
    }


    /// Create the file with defaults if it doesn't exist, and return its URL.
    @discardableResult
    func ensureFileExists() -> URL {
        let url = Self.fileURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            try? contents().write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }

    /// Strip `//` comments (Zed's settings are JSONC) without touching slashes
    /// inside string values. Scanning per character is what makes a line like
    ///
    ///     "ui_font_family": "Iosevka // Term",   // my font
    ///
    /// work: the first `//` sits inside the string, only the second ends the
    /// line. Giving up on such a line left the trailing comment in place and
    /// made the whole file unparseable, which silently reverted every setting.
    static func strippingComments(_ raw: String) -> String {
        raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { String(strippingComment(in: $0)) }
            .joined(separator: "\n")
    }

    /// JSON strings never span lines, so the string state starts fresh on each.
    private static func strippingComment(in line: Substring) -> Substring {
        var inString = false
        var escaped = false
        var previousWasSlash = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
                previousWasSlash = false
            } else if character == "/" {
                if previousWasSlash { return line[line.startIndex..<line.index(before: index)] }
                previousWasSlash = true
            } else {
                previousWasSlash = false
            }
            index = line.index(after: index)
        }
        return line
    }

    private static func decodedSettings(_ text: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed) as? [String: Any]
    }

    func load(from url: URL = Settings.fileURL) {
        needsAbsoluteLineHeightMigration = false
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return }
        guard let json = Self.decodedSettings(raw) else {
            // Silently keeping the defaults hides a typo: the whole file is
            // ignored and every setting appears to have been forgotten.
            FileHandle.standardError.write(Data(
                "puzzle: \(url.path) is not valid JSON; keeping current settings\n".utf8))
            return
        }
        apply(json)
    }

    /// Take the values from a parsed settings object. Separate from reading the
    /// file so the validation can be exercised without one.
    func apply(_ json: [String: Any]) {
        func number(_ key: String) -> CGFloat? {
            // NaN and the infinities compare false against every bound below,
            // so they are rejected by the range checks rather than smuggled
            // past them.
            (json[key] as? NSNumber).map { CGFloat($0.doubleValue) }
        }
        // A name no palette has keeps the one in effect rather than falling
        // back to the default: a typo should not repaint the window.
        if let v = json["theme"] as? String {
            if let palette = ThemePalette.named(v) {
                theme = palette.id
            } else {
                FileHandle.standardError.write(Data(
                    "puzzle: no theme named \"\(v)\"; keeping \(theme)\n".utf8))
            }
        }
        themeOverrides = Self.colorOverrides(in: json["theme_overrides"] as? [String: Any] ?? [:])
        if let v = json["buffer_font_family"] as? String, !v.isEmpty { fontFamily = v }
        if let v = number("buffer_font_size"), v >= 6, v <= 72 { fontSize = v }
        // Weights are CSS-style: 400 is regular, 700 bold. Validated like every
        // other number here, so nothing outside the range reaches a font
        // descriptor — or the writer above.
        if let v = number("buffer_font_weight"), v >= 1, v <= 1000 { fontWeight = v }
        if let v = number("code_line_height") ?? number("buffer_line_height") {
            if v >= 8, v <= 200 {
                codeLineHeight = v
            } else if v >= 1, v <= 3 {
                codeLineHeight = NSLayoutManager().defaultLineHeight(for: editorFont()) * v
                needsAbsoluteLineHeightMigration = true
            }
        }
        if let v = number("tab_size"), v >= 1, v <= 16 { tabSize = Int(v) }
        if let v = json["show_completion"] as? Bool { showCompletion = v }
        if let v = json["format_on_save"] as? Bool { formatOnSave = v }
        if let v = json["show_inline_blame"] as? Bool { showInlineBlame = v }
        if let v = json["zebra_stripes"] as? Bool { zebraStripes = v }
        if let v = json["indent_markers"] as? String {
            if let marker = IndentMarkers(rawValue: v.lowercased().trimmingCharacters(in: .whitespaces)) {
                indentMarkers = marker
            } else {
                FileHandle.standardError.write(Data(
                    "puzzle: indent_markers is guides, dots or none, not \"\(v)\"\n".utf8))
            }
        }
        if let v = json["bracket_match_style"] as? String {
            if let style = BracketMatchStyle(rawValue: v.lowercased().trimmingCharacters(in: .whitespaces)) {
                bracketMatchStyle = style
            } else {
                FileHandle.standardError.write(Data(
                    "puzzle: bracket_match_style is guide, background or none, not \"\(v)\"\n".utf8))
            }
        }
        if let v = json["bracket_match_background"] {
            if let color = Self.rgbColor(v) {
                bracketMatchBackground = color
            } else {
                FileHandle.standardError.write(Data(
                    "puzzle: bracket_match_background expects #RRGGBB\n".utf8))
            }
        }

        if let v = json["ui_font_family"] as? String, !v.isEmpty { uiFontFamily = v }
        if let v = number("ui_font_size"), v >= 8, v <= 32 { uiFontSize = v }
        if let v = number("ui_font_weight"), v >= 1, v <= 1000 { uiFontWeight = v }
        if let v = number("tree_line_height") ?? number("ui_line_height") {
            if v >= 8, v <= 200 {
                treeLineHeight = v
            } else if v >= 1, v <= 3 {
                let natural = ceil(uiFont(baseline: 12).boundingRectForFont.height)
                treeLineHeight = natural * v
                needsAbsoluteLineHeightMigration = true
            }
        }
    }

    private static func rgbColor(_ entry: Any) -> UInt32? {
        guard let raw = entry as? String else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.hasPrefix("#") ? value.dropFirst() : value[...]
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(digits, radix: 16)
    }

    private static func colorOverrides(in raw: [String: Any]) -> [String: UInt32] {
        guard !raw.isEmpty else { return [:] }
        var colors: [String: UInt32] = [:]
        for group in ThemePalette.colorGroups {
            for field in group.fields {
                guard let entry = raw[field.name] else { continue }
                guard let color = rgbColor(entry) else {
                    FileHandle.standardError.write(Data(
                        "puzzle: theme_overrides.\(field.name) expects #RRGGBB\n".utf8))
                    continue
                }
                colors[field.name] = color
            }
        }
        return colors
    }

    /// Resolve a UI font. `size` is interpreted relative to a 12pt baseline so
    /// the small/large hierarchy is preserved while `ui_font_size` scales it.
    func uiFont(baseline size: CGFloat) -> NSFont {
        let resolved = max(8, uiFontSize + (size - 12))
        var font = NSFont(name: uiFontFamily, size: resolved)
            ?? NSFont.systemFont(ofSize: resolved)
        if uiFontWeight >= 600,
           let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) as NSFont? {
            font = bold
        }
        return font
    }

    /// Reload from disk and notify the UI.
    func reload() {
        load()
        Theme.invalidateCaches()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Resolve the configured editor font, honouring weight.
    func editorFont() -> NSFont {
        let size = fontSize
        var font = NSFont(name: fontFamily, size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        if fontWeight >= 600 {
            let manager = NSFontManager.shared
            if let bold = manager.convert(font, toHaveTrait: .boldFontMask) as NSFont? { font = bold }
        }
        return font
    }
}
