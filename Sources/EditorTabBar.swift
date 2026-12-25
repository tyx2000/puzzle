import AppKit

/// Flat file tabs. Each row follows the owning window's traffic-light geometry;
/// tabs wrap onto rows of that same height when they do not fit.
final class EditorTabBar: NSView {
    var onSelect: ((Int) -> Void)?
    var canSplitRight: ((Int) -> Bool)?
    var onSplitRight: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onCloseOthers: ((Int) -> Void)?
    var onCloseRight: ((Int) -> Void)?
    var onCloseAll: (() -> Void)?


    var paneActive = true { didSet { updateDividerColor() } }
    var showsColumnFocus = false { didSet { updateDividerColor() } }

    struct TabInfo {
        let title: String
        let modified: Bool
        /// Full file path, shown as the tab's hover tooltip.
        let path: String
    }

    private var pills: [TabPillView] = []
    /// 1pt bottom divider matching SidebarViewController.titleSeparator.
    private let bottomDivider = FlatView()
    private var activeIndex = -1
    /// Fallback until the owning window reports its traffic-light geometry.
    static let defaultRowHeight: CGFloat = 32
    private(set) var rowHeight: CGFloat = EditorTabBar.defaultRowHeight
    static let gap: CGFloat = 0
    static let paddingX: CGFloat = 0
    static let paddingY: CGFloat = 0
    /// Space kept clear on the right of the tab bar (settings moved to bottom-left status bar).
    static let actionAreaWidth: CGFloat = 0
    private var contentHeight: CGFloat = EditorTabBar.defaultRowHeight
    /// Room kept at the start of the first row for what stands over it once
    /// the sidebar is away: the traffic lights and the sidebar's toggle. Set
    /// inside the sidebar's slide, the tabs move with it.
    var leadingInset: CGFloat = 0 {
        didSet {
            guard leadingInset != oldValue else { return }
            needsLayout = true
            layoutPills()
        }
    }

    /// Rows are laid out top-down.
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        updateDividerColor()
        addSubview(bottomDivider)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRowHeight(_ height: CGFloat) {
        let resolved = max(20, height)
        guard abs(resolved - rowHeight) > 0.5 else { return }
        rowHeight = resolved
        needsLayout = true
        layoutPills()
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.barBackground.setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDividerColor()
        needsDisplay = true
        pills.forEach { $0.needsDisplay = true }
    }

    var titlesForTesting: [String] { pills.map(\.titleForTesting) }
    var pillsForTesting: [TabPillView] { pills }
    var tabFramesForTesting: [NSRect] { pills.map(\.frame) }
    var bottomDividerForTesting: FlatView { bottomDivider }

    func reload(tabs: [TabInfo], active: Int) {
        while pills.count > tabs.count {
            let removed = pills.removeLast()
            removed.resetHover()
            removed.removeFromSuperview()
        }
        while pills.count < tabs.count {
            let pill = TabPillView()
            addSubview(pill)
            pills.append(pill)
        }
        activeIndex = active
        for (index, tab) in tabs.enumerated() {
            let pill = pills[index]
            if pill.tabPath != tab.path { pill.resetHover() }
            pill.configure(title: tab.title, modified: tab.modified,
                           active: index == active, path: tab.path)
            pill.onSelect = { [weak self] in self?.onSelect?(index) }
            pill.canSplitRight = { [weak self] in self?.canSplitRight?(index) ?? false }
            pill.onSplitRight = { [weak self] in self?.onSplitRight?(index) }
            pill.onClose = { [weak self] in self?.onClose?(index) }
            pill.onCloseOthers = { [weak self] in self?.onCloseOthers?(index) }
            pill.onCloseRight = { [weak self] in self?.onCloseRight?(index) }
            pill.onCloseAll = { [weak self] in self?.onCloseAll?() }
            // Nothing to close: only tab open / already the last tab.
            pill.canCloseOthers = tabs.count > 1
            pill.canCloseRight = index < tabs.count - 1
        }
        updateDividerColor()
        needsDisplay = true
        needsLayout = true
        layoutPills()
    }

    override func layout() {
        super.layout()
        layoutPills()
    }

    private func updateDividerColor() {
        bottomDivider.fillColor = showsColumnFocus && paneActive ? Theme.cursor : Theme.divider
    }

    private func layoutPills() {
        let pillHeight = max(20, rowHeight - Self.paddingY * 2)
        guard bounds.width > 1 else {
            let singleHeight = max(rowHeight, Self.paddingY * 2 + pillHeight)
            if abs(singleHeight - contentHeight) > 0.5 {
                contentHeight = singleHeight
                invalidateIntrinsicContentSize()
            }
            return
        }
        let available = max(40, bounds.width - Self.actionAreaWidth - Self.paddingX)
        var rowStart = Self.paddingX + leadingInset
        var x = rowStart
        var y = Self.paddingY
        var rows = 1
        for pill in pills {
            let rowMaxWidth = max(40, available - rowStart)
            var width = min(pill.preferredWidth, rowMaxWidth)
            if x + width > available, x > rowStart {
                rowStart = Self.paddingX
                x = rowStart
                y += pillHeight + Self.gap
                rows += 1
                width = min(pill.preferredWidth, max(40, available - rowStart))
            }
            pill.frame = NSRect(x: x, y: y, width: width, height: pillHeight)
            x += width + Self.gap
        }
        let height = max(rowHeight,
                         Self.paddingY * 2 + CGFloat(rows) * pillHeight + CGFloat(rows - 1) * Self.gap)
        if abs(height - contentHeight) > 0.5 {
            contentHeight = height
            invalidateIntrinsicContentSize()
        }
        placeBottomDivider()
    }

    /// Keeps the 1pt bottom divider on top of all tab pills so selection/hover
    /// backgrounds never obscure it, matching SidebarViewController.titleSeparator.
    private func placeBottomDivider() {
        let dividerY = max(0, bounds.height - 1)
        bottomDivider.frame = NSRect(x: 0, y: dividerY, width: bounds.width, height: 1)
        addSubview(bottomDivider, positioned: .above, relativeTo: nil)
    }

    var currentHeight: CGFloat { max(rowHeight, contentHeight) }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: max(rowHeight, contentHeight))
    }

}

/// One rounded pill tab: inactive tabs use a subtle tinted capsule background
/// and fade in the active OpenFrame style on hover; the active tab is framed
/// by the bar.
final class TabPillView: NSView {
    var onSelect: (() -> Void)?
    var canSplitRight: (() -> Bool)?
    var onSplitRight: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseOthers: (() -> Void)?
    var onCloseRight: (() -> Void)?
    var onCloseAll: (() -> Void)?

    /// Drive the context menu's enabled state — set by the tab bar on reload.
    var canCloseOthers = false
    var canCloseRight = false
    private(set) var isActive = false

    private let label = NSTextField(labelWithString: "")
    private let closeButton = ProjectTabCloseButton(accessibilityDescription: "Close tab",
                                                    toolTip: "Close tab")
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var hoverAlpha: CGFloat = 0
    private var fadeTimer: Timer?
    private var fadeLastTick: CFTimeInterval?
    private(set) var tabPath = ""

    deinit { fadeTimer?.invalidate() }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = false
        label.lineBreakMode = .byTruncatingTail
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        addSubview(label)
        addSubview(closeButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    var titleForTesting: String { label.stringValue }
    var isHoveredForTesting: Bool { isHovered || hoverAlpha > 0 }
    var closeButtonForTesting: ProjectTabCloseButton { closeButton }
    var isCloseHoveredForTesting: Bool { closeButton.isHoveredForTesting }
    func hoverForTesting(_ hovered: Bool) { setHovered(hovered) }
    func hoverCloseForTesting(_ hovered: Bool) { closeButton.hoverForTesting(hovered) }

    private func resetPillHover() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fadeLastTick = nil
        if isHovered || hoverAlpha != 0 {
            isHovered = false
            hoverAlpha = 0
            needsDisplay = true
        }
    }

    func resetHover() {
        resetPillHover()
        closeButton.resetHover()
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetHover()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resetHover() }
    }

    func configure(title: String, modified: Bool, active: Bool, path: String) {
        tabPath = path
        isActive = active
        if active { resetPillHover() }
        label.stringValue = modified ? "\(title) ●" : title
        label.font = Theme.uiFont(11.5)
        // Every tab in the same ink: the frame says which is open, and the
        // rest stay legible rather than greyed.
        label.textColor = Theme.foreground
        closeButton.contentTintColor = Theme.foreground
        setAccessibilitySelected(active)
        toolTip = path
        needsDisplay = true
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard !isActive else { return }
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
                let goal: CGFloat = (self.isHovered && !self.isActive) ? 1 : 0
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

    override func draw(_ dirtyRect: NSRect) {
        // Inactive tabs share the bar's background cleanly; active and hover use background fills.
        if isActive {
            Theme.editorBackground.setFill()
            bounds.fill()
            Theme.rowHighlightTint.setFill()
            bounds.fill()
        } else if hoverAlpha > 0.005 {
            let hoverStrength: CGFloat = Theme.palette.isDark ? 0.075 : 0.055
            Theme.foreground.withAlphaComponent(hoverStrength * hoverAlpha).setFill()
            bounds.fill()
        }
    }

    private static let closeSize: CGFloat = 18
    private static let closeTrailingInset: CGFloat = 6

    var preferredWidth: CGFloat {
        let textWidth = label.attributedStringValue.size().width
        return 12 + ceil(textWidth) + 8 + Self.closeSize + Self.closeTrailingInset
    }

    override func layout() {
        super.layout()
        let mid = ((bounds.height - Self.closeSize) / 2).rounded()
        closeButton.frame = NSRect(x: bounds.width - Self.closeTrailingInset - Self.closeSize,
                                   y: mid, width: Self.closeSize, height: Self.closeSize)
        let font = label.font ?? Theme.uiFont(11.5)
        let labelWidth = max(0, closeButton.frame.minX - 12 - 4)
        let laidOut = SidebarCellDrawing.laidOutMetrics(
            for: label.attributedStringValue, width: max(1, labelWidth - 4))
        let labelHeight = max(16, ceil(max(label.intrinsicContentSize.height,
                                           laidOut.lineHeight)))
        let baseline = SidebarCellDrawing.centeredBaseline(for: font, in: bounds)
        let labelY = ((baseline - laidOut.baselineOffset) * 2).rounded() / 2
        label.frame = NSRect(x: 12, y: labelY, width: labelWidth, height: labelHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        closeButton.needsDisplay = true
    }

    // The title takes the same clicks and context menu as the tab background.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === label ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            splitRightAction()
        } else {
            onSelect?()
        }
    }

    // Built per right-click rather than assigned to `menu` once, so the
    // enabled state always reflects the tab list as it is right now.
    override func menu(for event: NSEvent) -> NSMenu? {
        let close = NSMenuItem(title: "Close",
                               action: #selector(closeAction), keyEquivalent: "")
        let others = NSMenuItem(title: "Close Others",
                                action: #selector(closeOthersAction), keyEquivalent: "")
        let right = NSMenuItem(title: "Close Tabs to the Right",
                               action: #selector(closeRightAction), keyEquivalent: "")
        // Always available: the tab that was right-clicked is itself one to
        // close, so there is never nothing for this to do.
        let all = NSMenuItem(title: "Close All",
                             action: #selector(closeAllAction), keyEquivalent: "")
        let split = NSMenuItem(title: "Split Right",
                               action: #selector(splitRightAction), keyEquivalent: "")
        split.isEnabled = canSplitRight?() ?? false
        others.isEnabled = canCloseOthers
        right.isEnabled = canCloseRight

        let menu = NSMenu()
        // Without this AppKit re-derives enablement and ignores isEnabled above.
        menu.autoenablesItems = false
        for item in [close, all, split, others, right] { item.target = self }
        menu.items = [close, .separator(), all, split, others, right]
        return menu
    }

    @objc private func splitRightAction() {
        guard canSplitRight?() == true else { return }
        onSplitRight?()
    }
    @objc private func closeAction() { onClose?() }
    @objc private func closeOthersAction() { onCloseOthers?() }
    @objc private func closeRightAction() { onCloseRight?() }
    @objc private func closeAllAction() { onCloseAll?() }

    static func contextMenuTitlesForTesting(canCloseOthers: Bool,
                                            canCloseRight: Bool) -> [String] {
        let pill = TabPillView()
        pill.canCloseOthers = canCloseOthers
        pill.canCloseRight = canCloseRight
        let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
        return pill.menu(for: event)?.items.map(\.title) ?? []
    }
}
