import AppKit

/// One project in the Projects panel: its name, the branch it is on, and the
/// button that takes it out of the window. Selecting it expands its file tree
/// underneath.
final class ProjectRowView: NSView, PointerHoverRefreshing {
    static let height: CGFloat = 32
    /// The ✕'s square at the trailing end, held clear of the panel's edge.
    private static let closeWidth: CGFloat = 18
    private static let closeInset: CGFloat = 8
    /// The band down the leading edge of the project being shown. Every row
    /// leaves room for it, so a name does not shift as the selection moves.
    static let markerWidth: CGFloat = 5
    /// A mark at the head of each column saying what it holds: the folder the
    /// tree below it lists, Git's own for the changes. The two headings are
    /// otherwise set alike, and these carry their own colours.
    static let iconSize: CGFloat = 14
    private static let iconGap: CGFloat = 5
    private static let nameIcon = "folder-base"
    private static let branchIcon = "git"

    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    /// The Git mark is a button of its own: it pulls this project.
    var onPull: (() -> Void)? {
        didSet { refreshAccessibilityActions() }
    }
    /// A fetch or a pull is running for this project. The Git mark says so
    /// with a band of light running down through it — the way the commits
    /// come, from the remote down.
    var isSyncing = false {
        didSet {
            guard isSyncing != oldValue else { return }
            syncingChanged()
        }
    }
    /// One sweep of the band down the mark.
    static let sweepPeriod: TimeInterval = 1.0
    private var sweepStarted: Date?
    private var sweepTimer: Timer?
    private var pressedPoint: NSPoint?

    private var name = ""
    private var branch = ""
    /// Who commits here — the repository's `user.name`. Dimmed after the
    /// branch: the branch is the heading, this says whose name the next
    /// commit will carry.
    private var user = ""
    /// How many files the project has changed but not committed. Nothing is
    /// drawn for none: a row of zeroes down the panel says nothing.
    private var changes = 0
    private var path = ""
    private var isActive = false
    private var isHovered = false
    /// A line above the row, so the list reads as rows rather than one block.
    /// The first row has none, and neither does the gap between a project and
    /// the tree that belongs to it.
    var showsDivider = false { didSet { needsDisplay = true } }
    /// A line under the row: the last one, while every project is collapsed,
    /// closes the list off from the empty panel below it.
    var showsBottomLine = false { didSet { needsDisplay = true } }
    private var closeIsHovered = false
    private var pullIsHovered = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, branch: String, user: String, changes: Int,
                   path: String, isActive: Bool) {
        self.name = name
        self.branch = branch
        self.user = user
        self.changes = changes
        self.path = path
        self.isActive = isActive
        toolTip = path
        // The branch's hit box moved with the name; the pointing hand over it
        // has to be measured again.
        window?.invalidateCursorRects(for: self)
        var label = branch.isEmpty ? name : "\(name), branch \(branch)"
        if !user.isEmpty { label += ", \(user)" }
        if changes > 0 { label += ", \(changes) changed" }
        setAccessibilityLabel(label)
        needsDisplay = true
    }

    private var closeRect: NSRect {
        NSRect(x: bounds.width - Self.closeWidth - Self.closeInset,
               y: (bounds.height - Self.closeWidth) / 2,
               width: Self.closeWidth, height: Self.closeWidth)
    }

    /// Where a press closes the project: a little more than the ✕ itself,
    /// shown as a round ground under the pointer.
    private var closeTarget: NSRect { closeRect.insetBy(dx: -4, dy: -4) }

    /// Both headings are drawn alike: the branch names the right column the
    /// way the project names the left one, so the row reads as two headings
    /// rather than a name with a note after it.
    static func nameFont() -> NSFont { Theme.uiFont(12) }
    /// The row is divided: the project's name heads the file tree below it,
    /// the branch heads that project's changes. Both columns carry on down
    /// through the panel, so a row reads as the two headings it is — and the
    /// line moves where the reader drags it, in the lists below.
    var dividerFraction: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var columnDivider: CGFloat {
        ProjectColumnsView.divider(at: dividerFraction, in: bounds.width)
    }
    /// Where each column's mark sits: at the head of its own column.
    private var nameIconRect: NSRect {
        Self.centred(x: Self.markerWidth + 6, in: bounds)
    }
    private var branchIconRect: NSRect {
        Self.centred(x: columnDivider + 8, in: bounds)
    }
    /// What a click on the Git mark lands in: the mark, and a little round
    /// it — short of the branch name, a click on which is a click on the
    /// row. Nothing for a folder that is not a repository, which draws no
    /// mark.
    private var pullRect: NSRect {
        guard !branch.isEmpty, onPull != nil else { return .zero }
        return branchIconRect.insetBy(dx: -3, dy: -5)
    }
    private static func centred(x: CGFloat, in bounds: NSRect) -> NSRect {
        NSRect(x: x, y: (bounds.height - iconSize) / 2,
               width: iconSize, height: iconSize)
    }

    /// The room the name has: from its mark to the divider.
    private var nameRect: NSRect {
        let x = nameIconRect.maxX + Self.iconGap
        return NSRect(x: x, y: 0, width: max(0, columnDivider - x - 6),
                      height: bounds.height)
    }
    /// The room the branch has: from its mark to the ✕.
    private var branchColumnRect: NSRect {
        let x = branchIconRect.maxX + Self.iconGap
        return NSRect(x: x, y: 0,
                      width: max(0, bounds.width - Self.closeWidth - Self.closeInset - 4 - x),
                      height: bounds.height)
    }

    /// Where the branch name lands. Empty when there is no branch, or when
    /// its column has no room left. Only shown: a click on it is a click on
    /// the row.
    private var branchRect: NSRect {
        guard !branch.isEmpty else { return .zero }
        let column = branchColumnRect
        let width = (branch as NSString)
            .size(withAttributes: [.font: Self.nameFont()]).width
        guard column.width > 0 else { return .zero }
        return NSRect(x: column.minX, y: 0, width: min(width, column.width),
                      height: bounds.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !pullRect.isEmpty { addCursorRect(pullRect, cursor: .pointingHand) }
    }

    // MARK: - Syncing

    private var reducesMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func syncingChanged() {
        if isSyncing, window != nil, !reducesMotion { startSweep() } else { stopSweep() }
        if pullIsHovered { toolTip = pullHint }
        setNeedsDisplay(branchIconRect)
    }

    private func startSweep() {
        guard sweepTimer == nil else { return }
        sweepStarted = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.setNeedsDisplay(self.branchIconRect)
        }
        RunLoop.main.add(timer, forMode: .common)
        sweepTimer = timer
    }

    private func stopSweep() {
        sweepTimer?.invalidate()
        sweepTimer = nil
        sweepStarted = nil
    }

    /// How far down the mark the band is, 0 at the top to 1 past the bottom.
    private var sweepPhase: CGFloat? {
        guard let sweepStarted else { return nil }
        let elapsed = Date().timeIntervalSince(sweepStarted)
        return CGFloat(elapsed.truncatingRemainder(dividingBy: Self.sweepPeriod)
                        / Self.sweepPeriod)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A row taken out of the list stops its clock; one put back in picks
        // up where its project stands.
        syncingChanged()
        if window == nil { clearHover() }
    }

    deinit { sweepTimer?.invalidate() }

    /// The Git mark as it stands: itself, or — while its project syncs —
    /// dimmed, with a band of light at `phase` of the way down. No band when
    /// the system asks for less motion: the dimmed mark says it on its own.
    /// `base` draws the mark; a test hands in a shape of its own.
    static func gitMark(syncingAt phase: CGFloat?, syncing: Bool,
                        base: @escaping (NSRect) -> Void = {
                            SidebarCellDrawing.icon(.material(branchIcon), in: $0)
                        }) -> NSImage {
        let size = NSSize(width: iconSize, height: iconSize)
        return NSImage(size: size, flipped: true) { rect in
            base(rect)
            guard syncing, let context = NSGraphicsContext.current else { return true }
            // Only where the mark is: the rest of the square stays clear.
            context.compositingOperation = .sourceAtop
            NSColor.black.withAlphaComponent(0.3).setFill()
            rect.fill(using: .sourceAtop)
            guard let phase else { return true }
            let band = rect.height * 0.8
            let light = Theme.cursor.blended(withFraction: 0.55, of: .white) ?? Theme.cursor
            NSGradient(colors: [light.withAlphaComponent(0),
                                light.withAlphaComponent(0.9),
                                light.withAlphaComponent(0)])?
                .draw(in: NSRect(x: 0, y: -band + (rect.height + band) * phase,
                                 width: rect.width, height: band),
                      angle: 90)
            return true
        }
    }

    private var pullHint: String {
        isSyncing ? "Syncing with the remote…" : "Pull from the remote (fast-forward only)"
    }

    private func refreshAccessibilityActions() {
        guard onPull != nil else {
            setAccessibilityCustomActions(nil)
            return
        }
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Pull") { [weak self] in
                self?.onPull?()
                return true
            },
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panelBackground.setFill()
        bounds.fill()
        if !isActive, isHovered {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: bounds).addClip()
            Theme.drawRowHighlights(in: [bounds])
            NSGraphicsContext.restoreGraphicsState()
        }
        if showsDivider {
            Theme.divider.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        }
        if showsBottomLine {
            Theme.divider.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
        SidebarCellDrawing.icon(.material(Self.nameIcon), in: nameIconRect)
        SidebarCellDrawing.attributedText(nameLabel(), in: nameRect)
        // The line between the two columns, carried on down the panel by the
        // pair of lists below.
        if !branch.isEmpty {
            Theme.divider.setFill()
            NSRect(x: columnDivider, y: 0, width: 1, height: bounds.height).fill()
            Self.gitMark(syncingAt: sweepPhase, syncing: isSyncing).draw(in: branchIconRect)
            SidebarCellDrawing.attributedText(branchLabel(), in: branchColumnRect)
        }

        // Under the pointer, the ground a press there closes on.
        if closeIsHovered {
            Theme.selectedControl.setFill()
            NSBezierPath(ovalIn: closeTarget).fill()
        }
        // Always there, so the name's room never changes as the pointer moves.
        SidebarCellDrawing.attributedText(
            NSAttributedString(string: "✕", attributes: [
                .font: Theme.uiFont(10),
                .foregroundColor: closeIsHovered ? Theme.foreground
                    : Theme.dimText.withAlphaComponent(0.7),
                .paragraphStyle: Self.centred,
            ]),
            in: closeRect)
    }

    /// The left column's heading: the project's name.
    private func nameLabel() -> NSAttributedString {
        return NSAttributedString(string: name, attributes: [
            .font: Self.nameFont(),
            .foregroundColor: ink,
            .paragraphStyle: Self.truncating,
        ])
    }

    /// The same ink reads over the code highlight and the panel's ground.
    private var ink: NSColor { Theme.foreground }

    /// The right column's heading: the branch, and after it the number of
    /// files changed but not committed, in the badge the sidebar uses for a
    /// count everywhere else.
    private func branchLabel() -> NSAttributedString {
        let label = NSMutableAttributedString(string: branch, attributes: [
            .font: Self.nameFont(),
            .foregroundColor: ink,
            .paragraphStyle: Self.truncating,
        ])
        if !user.isEmpty {
            label.append(gap())
            label.append(NSAttributedString(string: user, attributes: [
                .font: Self.nameFont(),
                .foregroundColor: Theme.dimText,
                .paragraphStyle: Self.truncating,
            ]))
        }
        if let badge = badgeRun() {
            label.append(gap())
            label.append(badge)
        }
        return label
    }

    /// The one gap the row uses between anything and anything else.
    private func gap() -> NSAttributedString {
        NSAttributedString(string: "  ", attributes: [
            .font: Self.nameFont(),
            .foregroundColor: Theme.dimText,
            .paragraphStyle: Self.truncating,
        ])
    }

    private static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// The count as the sidebar's round badge, sitting on the label's line.
    private func badgeRun() -> NSAttributedString? {
        let background = Theme.activeRow
        guard changes > 0,
              let image = SidebarCellDrawing.Badge.image(
                "\(changes)", labelFont: Self.nameFont(),
                background: background, foreground: Theme.foreground)
        else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(
            x: 0, y: (Self.nameFont().capHeight - image.size.height) / 2,
            width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    private static let centred: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }()

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .mouseMoved,
                                            .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !DividerGrip.isLit(in: window) else { return }
        isHovered = true
        needsDisplay = true
    }

    /// The line beside the panel lit, or gone out, with the pointer still: the
    /// heading lets go of its hover while it is lit, and takes it back after.
    func refreshHoverState() {
        guard let window else { return }
        let pointer = window.pointerLocation
        if !DividerGrip.isLit(in: window), bounds.contains(convert(pointer, from: nil)) {
            guard !isHovered else { return }
            isHovered = true
            needsDisplay = true
        } else {
            clearHover()
        }
    }
    var isHoveredForTesting: Bool { isHovered }

    override func mouseMoved(with event: NSEvent) {
        guard !DividerGrip.isLit(in: window) else { return }
        let point = convert(event.locationInWindow, from: nil)
        let onClose = closeTarget.contains(point)
        let onPull = !onClose && pullRect.contains(point)
        guard !isHovered || onClose != closeIsHovered
                || onPull != pullIsHovered else { return }
        isHovered = true
        closeIsHovered = onClose
        pullIsHovered = onPull
        // Back to the project's path once the pointer leaves the ✕. The Git
        // mark does not look like a button, so it says what it does.
        let closeHint = isActive ? "Collapse project to tab" : "Close this project"
        toolTip = onClose ? closeHint : (onPull ? pullHint : path)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func clearHover() {
        guard isHovered || closeIsHovered || pullIsHovered else { return }
        isHovered = false
        closeIsHovered = false
        pullIsHovered = false
        toolTip = path
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil)
        // The ✕ takes the click, so closing never also selects.
        if closeTarget.contains(start) {
            pressedPoint = nil
            onClose?()
            return
        }
        pressedPoint = start
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = pressedPoint else { return }
        pressedPoint = nil
        let released = convert(event.locationInWindow, from: nil)
        guard bounds.contains(released) else { return }
        if pullRect.contains(start), onPull != nil {
            onPull?()
        } else {
            onSelect?()
        }
    }

    /// What the row reads as, both columns, with the badge written out as its
    /// number.
    var titleForTesting: String {
        let left = nameLabel().string
        guard !branch.isEmpty else { return left }
        return left + "  " + branchLabel().string.replacingOccurrences(
            of: "\u{FFFC}", with: changes > 0 ? "\(changes)" : "")
    }
    /// Where the row divides its two columns.
    var columnDividerForTesting: CGFloat { columnDivider }
    /// The badge image the count is drawn in, if the row carries one.
    var badgeImageForTesting: NSImage? {
        let label = branchLabel()
        var found: NSImage?
        label.enumerateAttribute(.attachment,
                                 in: NSRange(location: 0, length: label.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { found = attachment.image }
        }
        return found
    }
    /// Active project headers no longer draw a leading accent marker bar.
    var markerRectForTesting: NSRect? { nil }
    var isActiveForTesting: Bool { isActive }
    var closeRectForTesting: NSRect { closeRect }
    var closeTargetForTesting: NSRect { closeTarget }
    var closeIsHoveredForTesting: Bool { closeIsHovered }
    var pullRectForTesting: NSRect { pullRect }
    var isSyncingForTesting: Bool { isSyncing }
    /// Whether the band is moving — it is not for a row off screen.
    var isSweepingForTesting: Bool { sweepTimer != nil }
    var toolTipForTesting: String? { toolTip }
    var branchRectForTesting: NSRect { branchRect }
    /// Where each column's mark is drawn, and which icon it is.
    var columnIconsForTesting: (name: (String, NSRect), branch: (String, NSRect)) {
        ((Self.nameIcon, nameIconRect), (Self.branchIcon, branchIconRect))
    }
    static var columnIconNamesForTesting: [String] { [nameIcon, branchIcon] }
    /// The project this row stands for.
    var projectPath: String { path }
    var pathForTesting: String { path }
    /// The left column's label exactly as it is drawn.
    var nameLabelForTesting: NSAttributedString { nameLabel() }
    /// The right column's label exactly as it is drawn.
    var labelForTesting: NSAttributedString { branchLabel() }
    /// Move the pointer across the row, the way its tracking area reports it.
    func hoverForTesting(at point: NSPoint) {
        mouseMoved(with: Self.mouseEventForTesting(.mouseMoved, at: convert(point, to: nil)))
    }
    func clickCloseForTesting() { onClose?() }
    func clickForTesting() { onSelect?() }

    private static func mouseEventForTesting(_ type: NSEvent.EventType,
                                             at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                           timestamp: 0, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }
}

/// Wrapping horizontal bar of inactive project tabs, styled after `EditorTabBar`:
/// flat pills with non-overlapping 1pt borders and an OpenFrame hover fade.
/// Selecting a project removes it from this bar and expands it below; collapsing
/// the active project returns it to this bar.
final class ProjectTabBar: NSView {
    struct TabItem: Equatable {
        let projectIndex: Int
        let name: String
        let branch: String
        let changes: Int
        let path: String
    }

    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?

    static let rowHeight: CGFloat = EditorTabBar.defaultRowHeight
    static let pillHeight: CGFloat = EditorTabBar.defaultRowHeight
    static let gap: CGFloat = EditorTabBar.gap
    static let paddingX: CGFloat = EditorTabBar.paddingX
    static let paddingY: CGFloat = EditorTabBar.paddingY
    private var pills: [ProjectTabPillView] = []
    private let bottomDivider = FlatView()
    private var items: [TabItem] = []
    private var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bottomDivider.fillColor = Theme.divider
        addSubview(bottomDivider)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func reload(items: [TabItem], animated: Bool = false) {
        let shouldAnimate = animated && window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && bounds.width > 1
        var previousFrames: [String: NSRect] = [:]
        if shouldAnimate {
            for (i, item) in self.items.enumerated() where pills.indices.contains(i) {
                previousFrames[item.path] = pills[i].frame
            }
        }
        let identityChanged = items.map(\.path) != self.items.map(\.path)
        self.items = items
        while pills.count > items.count {
            let removed = pills.removeLast()
            removed.resetHover()
            removed.removeFromSuperview()
        }
        while pills.count < items.count {
            let pill = ProjectTabPillView()
            addSubview(pill)
            pills.append(pill)
        }
        for (i, item) in items.enumerated() {
            let pill = pills[i]
            if identityChanged { pill.resetHover() }
            pill.configure(name: item.name, changes: item.changes, path: item.path)
            let projectIndex = item.projectIndex
            pill.onSelect = { [weak self] in self?.onSelect?(projectIndex) }
            pill.onClose = { [weak self] in self?.onClose?(projectIndex) }
        }
        needsLayout = true
        layoutPills()
        if shouldAnimate, identityChanged {
            animatePillReflow(from: previousFrames)
        }
        needsDisplay = true
    }

    private func animatePillReflow(from previousFrames: [String: NSRect]) {
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        let duration: CFTimeInterval = 0.20
        for (i, item) in items.enumerated() where pills.indices.contains(i) {
            let pill = pills[i]
            pill.wantsLayer = true
            guard let layer = pill.layer else { continue }
            layer.removeAnimation(forKey: "projectTabReflow")
            layer.removeAnimation(forKey: "projectTabFade")
            if let oldFrame = previousFrames[item.path] {
                let dx = oldFrame.minX - pill.frame.minX
                let dy = oldFrame.minY - pill.frame.minY
                if abs(dx) > 0.5 || abs(dy) > 0.5 {
                    let move = CABasicAnimation(keyPath: "transform")
                    move.fromValue = CATransform3DMakeTranslation(dx, dy, 0)
                    move.toValue = CATransform3DIdentity
                    move.duration = duration
                    move.timingFunction = timing
                    layer.add(move, forKey: "projectTabReflow")
                }
            } else {
                // Returned from collapsed active project: subtle rise + fade in.
                let rise = CABasicAnimation(keyPath: "transform")
                rise.fromValue = CATransform3DMakeTranslation(0, 6, 0)
                rise.toValue = CATransform3DIdentity
                rise.duration = duration
                rise.timingFunction = timing
                layer.add(rise, forKey: "projectTabReflow")

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.0
                fade.toValue = 1.0
                fade.duration = duration
                fade.timingFunction = timing
                layer.add(fade, forKey: "projectTabFade")
            }
        }
    }

    func resetHover() {
        pills.forEach { $0.resetHover() }
    }

    func refreshAppearance() {
        bottomDivider.fillColor = Theme.divider
        for (i, item) in items.enumerated() where pills.indices.contains(i) {
            pills[i].configure(name: item.name, changes: item.changes, path: item.path)
        }
        needsLayout = true
        layoutPills()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        bottomDivider.fillColor = Theme.divider
        needsDisplay = true
        pills.forEach { $0.needsDisplay = true }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layoutPills()
    }

    private func layoutPills() {
        guard !pills.isEmpty else {
            bottomDivider.isHidden = true
            if contentHeight != 0 {
                contentHeight = 0
                invalidateIntrinsicContentSize()
                superview?.needsLayout = true
            }
            return
        }
        // Before Auto Layout assigns a real width, reserve one row instead of
        // artificially wrapping every pill at a tiny fallback width.
        let singleRowHeight = Self.paddingY * 2 + Self.pillHeight + 1
        guard bounds.width > 1 else {
            if abs(contentHeight - singleRowHeight) > 0.5 {
                contentHeight = singleRowHeight
                invalidateIntrinsicContentSize()
                superview?.needsLayout = true
            }
            return
        }
        let available = max(40, bounds.width - Self.paddingX)
        let maxPillWidth = max(40, bounds.width - Self.paddingX * 2)
        var x = Self.paddingX
        var y = Self.paddingY
        var rows = 1
        for pill in pills {
            let width = min(pill.preferredWidth, maxPillWidth)
            if x + width > available, x > Self.paddingX {
                x = Self.paddingX
                y += Self.pillHeight + Self.gap
                rows += 1
            }
            pill.frame = NSRect(x: x, y: y, width: width, height: Self.pillHeight)
            x += width + Self.gap
        }
        let height = Self.paddingY * 2 + CGFloat(rows) * Self.pillHeight
            + CGFloat(rows - 1) * Self.gap + 1
        if abs(height - contentHeight) > 0.5 {
            contentHeight = height
            invalidateIntrinsicContentSize()
            superview?.needsLayout = true
        }
        placeBottomDivider()
    }

    private func placeBottomDivider() {
        bottomDivider.isHidden = pills.isEmpty
        guard !pills.isEmpty else { return }
        let dividerY = max(0, min(bounds.height, contentHeight) - 1)
        bottomDivider.frame = NSRect(x: 0, y: dividerY, width: bounds.width, height: 1)
        addSubview(bottomDivider, positioned: .above, relativeTo: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panelBackground.setFill()
        bounds.fill()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }

    // MARK: - Testing surface
    var titlesForTesting: [String] { pills.map(\.titleForTesting) }
    var projectIndicesForTesting: [Int] { items.map(\.projectIndex) }
    var tabFramesForTesting: [NSRect] { pills.map(\.frame) }
    var pillsForTesting: [ProjectTabPillView] { pills }
}

/// One rounded pill project tab matching `TabPillView`: subtle tinted capsule
/// background, OpenFrame fade-in/out on hover, and a close button that removes
/// the project from the window.
final class ProjectTabPillView: NSView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var hoverAlpha: CGFloat = 0
    private var fadeTimer: Timer?
    private var fadeLastTick: CFTimeInterval?
    private var path = ""

    deinit { fadeTimer?.invalidate() }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = false
        label.lineBreakMode = .byTruncatingTail
        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.image = Theme.symbol("xmark", accessibilityDescription: "Close project",
                                         pointSize: 8, weight: .semibold)
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.toolTip = "Close this project"
        closeButton.target = self
        closeButton.action = #selector(closeAction)
        addSubview(label)
        addSubview(closeButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, changes: Int, path: String) {
        self.path = path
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
        if isHovered || hoverAlpha != 0 {
            isHovered = false
            hoverAlpha = 0
            needsDisplay = true
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resetHover() }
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
        // Tabs share the bar's background cleanly; hover uses a subtle background tint.
        if hoverAlpha > 0.005 {
            let hoverStrength: CGFloat = Theme.palette.isDark ? 0.075 : 0.055
            Theme.foreground.withAlphaComponent(hoverStrength * hoverAlpha).setFill()
            bounds.fill()
        }
    }

    var preferredWidth: CGFloat {
        let textWidth = label.attributedStringValue.size().width
        return 12 + ceil(textWidth) + 8 + 14 + 10
    }

    override func layout() {
        super.layout()
        let mid = (bounds.height - 14) / 2
        closeButton.frame = NSRect(x: bounds.width - 22, y: mid, width: 14, height: 14)
        let font = label.font ?? Theme.uiFont(11.5)
        let labelWidth = max(0, bounds.width - 12 - 26)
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
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let open = NSMenuItem(title: "Open Project", action: #selector(openAction), keyEquivalent: "")
        let close = NSMenuItem(title: "Close Project", action: #selector(closeAction), keyEquivalent: "")
        open.target = self
        close.target = self
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.items = [open, close]
        return menu
    }

    @objc private func openAction() { onSelect?() }
    @objc private func closeAction() { onClose?() }

    // MARK: - Testing surface
    var titleForTesting: String { label.stringValue }
    var isHoveredForTesting: Bool { isHovered || hoverAlpha > 0 }
    func hoverForTesting(_ hovered: Bool) { setHovered(hovered) }
    func clickForTesting() { onSelect?() }
    func clickCloseForTesting() { onClose?() }
}

/// What an expanded project shows: its file tree and its changes, side by
/// side under the two headings its row draws. Laid out by hand so the line
/// between the columns lands on exactly the point the row's does.
final class ProjectColumnsView: FlatView, ScrollerCursorRebuilding {
    /// Which way the pair is split: side by side, or one above the other.
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal { didSet { needsLayout = true; needsDisplay = true } }
    /// The left pane, or the top one.
    var first: NSView?
    var second: NSView?
    /// A pane that has nothing to show is not given half the room: the other
    /// takes the whole of it rather than facing an empty half.
    var showsSecond = true { didSet { needsLayout = true; needsDisplay = true } }
    /// Where the line sits, as a share of the length along the axis. A project
    /// row draws its own line from the same number, so the headings stay over
    /// the columns they name.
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
    /// A stacked pane keeps a couple of rows.
    static let minimumRow: CGFloat = 44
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
            return NSRect(x: 0, y: 0, width: divider, height: bounds.height)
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
                          width: max(0, bounds.width - divider - 1), height: bounds.height)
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

/// The Projects panel: inactive projects are laid out horizontally in a wrapping
/// filetab bar at the top; the active project is removed from the tabs and
/// expanded below with its heading row, file tree, and Git changes/history.
final class ProjectsPanelViewController: NSViewController {
    let fileTree: FileTreeViewController
    /// The right-hand column, itself split: what the expanded project has
    /// changed, over the commits behind it.
    let changes = ProjectChangesViewController()
    let history = ProjectHistoryViewController()
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    /// The Git mark on the active project row was clicked: pull that project.
    var onPull: ((Int) -> Void)?
    /// The projects, by path, with a fetch or a pull running.
    private var syncingPaths: Set<String> = []

    func setSyncing(_ paths: Set<String>) {
        syncingPaths = paths
        if let activeIndex, projects.indices.contains(activeIndex) {
            activeRow.isSyncing = paths.contains(projects[activeIndex].path)
        } else {
            activeRow.isSyncing = false
        }
    }

    private let stack = NSStackView()
    private let projectTabBar = ProjectTabBar()
    private let activeRow = ProjectRowView()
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

    private var projects: [(name: String, branch: String, user: String,
                            changes: Int, path: String)] = []
    private var activeIndex: Int?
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
        resetHover()
    }

    func resetHover() {
        projectTabBar.resetHover()
        activeRow.clearHover()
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

        projectTabBar.onSelect = { [weak self] index in self?.onSelect?(index) }
        projectTabBar.onClose = { [weak self] index in self?.onClose?(index) }
        activeRow.showsDivider = false
        activeRow.showsBottomLine = false

        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        // The columns take whatever the tab bar and active row leave.
        columns.setContentHuggingPriority(.init(1), for: .vertical)
        columns.setContentCompressionResistancePriority(.init(1), for: .vertical)
        view = root
        showRegions(forRepository: nil)
        layOut(hasTabs: false, hasActive: false)
    }

    func refreshAppearance() {
        (view as? FlatView)?.fillColor = Theme.panelBackground
        projectTabBar.refreshAppearance()
        activeRow.needsDisplay = true
        columns.refreshAppearance()
        gitColumn.refreshAppearance()
    }

    /// The Git column belongs to an open project that is a repository. The
    /// columns stay in the stack with none open, since they are what takes
    /// up the height the tabs leave, but show no second column.
    private func showRegions(forRepository isRepository: Bool?) {
        columns.showsSecond = isRepository == true
    }

    /// Rebuild the inactive project tabs and the active project header.
    /// The tree is moved rather than remade, so switching projects does not
    /// cost a fresh scroll view.
    func configure(projects: [(name: String, branch: String, user: String,
                               changes: Int, path: String)],
                   active: Int?) {
        _ = view
        let previousActivePath = activeProjectPath
        self.projects = projects
        let validActive = active.flatMap { projects.indices.contains($0) ? $0 : nil }
        let nextActivePath = validActive.map { projects[$0].path }
        let activeChanged = hasConfiguredOnce && previousActivePath != nextActivePath
        let canAnimate = activeChanged && view.window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Capture a snapshot of the outgoing expanded area before tearing it down on collapse.
        var collapseSnapshot: (image: CGImage, frame: NSRect)?
        if canAnimate, previousActivePath != nil, nextActivePath == nil {
            collapseSnapshot = captureExpandedSnapshot()
        }

        self.activeIndex = validActive
        self.activeProjectPath = nextActivePath
        self.hasConfiguredOnce = true

        var tabItems: [ProjectTabBar.TabItem] = []
        for (index, project) in projects.enumerated() where index != validActive {
            tabItems.append(ProjectTabBar.TabItem(
                projectIndex: index,
                name: project.name,
                branch: project.branch,
                changes: project.changes,
                path: project.path))
        }
        projectTabBar.reload(items: tabItems, animated: canAnimate)

        if let validActive {
            let project = projects[validActive]
            if activeRow.projectPath != project.path {
                activeRow.clearHover()
            }
            activeRow.dividerFraction = dividerFraction
            activeRow.configure(name: project.name, branch: project.branch,
                                user: project.user, changes: project.changes,
                                path: project.path, isActive: true)
            activeRow.isSyncing = syncingPaths.contains(project.path)
            // Clicking the active project row or its ✕ collapses it back to the top tab bar.
            activeRow.onSelect = { [weak self] in self?.onSelect?(validActive) }
            activeRow.onClose = { [weak self] in self?.onSelect?(validActive) }
            activeRow.onPull = { [weak self] in self?.onPull?(validActive) }
        } else {
            activeRow.clearHover()
            activeRow.isSyncing = false
            activeRow.onSelect = nil
            activeRow.onClose = nil
            activeRow.onPull = nil
        }

        // A project with no branch is not a repository: nothing to head the
        // right column with, and nothing to put in it.
        showRegions(forRepository: validActive.map { !projects[$0].branch.isEmpty })
        layOut(hasTabs: !tabItems.isEmpty, hasActive: validActive != nil)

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
        guard stack.arrangedSubviews.contains(activeRow) else { return nil }
        let rowFrame = activeRow.convert(activeRow.bounds, to: view)
        let colFrame = columns.convert(columns.bounds, to: view)
        let union = rowFrame.union(colFrame).intersection(view.bounds)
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
        for (target, offsetY) in [(activeRow as NSView, CGFloat(6)), (columns as NSView, CGFloat(10))] {
            target.wantsLayer = true
            guard let layer = target.layer else { continue }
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
            slide.fromValue = CATransform3DMakeTranslation(0, offsetY, 0)
            slide.toValue = CATransform3DIdentity
            slide.duration = duration
            slide.timingFunction = timing
            layer.add(slide, forKey: "projectOpenSlide")
        }
    }

    private func animateCollapseOverlay(image: CGImage, frame: NSRect) {
        clearClosingOverlay()
        let generation = transitionGeneration
        let overlay = CollapseSnapshotView(image: image, frame: frame)
        view.addSubview(overlay, positioned: .above, relativeTo: stack)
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

    private func layOut(hasTabs: Bool, hasActive: Bool) {
        var desired: [NSView] = []
        if hasTabs { desired.append(projectTabBar) }
        if hasActive { desired.append(activeRow) }
        desired.append(columns)

        guard desired != stack.arrangedSubviews else { return }
        for (position, item) in desired.enumerated() {
            guard stack.arrangedSubviews.indices.contains(position),
                  stack.arrangedSubviews[position] === item else {
                stack.insertArrangedSubview(item, at: position)
                continue
            }
        }
        while stack.arrangedSubviews.count > desired.count {
            let extra = stack.arrangedSubviews[desired.count]
            stack.removeArrangedSubview(extra)
            extra.removeFromSuperview()
        }
        stack.layoutSubtreeIfNeeded()
    }

    /// The line moved: the active heading follows it, and it is where the next
    /// window will find it.
    private func applyDividerFraction(_ fraction: CGFloat) {
        dividerFraction = fraction
        activeRow.dividerFraction = fraction
        dividerDefaults.set(Double(fraction), forKey: Self.dividerKey)
    }

    // MARK: - Testing surface

    var tabBarForTesting: ProjectTabBar { projectTabBar }
    var activeRowForTesting: ProjectRowView? {
        activeIndex != nil ? activeRow : nil
    }
    var isTabBarShownForTesting: Bool {
        stack.arrangedSubviews.contains(projectTabBar)
    }
    var columnsForTesting: ProjectColumnsView { columns }
    var gitColumnForTesting: ProjectColumnsView { gitColumn }
    func dragGitDividerForTesting(to y: CGFloat) { gitColumn.moveDivider(to: y) }
    var dividerFractionForTesting: CGFloat { dividerFraction }
    func dragDividerForTesting(to x: CGFloat) { columns.moveDivider(to: x) }
}
