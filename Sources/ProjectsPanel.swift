import AppKit

/// The current project's column headings sit between the tabs and both lists.
/// The split owns the divider, including the part between these two labels.
final class ProjectRowView: NSView {
    static let height: CGFloat = 32
    typealias Project = (name: String, branch: String, user: String, changes: Int, path: String)
    private(set) var project: Project?
    let pullButton = StatusPullButton(frame: .zero)
    let closeButton = NSButton()
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var columnDivider: CGFloat = 0 {
        didSet {
            if oldValue != columnDivider {
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        closeButton.title = ""
        closeButton.isBordered = false
        closeButton.image = Theme.symbol("xmark", accessibilityDescription: "Close project",
                                         pointSize: 8, weight: .semibold)
        closeButton.toolTip = "Close this project"
        closeButton.target = self
        closeButton.action = #selector(closeProject)
        addSubview(pullButton)
        addSubview(closeButton)
        refreshAppearance()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ project: Project) {
        self.project = project
        toolTip = project.path
        pullButton.isHidden = project.branch.isEmpty
        setAccessibilityLabel([project.name, project.branch, project.user].filter { !$0.isEmpty }
            .joined(separator: ", "))
        needsLayout = true
        needsDisplay = true
    }

    func refreshAppearance() {
        closeButton.contentTintColor = Theme.dimText
        pullButton.needsDisplay = true
        needsDisplay = true
    }

    @objc private func closeProject() { onClose?() }
    private var pressedProject: String?
    override func mouseDown(with event: NSEvent) {
        pressedProject = project?.path
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedProject = nil }
        guard let pressedProject, pressedProject == project?.path,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onSelect?()
    }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: bounds.width - 26, y: bounds.midY - 9, width: 18, height: 18)
        pullButton.frame = NSRect(x: columnDivider + 5, y: bounds.midY - 12, width: 20, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let project else { return }
        let icon = NSRect(x: 11, y: bounds.midY - 7, width: 14, height: 14)
        SidebarCellDrawing.icon(.material("folder-base"), in: icon)
        let nameEnd = project.branch.isEmpty ? closeButton.frame.minX : columnDivider
        let nameRect = NSRect(x: icon.maxX + 5, y: 0, width: max(0, nameEnd - icon.maxX - 11),
                              height: bounds.height)
        SidebarCellDrawing.text(project.name, font: Theme.uiFont(12), color: Theme.foreground, in: nameRect)
        guard !project.branch.isEmpty else { return }
        let x = pullButton.frame.maxX + 2
        let label = NSMutableAttributedString(string: project.branch, attributes: [
            .font: Theme.uiFont(12), .foregroundColor: Theme.foreground,
            .paragraphStyle: Self.truncating,
        ])
        if !project.user.isEmpty {
            label.append(NSAttributedString(string: "  " + project.user, attributes: [
                .font: Theme.uiFont(12), .foregroundColor: Theme.dimText,
                .paragraphStyle: Self.truncating,
            ]))
        }
        let end = closeButton.frame.minX - 4
        let badge = project.changes > 0 ? SidebarCellDrawing.Badge.image(
            String(project.changes), labelFont: Theme.uiFont(12),
            background: Theme.activeRow, foreground: Theme.foreground) : nil
        let space = max(0, end - x - (badge.map { $0.size.width + 6 } ?? 0))
        let rect = NSRect(x: x, y: 0, width: space, height: bounds.height)
        SidebarCellDrawing.attributedText(label, in: rect)
        if let badge, end - x >= badge.size.width {
            let left = min(end - badge.size.width, x + ceil(label.size().width) + 6)
            badge.draw(in: NSRect(x: left, y: bounds.midY - badge.size.height / 2,
                                  width: badge.size.width, height: badge.size.height))
        }
    }

    private static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()
}

/// Side-by-side file tree and Git panes, with a second split inside Git.
final class ProjectColumnsView: FlatView, ScrollerCursorRebuilding {
    /// Which way the pair is split: side by side, or one above the other.
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal { didSet { needsLayout = true; needsDisplay = true } }
    /// The left pane, or the top one.
    var first: NSView?
    var second: NSView?
    // Keep the header under the same divider and grab band as the lists.
    // Only the side-by-side split has a header.
    var header: ProjectRowView? {
        didSet {
            guard header !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let header { addSubview(header, positioned: .below, relativeTo: line) }
            needsLayout = true
        }
    }
    private var listHeight: CGFloat {
        max(0, bounds.height - (header == nil ? 0 : ProjectRowView.height))
    }
    /// A pane that has nothing to show is not given half the room: the other
    /// takes the whole of it rather than facing an empty half.
    var showsSecond = true { didSet { needsLayout = true; needsDisplay = true } }
    /// Position along the split axis, as a fraction of its length.
    var fraction: CGFloat = defaultFraction {
        didSet {
            guard fraction != oldValue else { return }
            needsLayout = true
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var onFractionChanged: ((CGFloat) -> Void)?
    /// Halves: where a pair starts, and where a double-click on the line
    /// puts it back.
    static let defaultFraction: CGFloat = 0.5

    /// Neither pane may be squeezed away. A column needs this much to say a
    /// name; a list stacked on another needs only a couple of rows.
    static let minimumColumn: CGFloat = 90
    /// Leave one visible list row below the commit bar or history heading.
    static var minimumRow: CGFloat { ProjectRowView.height + Theme.treeRowHeight() }
    var minimumPane: CGFloat = minimumColumn
    /// How far either side of the line answers to a drag (see `DividerGrip`).
    private static let grabRadius: CGFloat = DividerGrip.radius

    /// The line's place for a given share of a given length, kept inside the
    /// minimums and on a whole point so it draws as one crisp line.
    static func divider(at fraction: CGFloat, in length: CGFloat,
                        minimum: CGFloat = minimumColumn) -> CGFloat {
        guard length > minimum * 2 + 1 else { return (length / 2).rounded() }
        return min(max((fraction * length).rounded(), minimum), length - minimum - 1)
    }

    /// The length the line divides: the width across, the height down.
    private var span: CGFloat { axis == .horizontal ? bounds.width : bounds.height }

    /// How far along the axis the line sits — from the left, or from the top.
    var divider: CGFloat {
        showsSecond ? Self.divider(at: fraction, in: span, minimum: minimumPane) : span
    }

    /// The grab band lies over the two lists, so the press that moves the line
    /// has to be claimed before a scroll view swallows it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(point, from: superview)
        if isOnGrabBand(local) { return self }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Whether a point (in this view's own coordinates) is on the band that
    /// moves the line. Anything else that lands on this view is not the
    /// line's to act on.
    /// A scroller showing under the band — the left list's, against the
    /// line — is the scroller's, or it could not be caught.
    private func isOnGrabBand(_ point: NSPoint) -> Bool {
        showsSecond && band.contains(point)
            && !PuzzleScroller.isShowing(at: convert(point, to: nil), in: window)
    }

    /// The band either side of the line, its whole length.
    private var band: NSRect { dividerRect(radius: Self.grabRadius).intersection(bounds) }

    /// Where a point falls along the axis, measured the way `divider` is: from
    /// the leading edge across, or from the top down. This view is not
    /// flipped, so down means subtracting.
    private func position(of point: NSPoint) -> CGFloat {
        axis == .horizontal ? point.x : bounds.height - point.y
    }

    /// A line down the panel moves from side to side, one across it up and down.
    private var cursor: NSCursor { DividerGrip.cursor(lineIsVertical: axis == .horizontal) }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard showsSecond else { return }
        for rect in PuzzleScroller.uncovered(band, in: self) {
            addCursorRect(rect, cursor: cursor)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        PuzzleScroller.rebuildCursors(of: self)
        if window == nil { endDividerDrag() }
    }

    @objc func scrollersMoved() {
        window?.invalidateCursorRects(for: self)
        refreshLight()
    }

    /// Rebuilt whenever the line moves, since the band goes with it.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let lightArea { removeTrackingArea(lightArea) }
        lightArea = nil
        guard showsSecond else { return }
        let area = NSTrackingArea(rect: band,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        lightArea = area
    }
    private var lightArea: NSTrackingArea?

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        refreshLight()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        refreshLight()
    }

    /// The line is lit while it is held, or while the pointer is where a press
    /// would take hold of it.
    private func refreshLight() {
        let shown: Bool
        if dividerDragOffset != nil {
            shown = true
        } else if let window, !isHiddenOrHasHiddenAncestor {
            shown = isOnGrabBand(convert(window.pointerLocation, from: nil))
        } else {
            shown = false
        }
        light.lineIsVertical = axis == .horizontal
        light.frame = DividerGrip.lightRect(over: line.frame, lineIsVertical: axis == .horizontal)
        light.show(shown)
    }
    private var dividerDragOffset: CGFloat?

    var showsLightForTesting: Bool { light.isShown }
    var lightFadeForTesting: CAAnimation? { light.fadeForTesting }
    var lightRectForTesting: NSRect { light.frame }
    var bandForTesting: NSRect { band }
    func refreshLightForTesting() { refreshLight() }

    /// The line itself at radius 0, the band that answers to a drag above it.
    private func dividerRect(radius: CGFloat) -> NSRect {
        let thickness = radius * 2 + 1
        switch axis {
        case .horizontal:
            return NSRect(x: divider - radius, y: 0, width: thickness, height: bounds.height)
        case .vertical:
            // The gap the panes leave is the point *below* the first one, so
            // the line goes there rather than under the pane's own bottom row.
            return NSRect(x: 0, y: bounds.height - divider - 1 - radius,
                          width: bounds.width, height: thickness)
        }
    }

    /// A scroll that lands on the grab band belongs to the list under it. The
    /// band lies over both panes so the line can be caught anywhere along it,
    /// which quietly swallowed the wheel wherever the pointer crossed it.
    ///
    /// Only a scroll that was delivered *here* is handed down. One that
    /// arrives by climbing the responder chain came up out of a pane — a list
    /// passing on a scroll it could not use — and sending it back down into
    /// that same pane would bring it straight back, until the stack ran out.
    override func scrollWheel(with event: NSEvent) {
        handleScroll(event, at: convert(event.locationInWindow, from: nil))
    }

    func handleScroll(_ event: NSEvent, at point: NSPoint) {
        guard !forwardingScroll, isOnGrabBand(point) else {
            super.scrollWheel(with: event)
            return
        }
        let pane = position(of: point) <= divider ? first : second
        guard let target = pane?.hitTest(point), target !== self else {
            super.scrollWheel(with: event)
            return
        }
        forwardingScroll = true
        defer { forwardingScroll = false }
        target.scrollWheel(with: event)
    }
    private var forwardingScroll = false

    override func mouseDown(with event: NSEvent) {
        if !beginDividerDrag(at: convert(event.locationInWindow, from: nil), clicks: event.clickCount) {
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dividerDragOffset else { return }
        cursor.set()
        moveDivider(to: position(of: convert(event.locationInWindow, from: nil)) + dividerDragOffset)
    }

    override func mouseUp(with event: NSEvent) {
        endDividerDrag()
    }

    /// The line back at halves, and the panel told, as after a drag.
    func resetDivider() {
        guard fraction != Self.defaultFraction else { return }
        fraction = Self.defaultFraction
        layoutSubtreeIfNeeded()
        onFractionChanged?(fraction)
    }

    private func beginDividerDrag(at start: NSPoint, clicks: Int) -> Bool {
        guard isOnGrabBand(start) else { return false }
        if clicks == 2 {
            resetDivider()
            return true
        }
        guard dividerDragOffset == nil else { return true }
        dividerDragOffset = divider - position(of: start)
        cursor.push()
        refreshLight()
        return true
    }

    private func endDividerDrag() {
        guard dividerDragOffset != nil else { return }
        dividerDragOffset = nil
        NSCursor.pop()
        refreshLight()
    }

    @discardableResult
    func trackDivider(from start: NSPoint, nextEvent: () -> NSEvent?) -> Bool {
        guard beginDividerDrag(at: start, clicks: 1) else { return false }
        defer { endDividerDrag() }
        while let next = nextEvent(), next.type == .leftMouseDragged {
            mouseDragged(with: next)
        }
        return true
    }

    /// A double-click let go where it went down, scripted in this view's own
    /// points.
    @discardableResult
    func doubleClickForTesting(at point: NSPoint) -> Bool {
        beginDividerDrag(at: point, clicks: 2)
    }

    /// A whole press, scripted in this view's own points.
    @discardableResult
    func pressForTesting(at point: NSPoint, draggingTo end: NSPoint) -> Bool {
        let events = [NSEvent.EventType.leftMouseDragged, .leftMouseUp].map {
            NSEvent.mouseEvent(with: $0, location: convert(end, to: nil),
                               modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        var index = 0
        return trackDivider(from: point) {
            defer { index += 1 }
            return index < events.count ? events[index] : nil
        }
    }

    /// Put the line at `along` — points from the leading edge, or from the top
    /// — within the minimums, and tell the panel so the rows above can follow.
    func moveDivider(to along: CGFloat) {
        guard span > 0 else { return }
        let next = Self.divider(at: along / span, in: span, minimum: minimumPane) / span
        guard next != fraction else { return }
        fraction = next
        layoutSubtreeIfNeeded()
        onFractionChanged?(next)
    }

    /// The room each pane is given. The panes run to their edges: the line
    /// between them is the only thing drawn there.
    var firstPaneRect: NSRect {
        switch axis {
        case .horizontal:
            return NSRect(x: 0, y: 0, width: divider, height: listHeight)
        case .vertical:
            // Unflipped: the first pane is the top one, so it starts a
            // divider's worth below the view's own top edge.
            return NSRect(x: 0, y: bounds.height - divider,
                          width: bounds.width, height: divider)
        }
    }
    var secondPaneRect: NSRect {
        switch axis {
        case .horizontal:
            return NSRect(x: divider + 1, y: 0,
                          width: max(0, bounds.width - divider - 1), height: listHeight)
        case .vertical:
            return NSRect(x: 0, y: 0, width: bounds.width,
                          height: max(0, bounds.height - divider - 1))
        }
    }

    /// The line the panes are dragged apart by — the one edge drawn between
    /// them; the regions carry no frames of their own. A view of its own: drawn
    /// by the splitter, one point of line cost a bitmap the size of the panel.
    private let line = DividerLine()

    private final class DividerLine: FlatView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    /// The line lit, over the panes either side of it.
    private let light = DividerGrip.Light()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = false
        line.fillColor = Theme.divider
        addSubview(line)
        addSubview(light)
    }

    func refreshAppearance() {
        line.fillColor = Theme.divider
        needsDisplay = true
    }

    var dividerColorForTesting: NSColor { line.fillColor }

    /// The panes are added after the light, which has to stay over them.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard subview !== light else { return }
        addSubview(light, positioned: .above, relativeTo: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// A pane is positioned by hand, and everything inside it by constraints.
    /// Handing it a new frame only marks its own subtree as needing layout, so
    /// a scroll view inside it keeps the size it had until some later pass —
    /// and a list whose clip view is still the old size scrolls by the wrong
    /// amount, or not at all. Settle each pane before leaving.
    /// Geometry keys a layer animates implicitly, which this view and its
    /// panes all refuse.
    ///
    /// The panes are placed by hand in `layout()` below, so they cannot
    /// interpolate along with a parent whose layer is being animated: the
    /// parent would slide smoothly while the lists inside jump between whole
    /// positions, and whatever they painted at the old one stays on screen.
    /// Refusing the actions makes this whole block take its final place in one
    /// step, while the project rows around it still slide.
    private static let geometryKeys = ["bounds", "position", "frame",
                                       "bounds.size", "bounds.origin"]

    /// Set on the layer rather than through `action(for:forKey:)`: that is
    /// `CALayerDelegate`'s, already answered by NSView, and not open to being
    /// overridden from Swift.
    private func refuseAnimations(on view: NSView?) {
        guard let layer = view?.layer else { return }
        var actions = layer.actions ?? [:]
        for key in Self.geometryKeys where actions[key] == nil { actions[key] = NSNull() }
        layer.actions = actions
    }

    override func layout() {
        super.layout()
        refuseAnimations(on: self)
        refuseAnimations(on: first)
        refuseAnimations(on: second)
        refuseAnimations(on: line)
        refuseAnimations(on: light)
        header?.frame = NSRect(x: 0, y: listHeight, width: bounds.width,
                               height: bounds.height - listHeight)
        header?.columnDivider = divider
        line.isHidden = !showsSecond
        line.frame = dividerRect(radius: 0)
        second?.isHidden = !showsSecond
        // The scroll views inside the panes use constraints. Apply both pane
        // frames before settling those constraints in the same layout pass.
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = false
            first?.frame = firstPaneRect
            if showsSecond { second?.frame = secondPaneRect }
            first?.layoutSubtreeIfNeeded()
            if showsSecond { second?.layoutSubtreeIfNeeded() }
        }
        updateTrackingAreas()
        refreshLight()
        window?.invalidateCursorRects(for: self)
    }

    /// A resize that does not come through the layout engine — an animated
    /// frame change, a window growing — still moves the line, so the panes
    /// have to be placed again.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }
}

/// The active project fills the space below the title-bar tabs.
final class ProjectsPanelViewController: NSViewController {
    let fileTree: FileTreeViewController
    /// The right-hand column, itself split: what the expanded project has
    /// changed, over the commits behind it.
    let changes = ProjectChangesViewController()
    let history = ProjectHistoryViewController()
    let heading = ProjectRowView(frame: .zero)
    private let columns = ProjectColumnsView()
    /// The right column's own split, between the changes and the history.
    private let gitColumn = ProjectColumnsView()
    /// Where the reader last put the line between the two columns. Remembered
    /// across launches: it is a deliberate choice about a window's shape, not
    /// a passing state.
    private static let dividerKey = "projects_panel_divider"
    /// The line inside the Git column, between the changes and the history.
    private static let gitDividerKey = "projects_panel_git_divider"
    /// Where that choice is kept. Injectable, so a test moving the line does
    /// not reach into the user's own defaults.
    var dividerDefaults: UserDefaults = .standard
    private var dividerFraction: CGFloat = 0.5

    private static func storedDividerFraction(_ defaults: UserDefaults) -> CGFloat {
        storedFraction(dividerKey, in: defaults)
    }

    private static func storedFraction(_ key: String, in defaults: UserDefaults) -> CGFloat {
        let stored = defaults.object(forKey: key) as? Double
        guard let stored, stored > 0.05, stored < 0.95 else { return ProjectColumnsView.defaultFraction }
        return CGFloat(stored)
    }

    private var activeProjectPath: String?
    private var hasConfiguredOnce = false
    private var transitionGeneration = 0
    private var closingOverlay: NSView?

    /// Duration of project open/collapse transitions.
    static let transitionDuration: CFTimeInterval = 0.20
    private(set) var lastTransitionForTesting: String?

    /// Non-interactive bitmap snapshot overlay used for smooth collapse fade-out.
    private final class CollapseSnapshotView: NSView {
        private let image: CGImage
        init(image: CGImage, frame: NSRect) {
            self.image = image
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            NSGraphicsContext.current?.cgContext.draw(image, in: bounds)
        }
    }

    init(fileTree: FileTreeViewController) {
        self.fileTree = fileTree
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        clearClosingOverlay()
    }

    override func loadView() {
        let root = FlatView()
        root.fillColor = Theme.panelBackground
        root.wantsLayer = true
        addChild(fileTree)
        addChild(changes)
        addChild(history)
        // Both columns live in the container for good: taking a view out of
        // the hierarchy and putting it back leaves an outline view that draws
        // nothing until it is reloaded.
        for pane in [fileTree.view, changes.view, history.view, gitColumn] {
            pane.translatesAutoresizingMaskIntoConstraints = true
            pane.clipsToBounds = true
        }
        // The Git column is itself two lists, one over the other.
        gitColumn.axis = .vertical
        gitColumn.minimumPane = ProjectColumnsView.minimumRow
        gitColumn.first = changes.view
        gitColumn.second = history.view
        gitColumn.addSubview(changes.view)
        gitColumn.addSubview(history.view)
        columns.first = fileTree.view
        columns.second = gitColumn
        dividerFraction = Self.storedDividerFraction(dividerDefaults)
        columns.fraction = dividerFraction
        columns.onFractionChanged = { [weak self] fraction in
            self?.applyDividerFraction(fraction)
        }
        gitColumn.fraction = Self.storedFraction(Self.gitDividerKey, in: dividerDefaults)
        gitColumn.onFractionChanged = { [weak self] fraction in
            guard let self else { return }
            self.dividerDefaults.set(Double(fraction), forKey: Self.gitDividerKey)
        }
        columns.addSubview(fileTree.view)
        columns.addSubview(gitColumn)

        columns.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(columns)
        NSLayoutConstraint.activate([
            columns.topAnchor.constraint(equalTo: root.topAnchor),
            columns.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            columns.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        view = root
        columns.showsSecond = false
    }

    func refreshAppearance() {
        (view as? FlatView)?.fillColor = Theme.panelBackground
        heading.refreshAppearance()
        columns.refreshAppearance()
        gitColumn.minimumPane = ProjectColumnsView.minimumRow
        gitColumn.needsLayout = true
        gitColumn.refreshAppearance()
    }

    func configure(project: ProjectRowView.Project?) {
        _ = view
        let nextActivePath = project?.path
        let previousActivePath = activeProjectPath
        let activeChanged = hasConfiguredOnce && previousActivePath != nextActivePath
        let canAnimate = activeChanged && view.window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Capture a snapshot of the outgoing expanded area before tearing it down on collapse.
        var collapseSnapshot: (image: CGImage, frame: NSRect)?
        if canAnimate, previousActivePath != nil, nextActivePath == nil {
            collapseSnapshot = captureExpandedSnapshot()
        }

        activeProjectPath = nextActivePath
        hasConfiguredOnce = true
        columns.showsSecond = project?.branch.isEmpty == false
        if let project { heading.configure(project) }
        columns.header = project == nil ? nil : heading

        if activeChanged {
            if nextActivePath != nil {
                clearClosingOverlay()
                lastTransitionForTesting = canAnimate ? "open" : "open-instant"
                if canAnimate { animateOpenExpanded() }
            } else {
                lastTransitionForTesting = canAnimate ? "collapse" : "collapse-instant"
                if let collapseSnapshot {
                    animateCollapseOverlay(image: collapseSnapshot.image, frame: collapseSnapshot.frame)
                }
            }
        }
    }

    private func captureExpandedSnapshot() -> (image: CGImage, frame: NSRect)? {
        let union = columns.convert(columns.bounds, to: view).intersection(view.bounds)
        guard union.width > 1, union.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: union) else { return nil }
        view.cacheDisplay(in: union, to: rep)
        guard let image = rep.cgImage else { return nil }
        return (image, union)
    }

    private func clearClosingOverlay() {
        transitionGeneration += 1
        closingOverlay?.layer?.removeAllAnimations()
        closingOverlay?.removeFromSuperview()
        closingOverlay = nil
    }

    private func animateOpenExpanded() {
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        let duration = Self.transitionDuration
        columns.wantsLayer = true
        guard let layer = columns.layer else { return }
        layer.removeAnimation(forKey: "projectOpenFade")
        layer.removeAnimation(forKey: "projectOpenSlide")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = duration
        fade.timingFunction = timing
        layer.add(fade, forKey: "projectOpenFade")
        let slide = CABasicAnimation(keyPath: "transform")
        // Non-flipped stack: +Y shifts slightly upward toward the tab bar, then settles down into place.
        slide.fromValue = CATransform3DMakeTranslation(0, 10, 0)
        slide.toValue = CATransform3DIdentity
        slide.duration = duration
        slide.timingFunction = timing
        layer.add(slide, forKey: "projectOpenSlide")
    }

    private func animateCollapseOverlay(image: CGImage, frame: NSRect) {
        clearClosingOverlay()
        let generation = transitionGeneration
        let overlay = CollapseSnapshotView(image: image, frame: frame)
        view.addSubview(overlay, positioned: .above, relativeTo: columns)
        closingOverlay = overlay

        let timing = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
        let duration = Self.transitionDuration * 0.9
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak overlay] in
            guard let self, self.transitionGeneration == generation else { return }
            overlay?.removeFromSuperview()
            if self.closingOverlay === overlay { self.closingOverlay = nil }
        }
        if let layer = overlay.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1.0
            fade.toValue = 0.0
            fade.duration = duration
            fade.timingFunction = timing
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "projectCollapseFade")

            let slide = CABasicAnimation(keyPath: "transform")
            // Non-flipped root: +Y lifts gently upward toward the tab bar as it fades out.
            slide.fromValue = CATransform3DIdentity
            slide.toValue = CATransform3DMakeTranslation(0, 10, 0)
            slide.duration = duration
            slide.timingFunction = timing
            slide.fillMode = .forwards
            slide.isRemovedOnCompletion = false
            layer.add(slide, forKey: "projectCollapseSlide")
        }
        CATransaction.commit()
    }

    private func applyDividerFraction(_ fraction: CGFloat) {
        dividerFraction = fraction
        dividerDefaults.set(Double(fraction), forKey: Self.dividerKey)
    }

    // MARK: - Testing surface

    var columnsForTesting: ProjectColumnsView { columns }
    var gitColumnForTesting: ProjectColumnsView { gitColumn }
    func dragGitDividerForTesting(to y: CGFloat) { gitColumn.moveDivider(to: y) }
    var dividerFractionForTesting: CGFloat { dividerFraction }
    func dragDividerForTesting(to x: CGFloat) { columns.moveDivider(to: x) }
}
