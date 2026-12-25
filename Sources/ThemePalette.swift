import AppKit

/// The palettes Puzzle can paint, one chosen by settings.json's "theme" — at
/// launch, and again whenever the file is saved with another. A palette is
/// every colour token `Theme` hands out, so a theme cannot leave one
/// undefined: the compiler asks for each.
struct ThemePalette {
    /// The value settings.json names it by.
    let id: String
    /// What the settings file says of it, beside the id.
    let summary: String
    /// Dark palettes ask AppKit's own chrome — menus, selection, sheets — to
    /// be dark too; light ones ask for light.
    let isDark: Bool

    // Surfaces
    let editorBackground: UInt32
    let panelBackground: UInt32
    let barBackground: UInt32
    let scrollerKnob: UInt32
    let scrollerSlot: UInt32
    let border: UInt32
    let selection: UInt32
    let lineHighlight: UInt32
    let activeTab: UInt32
    let selectedControl: UInt32
    let selectedControlText: UInt32
    let inactiveTab: UInt32
    let hover: UInt32
    let stripedRow: UInt32
    let activeRow: UInt32

    // Text
    let foreground: UInt32
    let dimText: UInt32
    let gutter: UInt32
    let gutterActive: UInt32
    let cursor: UInt32
    let folderClosed: UInt32

    // Inputs
    let inputBackground: UInt32
    let inputBorder: UInt32
    let inputBorderFocused: UInt32
    let toggleActiveBackground: UInt32

    // Diffs
    let diffAddedText: UInt32
    let diffRemovedText: UInt32
    let raisedSurface: UInt32
    let raisedEdge: UInt32
    let diffAddedBackground: UInt32
    let diffRemovedBackground: UInt32
    let diffAddedWordBackground: UInt32
    let diffRemovedWordBackground: UInt32

    // Accent hues
    let red: UInt32
    let green: UInt32
    let yellow: UInt32
    let orange: UInt32
    let blue: UInt32
    let purple: UInt32
    let cyan: UInt32
    let comment: UInt32
    let punct: UInt32

    struct SyntaxColors {
        let keyword: UInt32
        let type: UInt32
        let function: UInt32
        let constant: UInt32
        let string: UInt32
        let property: UInt32

        // Keep roles recognizable when switching between light themes.
        static let light = SyntaxColors(
            keyword: 0xb1004d, type: 0x924100, function: 0x720ec8,
            constant: 0x004cc8, string: 0x006319, property: 0x005f73)
    }

    let syntax: SyntaxColors

    private var customDivider: UInt32? = nil

    // The active pair's line
    /// The two hues the line between a matched pair runs through, from its
    /// opening end to its closing one: two of the palette's own, its accent
    /// and a neighbour, so the line reads as the theme's.
    let matchLine: (start: KeyPath<ThemePalette, UInt32>, end: KeyPath<ThemePalette, UInt32>)
    var matchLineStart: UInt32 { softened(self[keyPath: matchLine.start]) }
    var matchLineEnd: UInt32 { softened(self[keyPath: matchLine.end]) }
    /// How far the line's hues are taken toward the code area. At full
    /// strength they are the colours code is read in, and a line round a
    /// scope that loud shouts over the code it marks; taken too far, it is
    /// one more faint line among the indent guides.
    static let matchLineSoftness = 0.3

    private func softened(_ hue: UInt32) -> UInt32 {
        mixed(hue, into: editorBackground, keeping: 1 - Self.matchLineSoftness)
    }

    // Dividers
    /// The line between two regions — under the title band, between project
    /// rows, down the panel, between the changes and the history, beside the
    /// code — taken most of the way back into the panel it crosses: regions
    /// still read as apart, but the line is not looked at. `border` keeps its
    /// strength for outlines, where it is the edge of a thing to press.
    var divider: UInt32 {
        customDivider ?? mixed(border, into: panelBackground, keeping: Self.dividerStrength)
    }
    /// How much of its contrast with the panel a divider keeps.
    static let dividerStrength = 0.35
    /// How much of the gutter colour an indent guide is drawn with, in the
    /// tree and in the code alike: half, taken back as a divider is.
    static let indentGuideStrength = 0.5 * dividerStrength

    var indentGuideInk: (rgb: UInt32, alpha: CGFloat) {
        (gutter, Self.indentGuideStrength)
    }

    /// `colour` taken toward `ground`, keeping `share` of the difference.
    private func mixed(_ colour: UInt32, into ground: UInt32, keeping share: Double) -> UInt32 {
        func channel(_ value: UInt32, _ shift: UInt32) -> Double { Double((value >> shift) & 0xff) }
        return [16, 8, 0].reduce(UInt32(0)) { mixed, shift in
            let blend = channel(colour, UInt32(shift)) * share
                + channel(ground, UInt32(shift)) * (1 - share)
            return mixed | (UInt32(blend.rounded()) << UInt32(shift))
        }
    }

    /// Minimum contrast ratios for code, secondary text, and diffs on light
    /// surfaces. Syntax roles also use distinct hues to separate them from
    /// one another and from plain text.
    static let minimumContrast = (code: 6.0, comment: 4.0, text: 10.0, gutter: 3.0, diffText: 4.5)

    /// Every palette, in the order the settings file lists them.
    static let all: [ThemePalette] = [.githubLight, .paperLight, .paperBright,
                                      .paperWarm, .paperGray, .splitWhite]
    static let `default` = ThemePalette.paperLight

    /// Keep saved theme names usable after their palettes leave the settings list.
    static let retiredThemes: [String: ThemePalette] = [
        "ayu-dark": .paperLight, "ayu-light": .paperBright,
        "kami": .paperWarm, "kami-dark": .paperLight,
        "material-teal": .paperLight, "material-indigo": .paperLight, "material-you": .paperLight,
        "raft-light": .default, "raft-dark": .default,
    ]

    /// Resolve a configured name, including display names from older settings.
    static func named(_ value: String) -> ThemePalette? {
        let key = normalizedName(value)
        return all.first { $0.id == key } ?? retiredThemes[key]
    }

    static func replacement(for value: String) -> ThemePalette? {
        retiredThemes[normalizedName(value)]
    }

    private static func normalizedName(_ value: String) -> String {
        value.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" })
            .joined(separator: "-")
    }
}

extension ThemePalette {
    /// GitHub Light, after GitHub's Primer colours: a white code area on a pale
    /// grey panel. Primer's hues are deepened where they fell short of the
    /// light palettes' contrast.
    static let githubLight = ThemePalette(
        id: "github-light", summary: "light, a white editor, high contrast", isDark: false,
        editorBackground: 0xffffff, panelBackground: 0xf6f8fa, barBackground: 0xf6f8fa,
        scrollerKnob: 0xc5cbd2, scrollerSlot: 0xeef1f4, border: 0xd8dee4,
        selection: 0xc8e1ff, lineHighlight: 0xf3f5f7, activeTab: 0xffffff,
        selectedControl: 0xe6eaef, selectedControlText: 0x1f2328, inactiveTab: 0xf6f8fa,
        hover: 0xeaeef2, stripedRow: 0xfafbfc, activeRow: 0xddf4ff, foreground: 0x1f2328,
        dimText: 0x656d76, gutter: 0x8c959f, gutterActive: 0x1f2328, cursor: 0x0969da,
        folderClosed: 0x656d76, inputBackground: 0xffffff, inputBorder: 0xd0d7de,
        inputBorderFocused: 0x0969da, toggleActiveBackground: 0xe6eaef, diffAddedText: 0x1a7f37,
        diffRemovedText: 0xcf222e, raisedSurface: 0xffffff, raisedEdge: 0xd0d7de,
        diffAddedBackground: 0xe6ffec, diffRemovedBackground: 0xffebe9,
        diffAddedWordBackground: 0xabf2bc, diffRemovedWordBackground: 0xffcecb, red: 0xc80021,
        green: 0x00722b, yellow: 0x855900, orange: 0xa74200, blue: 0x005dc8, purple: 0x7c30e7,
        cyan: 0x006e76, comment: 0x77808a, punct: 0x515a64, syntax: .light,
        matchLine: (start: \.blue, end: \.purple))

    /// Paper Light pairs a near-white paper tone with muted interface accents.
    static let paperLight = ThemePalette(
        id: "paper-light", summary: "light, near-white paper, muted accents — the default", isDark: false,
        editorBackground: 0xfaf9f5, panelBackground: 0xf3f2ee, barBackground: 0xf5f4f0,
        scrollerKnob: 0xa9aaa6, scrollerSlot: 0xeeede7, border: 0xcecec6,
        selection: 0xdee9ed, lineHighlight: 0xf5f4ef, activeTab: 0xfaf9f5,
        selectedControl: 0xe6eae7, selectedControlText: 0x34383d, inactiveTab: 0xf5f4f0,
        hover: 0xedefeb, stripedRow: 0xf6f5f1, activeRow: 0xe6ebe9, foreground: 0x34383d,
        dimText: 0x5a6265, gutter: 0x5f6768, gutterActive: 0x425d70, cursor: 0x406786,
        folderClosed: 0x5e6668, inputBackground: 0xfcfbf7, inputBorder: 0xc9cac5,
        inputBorderFocused: 0x406786, toggleActiveBackground: 0xe6eae7, diffAddedText: 0x2d6346,
        diffRemovedText: 0x943d4a, raisedSurface: 0xfcfbf7, raisedEdge: 0xcbccc4,
        diffAddedBackground: 0xe6efe5, diffRemovedBackground: 0xf4e6e5,
        diffAddedWordBackground: 0xd0e3d1, diffRemovedWordBackground: 0xecd3d6, red: 0x993b4b,
        green: 0x3f634c, yellow: 0x7a5520, orange: 0x894b25, blue: 0x385e85, purple: 0x6d4e89,
        cyan: 0x31626d, comment: 0x61686a, punct: 0x50585d, syntax: .light,
        matchLine: (start: \.blue, end: \.purple))

    static let paperBright = inkPalette(
        id: "paper-bright", summary: "light, #FBF9F6 throughout",
        editor: 0xfbf9f6, panel: 0xfbf9f6, stripe: 0xf8f6f2)

    static let paperWarm = inkPalette(
        id: "paper-warm", summary: "light, #F7F4ED throughout",
        editor: 0xf7f4ed, panel: 0xf7f4ed, stripe: 0xf4f1e9)

    static let paperGray = inkPalette(
        id: "paper-gray", summary: "light, #F3F1EC throughout",
        editor: 0xf3f1ec, panel: 0xf3f1ec, stripe: 0xf0eee8)

    static let splitWhite = inkPalette(
        id: "split-white", summary: "light, #FBFBFB sidebar and #FFFFFF editor",
        editor: 0xffffff, panel: 0xfbfbfb, stripe: 0xfcfcfc)

    /// Shared accents for the paper and split-white surfaces.
    private static func inkPalette(id: String, summary: String,
                                   editor: UInt32, panel: UInt32, stripe: UInt32) -> ThemePalette {
        ThemePalette(
            id: id, summary: summary, isDark: false,
            editorBackground: editor, panelBackground: panel, barBackground: panel,
            scrollerKnob: 0xaca99d, scrollerSlot: 0xe8e6dc, border: 0xd8d5c8,
            selection: 0xe4ecf5, lineHighlight: 0xf0eee6, activeTab: editor,
            selectedControl: 0xe8e6dc, selectedControlText: 0x1b365d, inactiveTab: panel,
            hover: 0xeae8de, stripedRow: stripe, activeRow: 0xe8e6dc, foreground: 0x3a3a37,
            dimText: 0x504e49, gutter: 0x696861, gutterActive: 0x1b365d, cursor: 0x1b365d,
            folderClosed: 0x504e49, inputBackground: editor, inputBorder: 0xd8d5c8,
            inputBorderFocused: 0x1b365d, toggleActiveBackground: 0xe8e6dc, diffAddedText: 0x3f5947,
            diffRemovedText: 0x973b38, raisedSurface: editor, raisedEdge: 0xd8d5c8,
            diffAddedBackground: 0xe8ede4, diffRemovedBackground: 0xf0e0d8,
            diffAddedWordBackground: 0xd4e0d0, diffRemovedWordBackground: 0xe9cfc7, red: 0x973b38,
            green: 0x3f5947, yellow: 0x705325, orange: 0x8b4513, blue: 0x1b365d, purple: 0x504e49,
            cyan: 0x3d5366, comment: 0x6b6a64, punct: 0x504e49, syntax: .light,
            matchLine: (start: \.blue, end: \.purple))
    }
}
