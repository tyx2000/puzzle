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
    private(set) var themeOverrides: [String: UInt32] = [:]

    var resolvedTheme: ThemePalette {
        (ThemePalette.named(theme) ?? .default).overriding(themeOverrides)
    }

    func setThemeOverride(_ key: String, rgb: UInt32?) {
        if let rgb {
            themeOverrides[key] = rgb & 0xFFFFFF
        } else {
            themeOverrides.removeValue(forKey: key)
        }
    }

    func resetThemeOverrides() {
        themeOverrides.removeAll()
    }

    // Editor (buffer) font
    var fontFamily = "Monaco"
    var fontSize: CGFloat = 12
    var fontWeight: CGFloat = 400
    /// Exact height of one code row, in points.
    var codeLineHeight: CGFloat = 27
    var tabSize = 4
    var showInlineBlame = true
    /// Auto-save modified files when leaving focus, switching tabs, or closing.
    var autoSave = true
    /// Every other code line on a faint band, so the eye keeps its row on the
    /// way back from the end of a long line.
    var zebraStripes = true
    /// What marks a code line's leading indentation, if anything.
    var indentMarkers = IndentMarkers.none

    enum BracketMatchStyle: String {
        case guide, background, none
    }

    static let defaultBracketMatchBackground: UInt32 = 0x92C900
    static let recommendedBracketMatchColors: [(name: String, rgb: UInt32)] = [
        ("牛油果绿", 0x92C900),
        ("亮黄绿", 0xBFE800),
        ("金黄", 0xFFD000),
        ("橘橙", 0xFF9624),
        ("电光青", 0x00D7FF),
        ("薄荷绿", 0x00E3A2),
        ("玫粉", 0xFF68BB),
        ("亮紫", 0xBC87FF),
    ]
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

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/puzzle/settings.json")
    }

    /// The JSON this build writes.
    var documentedContentsForTesting: String { contents() }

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
        return """
        {
          "theme": "\(theme)",
        \(Self.themeOverridesJSON(overrides: themeOverrides)),
          "buffer_font_family": "\(fontFamily)",
          "buffer_font_size": \(num(fontSize)),
          "buffer_font_weight": \(num(fontWeight)),
          "code_line_height": \(num(codeLineHeight)),
          "tab_size": \(tabSize),
          "auto_save": \(autoSave),
          "show_inline_blame": \(showInlineBlame),
          "zebra_stripes": \(zebraStripes),
          "indent_markers": "\(indentMarkers.rawValue)",
          "bracket_match_style": "\(bracketMatchStyle.rawValue)",
          "bracket_match_background": "\(String(format: "#%06X", bracketMatchBackground))",
          "ui_font_family": "\(uiFontFamily)",
          "ui_font_size": \(num(uiFontSize)),
          "ui_font_weight": \(num(uiFontWeight)),
          "tree_line_height": \(num(treeLineHeight))
        }
        """
    }

    private static func themeOverridesJSON(overrides: [String: UInt32]) -> String {
        guard !overrides.isEmpty else {
            return "  \"theme_overrides\": {}"
        }
        let entries = overrides.keys.sorted().map { key in
            "    \"\(key)\": \"\(String(format: "#%06X", overrides[key]! & 0xFFFFFF))\""
        }.joined(separator: ",\n")
        return """
          "theme_overrides": {
        \(entries)
          }
        """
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

    private static func decodedSettings(_ text: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed) as? [String: Any]
    }

    func load(from url: URL = Settings.fileURL) {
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
            }
        }
        if let v = number("tab_size"), v >= 1, v <= 16 { tabSize = Int(v) }
        if let v = json["auto_save"] as? Bool { autoSave = v }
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

    /// Persist current in-memory settings to disk and notify the UI immediately.
    func saveAndNotify() {
        let url = Self.fileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? contents().write(to: url, atomically: true, encoding: .utf8)
        Theme.invalidateCaches()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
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
