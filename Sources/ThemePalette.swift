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

    // Syntax roles
    let syntaxType: UInt32
    let syntaxFunction: UInt32
    let syntaxKeyword: UInt32
    let syntaxConstant: UInt32
    let syntaxString: UInt32
    let syntaxProperty: UInt32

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
    var divider: UInt32 { mixed(border, into: panelBackground, keeping: Self.dividerStrength) }
    /// How much of its contrast with the panel a divider keeps.
    static let dividerStrength = 0.35
    /// How much of the gutter colour an indent guide is drawn with, in the
    /// tree and in the code alike: half, taken back as a divider is.
    static let indentGuideStrength = 0.5 * dividerStrength

    /// `colour` taken toward `ground`, keeping `share` of the difference.
    private func mixed(_ colour: UInt32, into ground: UInt32, keeping share: Double) -> UInt32 {
        func channel(_ value: UInt32, _ shift: UInt32) -> Double { Double((value >> shift) & 0xff) }
        return [16, 8, 0].reduce(UInt32(0)) { mixed, shift in
            let blend = channel(colour, UInt32(shift)) * share
                + channel(ground, UInt32(shift)) * (1 - share)
            return mixed | (UInt32(blend.rounded()) << UInt32(shift))
        }
    }

    /// What every light palette's code reads at against its code area, as WCAG
    /// contrast ratios. Syntax colours meet 6:1, between AA and AAA. Held to
    /// AAA, every hue on white had to be taken so dark that they all read as
    /// shades of one grey beside the plain text, and the highlighting was
    /// lost; at AA they read light and thin. At 6:1 each is as saturated as
    /// its hue goes at that depth, while plain text stays darker still — so a
    /// coloured word stands out from it as it does on a dark palette. Comments
    /// stay a step back from the code, line numbers further.
    static let minimumContrast = (code: 6.0, comment: 4.0, text: 10.0, gutter: 3.0, diffText: 4.5)

    /// Every palette, in the order the settings file lists them.
    static let all: [ThemePalette] = [.ayuDark, .ayuLight, .githubLight,
                                      .paperLight, .kami, .kamiDark]
    static let `default` = ThemePalette.ayuDark
    static let retiredMaterialIDs = ["material-teal", "material-indigo", "material-you"]

    /// The palette a settings value names: "ayu-light", or "Ayu Light" the
    /// way Zed writes a theme. Retired Material choices migrate to Paper Light.
    /// Nil for a name no palette has.
    static func named(_ value: String) -> ThemePalette? {
        let key = value.lowercased()
            .split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" })
            .joined(separator: "-")
        if retiredMaterialIDs.contains(key) { return .paperLight }
        return all.first { $0.id == key }
    }
}

extension ThemePalette {
    /// Ayu Dark, ported from ayu-theme/vscode-ayu (MIT): the palette Puzzle has
    /// always painted, and the default.
    static let ayuDark = ThemePalette(
        id: "ayu-dark", summary: "dark, warm accents — the default", isDark: true,
        editorBackground: 0x0d1017, panelBackground: 0x0d1017, barBackground: 0x0d1017,
        scrollerKnob: 0x39404e, scrollerSlot: 0x11151d, border: 0x1b1f29,
        selection: 0x193155, lineHighlight: 0x232a36, activeTab: 0x161a24,
        selectedControl: 0x232a36, selectedControlText: 0xe6e9ef, inactiveTab: 0x0d1017,
        hover: 0x1c212b, stripedRow: 0x131721, activeRow: 0x232a36, foreground: 0xbfbdb6,
        dimText: 0x5a6378, gutter: 0x404758, gutterActive: 0x5a6378, cursor: 0xe6b450,
        folderClosed: 0x5a6378, inputBackground: 0x10141c, inputBorder: 0x1a1f2a,
        inputBorderFocused: 0x5a6378, toggleActiveBackground: 0x232a36, diffAddedText: 0x70bf56,
        diffRemovedText: 0xf26d78, raisedSurface: 0x161b24, raisedEdge: 0x2d3442,
        diffAddedBackground: 0x18251b, diffRemovedBackground: 0x2a1a1d,
        diffAddedWordBackground: 0x375b30, diffRemovedWordBackground: 0x70373d, red: 0xf07178,
        green: 0xaad94c, yellow: 0xffb454, orange: 0xff8f40, blue: 0x39bae6, purple: 0xd2a6ff,
        cyan: 0x95e6cb, comment: 0x5a6673, punct: 0x8a8983, syntaxType: 0x39bae6,
        syntaxFunction: 0xffb454, syntaxKeyword: 0xff8f40, syntaxConstant: 0xd2a6ff,
        syntaxString: 0xaad94c, syntaxProperty: 0xf07178,
        matchLine: (start: \.cursor, end: \.orange))

    /// Ayu Light, from the same source: Ayu's hues on a near-white surface, flat
    /// like Ayu Dark — the panel is the code area's colour. Ayu's own light
    /// colours read at 2:1 or less on white; each is darkened, its hue kept,
    /// to the contrast every light palette meets (see `minimumContrast`).
    static let ayuLight = ThemePalette(
        id: "ayu-light", summary: "light, Ayu's warm hues, flat", isDark: false,
        editorBackground: 0xfcfcfc, panelBackground: 0xfcfcfc, barBackground: 0xfcfcfc,
        scrollerKnob: 0xcdd1d6, scrollerSlot: 0xf0f1f3, border: 0xe6e8eb,
        selection: 0xd3e1f5, lineHighlight: 0xeceff2, activeTab: 0xf1f3f5,
        selectedControl: 0xeceff2, selectedControlText: 0x33373c, inactiveTab: 0xfcfcfc,
        hover: 0xf0f2f4, stripedRow: 0xf7f8f9, activeRow: 0xeceff2, foreground: 0x3c4045,
        dimText: 0x8a9199, gutter: 0x8f9297, gutterActive: 0x8a9199, cursor: 0xffaa33,
        folderClosed: 0x8a9199, inputBackground: 0xf3f4f6, inputBorder: 0xe3e6e9,
        inputBorderFocused: 0x8a9199, toggleActiveBackground: 0xeceff2, diffAddedText: 0x377c02,
        diffRemovedText: 0xc13a50, raisedSurface: 0xffffff, raisedEdge: 0xd8dce1,
        diffAddedBackground: 0xe9f5e1, diffRemovedBackground: 0xfdebed,
        diffAddedWordBackground: 0xc6e6b2, diffRemovedWordBackground: 0xf9c8cd, red: 0xc3002b,
        green: 0x4e6900, yellow: 0x845700, orange: 0x984b00, blue: 0x00659f, purple: 0x9021d8,
        cyan: 0x006e53, comment: 0x7c7d81, punct: 0x53575c, syntaxType: 0x00659f,
        syntaxFunction: 0x845700, syntaxKeyword: 0x984b00, syntaxConstant: 0x9021d8,
        syntaxString: 0x4e6900, syntaxProperty: 0xc3002b,
        matchLine: (start: \.orange, end: \.red))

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
        cyan: 0x006e76, comment: 0x77808a, punct: 0x515a64, syntaxType: 0xa53f00,
        syntaxFunction: 0x7c30e7, syntaxKeyword: 0xc80021, syntaxConstant: 0x0059c3,
        syntaxString: 0x003886, syntaxProperty: 0x0059c3,
        matchLine: (start: \.blue, end: \.purple))

    /// Paper Light pairs a near-white paper tone with muted syntax accents.
    static let paperLight = ThemePalette(
        id: "paper-light", summary: "light, near-white paper, muted accents", isDark: false,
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
        cyan: 0x31626d, comment: 0x61686a, punct: 0x50585d, syntaxType: 0x7a5520,
        syntaxFunction: 0x6d4e89, syntaxKeyword: 0x993b4b, syntaxConstant: 0x385e85,
        syntaxString: 0x336457, syntaxProperty: 0x38617a,
        matchLine: (start: \.blue, end: \.purple))

    /// Kami's warm paper, ink-blue emphasis and restrained code colours.
    static let kami = ThemePalette(
        id: "kami", summary: "light, warm paper and ink-blue accents", isDark: false,
        editorBackground: 0xf5f4ed, panelBackground: 0xf0eee6, barBackground: 0xf0eee6,
        scrollerKnob: 0xaca99d, scrollerSlot: 0xe8e6dc, border: 0xd8d5c8,
        selection: 0xe4ecf5, lineHighlight: 0xf0eee6, activeTab: 0xfaf9f5,
        selectedControl: 0xe8e6dc, selectedControlText: 0x1b365d, inactiveTab: 0xf0eee6,
        hover: 0xeae8de, stripedRow: 0xf2f1e9, activeRow: 0xe8e6dc, foreground: 0x3a3a37,
        dimText: 0x504e49, gutter: 0x696861, gutterActive: 0x1b365d, cursor: 0x1b365d,
        folderClosed: 0x504e49, inputBackground: 0xfaf9f5, inputBorder: 0xd8d5c8,
        inputBorderFocused: 0x1b365d, toggleActiveBackground: 0xe8e6dc, diffAddedText: 0x3f5947,
        diffRemovedText: 0x973b38, raisedSurface: 0xfaf9f5, raisedEdge: 0xd8d5c8,
        diffAddedBackground: 0xe8ede4, diffRemovedBackground: 0xf0e0d8,
        diffAddedWordBackground: 0xd4e0d0, diffRemovedWordBackground: 0xe9cfc7, red: 0x973b38,
        green: 0x3f5947, yellow: 0x705325, orange: 0x8b4513, blue: 0x1b365d, purple: 0x504e49,
        cyan: 0x3d5366, comment: 0x6b6a64, punct: 0x504e49, syntaxType: 0x30302e,
        syntaxFunction: 0x30302e, syntaxKeyword: 0x1b365d, syntaxConstant: 0x3d3d3a,
        syntaxString: 0x504e49, syntaxProperty: 0x3d3d3a,
        matchLine: (start: \.blue, end: \.purple))

    /// Kami's dark surfaces with its muted blue, sand and green code colours.
    static let kamiDark = ThemePalette(
        id: "kami-dark", summary: "dark, warm charcoal and muted accents", isDark: true,
        editorBackground: 0x141413, panelBackground: 0x1e1e1c, barBackground: 0x1e1e1c,
        scrollerKnob: 0x595850, scrollerSlot: 0x242420, border: 0x3d3d3a,
        selection: 0x242b33, lineHighlight: 0x21211e, activeTab: 0x292926,
        selectedControl: 0x30302e, selectedControlText: 0xe0ddd3, inactiveTab: 0x1e1e1c,
        hover: 0x282824, stripedRow: 0x191918, activeRow: 0x282b2b, foreground: 0xd7d3c8,
        dimText: 0xa49f93, gutter: 0x8e8a7e, gutterActive: 0xb7cbe1, cursor: 0x84aad6,
        folderClosed: 0x989386, inputBackground: 0x191917, inputBorder: 0x3d3d3a,
        inputBorderFocused: 0x84aad6, toggleActiveBackground: 0x30302e, diffAddedText: 0x8cbb91,
        diffRemovedText: 0xd58982, raisedSurface: 0x30302e, raisedEdge: 0x504e49,
        diffAddedBackground: 0x202b22, diffRemovedBackground: 0x322321,
        diffAddedWordBackground: 0x304737, diffRemovedWordBackground: 0x51332f, red: 0xd58982,
        green: 0x8cbb91, yellow: 0xd6c78c, orange: 0xcbab86, blue: 0x84aad6, purple: 0xb59ccd,
        cyan: 0x99b6bf, comment: 0x989387, punct: 0xb4b1a6, syntaxType: 0xd6c78c,
        syntaxFunction: 0xd6c78c, syntaxKeyword: 0x84aad6, syntaxConstant: 0xcbab86,
        syntaxString: 0x8cbb91, syntaxProperty: 0xb59ccd,
        matchLine: (start: \.blue, end: \.purple))
}
