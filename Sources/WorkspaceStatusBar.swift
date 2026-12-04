import AppKit

/// Window actions and the active editor's insertion position.
final class WorkspaceStatusBar: FlatView {
    static let height: CGFloat = 30

    let openButton = StatusBarButton("Open Project", symbol: "folder")
    let recentButton = StatusBarButton("Recent Projects", symbol: "clock")
    let windowButton = StatusBarButton("New Window", symbol: "macwindow.badge.plus")
    let searchButton = StatusBarButton("Search", symbol: "magnifyingglass")
    let terminalButton = StatusBarButton("Terminal", symbol: "terminal")
    private let caretLabel = NSTextField(labelWithString: "")
    private let rule = FlatView()

    var buttons: [StatusBarButton] {
        [openButton, recentButton, windowButton, searchButton, terminalButton]
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let actions = NSStackView(views: [openButton, recentButton, windowButton, searchButton])
        let editorDetails = NSStackView(views: [caretLabel, terminalButton])
        for stack in [actions, editorDetails] {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
        }
        actions.spacing = 4
        editorDetails.spacing = 8
        caretLabel.alignment = .right
        caretLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        caretLabel.isHidden = true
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

    func showCaret(_ position: EditorCaretPosition?) {
        caretLabel.isHidden = position == nil
        caretLabel.stringValue = position.map { "\($0.line):\($0.column)" } ?? ""
        caretLabel.setAccessibilityLabel(position.map { "Line \($0.line), column \($0.column)" })
    }

    func refreshAppearance() {
        fillColor = Theme.barBackground
        rule.fillColor = Theme.divider
        caretLabel.font = .monospacedDigitSystemFont(ofSize: Theme.uiFont(11).pointSize,
                                                    weight: .regular)
        caretLabel.textColor = Theme.dimText
        buttons.forEach { $0.refreshAppearance() }
        invalidateIntrinsicContentSize()
    }

    var caretTextForTesting: String { caretLabel.stringValue }
}

/// A compact icon-only status bar button with rounded hover feedback.
final class StatusBarButton: NSButton {
    private let symbol: NSImage?
    private static let buttonSize = NSSize(width: 26, height: 24)
    private var tracking: NSTrackingArea?
    private(set) var isHovered = false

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
        isHovered = hovered
        needsDisplay = true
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
        let emphasized = isEnabled && (isHovered || isOn || isHighlighted)
        if emphasized {
            Theme.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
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
