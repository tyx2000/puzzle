import AppKit

/// Close button used on file tabs, top-bar project tabs, and overflow popover rows,
/// painting a subtle rounded hover/pressed background with reliable contrast.
final class ProjectTabCloseButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    init(accessibilityDescription: String = "Close project",
         toolTip: String = "Close this project") {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        image = Theme.symbol("xmark", accessibilityDescription: accessibilityDescription,
                             pointSize: 8, weight: .semibold)
        imageScaling = .scaleProportionallyDown
        self.toolTip = toolTip
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        image = Theme.symbol("xmark", accessibilityDescription: "Close project",
                             pointSize: 8, weight: .semibold)
        imageScaling = .scaleProportionallyDown
        toolTip = "Close this project"
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func resetHover() {
        let hadHover = isHovered || isPressed
        if hadHover {
            isHovered = false
            isPressed = false
            if window == nil || isHiddenOrHasHiddenAncestor {
                NSCursor.arrow.set()
            }
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let activeOption: NSTrackingArea.Options = (window is NSPanel)
            ? .activeInActiveApp : .activeInKeyWindow
        let area = NSTrackingArea(rect: .zero,
                                  options: [.inVisibleRect, .mouseEnteredAndExited,
                                            .cursorUpdate, activeOption],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isEnabled { PointerCursor.enter() } else { super.cursorUpdate(with: event) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        setHovered(true)
        if isEnabled { PointerCursor.enter() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovered(false)
        PointerCursor.leave(self, event: event)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
        super.mouseDown(with: event)
        isPressed = false
        if let window {
            let local = convert(window.pointerLocation, from: nil)
            isHovered = bounds.contains(local)
            if !isHovered { PointerCursor.leave(self, event: event) }
        } else {
            isHovered = false
            NSCursor.arrow.set()
        }
        needsDisplay = true
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetHover()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resetHover() }
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        needsDisplay = true
    }

    var hoverFillColor: NSColor? {
        if isPressed {
            return Theme.foreground.withAlphaComponent(Theme.palette.isDark ? 0.22 : 0.18)
        }
        if isHovered {
            return Theme.foreground.withAlphaComponent(Theme.palette.isDark ? 0.16 : 0.12)
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        if let fill = hoverFillColor {
            fill.setFill()
            Theme.rowHighlightPath(in: bounds).fill()
        }
        super.draw(dirtyRect)
    }

    // MARK: - Testing surface
    var isHoveredForTesting: Bool { isHovered }
    func hoverForTesting(_ hovered: Bool) { setHovered(hovered) }
}

final class ProjectTabPillView: NSView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let closeButton = ProjectTabCloseButton()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var hoverAlpha: CGFloat = 0
    private var fadeTimer: Timer?
    private var fadeLastTick: CFTimeInterval?
    private(set) var isActive = false

    deinit { fadeTimer?.invalidate() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        label.lineBreakMode = .byTruncatingTail
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        addSubview(label)
        addSubview(closeButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, changes: Int, path: String, active: Bool) {
        isActive = active
        setAccessibilitySelected(active)
        label.stringValue = changes > 0 ? "\(name) •\(changes)" : name
        label.font = Theme.uiFont(11.5)
        label.textColor = Theme.foreground
        closeButton.contentTintColor = Theme.foreground
        toolTip = path
        setAccessibilityLabel(changes > 0 ? "\(name), \(changes) changed" : name)
        needsDisplay = true
        needsLayout = true
    }

    func resetHover() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fadeLastTick = nil
        closeButton.resetHover()
        if isHovered || hoverAlpha != 0 {
            isHovered = false
            hoverAlpha = 0
            needsDisplay = true
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetHover()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resetHover() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let activeOption: NSTrackingArea.Options = (window is NSPanel)
            ? .activeInActiveApp : .activeInKeyWindow
        let area = NSTrackingArea(rect: .zero,
                                  options: [.inVisibleRect, .mouseEnteredAndExited, activeOption],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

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

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            Theme.selectedControl.setFill()
            bounds.fill()
        }
        if hoverAlpha > 0.005 {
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

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === label ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }

    @objc private func closeAction() { onClose?() }

    // MARK: - Testing surface
    var titleForTesting: String { label.stringValue }
    var isHoveredForTesting: Bool { isHovered || hoverAlpha > 0 }
    var closeButtonForTesting: ProjectTabCloseButton { closeButton }
    var isCloseHoveredForTesting: Bool { closeButton.isHoveredForTesting }
    func hoverForTesting(_ hovered: Bool) { setHovered(hovered) }
    func hoverCloseForTesting(_ hovered: Bool) { closeButton.hoverForTesting(hovered) }
    func clickForTesting() { onSelect?() }
    func clickCloseForTesting() { onClose?() }
}

/// A single row beside the window controls. The overflow popup uses the same
/// raised surface and unfold/fold transitions as `GitChangePopover`, displays
/// strictly the overflowed projects, and stays open after closing a row while
/// overflow still holds.
final class ProjectTabBar: NSView {
    struct Item: Equatable {
        let name: String
        let path: String
        let changes: Int
    }

    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    private var items: [Item] = []
    private var active: Int?
    private var tabs: [ProjectTabPillView] = []
    private var visibleIndices: Set<Int> = []
    private var overflowIndices: [Int] = []
    private let more = NSButton()
    private let popupSurface = GitChangeSurfaceView()
    private let list = NSScrollView()
    private final class ListDocument: NSView {
        override var isFlipped: Bool { true }
    }
    private let document = ListDocument()
    private var overflowRows: [(projectIndex: Int, tab: ProjectTabPillView)] = []
    private var popupPanel: UnfoldingPopoverPanel?
    private var moreTracking: NSTrackingArea?
    private var popupTracking: NSTrackingArea?
    private var dismissal: DispatchWorkItem?
    private var eventMonitor: Any?
    private var shrinkMoveMonitor: Any?
    private weak var shrinkMonitoredWindow: NSWindow?
    private var savedAcceptsMouseMoved = false
    private var windowObservers: [NSObjectProtocol] = []
    private var pendingShrinkClosePoint: NSPoint?
    private var awaitingPointerMoveAfterShrink = false
    private var lastCloseScreenPoint: NSPoint = .zero
    private static let moreWidth: CGFloat = 30

    deinit {
        closeListImmediately()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        more.isBordered = false
        more.imagePosition = .imageOnly
        more.title = ""
        more.image = Theme.symbol("ellipsis", pointSize: 13, weight: .semibold)
        more.setAccessibilityLabel("Overflow Projects")
        more.target = self
        more.action = #selector(showList)
        more.isHidden = true
        addSubview(more)

        popupSurface.accent = Theme.cursor
        popupSurface.drawsTrailingEdge = true
        PuzzleScroller.adopt(list)
        list.documentView = document
        list.drawsBackground = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        popupSurface.addSubview(list)

        let buttonTracking = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        more.addTrackingArea(buttonTracking)
        moreTracking = buttonTracking
        let surfaceTracking = NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil)
        popupSurface.addTrackingArea(surfaceTracking)
        popupTracking = surfaceTracking
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var isListShown: Bool { popupPanel?.isShown == true }

    func reload(items: [Item], active: Int?) {
        guard self.items != items || self.active != active else { return }
        let pathsChanged = items.map(\.path) != self.items.map(\.path)
        let keepOpen = isListShown
        self.items = items
        self.active = active
        if pathsChanged {
            tabs.forEach { $0.removeFromSuperview() }
            tabs = makeBarTabs()
        }
        refreshTabAppearance(updateOverflowRows: !pathsChanged)
        recomputeTabsLayout()
        if keepOpen {
            syncOpenPopupAfterUpdate(animated: true)
        }
    }

    private func makeBarTabs() -> [ProjectTabPillView] {
        items.indices.map { index in
            let tab = ProjectTabPillView()
            tab.onSelect = { [weak self] in
                self?.dismissList()
                self?.onSelect?(index)
            }
            tab.onClose = { [weak self] in
                self?.dismissList()
                self?.onClose?(index)
            }
            addSubview(tab)
            return tab
        }
    }

    private func makeOverflowRows(for indices: [Int]) -> [(projectIndex: Int, tab: ProjectTabPillView)] {
        indices.map { index in
            let tab = ProjectTabPillView()
            tab.onSelect = { [weak self] in
                guard let self, self.isListShown, self.items.indices.contains(index) else { return }
                self.dismissList()
                self.onSelect?(index)
            }
            tab.onClose = { [weak self] in
                guard let self, self.isListShown, self.items.indices.contains(index) else { return }
                self.dismissal?.cancel()
                self.dismissal = nil
                self.pendingShrinkClosePoint = Pointer.location
                self.onClose?(index)
            }
            let item = items[index]
            tab.configure(name: item.name, changes: item.changes, path: item.path,
                          active: index == active)
            document.addSubview(tab)
            return (index, tab)
        }
    }

    private func refreshTabAppearance(updateOverflowRows: Bool = true) {
        more.contentTintColor = Theme.foreground
        popupSurface.accent = Theme.cursor
        popupSurface.needsDisplay = true
        popupPanel?.backgroundColor = Theme.raisedSurface
        for (i, tab) in tabs.enumerated() {
            let item = items[i]
            tab.configure(name: item.name, changes: item.changes, path: item.path,
                          active: i == active)
        }
        guard updateOverflowRows else { return }
        for entry in overflowRows where items.indices.contains(entry.projectIndex) {
            let item = items[entry.projectIndex]
            entry.tab.configure(name: item.name, changes: item.changes, path: item.path,
                                active: entry.projectIndex == active)
        }
    }

    func refreshAppearance() {
        refreshTabAppearance()
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    private func recomputeTabsLayout() {
        let widths = tabs.map(\.preferredWidth)
        let overflow = tabs.count > 1 && widths.reduce(0, +) > bounds.width
        let available = max(0, bounds.width - (overflow ? Self.moreWidth : 0))

        // Reserve room for the selected project while preserving project order.
        var remaining = available
        var visible = Set<Int>()
        if available > 0 {
            if let active, widths.indices.contains(active) {
                let width = min(available, widths[active])
                if width > 0 {
                    remaining -= width
                    visible.insert(active)
                }
            }
            for i in widths.indices where i != active {
                let width = min(available, widths[i])
                guard width > 0, width <= remaining else { break }
                visible.insert(i)
                remaining -= width
            }
        }
        visibleIndices = visible
        overflowIndices = items.indices.filter { !visible.contains($0) }

        let showsOverflow = !overflowIndices.isEmpty
        more.isHidden = !showsOverflow
        more.frame = NSRect(x: max(0, bounds.width - Self.moreWidth), y: 0,
                            width: Self.moreWidth, height: bounds.height)

        var x: CGFloat = 0
        for (i, tab) in tabs.enumerated() {
            tab.isHidden = !visible.contains(i)
            if tab.isHidden { tab.resetHover(); continue }
            let width = min(available, widths[i])
            tab.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
    }

    override func layout() {
        super.layout()
        recomputeTabsLayout()
        if overflowIndices.isEmpty {
            if isListShown { closeListImmediately() }
        } else if isListShown, let window {
            let sameRows = overflowRows.map(\.projectIndex) == overflowIndices
            let desiredFrame = computedPopupFrame(in: window, rowCount: overflowIndices.count,
                                                  maxRowWidth: overflowRows.map(\.tab.preferredWidth).max() ?? 0)
            if !sameRows || popupPanel?.targetFrame != desiredFrame {
                syncOpenPopupAfterUpdate(animated: false)
            }
        }
    }

    override func mouseEntered(with event: NSEvent) {
        dismissal?.cancel()
        dismissal = nil
        clearShrinkPointerWait()
        let isMoreArea = (event.type == .mouseEntered || event.type == .mouseExited)
            && event.trackingArea === moreTracking
        let inOwnerWindow = event.window === window
            || (event.window == nil && window != nil && event.windowNumber == window?.windowNumber)
        if isMoreArea
            || (inOwnerWindow && more.bounds.contains(more.convert(event.locationInWindow, from: nil))) {
            showList()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if awaitingPointerMoveAfterShrink {
            handleShrinkPointerMove(to: Pointer.location)
        }
    }

    private func moreScreenRect() -> NSRect {
        guard let window, !more.isHidden else { return .zero }
        return window.convertToScreen(more.convert(more.bounds, to: nil))
    }

    /// Whether the given screen point lies inside the currently visible overflow popup.
    func containsPopupPoint(_ screenPoint: NSPoint) -> Bool {
        guard let popupPanel, popupPanel.isShown else { return false }
        let panelRect = popupPanel.targetFrame.isEmpty ? popupPanel.frame : popupPanel.targetFrame
        return panelRect.contains(screenPoint)
    }

    private func insidePopupOrButton(screenPoint: NSPoint) -> Bool {
        let buttonRect = moreScreenRect()
        if !buttonRect.isEmpty, buttonRect.insetBy(dx: 0, dy: -2).contains(screenPoint) {
            return true
        }
        return containsPopupPoint(screenPoint)
    }

    override func mouseExited(with event: NSEvent) {
        guard isListShown else { return }
        if awaitingPointerMoveAfterShrink {
            let moved = hypot(Pointer.location.x - lastCloseScreenPoint.x,
                              Pointer.location.y - lastCloseScreenPoint.y)
            if moved <= 4 { return }
            clearShrinkPointerWait()
        }
        scheduleDismissal()
    }

    private func handleShrinkPointerMove(to screenPoint: NSPoint) {
        guard awaitingPointerMoveAfterShrink else { return }
        let moved = hypot(screenPoint.x - lastCloseScreenPoint.x,
                          screenPoint.y - lastCloseScreenPoint.y)
        guard moved > 4 else { return }
        clearShrinkPointerWait()
        if !insidePopupOrButton(screenPoint: screenPoint) {
            scheduleDismissal()
        }
    }

    private func beginShrinkPointerWait(at point: NSPoint) {
        clearShrinkPointerWait()
        awaitingPointerMoveAfterShrink = true
        lastCloseScreenPoint = point
        if let owner = window {
            shrinkMonitoredWindow = owner
            savedAcceptsMouseMoved = owner.acceptsMouseMovedEvents
            owner.acceptsMouseMovedEvents = true
        }
        shrinkMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.handleShrinkPointerMove(to: Pointer.location)
        }
    }

    private func clearShrinkPointerWait() {
        awaitingPointerMoveAfterShrink = false
        pendingShrinkClosePoint = nil
        if let owner = shrinkMonitoredWindow {
            owner.acceptsMouseMovedEvents = savedAcceptsMouseMoved
            shrinkMonitoredWindow = nil
        }
        if let shrinkMoveMonitor { NSEvent.removeMonitor(shrinkMoveMonitor) }
        shrinkMoveMonitor = nil
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isListShown else { return }
            if self.insidePopupOrButton(screenPoint: Pointer.location) { return }
            self.dismissList()
        }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    @objc private func showList() {
        guard !more.isHidden, !overflowIndices.isEmpty, let window else { return }
        dismissal?.cancel()
        dismissal = nil
        clearShrinkPointerWait()
        if let popupPanel, popupPanel.isShown {
            syncOpenPopupAfterUpdate(animated: false)
            return
        }
        rebuildOverflowRows()
        let panel = popupPanel ?? UnfoldingPopoverPanel(interactive: true)
        popupPanel = panel
        panel.onClose = { [weak self] in
            self?.clearPopupRows()
        }
        let target = layoutPopupContent(in: window)
        guard target.width > 0, target.height > 0 else { return }
        document.scroll(.zero)
        startMonitoring(window)
        panel.show(popupSurface, frame: target, opensDownward: true, in: window)
    }

    private func syncOpenPopupAfterUpdate(animated: Bool) {
        guard let window, let panel = popupPanel, panel.isShown else { return }
        let closePoint = pendingShrinkClosePoint
        pendingShrinkClosePoint = nil
        guard !overflowIndices.isEmpty else {
            dismissList()
            return
        }
        let scrollOrigin = list.contentView.bounds.origin
        rebuildOverflowRows()
        let target = layoutPopupContent(in: window)
        guard target.width > 0, target.height > 0 else {
            closeListImmediately()
            return
        }
        let maxScrollY = max(0, document.bounds.height - list.contentSize.height)
        document.scroll(NSPoint(x: 0, y: min(scrollOrigin.y, maxScrollY)))
        panel.update(view: popupSurface, frame: target, opensDownward: true, animated: animated)
        if let closePoint, !target.contains(closePoint) {
            beginShrinkPointerWait(at: closePoint)
        } else if closePoint != nil {
            clearShrinkPointerWait()
        }
    }

    private func rebuildOverflowRows() {
        overflowRows.forEach { $0.tab.removeFromSuperview() }
        overflowRows = makeOverflowRows(for: overflowIndices)
    }

    private func computedPopupFrame(in owner: NSWindow, rowCount: Int,
                                    maxRowWidth: CGFloat) -> NSRect {
        let barScreen = owner.convertToScreen(convert(bounds, to: nil))
        let ownerContent = owner.contentView?.bounds ?? NSRect(origin: .zero, size: owner.frame.size)
        let windowScreen = owner.convertToScreen(ownerContent)
        let rowHeight = max(22, bounds.height)
        let borderX = GitChangeSurfaceView.accentWidth + 1
        let maxPanelWidth = max(200, windowScreen.width - 8)
        let contentWidth = min(maxPanelWidth - borderX, max(200, maxRowWidth + 14))
        let panelWidth = contentWidth + borderX
        let totalHeight = rowHeight * CGFloat(rowCount)
        let maxRoomBelow = max(rowHeight, barScreen.minY - windowScreen.minY - 8)
        let shownContentHeight = min(totalHeight, rowHeight * 10, maxRoomBelow)
        let panelHeight = shownContentHeight + 2
        let x = min(max(windowScreen.minX + 4, barScreen.maxX - panelWidth),
                    windowScreen.maxX - panelWidth - 4)
        let y = barScreen.minY - panelHeight
        return NSRect(x: x.rounded(), y: y.rounded(), width: panelWidth, height: panelHeight)
    }

    private func layoutPopupContent(in owner: NSWindow) -> NSRect {
        let rowHeight = max(22, bounds.height)
        let borderX = GitChangeSurfaceView.accentWidth + 1
        let maxRowWidth = overflowRows.map(\.tab.preferredWidth).max() ?? 0
        let frame = computedPopupFrame(in: owner, rowCount: overflowRows.count,
                                       maxRowWidth: maxRowWidth)
        let contentWidth = max(1, frame.width - borderX)
        let shownContentHeight = max(1, frame.height - 2)
        let totalHeight = rowHeight * CGFloat(overflowRows.count)

        popupSurface.frame = NSRect(x: 0, y: 0, width: frame.width, height: frame.height)
        list.frame = NSRect(x: GitChangeSurfaceView.accentWidth, y: 1,
                            width: contentWidth, height: shownContentHeight)
        let docWidth = list.contentSize.width > 0 ? list.contentSize.width : contentWidth
        document.frame = NSRect(x: 0, y: 0, width: docWidth, height: totalHeight)
        for (i, entry) in overflowRows.enumerated() {
            entry.tab.frame = NSRect(x: 0, y: CGFloat(i) * rowHeight,
                                     width: docWidth, height: rowHeight)
            entry.tab.layoutSubtreeIfNeeded()
        }
        return frame
    }

    private func startMonitoring(_ owner: NSWindow) {
        stopMonitoring()
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved]
        ) { [weak self] event in
            guard let self, self.isListShown else { return event }
            switch event.type {
            case .keyDown:
                self.dismissList()
                return event.keyCode == 53 ? nil : event
            case .mouseMoved:
                if self.awaitingPointerMoveAfterShrink {
                    let screenPoint = event.window.map {
                        $0.convertPoint(toScreen: event.locationInWindow)
                    } ?? Pointer.location
                    self.handleShrinkPointerMove(to: screenPoint)
                }
                return event
            default:
                let screenPoint = event.window.map {
                    $0.convertPoint(toScreen: event.locationInWindow)
                } ?? Pointer.location
                if event.window !== self.popupPanel,
                   !self.insidePopupOrButton(screenPoint: screenPoint) {
                    self.dismissList()
                }
                return event
            }
        }
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didResizeNotification] {
            windowObservers.append(center.addObserver(forName: name, object: owner, queue: .main) {
                [weak self] _ in self?.closeListImmediately()
            })
        }
        windowObservers.append(center.addObserver(forName: NSWindow.didResignKeyNotification,
                                                  object: owner, queue: .main) {
            [weak self] _ in self?.dismissList()
        })
        windowObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                                  object: nil, queue: .main) {
            [weak self] _ in self?.closeListImmediately()
        })
    }

    private func stopMonitoring() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
    }

    private func clearPopupRows() {
        overflowRows.forEach { $0.tab.resetHover(); $0.tab.removeFromSuperview() }
        overflowRows.removeAll()
    }

    @objc func dismissList() {
        dismissal?.cancel()
        dismissal = nil
        clearShrinkPointerWait()
        stopMonitoring()
        guard let popupPanel, popupPanel.isPresented else {
            clearPopupRows()
            return
        }
        popupPanel.dismiss()
    }

    func hideList() { dismissList() }

    private func closeListImmediately() {
        dismissal?.cancel()
        dismissal = nil
        clearShrinkPointerWait()
        stopMonitoring()
        popupPanel?.close()
        clearPopupRows()
    }

    override func viewDidHide() {
        super.viewDidHide()
        closeListImmediately()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { closeListImmediately() }
    }

    // MARK: - Testing surface
    var visibleTabsForTesting: [ProjectTabPillView] { tabs.filter { !$0.isHidden } }
    var overflowForTesting: NSButton { more }
    var rowsForTesting: [ProjectTabPillView] { isListShown ? overflowRows.map(\.tab) : [] }
    var overflowPanelForTesting: UnfoldingPopoverPanel? { popupPanel }
    var popupSurfaceForTesting: GitChangeSurfaceView { popupSurface }
}
