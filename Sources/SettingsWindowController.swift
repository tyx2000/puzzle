import AppKit
import CoreText

/// Native GUI Settings window replacing the raw settings.json editor flow.
/// Every customizable option (theme, fonts, sizes, line heights) presents
/// recommended presets first and a Custom option at the end.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private enum Tab: Int, CaseIterable {
        case appearance = 0
        case editor = 1

        var title: String {
            switch self {
            case .appearance: return "外观与界面"
            case .editor: return "编辑器"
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
        if NSColorPanel.sharedColorPanelExists {
            NSColorPanel.shared.orderOut(nil)
        }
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

    var headerTabControlForTesting: NSSegmentedControl { tabControl }
    func rebuildForTesting() { rebuildActiveTab() }

    private func rebuildActiveTab() {
        let savedScrollY = scrollView.contentView.bounds.origin.y
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if activeTab != .editor || Settings.shared.bracketMatchStyle != .background,
           NSColorPanel.sharedColorPanelExists {
            NSColorPanel.shared.orderOut(nil)
        }
        window?.appearance = NSAppearance(named: Settings.shared.resolvedTheme.isDark ? .darkAqua : .aqua)

        switch activeTab {
        case .appearance: buildAppearanceTab()
        case .editor: buildEditorTab()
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
                sectionsProvider: {
                    Self.fontMenuSections(
                        recommended: ["Monaco", "Menlo", "SF Mono", "Space Grotesk", "Helvetica Neue", "PingFang SC"],
                        preferMonospace: false
                    )
                },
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
            for offset in 0..<columns {
                let idx = rowStart + offset
                if idx < palettes.count {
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
                } else {
                    let spacer = NSView()
                    spacer.translatesAutoresizingMaskIntoConstraints = false
                    spacer.heightAnchor.constraint(equalToConstant: 62).isActive = true
                    row.addArrangedSubview(spacer)
                }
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
                sectionsProvider: {
                    Self.fontMenuSections(
                        recommended: ["Monaco", "Menlo", "SF Mono", "JetBrains Mono", "Space Mono", "Fira Code", "Cascadia Code", "Iosevka"],
                        preferMonospace: true
                    )
                },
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

    struct FontMenuSection: Equatable {
        let title: String?
        let families: [String]
    }

    /// Query CoreText directly so fonts installed while Puzzle is running appear
    /// immediately without restarting (NSFontManager caches its family list per process).
    static func liveInstalledFontFamilies() -> [String] {
        let raw = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
        var seen = Set<String>()
        var unique: [String] = []
        for family in raw where !family.hasPrefix(".") {
            let key = family.lowercased()
            if seen.insert(key).inserted { unique.append(family) }
        }
        return unique.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func liveMonospacedFontFamilies() -> Set<String> {
        let desc = CTFontDescriptorCreateWithAttributes([
            kCTFontTraitsAttribute: [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitMonoSpace.rawValue]
        ] as CFDictionary)
        let matches = (CTFontDescriptorCreateMatchingFontDescriptors(desc, nil) as? [CTFontDescriptor]) ?? []
        var families = Set<String>()
        for match in matches {
            if let family = CTFontDescriptorCopyAttribute(match, kCTFontFamilyNameAttribute) as? String,
               !family.hasPrefix(".") {
                families.insert(family.lowercased())
            }
        }
        return families
    }

    /// Filter recommended font families to those actually installed on this Mac,
    /// always keeping a fallback if none match.
    static func installedFontPresets(from candidates: [String]) -> [String] {
        let installed = Set(liveInstalledFontFamilies().map { $0.lowercased() })
        let filtered = candidates.filter { family in
            installed.contains(family.lowercased())
                || NSFontDescriptor(fontAttributes: [.family: family])
                    .matchingFontDescriptor(withMandatoryKeys: [.family]) != nil
                || NSFont(name: family, size: 12) != nil
        }
        return filtered.isEmpty ? [candidates.first ?? "Monaco"] : filtered
    }

    /// Build grouped font sections: recommended installed presets first, then
    /// all other live-installed system fonts (split into monospaced + other
    /// when `preferMonospace` is true) so newly installed fonts always appear.
    static func fontMenuSections(recommended: [String], preferMonospace: Bool) -> [FontMenuSection] {
        let allLive = liveInstalledFontFamilies()
        let installedLower = Set(allLive.map { $0.lowercased() })
        var used = Set<String>()
        var top: [String] = []
        for candidate in recommended {
            let key = candidate.lowercased()
            guard !used.contains(key) else { continue }
            let isAvailable = installedLower.contains(key)
                || NSFontDescriptor(fontAttributes: [.family: candidate])
                    .matchingFontDescriptor(withMandatoryKeys: [.family]) != nil
            if isAvailable {
                used.insert(key)
                top.append(candidate)
            }
        }
        if top.isEmpty {
            let fallback = recommended.first ?? "Monaco"
            used.insert(fallback.lowercased())
            top.append(fallback)
        }

        let remaining = allLive.filter { !used.contains($0.lowercased()) }
        var sections: [FontMenuSection] = [FontMenuSection(title: nil, families: top)]
        if preferMonospace {
            let monoSet = liveMonospacedFontFamilies()
            let otherMono = remaining.filter { monoSet.contains($0.lowercased()) }
            let otherAll = remaining.filter { !monoSet.contains($0.lowercased()) }
            if !otherMono.isEmpty {
                sections.append(FontMenuSection(title: "其他等宽字体", families: otherMono))
            }
            if !otherAll.isEmpty {
                sections.append(FontMenuSection(title: "其他已安装字体", families: otherAll))
            }
        } else if !remaining.isEmpty {
            sections.append(FontMenuSection(title: "所有已安装字体", families: remaining))
        }
        return sections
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
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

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
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard wasPressed else { return }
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

/// Grouped font selector showing recommended presets, all live-installed system
/// fonts (refreshed lazily on every open), and a "自定义…" option at the end,
/// inside a bounded-height themed scrollable popover so large font lists never
/// span the entire screen height.
final class FontPresetControl: NSStackView, NSTextFieldDelegate, NSPopoverDelegate {
    static let maxMenuHeight: CGFloat = 320

    private let triggerButton = ThemedFontTriggerButton()
    private let customField = NSTextField()
    private let sectionsProvider: () -> [SettingsWindowController.FontMenuSection]
    private let onChange: (String) -> Void
    private var selectedFont: String
    private var customSelected = false
    private var popover: NSPopover?
    private var pickerVC: FontPickerMenuViewController?

    init(currentFont: String,
         sectionsProvider: @escaping () -> [SettingsWindowController.FontMenuSection],
         onChange: @escaping (String) -> Void) {
        self.selectedFont = currentFont
        self.sectionsProvider = sectionsProvider
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8

        triggerButton.translatesAutoresizingMaskIntoConstraints = false
        triggerButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        triggerButton.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true
        triggerButton.heightAnchor.constraint(equalToConstant: 26).isActive = true
        triggerButton.onClick = { [weak self] in self?.togglePopover() }

        customField.placeholderString = "输入已安装字体名并回车"
        customField.font = .systemFont(ofSize: 12)
        customField.textColor = Theme.foreground
        customField.backgroundColor = Theme.inputBackground
        customField.drawsBackground = true
        customField.isBezeled = true
        customField.bezelStyle = .roundedBezel
        customField.delegate = self
        customField.translatesAutoresizingMaskIntoConstraints = false
        customField.widthAnchor.constraint(equalToConstant: 170).isActive = true

        syncSelectionState(sections: sectionsProvider(), preserveCustomMode: false)

        addArrangedSubview(triggerButton)
        addArrangedSubview(customField)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { closePopover() }
    }

    private var lastTransientCloseEventNumber: Int?

    deinit {
        popover?.delegate = nil
        popover?.close()
    }

    private func syncSelectionState(sections: [SettingsWindowController.FontMenuSection],
                                    preserveCustomMode: Bool) {
        let allFamilies = sections.flatMap(\.families)
        if !preserveCustomMode,
           let matched = allFamilies.first(where: {
               $0.caseInsensitiveCompare(selectedFont) == .orderedSame
           }) {
            selectedFont = matched
            triggerButton.title = matched
            customField.isHidden = true
            customSelected = false
        } else {
            triggerButton.title = "自定义…"
            if !preserveCustomMode { customField.stringValue = selectedFont }
            customField.isHidden = false
            customSelected = true
        }
    }

    private func buildPickerViewController() -> FontPickerMenuViewController {
        let sections = sectionsProvider()
        let vc = FontPickerMenuViewController(
            sections: sections,
            selectedFamily: customSelected ? nil : selectedFont,
            isCustomSelected: customSelected,
            maxHeight: Self.maxMenuHeight
        )
        vc.onSelectFamily = { [weak self] family in
            guard let self else { return }
            self.selectedFont = family
            self.customSelected = false
            self.triggerButton.title = family
            self.customField.isHidden = true
            self.closePopover()
            self.onChange(family)
        }
        vc.onSelectCustom = { [weak self] in
            guard let self else { return }
            self.customSelected = true
            self.triggerButton.title = "自定义…"
            self.customField.isHidden = false
            self.closePopover()
            self.window?.makeFirstResponder(self.customField)
        }
        vc.onCancel = { [weak self] in
            self?.closePopover()
        }
        return vc
    }

    private func togglePopover() {
        if let closedEventNumber = lastTransientCloseEventNumber,
           NSApp?.currentEvent?.eventNumber == closedEventNumber {
            lastTransientCloseEventNumber = nil
            return
        }
        lastTransientCloseEventNumber = nil
        if let popover, popover.isShown {
            closePopover()
            return
        }
        let vc = buildPickerViewController()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = vc
        pop.contentSize = vc.preferredContentSize
        pop.appearance = NSAppearance(named: Theme.palette.isDark ? .darkAqua : .aqua)
        pickerVC = vc
        popover = pop
        triggerButton.isMenuOpen = true
        pop.show(relativeTo: triggerButton.bounds, of: triggerButton, preferredEdge: .maxY)
        vc.scrollSelectedIntoView()
        vc.focusMenu()
    }

    private func closePopover() {
        let closing = popover
        closing?.delegate = nil
        popover = nil
        pickerVC = nil
        triggerButton.isMenuOpen = false
        closing?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        if let event = NSApp?.currentEvent, event.type == .leftMouseDown {
            lastTransientCloseEventNumber = event.eventNumber
        }
        popover = nil
        pickerVC = nil
        triggerButton.isMenuOpen = false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard customSelected else { return }
        let name = customField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            selectedFont = name
            onChange(name)
        }
    }

    // MARK: - Testing surface
    var triggerWidthForTesting: CGFloat { triggerButton.frame.width }
    func buildMenuSnapshotForTesting() -> (height: CGFloat, families: [String], headers: [String], endsWithCustom: Bool, topInsetAfterLayout: CGFloat) {
        let vc = buildPickerViewController()
        _ = vc.view
        vc.view.layoutSubtreeIfNeeded()
        return (vc.preferredContentSize.height, vc.familiesForTesting, vc.headersForTesting,
                vc.endsWithCustomForTesting, vc.topInsetForTesting)
    }
}

private final class ThemedFontTriggerButton: NSView {
    var onClick: (() -> Void)?
    var title: String = "" {
        didSet {
            setAccessibilityLabel(title)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var isMenuOpen = false { didSet { needsDisplay = true } }

    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76, 125: // Return, Space, keypad Enter, Down
            onClick?()
        default:
            super.keyDown(with: event)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: 12)
        let w = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return NSSize(width: min(210, max(140, w + 34)), height: 26)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        let was = isPressed
        isPressed = false
        needsDisplay = true
        if was, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        let fill: NSColor = isMenuOpen ? Theme.selectedControl
            : (isPressed || isHovered ? Theme.hover : Theme.panelBackground)
        fill.setFill()
        path.fill()
        let stroke: NSColor = isMenuOpen ? Theme.cursor
            : (isHovered ? Theme.inputBorderFocused : Theme.border)
        stroke.setStroke()
        path.lineWidth = 1
        path.stroke()

        let font = NSFont.systemFont(ofSize: 12, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isMenuOpen ? Theme.selectedControlText : Theme.foreground,
            .paragraphStyle: paragraph,
        ]
        let textRect = NSRect(x: 9, y: ((bounds.height - 16) / 2).rounded(),
                              width: max(0, bounds.width - 28), height: 16)
        (title as NSString).draw(in: textRect, withAttributes: attrs)

        if let chevron = Theme.symbol("chevron.up.chevron.down", pointSize: 9, weight: .semibold) {
            let iconRect = NSRect(x: bounds.width - 18, y: ((bounds.height - 11) / 2).rounded(),
                                  width: 11, height: 11)
            SidebarCellDrawing.image(chevron, tint: Theme.dimText, in: iconRect)
        }
    }
}

/// Bounded-height scrollable font menu presented in an `NSPopover`.
private final class FontPickerMenuViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Row {
        case header(String)
        case family(String)
        case separator
        case custom
    }

    var onSelectFamily: ((String) -> Void)?
    var onSelectCustom: (() -> Void)?
    var onCancel: (() -> Void)?

    private static let menuWidth: CGFloat = 236
    private static let familyRowHeight: CGFloat = 24
    private static let headerRowHeight: CGFloat = 22
    private static let separatorRowHeight: CGFloat = 9
    private static let verticalPadding: CGFloat = 6

    private let rows: [Row]
    private let selectedFamily: String?
    private let isCustomSelected: Bool
    private let tableView = FontMenuTableView()
    private let scrollView = NSScrollView()
    private var scrollObserver: NSObjectProtocol?

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    init(sections: [SettingsWindowController.FontMenuSection],
         selectedFamily: String?,
         isCustomSelected: Bool,
         maxHeight: CGFloat) {
        self.selectedFamily = selectedFamily
        self.isCustomSelected = isCustomSelected

        var built: [Row] = []
        for (idx, section) in sections.enumerated() where !section.families.isEmpty {
            if idx > 0 { built.append(.separator) }
            if let title = section.title { built.append(.header(title)) }
            for family in section.families { built.append(.family(family)) }
        }
        built.append(.separator)
        built.append(.custom)
        self.rows = built

        super.init(nibName: nil, bundle: nil)

        let totalHeight = Self.verticalPadding * 2 + built.reduce(CGFloat(0)) { sum, row in
            sum + Self.height(for: row)
        }
        self.preferredContentSize = NSSize(
            width: Self.menuWidth,
            height: min(maxHeight, max(64, totalHeight))
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func height(for row: Row) -> CGFloat {
        switch row {
        case .header: return headerRowHeight
        case .family, .custom: return familyRowHeight
        case .separator: return separatorRowHeight
        }
    }

    override func loadView() {
        let root = FlatView(frame: NSRect(origin: .zero, size: preferredContentSize))
        root.fillColor = Theme.editorBackground

        tableView.headerView = nil
        tableView.style = .plain
        tableView.rowSizeStyle = .custom
        tableView.backgroundColor = Theme.editorBackground
        tableView.gridStyleMask = []
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.onActivateRow = { [weak self] row in self?.activateRow(row) }
        tableView.onCancel = { [weak self] in self?.onCancel?() }
        tableView.isSelectableRow = { [weak self] row in
            guard let self, self.rows.indices.contains(row) else { return false }
            switch self.rows[row] {
            case .family, .custom: return true
            case .header, .separator: return false
            }
        }
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("font"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)

        PuzzleScroller.adopt(scrollView)
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.editorBackground
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: Self.verticalPadding, left: 0,
                                                bottom: Self.verticalPadding, right: 0)
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.tableView.refreshHover()
        }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        self.view = root
    }

    func focusMenu() {
        _ = view
        view.window?.makeFirstResponder(tableView)
    }

    func scrollSelectedIntoView() {
        _ = view
        guard let idx = rows.firstIndex(where: { isRowSelected($0) }) else { return }
        tableView.layoutSubtreeIfNeeded()
        tableView.scrollRowToVisible(idx)
    }

    private func isRowSelected(_ row: Row) -> Bool {
        switch row {
        case .family(let name):
            guard !isCustomSelected, let selectedFamily else { return false }
            return name.caseInsensitiveCompare(selectedFamily) == .orderedSame
        case .custom:
            return isCustomSelected
        case .header, .separator:
            return false
        }
    }

    @objc private func rowClicked() {
        activateRow(tableView.clickedRow)
    }

    private func activateRow(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .family(let name): onSelectFamily?(name)
        case .custom: onSelectCustom?()
        case .header, .separator: break
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows.indices.contains(row) ? Self.height(for: rows[row]) : Self.familyRowHeight
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("font-menu-row")
        let rowView = (tableView.makeView(withIdentifier: id, owner: self) as? FontMenuRowView)
            ?? FontMenuRowView()
        rowView.identifier = id
        rowView.isMenuSelected = rows.indices.contains(row) && isRowSelected(rows[row])
        rowView.isMenuHovered = self.tableView.hoveredRow == row
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("font-menu-cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? FontMenuCellView)
            ?? FontMenuCellView()
        cell.identifier = id
        cell.configure(row: rows[row], selected: isRowSelected(rows[row]))
        return cell
    }

    // MARK: - Testing surface
    var familiesForTesting: [String] {
        rows.compactMap { if case .family(let name) = $0 { return name } else { return nil } }
    }
    var headersForTesting: [String] {
        rows.compactMap { if case .header(let title) = $0 { return title } else { return nil } }
    }
    var endsWithCustomForTesting: Bool {
        if case .custom = rows.last { return true }
        return false
    }
    var topInsetForTesting: CGFloat { scrollView.contentInsets.top }
}

private final class FontMenuTableView: NSTableView {
    var isSelectableRow: ((Int) -> Bool)?
    var onActivateRow: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    private(set) var hoveredRow = -1
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { updateHover(with: event) }
    override func mouseMoved(with event: NSEvent) { updateHover(with: event) }
    override func mouseExited(with event: NSEvent) { setHoveredRow(-1) }

    func refreshHover() {
        guard let window else { setHoveredRow(-1); return }
        let pt = convert(window.pointerLocation, from: nil)
        guard visibleRect.contains(pt) else { setHoveredRow(-1); return }
        let candidate = row(at: pt)
        let valid = candidate >= 0 && (isSelectableRow?(candidate) == true) ? candidate : -1
        setHoveredRow(valid)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: stepRow(by: 1)   // Down
        case 126: stepRow(by: -1)  // Up
        case 36, 49, 76:           // Return, Space, keypad Enter
            if hoveredRow >= 0, isSelectableRow?(hoveredRow) == true {
                onActivateRow?(hoveredRow)
            }
        case 53:                   // Escape
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    private func stepRow(by delta: Int) {
        guard numberOfRows > 0 else { return }
        var idx = hoveredRow < 0 ? (delta > 0 ? -1 : numberOfRows) : hoveredRow
        for _ in 0..<numberOfRows {
            idx += delta
            if idx < 0 || idx >= numberOfRows { return }
            if isSelectableRow?(idx) == true {
                setHoveredRow(idx)
                scrollRowToVisible(idx)
                return
            }
        }
    }

    private func updateHover(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let candidate = row(at: pt)
        let valid = candidate >= 0 && (isSelectableRow?(candidate) == true) ? candidate : -1
        setHoveredRow(valid)
    }

    private func setHoveredRow(_ next: Int) {
        guard next != hoveredRow else { return }
        let prev = hoveredRow
        hoveredRow = next
        if prev >= 0, prev < numberOfRows {
            (rowView(atRow: prev, makeIfNecessary: false) as? FontMenuRowView)?.isMenuHovered = false
        }
        if next >= 0, next < numberOfRows {
            (rowView(atRow: next, makeIfNecessary: false) as? FontMenuRowView)?.isMenuHovered = true
        }
    }
}

private final class FontMenuRowView: NSTableRowView {
    var isMenuSelected = false { didSet { if oldValue != isMenuSelected { needsDisplay = true } } }
    var isMenuHovered = false { didSet { if oldValue != isMenuHovered { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        Theme.editorBackground.setFill()
        bounds.fill()
        guard isMenuSelected || isMenuHovered else { return }
        let pill = bounds.insetBy(dx: 5, dy: 1)
        let path = NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5)
        (isMenuSelected ? Theme.selectedControl : Theme.hover).setFill()
        path.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

private final class FontMenuCellView: NSTableCellView {
    private var row: FontPickerMenuViewController.Row = .separator
    private var isSelectedRow = false

    override var isFlipped: Bool { true }

    func configure(row: FontPickerMenuViewController.Row, selected: Bool) {
        self.row = row
        self.isSelectedRow = selected
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        switch row {
        case .separator:
            Theme.divider.setFill()
            NSRect(x: 10, y: floor(bounds.midY), width: max(0, bounds.width - 20), height: 1).fill()
        case .header(let title):
            let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.dimText]
            (title as NSString).draw(
                in: NSRect(x: 12, y: ((bounds.height - 13) / 2).rounded(),
                           width: max(0, bounds.width - 24), height: 14),
                withAttributes: attrs
            )
        case .family(let name):
            drawSelectableItem(title: name)
        case .custom:
            drawSelectableItem(title: "自定义…")
        }
    }

    private func drawSelectableItem(title: String) {
        if isSelectedRow, let check = Theme.symbol("checkmark", pointSize: 10, weight: .semibold) {
            let checkRect = NSRect(x: 10, y: ((bounds.height - 11) / 2).rounded(), width: 11, height: 11)
            SidebarCellDrawing.image(check, tint: Theme.selectedControlText, in: checkRect)
        }
        let font = NSFont.systemFont(ofSize: 12, weight: isSelectedRow ? .semibold : .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: isSelectedRow ? Theme.selectedControlText : Theme.foreground,
            .paragraphStyle: paragraph,
        ]
        (title as NSString).draw(
            in: NSRect(x: 26, y: ((bounds.height - 15) / 2).rounded(),
                       width: max(0, bounds.width - 36), height: 16),
            withAttributes: attrs
        )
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
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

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
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        guard wasPressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onSelect() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let fillRect = bounds.insetBy(dx: 3, dy: 3)
        let circle = NSBezierPath(ovalIn: fillRect)
        NSColor(srgbHex: rgb).setFill()
        circle.fill()

        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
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
