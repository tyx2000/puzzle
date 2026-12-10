import AppKit

/// Metadata shown on the right of the status bar for the active text buffer.
struct DocumentMetadata: Equatable {
    let isReadOnly: Bool
    let canToggleReadOnly: Bool
    let isWordWrap: Bool
    let canToggleWordWrap: Bool
    let fileStats: String?
    let encodingName: String?
    let lineEnding: String?
    let indentation: String?
    let languageName: String?
}

/// Window actions and the active editor's insertion position.
final class WorkspaceStatusBar: FlatView {
    static let height: CGFloat = 30

    let openButton = StatusBarButton("Open Project", symbol: "folder")
    let searchButton = StatusBarButton("Search", symbol: "magnifyingglass")
    let gitBranchButton = StatusBarTextButton("")
    let filePathButton = StatusBarTextButton("")
    let symbolButton = StatusBarTextButton("")
    let terminalButton = StatusBarButton("Terminal", symbol: "terminal")
    let wrapButton = StatusBarTextButton("Wrap")
    let readOnlyButton = StatusBarTextButton("RO")
    let encodingButton = StatusBarTextButton("UTF-8")
    let lineEndingButton = StatusBarTextButton("LF")
    let indentButton = StatusBarTextButton("Spaces: 4")
    let languageButton = StatusBarTextButton("Plain Text")
    private let fileStatsLabel = NSTextField(labelWithString: "")
    private let caretLabel = NSTextField(labelWithString: "")
    private let rule = FlatView()

    var buttons: [StatusBarButton] {
        [openButton, searchButton, terminalButton]
    }
    var metadataButtons: [StatusBarTextButton] {
        [wrapButton, readOnlyButton, encodingButton, lineEndingButton, indentButton, languageButton]
    }
    private var leftTextButtons: [StatusBarTextButton] {
        [gitBranchButton, filePathButton, symbolButton]
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let actions = NSStackView(views: [openButton, searchButton, gitBranchButton, filePathButton, symbolButton])
        let editorDetails = NSStackView(views: [
            caretLabel, fileStatsLabel, wrapButton, readOnlyButton, indentButton, lineEndingButton,
            encodingButton, languageButton, terminalButton,
        ])
        for stack in [actions, editorDetails] {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        actions.spacing = 6
        editorDetails.spacing = 6
        caretLabel.alignment = .right
        caretLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        caretLabel.isHidden = true
        fileStatsLabel.alignment = .right
        fileStatsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fileStatsLabel.isHidden = true
        gitBranchButton.isHidden = true
        gitBranchButton.toolTip = "Open Git Panel"
        filePathButton.isHidden = true
        filePathButton.toolTip = "Click to reveal in file tree (Right-click to copy path)"
        filePathButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbolButton.isHidden = true
        symbolButton.toolTip = "Go to Symbol (⌘⇧O)"
        symbolButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metadataButtons.forEach { $0.isHidden = true }
        wrapButton.toolTip = "Toggle Soft Wrap (⌥Z)"
        readOnlyButton.toolTip = "Toggle Read-Only Mode"
        encodingButton.toolTip = "Reopen with Encoding"
        lineEndingButton.toolTip = "Switch Line Ending (LF / CRLF)"
        indentButton.toolTip = "Detected Indentation"
        languageButton.toolTip = "Select Syntax Highlighting Language"
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rule)
        NSLayoutConstraint.activate([
            rule.topAnchor.constraint(equalTo: topAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: 1),
            actions.centerYAnchor.constraint(equalTo: centerYAnchor),
            actions.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            editorDetails.centerYAnchor.constraint(equalTo: centerYAnchor),
            editorDetails.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            actions.trailingAnchor.constraint(lessThanOrEqualTo: editorDetails.leadingAnchor,
                                              constant: -8),
        ])
        setProjectAvailable(false)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(Self.height, openButton.intrinsicContentSize.height + 6))
    }

    func setProjectAvailable(_ available: Bool) {
        searchButton.isEnabled = available
        terminalButton.isEnabled = available
    }

    func showGitStatus(branch: String?, changes: Int) {
        guard let branch, !branch.isEmpty else {
            gitBranchButton.isHidden = true
            gitBranchButton.labelText = ""
            return
        }
        gitBranchButton.isHidden = false
        gitBranchButton.labelText = changes > 0 ? "⎇ \(branch) •\(changes)" : "⎇ \(branch)"
        gitBranchButton.isOn = changes > 0
    }

    func showFilePath(_ displayPath: String?, fullPath: String? = nil) {
        guard let displayPath, !displayPath.isEmpty else {
            filePathButton.isHidden = true
            filePathButton.labelText = ""
            return
        }
        filePathButton.isHidden = false
        filePathButton.labelText = displayPath
        filePathButton.toolTip = fullPath.map { "\($0)\nClick to reveal in file tree · Right-click to copy" }
            ?? displayPath
    }

    func showSymbol(_ symbol: String?) {
        guard let symbol, !symbol.isEmpty else {
            symbolButton.isHidden = true
            symbolButton.labelText = ""
            return
        }
        symbolButton.isHidden = false
        symbolButton.labelText = "› \(symbol)"
    }

    func showCaret(_ position: EditorCaretPosition?) {
        guard let position else {
            caretLabel.isHidden = true
            caretLabel.stringValue = ""
            caretLabel.setAccessibilityLabel(nil)
            return
        }
        caretLabel.isHidden = false
        var text = "\(position.line):\(position.column)"
        if position.selectedChars > 0 {
            if position.selectedLines > 1 {
                text += " (\(position.selectedChars) chars, \(position.selectedLines) lines)"
            } else {
                text += " (\(position.selectedChars) chars)"
            }
        }
        caretLabel.stringValue = text
        caretLabel.setAccessibilityLabel("Line \(position.line), column \(position.column)")
    }

    func showMetadata(_ metadata: DocumentMetadata?) {
        guard let metadata else {
            fileStatsLabel.isHidden = true
            metadataButtons.forEach { $0.isHidden = true }
            return
        }
        if let stats = metadata.fileStats, !stats.isEmpty {
            fileStatsLabel.isHidden = false
            fileStatsLabel.stringValue = stats
        } else {
            fileStatsLabel.isHidden = true
            fileStatsLabel.stringValue = ""
        }

        wrapButton.isHidden = !metadata.canToggleWordWrap
        wrapButton.isOn = metadata.isWordWrap

        readOnlyButton.isHidden = !metadata.canToggleReadOnly && !metadata.isReadOnly
        readOnlyButton.labelText = metadata.isReadOnly ? "RO" : "RW"
        readOnlyButton.isOn = metadata.isReadOnly
        readOnlyButton.isEnabled = metadata.canToggleReadOnly

        if let indentation = metadata.indentation {
            indentButton.isHidden = false
            indentButton.labelText = indentation
        } else {
            indentButton.isHidden = true
        }

        if let lineEnding = metadata.lineEnding {
            lineEndingButton.isHidden = false
            lineEndingButton.labelText = lineEnding
            lineEndingButton.isEnabled = !metadata.isReadOnly
        } else {
            lineEndingButton.isHidden = true
        }

        if let encodingName = metadata.encodingName {
            encodingButton.isHidden = false
            encodingButton.labelText = encodingName
        } else {
            encodingButton.isHidden = true
        }

        if let languageName = metadata.languageName {
            languageButton.isHidden = false
            languageButton.labelText = languageName
        } else {
            languageButton.isHidden = true
        }
    }

    func refreshAppearance() {
        fillColor = Theme.barBackground
        rule.fillColor = Theme.divider
        let statFont = NSFont.monospacedDigitSystemFont(ofSize: Theme.uiFont(11).pointSize,
                                                        weight: .regular)
        caretLabel.font = statFont
        caretLabel.textColor = Theme.dimText
        fileStatsLabel.font = statFont
        fileStatsLabel.textColor = Theme.dimText
        buttons.forEach { $0.refreshAppearance() }
        leftTextButtons.forEach { $0.refreshAppearance() }
        metadataButtons.forEach { $0.refreshAppearance() }
        invalidateIntrinsicContentSize()
    }

    var caretTextForTesting: String { caretLabel.stringValue }
    var fileStatsTextForTesting: String { fileStatsLabel.stringValue }
}

/// A compact icon-only status bar button with rounded hover feedback.
final class StatusBarButton: NSButton {
    private let symbol: NSImage?
    private static let buttonSize = NSSize(width: 26, height: 24)
    private var tracking: NSTrackingArea?
    private(set) var isHovered = false
    private var hoverAlpha: CGFloat = 0
    private var fadeTimer: Timer?
    private var fadeLastTick: CFTimeInterval?

    deinit { fadeTimer?.invalidate() }

    var isOn = false {
        didSet {
            setAccessibilityValue(isOn ? "on" : "off")
            needsDisplay = true
        }
    }

    init(_ title: String, symbol name: String) {
        symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .regular))
        super.init(frame: .zero)
        self.title = title
        self.toolTip = title
        setButtonType(.momentaryChange)
        isBordered = false
        setAccessibilityLabel(title)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.buttonSize }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let new = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited,
                                                        .cursorUpdate, .activeInKeyWindow],
                                 owner: self, userInfo: nil)
        addTrackingArea(new)
        tracking = new
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }
    override func cursorUpdate(with event: NSEvent) {
        if isEnabled { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            fadeTimer?.invalidate(); fadeTimer = nil
            hoverAlpha = hovered ? 1 : 0
            needsDisplay = true
            return
        }
        fadeLastTick = CACurrentMediaTime()
        if fadeTimer == nil {
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = CACurrentMediaTime()
                let dt = max(1.0 / 120.0, min(0.05, now - (self.fadeLastTick ?? now)))
                self.fadeLastTick = now
                let goal: CGFloat = self.isHovered ? 1 : 0
                let dur = goal > self.hoverAlpha ? HoverFadePool.fadeInDuration : HoverFadePool.fadeOutDuration
                let step = CGFloat(dt / dur)
                self.hoverAlpha = goal > self.hoverAlpha
                    ? min(1, self.hoverAlpha + step) : max(0, self.hoverAlpha - step)
                if abs(self.hoverAlpha - goal) <= 0.005 {
                    self.hoverAlpha = goal
                    self.fadeTimer?.invalidate(); self.fadeTimer = nil
                }
                self.needsDisplay = true
            }
            fadeTimer = t
            RunLoop.main.add(t, forMode: .common)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu?() ?? super.menu(for: event)
    }

    var contextMenu: (() -> NSMenu?)?

    func refreshAppearance() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = isEnabled && (isOn || isHighlighted)
        let alpha = active ? 1 : (isEnabled ? hoverAlpha : 0)
        if alpha > 0.005 {
            Theme.hover.withAlphaComponent(Theme.hover.alphaComponent * alpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        let emphasized = isEnabled && (isHovered || isOn || isHighlighted)
        let ink = emphasized ? Theme.foreground : Theme.dimText
        let color = isEnabled ? ink : ink.withAlphaComponent(0.45)
        if let image = symbol?.withSymbolConfiguration(.init(paletteColors: [color])) {
            let rect = NSRect(x: ((bounds.width - image.size.width) / 2).rounded(),
                              y: ((bounds.height - image.size.height) / 2).rounded(),
                              width: image.size.width, height: image.size.height)
            image.draw(in: rect)
        }
    }
}

/// Compact clickable text pill for status bar metadata (encoding, LF/CRLF, language, RO).
final class StatusBarTextButton: NSButton {
    private var tracking: NSTrackingArea?
    private(set) var isHovered = false
    private var hoverAlpha: CGFloat = 0
    private var fadeTimer: Timer?
    private var fadeLastTick: CFTimeInterval?

    deinit { fadeTimer?.invalidate() }

    private func setTextHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            fadeTimer?.invalidate(); fadeTimer = nil
            hoverAlpha = hovered ? 1 : 0
            needsDisplay = true
            return
        }
        fadeLastTick = CACurrentMediaTime()
        if fadeTimer == nil {
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = CACurrentMediaTime()
                let dt = max(1.0 / 120.0, min(0.05, now - (self.fadeLastTick ?? now)))
                self.fadeLastTick = now
                let goal: CGFloat = self.isHovered ? 1 : 0
                let dur = goal > self.hoverAlpha ? HoverFadePool.fadeInDuration : HoverFadePool.fadeOutDuration
                let step = CGFloat(dt / dur)
                self.hoverAlpha = goal > self.hoverAlpha
                    ? min(1, self.hoverAlpha + step) : max(0, self.hoverAlpha - step)
                if abs(self.hoverAlpha - goal) <= 0.005 {
                    self.hoverAlpha = goal
                    self.fadeTimer?.invalidate(); self.fadeTimer = nil
                }
                self.needsDisplay = true
            }
            fadeTimer = t
            RunLoop.main.add(t, forMode: .common)
        }
    }

    var labelText: String = "" {
        didSet {
            guard labelText != oldValue else { return }
            title = labelText
            setAccessibilityLabel(labelText)
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    var isOn = false {
        didSet {
            if isOn != oldValue { needsDisplay = true }
        }
    }

    init(_ text: String) {
        super.init(frame: .zero)
        labelText = text
        title = text
        setButtonType(.momentaryChange)
        isBordered = false
        setAccessibilityLabel(text)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var labelFont: NSFont {
        .monospacedDigitSystemFont(ofSize: Theme.uiFont(10.5).pointSize, weight: .regular)
    }

    override var intrinsicContentSize: NSSize {
        let size = (labelText as NSString).size(withAttributes: [.font: labelFont])
        return NSSize(width: ceil(size.width) + 10, height: 22)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited,
                                                         .cursorUpdate, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { setTextHovered(true) }
    override func mouseExited(with event: NSEvent) { setTextHovered(false) }
    override func cursorUpdate(with event: NSEvent) {
        if isEnabled { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }

    func refreshAppearance() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    var contextMenu: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu?() ?? super.menu(for: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = isEnabled && (isOn || isHighlighted)
        let alpha = active ? 1 : (isEnabled ? hoverAlpha : 0)
        if alpha > 0.005 {
            Theme.hover.withAlphaComponent(Theme.hover.alphaComponent * alpha).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        let emphasized = isEnabled && (isHovered || isOn || isHighlighted)
        let ink = emphasized ? Theme.foreground : Theme.dimText
        let color = isEnabled ? ink : ink.withAlphaComponent(0.5)
        let attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: color]
        let size = (labelText as NSString).size(withAttributes: attrs)
        let rect = NSRect(x: ((bounds.width - size.width) / 2).rounded(),
                          y: ((bounds.height - size.height) / 2).rounded(),
                          width: ceil(size.width), height: ceil(size.height))
        (labelText as NSString).draw(in: rect, withAttributes: attrs)
    }
}
