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
    private(set) var editorBackground: UInt32
    private(set) var panelBackground: UInt32
    private(set) var barBackground: UInt32
    private(set) var scrollerKnob: UInt32
    private(set) var scrollerSlot: UInt32
    private(set) var border: UInt32
    private(set) var selection: UInt32
    private(set) var lineHighlight: UInt32
    private(set) var activeTab: UInt32
    private(set) var selectedControl: UInt32
    private(set) var selectedControlText: UInt32
    private(set) var inactiveTab: UInt32
    private(set) var hover: UInt32
    private(set) var stripedRow: UInt32
    private(set) var activeRow: UInt32

    // Text
    private(set) var foreground: UInt32
    private(set) var dimText: UInt32
    private(set) var gutter: UInt32
    private(set) var gutterActive: UInt32
    private(set) var cursor: UInt32
    private(set) var folderClosed: UInt32

    // Inputs
    private(set) var inputBackground: UInt32
    private(set) var inputBorder: UInt32
    private(set) var inputBorderFocused: UInt32
    private(set) var toggleActiveBackground: UInt32

    // Diffs
    private(set) var diffAddedText: UInt32
    private(set) var diffRemovedText: UInt32
    private(set) var raisedSurface: UInt32
    private(set) var raisedEdge: UInt32
    private(set) var diffAddedBackground: UInt32
    private(set) var diffRemovedBackground: UInt32
    private(set) var diffAddedWordBackground: UInt32
    private(set) var diffRemovedWordBackground: UInt32

    // Accent hues
    private(set) var red: UInt32
    private(set) var green: UInt32
    private(set) var yellow: UInt32
    private(set) var orange: UInt32
    private(set) var blue: UInt32
    private(set) var purple: UInt32
    private(set) var cyan: UInt32
    private(set) var comment: UInt32
    private(set) var punct: UInt32

    struct SyntaxColors {
        fileprivate(set) var keyword: UInt32
        fileprivate(set) var type: UInt32
        fileprivate(set) var function: UInt32
        fileprivate(set) var constant: UInt32
        fileprivate(set) var string: UInt32
        fileprivate(set) var property: UInt32

        // Keep roles recognizable when switching between light themes.
        static let light = SyntaxColors(
            keyword: 0xb1004d, type: 0x924100, function: 0x720ec8,
            constant: 0x004cc8, string: 0x006319, property: 0x005f73)
    }

    private(set) var syntax: SyntaxColors

    private(set) var appliedOverrides: [String: UInt32] = [:]
    private var customMatchLineStart: UInt32?
    private var customMatchLineEnd: UInt32?
    private var customDivider: UInt32?
    private var customIndentGuide: UInt32?

    // The active pair's line
    /// The two hues the line between a matched pair runs through, from its
    /// opening end to its closing one: two of the palette's own, its accent
    /// and a neighbour, so the line reads as the theme's.
    let matchLine: (start: KeyPath<ThemePalette, UInt32>, end: KeyPath<ThemePalette, UInt32>)
    private(set) var matchLineStart: UInt32 {
        get { customMatchLineStart ?? softened(self[keyPath: matchLine.start]) }
        set { customMatchLineStart = newValue }
    }
    private(set) var matchLineEnd: UInt32 {
        get { customMatchLineEnd ?? softened(self[keyPath: matchLine.end]) }
        set { customMatchLineEnd = newValue }
    }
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
    private(set) var divider: UInt32 {
        get { customDivider ?? mixed(border, into: panelBackground, keeping: Self.dividerStrength) }
        set { customDivider = newValue }
    }
    /// How much of its contrast with the panel a divider keeps.
    static let dividerStrength = 0.35
    /// How much of the gutter colour an indent guide is drawn with, in the
    /// tree and in the code alike: half, taken back as a divider is.
    static let indentGuideStrength = 0.5 * dividerStrength

    /// The example shows the guide composited on the editor background. When
    /// drawing the default guide, keep the alpha so row stripes show through.
    private(set) var indentGuide: UInt32 {
        get { customIndentGuide ?? mixed(gutter, into: editorBackground, keeping: Self.indentGuideStrength) }
        set { customIndentGuide = newValue }
    }

    var indentGuideInk: (rgb: UInt32, alpha: CGFloat) {
        if let customIndentGuide { return (customIndentGuide, 1) }
        return (gutter, Self.indentGuideStrength)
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
    struct ColorSetting {
        let name: String
        let path: WritableKeyPath<ThemePalette, UInt32>
        let description: String

        fileprivate init(_ name: String, _ path: WritableKeyPath<ThemePalette, UInt32>,
                         _ description: String) {
            self.name = name
            self.path = path
            self.description = description
        }
    }

    // The same list applies overrides and documents their examples in settings.
    static let colorGroups: [(title: String, fields: [ColorSetting])] = [
        ("语法高亮", [
            .init("syntax_keyword", \.syntax.keyword, "关键字和三元运算符"),
            .init("syntax_type", \.syntax.type, "类型名和构造器"),
            .init("syntax_function", \.syntax.function, "函数名和方法名"),
            .init("syntax_constant", \.syntax.constant, "数字、布尔值、常量及参数"),
            .init("syntax_string", \.syntax.string, "字符串文字"),
            .init("syntax_property", \.syntax.property, "属性、成员和对象键"),
            .init("comment", \.comment, "代码注释"),
            .init("punctuation", \.punct, "普通标点和括号字符"),
        ]),
        ("界面和交互状态", [
            .init("editor_background", \.editorBackground, "代码编辑区底色"),
            .init("panel_background", \.panelBackground, "侧边栏和面板底色"),
            .init("bar_background", \.barBackground, "顶部栏及标签栏底色"),
            .init("scroller_knob", \.scrollerKnob, "滚动条滑块颜色"),
            .init("scroller_slot", \.scrollerSlot, "滚动条轨道颜色"),
            .init("border", \.border, "控件边框及默认分隔线的基色"),
            .init("selection", \.selection, "编辑器文本选区底色"),
            .init("line_highlight", \.lineHighlight, "差异对比分块标题和 Git 列表悬停底色"),
            .init("active_tab", \.activeTab, "活动标签及部分可用控件底色"),
            .init("selected_control", \.selectedControl, "选中控件底色"),
            .init("selected_control_text", \.selectedControlText, "选中控件文字颜色"),
            .init("inactive_tab", \.inactiveTab, "非活动标签及部分不可用控件底色"),
            .init("hover", \.hover, "鼠标悬停时的底色"),
            .init("striped_row", \.stripedRow, "编辑器和列表的交替行底色"),
            .init("active_row", \.activeRow, "列表选中行和状态徽标底色"),
        ]),
        ("文字、行号与光标", [
            .init("foreground", \.foreground, "普通代码和部分界面文字颜色"),
            .init("dim_text", \.dimText, "次要文字和提示颜色"),
            .init("gutter", \.gutter, "非活动行号及默认缩进标记颜色"),
            .init("gutter_active", \.gutterActive, "活动行号和强调提示颜色"),
            .init("cursor", \.cursor, "编辑器光标的颜色，也用于生成当前行底色"),
            .init("folder_closed", \.folderClosed, "收起的文件夹图标颜色"),
        ]),
        ("输入控件", [
            .init("input_background", \.inputBackground, "输入框底色"),
            .init("input_border", \.inputBorder, "输入框边框颜色"),
            .init("input_border_focused", \.inputBorderFocused, "输入框聚焦时的边框颜色"),
            .init("toggle_active_background", \.toggleActiveBackground, "搜索选项开关启用时的底色"),
        ]),
        ("Git 差异", [
            .init("diff_added_text", \.diffAddedText, "新增行的文字颜色"),
            .init("diff_removed_text", \.diffRemovedText, "删除行的文字颜色"),
            .init("raised_surface", \.raisedSurface, "差异浮层底色"),
            .init("raised_edge", \.raisedEdge, "差异浮层边缘颜色"),
            .init("diff_added_background", \.diffAddedBackground, "新增行的底色"),
            .init("diff_removed_background", \.diffRemovedBackground, "删除行的底色"),
            .init("diff_added_word_background", \.diffAddedWordBackground, "行内新增片段的底色"),
            .init("diff_removed_word_background", \.diffRemovedWordBackground, "行内删除片段的底色"),
        ]),
        ("共用强调色", [
            .init("red", \.red, "标签、内置变量、普通搜索匹配线等共用红色"),
            .init("green", \.green, "Git 新增和未跟踪状态等共用绿色"),
            .init("yellow", \.yellow, "语法注解、当前搜索匹配线等共用黄色"),
            .init("orange", \.orange, "Git 分离 HEAD 和图线等共用橙色"),
            .init("blue", \.blue, "链接、Git 修改状态等共用蓝色"),
            .init("purple", \.purple, "远端分支、部分编辑器标记等共用紫色"),
            .init("cyan", \.cyan, "运算符、转义字符和特殊标点等共用青色"),
        ]),
        ("分隔线与引导线", [
            .init("divider", \.divider, "面板和布局区域之间的细分隔线"),
            .init("match_line_start", \.matchLineStart, "括号匹配引导线的起始颜色"),
            .init("match_line_end", \.matchLineEnd, "括号匹配引导线的结束颜色"),
            .init("indent_guide", \.indentGuide, "代码区和文件树的缩进线颜色"),
        ]),
    ]

    func overriding(_ colors: [String: UInt32]) -> ThemePalette {
        guard !colors.isEmpty else { return self }
        var result = self
        for group in Self.colorGroups {
            for field in group.fields {
                guard let color = colors[field.name] else { continue }
                result[keyPath: field.path] = color
                result.appliedOverrides[field.name] = color
            }
        }
        return result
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
