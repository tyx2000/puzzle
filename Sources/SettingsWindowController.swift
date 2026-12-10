import AppKit

/// Native GUI Settings window replacing the raw settings.json editor flow.
/// Every customizable option (theme, fonts, sizes, line heights, colors)
/// presents recommended presets first and a Custom option at the end.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private enum Tab: Int, CaseIterable {
        case appearance = 0
        case editor = 1
        case colors = 2

        var title: String {
            switch self {
            case .appearance: return "外观与界面"
            case .editor: return "编辑器"
            case .colors: return "配色"
            }
        }
    }

    private static let horizontalPadding: CGFloat = 36
    private static let windowWidth: CGFloat = 700
    private static let maxWindowHeight: CGFloat = 640

    private var activeTab: Tab = .appearance
    private let tabControl = NSSegmentedControl()
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private var selectedColorGroupIndex = 0
    private weak var resetAllColorsButton: NSButton?
    private var settingsObserver: NSObjectProtocol?
    private var isUpdatingInternally = false

    private init() {
        let panel = SettingsPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: 500),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "设置"
        panel.titlebarAppearsTransparent = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.minSize = NSSize(width: 660, height: 320)
        super.init(window: panel)
        panel.delegate = self
        buildChrome(in: panel)
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Settings.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.isUpdatingInternally, self.window?.isVisible == true else { return }
            self.rebuildActiveTab()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func show(relativeTo parent: NSWindow?) {
        guard let window else { return }
        rebuildActiveTab()
        if !window.isVisible {
            if let parent {
                let pf = parent.frame
                let wf = window.frame
                let origin = NSPoint(
                    x: pf.midX - wf.width / 2,
                    y: pf.midY - wf.height / 2
                )
                window.setFrameOrigin(origin)
            } else {
                window.center()
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NSColorPanel.shared.orderOut(nil)
    }

    // MARK: - Chrome

    private func buildChrome(in window: NSWindow) {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        tabControl.segmentCount = Tab.allCases.count
        tabControl.segmentStyle = .texturedRounded
        tabControl.trackingMode = .selectOne
        for tab in Tab.allCases {
            tabControl.setLabel(tab.title, forSegment: tab.rawValue)
            tabControl.setWidth(110, forSegment: tab.rawValue)
        }
        tabControl.selectedSegment = activeTab.rawValue
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(tabControl)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let documentView = FlippedDocumentView()
        documentView.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.edgeInsets = NSEdgeInsets(
            top: 18, left: Self.horizontalPadding, bottom: 22, right: Self.horizontalPadding
        )
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)

        scrollView.documentView = documentView

        root.addSubview(header)
        root.addSubview(divider)
        root.addSubview(scrollView)
        window.contentView = root

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),

            tabControl.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            tabControl.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            divider.topAnchor.constraint(equalTo: header.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
        ])
    }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        guard let tab = Tab(rawValue: sender.selectedSegment) else { return }
        activeTab = tab
        rebuildActiveTab()
    }

    private func applyChange(_ mutation: () -> Void) {
        isUpdatingInternally = true
        mutation()
        Settings.shared.saveAndNotify()
        isUpdatingInternally = false
    }

    private func rebuildActiveTab() {
        let savedScrollY = scrollView.contentView.bounds.origin.y
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        window?.appearance = NSAppearance(named: Theme.palette.isDark ? .darkAqua : .aqua)

        switch activeTab {
        case .appearance: buildAppearanceTab()
        case .editor: buildEditorTab()
        case .colors: buildColorsTab()
        }

        scrollView.contentView.layoutSubtreeIfNeeded()
        fitWindowHeightToContent(animated: window?.isVisible == true)
        scrollView.contentView.layoutSubtreeIfNeeded()
        let maxY = max(0, (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(savedScrollY, maxY)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Resize the window height to fit the active tab's content cleanly (up to `maxWindowHeight`),
    /// keeping the top edge anchored so there is no awkward empty space below short tabs.
    private func fitWindowHeightToContent(animated: Bool) {
        guard let window else { return }
        let contentHeight = contentStack.fittingSize.height
        let titleBarHeight = max(28, window.frame.height - window.contentLayoutRect.height)
        let headerAndDividerHeight: CGFloat = 45
        let desiredHeight = min(Self.maxWindowHeight, max(320, ceil(titleBarHeight + headerAndDividerHeight + contentHeight)))
        var frame = window.frame
        let delta = desiredHeight - frame.height
        guard abs(delta) > 1 else { return }
        frame.origin.y -= delta
        frame.size.height = desiredHeight
        window.setFrame(frame, display: true, animate: animated)
    }

    // MARK: - Tab 1: Appearance & UI

    private func buildAppearanceTab() {
        let s = Settings.shared

        // Theme cards
        addSectionTitle("主题")
        let themeGrid = makeThemeGrid(selectedID: s.theme)
        contentStack.addArrangedSubview(themeGrid)
        pinFullWidth(themeGrid)

        addSeparator()

        // UI Typography
        addSectionTitle("界面文字")
        addRow(
            title: "界面字体",
            control: FontPresetControl(
                currentFont: s.uiFontFamily,
                presets: Self.installedFontPresets(from: ["Monaco", "Menlo", "SF Mono", "Helvetica Neue", "PingFang SC"]),
                onChange: { [weak self] family in
                    self?.applyChange { Settings.shared.uiFontFamily = family }
                }
            )
        )
        addRow(
            title: "界面字号",
            control: NumericPresetControl(
                value: s.uiFontSize,
                presets: [("11", 11), ("12", 12), ("13", 13), ("14", 14)],
                minValue: 8, maxValue: 32, unit: "pt",
                onChange: { [weak self] val in
                    self?.applyChange { Settings.shared.uiFontSize = val }
                }
            )
        )
        addRow(
            title: "文件树行高",
            control: NumericPresetControl(
                value: s.treeLineHeight,
                presets: [("紧凑 18", 18), ("标准 22", 22), ("宽松 26", 26)],
                minValue: 8, maxValue: 200, unit: "pt",
                onChange: { [weak self] val in
                    self?.applyChange { Settings.shared.treeLineHeight = val }
                }
            )
        )

        addSeparator()

        // General behavior
        addSectionTitle("常规行为")
        addToggleRow(
            title: "自动保存",
            subtitle: "切换标签、失焦或关闭窗口时自动保存已修改的文件",
            isOn: s.autoSave,
            onToggle: { [weak self] on in
                self?.applyChange { Settings.shared.autoSave = on }
            }
        )
        addToggleRow(
            title: "行内 Git Blame",
            subtitle: "在光标所在行尾显示最近提交的作者、时间与提交说明",
            isOn: s.showInlineBlame,
            onToggle: { [weak self] on in
                self?.applyChange { Settings.shared.showInlineBlame = on }
            }
        )
    }

    private func makeThemeGrid(selectedID: String) -> NSView {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8
        container.translatesAutoresizingMaskIntoConstraints = false

        let palettes = ThemePalette.all
        let columns = 3
        for rowStart in stride(from: 0, to: palettes.count, by: columns) {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            for idx in rowStart..<min(rowStart + columns, palettes.count) {
                let palette = palettes[idx]
                let card = ThemeCardButton(
                    palette: palette,
                    selected: palette.id == selectedID,
                    onSelect: { [weak self] in
                        self?.applyChange { Settings.shared.theme = palette.id }
                        self?.rebuildActiveTab()
                    }
                )
                row.addArrangedSubview(card)
            }
            container.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        }
        return container
    }

    // MARK: - Tab 2: Editor

    private func buildEditorTab() {
        let s = Settings.shared

        addSectionTitle("代码排版")
        addRow(
            title: "代码字体",
            control: FontPresetControl(
                currentFont: s.fontFamily,
                presets: Self.installedFontPresets(from: ["Monaco", "Menlo", "SF Mono", "JetBrains Mono", "Fira Code", "Cascadia Code", "Iosevka"]),
                onChange: { [weak self] family in
                    self?.applyChange { Settings.shared.fontFamily = family }
                }
            )
        )
        addRow(
            title: "代码字号",
            control: NumericPresetControl(
                value: s.fontSize,
                presets: [("11", 11), ("12", 12), ("13", 13), ("14", 14), ("16", 16)],
                minValue: 6, maxValue: 72, unit: "pt",
                onChange: { [weak self] val in
                    self?.applyChange { Settings.shared.fontSize = val }
                }
            )
        )
        addRow(
            title: "代码行高",
            control: NumericPresetControl(
                value: s.codeLineHeight,
                presets: [("紧凑 20", 20), ("标准 24", 24), ("舒适 27", 27), ("宽松 30", 30)],
                minValue: 8, maxValue: 200, unit: "pt",
                onChange: { [weak self] val in
                    self?.applyChange { Settings.shared.codeLineHeight = val }
                }
            )
        )
        addRow(
            title: "缩进宽度",
            control: NumericPresetControl(
                value: CGFloat(s.tabSize),
                presets: [("2", 2), ("4", 4), ("8", 8)],
                minValue: 1, maxValue: 16, unit: "格",
                onChange: { [weak self] val in
                    self?.applyChange { Settings.shared.tabSize = max(1, min(16, Int(val.rounded()))) }
                }
            )
        )

        addSeparator()

        addSectionTitle("代码阅读辅助")
        addRow(
            title: "缩进标记",
            control: SegmentedOptionControl(
                options: [("关闭", Settings.IndentMarkers.none),
                          ("引导线", .guides),
                          ("空格点", .dots)],
                selected: s.indentMarkers,
                onChange: { [weak self] marker in
                    self?.applyChange { Settings.shared.indentMarkers = marker }
                }
            )
        )
        addRow(
            title: "括号匹配样式",
            control: SegmentedOptionControl(
                options: [("引导线", Settings.BracketMatchStyle.guide),
                          ("字符底色", .background),
                          ("关闭", .none)],
                selected: s.bracketMatchStyle,
                onChange: { [weak self] style in
                    self?.applyChange { Settings.shared.bracketMatchStyle = style }
                    self?.rebuildActiveTab()
                }
            )
        )
        if s.bracketMatchStyle == .background {
            let colorRow = ColorPresetRowView(
                title: "括号匹配底色",
                subtitle: "推荐色在前，末尾可自定义任意颜色",
                currentRGB: s.bracketMatchBackground,
                defaultRGB: Settings.defaultBracketMatchBackground,
                isOverridden: s.bracketMatchBackground != Settings.defaultBracketMatchBackground,
                presets: Settings.recommendedBracketMatchColors,
                onChange: { [weak self] rgb in
                    self?.applyChange { Settings.shared.bracketMatchBackground = rgb }
                },
                onReset: { [weak self] in
                    self?.applyChange { Settings.shared.bracketMatchBackground = Settings.defaultBracketMatchBackground }
                }
            )
            contentStack.addArrangedSubview(colorRow)
            pinFullWidth(colorRow)
        }
        addToggleRow(
            title: "交替行斑马纹",
            subtitle: "隔行绘制极淡底色，长代码行更容易对齐阅读",
            isOn: s.zebraStripes,
            onToggle: { [weak self] on in
                self?.applyChange { Settings.shared.zebraStripes = on }
            }
        )
    }

    // MARK: - Tab 3: Colors

    private func buildColorsTab() {
        let s = Settings.shared
        let basePalette = ThemePalette.named(s.theme) ?? .default
        let groups = Self.colorGroupsWithCommon()

        // Top toolbar: Group selector + Reset all overrides
        let topBar = NSStackView()
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 10
        topBar.translatesAutoresizingMaskIntoConstraints = false

        let groupLabel = NSTextField(labelWithString: "配色分组：")
        groupLabel.font = .systemFont(ofSize: 12, weight: .medium)
        groupLabel.textColor = .secondaryLabelColor

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.controlSize = .regular
        for group in groups {
            popup.addItem(withTitle: group.title)
        }
        let clampedGroup = max(0, min(selectedColorGroupIndex, groups.count - 1))
        selectedColorGroupIndex = clampedGroup
        popup.selectItem(at: clampedGroup)
        popup.target = self
        popup.action = #selector(colorGroupChanged(_:))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let resetAll = NSButton(title: "重置全部配色", target: self, action: #selector(resetAllColorsClicked))
        resetAll.bezelStyle = .rounded
        resetAll.controlSize = .small
        resetAll.isEnabled = !s.themeOverrides.isEmpty
        resetAllColorsButton = resetAll

        topBar.addArrangedSubview(groupLabel)
        topBar.addArrangedSubview(popup)
        topBar.addArrangedSubview(spacer)
        topBar.addArrangedSubview(resetAll)
        contentStack.addArrangedSubview(topBar)
        pinFullWidth(topBar)

        addSeparator()

        let group = groups[clampedGroup]
        for field in group.fields {
            let defaultRGB = basePalette[keyPath: field.path]
            let overrideRGB = s.themeOverrides[field.name]
            let activeRGB = overrideRGB ?? defaultRGB
            let presets = Self.recommendedColors(for: field, basePalette: basePalette)

            let row = ColorPresetRowView(
                title: field.description,
                subtitle: field.name,
                currentRGB: activeRGB,
                defaultRGB: defaultRGB,
                isOverridden: overrideRGB != nil,
                presets: presets,
                onChange: { [weak self] rgb in
                    self?.applyChange {
                        if rgb == defaultRGB {
                            Settings.shared.setThemeOverride(field.name, rgb: nil)
                        } else {
                            Settings.shared.setThemeOverride(field.name, rgb: rgb)
                        }
                    }
                    self?.resetAllColorsButton?.isEnabled = !Settings.shared.themeOverrides.isEmpty
                },
                onReset: { [weak self] in
                    self?.applyChange { Settings.shared.setThemeOverride(field.name, rgb: nil) }
                    self?.resetAllColorsButton?.isEnabled = !Settings.shared.themeOverrides.isEmpty
                }
            )
            contentStack.addArrangedSubview(row)
            pinFullWidth(row)
        }
    }

    @objc private func colorGroupChanged(_ sender: NSPopUpButton) {
        selectedColorGroupIndex = max(0, sender.indexOfSelectedItem)
        rebuildActiveTab()
    }

    @objc private func resetAllColorsClicked() {
        applyChange { Settings.shared.resetThemeOverrides() }
        rebuildActiveTab()
    }

    /// Prepend a curated "常用配色" group so users can tweak the most common colors
    /// immediately on opening the Colors tab, followed by all full palette groups.
    static func colorGroupsWithCommon() -> [(title: String, fields: [ThemePalette.ColorSetting])] {
        let commonNames = [
            "editor_background", "panel_background", "foreground", "selection",
            "cursor", "comment", "syntax_keyword", "syntax_string",
        ]
        let allFields = Dictionary(
            uniqueKeysWithValues: ThemePalette.colorGroups.flatMap(\.fields).map { ($0.name, $0) }
        )
        let commonFields = commonNames.compactMap { allFields[$0] }
        return [("常用配色", commonFields)] + ThemePalette.colorGroups
    }

    /// Filter recommended font families to those actually installed on this Mac,
    /// always keeping a fallback if none match.
    static func installedFontPresets(from candidates: [String]) -> [String] {
        let installed = Set(NSFontManager.shared.availableFontFamilies.map { $0.lowercased() })
        let filtered = candidates.filter { family in
            installed.contains(family.lowercased()) || NSFont(name: family, size: 12) != nil
        }
        return filtered.isEmpty ? [candidates.first ?? "Monaco"] : filtered
    }

    /// Build curated recommended colors for any theme color token, starting with
    /// the theme's own default and unique hues from other built-in themes + curated accents.
    private static func recommendedColors(for field: ThemePalette.ColorSetting,
                                          basePalette: ThemePalette) -> [(name: String, rgb: UInt32)] {
        var result: [(String, UInt32)] = []
        var seen: Set<UInt32> = []
        func appendUnique(_ name: String, _ rgb: UInt32) {
            let clean = rgb & 0xFFFFFF
            guard seen.insert(clean).inserted else { return }
            result.append((name, clean))
        }

        appendUnique("主题默认", basePalette[keyPath: field.path])
        for palette in ThemePalette.all {
            appendUnique(palette.id, palette[keyPath: field.path])
        }

        // Supplement with role-appropriate curated colors if built-in themes share identical values
        let extras: [(String, UInt32)]
        switch field.name {
        case "editor_background", "panel_background", "bar_background", "active_tab", "input_background", "raised_surface":
            extras = [("纯白", 0xFFFFFF), ("暖纸", 0xFAF8F2), ("米灰", 0xF3F1EC), ("浅灰", 0xF6F8FA), ("淡蓝灰", 0xF0F4F8), ("护眼绿", 0xEFF6EE)]
        case "selection", "active_row", "hover", "striped_row":
            extras = [("浅天蓝", 0xC8E1FF), ("柔蓝灰", 0xDEE9ED), ("浅暖灰", 0xEAE8DE), ("薄荷浅", 0xDCEFE6), ("浅琥珀", 0xF6EBD0)]
        case "cursor", "input_border_focused", "gutter_active":
            extras = [("海军蓝", 0x0969DA), ("深青蓝", 0x1B365D), ("翡翠绿", 0x1A7F37), ("玫红", 0xB1004D), ("深紫", 0x720EC8), ("琥珀橙", 0xA74200)]
        default:
            extras = [("深蓝", 0x004CC8), ("绛红", 0xB1004D), ("森绿", 0x006319), ("紫罗兰", 0x720EC8), ("赭橙", 0x924100), ("深青", 0x005F73)]
        }
        for (name, rgb) in extras where result.count < 7 {
            appendUnique(name, rgb)
        }
        return Array(result.prefix(7))
    }

    // MARK: - Layout Helpers

    private func pinFullWidth(_ view: NSView) {
        view.widthAnchor.constraint(
            equalTo: contentStack.widthAnchor,
            constant: -Self.horizontalPadding * 2
        ).isActive = true
    }

    private func addSectionTitle(_ text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        contentStack.addArrangedSubview(label)
    }

    private func addSeparator() {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(box)
        pinFullWidth(box)
    }

    private func addRow(title: String, control: NSView) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12.5, weight: .regular)
        label.textColor = .labelColor
        label.alignment = .left
        label.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        row.addArrangedSubview(label)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(control)
        contentStack.addArrangedSubview(row)
        pinFullWidth(row)
    }

    private func addToggleRow(title: String, subtitle: String, isOn: Bool, onToggle: @escaping (Bool) -> Void) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor

        let subLabel = NSTextField(labelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byWordWrapping

        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let toggle = ToggleSwitch(isOn: isOn, onToggle: onToggle)
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(toggle)

        contentStack.addArrangedSubview(row)
        pinFullWidth(row)
    }
}

// MARK: - Supporting Views & Controls

private final class SettingsPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class ToggleSwitch: NSSwitch {
    private let onToggle: (Bool) -> Void

    init(isOn: Bool, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        super.init(frame: .zero)
        state = isOn ? .on : .off
        controlSize = .small
        target = self
        action = #selector(switched)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func switched() {
        onToggle(state == .on)
    }
}

/// Visual theme preview card showing editor, sidebar, and accent colors.
private final class ThemeCardButton: NSView {
    private let palette: ThemePalette
    private let isSelected: Bool
    private let onSelect: () -> Void
    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(palette: ThemePalette, selected: Bool, onSelect: @escaping () -> Void) {
        self.palette = palette
        self.isSelected = selected
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 62).isActive = true
        toolTip = palette.summary
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onSelect() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSColor(srgbHex: palette.editorBackground).setFill()
        path.fill()

        // Sidebar strip on left
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let sidebarRect = NSRect(x: rect.minX, y: rect.minY, width: rect.width * 0.28, height: rect.height)
        NSColor(srgbHex: palette.panelBackground).setFill()
        sidebarRect.fill()

        NSColor(srgbHex: palette.divider).setFill()
        NSRect(x: sidebarRect.maxX, y: rect.minY, width: 1, height: rect.height).fill()

        // Mini code lines preview
        let colors = [palette.syntax.keyword, palette.syntax.function, palette.syntax.string]
        let widths: [CGFloat] = [0.38, 0.52, 0.30]
        for i in 0..<3 {
            let lineRect = NSRect(
                x: sidebarRect.maxX + 8,
                y: rect.maxY - 14 - CGFloat(i) * 8,
                width: (rect.width - sidebarRect.width - 18) * widths[i],
                height: 3
            )
            NSColor(srgbHex: colors[i]).setFill()
            NSBezierPath(roundedRect: lineRect, xRadius: 1.5, yRadius: 1.5).fill()
        }

        // Theme label at bottom
        let title = palette.id
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: isSelected ? .semibold : .medium),
            .foregroundColor: NSColor(srgbHex: palette.foreground),
        ]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(
            at: NSPoint(x: sidebarRect.maxX + 8, y: rect.minY + 6),
            withAttributes: attrs
        )
        _ = size
        NSGraphicsContext.restoreGraphicsState()

        // Selection or hover border
        if isSelected {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2.0
            path.stroke()
        } else {
            (isHovered ? NSColor.secondaryLabelColor : NSColor(srgbHex: palette.border)).setStroke()
            path.lineWidth = 1.0
            path.stroke()
        }
    }
}

/// Recommended font popup with a "自定义…" option at the end.
private final class FontPresetControl: NSStackView, NSTextFieldDelegate {
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let customField = NSTextField()
    private let presets: [String]
    private let onChange: (String) -> Void
    private var customSelected = false

    init(currentFont: String, presets: [String], onChange: @escaping (String) -> Void) {
        self.presets = presets
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8

        for font in presets {
            popup.addItem(withTitle: font)
        }
        popup.menu?.addItem(.separator())
        popup.addItem(withTitle: "自定义…")
        popup.target = self
        popup.action = #selector(popupChanged)

        customField.placeholderString = "输入已安装字体名并回车"
        customField.font = .systemFont(ofSize: 12)
        customField.delegate = self
        customField.translatesAutoresizingMaskIntoConstraints = false
        customField.widthAnchor.constraint(equalToConstant: 170).isActive = true

        if let idx = presets.firstIndex(where: { $0.caseInsensitiveCompare(currentFont) == .orderedSame }) {
            popup.selectItem(at: idx)
            customField.isHidden = true
        } else {
            popup.selectItem(at: popup.numberOfItems - 1)
            customField.stringValue = currentFont
            customField.isHidden = false
            customSelected = true
        }

        addArrangedSubview(popup)
        addArrangedSubview(customField)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func popupChanged() {
        let idx = popup.indexOfSelectedItem
        if idx < presets.count {
            customSelected = false
            customField.isHidden = true
            onChange(presets[idx])
        } else {
            customSelected = true
            customField.isHidden = false
            window?.makeFirstResponder(customField)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard customSelected else { return }
        let name = customField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            onChange(name)
        }
    }
}

/// Recommended numeric preset chips with a "自定义" option at the end.
private final class NumericPresetControl: NSStackView, NSTextFieldDelegate {
    private let segmented = NSSegmentedControl()
    private let customField = NSTextField()
    private let stepper = NSStepper()
    private let unitLabel = NSTextField(labelWithString: "")
    private let presets: [(String, CGFloat)]
    private let minValue: CGFloat
    private let maxValue: CGFloat
    private let onChange: (CGFloat) -> Void

    init(value: CGFloat,
         presets: [(String, CGFloat)],
         minValue: CGFloat,
         maxValue: CGFloat,
         unit: String,
         onChange: @escaping (CGFloat) -> Void) {
        self.presets = presets
        self.minValue = minValue
        self.maxValue = maxValue
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8

        segmented.segmentCount = presets.count + 1
        segmented.segmentStyle = .rounded
        segmented.trackingMode = .selectOne
        for (i, item) in presets.enumerated() {
            segmented.setLabel(item.0, forSegment: i)
        }
        segmented.setLabel("自定义", forSegment: presets.count)
        segmented.target = self
        segmented.action = #selector(segmentChanged)

        customField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        customField.alignment = .right
        customField.delegate = self
        customField.translatesAutoresizingMaskIntoConstraints = false
        customField.widthAnchor.constraint(equalToConstant: 48).isActive = true

        stepper.minValue = Double(minValue)
        stepper.maxValue = Double(maxValue)
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.controlSize = .small
        stepper.target = self
        stepper.action = #selector(stepperChanged)

        unitLabel.stringValue = unit
        unitLabel.font = .systemFont(ofSize: 11.5)
        unitLabel.textColor = .secondaryLabelColor

        addArrangedSubview(segmented)
        addArrangedSubview(customField)
        addArrangedSubview(stepper)
        addArrangedSubview(unitLabel)

        sync(value: value)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func sync(value: CGFloat) {
        let clamped = max(minValue, min(maxValue, value))
        customField.stringValue = String(Int(clamped.rounded()))
        stepper.doubleValue = Double(clamped)
        if let idx = presets.firstIndex(where: { abs($0.1 - clamped) < 0.5 }) {
            segmented.selectedSegment = idx
            setCustomControlsHidden(true)
        } else {
            segmented.selectedSegment = presets.count
            setCustomControlsHidden(false)
        }
    }

    private func setCustomControlsHidden(_ hidden: Bool) {
        customField.isHidden = hidden
        stepper.isHidden = hidden
        unitLabel.isHidden = hidden
    }

    @objc private func segmentChanged() {
        let idx = segmented.selectedSegment
        if idx < presets.count {
            let val = presets[idx].1
            sync(value: val)
            onChange(val)
        } else {
            setCustomControlsHidden(false)
            window?.makeFirstResponder(customField)
        }
    }

    @objc private func stepperChanged() {
        let val = CGFloat(stepper.doubleValue)
        customField.stringValue = String(Int(val.rounded()))
        onChange(val)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let parsed = Double(customField.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
        let clamped = max(minValue, min(maxValue, CGFloat(parsed)))
        customField.stringValue = String(Int(clamped.rounded()))
        stepper.doubleValue = Double(clamped)
        onChange(clamped)
    }
}

/// Generic segmented control for enum options.
private final class SegmentedOptionControl<T: Equatable>: NSSegmentedControl {
    private let options: [(String, T)]
    private let onChange: (T) -> Void

    init(options: [(String, T)], selected: T, onChange: @escaping (T) -> Void) {
        self.options = options
        self.onChange = onChange
        super.init(frame: .zero)
        segmentCount = options.count
        segmentStyle = .rounded
        trackingMode = .selectOne
        for (i, option) in options.enumerated() {
            setLabel(option.0, forSegment: i)
        }
        if let idx = options.firstIndex(where: { $0.1 == selected }) {
            selectedSegment = idx
        }
        target = self
        action = #selector(changed)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() {
        let idx = selectedSegment
        guard options.indices.contains(idx) else { return }
        onChange(options[idx].1)
    }
}

/// A color setting row showing recommended swatches first, followed by a Custom color well at the end.
/// Updates its own visual state in place so live NSColorPanel dragging never detaches the well.
private final class ColorPresetRowView: NSView {
    private let defaultRGB: UInt32
    private let presets: [(name: String, rgb: UInt32)]
    private let onChange: (UInt32) -> Void
    private let onReset: () -> Void
    private let colorWell = NSColorWell()
    private let hexLabel = NSTextField(labelWithString: "")
    private let resetBtn = NSButton()
    private let customLabel = NSTextField(labelWithString: "自定义")
    private var swatchButtons: [(rgb: UInt32, button: SwatchCircleButton)] = []

    init(title: String,
         subtitle: String,
         currentRGB: UInt32,
         defaultRGB: UInt32,
         isOverridden: Bool,
         presets: [(name: String, rgb: UInt32)],
         onChange: @escaping (UInt32) -> Void,
         onReset: @escaping () -> Void) {
        self.defaultRGB = defaultRGB & 0xFFFFFF
        self.presets = presets
        self.onChange = onChange
        self.onReset = onReset
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let root = NSStackView()
        root.orientation = .horizontal
        root.alignment = .centerY
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false

        // Left side: title + key subtitle
        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.toolTip = "\(title) (\(subtitle))"
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subLabel = NSTextField(labelWithString: subtitle)
        subLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        subLabel.textColor = .tertiaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail

        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // Right side: recommended swatches + custom well + hex + reset
        let controls = NSStackView()
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 6

        for preset in presets {
            let clean = preset.rgb & 0xFFFFFF
            let dot = SwatchCircleButton(
                rgb: clean,
                name: preset.name,
                isSelected: false,
                isDefault: clean == self.defaultRGB,
                onSelect: { [weak self] in
                    guard let self else { return }
                    self.syncDisplay(rgb: clean, overridden: clean != self.defaultRGB)
                    self.onChange(clean)
                }
            )
            swatchButtons.append((clean, dot))
            controls.addArrangedSubview(dot)
        }

        // Divider before Custom option
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        sep.widthAnchor.constraint(equalToConstant: 1).isActive = true
        sep.heightAnchor.constraint(equalToConstant: 16).isActive = true
        controls.addArrangedSubview(sep)

        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 30).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 20).isActive = true
        colorWell.target = self
        colorWell.action = #selector(colorWellChanged)
        colorWell.toolTip = "自定义任意颜色"

        hexLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        hexLabel.textColor = .secondaryLabelColor
        hexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        resetBtn.title = "重置"
        resetBtn.target = self
        resetBtn.action = #selector(resetClicked)
        resetBtn.bezelStyle = .inline
        resetBtn.font = .systemFont(ofSize: 10.5, weight: .medium)

        controls.addArrangedSubview(customLabel)
        controls.addArrangedSubview(colorWell)
        controls.addArrangedSubview(hexLabel)
        controls.addArrangedSubview(resetBtn)

        root.addArrangedSubview(textStack)
        root.addArrangedSubview(spacer)
        root.addArrangedSubview(controls)
        addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])

        syncDisplay(rgb: currentRGB & 0xFFFFFF, overridden: isOverridden)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func syncDisplay(rgb: UInt32, overridden: Bool, updateWell: Bool = true) {
        let clean = rgb & 0xFFFFFF
        hexLabel.stringValue = String(format: "#%06X", clean)
        resetBtn.isHidden = !overridden
        var matchedPreset = false
        for item in swatchButtons {
            let selected = item.rgb == clean
            if selected { matchedPreset = true }
            item.button.isSelected = selected
        }
        customLabel.stringValue = matchedPreset ? "自定义" : "自定义 ✓"
        customLabel.font = .systemFont(ofSize: 11, weight: matchedPreset ? .regular : .semibold)
        customLabel.textColor = matchedPreset ? .secondaryLabelColor : .controlAccentColor
        if updateWell {
            colorWell.color = NSColor(srgbHex: clean)
        }
    }

    @objc private func colorWellChanged() {
        guard let rgb = colorWell.color.srgbHexValue else { return }
        syncDisplay(rgb: rgb, overridden: rgb != defaultRGB, updateWell: false)
        onChange(rgb)
    }

    @objc private func resetClicked() {
        syncDisplay(rgb: defaultRGB, overridden: false)
        onReset()
    }
}

private final class SwatchCircleButton: NSView {
    private let rgb: UInt32
    var isSelected: Bool {
        didSet { if oldValue != isSelected { needsDisplay = true } }
    }
    private let isDefault: Bool
    private let onSelect: () -> Void
    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(rgb: UInt32, name: String, isSelected: Bool, isDefault: Bool, onSelect: @escaping () -> Void) {
        self.rgb = rgb & 0xFFFFFF
        self.isSelected = isSelected
        self.isDefault = isDefault
        self.onSelect = onSelect
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        toolTip = "\(name) (\(String(format: "#%06X", self.rgb)))"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onSelect() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let fillRect = bounds.insetBy(dx: 3, dy: 3)
        let circle = NSBezierPath(ovalIn: fillRect)
        NSColor(srgbHex: rgb).setFill()
        circle.fill()

        NSColor.black.withAlphaComponent(0.18).setStroke()
        circle.lineWidth = 0.75
        circle.stroke()

        if isSelected {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 1.8
            ring.stroke()
        } else if isHovered {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            NSColor.secondaryLabelColor.setStroke()
            ring.lineWidth = 1.2
            ring.stroke()
        }
    }
}

private extension NSColor {
    convenience init(srgbHex rgb: UInt32) {
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var srgbHexValue: UInt32? {
        guard let srgb = usingColorSpace(.sRGB) else { return nil }
        let r = UInt32(max(0, min(255, (srgb.redComponent * 255).rounded())))
        let g = UInt32(max(0, min(255, (srgb.greenComponent * 255).rounded())))
        let b = UInt32(max(0, min(255, (srgb.blueComponent * 255).rounded())))
        return (r << 16) | (g << 8) | b
    }
}
